"""قبول نموذج 16 مفتاحًا من جهة الخادم: مفتاح لكل سعر/قسم، شرط السويتش
المزدوج، وترحيل idempotent ما يضيّعش حقًا شايفه المستخدم اليوم."""
import asyncio
import uuid

import pytest
from fastapi import HTTPException
from sqlalchemy import select
from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine

from app.core import items_store, models, price_permissions_migration as ppm
from app.routes import inventory as inv
from app.routes import supplier as sup

PRICE_FIELDS = ("selling_price", "wholesale_price",
                "half_wholesale_price", "offer_price")
SECTIONS = ("coding", "sales", "purchases", "inventory")


def _profile(**sections):
    return {"role": "employee", "company_id": "C1", "uid": "u1",
            "permissions": sections}


# ------------------------------------------------------------
# 1) الـ16 مفتاحًا: العدد والأسماء من جهة الخادم
# ------------------------------------------------------------

def test_trimmed_keys_exact_names():
    views = []
    for section in SECTIONS:
        category = items_store.PRICE_SECTION_CATEGORIES[section]
        for field in items_store.SECTION_PRICES[section]:
            views.append((category, items_store.PRICE_VIEW_KEYS[field]))
    # 4 + 4 + 1 + 2 = 11 حقلًا (الجرد بيصدر سعر البيع علنًا مع الجملة)
    assert len(views) == 11
    assert len(set(views)) == len(views)
    public = [v for v in views if v in (
        ("المبيعات", "عرض سعر البيع"), ("التكويد", "عرض سعر البيع"))]
    assert len(public) == 2
    edits = [(items_store.PRICE_SECTION_CATEGORIES[s],
              items_store.SECTION_EDIT_KEYS[s]) for s in SECTIONS]
    assert edits == [
        ("التكويد", "تعديل الأسعار"),
        ("المبيعات", "تغيير سعر البيع"),
        ("المشتريات", "تعديل سعر الجملة"),
        ("حركة الجرد", "تعديل الأسعار"),
    ]
    # 10 مفاتيح عرض + مفتاح رصيد المخزون القديم + مفتاح التقارير = 12
    assert items_store.STOCK_VIEW_CHECKS == [("رصيد المخزون", "عرض سعر الجملة")]
    assert items_store.REPORT_VIEW_CHECKS == [
        ("التقارير", "عرض أسعار التكلفة")]
    assert len(views) + 2 == 13 and len(edits) == 4
    # الإجمالي 16 مفتاحًا في الكتالوج (12 عرض + 4 تعديل)، ومفتاح «سعر الشراء»
    # القديم في التكويد موجود كمان = 17 خانة صلاحية للأسعار.
    assert len(views) + 2 + len(edits) == 17


# ------------------------------------------------------------
# 2) كل مفتاح عرض يفتح سعره في قسمه فقط
# ------------------------------------------------------------

@pytest.mark.parametrize("section", SECTIONS)
@pytest.mark.parametrize("field", PRICE_FIELDS)
def test_view_key_opens_only_its_section(section, field):
    if field not in items_store.SECTION_PRICES[section]:
        pytest.skip("القسم مالوش المفتاح ده")
    if (section, field) in items_store.PUBLIC_PRICES:
        pytest.skip("سعر علني بلا مفتاح")
    if field == "selling_price":
        pytest.skip("سعر البيع علني في التكويد والمبيعات ورصيد المخزون")
    category = items_store.PRICE_SECTION_CATEGORIES[section]
    profile = _profile(**{category: {items_store.PRICE_VIEW_KEYS[field]: True}})
    assert field in items_store.section_visible_prices(section, profile)
    for other in SECTIONS:
        if other == section:
            continue
        if field not in items_store.SECTION_PRICES[other]:
            continue
        if (other, field) in items_store.PUBLIC_PRICES:
            continue
        assert field not in items_store.section_visible_prices(other, profile)


