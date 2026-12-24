# backend/app/core/items_store.py
"""جدول الأصناف المستقل: كل ما يخص الصنف في مكان واحد.

القرارات القابلة للتغيير موجودة هنا كتوابت فقط (اسم القسم، الوحدة الافتراضية،
حقول التكلفة المخفية، مفاتيح الصلاحيات)، وراوتر /items ومسارات التكويد
القديمة للتوافق بيستخدموا نفس الدوال — فمفيش كتابة في مكان وقراءة في مكان تاني.
"""
import datetime

from fastapi import HTTPException
from sqlalchemy import select
from sqlalchemy.exc import IntegrityError

from app.core.models import Item
from app.core.permissions import can_bypass_permissions, has_section_permission
from app.core.save_locks import lock_save
from app.core.sync import manager

# ============================================================
# ثوابت الأصناف
# ============================================================

# القسم في الكتالوج المحلي عند العميل (نفس مفتاح الكاش القديم: company_items)
ITEM_CATEGORY = "items"

# تصنيف الصلاحيات اللي بيحكم التكويد والأصناف
ITEM_PERMISSION_SECTION = "التكويد"

# مفتاح صلاحية إضافة/تعديل/حذف صنف (نفس الحق القديم)
ITEM_ADD_PERMISSION = "اضافة صنف"

# مفتاح صلاحية تعديل أسعار الصنف (جديد، تحت «التكويد»)
ITEM_PRICE_EDIT_PERMISSION = "تعديل الأسعار"

# وحدة القياس: قيمتان فقط (قائمة منسدلة عند المستخدم)
ITEM_UNIT_CHOICES = ("قطعة", "كيلو")

# القيمة القديمة «وزن»: الأجهزة القديمة لسه بتبعتاها — تُقبل وتُخزَّن «كيلو».
# أي قيمة تانية = الافتراضية. (القائمة المخزَّنة في قاعدة البيانات
# بتتحول مرة واحدة عند الإقلاع عن طريق items_migration.)
ITEM_UNIT_LEGACY = {"وزن": "كيلو"}

# الوحدة الافتراضية لأي صنف جديد أو مُرحَّل
ITEM_UNIT_DEFAULT = "قطعة"

# نص جملة وعرض خاص يبدأان NULL (غير محدد) لا صفرًا
ITEM_NULL_PRICE_FIELDS = ("half_wholesale_price", "offer_price")

# صلاحيات بديلة بتخوّل رؤية سعر الشراء (الجملة) والأرباح
COST_PERMISSION_CHECKS = [
    ("التكويد", "سعر الشراء"),
    ("المبيعات", "عرض سعر الجملة"),
    ("رصيد المخزون", "عرض سعر الجملة"),
]

# مفتاح فرز موحد للأكواد: رقمي أولًا بترتيبه العددي، ثم الأبجدي
# كنص. من غير كده خلط "12" مع "A1" في نفس الشركة بيرمي TypeError.
def code_sort_key(code) -> tuple:
    text = str(code if code is not None else "").strip()
    if text.isdigit():
        return (0, int(text), "")
    return (1, 0, text)


# ============================================================
# صلاحيات الأسعار — لكل صفحة مفاتيحها (17 مفتاحًا: 13 عرض + 4 تعديل)
# ============================================================
# لكل سعر مفتاحان: عرض + تعديل. وكل صفحة عندها المفاتيح اللي
# تحتاجها بس:
#   التكويد  : الأسعار الأربعة (8)
#   المبيعات : الأسعار الأربعة (8) — سعر البيع ظاهر للجميع بلا مفتاح
#   المشتريات: سعر الجملة فقط (2)
#   الجرد    : سعر الجملة وسعر البيع (4)
# قسم «حسابات الموردين» اتسمى «المشتريات» في الكتالوج (اسم القسم
# في الصلاحيات فقط؛ عنوان الصفحة في التطبيق زي ما هو).
PRICE_SECTION_CATEGORIES = {
    "coding": "التكويد",
    "sales": "المبيعات",
    "purchases": "المشتريات",
    "inventory": "حركة الجرد",
}

# القسم القديم في البيانات المخزنة: بيترحّل إلى «المشتريات» عند الإقلاع
LEGACY_SECTION_RENAMES = {"حسابات الموردين": "المشتريات"}

