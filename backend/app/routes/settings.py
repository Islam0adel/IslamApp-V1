# backend/app/routes/settings.py
from fastapi import APIRouter, Depends, HTTPException, Request
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy import select

from app.core.database import get_db
from app.core.models import (
    AuditLog,
    CodingRecord,
    CompanyCodeDefaults,
    PriceType,
)
from app.core.items_store import (
    ITEM_CATEGORY,
    add_or_reactivate_item,
    list_items,
    visible_prices,
)
from app.core.permissions import (
    require_any_section_permission,
    require_section_permission,
)

# قراءة التكويد من الإعدادات: نفس مستهلكي الكتالوج في coding.py
# صلاحيات قراءة الأكواد من الإعدادات
_GET_CODES_VIEW_CHECKS = [
    ("التكويد", "معاينة"),
    ("حركة الخزينة", "المعاينة"), ("حركة الخزينة", "ادخال اذون"),
    ("المشتريات", "معاينة"), ("المشتريات", "اضافة"),
    ("تسويات الموردين", "معاينة"), ("تسويات الموردين", "إضافة"),
    ("حركة الجرد", "معاينة"), ("حركة الجرد", "اضافة"),
    ("المبيعات", "معاينة"), ("المبيعات", "إضافة"),
    ("المرتجعات", "معاينة"), ("المرتجعات", "إضافة"),
    ("حسابات العملاء", "معاينة"), ("حسابات العملاء", "إضافة تحصيل"),
    ("التحويلات المخزنية", "معاينة"), ("التحويلات المخزنية", "إضافة"),
    ("رصيد المخزون", "معاينة"),
    ("أرصدة خزائن المبيعات", "معاينة"),
    ("التقارير", "تقرير المبيعات"),
    ("الموارد البشرية", "canOpenAttendancePage"),
    ("الموارد البشرية", "canViewEmployees"),
    ("الموارد البشرية", "canManageEmployees"),
]
from app.core.sync import manager
from app.core import price_types as price_types_core
from app.core.price_types import PriceTypeError

# اسم تصنيف صلاحيات التكويد
_CATEGORY = "التكويد"

# نفس خريطة coding.py: القسم → مفتاح صلاحية الإضافة
_ADD_PERMISSION_BY_CATEGORY = {
    "stores": "اضافة مخزن",
    "branches": "اضافة فرع",
    "safes": "اضافة خزينة",
    "suppliers": "اضافة مورد",
    "customers": "اضافة عملاء",
    "payment_methods": "اضافة طرق دفع",
    "banks": "اضافة بنك",
}

# الفئات الصالحة فعلاً عند العميل (coding_service.categories)
_VALID_CATEGORIES = {
    "safes", "types", "branches", "stores",
    "suppliers", "customers", "payment_methods", "items",
}

from typing import Optional

from pydantic import BaseModel

import datetime
import uuid

# راوتر الإعدادات
router = APIRouter()


# ============================================================
# Model
# ============================================================


# نموذج بيانات إضافة كود جديد
class CodingItem(BaseModel):
    category: str
    code: str
    name: str
    company_code: str


# ============================================================
# 1. إضافة تكويد
#    مستخدم في الإعدادات
# ============================================================