@pytest.mark.parametrize("section", SECTIONS)
def test_edit_key_governs_only_its_section(section):
    category = items_store.PRICE_SECTION_CATEGORIES[section]
    key = items_store.SECTION_EDIT_KEYS[section]
    profile = _profile(**{category: {key: True}})
    assert items_store.section_may_edit_prices(section, profile)
    for other in SECTIONS:
        if other == section:
            continue
        assert not items_store.section_may_edit_prices(other, profile)


def test_selling_price_in_sales_and_inventory_is_public():
    assert "selling_price" in items_store.section_visible_prices(
        "sales", _profile())
    # والجرد كذلك: سعر البيع ظاهر للجميع، الجملة هي اللي بمفتاح
    assert "selling_price" in items_store.section_visible_prices(
        "inventory", _profile())
    assert "wholesale_price" not in items_store.section_visible_prices(
        "inventory", _profile())


# ------------------------------------------------------------
# 3) شرط السويتش المزدوج (مفتاح التعديل AND عرض سعر الجملة)
# ------------------------------------------------------------

class _Req:
    def __init__(self, payload, profile):
        self._payload = payload
        self.state = type("S", (), {"auth_user": dict(profile)})()

    async def json(self):
        return self._payload


async def _noop(*_a, **_k):
    return None


def _supplier_payload(add_to_coding=True):
    return {
        "company_code": "C1", "branch_code": "B1", "store_code": "S1",
        "serial": 0, "date": "2026-12-24", "supplier_name": "مورد",
        "payment_method": "نقدي", "treasury": "T1",
        "is_add_to_store": False, "is_add_to_coding": add_to_coding,
        "employee": "مستخدم",
        "items": [{"code": "P1", "name": "صنف", "quantity": 1,
                   "price": 12.0, "type": "وارد", "discountRate": 0.0,
                   "discountAmount": 0.0, "total": 12.0}],
        "total_amount": 12.0, "paid_amount": 12.0,
    }


def _inventory_payload(add_to_coding=True):
    return {
        "company_code": "C1", "branch_code": "B1", "store_code": "S1",
        "serial": 0, "date": "2026-12-24", "inventory_type": "وارد",
        "is_add_to_coding": add_to_coding, "employee": "مستخدم",
        "items": [{"code": "P1", "name": "صنف", "quantity": 1,
                   "wholesalePrice": 12.0, "retailPrice": 15.0,
                   "wholesaleValue": 12.0, "retailValue": 15.0}],
        "total_wholesale": 12.0, "total_retail": 15.0,
    }


async def _with_db(tmp_path, body):
    engine = create_async_engine(
        "sqlite+aiosqlite:///" + str(tmp_path / "acc.db"))
    factory = async_sessionmaker(engine, expire_on_commit=False)
    try:
        async with engine.begin() as conn:
            await conn.run_sync(models.Base.metadata.create_all)
        async with factory() as db:
            db.add(models.Item(company_code="C1", code="P1", name="قديم",
                               wholesale_price=10.0, selling_price=25.0))
            await db.commit()
            return await body(db)
    finally:
        await engine.dispose()


SWITCH_CASES = [
    # (تعديل, عرض جملة, مسموح؟)
    (True, True, True),
    (True, False, False),
    (False, True, False),
    (False, False, False),
]


@pytest.mark.parametrize("edit,view,allowed", SWITCH_CASES)
def test_supplier_switch_double_condition(tmp_path, monkeypatch,
                                          edit, view, allowed):
    monkeypatch.setattr(sup.manager, "broadcast", _noop)

    async def body(db):
        perms = {"المشتريات": {"اضافة": True, "تعديل": True}}
        if edit:
            perms["المشتريات"]["تعديل سعر الجملة"] = True
        if view:
            perms["المشتريات"]["عرض سعر الجملة"] = True
        profile = {"role": "employee", "company_code": "C1", "uid": "u1",
                   "permissions": perms}
        payload = _supplier_payload()
        if not allowed:
            with pytest.raises(HTTPException) as exc:
                await sup.save_supplier_transaction(
                    _Req(payload, profile),
                    sup.SupplierTransactionModel(**payload), db)
            assert exc.value.status_code == 403
            row = (await db.execute(select(models.Item))).scalars().one()
            assert row.wholesale_price == 10.0
            return
        await sup.save_supplier_transaction(
            _Req(payload, profile),
            sup.SupplierTransactionModel(**payload), db)
        row = (await db.execute(select(models.Item))).scalars().one()
        assert row.wholesale_price == 12.0

    asyncio.run(_with_db(tmp_path, body))