# مفتاح العرض لكل سعر (11 مفتاح عرض إجمالًا)
PRICE_VIEW_KEYS = {
    "selling_price": "عرض سعر البيع",
    "wholesale_price": "عرض سعر الجملة",
    "half_wholesale_price": "عرض نص الجملة",
    "offer_price": "عرض سعر خاص",
}

# مفتاح تعديل واحد لكل صفحة يحكم تعديل كل أسعارها (4 مفاتيح)
SECTION_EDIT_KEYS = {
    # المفتاح معناه «يسمح بتعديل السعر يدويًا»، مش «تعديل الشاشة».
    # مفتاحان قديمان بيفضلوا بأسمائهم زي ما هم.
    "coding": "تعديل الأسعار",
    "sales": "تغيير سعر البيع",
    "purchases": "تعديل سعر الجملة",
    "inventory": "تعديل الأسعار",
}

# الأسعار اللي كل صفحة عندها مفاتيح عرضها
SECTION_PRICES = {
    "coding": ("selling_price", "wholesale_price",
               "half_wholesale_price", "offer_price"),
    "sales": ("selling_price", "wholesale_price",
              "half_wholesale_price", "offer_price"),
    "purchases": ("wholesale_price",),
    "inventory": ("wholesale_price", "selling_price"),
}

# سعر البيع في المبيعات ظاهر للجميع بلا مفتاح (المفتاح موجود للتوثيق فقط)
PUBLIC_PRICES = {("sales", "selling_price")}

# قسم «التقارير»: مفتاح واحد يحكم أرقام التكلفة في التقارير
# (بديل canViewCostPrices على جانب التقارير)
REPORT_SECTION = "reports"
REPORT_COST_VIEW_KEY = "عرض أسعار التكلفة"
REPORT_VIEW_CHECKS = [("التقارير", REPORT_COST_VIEW_KEY)]

# صفحة «رصيد المخزون» مستقلة: مفتاحها القديم الوحيد
STOCK_SECTION = "stock"
STOCK_VIEW_CHECKS = [("رصيد المخزون", "عرض سعر الجملة")]

# مفتاح قديم في نفس القسم: «التكويد/سعر الشراء» كان يفتح الأسعار كلها.
# بيفضل يفتحها في التكويد وحده للتوافق مع الشركات اللي ترحيلها لسه ما جاش.
CODING_LEGACY_COST_CHECK = ("التكويد", "سعر الشراء")

# أسعار الصنف الأربعة
PRICE_FIELDS = tuple(PRICE_VIEW_KEYS)

# حقول التكلفة: تتشال من الرد والبث لمن لا يملك حقها
# (أي سعر مقفول + الأرباح + الفرق والنسبة المشتقان من الجملة)
ITEM_COST_FIELDS = PRICE_FIELDS + (
    "profit_margin", "profit_percent",
    "price_diff", "margin_percent",
    "half_wholesale_diff", "half_wholesale_pct",
    "offer_diff", "offer_pct",
)

# الأقسام التي تستهلك كتالوج الأصناف فعلاً في شاشات الإدخال والتقارير.
# من ليس له أي صلاحية في أي قسم مستهلك لا يحتاج كتالوج الأصناف إطلاقاً.
CATALOG_VIEW_CHECKS = [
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
    ("التقارير", "تقرير المبيعات"), ("التقارير", "التقرير الموسع (صافي الجرد)"),
    ("الموارد البشرية", "canOpenAttendancePage"),
    ("الموارد البشرية", "canViewEmployees"),
    ("الموارد البشرية", "canManageEmployees"),
    ("الموارد البشرية", "canViewBranchSalaryReport"),
]


# ============================================================
# أدوات مشتركة
# ============================================================

