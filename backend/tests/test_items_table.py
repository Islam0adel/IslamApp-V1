# backend/tests/test_items_table.py
"""جدول الأصناف المستقل: الترحيل من التكويد، الحفظ والحذف والقائمة والتغييرات،
وإخفاء الأسعار المقفولة، وتوافق مسار التكويد القديم.

كل الحالات على قاعدة SQLite حقيقية (نفس نمط باقي الاختبارات) مع تعطيل
طبقة الصلاحيات فقط، لأن الاختبار عن منطق الأصناف مش عن الصلاحيات.
"""
import asyncio
import datetime
from types import SimpleNamespace

import pytest
from fastapi import HTTPException
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine

from app.core import items_migration, models, schemas
from app.core import items_store
from app.routes import coding, settings

PROFILE = {"role": "admin", "company_code": "C1", "uid": "fixture"}
CLERK = {"role": "employee", "company_code": "C1", "uid": "clerk", "permissions": {"التكويد": {"اضافة صنف": True}}}
# بعد نموذج الصلاحيات الجديد: العرض بمفاتيح القسم نفسه (المشتقة من
# الترحيل لمين كان معاه «سعر الشراء»)، والتعديل بمفتاح «تعديل الأسعار».
COST_HOLDER = {
    "role": "employee", "company_code": "C1", "uid": "holder",
    "permissions": {"التكويد": {
        "اضافة صنف": True, "تعديل الأسعار": True,
        "عرض سعر الجملة": True, "عرض نص الجملة": True, "عرض سعر خاص": True,
    }},
}
# صاحب حق الإضافة فقط: يضيف/يعدل بيانات الصنف، والأسعار للقراءة
NAME_ONLY = {
    "role": "employee", "company_code": "C1", "uid": "names",
    "permissions": {"التكويد": {"اضافة صنف": True}},
}


def _request(profile=None):
    return SimpleNamespace(state=SimpleNamespace(auth_user=dict(profile or PROFILE)))


async def _noop(*args, **kwargs):
    return None


def _patched(monkeypatch):
    monkeypatch.setattr(coding, "require_section_permission", lambda *a, **k: dict(PROFILE))
    monkeypatch.setattr(coding, "require_any_section_permission", lambda *a, **k: None)
    monkeypatch.setattr(settings, "require_section_permission", lambda *a, **k: dict(PROFILE))
    monkeypatch.setattr(settings, "require_any_section_permission", lambda *a, **k: None)
    monkeypatch.setattr(items_store.manager, "broadcast", _noop)


async def _with_db(tmp_path, body, name="items.db"):
    engine = create_async_engine("sqlite+aiosqlite:///" + str(tmp_path / name))
    factory = async_sessionmaker(engine, expire_on_commit=False)
    try:
        async with engine.begin() as connection:
            await connection.run_sync(models.Base.metadata.create_all)
        async with factory() as db:
            return await body(db, factory)
    finally:
        await engine.dispose()


def _seed_coding_item(db, code="P1", name="صنف قديم", **over):
    row = models.CodingRecord(
        company_code="C1", category="items", code=code, name=name,
        barcode="123", wholesale_price=7.0, selling_price=10.0,
        profit_margin=3.0, profit_percent=0.3, cost_pending=False,
    )
    for key, value in over.items():
        setattr(row, key, value)
    db.add(row)
    return db.commit()


# ============================================================
# الترحيل
# ============================================================


def test_migration_copies_items_and_keeps_coding_rows(tmp_path):
    """النسخ مش النقل: الصنف يظهر في الجدول الجديد، وصف التكويد يفضل مكانه."""
    async def body(db, factory):
        await _seed_coding_item(db)
        await _seed_coding_item(db, code="P2", name="تاني", selling_price=22.0, wholesale_price=0.0)
        db.add(models.CodingRecord(company_code="C1", category="safes", code="1", name="خزنة"))
        await db.commit()

        async with factory() as conn_db:
            async with conn_db.bind.begin() as conn:
                copied = await items_migration.migrate_items_from_coding(conn)

        assert copied == 2

        rows = (await db.execute(select(models.Item).order_by(models.Item.code))).scalars().all()
        assert [(r.code, r.name, r.selling_price, r.wholesale_price) for r in rows] == [
            ("P1", "صنف قديم", 10.0, 7.0),
            ("P2", "تاني", 22.0, 0.0),
        ]
        # الوحدة الافتراضية، والسعران الجديدان غير محددين
        assert all(r.unit == "قطعة" for r in rows)
        assert all(r.half_wholesale_price is None for r in rows)
        assert all(r.offer_price is None for r in rows)
        # الأصناف في التكويد ما اتلمستش
        coding_rows = (await db.execute(
            select(func.count()).select_from(models.CodingRecord).where(
                models.CodingRecord.category == "items")
        )).scalar()
        assert coding_rows == 2
        # ولا فئة غير الأصناف اترحلت
        assert (await db.execute(
            select(func.count()).select_from(models.Item)
        )).scalar() == 2

    asyncio.run(_with_db(tmp_path, body))


