# backend/app/routes/commercial.py
from app.core.auth_middleware import can_bypass_permissions
"""Sales, customer receipts, returns and stock transfers.

These records intentionally do not create entries in the legacy daily journal.
"""
from datetime import datetime
from datetime import timezone
from typing import Any, Optional
from fastapi import APIRouter, Body, Depends, HTTPException, Query, Request
from sqlalchemy import select, func
from pydantic import BaseModel
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.exc import IntegrityError

from app.core.auth_middleware import allowed_branches_for_profile
from app.core.permissions import has_section_permission
from app.core.database import get_db
from app.core.models import Item, SaleRecord, SaleReturnRecord, CustomerPaymentRecord, StockTransferRecord
from app.core.schemas import SaleModel, SaleReturnModel, CustomerPaymentModel, StockTransferModel
from app.core.sync import manager
from app.core.save_locks import lock_save
from app.core.commercial_receipts import request_fingerprint, unchanged_creation, remember_creation

# راوتر العمليات التجارية (مبيعات ومرتجعات ودفعات عملاء وتحويلات)
router = APIRouter()

CONFIG = {
    "sales": (SaleRecord, SaleModel, "المبيعات", "sale", "branch_code"),
    "returns": (SaleReturnRecord, SaleReturnModel, "المرتجعات", "sale_return", "branch_code"),
    "customer-payments": (CustomerPaymentRecord, CustomerPaymentModel, "حسابات العملاء", "customer_payment", "branch_code"),
    "transfers": (StockTransferRecord, StockTransferModel, "التحويلات المخزنية", "stock_transfer", "from_branch_code"),
}

# الأنواع التي يخدمها هذا الراوتر بعد فصل التحويلات في routes/transfers.py.
# CONFIG يحتفظ بالتحويلات لأن الصلاحيات والتجميعات تشاركه.
_ROUTE_KINDS = ("sales", "returns", "customer-payments")


# يرجّع دور المستخدم
def _role(profile: dict[str, Any]) -> str:
    return str(profile.get("role") or "employee")


# يفحص صلاحية المستخدم على نوع العملية والإجراء
def _check_permission(request: Request, kind: str, action: str) -> dict:
    profile = request.state.auth_user
    if can_bypass_permissions(profile):
        return profile
    category = CONFIG[kind][2]
    perms = profile.get("permissions") if isinstance(profile.get("permissions"), dict) else {}
    section = perms.get(category) if isinstance(perms.get(category), dict) else {}
    aliases = {"add": "إضافة", "edit": "تعديل", "delete": "حذف", "view": "معاينة"}
    if kind == "customer-payments":
        aliases["add"] = "إضافة تحصيل"
        aliases["edit"] = "تعديل تحصيل"
        aliases["delete"] = "حذف تحصيل"
    key = aliases.get(action, action)
    if not has_section_permission(profile, category, key):
        raise HTTPException(status_code=403, detail=f"ليس لديك صلاحية {key} في {category}")
    return profile


# يتحقق إن الفروع مسموحة للمستخدم
def _check_branches(profile: dict, branches: list[str]) -> None:
    allowed = allowed_branches_for_profile(profile)
    if allowed and any(str(branch) not in allowed for branch in branches if branch):
        raise HTTPException(status_code=403, detail="غير مسموح بالوصول إلى هذا الفرع")


# يحوّل السجل إلى JSON مع الإجراء
def _serialize(record: Any, action: str | None = None) -> dict:
    result = {column.name: getattr(record, column.name) for column in record.__table__.columns}
    if result.get("updated_at"):
        result["updated_at"] = result["updated_at"].isoformat()
    result["is_deleted"] = bool(result.get("is_deleted"))
    if action:
        result["action"] = action
    return result


# يبني استعلام السجلات للشركة حسب نوع العملية
def _query(kind: str, company_code: str):
    model = CONFIG[kind][0]
    return select(model).where(model.company_code == company_code, model.is_deleted.is_(False))


# يحوّل القيمة لوقت زمني أو None
def _timestamp(value: datetime | str | None) -> datetime | None:
    if value is None:
        return None
    parsed = value if isinstance(value, datetime) else datetime.fromisoformat(value.replace("Z", "+00:00"))
    if parsed.tzinfo is None:
        return parsed.replace(tzinfo=timezone.utc)
    return parsed.astimezone(timezone.utc)


# مسار حفظ سجل تجاري حسب نوعه
@router.post("/{kind}/save")
async def save_record(kind: str, request: Request, db: AsyncSession = Depends(get_db)):
    if kind not in _ROUTE_KINDS:
        raise HTTPException(status_code=404, detail="نوع حركة غير معروف")
    return await save_kind(kind, request, db)