# مسار إضافة كود جديد للإعدادات
@router.post("/add-code")
async def add_coding_item(
    item: CodingItem,
    request: Request,
    db: AsyncSession = Depends(get_db),
):
    # نفس منطق الواجهة: فئة غير صالحة = رفض، وصالحة بلا مفتاح خاص
    # (items/types) تستخدم حق الإضافة العام "اضافة صنف"
    if item.category not in _VALID_CATEGORIES:
        raise HTTPException(status_code=403, detail="فئة تكويد غير معروفة")
    _permission_key = _ADD_PERMISSION_BY_CATEGORY.get(
        item.category, "اضافة صنف"
    )
    require_section_permission(request, _CATEGORY, _permission_key)

    # الأصناف في جدولها المستقل: نفس مسار الإعدادات يكتب هناك
    if item.category == ITEM_CATEGORY:
        return await add_or_reactivate_item(
            db, item.company_code, item.code, item.name
        )

    try:
        # ------------------------------------------------------
        # البحث عن الكود حتى لو كان Soft Deleted
        # ------------------------------------------------------

        stmt = (
            select(CodingRecord)
            .where(
                CodingRecord.company_code
                == item.company_code,

                CodingRecord.category
                == item.category,

                CodingRecord.code
                == item.code,
            )
        )

        result = await db.execute(stmt)

        existing = result.scalar_one_or_none()

        # ------------------------------------------------------
        # لو موجود
        # ------------------------------------------------------

        if existing:

            # لو موجود لكنه محذوف
            # نعيد تفعيله بدل إنشاء سجل جديد
            if existing.is_deleted:
                existing.name = item.name

                existing.type = ""

                existing.barcode = ""

                existing.wholesale_price = 0.0
                existing.selling_price = 0.0
                existing.profit_margin = 0.0
                existing.profit_percent = 0.0
                # خط الأساس كان يصفّر السعر عند إعادة التفعيل،
                # فالصنف العائد بلا سعر معروف: يُوسَم "غير محدد"
                # حتى يحدده صاحب الحق (لا إبطال لسعر قائم).
                # الأصناف بتتحوّل لجدولها قبل هنا، فمافيش قسم بيوصل
                # للنقطة دي بعلامة تكلفة: القيمة false صريحة.
                existing.cost_pending = False

                existing.is_deleted = False

                existing.updated_at = (
                    datetime.datetime.utcnow()
                )

                await db.commit()
                await db.refresh(existing)

                # ------------------------------------------------
                # WebSocket
                # ------------------------------------------------

                await manager.broadcast(
                    item.company_code,
                    {
                        "type": "coding",
                        "action": "insert",
                        "data": {
                            "id": existing.id,
                            "company_code":
                                existing.company_code,
                            "category":
                                existing.category,
                            "code":
                                existing.code,
                            "name":
                                existing.name,
                            "type":
                                existing.type,
                            "barcode":
                                existing.barcode,
                            "wholesale_price":
                                existing.wholesale_price,
                            "selling_price":
                                existing.selling_price,
                            "profit_margin":
                                existing.profit_margin,
                            "profit_percent":
                                existing.profit_percent,
                            "updated_at": (
                                existing.updated_at.isoformat()
                                if existing.updated_at
                                else None
                            ),
                            "is_deleted": False,
                        },
                    },
                )

                return {
                    "status": "success",
                    "message": (
                        f"تم إعادة تفعيل "
                        f"{item.name} بنجاح"
                    ),
                    "action": "insert",
                }

            # موجود وغير محذوف
            raise HTTPException(
                status_code=400,
                detail=(
                    "هذا الكود موجود بالفعل "
                    "في هذا القسم"
                ),
            )

        # ------------------------------------------------------
        # إضافة سجل جديد
        # ------------------------------------------------------

        new_record = CodingRecord(
            company_code=item.company_code,
            category=item.category,
            code=item.code,
            name=item.name,

            type="",

            barcode="",

            wholesale_price=0.0,
            selling_price=0.0,

            profit_margin=0.0,
            profit_percent=0.0,

            # لا مدخل سعر في هذه النقطة إطلاقاً (الأصناف بتتحوّل
            # لجدولها قبل هنا) فمافيش قسم بيوصل بعلامة تكلفة.
            cost_pending=False,

            updated_at=datetime.datetime.utcnow(),

            is_deleted=False,
        )

        db.add(new_record)

        await db.commit()

        await db.refresh(new_record)

        # ------------------------------------------------------
        # Broadcast
        # ------------------------------------------------------

        await manager.broadcast(
            item.company_code,
            {
                "type": "coding",
                "action": "insert",
                "data": {
                    "id": new_record.id,
                    "company_code":
                        new_record.company_code,
                    "category":
                        new_record.category,
                    "code":
                        new_record.code,
                    "name":
                        new_record.name,
                    "type":
                        new_record.type,
                    "barcode":
                        new_record.barcode,
                    "wholesale_price":
                        new_record.wholesale_price,
                    "selling_price":
                        new_record.selling_price,
                    "profit_margin":
                        new_record.profit_margin,
                    "profit_percent":
                        new_record.profit_percent,
                    "updated_at": (
                        new_record.updated_at.isoformat()
                        if new_record.updated_at
                        else None
                    ),
                    "is_deleted": False,
                },
            },
        )

        return {
            "status": "success",
            "message": (
                f"تم إضافة {item.name} بنجاح"
            ),
            "action": "insert",
        }

    except HTTPException:
        raise

    except Exception as e:
        await db.rollback()

        raise HTTPException(
            status_code=500,
            detail=str(e),
        )


