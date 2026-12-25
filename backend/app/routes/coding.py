# backend/app/routes/coding.py

from fastapi import APIRouter, Depends, HTTPException, Query, Request
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy import select

from app.core.auth_middleware import allowed_branches_for_profile
from app.core.database import get_db
from app.core.models import CodingRecord
from app.core.permissions import (
    has_section_permission,
    require_any_section_permission,
    require_section_permission,
)
from app.core.schemas import CodingModel
from app.core.sync import manager
from app.core.save_locks import lock_save
from app.core.items_store import (
    CATALOG_VIEW_CHECKS,
    code_sort_key,
    serialize_item,
    COST_PERMISSION_CHECKS,
    ITEM_ADD_PERMISSION,
    ITEM_CATEGORY,
    delete_item,
    item_price_sections,
    items_changes,
    list_items,
    may_view_costs,
    save_item,
    visible_prices,
)

# اسم تصنيف صلاحيات التكويد
_CATEGORY = "التكويد"

# فئات كودها مش مرجع لأي سجل تاني: المتكرر فيها يتعاد ترقيمه تلقائيًا.
# الفروع والمخازن مستثناة: كودها مرجع في المستندات وفي صلاحيات الفروع.
_RENUMBER_CATEGORIES = {
    "safes",
    "banks",
    "payment_methods",
    "types",
    "suppliers",
    "customers",
}


# يحسب الكود التالي للفئة (أعلى كود رقمي + 1، شامل المحذوف)
async def _next_code(db: AsyncSession, company_code: str, category: str) -> str:
    stmt = select(CodingRecord.code).where(
        CodingRecord.company_code == company_code,
        CodingRecord.category == category,
    )
    last = 0
    for value in (await db.execute(stmt)).scalars().all():
        try:
            number = int(str(value).strip())
        except (TypeError, ValueError):
            continue
        if number > last:
            last = number
    return str(last + 1)

# نفس خريطة الواجهة (coding_page._canAddSelectedCategory): القسم → مفتاح الإضافة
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
    "banks",
}


# يحدد مفتاح صلاحية الإضافة حسب التصنيف (نفس منطق الواجهة)
def _add_permission_key(category: str) -> str:
    """نفس منطق الواجهة (_canAddSelectedCategory):
    - فئة غير صالحة أصلاً = رفض مغلق.
    - فئة صالحة بلا مفتاح خاص (items/types) = حق الإضافة العام "اضافة صنف".
    """
    if category not in _VALID_CATEGORIES:
        raise HTTPException(
            status_code=403,
            detail="فئة تكويد غير معروفة",
        )
    return _ADD_PERMISSION_BY_CATEGORY.get(category, "اضافة صنف")


# صلاحيات بديلة بتخوّل رؤية سعر الشراء (الجملة) والأرباح:
# "عرض سعر الجملة" في التكويد أو المبيعات أو رصيد المخزون.
# صلاحيات بديلة بتسمح برؤية سعر الشراء (الجملة) والأرباح
# القائمة المشتركة مع راوتر الأصناف في items_store (مكان واحد)
_COST_PERMISSION_CHECKS = COST_PERMISSION_CHECKS

_CODING_COST_FIELDS = ("wholesale_price", "profit_margin", "profit_percent")

# الأقسام التي تستهلك كتالوج التكويد فعلاً في شاشات الإدخال والتقارير
# (القائمة المشتركة مع راوتر الأصناف في items_store — مكان واحد)
_CODING_VIEW_CHECKS = CATALOG_VIEW_CHECKS


# يفحص هل المستخدم يقدر يشوف التكلفة
# (نفس الدالة المشتركة مع راوتر الأصناف)
def _may_view_costs(profile: dict) -> bool:
    return may_view_costs(profile)


# يتحقق إن الفرع مسموح للمستخدم
def _check_branch(profile: dict, branch_code) -> None:
    allowed = allowed_branches_for_profile(profile)
    if allowed and branch_code and str(branch_code) not in allowed:
        raise HTTPException(
            status_code=403,
            detail="ليس لديك صلاحية على هذا الفرع",
        )

import datetime

# راوتر الكودنج
router = APIRouter()


# ============================================================
# التكويدات الافتراضية
# ============================================================