# الأسعار اللي يشوفها المستخدم في قسم معيّن
def section_visible_prices(section: str, profile: dict) -> set:
    if section == REPORT_SECTION:
        # التقارير: سعر البيع + التكلفة بمفتاحها
        out = {"selling_price"}
        if any(
            has_section_permission(profile, category, key)
            for category, key in REPORT_VIEW_CHECKS
        ):
            out.add("wholesale_price")
        return out
    visible = {"selling_price"} if section in ("coding", "sales") else set()
    if section == STOCK_SECTION:
        visible = {"selling_price"}
        if any(
            has_section_permission(profile, category, key)
            for category, key in STOCK_VIEW_CHECKS
        ):
            visible.add("wholesale_price")
        return visible
    category = PRICE_SECTION_CATEGORIES.get(section)
    if not category:
        return visible
    for field in SECTION_PRICES.get(section, ()):
        if (section, field) in PUBLIC_PRICES:
            visible.add(field)
            continue
        if has_section_permission(profile, category, PRICE_VIEW_KEYS[field]):
            visible.add(field)
    if section == "coding" and has_section_permission(
        profile, *CODING_LEGACY_COST_CHECK
    ):
        visible |= set(PRICE_VIEW_KEYS)
    return visible


# يفحص هل المستخدم يشوف أي سعر تكلفة في أي صفحة (اتحاد الأقسام)
def may_view_costs(profile: dict) -> bool:
    """هل يشوف أي سعر تكلفة (جملة/نص جملة/عرض خاص) في أي صفحة؟"""
    cost_fields = set(PRICE_FIELDS) - {"selling_price"}
    return any(
        section_visible_prices(section, profile) & cost_fields
        for section in (list(PRICE_SECTION_CATEGORIES)
                        + [STOCK_SECTION, REPORT_SECTION])
    )


# هل المستخدم يقدر يعدّل سعرًا معيّنًا في قسم معيّن؟
def section_may_edit_price(section: str, field: str, profile: dict) -> bool:
    """تعديل سعر واحد: مفتاح تعديل الصفحة يحكم كل أسعارها."""
    if field not in SECTION_PRICES.get(section, ()):
        return False
    return section_may_edit_prices(section, profile)


# هل يقدر يعدّل أي سعر في القسم؟
def section_may_edit_prices(section: str, profile: dict) -> bool:
    category = PRICE_SECTION_CATEGORIES.get(section)
    edit_key = SECTION_EDIT_KEYS.get(section)
    if not category or not edit_key:
        return False
    return can_bypass_permissions(profile) or has_section_permission(
        profile, category, edit_key
    )


# يفحص هل المستخدم يقدر يعدّل أسعار الصنف (قسم التكويد افتراضيًا)
def may_edit_prices(profile: dict, section: str = "coding") -> bool:
    return section_may_edit_prices(section, profile)


# يفحص هل الطلب بيغيّر أي سعر مخزّن يراه المستخدم
# (سعر مخفي عنه لا يُحسب تغييرًا: الواجهة بتعيد إرساله فارغًا)
def _prices_changed(data, row, visible) -> bool:
    # المسح الصريح بيغيّر قيمة مخزّنة، فيتحسب تغييرًا (وبيتطلب مفتاح التعديل)
    for field in getattr(data, "clear_price_fields", None) or []:
        if field in ITEM_NULL_PRICE_FIELDS and getattr(row, field, None) is not None:
            return True
    for field in PRICE_FIELDS:
        if field not in visible:
            continue
        if not _provided(data, field):
            continue
        new = _value(data, field, None)
        old = getattr(row, field, None)
        if new is None and old is None:
            continue
        try:
            if new is not None and old is not None and abs(
                float(new) - float(old)
            ) < 0.0001:
                continue
        except (TypeError, ValueError):
            pass
        return True
    return False


# يعيد أسعار الصنف اللي يحق للمستخدم رؤيتها في الكتالوج المشترك.
# الكتالوج واحد لكل الصفحات، فالاتحاد هو الإسقاط الصحيح؛ حجب كل صفحة
# على حدة بيحصل في واجهتها بمفاتيح قسمها.
def visible_prices(profile: dict) -> set:
    visible = {"selling_price"}
    for section in (list(PRICE_SECTION_CATEGORIES)
                    + [STOCK_SECTION, REPORT_SECTION]):
        visible |= section_visible_prices(section, profile)
    return visible


# هل الحقل مبعوت فعلاً في الطلب؟ (حتى لا يمسح عميل قديم قيمة لم يرسلها)
def _provided(data, field: str) -> bool:
    fields = getattr(data, "model_fields_set", None)
    if fields is not None:
        return field in fields
    return hasattr(data, field)


# يعيد قيمة الحقل من الطلب أو القيمة الافتراضية بأمان
def _value(data, field: str, default=None):
    return getattr(data, field, default)


