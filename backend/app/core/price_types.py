# backend/app/core/price_types.py
"""تكويد التسعير: أنواع الأسعار لكل شركة + الأسعار المعروضة في كل صفحة.

- سعر البيع وسعر الجملة أساسيان ومقفولان (ما يتسمّوش ولا يتشالوا).
- نص الجملة وعرض خاص بيتحولوا أنواع عادية بقيمهم الحالية (ميجريشن مرة واحدة).
- الأنواع الإضافية قيمتها في `items.prices_json`، والبيع/الجملة أعمدة حقيقية.
"""
from __future__ import annotations

import hashlib
import re

from sqlalchemy import select
from sqlalchemy.exc import IntegrityError

from app.core.models import CompanyPriceDisplay, Item, PriceType

# المفتاحان الأساسيان: مقفولان دائمًا
BASIC_KEYS = ("selling_price", "wholesale_price")

# أقصى عدد أنواع لكل شركة (شامل الأساسيين)
MAX_TYPES = 6

# الأنواع الافتراضية لأي شركة (نفس أسماء وأسعار النظام الحالي)
DEFAULT_TYPES = (
    ("selling_price", "سعر البيع", 0, True),
    ("wholesale_price", "سعر الجملة", 1, True),
    ("half_wholesale_price", "نص الجملة", 2, False),
    ("offer_price", "عرض خاص", 3, False),
)

# أنواع كانت أعمدة قديمة: قيمها تترحّل مرة واحدة لـprices_json
LEGACY_COLUMNS = {
    "half_wholesale_price": "half_wholesale_price",
    "offer_price": "offer_price",
}

# الصفحات اللي ليها سعر معروض افتراضي
DISPLAY_SECTIONS = ("sales", "returns", "purchases", "inventory",
                    "coding", "stock", "reports")

# الافتراضي المطلوب من إسلام
_ALL_FOUR = ["selling_price", "wholesale_price",
             "half_wholesale_price", "offer_price"]

# الافتراضي = اللي كل صفحة كانت بتوريه قبل التغيير بالحرف (مفيش صفحة تخسر عمود)
DEFAULT_DISPLAY = {
    "sales": list(_ALL_FOUR),
    "returns": list(_ALL_FOUR),
    "purchases": ["wholesale_price"],
    "inventory": ["selling_price", "wholesale_price"],
    "coding": list(_ALL_FOUR),
    "stock": ["selling_price", "wholesale_price"],
    "reports": ["selling_price", "wholesale_price"],
}


class PriceTypeError(Exception):
    """خطأ منطقي في تكويد التسعير (رسالته تظهر للمستخدم)."""


# ============================================================
# قراءة الأنواع
# ============================================================

async def list_price_types(db, company_code: str):
    rows = (await db.execute(
        select(PriceType)
        .where(PriceType.company_code == company_code)
        .order_by(PriceType.sort_order, PriceType.id)
    )).scalars().all()
    return list(rows)


async def active_price_keys(db, company_code: str) -> list:
    """مفاتيح الأنواع الفعّالة للشركة (قراءة بس). لو لسه مفيش صفوف
    (شركة قديمة ما اترحّلتش) نرجّع الأنواع الافتراضية الأربعة."""
    rows = await list_price_types(db, company_code)
    keys = [row.key for row in rows if row.is_active]
    if keys:
        return keys
    return [key for key, _name, _order, _locked in DEFAULT_TYPES]


async def ensure_price_types(db, company_code: str):
    """يضمن وجود الأنواع الأساسية الأربعة، ويترحّل قيم الأعمدة القديمة مرة واحدة."""
    rows = await list_price_types(db, company_code)
    if not rows:
        for key, name, order, locked in DEFAULT_TYPES:
            db.add(PriceType(
                company_code=company_code,
                key=key,
                name=name,
                sort_order=order,
                is_active=True,
                is_locked=locked,
            ))
        try:
            await db.commit()
        except IntegrityError:
            # سباق أول فتح من جهازين: التاني يكمّل على اللي الأول كتبه
            await db.rollback()
        rows = await list_price_types(db, company_code)
        await migrate_legacy_prices(db, company_code)
        return rows

    # الشركة موجودة بس ممكن يكون ناقصها نوع أساسي (ترقية من نسخة قديمة)
    existing = {row.key for row in rows}
    added = False
    for key, name, order, locked in DEFAULT_TYPES:
        if key in existing:
            continue
        if len(rows) >= MAX_TYPES:
            break
        db.add(PriceType(
            company_code=company_code,
            key=key,
            name=name,
            sort_order=order,
            is_active=True,
            is_locked=locked,
        ))
        added = True
    if added:
        try:
            await db.commit()
        except IntegrityError:
            await db.rollback()
        rows = await list_price_types(db, company_code)
        await migrate_legacy_prices(db, company_code)
    return rows