DEFAULT_TYPES = [
    {"name": "ايراد", "type": "وارد"},
    {"name": "فيزا", "type": "وارد"},
    {"name": "استهلاكات بضاعة", "type": "صادر"},
    {"name": "انترنت", "type": "صادر"},
    {"name": "ايجار", "type": "صادر"},
    {"name": "بوفية", "type": "صادر"},
    {"name": "عمولة", "type": "صادر"},
    {"name": "صيانة", "type": "صادر"},
    {"name": "ضرائب", "type": "صادر"},
    {"name": "مرتبات", "type": "صادر"},
    {"name": "نظافة", "type": "صادر"},
    {"name": "تأمينات", "type": "صادر"},
    {"name": "نقل بضاعة", "type": "صادر"},
    {"name": "ارباح", "type": "صادر"},
    {"name": "بضاعة", "type": "صادر"},
]


DEFAULT_CATEGORIES_DATA = {
    "safes": [
        {"name": "نقدي"},
        {"name": "فيزا"},
        {"name": "محفظة الكترونية"},
    ],

    "customers": [
        {"name": "عميل نقدي"},
    ],

    "stores": [
        {"name": "المخزن الرئيسي"},
    ],

    "branches": [
        {"name": "الفرع الرئيسي"},
    ],

    "payment_methods": [
        {"name": "نقدي"},
        {"name": "فيزا"},
        {"name": "محفظة الكترونية"},
    ],
}


# ============================================================
# Helper
# ============================================================


