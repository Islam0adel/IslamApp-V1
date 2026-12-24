"""الترحيل ما يوقفش الباك إند: فشل النسخ الجماعي يتحول لنسخ صفًا صفًا."""
import asyncio

from sqlalchemy import text
from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine

from app.core import items_migration, models


async def _with_db(tmp_path, body):
    engine = create_async_engine(
        "sqlite+aiosqlite:///" + str(tmp_path / "mig.db"))
    factory = async_sessionmaker(engine, expire_on_commit=False)
    try:
        async with engine.begin() as conn:
            await conn.run_sync(models.Base.metadata.create_all)
            await conn.execute(text(
                "INSERT INTO coding_records "
                "(company_code, category, code, name, wholesale_price, "
                " selling_price, is_deleted) "
                "VALUES ('C1', 'items', 'P1', 'صنف قديم', 7.0, 10.0, 0)"
            ))
            return await body(conn, factory)
    finally:
        await engine.dispose()


def test_bulk_copy_failure_falls_back_and_does_not_raise(tmp_path, monkeypatch):
    async def body(conn, factory):
        # نسخ جماعي بايظ: لازم يتحول لصف صف صف بدل ما يرمي
        monkeypatch.setattr(
            items_migration, "COPY_SQL",
            text("INSERT INTO not_a_table (x) VALUES (1)"))
        copied = await items_migration.migrate_items_from_coding(conn)
        assert copied == 1
        # نفس الاتصال (المعاملة لسه مفتوحة): الصف منسوخ فعلًا
        rows = (await conn.execute(
            text("SELECT code, name FROM items"))).all()
        assert [tuple(r) for r in rows] == [("P1", "صنف قديم")]

    asyncio.run(_with_db(tmp_path, body))


def test_second_run_is_idempotent(tmp_path):
    async def body(conn, factory):
        first = await items_migration.migrate_items_from_coding(conn)
        second = await items_migration.migrate_items_from_coding(conn)
        assert first == 1 and second == 0

    asyncio.run(_with_db(tmp_path, body))


def test_migration_recomputes_derived_columns(tmp_path):
    """بعد النسخ: الفروق والنسب محسوبة على الصفوف المنسوخة."""
    async def body(conn, factory):
        copied = await items_migration.migrate_items_from_coding(conn)
        assert copied == 1
        row = (await conn.execute(text(
            "SELECT wholesale_price, selling_price, price_diff, "
            "margin_percent, half_wholesale_diff, half_wholesale_pct, "
            "offer_diff, offer_pct FROM items WHERE code = 'P1'"))).one()
        assert float(row[0]) == 7.0 and float(row[1]) == 10.0
        assert round(float(row[2]), 2) == 3.0
        assert round(float(row[3]), 2) == 30.0
        assert row[4] is None and row[5] is None
        assert row[6] is None and row[7] is None

    asyncio.run(_with_db(tmp_path, body))