async def migrate_legacy_prices(db, company_code: str) -> int:
    """ينضّف نسخ نص الجملة/عرض الخاص من prices_json.

    العمود هو المصدر الوحيد للقيمتين، فأي نسخة قديمة في prices_json تتشال
    (idempotent: تشغيل تاني مش بيلاقي حاجة يشيلها).
    أمان بيانات: لو العمود فاضي (NULL) والنسخة في prices_json فيها قيمة،
    القيمة تتنقل للعمود الأول قبل الحذف — مفيش سعر بيتضيّع.
    """
    rows = (await db.execute(
        select(Item).where(Item.company_code == company_code)
    )).scalars().all()
    migrated = 0
    for item in rows:
        data = dict(item.prices_json or {})
        changed = False
        for key, column in LEGACY_COLUMNS.items():
            if key not in data:
                continue
            value = data[key]
            # العمود فاضي والقيمة موجودة في JSON؟ تتنقل للعمود قبل الحذف
            if getattr(item, column, None) is None and value is not None:
                try:
                    setattr(item, column, float(value))
                except (TypeError, ValueError):
                    pass
            # وبعدها نشيل النسخة: العمود هو المصدر الوحيد
            data.pop(key, None)
            changed = True
        if changed:
            item.prices_json = data or None
            migrated += 1
    if migrated:
        await db.commit()
    return migrated


# ============================================================
# كتابة الأنواع
# ============================================================

def normalize_key(raw: str) -> str:
    """مفتاح ثابت للنوع: من الاسم اللاتيني لو موجود، وإلا بصمة من الاسم.

    المفتاح بيتولد مرة واحدة وقت الإنشاء وما بيتغيّرش بعد كده (حتى لو
    الاسم اتعدل)، فبيستخدم في prices_json وفي إعداد العرض.
    """
    source = (raw or "").strip()
    text = re.sub(r"[^a-z0-9_]+", "_", source.lower()).strip("_")
    if text and text[0].isalpha():
        return text[:40]
    digest = hashlib.md5(source.encode("utf-8")).hexdigest()[:10]
    return f"price_{digest}"


async def add_price_type(db, company_code: str, name: str, key: str | None = None):
    text_name = (name or "").strip()
    if not text_name:
        raise PriceTypeError("اسم نوع التسعير مطلوب")
    rows = await ensure_price_types(db, company_code)
    if len(rows) >= MAX_TYPES:
        raise PriceTypeError(f"أقصى عدد أنواع تسعير {MAX_TYPES}")
    new_key = normalize_key(key or text_name)
    if any(row.key == new_key for row in rows):
        raise PriceTypeError("النوع ده موجود بالفعل")
    order = max((row.sort_order for row in rows), default=-1) + 1
    row = PriceType(
        company_code=company_code,
        key=new_key,
        name=text_name,
        sort_order=order,
        is_active=True,
        is_locked=False,
    )
    db.add(row)
    await db.commit()
    await db.refresh(row)
    return row


async def update_price_type(db, company_code: str, type_id: int,
                            name: str | None = None,
                            is_active: bool | None = None,
                            sort_order: int | None = None):
    row = await db.get(PriceType, type_id)
    if row is None or row.company_code != company_code:
        raise PriceTypeError("نوع التسعير غير موجود")
    if name is not None:
        text_name = name.strip()
        if not text_name:
            raise PriceTypeError("اسم نوع التسعير مطلوب")
        if row.is_locked and text_name != row.name:
            raise PriceTypeError("سعر البيع والجملة أساسيان: الاسم ما يتغيّرش")
        row.name = text_name
    if is_active is not None:
        if row.is_locked and is_active is False:
            raise PriceTypeError("سعر البيع والجملة أساسيان: ما يتوقفوش")
        row.is_active = bool(is_active)
    if sort_order is not None:
        row.sort_order = int(sort_order)
    await db.commit()
    await db.refresh(row)
    return row


async def count_items_with_price(db, company_code: str, key: str) -> int:
    """عدد الأصناف اللي ليها قيمة محفوظة للنوع ده."""
    if key in BASIC_KEYS:
        column = Item.selling_price if key == "selling_price" else Item.wholesale_price
        rows = (await db.execute(
            select(Item.id).where(
                Item.company_code == company_code,
                column.is_not(None),
                column != 0,
            )
        )).all()
        return len(rows)
    rows = (await db.execute(
        select(Item.id, Item.prices_json).where(
            Item.company_code == company_code,
            Item.prices_json.is_not(None),
        )
    )).all()
    used = 0
    for _id, data in rows:
        if isinstance(data, dict) and data.get(key) is not None:
            used += 1
    return used