# ============================================================
# 2. جلب قائمة التكويدات
#
# المحذوف لا يظهر
# ============================================================


# مسار قراءة أكواد تصنيف معين
@router.get("/get-codes/{company_code}/{category}")
async def get_coding_items(
    company_code: str,
    category: str,
    request: Request,
    db: AsyncSession = Depends(get_db),
):
    _profile = request.state.auth_user
    from app.core.auth_middleware import _effective_role
    if _effective_role(_profile) != "super_admin" and str(
        _profile.get("company_code", "")
    ) != str(company_code):
        raise HTTPException(status_code=403, detail="غير مصرح لهذه الشركة")
    require_any_section_permission(request, _GET_CODES_VIEW_CHECKS)

    # الأصناف تُقرأ من جدولها المستقل (نفس شكل الرد: كود واسم)
    if category == ITEM_CATEGORY:
        rows = await list_items(
            db, company_code, visible_prices(_profile)
        )
        return [{"code": row["code"], "name": row["name"]} for row in rows]

    try:
        stmt = (
            select(CodingRecord)
            .where(
                CodingRecord.company_code
                == company_code,

                CodingRecord.category
                == category,

                CodingRecord.is_deleted.is_(False),
            )
            .order_by(
                CodingRecord.code
            )
        )

        result = await db.execute(stmt)

        docs = result.scalars().all()

        items = [
            {
                "code": doc.code,
                "name": doc.name,
            }
            for doc in docs
        ]

        return items

    except Exception as e:
        raise HTTPException(
            status_code=500,
            detail=str(e),
        )


# ============================================================
# إعدادات الكود الافتراضي (لكل شركة، على السيرفر)
# ============================================================

# قسم صلاحيات الكود الافتراضي ومفتاحاه
CODE_DEFAULTS_CATEGORY = "الكود الافتراضى"
CODE_DEFAULTS_VIEW_KEY = "إظهار الكود الافتراضى"
CODE_DEFAULTS_EDIT_KEY = "تعديل الكود الافتراضى"

# قسم صلاحيات تكويد التسعير ومفتاحاه
PRICE_TYPES_CATEGORY = "تكويد التسعير"
PRICE_TYPES_VIEW_KEY = "إظهار تكويد التسعير"
PRICE_TYPES_EDIT_KEY = "تعديل تكويد التسعير"

# القيم الافتراضية لو الشركة لسه مالهاش صف
_CODE_DEFAULTS_FALLBACK = {
    "prefix": "2001",
    "item_digits": 5,
    "weight_digits": 5,
    "reserved_digits": 1,
    "decimals": 3,
    "default_unit": "قطعة",
}

# الوحدة الافتراضية المسموح بها: قطعة/كيلو فقط، وأي قيمة تانية ترجع لـ«قطعة»
VALID_UNITS = ("قطعة", "كيلو")


def normalize_default_unit(raw) -> str:
    """يرجّع الوحدة من قيمة محفوظة: «كيلو»/«وزن» ← كيلو، وغير كده ← قطعة."""
    value = str(raw or "").strip()
    if value in ("كيلو", "وزن"):
        return "كيلو"
    return "قطعة"


# نموذج الكتابة: نفس الحقول الخمسة
class CodeDefaultsPayload(BaseModel):
    prefix: str
    item_digits: int
    weight_digits: int
    reserved_digits: int
    decimals: int
    default_unit: str = "قطعة"


# نماذج تكويد التسعير
class PriceTypePayload(BaseModel):
    name: str


class PriceTypeUpdatePayload(BaseModel):
    name: Optional[str] = None
    is_active: Optional[bool] = None
    sort_order: Optional[int] = None


# يتحقق من الشركة المطلوبة مقابل حساب المستخدم
def _require_same_company(request: Request, company_code: str) -> None:
    from app.core.auth_middleware import _effective_role
    profile = getattr(request.state, "auth_user", {}) or {}
    if _effective_role(profile) != "super_admin" and str(
        profile.get("company_code", "")
    ) != str(company_code):
        raise HTTPException(status_code=403, detail="غير مصرح لهذه الشركة")