# أساس الفرق والنسبة: سعر الجملة (قابل للتبديل من هنا لوحده)
MARGIN_BASE_FIELD = "wholesale_price"

# لكل سعر: عمودا الفرق والنسبة المخزنان مقابل الأساس
# الفرق = السعر − الأساس، والنسبة = الفرق ÷ السعر نفسه × 100
DERIVED_PRICE_FIELDS = {
    "selling_price": ("price_diff", "margin_percent"),
    "half_wholesale_price": ("half_wholesale_diff", "half_wholesale_pct"),
    "offer_price": ("offer_diff", "offer_pct"),
}


# يحسب الفرق والنسبة المخزنين لكل سعر مقابل الأساس
# النسبة أساسها السعر نفسه: (السعر − الأساس) ÷ السعر × 100
# أي سعر صفر أو غير محدد = نسبة NULL (بلا قسمة على صفر)
def recompute_derived(row) -> None:
    base = getattr(row, MARGIN_BASE_FIELD, None)
    for field, (diff_name, pct_name) in DERIVED_PRICE_FIELDS.items():
        value = getattr(row, field, None)
        if value is None or base is None:
            setattr(row, diff_name, None)
            setattr(row, pct_name, None)
            continue
        diff = float(value) - float(base)
        setattr(row, diff_name, diff)
        if float(value) == 0.0:
            setattr(row, pct_name, None)
        else:
            setattr(row, pct_name, diff / float(value) * 100.0)


# يطبّع وحدة القياس: قيمتان فقط، وأي قيمة أخرى = الافتراضية
def normalize_unit(value) -> str:
    unit = (value or "").strip() if isinstance(value, str) else ""
    unit = ITEM_UNIT_LEGACY.get(unit, unit)
    return unit if unit in ITEM_UNIT_CHOICES else ITEM_UNIT_DEFAULT


# يحوّل سجل صنف إلى JSON مع إخفاء الأسعار المقفولة عمّن ملوش حقها
# أسعار الصنف لكل قسم: {قسم: [حقول]} — الأقسام اللي المستخدم مالكها بس.
# الحقول المشتقة (الفرق/النسبة/الأرباح) بتتبع سعر الجملة في نفس القسم.
DERIVED_FOR_WHOLESALE = (
    "profit_margin", "profit_percent", "price_diff", "margin_percent",
    "half_wholesale_diff", "half_wholesale_pct", "offer_diff", "offer_pct",
)
SECTION_PRICE_FIELDS = dict(SECTION_PRICES)
SECTION_PRICE_FIELDS[STOCK_SECTION] = ("selling_price", "wholesale_price")
SECTION_PRICE_FIELDS[REPORT_SECTION] = ("selling_price", "wholesale_price")


# يرجّع الأسعار المسموحة لكل قسم للمستخدم (أقسام من غير حق مش موجودة)
def item_price_sections(profile: dict) -> dict:
    out = {}
    for section in (list(PRICE_SECTION_CATEGORIES)
                    + [STOCK_SECTION, REPORT_SECTION]):
        fields = [
            field for field in SECTION_PRICE_FIELDS.get(section, ())
            if field in section_visible_prices(section, profile)
        ]
        if fields:
            out[section] = fields
    return out


# كل الأقسام بكل حقولها — للبث، والتقليل بيحصل لكل مستلم على حدة
def all_price_sections() -> dict:
    return {
        section: list(fields)
        for section, fields in SECTION_PRICE_FIELDS.items()
    }


def _section_prices(doc, sections) -> dict:
    out = {}
    for section, fields in sections.items():
        row = {}
        for field in fields:
            row[field] = getattr(doc, field, None)
        if "wholesale_price" in fields:
            for field in DERIVED_FOR_WHOLESALE:
                row[field] = getattr(doc, field, None)
        out[section] = row
    return out


