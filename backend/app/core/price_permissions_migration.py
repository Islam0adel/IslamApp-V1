# backend/app/core/price_permissions_migration.py
"""ترحيل صلاحيات الأسعار إلى نموذج «17 مفتاحًا» (13 عرض + 4 تعديل).

القواعد (قرار المالك):
- اسم القسم «حسابات الموردين» بقى «المشتريات»: بيانات مخزّنة قديمة
  بتتنقل للاسم الجديد أول حاجة.
- الرؤية الحالية بتتنقل لمفاتيح العرض المكافئة، فمحدش يفقد رؤية سعر
  شايفه اليوم:
  * «التكويد/سعر الشراء» → عرض سعر الجملة في التكويد والمشتريات والجرد،
    وعرض نص الجملة وعرض سعر خاص في التكويد (كان بيفتحهم).
  * «المبيعات/عرض سعر الجملة» → عرض سعر الجملة في المبيعات.
  * «المبيعات/عرض نص الجملة» و«عرض سعر خاص» → نفس مفتاح العرض في
    التكويد والمبيعات (نفس ما كانوا بيفتحوه).
  * «رصيد المخزون/عرض سعر الجملة» يفضل زي ما هو.
- مفتاحا التعديل الجديدان يبدآن مفتوحين (المشتريات/تعديل سعر الجملة،
  حركة الجرد/تعديل الأسعار)؛ المفتاحان القديمان (تعديل الأسعار في
  التكويد، تغيير سعر البيع في المبيعات) ما بيتلمسوش.
- مفتاح «التقارير/عرض أسعار التكلفة» (السابع عشر) بيتدي لكل من كان
  بيشوف أرقام التكلفة في التقارير، ويبدأ مقفولًا لغيره.
"""
from copy import deepcopy

# الأقسام
CODING = "التكويد"
SALES = "المبيعات"
PURCHASES = "المشتريات"
INVENTORY = "حركة الجرد"
STOCK = "رصيد المخزون"
REPORTS = "التقارير"

# الأقسام اللي ليها مفاتيح الأسعار الجديدة
PRICE_SECTIONS = (CODING, SALES, PURCHASES, INVENTORY)

# اسم القسم القديم
LEGACY_PURCHASES = "حسابات الموردين"

# مفاتيح العرض لكل سعر (11 مفتاح عرض) — نفس أسماء items_store
VIEW_KEYS = {
    "selling_price": "عرض سعر البيع",
    "wholesale_price": "عرض سعر الجملة",
    "half_wholesale_price": "عرض نص الجملة",
    "offer_price": "عرض سعر خاص",
}

# مفتاح تعديل واحد لكل صفحة (4 مفاتيح) — يبدأ الكل مقفولًا
EDIT_KEYS = {
    # المفتاحان القديمان بأسمائهما (تعديل الأسعار في التكويد، تغيير سعر
    # البيع في المبيعات) ما بيتلمسوش؛ الجديدان يبدأان مفتوحين.
    CODING: "تعديل الأسعار",
    SALES: "تغيير سعر البيع",
    PURCHASES: "تعديل سعر الجملة",
    INVENTORY: "تعديل الأسعار",
}

# أقسام إعدادات الشركة (مش أسعار): مفاتيحها في السقف عشان تبقى قابلة
# للتفويض وتشتغل مع سياسة شركة مفعّلة
COMPANY_SETTING_SECTIONS = {
    "الكود الافتراضى": ("إظهار الكود الافتراضى", "تعديل الكود الافتراضى"),
    # تكويد التسعير: قسم جديد يبدأ مقفول، والأدمن يفتحه من مراجعة الصلاحيات
    "تكويد التسعير": ("إظهار تكويد التسعير", "تعديل تكويد التسعير"),
}

# مفاتيح عرض جديدة في أقسام موجودة: تتضاف لسقف الشركة عشان تبقى قابلة
# للتفويض. القيمة الافتراضية True = مفيش حد بيفقد بيانات كان شايفها،
# والأدمن يقفلها من مراجعة صلاحيات الشركة.
COMPANY_EXTRA_KEYS = {
    "تسويات الموردين": ("عرض المبالغ",),
}

# مفتاح التقارير: أرقام التكلفة في التقارير (بديل canViewCostPrices)
REPORT_COST_KEY = "عرض أسعار التكلفة"

# مفاتيح التعديل اللي تبدأ مفتوحة (الجديدة فقط)
EDIT_KEYS_OPEN = {PURCHASES, INVENTORY}