async def delete_price_type(db, company_code: str, type_id: int):
    row = await db.get(PriceType, type_id)
    if row is None or row.company_code != company_code:
        raise PriceTypeError("نوع التسعير غير موجود")
    if row.is_locked or row.key in BASIC_KEYS:
        raise PriceTypeError("سعر البيع والجملة أساسيان: ما يتشالش")
    used = await count_items_with_price(db, company_code, row.key)
    if used:
        raise PriceTypeError(
            f"النوع مستخدم في {used} صنف — امسح أسعاره من الأصناف الأول")
    await db.delete(row)
    await db.commit()
    return True


# ============================================================
# الأسعار المعروضة لكل صفحة
# ============================================================

def sanitize_display(defaults, valid_keys) -> dict:
    """تنضيف إعداد العرض: أقسام معروفة بس، ومفاتيح أنواع موجودة بس."""
    allowed = set(valid_keys)
    out = {}
    for section in DISPLAY_SECTIONS:
        value = (defaults or {}).get(section)
        if value is None:
            out[section] = list(DEFAULT_DISPLAY[section])
            continue
        keys = []
        for key in value:
            text = str(key)
            if text in allowed and text not in keys:
                keys.append(text)
        out[section] = keys
    return out


def sanitize_user_display(value, valid_keys) -> dict:
    """إعداد «الأسعار المعروضة» لمستخدم واحد.

    أقسام العرض المعروفة بس؛ القسم الغائب أو شكله بايظ = افتراضي القسم
    (fail closed: بيانات بايظة ما تخرّبش الشاشة). قائمة فاضية = المستخدم
    مقصود إنه مش شايف سعر في القسم ده.
    """
    if not isinstance(value, dict):
        raise ValueError("إعداد الأسعار المعروضة لازم يكون كائن")
    allowed = {str(key) for key in valid_keys}
    out = {}
    for section in DISPLAY_SECTIONS:
        raw = value.get(section)
        if not isinstance(raw, list):
            out[section] = list(DEFAULT_DISPLAY[section])
            continue
        keys = []
        for item in raw:
            if not isinstance(item, str):
                continue
            if item in allowed and item not in keys:
                keys.append(item)
        out[section] = keys
    return out


async def get_display_defaults(db, company_code: str) -> dict:
    row = await db.get(CompanyPriceDisplay, company_code)
    types = await ensure_price_types(db, company_code)
    valid = [t.key for t in types if t.is_active]
    if row is None or not isinstance(row.defaults, dict):
        return sanitize_display({}, valid)
    return sanitize_display(row.defaults, valid)


async def set_display_defaults(db, company_code: str, defaults: dict,
                               updated_by: str = ""):
    types = await ensure_price_types(db, company_code)
    valid = [t.key for t in types if t.is_active]
    clean = sanitize_display(defaults, valid)
    row = await db.get(CompanyPriceDisplay, company_code)
    if row is None:
        row = CompanyPriceDisplay(company_code=company_code)
        db.add(row)
    row.defaults = clean
    row.updated_by = updated_by
    await db.commit()
    return clean


# ============================================================
# قيم الأسعار على الصنف
# ============================================================

def item_price_value(item, key: str):
    """قيمة سعر نوع على صنف: الأساسيان والأنواع اللي كانت أعمدة من الأعمدة
    (مصدر واحد)، والأنواع المضافة بس من prices_json."""
    if key == "selling_price":
        return getattr(item, "selling_price", None)
    if key == "wholesale_price":
        return getattr(item, "wholesale_price", None)
    if key in LEGACY_COLUMNS:
        return getattr(item, LEGACY_COLUMNS[key], None)
    data = getattr(item, "prices_json", None)
    if isinstance(data, dict):
        return data.get(key)
    return None


def set_item_price_value(item, key: str, value) -> None:
    if key == "selling_price":
        item.selling_price = value
        return
    if key == "wholesale_price":
        item.wholesale_price = value
        return
    if key in LEGACY_COLUMNS:
        # نص الجملة/عرض خاص: العمود هو المصدر الوحيد
        setattr(item, LEGACY_COLUMNS[key], value)
        data = dict(getattr(item, "prices_json", None) or {})
        if key in data:
            data.pop(key, None)
            item.prices_json = data or None
        return
    data = dict(getattr(item, "prices_json", None) or {})
    if value is None:
        data.pop(key, None)
    else:
        data[key] = value
    item.prices_json = data