# المنطق المشترك لحفظ سجل تجاري مع فحص الصلاحيات والتكرار
async def save_kind(kind: str, request: Request, db: AsyncSession):
    if kind not in CONFIG:
        raise HTTPException(status_code=404, detail="نوع حركة غير معروف")
    raw = await request.json()
    record_model, schema, _, event_type, branch_field = CONFIG[kind]
    data = schema.model_validate(raw)
    # Preflight authorization before taking shared database locks. Actual action
    # authorization still follows the locked existing-record lookup below.
    try:
        preflight = _check_permission(request, kind, "add")
    except HTTPException as denied:
        if denied.status_code != 403:
            raise
        preflight = _check_permission(request, kind, "edit")
    _check_branches(preflight, [getattr(data, branch_field)])
    try:
        fingerprint = request_fingerprint(data)
    except (TypeError, ValueError):
        raise HTTPException(status_code=400, detail="بيانات الحفظ تحتوي على قيم غير صالحة")
    owner_uid = str(preflight.get('uid', ''))
    branch_scope = "" if kind == "transfers" else getattr(data, branch_field)
    await lock_save(db, ("record", kind, data.id),
                    ("sequence", kind, data.company_code, branch_scope))
    existing = await db.get(record_model, data.id)
    if existing and existing.company_code != data.company_code:
        raise HTTPException(status_code=404, detail="الحركة غير موجودة")
    if existing and existing.is_deleted:
        raise HTTPException(status_code=404, detail="الحركة محذوفة")
    is_edit = existing is not None and existing.company_code == data.company_code and not existing.is_deleted
    if is_edit and data.base_updated_at:
        try:
            if _timestamp(data.base_updated_at) != _timestamp(existing.updated_at):
                raise HTTPException(status_code=409, detail="تم تعديل هذا السجل من مستخدم آخر. حدّث البيانات ثم أعد التعديل.")
        except ValueError:
            raise HTTPException(status_code=400, detail="تاريخ النسخة المراد تعديلها غير صالح")
    if is_edit:
        acknowledgement = await unchanged_creation(db, kind=kind, data=data, schema=schema,
            existing=existing, owner_uid=owner_uid, fingerprint=fingerprint)
        if acknowledgement is not None:
            profile = _check_permission(request, kind, "add")
            old_branches = [existing.from_branch_code, existing.to_branch_code] if kind == "transfers" else [getattr(existing, branch_field)]
            _check_branches(profile, old_branches)
            return acknowledgement
    profile = _check_permission(request, kind, "edit" if is_edit else "add")
    if is_edit:
        old_branches = [existing.from_branch_code, existing.to_branch_code] if kind == "transfers" else [getattr(existing, branch_field)]
        _check_branches(profile, old_branches)
    # نسخة أصل إلزامية على أي تعديل: بعد ما الصلاحية والتفرّع يتأكدوا، التعديل
    # الحقيقي لازم يسمّي النسخة اللي المستخدم شافها، وإلا 409.
    if is_edit and not data.base_updated_at:
        raise HTTPException(status_code=409,
            detail="أعد تحميل الحركة قبل التعديل لتأكيد نسختها الحالية")
    if kind == "transfers":
        _check_branches(profile, [data.from_branch_code, data.to_branch_code])
        if data.from_branch_code == data.to_branch_code and data.from_store_code == data.to_store_code:
            raise HTTPException(status_code=400, detail="اختر مخزنين مختلفين للتحويل")
    else:
        _check_branches(profile, [getattr(data, branch_field)])
    if kind == "sales":
        if data.total < 0 or data.paid < 0 or data.due < 0 or data.paid - data.total > 0.01:
            raise HTTPException(status_code=400, detail="مبالغ الفاتورة غير صحيحة")
        if data.discount < 0 or any(float(i.get("quantity", 0) or 0) <= 0 or float(i.get("price", 0) or 0) < 0 for i in data.items):
            raise HTTPException(status_code=400, detail="كميات أو أسعار الأصناف غير صحيحة")
        calculated_subtotal = sum(float(i.get("quantity", 0) or 0) * float(i.get("price", 0) or 0) for i in data.items)
        if abs(data.subtotal - calculated_subtotal) > 0.02 or abs(data.total - max(data.subtotal - data.discount, 0.0)) > 0.02:
            raise HTTPException(status_code=400, detail="إجمالي الفاتورة لا يطابق تفاصيل الأصناف والخصم")
        if abs(data.total - data.paid - data.due) > 0.02:
            raise HTTPException(status_code=400, detail="الباقي لا يساوي الإجمالي بعد خصم المدفوع")
        if abs(sum(float(p.get("amount", 0) or 0) for p in data.payments) - data.paid) > 0.02:
            raise HTTPException(status_code=400, detail="إجمالي طرق الدفع لا يساوي المدفوع")
        old_sale = existing if isinstance(existing, SaleRecord) else None
        if old_sale and old_sale.company_code == data.company_code:
            linked_returns = (await db.execute(select(SaleReturnRecord).where(SaleReturnRecord.company_code == data.company_code, SaleReturnRecord.sale_id == data.id, SaleReturnRecord.is_deleted.is_(False)))).scalars().all()
            if linked_returns and (old_sale.customer_code != data.customer_code or old_sale.branch_code != data.branch_code or old_sale.store_code != data.store_code):
                raise HTTPException(status_code=400, detail="لا يمكن تغيير العميل أو الفرع أو المخزن بعد تسجيل مرتجع مرتبط بالفاتورة")
            quantities: dict[str, float] = {}
            for item in data.items:
                code = str(item.get("code", ""))
                quantities[code] = quantities.get(code, 0.0) + float(item.get("quantity", 0) or 0)
            returned_quantities: dict[str, float] = {}
            for returned in linked_returns:
                for item in returned.items or []:
                    code = str(item.get("code", ""))
                    returned_quantities[code] = returned_quantities.get(code, 0.0) + float(item.get("quantity", 0) or 0)
            if any(qty > quantities.get(code, 0.0) + 0.0001 for code, qty in returned_quantities.items()):
                raise HTTPException(status_code=400, detail="لا يمكن تقليل كمية صنف عن الكمية التي تم إرجاعها")
        sales_permissions = profile.get("permissions") if isinstance(profile.get("permissions"), dict) else {}
        sales_section = sales_permissions.get("المبيعات") if isinstance(sales_permissions.get("المبيعات"), dict) else {}
        can_change_price = can_bypass_permissions(profile) or sales_section.get("تغيير سعر البيع") is True
        if not can_change_price:
            previous_prices = {}
            if old_sale:
                previous_prices = {str(item.get("code", "")): float(item.get("price", 0) or 0) for item in old_sale.items or []}
            item_codes = {str(item.get("code", "")) for item in data.items}
            catalog_rows = (await db.execute(select(Item).where(Item.company_code == data.company_code, Item.code.in_(item_codes), Item.is_deleted.is_(False)))).scalars().all() if item_codes else []
            catalog_prices = {row.code: float(row.selling_price or 0) for row in catalog_rows}
            for item in data.items:
                code = str(item.get("code", ""))
                expected_price = previous_prices.get(code, catalog_prices.get(code))
                if expected_price is None or abs(float(item.get("price", 0) or 0) - expected_price) > 0.001:
                    raise HTTPException(status_code=403, detail="ليس لديك صلاحية تغيير سعر البيع")
    elif kind == "returns":
        calculated_total = sum(float(i.get("quantity", 0) or 0) * float(i.get("price", 0) or 0) for i in data.items)
        if data.total < 0 or any(float(i.get("quantity", 0) or 0) <= 0 or float(i.get("price", 0) or 0) < 0 for i in data.items) or abs(data.total - calculated_total) > 0.02:
            raise HTTPException(status_code=400, detail="بيانات المرتجع غير صحيحة")
        # مرتجع بدون فاتورة: يحتاج صلاحية صريحة، والتسوية بتتحسب على رصيد العميل
        if not data.sale_id:
            return_permissions = preflight.get("permissions") if isinstance(preflight.get("permissions"), dict) else {}
            returns_section = return_permissions.get("المرتجعات") if isinstance(return_permissions.get("المرتجعات"), dict) else {}
            if returns_section.get("قبول المرتجع بدون فاتورة") is not True and not can_bypass_permissions(preflight):
                raise HTTPException(status_code=403, detail="ليس لديك صلاحية قبول مرتجع بدون فاتورة")
        if True:
            outstanding_q = select(SaleRecord).where(SaleRecord.company_code == data.company_code, SaleRecord.customer_code == data.customer_code, SaleRecord.date <= data.date, SaleRecord.is_deleted.is_(False))
            if data.branch_code:
                outstanding_q = outstanding_q.where(SaleRecord.branch_code == data.branch_code)
            outstanding_sales = (await db.execute(outstanding_q)).scalars().all()
            outstanding = sum(sale.due for sale in outstanding_sales)
            receipts_q = select(CustomerPaymentRecord).where(CustomerPaymentRecord.company_code == data.company_code, CustomerPaymentRecord.customer_code == data.customer_code, CustomerPaymentRecord.date <= data.date, CustomerPaymentRecord.is_deleted.is_(False))
            if data.branch_code:
                receipts_q = receipts_q.where(CustomerPaymentRecord.branch_code == data.branch_code)
            receipts = (await db.execute(receipts_q)).scalars().all()
            outstanding -= sum(row.amount for row in receipts)
            existing_returns_q = select(SaleReturnRecord).where(SaleReturnRecord.company_code == data.company_code, SaleReturnRecord.customer_code == data.customer_code, SaleReturnRecord.date <= data.date, SaleReturnRecord.is_deleted.is_(False))
            if data.branch_code:
                existing_returns_q = existing_returns_q.where(SaleReturnRecord.branch_code == data.branch_code)
            if data.serial:
                existing_returns_q = existing_returns_q.where(SaleReturnRecord.serial != data.serial)
            existing_returns = (await db.execute(existing_returns_q)).scalars().all()
            outstanding -= sum(row.credit_amount for row in existing_returns)
            if data.settlement_mode == "credit_first":
                data.credit_amount = min(data.total, max(outstanding, 0.0))
            elif data.settlement_mode == "cash_refund":
                data.credit_amount = 0.0
            else:
                raise HTTPException(status_code=400, detail="قاعدة تسوية المرتجع غير معروفة")
            data.refund_amount = max(data.total - data.credit_amount, 0.0)
        else:
            data.credit_amount = 0.0
            data.refund_amount = data.total
        if abs(sum(float(p.get("amount", 0) or 0) for p in data.payments) - data.refund_amount) > 0.02:
            raise HTTPException(status_code=400, detail="توزيع المبلغ المصروف من الخزينة غير صحيح")
        # سعر المرتجع: من لا يملك «تغيير سعر البيع» لا يغيّر سعر البند
        # — سواء كان المرتجع مربوطًا بفاتورة أو بدون فاتورة
        return_perms = preflight.get("permissions") if isinstance(preflight.get("permissions"), dict) else {}
        sales_section_return = return_perms.get("المبيعات") if isinstance(return_perms.get("المبيعات"), dict) else {}
        can_change_return_price = can_bypass_permissions(preflight) or sales_section_return.get("تغيير سعر البيع") is True
        if not can_change_return_price and not data.sale_id:
            # مرتجع بدون فاتورة: السعر المرجعي هو سعر الصنف الحالي في
            # جدول الأصناف (سعر البيع) — نفس قاعدة فاتورة البيع الجديدة
            _return_codes = [str(i.get("code", "")) for i in data.items]
            _catalog_prices = {}
            if _return_codes:
                _rows = (await db.execute(
                    select(Item.code, Item.selling_price).where(
                        Item.company_code == data.company_code,
                        Item.code.in_(_return_codes),
                        Item.is_deleted.is_(False),
                    )
                )).all()
                _catalog_prices = {str(c): float(p or 0.0) for c, p in _rows}
            for item in data.items:
                _expected = _catalog_prices.get(str(item.get("code", "")))
                if _expected is not None and abs(float(item.get("price", 0) or 0) - _expected) > 0.001:
                    raise HTTPException(status_code=403, detail="ليس لديك صلاحية تغيير سعر البيع")
        if data.sale_id:
            sale = await db.get(SaleRecord, data.sale_id)
            if not sale or sale.company_code != data.company_code or sale.is_deleted:
                raise HTTPException(status_code=400, detail="فاتورة البيع الأصلية غير موجودة")
            if sale.branch_code != data.branch_code or sale.customer_code != data.customer_code:
                raise HTTPException(status_code=400, detail="يجب أن يتبع المرتجع فرع وعميل فاتورة البيع الأصلية")
            # من لا يملك «تغيير سعر البيع» لا يغيّر سعر البند عن سعر
            # الفاتورة الأصلية (نفس صلاحية البيع)
            if not can_change_return_price:
                sale_prices = {str(item.get("code", "")): float(item.get("price", 0) or 0) for item in sale.items or []}
                for item in data.items:
                    expected = sale_prices.get(str(item.get("code", "")))
                    if expected is not None and abs(float(item.get("price", 0) or 0) - expected) > 0.001:
                        raise HTTPException(status_code=403, detail="ليس لديك صلاحية تغيير سعر البيع")
            previous_q = select(SaleReturnRecord).where(
                SaleReturnRecord.company_code == data.company_code,
                SaleReturnRecord.sale_id == data.sale_id,
                SaleReturnRecord.is_deleted.is_(False),
            )
            if data.serial:
                previous_q = previous_q.where(SaleReturnRecord.serial != data.serial)
            previous = (await db.execute(previous_q)).scalars().all()
            returned_qty: dict[str, float] = {}
            for old in previous:
                for item in old.items or []:
                    code = str(item.get("code", ""))
                    returned_qty[code] = returned_qty.get(code, 0.0) + float(item.get("quantity", 0) or 0)
            sale_qty: dict[str, float] = {}
            for item in sale.items or []:
                code = str(item.get("code", ""))
                sale_qty[code] = sale_qty.get(code, 0.0) + float(item.get("quantity", 0) or 0)
            for item in data.items:
                code = str(item.get("code", ""))
                requested = float(item.get("quantity", 0) or 0)
                if requested > sale_qty.get(code, 0.0) - returned_qty.get(code, 0.0) + 0.0001:
                    raise HTTPException(status_code=400, detail=f"الكمية المرتجعة أكبر من الكمية المتبقية للصنف {code}")
    elif kind == "customer-payments":
        if data.amount <= 0 or abs(sum(float(p.get("amount", 0) or 0) for p in data.payments) - data.amount) > 0.02:
            raise HTTPException(status_code=400, detail="مبلغ التحصيل أو توزيع طرق الدفع غير صحيح")
    elif kind == "transfers" and any(float(i.get("quantity", 0) or 0) <= 0 for i in data.items):
        raise HTTPException(status_code=400, detail="كميات التحويل يجب أن تكون أكبر من صفر")
    try:
        values = data.model_dump()
        values.pop("base_updated_at", None)
        # رقم الحركة ثابت: التعديل لا يعيد ترقيم سجل سبق تسجيله
        # (قرار المالك ٢٠٢٦-١٢-٣٠). الرقم المبعوت من العميل يُستخدم
        # في الإنشاء فقط (وصفر = الخادم يخصص)، ومش بيتكتب فوق رقم موجود.
        client_serial = values.pop("serial", 0) or 0
        if existing:
            values["serial"] = existing.serial
        elif client_serial > 0:
            values["serial"] = client_serial
        else:
            branch_value = getattr(data, branch_field)
            serial_field = record_model.serial
            stmt = select(func.max(serial_field)).where(record_model.company_code == data.company_code)
            if kind != "transfers":
                stmt = stmt.where(getattr(record_model, branch_field) == branch_value)
            last = await db.scalar(stmt)
            values["serial"] = int(last or 0) + 1
        if existing:
            for key, value in values.items():
                setattr(existing, key, value)
            existing.is_deleted = False
            existing.updated_at = datetime.utcnow()
            record = existing
            action = "update"
        else:
            record = record_model(**values, is_deleted=False, updated_at=datetime.utcnow())
            db.add(record)
            remember_creation(db, kind=kind, data=data, schema=schema, record=record,
                owner_uid=owner_uid, fingerprint=fingerprint)
            action = "insert"
        await db.commit()
        await db.refresh(record)
        serialized = _serialize(record, action)
        await manager.broadcast(data.company_code, {"type": event_type, "action": action, "data": serialized})
        return {"status": "success", "id": record.id, "serial": record.serial,
                "updated_at": serialized.get("updated_at"), "action": action}
    except HTTPException:
        await db.rollback()
        raise
    except IntegrityError as exc:
        # تعارض قيد فريد = رفض نهائي مفهوم (409) لا خطأ 500 يُعاد للأبد.
        await db.rollback()
        raise HTTPException(status_code=409,
            detail="تعارض مع حركة أخرى: رقم الحركة أو بياناتها متطابقة مع حركة موجودة. أعد تحميل البيانات ثم أعد المحاولة.")
    except Exception as exc:
        await db.rollback()
        raise HTTPException(status_code=500, detail=str(exc))