# يحوّل الصف إلى رد
def _code_defaults_response(row) -> dict:
    if row is None:
        return {**_CODE_DEFAULTS_FALLBACK, "exists": False}
    return {
        "prefix": row.prefix,
        "item_digits": row.item_digits,
        "weight_digits": row.weight_digits,
        "reserved_digits": row.reserved_digits,
        "decimals": row.decimals,
        "default_unit": normalize_default_unit(
            getattr(row, "default_unit", None)),
        "exists": True,
        "updated_by": row.updated_by or "",
    }


# يقرأ إعدادات الكود الافتراضي للشركة
@router.get("/code-defaults/{company_code}")
async def get_code_defaults(
    company_code: str,
    request: Request,
    db: AsyncSession = Depends(get_db),
):
    _require_same_company(request, company_code)
    require_section_permission(request, CODE_DEFAULTS_CATEGORY, CODE_DEFAULTS_VIEW_KEY)
    row = await db.get(CompanyCodeDefaults, company_code)
    return _code_defaults_response(row)


# يكتب إعدادات الكود الافتراضي ويبثّها لكل أجهزة الشركة
@router.put("/code-defaults/{company_code}")
async def put_code_defaults(
    company_code: str,
    body: CodeDefaultsPayload,
    request: Request,
    db: AsyncSession = Depends(get_db),
):
    _require_same_company(request, company_code)
    profile = require_section_permission(
        request, CODE_DEFAULTS_CATEGORY, CODE_DEFAULTS_EDIT_KEY
    )

    prefix = str(body.prefix or "").strip()
    if not prefix.isdigit() or not (1 <= len(prefix) <= 20):
        raise HTTPException(status_code=400, detail="بادئة الشركة لازم تكون أرقام (1-20)")
    for name, value in (
        ("item_digits", body.item_digits),
        ("weight_digits", body.weight_digits),
        ("reserved_digits", body.reserved_digits),
    ):
        if not (1 <= int(value) <= 8):
            raise HTTPException(status_code=400, detail=f"{name} لازم يكون بين 1 و8")
    if not (0 <= int(body.decimals) <= 6):
        raise HTTPException(status_code=400, detail="decimals لازم يكون بين 0 و6")

    row = await db.get(CompanyCodeDefaults, company_code)
    before = _code_defaults_response(row)
    if row is None:
        row = CompanyCodeDefaults(company_code=company_code)
        db.add(row)
    row.prefix = prefix
    row.item_digits = int(body.item_digits)
    row.weight_digits = int(body.weight_digits)
    row.reserved_digits = int(body.reserved_digits)
    row.decimals = int(body.decimals)
    row.default_unit = normalize_default_unit(
        getattr(body, "default_unit", None))
    row.updated_by = str(profile.get("email", "") or "")
    await db.commit()
    await db.refresh(row)

    # سجل تدقيق: مين غيّر الكود الافتراضي وإيه القيم قبل وبعد
    try:
        db.add(AuditLog(
            event_id=str(uuid.uuid4()),
            company_code=str(company_code),
            branch_code="",
            actor_uid=str(profile.get("uid", "") or ""),
            actor_email=str(profile.get("email", "") or ""),
            actor_name=str(profile.get("name", "") or ""),
            section=CODE_DEFAULTS_CATEGORY,
            action="update",
            entity_id=str(company_code),
            details={
                "before": {k: before.get(k) for k in _CODE_DEFAULTS_FALLBACK},
                "after": {
                    "prefix": row.prefix,
                    "item_digits": row.item_digits,
                    "weight_digits": row.weight_digits,
                    "reserved_digits": row.reserved_digits,
                    "decimals": row.decimals,
                    "default_unit": row.default_unit,
                },
            },
        ))
        await db.commit()
    except Exception as exc:  # noqa: BLE001 - السجل ما يوقفش الحفظ
        print(f"⚠️ تعذر حفظ سجل تدقيق الكود الافتراضي | {exc}")

    payload = _code_defaults_response(row)
    await manager.broadcast(company_code, {
        "type": "code_defaults",
        "action": "update",
        "suppress_notification": True,
        "data": {"company_code": company_code, **payload},
    })
    return payload


