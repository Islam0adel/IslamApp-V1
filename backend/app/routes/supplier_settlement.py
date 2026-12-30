# backend/app/routes/supplier_settlement.py
from fastapi import APIRouter, Depends, HTTPException, Query, Request
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy import select, desc
from sqlalchemy.exc import IntegrityError

from app.core.auth_middleware import allowed_branches_for_profile
from app.core.database import get_db
from app.core.permissions import require_any_section_permission
from app.core.auth_middleware import allowed_branches_for_profile
from app.core.models import SupplierSettlementRecord, Transaction
from app.core.schemas import SupplierSettlementModel
from app.core.sync import manager
from app.core.save_locks import lock_save

from typing import Optional
import datetime
import logging

# راوتر تسويات الموردين
router = APIRouter()


_CATEGORY = "تسويات الموردين"


# يتأكد إن المستخدم عنده أي صلاحية من المفاتيح المطلوبة
def _require_any(request: Request, keys):
    return require_any_section_permission(
        request, [(_CATEGORY, key) for key in keys]
    )


# يتحقق إن الفرع مسموح للمستخدم
def _check_branch(profile: dict, branch_code) -> None:
    allowed = allowed_branches_for_profile(profile)
    if allowed and branch_code and str(branch_code) not in allowed:
        raise HTTPException(
            status_code=403,
            detail="ليس لديك صلاحية على هذا الفرع",
        )


# ضبط تسجيل الأحداث (logger) للملف
logger = logging.getLogger(__name__)


# ============================================================
# Helper
# ============================================================


# يحوّل التسوية إلى JSON
def serialize_settlement(
    doc: SupplierSettlementRecord,
    action: str | None = None,
):
    data = {
        "doc_id": str(doc.id),
        "client_ref": doc.client_ref,
        "company_code": doc.company_code,
        "branch_code": doc.branch_code,
        "serial": doc.serial,
        "date": doc.date,
        "supplier_name": doc.supplier_name,
        "payment_method": doc.payment_method,
        "treasury": doc.treasury,
        "amount": doc.amount,
        "statement": doc.statement,
        "employee": doc.employee,
        "link_id": doc.link_id,
        "updated_at": (
            doc.updated_at.isoformat()
            if doc.updated_at
            else None
        ),
        "is_deleted": bool(doc.is_deleted),
    }

    if action is not None:
        data["action"] = action

    return data


# ============================================================
# 1. حفظ / تعديل تسوية
# ============================================================


