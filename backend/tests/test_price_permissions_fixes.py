"""إصلاحات مراجعة حزمة 17 مفتاحًا: بوابات الخدمات، مسح السعر، واسم القسم
القديم في مسار المنح، وعلامة إتمام الترحيل."""
import asyncio

import pytest
from sqlalchemy import select
from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine

from app.core import items_store, models, permission_policy, price_permissions_migration as ppm
from app.core.permissions import has_section_permission


# ------------------------------------------------------------
# 1) بوابات الخدمات: مفاتيح القسم مش الاتحاد
# ------------------------------------------------------------

def test_union_cost_right_does_not_open_purchases_or_inventory():
    """حق التكلفة في التكويد ما يفتحش أرقام المشتريات/الجرد."""
    perms = {"التكويد": {"عرض سعر الجملة": True}}
    profile = {"role": "employee", "permissions": perms}
    assert "wholesale_price" in items_store.section_visible_prices(
        "coding", profile)
    assert "wholesale_price" not in items_store.section_visible_prices(
        "purchases", profile)
    assert "wholesale_price" not in items_store.section_visible_prices(
        "inventory", profile)


# ------------------------------------------------------------
# 2) «مسح السعر» محتاج مفتاح تعديل أسعار التكويد
# ------------------------------------------------------------

WITH_VIEW_ONLY = {"role": "employee", "company_code": "C1", "uid": "u1",
                  "permissions": {"التكويد": {"عرض سعر الجملة": True,
                                              "عرض نص الجملة": True}}}
WITH_EDIT = {"role": "employee", "company_code": "C1", "uid": "u1",
             "permissions": {"التكويد": {"عرض سعر الجملة": True,
                                         "عرض نص الجملة": True,
                                         "تعديل الأسعار": True}}}


class _Req:
    def __init__(self, profile):
        self.state = type("S", (), {"auth_user": dict(profile)})()


async def _noop(*_a, **_k):
    return None


async def _with_db(tmp_path, body):
    engine = create_async_engine(
        "sqlite+aiosqlite:///" + str(tmp_path / "fix.db"))
    factory = async_sessionmaker(engine, expire_on_commit=False)
    try:
        async with engine.begin() as conn:
            await conn.run_sync(models.Base.metadata.create_all)
        async with factory() as db:
            db.add(models.Item(
                company_code="C1", code="P1", name="صنف", unit="قطعة",
                wholesale_price=10.0, selling_price=25.0,
                half_wholesale_price=20.0, offer_price=22.0,
                cost_pending=False, is_deleted=False))
            await db.commit()
            return await body(db)
    finally:
        await engine.dispose()


def test_clear_price_requires_edit_key(tmp_path):
    from app.core.schemas import ItemModel

    async def body(db):
        data = ItemModel(company_code="C1", code="P1", name="صنف",
                         clear_price_fields=["offer_price"])
        # المسح تغيير لسعر مخزّن: بيترفض 403 بدون مفتاح تعديل الأسعار
        with pytest.raises(Exception) as exc:
            await items_store.save_item(db, data, WITH_VIEW_ONLY)
        assert getattr(exc.value, "status_code", None) == 403
        await db.rollback()
        row = (await db.execute(select(models.Item))).scalars().one()
        assert row.offer_price == 22.0

    asyncio.run(_with_db(tmp_path, body))


# التعديل + رؤية السعر نفسه (المسح بيتطلب الاتنين)
WITH_EDIT_AND_SEE_OFFER = {
    "role": "employee", "company_code": "C1", "uid": "u1",
    "permissions": {"التكويد": {"عرض سعر الجملة": True,
                                "عرض نص الجملة": True,
                                "عرض سعر خاص": True,
                                "تعديل الأسعار": True}},
}


def test_clear_price_works_with_edit_key(tmp_path):
    from app.core.schemas import ItemModel

    async def body(db):
        data = ItemModel(company_code="C1", code="P1", name="صنف",
                         clear_price_fields=["offer_price"])
        await items_store.save_item(db, data, WITH_EDIT_AND_SEE_OFFER)
        row = (await db.execute(select(models.Item))).scalars().one()
        assert row.offer_price is None

    asyncio.run(_with_db(tmp_path, body))


def test_clear_blocked_when_price_not_visible(tmp_path):
    """مين عنده تعديل ومش شايف السعر ما يقدرش يمسحه."""
    from app.core.schemas import ItemModel

    async def body(db):
        data = ItemModel(company_code="C1", code="P1", name="صنف",
                         clear_price_fields=["offer_price"])
        await items_store.save_item(db, data, WITH_EDIT)
        row = (await db.execute(select(models.Item))).scalars().one()
        assert row.offer_price is not None

    asyncio.run(_with_db(tmp_path, body))