@pytest.mark.parametrize("edit,view,allowed", SWITCH_CASES)
def test_inventory_switch_double_condition(tmp_path, monkeypatch,
                                           edit, view, allowed):
    monkeypatch.setattr(inv.manager, "broadcast", _noop)

    async def body(db):
        perms = {"حركة الجرد": {"اضافة": True, "تعديل": True}}
        if edit:
            perms["حركة الجرد"]["تعديل الأسعار"] = True
        if view:
            perms["حركة الجرد"]["عرض سعر الجملة"] = True
        profile = {"role": "employee", "company_code": "C1", "uid": "u1",
                   "permissions": perms}
        payload = _inventory_payload()
        if not allowed:
            with pytest.raises(HTTPException) as exc:
                await inv.save_inventory(
                    _Req(payload, profile),
                    inv.InventoryModel(**payload), db)
            assert exc.value.status_code == 403
            row = (await db.execute(select(models.Item))).scalars().one()
            assert row.wholesale_price == 10.0
            return
        await inv.save_inventory(
            _Req(payload, profile), inv.InventoryModel(**payload), db)
        row = (await db.execute(select(models.Item))).scalars().one()
        assert row.wholesale_price == 12.0

    asyncio.run(_with_db(tmp_path, body))


def test_switch_hidden_but_direct_call_still_refused(tmp_path, monkeypatch):
    """الواجهة بتخفي السويتش؛ الطلب المباشر بالـAPI لازم يترفض بنفس الشرط."""
    monkeypatch.setattr(sup.manager, "broadcast", _noop)

    async def body(db):
        profile = {"role": "employee", "company_code": "C1", "uid": "u1",
                   "permissions": {"المشتريات": {
                       "اضافة": True, "تعديل": True,
                       "تعديل سعر الجملة": True}}}
        payload = _supplier_payload()
        with pytest.raises(HTTPException) as exc:
            await sup.save_supplier_transaction(
                _Req(payload, profile),
                sup.SupplierTransactionModel(**payload), db)
        assert exc.value.status_code == 403
        assert "تعديل أسعار الأصناف" in str(exc.value.detail)

    asyncio.run(_with_db(tmp_path, body))


# ------------------------------------------------------------
# 4) الترحيل: idempotent، وما يضيّعش حقًا شايفه المستخدم
# ------------------------------------------------------------

LEGACY_PROFILES = [
    {"التكويد": {"سعر الشراء": True}},
    {"المبيعات": {"عرض سعر الجملة": True}},
    {"المبيعات": {"عرض نص الجملة": True}},
    {"المبيعات": {"عرض سعر خاص": True}},
    {"المبيعات": {"عرض سعر الجملة": True, "عرض نص الجملة": True,
                  "عرض سعر خاص": True}},
    {"رصيد المخزون": {"عرض سعر الجملة": True}},
    {"حسابات الموردين": {"معاينة": True, "اضافة": True}},
    {"التكويد": {"سعر الشراء": True, "تعديل الأسعار": True,
                 "عرض سعر الجملة": True}},
]


def _legacy_visible(profile):
    """الأسعار اللي كان المستخدم شايفها قبل الترحيل (بالقواعد القديمة)."""
    perms = profile.get("permissions", profile)
    seen = {"selling_price"}
    coding = perms.get("التكويد", {}) or {}
    sales = perms.get("المبيعات", {}) or {}
    stock = perms.get("رصيد المخزون", {}) or {}
    if coding.get("سعر الشراء") or sales.get("عرض سعر الجملة") \
            or stock.get("عرض سعر الجملة"):
        seen.add("wholesale_price")
    if sales.get("عرض نص الجملة"):
        seen.add("half_wholesale_price")
    if sales.get("عرض سعر خاص"):
        seen.add("offer_price")
    return seen