def serialize_item(
    doc: Item,
    action: str | None = None,
    visible=None,
    sections=None,
):
    """نفس شكل رد التكويد القديم بالحرف + الوحدة والأسعار الجديدة،
    حتى تقرأ الشاشات القديمة والجديدة نفس الشكل.

    visible = أسعار الصنف اللي يراها المستخدم (visible_prices)؛
    None = كل الأسعار ظاهرة. الأرباح تُعرض مع سعر الجملة."""
    show = set(PRICE_FIELDS) if visible is None else set(visible)
    show_profits = "wholesale_price" in show

    def price(field):
        if field not in show:
            return None
        return getattr(doc, field, None)

    data = {
        "id": doc.id,
        "company_code": doc.company_code,
        "category": ITEM_CATEGORY,
        "branch_code": None,
        "code": doc.code,
        "name": doc.name,
        "type": "وارد",
        "barcode": doc.barcode,
        "unit": getattr(doc, "unit", None) or ITEM_UNIT_DEFAULT,
        "wholesale_price": price("wholesale_price"),
        "cost_pending": bool(getattr(doc, "cost_pending", False)),
        "selling_price": price("selling_price"),
        "half_wholesale_price": price("half_wholesale_price"),
        "offer_price": price("offer_price"),
        "profit_margin": (
            getattr(doc, "profit_margin", None) if show_profits else None
        ),
        "profit_percent": (
            getattr(doc, "profit_percent", None) if show_profits else None
        ),
        # الفرق والنسبة المخزنان لكل سعر: مشتقان من سعر الجملة،
        # فيظهران معه فقط
        "price_diff": (
            getattr(doc, "price_diff", None) if show_profits else None
        ),
        "margin_percent": (
            getattr(doc, "margin_percent", None) if show_profits else None
        ),
        "half_wholesale_diff": (
            getattr(doc, "half_wholesale_diff", None) if show_profits else None
        ),
        "half_wholesale_pct": (
            getattr(doc, "half_wholesale_pct", None) if show_profits else None
        ),
        "offer_diff": (
            getattr(doc, "offer_diff", None) if show_profits else None
        ),
        "offer_pct": (
            getattr(doc, "offer_pct", None) if show_profits else None
        ),
        "updated_at": (
            doc.updated_at.isoformat()
            if getattr(doc, "updated_at", None)
            else None
        ),
        "is_deleted": bool(doc.is_deleted),
    }

    # حمولة مقسمة بالقسم: كل قسم بحقوله المسموحة بس. الحقول المسطّحة
    # فوق تفضل للأجهزة القديمة (مقصورة على الأقسام اللي المستخدم مالكها).
    if sections is not None:
        data["prices"] = _section_prices(doc, sections)

    if action is not None:
        data["action"] = action

    return data


# ============================================================
# 1. حفظ صنف (إضافة أو تعديل)
# ============================================================