# الأسعار اللي كل قسم عنده مفاتيحها (4 + 4 + 1 + 1 = 10 حقول عرض)
# سعر البيع في الجرد ظاهر للجميع (PUBLIC_PRICES) — مالوش مفتاح
SECTION_PRICES = {
    CODING: tuple(VIEW_KEYS),
    SALES: tuple(VIEW_KEYS),
    PURCHASES: ("wholesale_price",),
    INVENTORY: ("wholesale_price",),
}


def _read(perms: dict, name: str) -> dict:
    section = perms.get(name)
    return section if isinstance(section, dict) else {}


# قسم للكتابة: يُنشأ عند الحاجة فقط
def _section(perms: dict, name: str) -> dict:
    section = perms.get(name)
    if not isinstance(section, dict):
        section = {}
        perms[name] = section
    return section


def _grant(perms: dict, category: str, key: str) -> bool:
    section = _section(perms, category)
    if section.get(key) is True:
        return False
    section[key] = True
    return True


def rename_legacy_sections(permissions) -> tuple[dict, int]:
    """ينقل بيانات القسم القديم «حسابات الموردين» إلى «المشتريات»."""
    if not isinstance(permissions, dict):
        return permissions, 0
    if LEGACY_PURCHASES not in permissions:
        return permissions, 0
    perms = deepcopy(permissions)
    old = perms.pop(LEGACY_PURCHASES)
    if not isinstance(old, dict):
        return perms, 1
    current = perms.get(PURCHASES)
    merged = dict(old)
    if isinstance(current, dict):
        merged.update(current)
    perms[PURCHASES] = merged
    return perms, 1


def _is_on(perms: dict, category: str, key: str) -> bool:
    section = perms.get(category)
    return isinstance(section, dict) and section.get(key) is True


# مفاتيح ملغاة من الكتالوج (نموذج 13 مفتاحًا): تتشال من أي بيانات مخزّنة
RETIRED_KEYS = {
    PURCHASES: ("عرض نص الجملة", "عرض سعر خاص"),
    INVENTORY: ("عرض نص الجملة", "عرض سعر خاص", "عرض سعر البيع"),
    # مفتاح التكويد القديم: بيتمنح المفاتيح المكافئة قبل شيله
    CODING: ("سعر الشراء",),
    SALES: ("تعديل الأسعار",),
}


def drop_retired_keys(perms: dict) -> int:
    """يشيل المفاتيح الملغاة من خريطة مخزّنة ويرجّع عدد اللي اتشال."""
    removed = 0
    for category, keys in RETIRED_KEYS.items():
        section = perms.get(category)
        if not isinstance(section, dict):
            continue
        for key in keys:
            if key in section:
                section.pop(key, None)
                removed += 1
    return removed


