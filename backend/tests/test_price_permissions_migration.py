"""ترحيل صلاحيات الأسعار: 16 مفتاحًا، اسم القسم الجديد، ومحدش يفقد رؤية."""
import asyncio
from types import SimpleNamespace

from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine

from app.core import models, price_permissions_migration as ppm


def test_section_rename_moves_legacy_supplier_section():
    old = {"حسابات الموردين": {"اضافة": True, "معاينة": True}}
    new, changed = ppm.rename_legacy_sections(old)
    assert changed == 1
    assert "حسابات الموردين" not in new
    assert new["المشتريات"]["اضافة"] is True


def test_coding_cost_holder_carries_visibility_only():
    old = {"التكويد": {"سعر الشراء": True, "تعديل الأسعار": True}}
    new, changed = ppm.upgrade_price_permissions(old)
    assert changed > 0
    # عرض سعر الجملة في التكويد والمشتريات والجرد
    assert new["التكويد"]["عرض سعر الجملة"] is True
    assert new["المشتريات"]["عرض سعر الجملة"] is True
    assert new["حركة الجرد"]["عرض سعر الجملة"] is True
    # نص الجملة/العرض الخاص كانوا بيفتحوا في التكويد
    assert new["التكويد"]["عرض نص الجملة"] is True
    assert new["التكويد"]["عرض سعر خاص"] is True
    # المفتاحان القديمان ما بيتلمسوش، والجديدان يبدأان مفتوحين
    assert new["التكويد"].get("تعديل الأسعار") is True  # كان في الأصل
    assert new.get("المبيعات", {}).get("تغيير سعر البيع") is not True
    assert new["المشتريات"]["تعديل سعر الجملة"] is True
    assert new["حركة الجرد"]["تعديل الأسعار"] is True


def test_sales_keys_carry_over_without_cross_section_leak():
    old = {"المبيعات": {"عرض سعر الجملة": True, "عرض نص الجملة": True,
                        "تغيير سعر البيع": True}}
    new, _ = ppm.upgrade_price_permissions(old)
    assert new["المبيعات"]["عرض سعر الجملة"] is True
    assert new["المبيعات"]["عرض نص الجملة"] is True
    # مفتاح التعديل القديم بيفضل زي ما هو (ما اتلمسش)
    assert new["المبيعات"]["تغيير سعر البيع"] is True
    assert "عرض سعر الجملة" not in new.get("المشتريات", {})
    assert "عرض سعر الجملة" not in new.get("حركة الجرد", {})


def test_stock_key_is_left_untouched():
    old = {"رصيد المخزون": {"عرض سعر الجملة": True}}
    new, changed = ppm.upgrade_price_permissions(old)
    # مفيش مفاتيح عرض اتضافت لرصيد المخزون؛ اللي بيتغير بس هو مفتاحا
    # التعديل الجديدان (بيبدأا مفتوحين لكل مستخدم)
    # مفتاحا التعديل الجديدان + مفتاح التقارير (صاحب حق التكلفة في
    # رصيد المخزون كان بيشوف أرقام التكلفة في التقارير)
    # ٤: مفتاحا التعديل الجديدان + التقارير + مفتاح «تسويات الموردين:
    # عرض المبالغ» اللي بيفضل مفتوح افتراضيًا (قرار إسلام)
    assert changed == 4
    assert new["رصيد المخزون"] == old["رصيد المخزون"]
    assert new["المشتريات"]["تعديل سعر الجملة"] is True
    assert new["حركة الجرد"]["تعديل الأسعار"] is True
    assert new["التقارير"]["عرض أسعار التكلفة"] is True


def test_idempotent():
    once, _ = ppm.upgrade_price_permissions({"التكويد": {"سعر الشراء": True}})
    twice, changed = ppm.upgrade_price_permissions(once)
    assert changed == 0
    assert twice == once