def test_migration_is_idempotent_and_keeps_newer_rows(tmp_path):
    """تشغيل الترحيل مرتين لا يكرر صفًا، ولا يدهس تعديلًا أحدث في الجدول الجديد."""
    async def body(db, factory):
        await _seed_coding_item(db)

        async with factory() as conn_db:
            async with conn_db.bind.begin() as conn:
                first = await items_migration.migrate_items_from_coding(conn)

        item = (await db.execute(select(models.Item))).scalars().one()
        item.name = "اسم معدّل في الجدول الجديد"
        item.selling_price = 99.0
        await db.commit()

        async with factory() as conn_db:
            async with conn_db.bind.begin() as conn:
                second = await items_migration.migrate_items_from_coding(conn)

        assert (first, second) == (1, 0)
        rows = (await db.execute(select(models.Item))).scalars().all()
        assert len(rows) == 1
        assert rows[0].name == "اسم معدّل في الجدول الجديد"
        assert rows[0].selling_price == 99.0

    asyncio.run(_with_db(tmp_path, body))


def test_migration_copies_cost_pending_and_deleted_flags(tmp_path):
    """علامة "غير محدد" والحذف الناعم ينتقلوا بنفس قيمتهم."""
    async def body(db, factory):
        await _seed_coding_item(db, code="P1", cost_pending=True)
        await _seed_coding_item(db, code="P2", is_deleted=True)

        async with factory() as conn_db:
            async with conn_db.bind.begin() as conn:
                await items_migration.migrate_items_from_coding(conn)

        rows = {r.code: r for r in (await db.execute(select(models.Item))).scalars().all()}
        assert rows["P1"].cost_pending is True
        assert rows["P2"].is_deleted is True

    asyncio.run(_with_db(tmp_path, body))


# ============================================================
# الحفظ
# ============================================================


def test_save_item_defaults_unit_and_null_prices(tmp_path, monkeypatch):
    """صنف جديد من صاحب حق التكلفة: الوحدة «قطعة»، والسعران الجديدان NULL."""
    _patched(monkeypatch)

    async def body(db, factory):
        data = schemas.ItemModel(
            company_code="C1", code="P1", name="صنف",
            wholesale_price=7.0, selling_price=10.0,
        )
        out = await items_store.save_item(db, data, COST_HOLDER)
        assert out["action"] == "insert"

        row = (await db.execute(select(models.Item))).scalars().one()
        assert row.unit == "قطعة"
        assert row.half_wholesale_price is None
        assert row.offer_price is None
        assert row.cost_pending is False
        assert row.wholesale_price == 7.0

    asyncio.run(_with_db(tmp_path, body))


def test_save_item_clerk_without_cost_right_marks_pending(tmp_path, monkeypatch):
    """كاتب بلا حق تكلفة: السعر لا يُقبل، والصنف "غير محدد"."""
    _patched(monkeypatch)

    async def body(db, factory):
        data = schemas.ItemModel(
            company_code="C1", code="P2", name="صنف",
            wholesale_price=7.0, selling_price=10.0,
            half_wholesale_price=5.0, offer_price=9.0,
        )
        await items_store.save_item(db, data, CLERK)

        row = (await db.execute(select(models.Item))).scalars().one()
        assert row.cost_pending is True
        assert row.wholesale_price == 0.0
        assert row.half_wholesale_price is None
        assert row.offer_price is None
        # ومن غير صلاحية تعديل الأسعار: سعر البيع كذلك لا يُقبل
        assert row.selling_price == 0.0

    asyncio.run(_with_db(tmp_path, body))