# مسار قائمة السجلات التجارية حسب النوع
@router.get("/{kind}/list/{company_code}")
async def list_records(
    kind: str, company_code: str, request: Request,
    branch_code: str | None = Query(default=None),
    from_date: str | None = Query(default=None), to_date: str | None = Query(default=None),
    db: AsyncSession = Depends(get_db),
):
    if kind not in _ROUTE_KINDS:
        raise HTTPException(status_code=404, detail="نوع حركة غير معروف")
    return await list_kind(kind, company_code, request, branch_code, from_date, to_date, db)


# المنطق المشترك لقائمة السجلات التجارية
async def list_kind(
    kind: str, company_code: str, request: Request,
    branch_code: str | None, from_date: str | None, to_date: str | None,
    db: AsyncSession,
):
    if kind not in CONFIG:
        raise HTTPException(status_code=404, detail="نوع حركة غير معروف")
    profile = _check_permission(request, kind, "view")
    model = CONFIG[kind][0]
    stmt = _query(kind, company_code)
    allowed = allowed_branches_for_profile(profile)
    if kind == "transfers":
        if branch_code and branch_code not in {"all", "الكل", "كل الفروع"}:
            _check_branches(profile, [branch_code])
            stmt = stmt.where((model.from_branch_code == branch_code) | (model.to_branch_code == branch_code))
        elif allowed:
            stmt = stmt.where((model.from_branch_code.in_(allowed)) | (model.to_branch_code.in_(allowed)))
        date_col = model.date
    else:
        if branch_code and branch_code not in {"all", "الكل", "كل الفروع"}:
            _check_branches(profile, [branch_code])
            stmt = stmt.where(model.branch_code == branch_code)
        elif allowed:
            stmt = stmt.where(model.branch_code.in_(allowed))
        date_col = model.date
    if from_date:
        stmt = stmt.where(date_col >= from_date)
    if to_date:
        stmt = stmt.where(date_col <= to_date)
    result = await db.execute(stmt.order_by(model.date.desc(), model.serial.desc()))
    return [_serialize(record) for record in result.scalars().all()]