# يحفظ صنفًا جديدًا أو يعدّل صنفًا قائمًا بنفس قواعد التكويد
async def save_item(db, data, profile: dict) -> dict:
    try:
        company_code = data.company_code
        code = data.code

        # قفل (شركة، كود): جهازان أوفلاين بنفس الكود يتسلسلان
        await lock_save(db, ("items", company_code))

        if not code:
            raise HTTPException(
                status_code=400,
                detail="الكود مطلوب ولا يمكن أن يكون فارغاً",
            )

        _may_costs = may_view_costs(profile)
        _may_edit_prices = may_edit_prices(profile)

        stmt = select(Item).where(
            Item.company_code == company_code,
            Item.code == code,
        )
        existing = (await db.execute(stmt)).scalar_one_or_none()

        # كود مولَّد تلقائيًا واتصادم: الأصناف كودها يدخله المستخدم،
        # فأي إشارة توليد تلقائي متصادمة تُرفض بوضوح (نفس سلوك التكويد)
        if existing is not None and getattr(data, "provisional_code", False):
            raise HTTPException(
                status_code=409,
                detail=(
                    f"الكود {code} مستخدم بالفعل في الأصناف. "
                    "افتح العملية من شاشة المرفوضات وعدّل الكود ثم أعد المحاولة."
                ),
            )

        # ------------------------------------------------------
        # تعديل موجود
        # ------------------------------------------------------
        if existing:

            # تعديل الأسعار صلاحية مستقلة: تغيير أي سعر بدونها مرفوض
            if not _may_edit_prices and _prices_changed(
                data, existing, visible_prices(profile)
            ):
                raise HTTPException(
                    status_code=403,
                    detail="ليس لديك صلاحية تعديل أسعار الأصناف",
                )

            existing.name = data.name

            if _provided(data, "barcode"):
                existing.barcode = _value(data, "barcode", "") or ""

            if _provided(data, "unit"):
                existing.unit = normalize_unit(_value(data, "unit"))

            # تأكيد الصفر الصريح بلا حق تكلفة = رفض، لا تجاهل صامت
            if not _may_costs and getattr(
                data, "confirm_zero_cost", False
            ):
                raise HTTPException(
                    status_code=403,
                    detail="تأكيد سعر الشراء الصفري يتطلب صلاحية سعر الشراء",
                )

            # حقول التكلفة: من لا يملك حق التكلفة لا يغيّر القيم المخزنة
            if _may_costs:
                # سعر الجملة يتغير فقط لو الحقل اتبعت فعلاً (زي سعر البيع):
                # عميل قديم أو شاشة لا ترسل الحقل ما تصفّرش سعرًا مخزّنًا.
                if _provided(data, "wholesale_price"):
                    if not getattr(existing, "cost_pending", False):
                        existing.wholesale_price = _value(
                            data, "wholesale_price", 0.0
                        )
                    elif (
                        (_value(data, "wholesale_price", 0.0) or 0.0) != 0.0
                        or getattr(data, "confirm_zero_cost", False)
                    ):
                        # صنف "غير محدد": إزالة العلامة تتطلب نية صريحة
                        existing.wholesale_price = _value(
                            data, "wholesale_price", 0.0
                        )
                        existing.cost_pending = False

                # الأسعار الجديدة: لا تتغير إلا لو مبعوتة بقيمة فعلية.
                # NULL = "مش مرسل" مش "امسح": شاشة التكويد بتبعت الحقلين
                # في كل حفظ، وجهاز بكاش قديم (أو مستخدم مش شايفهما)
                # كان NULL منه يمسح قيمة حددها غيره. التفريغ عمدًا
                # محتاج قيمة صريحة/واجهة مخصصة (مش موجودة دلوقتي).
                for _field in ITEM_NULL_PRICE_FIELDS:
                    if not _provided(data, _field):
                        continue
                    _new_price = _value(data, _field, None)
                    if _new_price is None:
                        continue
                    setattr(existing, _field, _new_price)

                # المسح الصريح (زرار «مسح السعر»): إشارة منفصلة عن NULL،
                # ومحتاج مفتاح تعديل أسعار التكويد — مش حق العرض
                if section_may_edit_prices("coding", profile):
                    for _field in getattr(
                            data, "clear_price_fields", None) or []:
                        if _field in ITEM_NULL_PRICE_FIELDS:
                            setattr(existing, _field, None)

            if _provided(data, "selling_price"):
                existing.selling_price = _value(data, "selling_price", 0.0)

            if _may_costs:
                if _provided(data, "profit_margin"):
                    existing.profit_margin = _value(data, "profit_margin", 0.0)
                if _provided(data, "profit_percent"):
                    existing.profit_percent = _value(
                        data, "profit_percent", 0.0
                    )

            # الفرق والنسبة يتحدثان مع أي تغيير في أي سعر
            recompute_derived(existing)

            existing.updated_at = datetime.datetime.utcnow()

            # لو كان محذوفًا وتم حفظه مرة أخرى يرجع Active
            was_deleted = bool(existing.is_deleted)
            existing.is_deleted = False

            action = "insert" if was_deleted else "update"
            row = existing

        # ------------------------------------------------------
        # إضافة جديدة
        # ------------------------------------------------------
        else:
            row = Item(
                company_code=company_code,
                code=code,
                name=data.name,
                barcode=_value(data, "barcode", "") or "",
                unit=normalize_unit(
                    _value(data, "unit", ITEM_UNIT_DEFAULT)
                ),
                # من لا يملك حق التكلفة لا يزوّد سعراً: الصفر
                # المخزن "غير محدد" لا صفراً مصرَّحاً به
                wholesale_price=(
                    (_value(data, "wholesale_price", 0.0) or 0.0)
                    if (_may_costs and _may_edit_prices)
                    else 0.0
                ),
                cost_pending=not (_may_costs and _may_edit_prices),
                selling_price=(
                    (_value(data, "selling_price", 0.0) or 0.0)
                    if _may_edit_prices
                    else 0.0
                ),
                half_wholesale_price=(
                    _value(data, "half_wholesale_price", None)
                    if (_may_costs and _may_edit_prices)
                    else None
                ),
                offer_price=(
                    _value(data, "offer_price", None)
                    if (_may_costs and _may_edit_prices)
                    else None
                ),
                profit_margin=(
                    (_value(data, "profit_margin", 0.0) or 0.0)
                    if _may_costs
                    else 0.0
                ),
                profit_percent=(
                    (_value(data, "profit_percent", 0.0) or 0.0)
                    if _may_costs
                    else 0.0
                ),
                updated_at=datetime.datetime.utcnow(),
                is_deleted=False,
            )

            # الفرق والنسبة محسوبان ومخزنان من أول حفظ
            recompute_derived(row)

            db.add(row)

            action = "insert"

        await db.commit()

        await db.refresh(row)

        # ------------------------------------------------------
        # WebSocket: نفس نوع حدث التكويد عشان كل الأجهزة
        # (القديمة والجديدة) تعرف تحدّث كتالوج الأصناف
        # ------------------------------------------------------
        await manager.broadcast(
            company_code,
            {
                "type": "coding",
                "action": action,
                "data": serialize_item(row, action=action,
                                       sections=all_price_sections()),
            },
        )

        return {
            "status": "success",
            "message": "تم حفظ الصنف بنجاح",
            "code": code,
            "action": action,
        }

    except HTTPException:
        raise

    except IntegrityError as e:
        # تعارض الكود (سباق بين جهازين على نفس الكود): رسالة مفهومة
        # بدل 500، والقيد الفريد على (الشركة، الكود) هو الحكم الأخير.
        await db.rollback()
        if "items" in str(getattr(e, "orig", e)).lower() or "unique" in str(
            getattr(e, "orig", e)
        ).lower():
            raise HTTPException(
                status_code=409,
                detail=(
                    f"الكود {code} مستخدم بالفعل في الأصناف. "
                    "حدّث القائمة ثم أعد المحاولة بكود آخر."
                ),
            )
        raise HTTPException(
            status_code=409,
            detail="تعارض في حفظ الصنف: السجل موجود بالفعل. حدّث القائمة ثم أعد المحاولة.",
        )

    except Exception as e:
        await db.rollback()

        raise HTTPException(
            status_code=500,
            detail=f"خطأ في السيرفر: {str(e)}",
        )