def upgrade_price_permissions(permissions, *, ceiling: bool = False):
    """يرجّع (خريطة جديدة، عدد المفاتيح اللي اتغيرت)."""
    if not isinstance(permissions, dict):
        return permissions, 0

    perms, renamed = rename_legacy_sections(permissions)
    perms = deepcopy(perms)
    changed = renamed
    # نقرأ الحقوق القديمة قبل شيل المفاتيح الملغاة
    has_coding_cost = _is_on(perms, CODING, "سعر الشراء")

    # المفاتيح الملغاة تتشال بعد قراءة الحقوق القديمة
    changed += drop_retired_keys(perms)
    sales_wholesale = _is_on(perms, SALES, "عرض سعر الجملة")
    sales_half = _is_on(perms, SALES, "عرض نص الجملة")
    sales_offer = _is_on(perms, SALES, "عرض سعر خاص")

    # سقف الشركة: كل مفاتيح الأقسام موجودة (قابلة للتفويض) بقيمة false
    if ceiling:
        reports = _section(perms, REPORTS)
        if REPORT_COST_KEY not in reports:
            reports[REPORT_COST_KEY] = False
            changed += 1
        # مفاتيح عرض جديدة في أقسام موجودة: True افتراضيًا
        for section_name, keys in COMPANY_EXTRA_KEYS.items():
            section = _section(perms, section_name)
            for key in keys:
                if key not in section:
                    section[key] = True
                    changed += 1
        # أقسام إعدادات الشركة: مفاتيحها في السقف (قابلة للتفويض)
        for section_name, keys in COMPANY_SETTING_SECTIONS.items():
            section = perms.get(section_name)
            if not isinstance(section, dict):
                section = {}
                perms[section_name] = section
            for key in keys:
                if key not in section:
                    section[key] = False
                    changed += 1
        for category in PRICE_SECTIONS:
            section = perms.get(category)
            if not isinstance(section, dict):
                section = {}
                perms[category] = section
            keys = [VIEW_KEYS[field] for field in SECTION_PRICES[category]]
            keys.append(EDIT_KEYS[category])
            for key in keys:
                if key not in section:
                    # مفتاحا التعديل الجديدان يبدأان مفتوحين (قرار المالك)
                    open_key = (key == EDIT_KEYS[category]
                                and category in EDIT_KEYS_OPEN)
                    section[key] = True if open_key else False
                    changed += 1

    # مفاتيح عرض جديدة في أقسام موجودة: تتكتب صريحة True في مستند كل
    # مستخدم، عشان بعد الترحيل يكون «المفتاح مش موجود = مقفول»، وإقفال
    # المفتاح في سقف الشركة يمنعه فعلاً (التقاطع بيسقّط المفتاح).
    if not ceiling:
        for section_name, keys in COMPANY_EXTRA_KEYS.items():
            for key in keys:
                if _grant(perms, section_name, key):
                    changed += 1

    # نقل الرؤية الحالية إلى مفاتيح العرض المكافئة
    if has_coding_cost:
        for category in (CODING, PURCHASES, INVENTORY):
            if _grant(perms, category, VIEW_KEYS["wholesale_price"]):
                changed += 1
        for field in ("half_wholesale_price", "offer_price"):
            if _grant(perms, CODING, VIEW_KEYS[field]):
                changed += 1

    if sales_wholesale:
        if _grant(perms, SALES, VIEW_KEYS["wholesale_price"]):
            changed += 1
    if sales_half:
        for category in (SALES, CODING):
            if _grant(perms, category, VIEW_KEYS["half_wholesale_price"]):
                changed += 1
    if sales_offer:
        for category in (SALES, CODING):
            if _grant(perms, category, VIEW_KEYS["offer_price"]):
                changed += 1

    # مفتاح التقارير: أي حد كان بيشوف أرقام التكلفة في التقارير
    # (canViewCostPrices = أي من الحقوق الثلاثة القديمة) بياخده true
    stock_wholesale = _is_on(perms, STOCK, "عرض سعر الجملة")
    if has_coding_cost or sales_wholesale or stock_wholesale:
        if _grant(perms, REPORTS, REPORT_COST_KEY):
            changed += 1

    # مفتاحا التعديل الجديدان (المشتريات/تعديل سعر الجملة، حركة الجرد/
    # تعديل الأسعار) يبدأان مفتوحين للمستخدمين الحاليين كمان.
    for category in EDIT_KEYS_OPEN:
        if _grant(perms, category, EDIT_KEYS[category]):
            changed += 1

    return perms, changed


# ============================================================
# تشغيل الترحيل على البيانات المخزّنة (سقف الشركة + حسابات المستخدمين)
# ============================================================

async def upgrade_company_policies(session) -> dict:
    """يرقّي سياسات الشركات (المسودة والفعالة) ويرجّع الأعداد."""
    from sqlalchemy import select

    from app.core.models import CompanyPermissionPolicy

    counts = {"policies": 0, "changed": 0, "failed": 0}
    rows = (await session.execute(
        select(CompanyPermissionPolicy))).scalars().all()
    for row in rows:
        try:
            touched = 0
            for field in ("active", "draft"):
                configuration = getattr(row, field)
                if not isinstance(configuration, dict):
                    continue
                new_config = dict(configuration)
                ceiling, changed = upgrade_price_permissions(
                    configuration.get("company_permissions") or {},
                    ceiling=True)
                if changed:
                    new_config["company_permissions"] = ceiling
                    touched += changed
                admins = configuration.get("admin_profiles")
                if isinstance(admins, dict):
                    new_admins = {}
                    for uid, profile in admins.items():
                        if not isinstance(profile, dict):
                            new_admins[uid] = profile
                            continue
                        new_profile = dict(profile)
                        for key in ("operating_permissions",
                                    "delegable_permissions"):
                            upgraded, c = upgrade_price_permissions(
                                profile.get(key) or {})
                            if c:
                                new_profile[key] = upgraded
                                touched += c
                        new_admins[uid] = new_profile
                    new_config["admin_profiles"] = new_admins
                if touched:
                    setattr(row, field, new_config)
            if touched:
                counts["changed"] += touched
                counts["policies"] += 1
        except Exception as exc:  # noqa: BLE001 - شركة بايظة ما توقفش الترحيل
            counts["failed"] += 1
            print(f"⚠️ ترحيل صلاحيات الأسعار: سياسة {row.company_code} فشلت: {exc}")
    if counts["changed"]:
        await session.commit()
    return counts