# ربط أنواع العمليات بجداول فيد v2
_V2_TABLE = {"sales": ("sales", "sale"), "returns": ("sale_returns", "sale_return"),
             "customer-payments": ("customer_payments", "customer_payment"),
             "transfers": ("stock_transfers", "stock_transfer")}


# مسار فيد v2 للعمليات التجارية
@router.get("/{kind}/changes-v2/{company_code}")
async def changed_records_v2_route(kind: str, company_code: str, request: Request,
    cursor: str = Query("0:"), limit: int = Query(200, ge=1, le=500), scope: str = Query(""),
    db: AsyncSession = Depends(get_db)):
    if kind not in _ROUTE_KINDS:
        raise HTTPException(status_code=404, detail="نوع حركة غير معروف")
    return await changed_records_v2(kind, company_code, request, cursor, limit, scope, db)


# المنطق المشترك لفيد v2 (تجريبي)
async def changed_records_v2(
    kind: str, company_code: str, request: Request,
    cursor: str = Query("0:"), limit: int = Query(200, ge=1, le=500), scope: str = Query(""),
    db: AsyncSession = Depends(get_db),
):
    """EXPERIMENT. Same permission and branch filter as /changes; needs migration 007."""
    if kind not in _V2_TABLE:
        raise HTTPException(status_code=404, detail="نوع حركة غير معروف")
    from app.core import feed_v2
    from app.core.changes_v2 import feed_epoch
    from app.core.feed_v2 import parse_cursor_str, STR_DONE
    from sqlalchemy import true, text as _text
    import hashlib, json
    profile = _check_permission(request, kind, "view")
    allowed = allowed_branches_for_profile(profile)
    table, feed = _V2_TABLE[kind]
    epoch = await feed_epoch(db, feed)
    fp = hashlib.sha256(json.dumps({"co": company_code, "kind": kind, "epoch": epoch,
                                    "branches": sorted(allowed or [])}, sort_keys=True).encode()).hexdigest()[:16]
    if cursor == "latest":
        return {"invalid": False, "items": [], "has_more": False, "scope": fp, "epoch": epoch,
                "next_cursor": f"{int((await db.execute(_text('select pg_snapshot_xmin(pg_current_snapshot())::text'))).scalar()) - 1}:{STR_DONE}"}
    if scope and scope != fp:
        return {"invalid": True, "reason": "scope", "items": [], "has_more": False,
                "next_cursor": cursor, "scope": fp, "epoch": epoch}
    try:
        parse_cursor_str(cursor)
    except Exception:
        raise HTTPException(status_code=400, detail="bad cursor")
    M = CONFIG[kind][0]
    if kind == "transfers":
        visibility = (M.from_branch_code.in_(allowed) | M.to_branch_code.in_(allowed)) if allowed else true()
    else:
        visibility = M.branch_code.in_(allowed) if allowed else true()
    out = await feed_v2.fetch(
        db, M, table, company_code, cursor, limit, visibility, allowed,
        lambda d: _serialize(d, "delete" if d.is_deleted else "update"),
        lambda d: {"id": d.id, "company_code": d.company_code, "serial": d.serial, "action": "delete",
                   "tombstone": True, "is_deleted": True,
                   "updated_at": d.updated_at.isoformat() if d.updated_at else None}, str_id=True)
    out["scope"] = fp
    out["epoch"] = epoch
    return out