def test_save_item_price_change_without_edit_key_is_refused(tmp_path, monkeypatch):
    """مين شايف السعر ومش معاه «تعديل الأسعار»: تغيير أي سعر مرفوض 403.

    ده الفحص اللي بيخلي الحقول للقراءة فقط في الواجهة فعّالة على السيرفر
    كمان، مش مجرد تعطيل في الشاشة.
    """
    _patched(monkeypatch)

    viewer = {"role": "employee", "company_code": "C1", "uid": "viewer",
              "permissions": {"التكويد": {
                  "اضافة صنف": True, "عرض سعر الجملة": True}}}

    async def body(db, factory):
        seeded = schemas.ItemModel(
            company_code="C1", code="P3", name="صنف",
            wholesale_price=7.0, selling_price=10.0,
        )
        await items_store.save_item(db, seeded, COST_HOLDER)

        changed = schemas.ItemModel(
            company_code="C1", code="P3", name="صنف",
            wholesale_price=7.0, selling_price=20.0,
        )
        with pytest.raises(HTTPException) as err:
            await items_store.save_item(db, changed, viewer)
        assert err.value.status_code == 403

        row = (await db.execute(select(models.Item))).scalars().one()
        assert row.selling_price == 10.0

        # ونفس المستخدم لما يبعت نفس السعر من غير تغيير: مقبول
        same = schemas.ItemModel(
            company_code="C1", code="P3", name="صنف",
            wholesale_price=7.0, selling_price=10.0,
        )
        await items_store.save_item(db, same, viewer)
        row = (await db.execute(select(models.Item))).scalars().one()
        assert row.selling_price == 10.0

    asyncio.run(_with_db(tmp_path, body))


def test_save_item_old_client_does_not_wipe_new_prices(tmp_path, monkeypatch):
    """عميل قديم لا يرسل الحقول الجديدة: قيمها المخزنة تفضل كما هي."""
    _patched(monkeypatch)

    async def body(db, factory):
        db.add(models.Item(
            company_code="C1", code="P3", name="قديم",
            unit="وزن", wholesale_price=7.0, selling_price=10.0,
            half_wholesale_price=5.5, offer_price=8.0,
        ))
        await db.commit()

        # نفس شكل الحمولة القديمة من مسار التكويد
        data = schemas.CodingModel(
            company_code="C1", category="items", code="P3",
            name="جديد", selling_price=11.0,
        )
        await items_store.save_item(db, data, COST_HOLDER)

        row = (await db.execute(select(models.Item))).scalars().one()
        assert row.name == "جديد"
        assert row.selling_price == 11.0
        assert row.half_wholesale_price == 5.5
        assert row.offer_price == 8.0
        # الوحدة ما اتبعتتش: القيمة المخزنة تفضل زي ما هي (الترحيل
        # عند الإقلاع هو اللي يحوّل «وزن» إلى «كيلو»)
        assert row.unit == "وزن"

    asyncio.run(_with_db(tmp_path, body))


def test_save_item_updates_new_prices_when_sent(tmp_path, monkeypatch):
    """حامل الحق يرسل الأسعار الجديدة صراحة: تتحدث."""
    _patched(monkeypatch)

    async def body(db, factory):
        db.add(models.Item(
            company_code="C1", code="P4", name="صنف",
            wholesale_price=7.0, selling_price=10.0,
        ))
        await db.commit()

        data = schemas.ItemModel(
            company_code="C1", code="P4", name="صنف",
            wholesale_price=7.0, selling_price=12.0,
            half_wholesale_price=4.0, offer_price=9.5, unit="وزن",
        )
        await items_store.save_item(db, data, COST_HOLDER)

        row = (await db.execute(select(models.Item))).scalars().one()
        assert (row.half_wholesale_price, row.offer_price) == (4.0, 9.5)
        assert row.unit == "كيلو"
        assert row.selling_price == 12.0

    asyncio.run(_with_db(tmp_path, body))


def test_save_item_rejects_unknown_unit_and_uses_default(tmp_path, monkeypatch):
    """الوحدة قيمتان فقط: أي قيمة تانية ترجع للافتراضي «قطعة»."""
    _patched(monkeypatch)

    async def body(db, factory):
        data = schemas.ItemModel(
            company_code="C1", code="P5", name="صنف", unit="كرتونة",
        )
        await items_store.save_item(db, data, COST_HOLDER)
        row = (await db.execute(select(models.Item))).scalars().one()
        assert row.unit == "قطعة"

    asyncio.run(_with_db(tmp_path, body))


def test_save_item_provisional_collision_is_rejected(tmp_path, monkeypatch):
    """كود صنف موجود + إشارة توليد تلقائي = 409 واضح، مش دهس للسجل."""
    _patched(monkeypatch)

    async def body(db, factory):
        db.add(models.Item(company_code="C1", code="P6", name="موجود"))
        await db.commit()

        data = schemas.ItemModel(
            company_code="C1", code="P6", name="جديد", provisional_code=True,
        )
        with pytest.raises(HTTPException) as exc:
            await items_store.save_item(db, data, COST_HOLDER)
        assert exc.value.status_code == 409

        row = (await db.execute(select(models.Item))).scalars().one()
        assert row.name == "موجود"

    asyncio.run(_with_db(tmp_path, body))