def test_ceiling_has_trimmed_keys():
    ceiling, _ = ppm.upgrade_price_permissions(
        {"التكويد": {"سعر الشراء": True}}, ceiling=True)
    views = 0
    for category in ("التكويد", "المبيعات", "المشتريات", "حركة الجرد"):
        for key in ceiling[category]:
            if key.startswith("عرض"):
                views += 1
    edits = sum(1 for key in ppm.EDIT_KEYS.values()
                if any(key in ceiling[c] for c in ceiling))
    assert views == 10  # التكويد 4 + المبيعات 4 + المشتريات 1 + الجرد 1
    assert edits == 4
    # مفتاحا التعديل الجديدان يبدآن مفتوحين في السقف (قابلة للتفويض)
    assert ceiling["المشتريات"]["تعديل سعر الجملة"] is True
    assert ceiling["حركة الجرد"]["تعديل الأسعار"] is True
    assert ceiling["التكويد"]["تعديل الأسعار"] is False
    assert ceiling["المبيعات"]["تغيير سعر البيع"] is False


def test_non_dict_input_is_safe():
    assert ppm.upgrade_price_permissions(None) == (None, 0)


# ============================================================
# تشغيل الترحيل على البيانات المخزّنة
# ============================================================
async def _with_db(tmp_path, body):
    engine = create_async_engine(
        "sqlite+aiosqlite:///" + str(tmp_path / "perm.db"))
    factory = async_sessionmaker(engine, expire_on_commit=False)
    try:
        async with engine.begin() as conn:
            await conn.run_sync(models.Base.metadata.create_all)
        async with factory() as session:
            return await body(session)
    finally:
        await engine.dispose()


def test_company_policies_are_upgraded_and_idempotent(tmp_path):
    async def body(session):
        session.add(models.CompanyPermissionPolicy(
            company_code="C1", revision=1,
            active={
                "company_permissions": {"التكويد": {"سعر الشراء": True}},
                "admin_profiles": {
                    "u1": {
                        "operating_permissions": {
                            "التكويد": {"سعر الشراء": True}},
                        "delegable_permissions": {
                            "حسابات الموردين": {"تعديل": True}},
                    },
                },
            },
        ))
        await session.commit()

        first = await ppm.upgrade_company_policies(session)
        assert first["policies"] == 1 and first["changed"] > 0

        row = await session.get(models.CompanyPermissionPolicy, "C1")
        ceiling = row.active["company_permissions"]
        assert ceiling["المشتريات"]["عرض سعر الجملة"] is True
        assert ceiling["حركة الجرد"]["عرض سعر الجملة"] is True
        assert ceiling["المشتريات"]["تعديل سعر الجملة"] is True
        admin = row.active["admin_profiles"]["u1"]
        assert admin["operating_permissions"]["حركة الجرد"]["عرض سعر الجملة"] is True
        # القسم القديم اتنقل للاسم الجديد
        assert "المشتريات" in admin["delegable_permissions"]
        assert "حسابات الموردين" not in admin["delegable_permissions"]

        second = await ppm.upgrade_company_policies(session)
        assert second["changed"] == 0

    asyncio.run(_with_db(tmp_path, body))


class _FakeDoc:
    def __init__(self, uid, data):
        self.id = uid
        self._data = data
        self.reference = SimpleNamespace(update=self._update)
        self.written = None

    def to_dict(self):
        return self._data

    def _update(self, payload):
        self.written = payload


class _FakeCollection:
    def __init__(self, docs):
        self._docs = docs

    def stream(self):
        return iter(self._docs)


class _FakeFirestore:
    def __init__(self, docs):
        self._docs = docs

    def collection(self, _name):
        return _FakeCollection(self._docs)


def test_user_permissions_are_upgraded_once():
    doc = _FakeDoc("u1", {"permissions": {"التكويد": {"سعر الشراء": True}}})
    counts = asyncio.run(ppm.upgrade_user_permissions(_FakeFirestore([doc])))
    assert counts["users"] == 1
    assert doc.written["permissions"]["حركة الجرد"]["عرض سعر الجملة"] is True

    doc2 = _FakeDoc("u1", doc.written)
    counts2 = asyncio.run(ppm.upgrade_user_permissions(_FakeFirestore([doc2])))
    assert counts2["users"] == 0 and doc2.written is None


def test_missing_firestore_does_not_break_startup():
    assert asyncio.run(ppm.upgrade_user_permissions(None)) == {
        "users": 0, "changed": 0, "failed": 0, "skipped": 0}