# مسار التغييرات منذ آخر مزامنة للعمليات التجارية
@router.get("/{kind}/changes/{company_code}")
async def changed_records(kind: str, company_code: str, request: Request, since: str, db: AsyncSession = Depends(get_db)):
    if kind not in _ROUTE_KINDS:
        raise HTTPException(status_code=404, detail="نوع حركة غير معروف")
    return await changes_kind(kind, company_code, request, since, db)


# المنطق المشترك للتغييرات منذ آخر مزامنة
async def changes_kind(kind: str, company_code: str, request: Request, since: str, db: AsyncSession):
    if kind not in CONFIG:
        raise HTTPException(status_code=404, detail="نوع حركة غير معروف")
    profile = _check_permission(request, kind, "view")
    model = CONFIG[kind][0]
    try:
        timestamp = datetime.fromisoformat(since.replace("Z", "+00:00")).replace(tzinfo=None)
    except ValueError:
        raise HTTPException(status_code=400, detail="تاريخ المزامنة غير صالح")
    stmt = select(model).where(model.company_code == company_code, model.updated_at >= timestamp)
    allowed = allowed_branches_for_profile(profile)
    if allowed:
        if kind == "transfers":
            stmt = stmt.where((model.from_branch_code.in_(allowed)) | (model.to_branch_code.in_(allowed)))
        else:
            stmt = stmt.where(model.branch_code.in_(allowed))
    result = await db.execute(stmt.order_by(model.updated_at.asc()))
    return [_serialize(record, "delete" if record.is_deleted else "update") for record in result.scalars().all()]