def _visible_union(profile):
    union = set()
    for section in list(items_store.PRICE_SECTION_CATEGORIES) + [
            items_store.STOCK_SECTION]:
        union |= items_store.section_visible_prices(section, profile)
    return union


@pytest.mark.parametrize("index", range(len(LEGACY_PROFILES)))
def test_migration_keeps_every_price_user_sees_today(index):
    before = LEGACY_PROFILES[index]
    upgraded, _ = ppm.upgrade_price_permissions(before)
    after_profile = {"role": "employee", "company_id": "C1",
                     "permissions": upgraded}
    seen_before = _legacy_visible(before)
    seen_after = _visible_union(after_profile)
    assert seen_before <= seen_after, (seen_before, seen_after)


def test_migration_is_idempotent_for_every_profile():
    for profile in LEGACY_PROFILES:
        once, _ = ppm.upgrade_price_permissions(profile)
        twice, changed = ppm.upgrade_price_permissions(once)
        assert changed == 0
        assert twice == once


def test_migration_is_idempotent_on_company_ceiling():
    ceiling, _ = ppm.upgrade_price_permissions(
        {"التكويد": {"سعر الشراء": True}}, ceiling=True)
    again, changed = ppm.upgrade_price_permissions(ceiling, ceiling=True)
    assert changed == 0
    assert again == ceiling


# ------------------------------------------------------------
# 5) مفتاح التقارير (17): يفتح التكلفة في التقارير فقط
# ------------------------------------------------------------

REPORT_KEY = items_store.REPORT_COST_VIEW_KEY


def test_report_key_opens_cost_in_reports_only():
    profile = _profile(**{"التقارير": {REPORT_KEY: True}})
    assert "wholesale_price" in items_store.section_visible_prices(
        "reports", profile)
    for section in SECTIONS:
        assert "wholesale_price" not in items_store.section_visible_prices(
            section, profile), section
    assert "wholesale_price" not in items_store.section_visible_prices(
        "stock", profile)


def test_report_cost_hidden_without_the_key():
    profile = _profile(**{"المشتريات": {"عرض سعر الجملة": True}})
    assert "wholesale_price" not in items_store.section_visible_prices(
        "reports", profile)
    # لكن السعر اللي ملكه في المشتريات يفضل في قسمه
    assert "wholesale_price" in items_store.section_visible_prices(
        "purchases", profile)


def test_report_payload_section_follows_the_key():
    row = Item_for_payload()
    without = items_store.item_price_sections(
        _profile(**{"المشتريات": {"عرض سعر الجملة": True}}))
    # من غير المفتاح: قسم التقارير موجود بسعر البيع العلني فقط
    assert without["reports"] == ["selling_price"]
    data = items_store.serialize_item(row, visible=set(), sections=without)
    assert "wholesale_price" not in data["prices"]["reports"]

    with_key = items_store.item_price_sections(
        _profile(**{"التقارير": {REPORT_KEY: True}}))
    assert with_key["reports"] == ["selling_price", "wholesale_price"]
    data2 = items_store.serialize_item(row, visible=set(), sections=with_key)
    assert data2["prices"]["reports"]["wholesale_price"] == 10.0


def Item_for_payload():
    row = models.Item(
        company_code="C1", code="P1", name="صنف", unit="قطعة",
        wholesale_price=10.0, selling_price=25.0, cost_pending=False,
        is_deleted=False)
    row.id = 1
    return row


def test_migration_gives_report_key_to_cost_viewers():
    for legacy in ({"التكويد": {"سعر الشراء": True}},
                   {"المبيعات": {"عرض سعر الجملة": True}},
                   {"رصيد المخزون": {"عرض سعر الجملة": True}}):
        upgraded, _ = ppm.upgrade_price_permissions(legacy)
        assert upgraded["التقارير"][REPORT_KEY] is True, legacy


def test_migration_leaves_report_key_closed_for_others():
    upgraded, _ = ppm.upgrade_price_permissions({"المبيعات": {"معاينة": True}})
    assert upgraded.get("التقارير", {}).get(REPORT_KEY) is not True