def test_save_item_revives_deleted_row(tmp_path, monkeypatch):
    """حفظ صنف محذوف يرجّعه ظاهرًا (نفس سلوك التكويد)."""
    _patched(monkeypatch)

    async def body(db, factory):
        db.add(models.Item(
            company_code="C1", code="P7", name="محذوف",
            is_deleted=True, selling_price=5.0,
        ))
        await db.commit()

        data = schemas.ItemModel(
            company_code="C1", code="P7", name="رجع", selling_price=6.0,
        )
        out = await items_store.save_item(db, data, COST_HOLDER)
        assert out["action"] == "insert"

        row = (await db.execute(select(models.Item))).scalars().one()
        assert row.is_deleted is False
        assert row.name == "رجع"

    asyncio.run(_with_db(tmp_path, body))


# ============================================================
# القائمة والحذف والتغييرات
# ============================================================


def test_list_items_skips_deleted_and_projects_prices(tmp_path):
    """القائمة تستبعد المحذوف، وإسقاط الأسعار المقفولة يعمل."""
    async def body(db, factory):
        db.add(models.Item(company_code="C1", code="P1", name="ظاهر",
                           wholesale_price=7.0, selling_price=10.0,
                           half_wholesale_price=5.0, offer_price=9.0,
                           profit_margin=3.0, profit_percent=0.3))
        db.add(models.Item(company_code="C1", code="P2", name="محذوف", is_deleted=True))
        await db.commit()

        full = await items_store.list_items(db, "C1", visible=None)
        assert [r["code"] for r in full] == ["P1"]
        assert full[0]["wholesale_price"] == 7.0
        assert full[0]["half_wholesale_price"] == 5.0
        assert full[0]["offer_price"] == 9.0
        assert full[0]["category"] == "items"
        assert full[0]["unit"] == "قطعة"

        # مستخدم يرى سعر البيع فقط
        lean = await items_store.list_items(db, "C1", visible={"selling_price"})
        assert lean[0]["selling_price"] == 10.0
        assert lean[0]["wholesale_price"] is None
        assert lean[0]["half_wholesale_price"] is None
        assert lean[0]["offer_price"] is None
        assert lean[0]["profit_margin"] is None

    asyncio.run(_with_db(tmp_path, body))


def test_visible_prices_follow_price_access(monkeypatch):
    """كل سعر بيتحكم فيه مدخله في PRICE_ACCESS: سعر البيع مفتوح، والباقي بالحق."""
    employee = {"role": "employee", "company_code": "C1", "permissions": {}}
    assert items_store.visible_prices(employee) == {"selling_price"}
    assert items_store.visible_prices(CLERK) == {"selling_price"}
    assert items_store.visible_prices(COST_HOLDER) == {
        "selling_price", "wholesale_price", "half_wholesale_price", "offer_price",
    }


def test_delete_item_is_soft_and_idempotent(tmp_path, monkeypatch):
    """الحذف ناعم: الصف يفضل، والقائمة ما تعرضهوش، والتكرار نجاح."""
    _patched(monkeypatch)

    async def body(db, factory):
        db.add(models.Item(company_code="C1", code="P8", name="صنف"))
        await db.commit()

        await items_store.delete_item(db, "C1", "P8")
        row = (await db.execute(select(models.Item))).scalars().one()
        assert row.is_deleted is True
        assert await items_store.list_items(db, "C1", visible=None) == []

        again = await items_store.delete_item(db, "C1", "P8")
        assert again["status"] == "success"

        with pytest.raises(HTTPException) as exc:
            await items_store.delete_item(db, "C1", "NOPE")
        assert exc.value.status_code == 404

    asyncio.run(_with_db(tmp_path, body))


def test_items_changes_include_deleted_and_respect_since(tmp_path):
    """التغييرات تشمل المحذوف (العميل لازم يعرف) وتحترم وقت البداية."""
    async def body(db, factory):
        old = models.Item(company_code="C1", code="P1", name="قديم",
                          updated_at=datetime.datetime(2026, 1, 1))
        new = models.Item(company_code="C1", code="P2", name="جديد",
                          updated_at=datetime.datetime(2026, 6, 1))
        gone = models.Item(company_code="C1", code="P3", name="محذوف",
                           is_deleted=True, updated_at=datetime.datetime(2026, 6, 2))
        db.add_all([old, new, gone])
        await db.commit()

        rows = await items_store.items_changes(
            db, "C1", datetime.datetime(2026, 5, 1), visible=None
        )
        assert [(r["code"], r["action"]) for r in rows] == [
            ("P2", "update"), ("P3", "delete"),
        ]

    asyncio.run(_with_db(tmp_path, body))