# نية الحذف: عميل جديد بيسمّي نسخة السجل اللي شافها قبل الحذف
class CommercialDeleteIntent(BaseModel):
    operation_id: Optional[str] = None
    base_updated_at: Optional[str] = None


# مسار حذف سجل تجاري
@router.post("/{kind}/delete/{company_code}/{record_id}")
async def delete_record(kind: str, company_code: str, record_id: str, request: Request,
                        db: AsyncSession = Depends(get_db),
                        data: Optional[CommercialDeleteIntent] = Body(default=None)):
    if kind not in _ROUTE_KINDS:
        raise HTTPException(status_code=404, detail="نوع حركة غير معروف")
    return await delete_kind(kind, company_code, record_id, request, db, data)


# المنطق المشترك لحذف سجل تجاري
async def delete_kind(kind: str, company_code: str, record_id: str, request: Request, db: AsyncSession,
                      intent: Optional[CommercialDeleteIntent] = None):
    if kind not in CONFIG:
        raise HTTPException(status_code=404, detail="نوع حركة غير معروف")
    model, _, _, event_type, branch_field = CONFIG[kind]
    profile = _check_permission(request, kind, "delete")
    await lock_save(db, ("record", kind, record_id))
    record = await db.get(model, record_id)
    if not record or record.is_deleted or record.company_code != company_code:
        raise HTTPException(status_code=404, detail="الحركة غير موجودة")
    if kind == "sales":
        linked = await db.scalar(select(func.count()).select_from(SaleReturnRecord).where(SaleReturnRecord.company_code == company_code, SaleReturnRecord.sale_id == record_id, SaleReturnRecord.is_deleted.is_(False)))
        if linked:
            raise HTTPException(status_code=400, detail="احذف المرتجعات المرتبطة بالفاتورة أولًا قبل حذفها")
    branches = [record.from_branch_code, record.to_branch_code] if kind == "transfers" else [getattr(record, branch_field)]
    _check_branches(profile, branches)
    # نسخة أصل إلزامية على الحذف للعميل الجديد: لو السجل اتعدل بعد ما المستخدم
    # شافه، الحذف بيترفض بـ409 بدل ما يمسح تعديل حد تاني.
    if intent is not None and intent.operation_id:
        if not intent.base_updated_at:
            raise HTTPException(status_code=409,
                detail="أعد تحميل الحركة قبل الحذف لتأكيد نسختها الحالية")
        try:
            if _timestamp(intent.base_updated_at) != _timestamp(record.updated_at):
                raise HTTPException(status_code=409,
                    detail="تم تعديل هذا السجل من مستخدم آخر. أعد تحميله ثم أعد الحذف")
        except ValueError:
            raise HTTPException(status_code=400, detail="تاريخ النسخة المراد حذفها غير صالح")
    record.is_deleted = True
    record.updated_at = datetime.utcnow()
    await db.commit()
    await db.refresh(record)
    serialized = _serialize(record, "delete")
    await manager.broadcast(record.company_code, {"type": event_type, "action": "delete", "data": serialized})
    return {"status": "success", "id": record_id}


# يفحص صلاحية إضافية لتصنيف ومفتاح معين
def _check_extra_permission(request: Request, category: str, key: str) -> dict:
    profile = request.state.auth_user
    if can_bypass_permissions(profile):
        return profile
    permissions = profile.get("permissions") if isinstance(profile.get("permissions"), dict) else {}
    section = permissions.get(category) if isinstance(permissions.get(category), dict) else {}
    if section.get(key) is not True:
        raise HTTPException(status_code=403, detail=f"ليس لديك صلاحية {key} في {category}")
    return profile