# يحوّل سجل الكودنج إلى JSON مع إخفاء التكلفة لمن ملوش حق
def serialize_coding(
    doc: CodingRecord,
    action: str | None = None,
    include_costs: bool = True,
):
    data = {
        "id": doc.id,
        "company_code": doc.company_code,
        "category": doc.category,
        "branch_code": doc.branch_code,
        "code": doc.code,
        "name": doc.name,
        "type": doc.type,
        "barcode": doc.barcode,
        "wholesale_price": doc.wholesale_price if include_costs else None,
        "cost_pending": bool(getattr(doc, "cost_pending", False)),
        "selling_price": doc.selling_price,
        "profit_margin": doc.profit_margin if include_costs else None,
        "profit_percent": doc.profit_percent if include_costs else None,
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
# 1. حفظ تكويد
#    إضافة أو تحديث
# ============================================================


# مسار حفظ كود (إضافة أو تعديل) مع فحص الصلاحيات والتعارض
@router.post("/save")
async def save_code(
    data: CodingModel,
    request: Request,
    db: AsyncSession = Depends(get_db),
):
    _permission_key = _add_permission_key(data.category)
    _profile = require_section_permission(request, _CATEGORY, _permission_key)
    _check_branch(_profile, data.branch_code)
    _may_costs = _may_view_costs(_profile)
    try:
    # ✅ حماية: الموظفين انتقلوا لـ /employees
        if data.category == "employees":
            raise HTTPException(
                status_code=400,
                detail="الموظفين أصبحوا في /employees وليس /coding",
            )

        # الأصناف في جدولها المستقل: المسار القديم يوجّه الكتابة هناك
        # (توافق مؤقت للأجهزة اللي لسه ما تحدثتش — مفيش كتابة مزدوجة)
        if data.category == ITEM_CATEGORY:
            return await save_item(db, data, _profile)

        company_code = data.company_code
        category = data.category
        code = data.code

        # قفل تسلسل لكل (شركة، فئة): تخصيص الكود التالي يبقى واحد في نفس اللحظة
        await lock_save(db, ("coding", company_code, category))

        # ------------------------------------------------------
        # التحقق من الكود
        # ------------------------------------------------------

        if not code:
            raise HTTPException(
                status_code=400,
                detail="الكود مطلوب ولا يمكن أن يكون فارغاً",
            )

        # ------------------------------------------------------
        # البحث عن السجل حتى لو كان Soft Deleted
        # ------------------------------------------------------

        stmt = (
            select(CodingRecord)
            .where(
                CodingRecord.company_code
                == company_code,

                CodingRecord.category
                == category,

                CodingRecord.code
                == code,
            )
        )

        result = await db.execute(stmt)

        existing = result.scalar_one_or_none()

        # كود مولَّد تلقائيًا واتصادم: إعادة ترقيم للفئات الآمنة، ورفض واضح
        # للفروع/المخازن (كودها مرجع في المستندات وفي صلاحيات الفروع).
        if existing is not None and getattr(data, "provisional_code", False):
            if category in _RENUMBER_CATEGORIES:
                code = await _next_code(db, company_code, category)
                existing = None
            else:
                raise HTTPException(
                    status_code=409,
                    detail=(
                        f"الكود {code} مستخدم بالفعل في هذا القسم. "
                        "افتح العملية من شاشة المرفوضات وعدّل الكود ثم أعد المحاولة."
                    ),
                )

        # ------------------------------------------------------
        # تعديل موجود
        # ------------------------------------------------------

        if existing:

            # الفرع المخزَّن أيضاً: منع نقل/تعديل سجل فرع غير مسموح
            _check_branch(_profile, existing.branch_code)

            # تحديث البيانات
            existing.name = data.name
            existing.branch_code = data.branch_code
            existing.type = data.type
            existing.barcode = data.barcode

            # تأكيد الصفر الصريح بلا حق تكلفة = رفض، لا تجاهل صامت
            if not _may_costs and getattr(
                data, "confirm_zero_cost", False
            ):
                raise HTTPException(
                    status_code=403,
                    detail="تأكيد سعر الشراء الصفري يتطلب صلاحية عرض سعر الجملة",
                )

            # حقول التكلفة: من لا يملك حق التكلفة لا يغيّر القيم المخزنة
            # (الواجهة تعيد إرسال القيمة المفرغة، فكتابتها كانت ستصفّرها)
            if _may_costs:
                if not existing.cost_pending:
                    # سلوك قائم محفوظ: صاحب الحق يرى السعر الحقيقي
                    # في النموذج وإعادة إرساله تحفظه كما هو
                    existing.wholesale_price = (
                        data.wholesale_price
                    )
                elif (
                    (data.wholesale_price or 0.0) != 0.0
                    or getattr(data, "confirm_zero_cost", False)
                ):
                    # صنف "غير محدد": إزالة العلامة تتطلب نية سعر
                    # صريحة — سعر غير صفري، أو تأكيد صفري مصرَّح.
                    # الحفظ العادي (إعادة إرسال الصفر شكلاً) لا يزيلها.
                    existing.wholesale_price = (
                        data.wholesale_price
                    )
                    existing.cost_pending = False

            existing.selling_price = (
                data.selling_price
            )

            if _may_costs:
                existing.profit_margin = (
                    data.profit_margin
                )

                existing.profit_percent = (
                    data.profit_percent
                )

            existing.updated_at = (
                datetime.datetime.utcnow()
            )

            # لو كان محذوفًا وتم حفظه مرة أخرى
            # يرجع Active
            was_deleted = bool(
                existing.is_deleted
            )

            existing.is_deleted = False

            action = (
                "insert"
                if was_deleted
                else "update"
            )

            tx = existing

        # ------------------------------------------------------
        # إضافة جديدة
        # ------------------------------------------------------

        else:
            tx = CodingRecord(
                company_code=company_code,
                category=category,
                code=code,
                name=data.name,
                branch_code=data.branch_code,
                type=data.type or "وارد",
                barcode=data.barcode or "",
                wholesale_price=(
                    (data.wholesale_price or 0.0) if _may_costs else 0.0
                ),
                # من لا يملك حق التكلفة لا يزوّد سعراً: الصفر
                # المخزن "غير محدد" لا صفراً مصرَّحاً به
                cost_pending=not _may_costs,
                selling_price=(
                    data.selling_price or 0.0
                ),
                profit_margin=(
                    (data.profit_margin or 0.0) if _may_costs else 0.0
                ),
                profit_percent=(
                    (data.profit_percent or 0.0) if _may_costs else 0.0
                ),
                updated_at=datetime.datetime.utcnow(),
                is_deleted=False,
            )

            db.add(tx)

            action = "insert"

        # ------------------------------------------------------
        # حفظ
        # ------------------------------------------------------

        await db.commit()

        await db.refresh(tx)

        # ------------------------------------------------------
        # WebSocket
        # ------------------------------------------------------

        await manager.broadcast(
            company_code,
            {
                "type": "coding",
                "action": action,
                "data": serialize_coding(
                    tx,
                    action=action,
                ),
            },
        )

        return {
            "status": "success",
            "message": "تم حفظ التكويد بنجاح",
            "code": code,
            "action": action,
        }

    except HTTPException:
        raise

    except Exception as e:
        await db.rollback()

        raise HTTPException(
            status_code=500,
            detail=f"خطأ في السيرفر: {str(e)}",
        )


# ============================================================
# 2. جلب قائمة التكويدات
#
# المحذوف لا يظهر
# ============================================================


# مسار قائمة الأكواد حسب التصنيف
@router.get("/list/{company_code}/{category}")
async def list_codes(
    company_code: str,
    category: str,
    request: Request,
    db: AsyncSession = Depends(get_db),
):
    # القراءة مقيدة بمن له صلاحية في قسم مستهلك للتكويد فعلاً
    # (معاينة أو إضافة)، مع تقليل حقول التكلفة لمن ليس عنده صلاحيتها.
    require_any_section_permission(request, _CODING_VIEW_CHECKS)
    _include_costs = _may_view_costs(request.state.auth_user)
    try:
                # ✅ حماية: الموظفين انتقلوا لـ /employees
        if category == "employees":
            raise HTTPException(
                status_code=400,
                detail="الموظفين أصبحوا في /employees وليس /coding",
            )

        # الأصناف تُقرأ من جدولها المستقل بنفس الشكل
        if category == ITEM_CATEGORY:
            from app.core.price_types import active_price_keys
            return await list_items(
                db, company_code,
                visible_prices(request.state.auth_user),
                item_price_sections(request.state.auth_user),
                await active_price_keys(db, company_code),
            )

        # ------------------------------------------------------
        # جلب البيانات غير المحذوفة فقط
        # ------------------------------------------------------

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

        # ------------------------------------------------------
        # لو مفيش بيانات، ننشئ الافتراضيات
        # ------------------------------------------------------

        if not docs:

            # ==================================================
            # types
            # ==================================================

            if category == "types":

                # ✅ استعلام واحد لجلب كل السجلات الموجودة
                # (بدل استعلام لكل عنصر)
                all_codes = [
                    str(i)
                    for i in range(
                        1, len(DEFAULT_TYPES) + 1
                    )
                ]

                existing_stmt = (
                    select(CodingRecord)
                    .where(
                        CodingRecord.company_code
                        == company_code,

                        CodingRecord.category
                        == category,

                        CodingRecord.code.in_(
                            all_codes
                        ),
                    )
                )

                existing_result = (
                    await db.execute(
                        existing_stmt
                    )
                )

                existing_map = {
                    r.code: r
                    for r in existing_result
                    .scalars().all()
                }

                for index, item in enumerate(
                    DEFAULT_TYPES,
                    start=1,
                ):
                    code = str(index)

                    existing = existing_map.get(
                        code
                    )

                    if existing:
                        existing.name = item["name"]
                        existing.type = item["type"]
                        existing.is_deleted = False
                        existing.updated_at = (
                            datetime.datetime.utcnow()
                        )
                    else:
                        new_record = CodingRecord(
                            company_code=company_code,
                            category=category,
                            code=code,
                            name=item["name"],
                            type=item["type"],
                            updated_at=datetime.datetime.utcnow(),
                            is_deleted=False,
                        )

                        db.add(new_record)

                await db.commit()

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

            # ==================================================
            # باقي البيانات الافتراضية
            # ==================================================

            elif category in DEFAULT_CATEGORIES_DATA:

                # ✅ استعلام واحد لجلب كل السجلات الموجودة
                # (بدل استعلام لكل عنصر)
                all_codes = [
                    str(i)
                    for i in range(
                        1,
                        len(
                            DEFAULT_CATEGORIES_DATA[
                                category
                            ]
                        ) + 1,
                    )
                ]

                existing_stmt = (
                    select(CodingRecord)
                    .where(
                        CodingRecord.company_code
                        == company_code,

                        CodingRecord.category
                        == category,

                        CodingRecord.code.in_(
                            all_codes
                        ),
                    )
                )

                existing_result = (
                    await db.execute(
                        existing_stmt
                    )
                )

                existing_map = {
                    r.code: r
                    for r in existing_result
                    .scalars().all()
                }

                for index, item in enumerate(
                    DEFAULT_CATEGORIES_DATA[category],
                    start=1,
                ):
                    code = str(index)

                    existing = existing_map.get(
                        code
                    )

                    if existing:
                        existing.name = item["name"]
                        existing.is_deleted = False
                        existing.updated_at = (
                            datetime.datetime.utcnow()
                        )
                    else:
                        new_record = CodingRecord(
                            company_code=company_code,
                            category=category,
                            code=code,
                            name=item["name"],
                            updated_at=datetime.datetime.utcnow(),
                            is_deleted=False,
                        )

                        db.add(new_record)

                await db.commit()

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

        # ------------------------------------------------------
        # تحويل النتائج
        # ------------------------------------------------------

        results = [
            serialize_coding(doc, include_costs=_include_costs)
            for doc in docs
        ]

        # ------------------------------------------------------
        # ترتيب حسب الكود
        # ------------------------------------------------------

        results.sort(
            key=lambda x:
                (
                    int(x.get("code", 0))
                    if str(
                        x.get("code", "")
                    ).isdigit()
                    else str(
                        x.get("code", "")
                    )
                )
        )

        return results

    except Exception as e:
        raise HTTPException(
            status_code=500,
            detail=str(e),
        )


# ============================================================
# 3. حذف تكويد - Soft Delete
# ============================================================


# مسار حذف كود
@router.delete(
    "/delete/{company_code}/{category}/{code}"
)
async def delete_code(
    company_code: str,
    category: str,
    code: str,
    request: Request,
    db: AsyncSession = Depends(get_db),
):
    # الواجهة بتعرض الحذف مع نفس صلاحية الإضافة للقسم
    _permission_key = _add_permission_key(category)
    _profile = require_section_permission(request, _CATEGORY, _permission_key)
    try:
                # ✅ حماية: الموظفين انتقلوا لـ /employees
        if category == "employees":
            raise HTTPException(
                status_code=400,
                detail="الموظفين أصبحوا في /employees وليس /coding",
            )

        # حذف الصنف من جدوله المستقل
        if category == ITEM_CATEGORY:
            return await delete_item(db, company_code, code)

        # ------------------------------------------------------
        # البحث عن السجل
        # ------------------------------------------------------

        stmt = (
            select(CodingRecord)
            .where(
                CodingRecord.company_code
                == company_code,

                CodingRecord.category
                == category,

                CodingRecord.code
                == code,
            )
        )

        result = await db.execute(stmt)

        existing = result.scalar_one_or_none()

        if not existing:
            raise HTTPException(
                status_code=404,
                detail="التكويد غير موجود",
            )

        _check_branch(_profile, existing.branch_code)

        # ------------------------------------------------------
        # لو محذوف بالفعل
        # ------------------------------------------------------

        if existing.is_deleted:
            return {
                "status": "success",
                "message": "التكويد محذوف بالفعل",
            }

        # ------------------------------------------------------
        # Soft Delete
        # ------------------------------------------------------

        existing.is_deleted = True

        existing.updated_at = (
            datetime.datetime.utcnow()
        )

        await db.commit()

        await db.refresh(existing)

        # ------------------------------------------------------
        # WebSocket
        # ------------------------------------------------------

        await manager.broadcast(
            company_code,
            {
                "type": "coding",
                "action": "delete",
                "data": {
                    "id": existing.id,
                    "company_code": company_code,
                    "category": category,
                    "code": code,
                    "updated_at": (
                        existing.updated_at.isoformat()
                        if existing.updated_at
                        else None
                    ),
                    "is_deleted": True,
                },
            },
        )

        return {
            "status": "success",
            "message": "تم حذف التكويد بنجاح",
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
# 4. جلب التحديثات التزايدية للتكويد
#
# مهم:
# لا نستبعد is_deleted هنا.
#
# لأن الجهاز Offline يحتاج يعرف أن السجل تم حذفه.
# ============================================================


# مسار فيد v2 لتغييرات الكودنج (تجريبي)
@router.get("/changes-v2/{company_code}")
async def get_coding_changes_v2(
    request: Request,
    company_code: str,
    cursor: str = Query("0:0"),
    limit: int = Query(200, ge=1, le=500),
    scope: str = Query(""),
    db: AsyncSession = Depends(get_db),
):
    """EXPERIMENT. Same view check and cost projection as /changes; needs migration 002."""
    from app.core import coding_changes_v2 as v2
    require_any_section_permission(request, _CODING_VIEW_CHECKS)
    include_costs = _may_view_costs(request.state.auth_user)
    import zlib
    # What this caller may read: company + whether cost fields are included. A cursor made under
    # another fingerprint (for example the cost right was lost) says nothing about the new view.
    from app.core.changes_v2 import feed_epoch
    epoch = await feed_epoch(db, "coding")
    fp = str(zlib.crc32((company_code + "|costs=" + ("1" if include_costs else "0") + "|epoch=" + epoch).encode()))
    if cursor == "latest":
        return {"invalid": False, "items": [], "has_more": False, "scope": fp, "epoch": epoch,
                "next_cursor": await v2.bootstrap_cursor(db)}
    if scope and scope != fp:
        return {"invalid": True, "reason": "scope", "items": [], "has_more": False,
                "next_cursor": cursor, "scope": fp, "epoch": epoch}
    try:
        v2.parse_cursor(cursor)
    except Exception:
        raise HTTPException(status_code=400, detail="bad cursor")
    from app.core.price_types import active_price_keys
    # فشل قراءة الأنواع ما يفشّلش الفيد
    try:
        _feed_price_keys = await active_price_keys(db, company_code)
    except Exception as exc:  # noqa: BLE001
        print(f"⚠️ تعذر قراءة أنواع التسعير للفيد | {exc}")
        _feed_price_keys = None
    out = await v2.fetch(db, company_code, cursor, limit,
                         lambda d: serialize_coding(d, action=("delete" if d.is_deleted else "update"),
                                                    include_costs=include_costs),
                         # صفوف الأصناف بتوصل في نفس الفيد من جدولها المستقل
                         lambda d: serialize_item(
                             d,
                             action=("delete" if d.is_deleted else "update"),
                             visible=visible_prices(request.state.auth_user),
                             sections=item_price_sections(
                                 request.state.auth_user),
                             # أنواع التسعير المضافة بتوصل مع الفيد التزايدي
                             price_keys=_feed_price_keys))
    out["scope"] = fp
    return out


# مسار التغييرات منذ آخر مزامنة للكودنج
@router.get("/changes/{company_code}")
async def get_coding_changes(
    company_code: str,
    request: Request,

    category: str = Query(
        ...,
        description=(
            "القسم المطلوب "
            "(مثل items, safes, types)"
        ),
    ),

    since: str = Query(
        ...,
        description=(
            "وقت آخر مزامنة بصيغة ISO 8601 "
            "مثال: 2026-08-11T14:30:00Z"
        ),
    ),

    db: AsyncSession = Depends(get_db),
):
    require_any_section_permission(request, _CODING_VIEW_CHECKS)
    _include_costs = _may_view_costs(request.state.auth_user)
    try:
                # ✅ حماية: الموظفين انتقلوا لـ /employees
        if category == "employees":
            raise HTTPException(
                status_code=400,
                detail="الموظفين أصبحوا في /employees وليس /coding",
            )
        # ------------------------------------------------------
        # تحويل since
        # ------------------------------------------------------

        since_dt = (
            datetime.datetime.fromisoformat(
                since.replace(
                    "Z",
                    "+00:00",
                )
            )
        )

        # ------------------------------------------------------
        # توحيد UTC
        # ------------------------------------------------------

        if since_dt.tzinfo is not None:
            since_dt = since_dt.astimezone(
                datetime.timezone.utc
            )

            since_dt = since_dt.replace(
                tzinfo=None
            )

        # الأصناف: نفس التغييرات لكن من جدولها المستقل
        if category == ITEM_CATEGORY:
            return await items_changes(
                db, company_code, since_dt,
                visible_prices(request.state.auth_user),
                item_price_sections(request.state.auth_user),
            )

        # ------------------------------------------------------
        # جلب كل التغييرات
        #
        # بما فيها المحذوف.
        # ------------------------------------------------------

        stmt = (
            select(CodingRecord)
            .where(
                CodingRecord.company_code
                == company_code,

                CodingRecord.category
                == category,

                CodingRecord.updated_at
                >= since_dt,
            )
            .order_by(
                CodingRecord.updated_at
            )
        )

        result = await db.execute(stmt)

        docs = result.scalars().all()

        results = []

        for doc in docs:

            # --------------------------------------------------
            # تحديد نوع العملية
            # --------------------------------------------------

            if doc.is_deleted:
                action = "delete"
            else:
                action = "update"

            results.append(
                serialize_coding(
                    doc,
                    action=action,
                    include_costs=_include_costs,
                )
            )

        return results

    except ValueError:
        raise HTTPException(
            status_code=400,
            detail=(
                "صيغة `since` غير صحيحة، "
                "استخدم ISO 8601"
            ),
        )

    except Exception as e:
        raise HTTPException(
            status_code=500,
            detail=str(e),
        )