# مسار حفظ تسوية مورد (إضافة أو تعديل)
@router.post("/save")
async def save_settlement(
    request: Request,
    data: SupplierSettlementModel,
    db: AsyncSession = Depends(get_db),
):
    _profile = _require_any(request, ["إضافة", "تعديل"])
    _check_branch(_profile, data.branch_code)

    try:
        resources = [("sequence", "settlement", data.company_code, data.branch_code)]
        if data.add_to_daily or data.unlink_daily:
            resources.append(("sequence", "journal", data.company_code, data.branch_code or "1"))
        await lock_save(db, *resources)
        linked_transaction = None
        transaction_created = False
        doc_id_int = None

        # ------------------------------------------------------
        # doc_id
        # ------------------------------------------------------

        if data.doc_id:
            try:
                doc_id_int = int(data.doc_id)
            except (ValueError, TypeError):
                raise HTTPException(
                    status_code=400,
                    detail="doc_id غير صالح",
                )

        # مرجع العملية من العميل: إعادة رفع نفس العملية (رد ضاع) تُطابق سجلها
        client_ref = (data.client_ref or "").strip() or None
        resolved_from_ref = False

        # ------------------------------------------------------
        # التحقق من المبلغ
        # ------------------------------------------------------

        if data.amount <= 0:
            raise HTTPException(
                status_code=400,
                detail="مبلغ التسوية يجب أن يكون أكبر من صفر",
            )

        # ------------------------------------------------------
        # البحث عن السجل
        # ------------------------------------------------------

        existing = None

        if doc_id_int:
            stmt = (
                select(SupplierSettlementRecord)
                .where(
                    SupplierSettlementRecord.id == doc_id_int,
                    SupplierSettlementRecord.company_code
                    == data.company_code,
                )
            )

            result = await db.execute(stmt)
            existing = result.scalar_one_or_none()

            if not existing:
                raise HTTPException(
                    status_code=404,
                    detail="التسوية غير موجودة",
                )

        if existing is None and client_ref:
            # نفس العملية سبق ووصلت وحُفظت (الرد ضاع): نكمل على سجلها نفسه
            existing = await db.scalar(
                select(SupplierSettlementRecord).where(
                    SupplierSettlementRecord.company_code == data.company_code,
                    SupplierSettlementRecord.client_ref == client_ref,
                )
            )
            resolved_from_ref = existing is not None

        if data.link_id:
            linked_result = await db.execute(select(SupplierSettlementRecord).where(
                SupplierSettlementRecord.company_code == data.company_code,
                SupplierSettlementRecord.link_id == data.link_id,
            ))
            existing = linked_result.scalar_one_or_none() or existing

        # ------------------------------------------------------
        # UPDATE
        # ------------------------------------------------------

        # Resolve the action from the server lookup, not a client action flag.
        _require_any(request, ["تعديل" if (existing is not None and not resolved_from_ref) else "إضافة"])

        if existing:
            # الفرع المخزَّن أيضاً: منع تعديل/نقل سجل فرع غير مسموح
            _check_branch(_profile, existing.branch_code)
            existing.branch_code = data.branch_code
            # رقم التسوية الموجودة ثابت: التعديل لا يعيد ترقيم سجل سبق
            # تسجيله (قرار المالك ٢٠٢٦-١٢-٣٠). يتعبّأ فقط لو السجل
            # بلا رقم أصلًا.
            if (
                (not existing.serial or existing.serial <= 0)
                and data.serial
                and data.serial > 0
                and not resolved_from_ref
            ):
                existing.serial = data.serial
            if client_ref and not existing.client_ref:
                existing.client_ref = client_ref
            existing.date = data.date
            existing.supplier_name = data.supplier_name
            existing.payment_method = data.payment_method
            existing.treasury = data.treasury
            existing.amount = data.amount
            existing.statement = data.statement
            existing.employee = data.employee

            existing.updated_at = datetime.datetime.utcnow()

            was_deleted = bool(existing.is_deleted)

            existing.is_deleted = False

            action = (
                "insert"
                if was_deleted
                else "update"
            )

            record = existing

        # ------------------------------------------------------
        # INSERT
        # ------------------------------------------------------

        else:
            serial = data.serial
            if serial <= 0:
                last = await db.execute(select(SupplierSettlementRecord).where(
                    SupplierSettlementRecord.company_code == data.company_code,
                    SupplierSettlementRecord.branch_code == data.branch_code,
                ).order_by(desc(SupplierSettlementRecord.serial)).limit(1))
                last_record = last.scalar_one_or_none()
                serial = (last_record.serial + 1) if last_record else 1
            record = SupplierSettlementRecord(
                client_ref=client_ref,
                company_code=data.company_code,
                branch_code=data.branch_code,
                serial=serial,
                date=data.date,
                supplier_name=data.supplier_name,
                payment_method=data.payment_method,
                treasury=data.treasury,
                amount=data.amount,
                statement=data.statement,
                employee=data.employee,
                link_id=data.link_id if data.add_to_daily else None,
                updated_at=datetime.datetime.utcnow(),
                is_deleted=False,
            )

            db.add(record)
            action = "insert"

        if data.add_to_daily:
            if not data.link_id and getattr(record, "link_id", None):
                # نفس العملية أُعيد رفعها: نفس ربط اليومية، فلا تتكرر الحركة
                data.link_id = record.link_id
            if not data.link_id:
                import uuid
                data.link_id = uuid.uuid4().hex
            record.link_id = data.link_id
            q = await db.execute(select(Transaction).where(
                Transaction.company_code == data.company_code,
                Transaction.link_id == data.link_id,
            ))
            linked_transaction = q.scalar_one_or_none()
            if linked_transaction is None:
                last_tx = await db.execute(select(Transaction).where(
                    Transaction.company_code == data.company_code,
                    Transaction.branch_code == data.branch_code,
                ).order_by(desc(Transaction.serial)).limit(1))
                latest = last_tx.scalar_one_or_none()
                linked_transaction = Transaction(
                    company_code=data.company_code, branch_code=data.branch_code,
                    serial=(latest.serial + 1) if latest else 1,
                    treasury=data.treasury, amount=data.amount, statement=data.statement,
                    category="بضاعة", date=data.date, type="صادر", employee=data.employee,
                    link_id=data.link_id, supplier_name=data.supplier_name, is_deleted=False,
                )
                db.add(linked_transaction)
                transaction_created = True
            else:
                _check_branch(_profile, linked_transaction.branch_code)
                linked_transaction.branch_code = data.branch_code
                linked_transaction.treasury = data.treasury
                linked_transaction.amount = data.amount
                linked_transaction.statement = data.statement
                linked_transaction.category = "بضاعة"
                linked_transaction.date = data.date
                linked_transaction.type = "صادر"
                linked_transaction.employee = data.employee
                linked_transaction.supplier_name = data.supplier_name
                linked_transaction.is_deleted = False
        elif data.unlink_daily and data.link_id:
            q = await db.execute(select(Transaction).where(
                Transaction.company_code == data.company_code,
                Transaction.link_id == data.link_id,
                Transaction.is_deleted.is_(False),
            ))
            linked_transaction = q.scalar_one_or_none()
            if linked_transaction is not None:
                _check_branch(_profile, linked_transaction.branch_code)
                linked_transaction.is_deleted = True
                linked_transaction.updated_at = datetime.datetime.utcnow()
            record.link_id = None

        # ------------------------------------------------------
        # Commit
        # ------------------------------------------------------

        try:
            await db.commit()
            await db.refresh(record)
            if linked_transaction is not None:
                await db.refresh(linked_transaction)

        except IntegrityError as e:
            # تعارض قيد فريد = رفض نهائي مفهوم (409) لا خطأ 500 يُعاد للأبد.
            await db.rollback()

            logger.warning(
                f"تعارض حفظ التسوية: {e}"
            )

            raise HTTPException(
                status_code=409,
                detail=(
                    "تعارض مع تسوية أو حركة أخرى: رقم التسوية مستخدم "
                    "بالفعل. أعد تحميل البيانات ثم أعد المحاولة."
                ),
            )

        except Exception as e:
            await db.rollback()

            logger.error(
                f"خطأ في حفظ التسوية: {e}",
                exc_info=True,
            )

            raise HTTPException(
                status_code=500,
                detail=f"فشل حفظ التسوية: {str(e)}",
            )

        # ------------------------------------------------------
        # WebSocket Broadcast
        # ------------------------------------------------------

        try:
            await manager.broadcast(
                data.company_code,
                {
                    "type": "settlement",
                    "action": action,
                    "data": serialize_settlement(
                        record,
                        action=action,
                    ),
                },
            )

        except Exception as e:
            logger.warning(
                f"فشل بث تسوية المورد: {e}"
            )

        if linked_transaction is not None:
            if linked_transaction.is_deleted:
                from app.routes.transactions import serialize_transaction
                await manager.broadcast(data.company_code, {"type": "transaction", "action": "delete", "data": serialize_transaction(linked_transaction, action="delete"), "suppress_notification": True})
            else:
                from app.routes.transactions import serialize_transaction
                await manager.broadcast(data.company_code, {"type": "transaction", "action": "insert" if transaction_created else "update", "data": serialize_transaction(linked_transaction), "suppress_notification": True})

        # ------------------------------------------------------
        # Response
        # ------------------------------------------------------

        return {
            "status": "success",
            "doc_id": str(record.id),
            "serial": record.serial,
            "linked_transaction": (
                __import__("app.routes.transactions", fromlist=["serialize_transaction"]).serialize_transaction(linked_transaction)
                if linked_transaction is not None else None
            ),
            "action": action,
        }

    except HTTPException:
        raise

    except IntegrityError as e:
        await db.rollback()

        logger.warning(
            f"تعارض حفظ التسوية (خارج الكوميت): {e}"
        )

        raise HTTPException(
            status_code=409,
            detail=(
                "تعارض مع تسوية أو حركة أخرى: رقم التسوية مستخدم "
                "بالفعل. أعد تحميل البيانات ثم أعد المحاولة."
            ),
        )

    except Exception as e:
        await db.rollback()

        logger.error(
            f"خطأ غير متوقع في save_settlement: {e}",
            exc_info=True,
        )

        raise HTTPException(
            status_code=500,
            detail=str(e),
        )