# ============================================================
# توافق مسار التكويد القديم
# ============================================================


def test_coding_save_for_items_writes_items_table_only(tmp_path, monkeypatch):
    """مسار /coding/save للأصناف يكتب في جدول الأصناف، ولا صف في التكويد."""
    _patched(monkeypatch)

    async def body(db, factory):
        data = schemas.CodingModel(
            company_code="C1", category="items", code="P9", name="من التكويد",
            wholesale_price=4.0, selling_price=8.0,
        )
        out = await coding.save_code(data, _request(COST_HOLDER), db)
        assert out["status"] == "success"

        assert (await db.execute(
            select(func.count()).select_from(models.CodingRecord)
        )).scalar() == 0
        row = (await db.execute(select(models.Item))).scalars().one()
        assert (row.code, row.name, row.selling_price) == ("P9", "من التكويد", 8.0)

    asyncio.run(_with_db(tmp_path, body))


def test_coding_list_for_items_reads_items_table(tmp_path, monkeypatch):
    """مسار /coding/list للأصناف يقرأ من جدول الأصناف (توافق الأجهزة القديمة)."""
    _patched(monkeypatch)

    async def body(db, factory):
        db.add(models.Item(company_code="C1", code="P1", name="صنف",
                           wholesale_price=7.0, selling_price=10.0))
        db.add(models.CodingRecord(company_code="C1", category="items",
                                   code="P0", name="صف قديم في التكويد",
                                   selling_price=1.0))
        await db.commit()

        rows = await coding.list_codes("C1", "items", _request(COST_HOLDER), db)
        assert [r["code"] for r in rows] == ["P1"]

        # ومن غير حق التكلفة: الأسعار المقفولة null
        lean = await coding.list_codes("C1", "items", _request(CLERK), db)
        assert lean[0]["wholesale_price"] is None
        assert lean[0]["selling_price"] == 10.0

    asyncio.run(_with_db(tmp_path, body))


def test_coding_delete_for_items_soft_deletes_item(tmp_path, monkeypatch):
    """مسار الحذف القديم يحذف الصنف من جدوله."""
    _patched(monkeypatch)

    async def body(db, factory):
        db.add(models.Item(company_code="C1", code="P1", name="صنف"))
        await db.commit()

        out = await coding.delete_code("C1", "items", "P1", _request(COST_HOLDER), db)
        assert out["status"] == "success"
        row = (await db.execute(select(models.Item))).scalars().one()
        assert row.is_deleted is True

    asyncio.run(_with_db(tmp_path, body))


def test_coding_changes_for_items_reads_items_table(tmp_path, monkeypatch):
    """مسار التغييرات القديم يقرأ تغييرات الأصناف من جدولها."""
    _patched(monkeypatch)

    async def body(db, factory):
        db.add(models.Item(company_code="C1", code="P1", name="صنف",
                           updated_at=datetime.datetime(2026, 6, 1)))
        await db.commit()

        rows = await coding.get_coding_changes(
            "C1", _request(COST_HOLDER),
            category="items", since="2026-05-01T00:00:00Z", db=db,
        )
        assert [r["code"] for r in rows] == ["P1"]
        assert rows[0]["category"] == "items"

    asyncio.run(_with_db(tmp_path, body))


# ============================================================
# شاشة الإعدادات
# ============================================================


def test_settings_add_code_for_items_writes_items_table(tmp_path, monkeypatch):
    """إضافة كود صنف من الإعدادات: صف في جدول الأصناف، "غير محدد"، وبلا سعر."""
    _patched(monkeypatch)

    async def body(db, factory):
        item = settings.CodingItem(
            category="items", code="Z9", name="صنف", company_code="C1",
        )
        await settings.add_coding_item(item=item, request=_request(COST_HOLDER), db=db)

        row = (await db.execute(select(models.Item))).scalars().one()
        assert (row.code, row.name) == ("Z9", "صنف")
        assert row.cost_pending is True
        assert row.wholesale_price == 0.0
        assert row.unit == "قطعة"

    asyncio.run(_with_db(tmp_path, body))