# علامة إتمام ترحيل المستخدمين: بعد أول نجاح ما بنقرأش Firestore تاني
MIGRATION_MARKER_COLLECTION = "system_migrations"
# v2: نموذج الـ17 مفتاحًا أضاف «التقارير/عرض أسعار التكلفة» وشال مفاتيح
# ملغاة. العلامة v1 كانت بتوقف الترحيل نهائيًا فالمستخدمون ما خدوش المفتاح
# الجديد ولا اتفلترت مفاتيحهم. v2 بتشغّل الترحيل (Idempotent) مرة كمان.
MIGRATION_MARKER_DOC = "price_permissions_v2"


def _marker_ref(firestore_client):
    return (firestore_client
            .collection(MIGRATION_MARKER_COLLECTION)
            .document(MIGRATION_MARKER_DOC))


def users_migration_done(firestore_client) -> bool:
    if firestore_client is None:
        return False
    try:
        snapshot = _marker_ref(firestore_client).get()
        data = snapshot.to_dict() or {}
        return bool(getattr(snapshot, "exists", False) and data.get("done"))
    except Exception as exc:  # noqa: BLE001 - العلامة ما توقفش الإقلاع
        print(f"⚠️ ترحيل صلاحيات الأسعار: تعذّر قراءة علامة الإتمام: {exc}")
        return False


def mark_users_migration_done(firestore_client) -> None:
    if firestore_client is None:
        return
    try:
        import datetime as _dt
        _marker_ref(firestore_client).set({
            "done": True,
            "at": _dt.datetime.utcnow().isoformat(),
        })
    except Exception as exc:  # noqa: BLE001 - العلامة ما توقفش الإقلاع
        print(f"⚠️ ترحيل صلاحيات الأسعار: تعذّر كتابة علامة الإتمام: {exc}")


async def upgrade_user_permissions(firestore_client) -> dict:
    """يرقّي صلاحيات المستخدمين المخزنة في Firestore (idempotent)."""
    counts = {"users": 0, "changed": 0, "failed": 0, "skipped": 0}
    if firestore_client is None:
        return counts
    if users_migration_done(firestore_client):
        # اتعمل مرة ونجح: مفيش قراءة لكل المستخدمين تاني
        counts["skipped"] = 1
        return counts
    try:
        docs = list(firestore_client.collection("users").stream())
    except Exception as exc:  # noqa: BLE001 - فشل الاتصال ما يوقفش الباك إند
        print(f"⚠️ ترحيل صلاحيات الأسعار: تعذّر قراءة المستخدمين: {exc}")
        return counts
    for doc in docs:
        try:
            data = doc.to_dict() or {}
            permissions = data.get("permissions")
            if not isinstance(permissions, dict):
                continue
            upgraded, changed = upgrade_price_permissions(permissions)
            if not changed:
                continue
            doc.reference.update({"permissions": upgraded})
            counts["users"] += 1
            counts["changed"] += changed
        except Exception as exc:  # noqa: BLE001 - مستخدم بايظ ما يوقفش الترحيل
            counts["failed"] += 1
            print(f"⚠️ ترحيل صلاحيات الأسعار: مستخدم {doc.id} فشل: {exc}")
    return counts


async def run_price_permissions_migration(session, firestore_client=None):
    """التشغيل الكامل عند الإقلاع: سقف الشركات ثم المستخدمين، مع طباعة الأعداد."""
    policies = await upgrade_company_policies(session)
    users = await upgrade_user_permissions(firestore_client)
    if not users.get("skipped") and not users.get("failed"):
        mark_users_migration_done(firestore_client)
    print(
        "✅ ترحيل صلاحيات الأسعار: "
        f"سياسات {policies['policies']} (مفاتيح {policies['changed']}) · "
        f"مستخدمون {users['users']} (مفاتيح {users['changed']}) · "
        f"فشل {policies['failed'] + users['failed']}"
    )
    return {"policies": policies, "users": users}