# ============================================================
# 2. جلب التسويات
# ============================================================


# مسار قائمة تسويات الموردين
@router.get("/list/{company_code}")
async def list_settlements(
    request: Request,
    company_code: str,
    branch_code: Optional[str] = Query(None),
    supplier_name: Optional[str] = Query(None),
    start_date: Optional[str] = Query(None),
    end_date: Optional[str] = Query(None),
    db: AsyncSession = Depends(get_db),
):
    _profile = _require_any(request, ["معاينة", "إضافة"])

    try:
        stmt = (
            select(SupplierSettlementRecord)
            .where(
                SupplierSettlementRecord.company_code
                == company_code,
                SupplierSettlementRecord.is_deleted.is_(False),
            )
        )

        if branch_code and branch_code.lower() not in {"all", "الكل", "كل الفروع"}:
            stmt = stmt.where(
                SupplierSettlementRecord.branch_code
                == branch_code
            )

        if supplier_name:
            stmt = stmt.where(
                SupplierSettlementRecord.supplier_name
                == supplier_name
            )

        if start_date:
            stmt = stmt.where(
                SupplierSettlementRecord.date
                >= start_date
            )

        if end_date:
            stmt = stmt.where(
                SupplierSettlementRecord.date
                <= end_date
            )

        stmt = stmt.order_by(
            desc(SupplierSettlementRecord.date),
            desc(SupplierSettlementRecord.serial),
        )

        allowed_branches = allowed_branches_for_profile(request.state.auth_user)
        if allowed_branches:
            stmt = stmt.where(SupplierSettlementRecord.branch_code.in_(allowed_branches))

        result = await db.execute(stmt)

        docs = result.scalars().all()

        return [
            serialize_settlement(doc)
            for doc in docs
        ]

    except Exception as e:
        logger.error(
            f"خطأ في list_settlements: {e}",
            exc_info=True,
        )

        raise HTTPException(
            status_code=500,
            detail=str(e),
        )