# ============================================================
# تكويد التسعير: أنواع الأسعار + السعر المعروض لكل صفحة
# ============================================================

def _price_type_json(row) -> dict:
    return {
        "id": row.id,
        "key": row.key,
        "name": row.name,
        "sort_order": row.sort_order,
        "is_active": bool(row.is_active),
        "is_locked": bool(row.is_locked),
    }


async def _price_types_payload(db, company_code: str) -> dict:
    """أنواع التسعير بس. «السعر المعروض» بقى لكل مستخدم في بروفايل
    صلاحياته (price_display) — مصدر واحد، مفيش نسخة شركة هنا."""
    rows = await price_types_core.ensure_price_types(db, company_code)
    return {
        "company_code": company_code,
        "types": [_price_type_json(row) for row in rows],
        "max_types": price_types_core.MAX_TYPES,
        "sections": list(price_types_core.DISPLAY_SECTIONS),
    }


# يقرأ أنواع التسعير وإعداد العرض للشركة
@router.get("/price-types/{company_code}")
async def get_price_types(
    company_code: str,
    request: Request,
    db: AsyncSession = Depends(get_db),
):
    _require_same_company(request, company_code)
    require_section_permission(request, PRICE_TYPES_CATEGORY, PRICE_TYPES_VIEW_KEY)
    return await _price_types_payload(db, company_code)


# يضيف نوع تسعير جديد
@router.post("/price-types/{company_code}")
async def post_price_type(
    company_code: str,
    body: PriceTypePayload,
    request: Request,
    db: AsyncSession = Depends(get_db),
):
    _require_same_company(request, company_code)
    profile = require_section_permission(
        request, PRICE_TYPES_CATEGORY, PRICE_TYPES_EDIT_KEY)
    try:
        await price_types_core.add_price_type(db, company_code, body.name)
    except PriceTypeError as exc:
        raise HTTPException(status_code=400, detail=str(exc))
    payload = await _price_types_payload(db, company_code)
    await _broadcast_price_types(company_code, payload, profile)
    return payload


# يعدّل نوع تسعير (اسم/تفعيل/ترتيب)
@router.put("/price-types/{company_code}/{type_id}")
async def put_price_type(
    company_code: str,
    type_id: int,
    body: PriceTypeUpdatePayload,
    request: Request,
    db: AsyncSession = Depends(get_db),
):
    _require_same_company(request, company_code)
    profile = require_section_permission(
        request, PRICE_TYPES_CATEGORY, PRICE_TYPES_EDIT_KEY)
    try:
        await price_types_core.update_price_type(
            db, company_code, type_id,
            name=body.name,
            is_active=body.is_active,
            sort_order=body.sort_order,
        )
    except PriceTypeError as exc:
        raise HTTPException(status_code=400, detail=str(exc))
    payload = await _price_types_payload(db, company_code)
    await _broadcast_price_types(company_code, payload, profile)
    return payload


# يحذف نوع تسعير غير مقفول وغير مستخدم
@router.delete("/price-types/{company_code}/{type_id}")
async def delete_price_type(
    company_code: str,
    type_id: int,
    request: Request,
    db: AsyncSession = Depends(get_db),
):
    _require_same_company(request, company_code)
    profile = require_section_permission(
        request, PRICE_TYPES_CATEGORY, PRICE_TYPES_EDIT_KEY)
    try:
        await price_types_core.delete_price_type(db, company_code, type_id)
    except PriceTypeError as exc:
        raise HTTPException(status_code=400, detail=str(exc))
    payload = await _price_types_payload(db, company_code)
    await _broadcast_price_types(company_code, payload, profile)
    return payload


# بث أنواع التسعير لكل أجهزة الشركة (حمولة صغيرة، بدون أي أسعار أصناف)
async def _broadcast_price_types(company_code: str, payload: dict, profile: dict) -> None:
    try:
        await manager.broadcast(company_code, {
            "type": "price_types",
            "action": "update",
            "suppress_notification": True,
            "data": dict(payload),
        })
    except Exception as exc:  # noqa: BLE001 - البث ما يوقفش الحفظ
        print(f"⚠️ تعذر بث أنواع التسعير | {exc}")