def test_settings_get_codes_for_items_reads_items_table(tmp_path, monkeypatch):
    """قراءة أكواد الأصناف من الإعدادات: كود واسم فقط، من الجدول الجديد."""
    _patched(monkeypatch)

    async def body(db, factory):
        db.add(models.Item(company_code="C1", code="P1", name="صنف"))
        db.add(models.CodingRecord(company_code="C1", category="items",
                                   code="P0", name="قديم", selling_price=1.0))
        await db.commit()

        rows = await settings.get_coding_items(
            "C1", "items", _request(COST_HOLDER), db
        )
        assert rows == [{"code": "P1", "name": "صنف"}]

    asyncio.run(_with_db(tmp_path, body))


# ============================================================
# الفرق والنسبة المخزنان
# ============================================================


def test_derived_diff_and_percent_are_stored(tmp_path, monkeypatch):
    """الفرق = البيع − الجملة، والنسبة = الفرق ÷ سعر البيع × 100، مخزنان."""
    _patched(monkeypatch)

    async def body(db, factory):
        data = schemas.ItemModel(
            company_code="C1", code="D1", name="صنف",
            wholesale_price=70.0, selling_price=100.0,
        )
        await items_store.save_item(db, data, COST_HOLDER)

        row = (await db.execute(select(models.Item))).scalars().one()
        assert row.price_diff == 30.0
        assert round(row.margin_percent, 4) == 30.0
        # الأسعار غير المحددة: فرقها ونسبتها NULL
        assert row.half_wholesale_diff is None
        assert row.half_wholesale_pct is None
        assert row.offer_diff is None
        assert row.offer_pct is None

    asyncio.run(_with_db(tmp_path, body))


def test_derived_percent_is_null_on_zero_selling(tmp_path, monkeypatch):
    """سعر صفر: النسبة NULL بلا قسمة على صفر، والفرق يتحسب."""
    _patched(monkeypatch)

    async def body(db, factory):
        data = schemas.ItemModel(
            company_code="C1", code="D2", name="صنف",
            wholesale_price=10.0, selling_price=0.0,
        )
        await items_store.save_item(db, data, COST_HOLDER)

        row = (await db.execute(select(models.Item))).scalars().one()
        assert row.price_diff == -10.0
        assert row.margin_percent is None

    asyncio.run(_with_db(tmp_path, body))


def test_derived_recomputed_on_every_price_change(tmp_path, monkeypatch):
    """أي تغيير في أي سعر يعيد حساب المخزنين فورًا."""
    _patched(monkeypatch)

    async def body(db, factory):
        await items_store.save_item(db, schemas.ItemModel(
            company_code="C1", code="D3", name="صنف",
            wholesale_price=70.0, selling_price=100.0,
        ), COST_HOLDER)

        await items_store.save_item(db, schemas.ItemModel(
            company_code="C1", code="D3", name="صنف",
            wholesale_price=80.0, selling_price=100.0,
        ), COST_HOLDER)

        row = (await db.execute(select(models.Item))).scalars().one()
        assert row.price_diff == 20.0
        assert round(row.margin_percent, 4) == 20.0

    asyncio.run(_with_db(tmp_path, body))


def test_derived_hidden_with_wholesale_visibility(tmp_path):
    """الفرق والنسبة يظهران مع سعر الجملة فقط (مشتقان منه)."""
    async def body(db, factory):
        db.add(models.Item(company_code="C1", code="D4", name="صنف",
                           wholesale_price=70.0, selling_price=100.0,
                           price_diff=30.0, margin_percent=30.0))
        await db.commit()

        lean = await items_store.list_items(db, "C1", visible={"selling_price"})
        assert lean[0]["price_diff"] is None
        assert lean[0]["margin_percent"] is None

        full = await items_store.list_items(db, "C1", visible=None)
        assert full[0]["price_diff"] == 30.0
        assert full[0]["margin_percent"] == 30.0

    asyncio.run(_with_db(tmp_path, body))


def test_migration_stores_derived_columns(tmp_path):
    """الصفوف المُرحَّلة تاخد الفرق والنسبة محسوبين مرة واحدة."""
    async def body(db, factory):
        await _seed_coding_item(db, code="D5", wholesale_price=70.0, selling_price=100.0)

        async with factory() as conn_db:
            async with conn_db.bind.begin() as conn:
                await items_migration.migrate_items_from_coding(conn)

        row = (await db.execute(select(models.Item))).scalars().one()
        assert row.price_diff == 30.0
        assert round(row.margin_percent, 4) == 30.0

    asyncio.run(_with_db(tmp_path, body))


# ============================================================
# صلاحية تعديل الأسعار
# ============================================================