# ============================================================
# 3. المزامنة التزايدية
# ============================================================


# مسار فيد v2 لتغييرات التسويات (تجريبي)
@router.get("/changes-v2/{company_code}")
async def get_settlement_changes_v2(
    request: Request,
    company_code: str,
    cursor: str = Query("0:0"),
    limit: int = Query(200, ge=1, le=500),
    scope: str = Query(""),
    db: AsyncSession = Depends(get_db),
):
    """EXPERIMENT. Same permission and branch filter as /changes; needs migration 005."""
    from app.core import feed_v2
    from app.core.changes_v2 import feed_epoch, bootstrap_cursor, parse_cursor
    from sqlalchemy import true
    import hashlib, json
    _profile = _require_any(request, ["معاينة", "إضافة"])
    allowed = allowed_branches_for_profile(request.state.auth_user)
    epoch = await feed_epoch(db, "settlement")
    fp = hashlib.sha256(json.dumps({"co": company_code, "epoch": epoch,
                                    "branches": sorted(allowed or [])}, sort_keys=True).encode()).hexdigest()[:16]
    if cursor == "latest":
        return {"invalid": False, "items": [], "has_more": False, "scope": fp, "epoch": epoch,
                "next_cursor": await bootstrap_cursor(db)}
    if scope and scope != fp:
        return {"invalid": True, "reason": "scope", "items": [], "has_more": False,
                "next_cursor": cursor, "scope": fp, "epoch": epoch}
    try:
        parse_cursor(cursor)
    except Exception:
        raise HTTPException(status_code=400, detail="bad cursor")
    M = SupplierSettlementRecord
    visibility = M.branch_code.in_(allowed) if allowed else true()
    out = await feed_v2.fetch(
        db, M, "supplier_settlements", company_code, cursor, limit, visibility, allowed,
        lambda d: serialize_settlement(d, action=("delete" if d.is_deleted else "update")),
        lambda d: {"doc_id": str(d.id), "company_code": d.company_code, "serial": d.serial, "action": "delete",
                   "tombstone": True, "updated_at": d.updated_at.isoformat() if d.updated_at else None})
    out["scope"] = fp
    out["epoch"] = epoch
    return out