# مسار المبيعات القابلة للمرتجع لفاتورة معينة
@router.get("/returnable/{company_code}/{sale_id}")
async def returnable_sale(company_code: str, sale_id: str, request: Request, to_date: str | None = Query(default=None), exclude_return_id: str | None = Query(default=None), db: AsyncSession = Depends(get_db)):
    profile = request.state.auth_user
    if not can_bypass_permissions(profile):
        permissions = profile.get("permissions") if isinstance(profile.get("permissions"), dict) else {}
        sales_permissions = permissions.get("المبيعات", {}) if isinstance(permissions.get("المبيعات"), dict) else {}
        returns_permissions = permissions.get("المرتجعات", {}) if isinstance(permissions.get("المرتجعات"), dict) else {}
        can_add_return = has_section_permission(profile, "المرتجعات", "إضافة")
        can_edit_return = bool(exclude_return_id) and returns_permissions.get("تعديل") is True
        if sales_permissions.get("معاينة") is not True or not (can_add_return or can_edit_return):
            raise HTTPException(status_code=403, detail="ليس لديك صلاحية تسجيل مرتجع لهذه الفاتورة")
    sale = await db.get(SaleRecord, sale_id)
    if not sale or sale.company_code != company_code or sale.is_deleted:
        raise HTTPException(status_code=404, detail="فاتورة البيع غير موجودة")
    _check_branches(profile, [sale.branch_code])
    returns_q = select(SaleReturnRecord).where(SaleReturnRecord.company_code == company_code, SaleReturnRecord.sale_id == sale_id, SaleReturnRecord.is_deleted.is_(False))
    if exclude_return_id:
        returns_q = returns_q.where(SaleReturnRecord.id != exclude_return_id)
    returns = (await db.execute(returns_q)).scalars().all()
    remaining: dict[str, float] = {}
    for item in sale.items or []:
        code = str(item.get("code", ""))
        remaining[code] = remaining.get(code, 0.0) + float(item.get("quantity", 0) or 0)
    for returned in returns:
        for item in returned.items or []:
            code = str(item.get("code", ""))
            remaining[code] = remaining.get(code, 0.0) - float(item.get("quantity", 0) or 0)
    effective_date = to_date or sale.date
    sales = (await db.execute(select(SaleRecord).where(SaleRecord.company_code == company_code, SaleRecord.branch_code == sale.branch_code, SaleRecord.customer_code == sale.customer_code, SaleRecord.date <= effective_date, SaleRecord.is_deleted.is_(False)))).scalars().all()
    receipts = (await db.execute(select(CustomerPaymentRecord).where(CustomerPaymentRecord.company_code == company_code, CustomerPaymentRecord.branch_code == sale.branch_code, CustomerPaymentRecord.customer_code == sale.customer_code, CustomerPaymentRecord.date <= effective_date, CustomerPaymentRecord.is_deleted.is_(False)))).scalars().all()
    prior_returns_q = select(SaleReturnRecord).where(SaleReturnRecord.company_code == company_code, SaleReturnRecord.branch_code == sale.branch_code, SaleReturnRecord.customer_code == sale.customer_code, SaleReturnRecord.date <= effective_date, SaleReturnRecord.is_deleted.is_(False))
    if exclude_return_id:
        prior_returns_q = prior_returns_q.where(SaleReturnRecord.id != exclude_return_id)
    prior_returns = (await db.execute(prior_returns_q)).scalars().all()
    customer_balance = max(0.0, sum(row.due for row in sales) - sum(row.amount for row in receipts) - sum(row.credit_amount for row in prior_returns))
    return {"remaining_quantities": remaining, "customer_balance": customer_balance}


# مسار أرصدة العملاء
@router.get("/customer-balances/{company_code}")
async def customer_balances(company_code: str, request: Request, branch_code: str | None = Query(default=None), to_date: str | None = Query(default=None), db: AsyncSession = Depends(get_db)):
    profile = _check_extra_permission(request, "حسابات العملاء", "عرض الأرصدة")
    if branch_code and branch_code not in {"all", "الكل", "كل الفروع"}:
        _check_branches(profile, [branch_code])
    allowed = allowed_branches_for_profile(profile)
    sales_q = select(SaleRecord).where(SaleRecord.company_code == company_code, SaleRecord.is_deleted.is_(False))
    returns_q = select(SaleReturnRecord).where(SaleReturnRecord.company_code == company_code, SaleReturnRecord.is_deleted.is_(False))
    receipts_q = select(CustomerPaymentRecord).where(CustomerPaymentRecord.company_code == company_code, CustomerPaymentRecord.is_deleted.is_(False))
    if to_date:
        sales_q = sales_q.where(SaleRecord.date <= to_date)
        returns_q = returns_q.where(SaleReturnRecord.date <= to_date)
        receipts_q = receipts_q.where(CustomerPaymentRecord.date <= to_date)
    if branch_code and branch_code not in {"all", "الكل", "كل الفروع"}:
        sales_q = sales_q.where(SaleRecord.branch_code == branch_code)
        returns_q = returns_q.where(SaleReturnRecord.branch_code == branch_code)
        receipts_q = receipts_q.where(CustomerPaymentRecord.branch_code == branch_code)
    elif allowed:
        sales_q = sales_q.where(SaleRecord.branch_code.in_(allowed))
        returns_q = returns_q.where(SaleReturnRecord.branch_code.in_(allowed))
        receipts_q = receipts_q.where(CustomerPaymentRecord.branch_code.in_(allowed))
    sales = (await db.execute(sales_q)).scalars().all()
    returns = (await db.execute(returns_q)).scalars().all()
    receipts = (await db.execute(receipts_q)).scalars().all()
    result: dict[str, dict[str, Any]] = {}
    for row in sales:
        item = result.setdefault(row.customer_code, {"customer_code": row.customer_code, "customer_name": row.customer_name, "balance": 0.0})
        item["balance"] += row.due
    for row in receipts:
        item = result.setdefault(row.customer_code, {"customer_code": row.customer_code, "customer_name": row.customer_name, "balance": 0.0})
        item["balance"] -= row.amount
    for row in returns:
        item = result.setdefault(row.customer_code, {"customer_code": row.customer_code, "customer_name": row.customer_name, "balance": 0.0})
        item["balance"] -= row.credit_amount
    return [dict(item, balance=max(0.0, round(item["balance"], 2))) for item in result.values() if item["balance"] > 0.005]


