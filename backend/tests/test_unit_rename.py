"""تسمية الوحدة: «وزن» بقت «كيلو» — عرضًا وتخزينًا، والقيمة القديمة تُقبل وتُحوَّل."""
import asyncio

from sqlalchemy import text
from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine

from app.core import items_migration, items_store, models


def test_normalize_unit_maps_legacy_and_rejects_unknown():
    assert items_store.ITEM_UNIT_CHOICES == ("قطعة", "كيلو")
    assert items_store.normalize_unit("كيلو") == "كيلو"
    assert items_store.normalize_unit("وزن") == "كيلو"   # جهاز قديم
    assert items_store.normalize_unit("قطعة") == "قطعة"
    assert items_store.normalize_unit("gram") == "قطعة"  # أي قيمة تانية
    assert items_store.normalize_unit(None) == "قطعة"


async def _with_db(tmp_path, body):
    engine = create_async_engine(
        "sqlite+aiosqlite:///" + str(tmp_path / "unit.db"))
    factory = async_sessionmaker(engine, expire_on_commit=False)
    try:
        async with engine.begin() as conn:
            await conn.run_sync(models.Base.metadata.create_all)
            return await body(conn, factory)
    finally:
        await engine.dispose()


def test_migration_renames_stored_legacy_unit(tmp_path):
    async def body(conn, factory):
        await conn.execute(text(
            "INSERT INTO items (company_code, code, name, unit, is_deleted) "
            "VALUES ('C1','P1','قديم','وزن',0), ('C1','P2','تاني','قطعة',0)"))

        changed = await items_migration.migrate_unit_rename(conn)
        assert changed == 1
        rows = dict((await conn.execute(text(
            "SELECT code, unit FROM items"))).all())
        assert rows == {"P1": "كيلو", "P2": "قطعة"}

        # آمن لو اتعاد: مفيش صفوف تانية بتتغير
        assert await items_migration.migrate_unit_rename(conn) == 0

    asyncio.run(_with_db(tmp_path, body))


def test_save_accepts_legacy_unit_and_stores_kilo(tmp_path):
    async def body(conn, factory):
        from app.core import schemas

        async with factory() as db:
            data = schemas.ItemModel(
                company_code="C1", code="P3", name="صنف", unit="وزن")
            profile = {"role": "employee", "company_code": "C1", "uid": "u",
                       "permissions": {"التكويد": {
                           "اضافة صنف": True, "سعر الشراء": True,
                           "تعديل الأسعار": True}}}
            items_store.manager.broadcast = _noop
            await items_store.save_item(db, data, profile)
            row = (await db.execute(text(
                "SELECT unit FROM items WHERE code='P3'"))).scalar_one()
            assert row == "كيلو"

    asyncio.run(_with_db(tmp_path, body))


async def _noop(*_a, **_k):
    return None