# مسار التغييرات منذ آخر مزامنة للتسويات
@router.get("/changes/{company_code}")
async def get_settlement_changes(
    request: Request,
    company_code: str,
    since: str = Query(...),
    db: AsyncSession = Depends(get_db),
):
    _profile = _require_any(request, ["معاينة", "إضافة"])

    try:
        since_dt = datetime.datetime.fromisoformat(
            since.replace("Z", "+00:00")
        )

        if since_dt.tzinfo is not None:
            since_dt = since_dt.astimezone(
                datetime.timezone.utc
            )

            since_dt = since_dt.replace(
                tzinfo=None
            )

        stmt = (
            select(SupplierSettlementRecord)
            .where(
                SupplierSettlementRecord.company_code
                == company_code,
                SupplierSettlementRecord.updated_at
                >= since_dt,
            )
            .order_by(
                SupplierSettlementRecord.updated_at
            )
        )

        allowed_branches = allowed_branches_for_profile(request.state.auth_user)
        if allowed_branches:
            stmt = stmt.where(SupplierSettlementRecord.branch_code.in_(allowed_branches))

        result = await db.execute(stmt)

        docs = result.scalars().all()

        results = []

        for doc in docs:
            action = (
                "delete"
                if doc.is_deleted
                else "update"
            )

            results.append(
                serialize_settlement(
                    doc,
                    action=action,
                )
            )

        return results

    except ValueError:
        raise HTTPException(
            status_code=400,
            detail="صيغة since غير صحيحة، استخدم ISO 8601",
        )

    except Exception as e:
        logger.error(
            f"خطأ في settlement changes: {e}",
            exc_info=True,
        )

        raise HTTPException(
            status_code=500,
            detail=str(e),
        )


# ============================================================
# 4. حذف تسوية
# ============================================================


# مسار حذف تسوية مورد
@router.delete("/delete/{company_code}/{doc_id}")
async def delete_settlement(
    request: Request,
    company_code: str,
    doc_id: str,
    db: AsyncSession = Depends(get_db),
):
    _profile = _require_any(request, ["حذف"])

    try:
        try:
            doc_id_int = int(doc_id)
        except ValueError:
            raise HTTPException(
                status_code=400,
                detail="doc_id غير صالح",
            )

        stmt = (
            select(SupplierSettlementRecord)
            .where(
                SupplierSettlementRecord.id == doc_id_int,
                SupplierSettlementRecord.company_code
                == company_code,
            )
        )

        result = await db.execute(stmt)

        existing = result.scalar_one_or_none()

        if not existing:
            raise HTTPException(
                status_code=404,
                detail="التسوية غير موجودة",
            )
        allowed_branches = allowed_branches_for_profile(request.state.auth_user)
        if allowed_branches and existing.branch_code not in allowed_branches:
            raise HTTPException(status_code=403, detail="غير مسموح بالوصول إلى هذا الفرع")

        if existing.is_deleted:
            return {
                "status": "success",
                "message": "التسوية محذوفة بالفعل",
                "doc_id": str(existing.id),
            }

        existing.is_deleted = True
        existing.updated_at = datetime.datetime.utcnow()

        linked_transaction = None
        if existing.link_id:
            linked_result = await db.execute(select(Transaction).where(
                Transaction.company_code == company_code,
                Transaction.link_id == existing.link_id,
                Transaction.is_deleted.is_(False),
            ))
            linked_transaction = linked_result.scalar_one_or_none()
            if linked_transaction is not None:
                linked_transaction.is_deleted = True
                linked_transaction.updated_at = datetime.datetime.utcnow()

        await db.commit()
        await db.refresh(existing)
        if linked_transaction is not None:
            await db.refresh(linked_transaction)

        # ------------------------------------------------------
        # WebSocket
        # ------------------------------------------------------

        await manager.broadcast(
            company_code,
            {
                "type": "settlement",
                "action": "delete",
                "data": serialize_settlement(
                    existing,
                    action="delete",
                ),
            },
        )
        if linked_transaction is not None:
            from app.routes.transactions import serialize_transaction
            await manager.broadcast(company_code, {
                "type": "transaction", "action": "delete",
                "data": serialize_transaction(linked_transaction, action="delete"),
                "suppress_notification": True,
            })

        return {
            "status": "success",
            "doc_id": str(existing.id),
        }

    except HTTPException:
        raise

    except Exception as e:
        await db.rollback()

        logger.error(
            f"خطأ في delete_settlement: {e}",
            exc_info=True,
        )

        raise HTTPException(
            status_code=500,
            detail=str(e),
        )