def test_clear_counts_as_a_price_change():
    row = models.Item(company_code="C1", code="P1", name="صنف",
                      wholesale_price=10.0, selling_price=25.0,
                      offer_price=22.0, cost_pending=False, is_deleted=False)

    class _Data:
        clear_price_fields = ["offer_price"]

    assert items_store._prices_changed(
        _Data(), row, {"selling_price", "wholesale_price", "offer_price"})


# ------------------------------------------------------------
# 3) اسم القسم القديم في مسار المنح والتقاطع
# ------------------------------------------------------------

def test_legacy_section_name_survives_ceiling_intersection():
    ceiling = {"حسابات الموردين": {"اضافة": True, "عرض سعر الجملة": True}}
    operating = {"حسابات الموردين": {"اضافة": True,
                                     "عرض سعر الجملة": True}}
    effective = permission_policy.effective_permissions(ceiling, operating)
    assert effective["المشتريات"]["عرض سعر الجملة"] is True
    assert effective["المشتريات"]["اضافة"] is True
    profile = {"role": "employee", "permissions": effective}
    assert has_section_permission(
        profile, "المشتريات", "عرض سعر الجملة")
    assert has_section_permission(
        profile, "حسابات الموردين", "عرض سعر الجملة")


def test_mixed_legacy_and_new_names_intersect():
    ceiling = {"المشتريات": {"معاينة": True}}
    operating = {"حسابات الموردين": {"معاينة": True}}
    effective = permission_policy.effective_permissions(ceiling, operating)
    assert effective["المشتريات"]["معاينة"] is True


# ------------------------------------------------------------
# 4) علامة إتمام الترحيل
# ------------------------------------------------------------

class _FakeSnapshot:
    def __init__(self, exists, data=None):
        self.exists = exists
        self._data = data or {}

    def to_dict(self):
        return self._data


class _FakeDoc:
    def __init__(self, store, key):
        self.store = store
        self.key = key

    def get(self):
        return _FakeSnapshot(self.key in self.store, self.store.get(self.key))

    def set(self, data):
        self.store[self.key] = dict(data)


class _FakeCollection:
    def __init__(self, store, name):
        self.store = store
        self.name = name

    def document(self, doc_id):
        return _FakeDoc(self.store, (self.name, doc_id))

    def stream(self):
        raise AssertionError("ما ينفعش يقرأ المستخدمين بعد علامة الإتمام")


class _FakeFirestore:
    def __init__(self):
        self.store = {}

    def collection(self, name):
        return _FakeCollection(self.store, name)


def test_migration_marks_done_and_skips_next_startup():
    client = _FakeFirestore()
    assert ppm.users_migration_done(client) is False
    ppm.mark_users_migration_done(client)
    assert ppm.users_migration_done(client) is True
    counts = asyncio.run(ppm.upgrade_user_permissions(client))
    assert counts["skipped"] == 1
    assert counts["users"] == 0


def test_clear_custom_price_type_follows_cost_key(tmp_path):
    """مسح نوع مضاف (مالوش مفتاح رؤية) يتبع مفتاح التكلفة — كان بيتجاهل بصمت."""
    from app.core.schemas import ItemModel

    async def body(db):
        first = ItemModel(company_code="C1", code="P1", name="صنف",
                          wholesale_price=100.0,
                          prices={"gold": 130.0})
        await items_store.save_item(db, first, WITH_EDIT)
        row = (await db.execute(select(models.Item))).scalars().one()
        assert (row.prices_json or {}).get("gold") == 130.0

        clear = ItemModel(company_code="C1", code="P1", name="صنف",
                          clear_price_fields=["gold"])
        await items_store.save_item(db, clear, WITH_EDIT)
        await db.refresh(row)
        assert "gold" not in (row.prices_json or {})

    asyncio.run(_with_db(tmp_path, body))


def test_insert_reads_legacy_prices_from_prices_map(tmp_path):
    """عميل جديد يبعت prices بس: القيمة توصل للعمود ومتضيعش."""
    from app.core.schemas import ItemModel

    async def body(db):
        data = ItemModel(company_code="C1", code="P9", name="صنف",
                         wholesale_price=100.0,
                         prices={"half_wholesale_price": 120.0,
                                 "gold": 130.0})
        await items_store.save_item(db, data, WITH_EDIT_AND_SEE_OFFER)
        rows = (await db.execute(select(models.Item))).scalars().all()
        row = rows[-1]
        assert row.half_wholesale_price == 120.0
        assert (row.prices_json or {}).get("gold") == 130.0
        # العمود هو المصدر: مفيش نسخة مكررة في prices_json
        assert "half_wholesale_price" not in (row.prices_json or {})

    asyncio.run(_with_db(tmp_path, body))