# ============================================================
# 2. قائمة الأصناف
# ============================================================

# يجيب أصناف الشركة غير المحذوفة مرتبة بالكود
async def list_items(
    db,
    company_code: str,
    visible=None,
    sections=None,
) -> list[dict]:
    stmt = (
        select(Item)
        .where(
            Item.company_code == company_code,
            Item.is_deleted.is_(False),
        )
        .order_by(Item.code)
    )
    docs = (await db.execute(stmt)).scalars().all()

    results = [
        serialize_item(doc, visible=visible, sections=sections)
        for doc in docs
    ]

    results.sort(key=lambda x: code_sort_key(x.get("code", "")))

    return results


# ============================================================
# تحديث الصنف من مستند (سويتش «تحديث التكويد» في المشتريات/الجرد)
# ============================================================

# يحدّث صنفًا من سطر مستند: الاسم وسعر الجملة فقط، وباقي الحقول
# (باركود، وحدة، سعر بيع، نص جملة، عرض خاص) تفضل زي ما هي.
# مش موجود = يُنشأ بالكود والاسم والسعر والوحدة الافتراضية.
async def upsert_item_from_document(
    db,
    company_code: str,
    code,
    name,
    wholesale_price,
    unit_default=None,
):
    text_code = str(code or "").strip()
    if not text_code:
        return None, None
    row = (await db.execute(select(Item).where(
        Item.company_code == company_code,
        Item.code == text_code,
    ))).scalar_one_or_none()

    text_name = str(name or "").strip()
    price = float(wholesale_price or 0.0)

    if row is None:
        row = Item(
            company_code=company_code,
            code=text_code,
            name=text_name or text_code,
            unit=normalize_unit(unit_default),
            wholesale_price=price,
            selling_price=0.0,
            cost_pending=False,
            is_deleted=False,
            updated_at=datetime.datetime.utcnow(),
        )
        recompute_derived(row)
        db.add(row)
        return row, "insert"

    if text_name:
        row.name = text_name
    row.wholesale_price = price
    # سعر صريح من مستند = سعر معروف، مش "غير محدد"
    row.cost_pending = False
    row.is_deleted = False
    recompute_derived(row)
    row.updated_at = datetime.datetime.utcnow()
    return row, "update"