# مسار أرصدة النقدية
@router.get("/cash-balances/{company_code}")
async def cash_balances(company_code: str, request: Request, branch_code: str | None = Query(default=None), to_date: str | None = Query(default=None), db: AsyncSession = Depends(get_db)):
    profile = _check_extra_permission(request, "أرصدة خزائن المبيعات", "معاينة")
    if branch_code and branch_code not in {"all", "الكل", "كل الفروع"}:
        _check_branches(profile, [branch_code])
    allowed = allowed_branches_for_profile(profile)
    result: dict[str, float] = {}
    sources = [
        (SaleRecord, "payments"), (SaleReturnRecord, "payments"), (CustomerPaymentRecord, "payments"),
    ]
    for model, field in sources:
        stmt = select(model).where(model.company_code == company_code, model.is_deleted.is_(False))
        if to_date:
            stmt = stmt.where(model.date <= to_date)
        if branch_code and branch_code not in {"all", "الكل", "كل الفروع"}:
            stmt = stmt.where(model.branch_code == branch_code)
        elif allowed:
            stmt = stmt.where(model.branch_code.in_(allowed))
        rows = (await db.execute(stmt)).scalars().all()
        sign = -1 if model is SaleReturnRecord else 1
        for row in rows:
            for payment in getattr(row, field) or []:
                name = str(payment.get("treasury", ""))
                if name:
                    result[name] = result.get(name, 0.0) + sign * float(payment.get("amount", 0) or 0)
    return [{"treasury": key, "balance": round(value, 2)} for key, value in result.items()]


# مسار أحداث حركة المخزون من العمليات التجارية
@router.get("/stock-events/{company_code}")
async def stock_events(company_code: str, request: Request, db: AsyncSession = Depends(get_db)):
    profile = request.state.auth_user
    if not can_bypass_permissions(profile):
        permissions = profile.get("permissions") if isinstance(profile.get("permissions"), dict) else {}
        stock_permissions = permissions.get("رصيد المخزون", {}) if isinstance(permissions.get("رصيد المخزون"), dict) else {}
        operational = any(
            has_section_permission(profile, category, key)
            for category, key in (("المبيعات", "إضافة"), ("المرتجعات", "إضافة"), ("التحويلات المخزنية", "إضافة"))
        )
        if stock_permissions.get("معاينة") is not True and not operational:
            raise HTTPException(status_code=403, detail="ليس لديك صلاحية عرض رصيد المخزون")
    allowed = allowed_branches_for_profile(profile)
    output: list[dict[str, Any]] = []
    for model, kind, branch_attr, store_attr, sign in (
        (SaleRecord, "sale", "branch_code", "store_code", -1),
        (SaleReturnRecord, "return", "branch_code", "store_code", 1),
    ):
        stmt = select(model).where(model.company_code == company_code, model.is_deleted.is_(False))
        if allowed:
            stmt = stmt.where(getattr(model, branch_attr).in_(allowed))
        for row in (await db.execute(stmt)).scalars().all():
            output.append({"id": row.id, "company_code": company_code, "branch_code": getattr(row, branch_attr), "store_code": getattr(row, store_attr), "date": row.date, "event_type": kind, "positive": sign > 0, "items": [{"code": item.get("code"), "quantity": item.get("quantity", 0)} for item in row.items or []]})
    transfer_stmt = select(StockTransferRecord).where(StockTransferRecord.company_code == company_code, StockTransferRecord.is_deleted.is_(False))
    if allowed:
        transfer_stmt = transfer_stmt.where((StockTransferRecord.from_branch_code.in_(allowed)) | (StockTransferRecord.to_branch_code.in_(allowed)))
    for row in (await db.execute(transfer_stmt)).scalars().all():
        items = [{"code": item.get("code"), "quantity": item.get("quantity", 0)} for item in row.items or []]
        for branch, store, event_type, positive in (
            (row.from_branch_code, row.from_store_code, "transfer_out", False),
            (row.to_branch_code, row.to_store_code, "transfer_in", True),
        ):
            if allowed and branch not in allowed:
                continue
            output.append({"id": f"{row.id}:{event_type}", "company_code": company_code, "branch_code": branch, "store_code": store, "date": row.date, "event_type": event_type, "positive": positive, "items": items})
    return output