def test_price_edit_right_required_for_price_change(tmp_path, monkeypatch):
    """من لا يملك «تعديل الأسعار»: تعديل أي سعر مرفوض من السيرفر."""
    _patched(monkeypatch)

    async def body(db, factory):
        db.add(models.Item(company_code="C1", code="E1", name="صنف",
                           wholesale_price=7.0, selling_price=10.0))
        await db.commit()

        data = schemas.ItemModel(
            company_code="C1", code="E1", name="صنف",
            wholesale_price=7.0, selling_price=12.0,
        )
        with pytest.raises(HTTPException) as exc:
            await items_store.save_item(db, data, NAME_ONLY)
        assert exc.value.status_code == 403

        row = (await db.execute(select(models.Item))).scalars().one()
        assert row.selling_price == 10.0

    asyncio.run(_with_db(tmp_path, body))


def test_name_and_unit_edit_allowed_without_price_right(tmp_path, monkeypatch):
    """بدون الصلاحية: الاسم والوحدة والباركود يتعدلوا، والأسعار تفضل كما هي."""
    _patched(monkeypatch)

    async def body(db, factory):
        db.add(models.Item(company_code="C1", code="E2", name="قديم",
                           unit="قطعة", barcode="1",
                           wholesale_price=7.0, selling_price=10.0))
        await db.commit()

        # نفس القيم السعرية معادة (الواجهة بتبعت الحقول) + اسم ووحدة جداد
        data = schemas.ItemModel(
            company_code="C1", code="E2", name="جديد", unit="وزن",
            barcode="2", wholesale_price=7.0, selling_price=10.0,
        )
        await items_store.save_item(db, data, NAME_ONLY)

        row = (await db.execute(select(models.Item))).scalars().one()
        assert (row.name, row.unit, row.barcode) == ("جديد", "كيلو", "2")
        assert (row.wholesale_price, row.selling_price) == (7.0, 10.0)

    asyncio.run(_with_db(tmp_path, body))


def test_new_item_prices_ignored_without_price_right(tmp_path, monkeypatch):
    """إضافة صنف بدون الصلاحية: الأسعار لا تُقبل، والصنف "غير محدد"."""
    _patched(monkeypatch)

    async def body(db, factory):
        data = schemas.ItemModel(
            company_code="C1", code="E3", name="صنف",
            wholesale_price=7.0, selling_price=10.0,
            half_wholesale_price=5.0, offer_price=9.0,
        )
        await items_store.save_item(db, data, NAME_ONLY)

        row = (await db.execute(select(models.Item))).scalars().one()
        assert row.wholesale_price == 0.0
        assert row.selling_price == 0.0
        assert row.half_wholesale_price is None
        assert row.offer_price is None
        assert row.cost_pending is True

    asyncio.run(_with_db(tmp_path, body))


def test_null_new_prices_do_not_wipe_stored(tmp_path, monkeypatch):
    """NULL في نص الجملة/العرض الخاص = "مش مرسل" مش "امسح القيمة"."""
    _patched(monkeypatch)

    async def body(db, factory):
        data = schemas.ItemModel(
            company_code="C1", code="E4", name="صنف",
            wholesale_price=7.0, selling_price=10.0,
            half_wholesale_price=5.0, offer_price=9.0,
        )
        await items_store.save_item(db, data, COST_HOLDER)

        # حفظ لاحق (تعديل اسم) والشاشتان بتبعتا الحقلين فاضيين
        again = schemas.ItemModel(
            company_code="C1", code="E4", name="اسم جديد",
            wholesale_price=7.0, selling_price=10.0,
            half_wholesale_price=None, offer_price=None,
        )
        assert "half_wholesale_price" in again.model_fields_set
        await items_store.save_item(db, again, COST_HOLDER)

        row = (await db.execute(select(models.Item))).scalars().one()
        assert row.name == "اسم جديد"
        assert (row.half_wholesale_price, row.offer_price) == (5.0, 9.0)

        # قيمة صريحة جديدة تتغير عادي
        third = schemas.ItemModel(
            company_code="C1", code="E4", name="اسم جديد",
            wholesale_price=7.0, selling_price=10.0,
            half_wholesale_price=6.0, offer_price=None,
        )
        await items_store.save_item(db, third, COST_HOLDER)
        row = (await db.execute(select(models.Item))).scalars().one()
        assert row.half_wholesale_price == 6.0
        assert row.offer_price == 9.0

    asyncio.run(_with_db(tmp_path, body))