# ============================================================
# 3. حذف صنف — Soft Delete
# ============================================================

# يحذف صنفًا حذفًا ناعمًا ويبث الحدث
async def delete_item(db, company_code: str, code: str) -> dict:
    try:
        stmt = select(Item).where(
            Item.company_code == company_code,
            Item.code == code,
        )
        existing = (await db.execute(stmt)).scalar_one_or_none()

        if not existing:
            raise HTTPException(
                status_code=404,
                detail="الصنف غير موجود",
            )

        if existing.is_deleted:
            return {
                "status": "success",
                "message": "الصنف محذوف بالفعل",
            }

        existing.is_deleted = True
        existing.updated_at = datetime.datetime.utcnow()

        await db.commit()
        await db.refresh(existing)

        await manager.broadcast(
            company_code,
            {
                "type": "coding",
                "action": "delete",
                "data": {
                    "id": existing.id,
                    "company_code": company_code,
                    "category": ITEM_CATEGORY,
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
            "message": "تم حذف الصنف بنجاح",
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
# 4. التغييرات التزايدية
# ============================================================

# يجيب تغييرات الأصناف منذ وقت معيّن (بما فيها المحذوف)
async def items_changes(
    db,
    company_code: str,
    since_dt: datetime.datetime,
    visible=None,
    sections=None,
) -> list[dict]:
    stmt = (
        select(Item)
        .where(
            Item.company_code == company_code,
            Item.updated_at >= since_dt,
        )
        .order_by(Item.updated_at)
    )
    docs = (await db.execute(stmt)).scalars().all()

    results = []
    for doc in docs:
        action = "delete" if doc.is_deleted else "update"
        results.append(
            serialize_item(doc, action=action, visible=visible,
                           sections=sections)
        )
    return results


# ============================================================
# 5. إضافة/إعادة تفعيل من شاشة الإعدادات
# ============================================================

# يضيف صنفًا بكود واسم فقط، أو يعيد تفعيل صنف محذوف بلا سعر
async def add_or_reactivate_item(
    db,
    company_code: str,
    code: str,
    name: str,
) -> dict:
    try:
        await lock_save(db, ("items", company_code))

        stmt = select(Item).where(
            Item.company_code == company_code,
            Item.code == code,
        )
        existing = (await db.execute(stmt)).scalar_one_or_none()

        if existing:
            if not existing.is_deleted:
                raise HTTPException(
                    status_code=400,
                    detail="هذا الكود موجود بالفعل في هذا القسم",
                )

            # إعادة التفعيل تصفّر السعر، فالصنف العائد "غير محدد"
            existing.name = name
            existing.barcode = ""
            existing.wholesale_price = 0.0
            existing.selling_price = 0.0
            existing.half_wholesale_price = None
            existing.offer_price = None
            existing.profit_margin = 0.0
            existing.profit_percent = 0.0
            existing.cost_pending = True
            existing.is_deleted = False
            recompute_derived(existing)
            existing.updated_at = datetime.datetime.utcnow()

            await db.commit()
            await db.refresh(existing)

            await manager.broadcast(
                company_code,
                {
                    "type": "coding",
                    "action": "insert",
                    "data": serialize_item(
                        existing, action="insert",
                        sections=all_price_sections()),
                },
            )

            return {
                "status": "success",
                "message": f"تم إعادة تفعيل {name} بنجاح",
                "action": "insert",
            }

        row = Item(
            company_code=company_code,
            code=code,
            name=name,
            barcode="",
            unit=ITEM_UNIT_DEFAULT,
            wholesale_price=0.0,
            selling_price=0.0,
            half_wholesale_price=None,
            offer_price=None,
            profit_margin=0.0,
            profit_percent=0.0,
            # لا مدخل سعر في هذه النقطة: الصنف "غير محدد"
            cost_pending=True,
            updated_at=datetime.datetime.utcnow(),
            is_deleted=False,
        )

        recompute_derived(row)

        db.add(row)

        await db.commit()
        await db.refresh(row)

        await manager.broadcast(
            company_code,
            {
                "type": "coding",
                "action": "insert",
                "data": serialize_item(
                    row, action="insert",
                    sections=all_price_sections()),
            },
        )

        return {
            "status": "success",
            "message": f"تم إضافة {name} بنجاح",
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