def test_mixed_numeric_and_text_codes_sort_without_error(tmp_path, monkeypatch):
    """فرز الأكواد: رقمي بترتيبه العددي ثم الأبجدي — بدون TypeError."""
    _patched(monkeypatch)

    async def body(db, factory):
        for code in ("12", "A1", "9", "B2"):
            db.add(models.Item(company_code="C1", code=code, name=code))
        await db.commit()

        rows = await items_store.list_items(db, "C1", visible=None)
        assert [r["code"] for r in rows] == ["9", "12", "A1", "B2"]
        assert items_store.code_sort_key("7") < items_store.code_sort_key("10")
        assert items_store.code_sort_key("10") < items_store.code_sort_key("A")

    asyncio.run(_with_db(tmp_path, body))


def test_wholesale_untouched_when_field_not_sent(tmp_path, monkeypatch):
    """حفظ جزئي: سعر الجملة يتغير فقط لو الحقل اتبعت فعلًا."""
    _patched(monkeypatch)

    async def body(db, factory):
        db.add(models.Item(company_code="C1", code="P9", name="صنف",
                           wholesale_price=7.0, selling_price=10.0))
        await db.commit()

        # الحقل غير مبعوت خالص (عميل قديم)
        partial = schemas.ItemModel(
            company_code="C1", code="P9", name="اسم جديد")
        assert "wholesale_price" not in partial.model_fields_set
        await items_store.save_item(db, partial, COST_HOLDER)

        row = (await db.execute(select(models.Item))).scalars().one()
        assert row.name == "اسم جديد"
        assert row.wholesale_price == 7.0

        # ولو اتبعت بقيمة جديدة تتغير عادي
        full = schemas.ItemModel(
            company_code="C1", code="P9", name="اسم جديد",
            wholesale_price=8.0)
        await items_store.save_item(db, full, COST_HOLDER)
        row = (await db.execute(select(models.Item))).scalars().one()
        assert row.wholesale_price == 8.0

    asyncio.run(_with_db(tmp_path, body))


def test_derived_columns_recomputed_on_any_price_change(tmp_path, monkeypatch):
    """أي تغيير في أي سعر (من أي مسار حفظ) يعيد حساب الفروق والنسب."""
    _patched(monkeypatch)

    async def body(db, factory):
        data = schemas.ItemModel(
            company_code="C1", code="D1", name="صنف",
            wholesale_price=80.0, selling_price=100.0,
            half_wholesale_price=90.0, offer_price=85.0,
        )
        await items_store.save_item(db, data, COST_HOLDER)
        row = (await db.execute(select(models.Item))).scalars().one()
        assert round(row.price_diff, 2) == 20.0
        assert round(row.margin_percent, 2) == 20.0
        assert round(row.half_wholesale_diff, 2) == 10.0
        assert round(row.half_wholesale_pct, 2) == 11.11
        assert round(row.offer_diff, 2) == 5.0
        assert round(row.offer_pct, 2) == 5.88

        # تغيير سعر الجملة وحده يعيد حساب الستة
        changed = schemas.ItemModel(
            company_code="C1", code="D1", name="صنف",
            wholesale_price=70.0)
        await items_store.save_item(db, changed, COST_HOLDER)
        row = (await db.execute(select(models.Item))).scalars().one()
        assert round(row.price_diff, 2) == 30.0
        assert round(row.margin_percent, 2) == 30.0
        assert round(row.half_wholesale_diff, 2) == 20.0
        assert round(row.offer_diff, 2) == 15.0

    asyncio.run(_with_db(tmp_path, body))


def test_clear_price_fields_clears_explicitly(tmp_path, monkeypatch):
    """المسح الصريح (clear_price_fields) يمسح القيمة والمشتقات، وما يمسحش غيره."""
    _patched(monkeypatch)

    async def body(db, factory):
        data = schemas.ItemModel(
            company_code="C1", code="D2", name="صنف",
            wholesale_price=80.0, selling_price=100.0,
            half_wholesale_price=90.0, offer_price=85.0,
        )
        await items_store.save_item(db, data, COST_HOLDER)

        cleared = schemas.ItemModel(
            company_code="C1", code="D2", name="صنف",
            clear_price_fields=["half_wholesale_price"],
        )
        await items_store.save_item(db, cleared, COST_HOLDER)

        row = (await db.execute(select(models.Item))).scalars().one()
        assert row.half_wholesale_price is None
        assert row.half_wholesale_diff is None
        assert row.half_wholesale_pct is None
        # العرض الخاص ما اتلمسش
        assert row.offer_price == 85.0
        assert round(row.offer_diff, 2) == 5.0

    asyncio.run(_with_db(tmp_path, body))
