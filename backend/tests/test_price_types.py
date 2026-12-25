# backend/tests/test_price_types.py
"""تكويد التسعير: الأنواع الأساسية المقفولة، الحد الأقصى، منع حذف المستخدم،
وميجريشن قيم الأعمدة القديمة، وإعداد السعر المعروض لكل صفحة."""
import asyncio

import pytest
from sqlalchemy import select
from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine

from app.core import models
from app.core import price_types as pt
from app.core.models import Item, PriceType


def _engine(tmp_path, name="pt.db"):
    return create_async_engine("sqlite+aiosqlite:///" + str(tmp_path / name))


def test_defaults_seed_two_locked_and_are_idempotent(tmp_path):
    engine = _engine(tmp_path)

    async def body():
        factory = async_sessionmaker(engine, expire_on_commit=False)
        async with engine.begin() as conn:
            await conn.run_sync(models.Base.metadata.create_all)
        async with factory() as session:
            rows = await pt.ensure_price_types(session, "C1")
            assert [r.key for r in rows] == [
                "selling_price", "wholesale_price",
                "half_wholesale_price", "offer_price",
            ]
            locked = {r.key: r.is_locked for r in rows}
            assert locked["selling_price"] is True
            assert locked["wholesale_price"] is True
            assert locked["half_wholesale_price"] is False

            # إعادة التشغيل ما تضيفش ولا تكرر
            again = await pt.ensure_price_types(session, "C1")
            assert len(again) == 4

    try:
        asyncio.run(body())
    finally:
        asyncio.run(engine.dispose())


def test_max_six_types_and_unique_names(tmp_path):
    engine = _engine(tmp_path, "pt2.db")

    async def body():
        factory = async_sessionmaker(engine, expire_on_commit=False)
        async with engine.begin() as conn:
            await conn.run_sync(models.Base.metadata.create_all)
        async with factory() as session:
            await pt.ensure_price_types(session, "C1")
            await pt.add_price_type(session, "C1", "سعر الجملة النصفية")
            await pt.add_price_type(session, "C1", "سعر التصدير")
            with pytest.raises(pt.PriceTypeError):
                await pt.add_price_type(session, "C1", "سعر سابع")
            with pytest.raises(pt.PriceTypeError):
                await pt.add_price_type(session, "C1", "سعر التصدير")

    try:
        asyncio.run(body())
    finally:
        asyncio.run(engine.dispose())


def test_locked_types_cannot_be_renamed_disabled_or_deleted(tmp_path):
    engine = _engine(tmp_path, "pt3.db")

    async def body():
        factory = async_sessionmaker(engine, expire_on_commit=False)
        async with engine.begin() as conn:
            await conn.run_sync(models.Base.metadata.create_all)
        async with factory() as session:
            rows = await pt.ensure_price_types(session, "C1")
            selling = next(r for r in rows if r.key == "selling_price")
            with pytest.raises(pt.PriceTypeError):
                await pt.update_price_type(session, "C1", selling.id,
                                           name="سعر آخر")
            with pytest.raises(pt.PriceTypeError):
                await pt.update_price_type(session, "C1", selling.id,
                                           is_active=False)
            with pytest.raises(pt.PriceTypeError):
                await pt.delete_price_type(session, "C1", selling.id)

    try:
        asyncio.run(body())
    finally:
        asyncio.run(engine.dispose())


def test_delete_blocked_when_type_used_by_items(tmp_path):
    engine = _engine(tmp_path, "pt4.db")

    async def body():
        factory = async_sessionmaker(engine, expire_on_commit=False)
        async with engine.begin() as conn:
            await conn.run_sync(models.Base.metadata.create_all)
        async with factory() as session:
            rows = await pt.ensure_price_types(session, "C1")
            offer = next(r for r in rows if r.key == "offer_price")
            session.add(Item(
                company_code="C1", code="1", name="صنف",
                selling_price=10.0, wholesale_price=8.0,
                prices_json={"offer_price": 7.0},
            ))
            await session.commit()

            used = await pt.count_items_with_price(session, "C1", "offer_price")
            assert used == 1
            with pytest.raises(pt.PriceTypeError):
                await pt.delete_price_type(session, "C1", offer.id)

            # نوع غير مستخدم يتشال عادي
            extra = await pt.add_price_type(session, "C1", "سعر التصدير")
            assert await pt.delete_price_type(session, "C1", extra.id) is True

    try:
        asyncio.run(body())
    finally:
        asyncio.run(engine.dispose())


def test_legacy_columns_stay_the_single_source(tmp_path):
    engine = _engine(tmp_path, "pt5.db")

    async def body():
        factory = async_sessionmaker(engine, expire_on_commit=False)
        async with engine.begin() as conn:
            await conn.run_sync(models.Base.metadata.create_all)
        async with factory() as session:
            session.add(Item(
                company_code="C1", code="1", name="صنف",
                selling_price=15.0, wholesale_price=10.0,
                half_wholesale_price=12.5, offer_price=13.0,
            ))
            await session.commit()

            await pt.ensure_price_types(session, "C1")
            from sqlalchemy import select
            item = (await session.execute(select(Item))).scalars().first()
            # العمود هو المصدر الوحيد: مفيش نسخة في prices_json
            assert not (item.prices_json or {}).get("half_wholesale_price")
            assert not (item.prices_json or {}).get("offer_price")
            assert item.half_wholesale_price == 12.5
            assert item.offer_price == 13.0
            assert pt.item_price_value(item, "half_wholesale_price") == 12.5
            assert pt.item_price_value(item, "offer_price") == 13.0

            # الترحيل تاني ما يغيّرش حاجة (idempotent)
            assert await pt.migrate_legacy_prices(session, "C1") == 0

    try:
        asyncio.run(body())
    finally:
        asyncio.run(engine.dispose())


def test_legacy_migration_moves_a_json_only_value_into_the_empty_column(tmp_path):
    """أمان بيانات: عمود فاضي + قيمة في prices_json → تتنقل للعمود قبل الحذف."""
    engine = _engine(tmp_path, "pt_migrate_safety.db")

    async def body():
        factory = async_sessionmaker(engine, expire_on_commit=False)
        async with engine.begin() as conn:
            await conn.run_sync(models.Base.metadata.create_all)
        async with factory() as session:
            # العمودين فاضيين والقيم موجودة في JSON بس
            empty_columns = models.Item(
                company_code="C1", code="P1", name="صنف",
                selling_price=25.0, wholesale_price=10.0,
                half_wholesale_price=None, offer_price=None,
                prices_json={"half_wholesale_price": 20.0,
                             "offer_price": 22.0,
                             "export_price": 30.0},
                cost_pending=False, is_deleted=False,
            )
            # وعمود فيه قيمة أصلًا: النسخة في JSON تتشال من غير ما تلمس العمود
            filled_column = models.Item(
                company_code="C1", code="P2", name="صنف 2",
                selling_price=15.0, wholesale_price=9.0,
                half_wholesale_price=12.0, offer_price=None,
                prices_json={"half_wholesale_price": 99.0,
                             "offer_price": 18.0},
                cost_pending=False, is_deleted=False,
            )
            session.add_all([empty_columns, filled_column])
            await session.commit()

            moved = await pt.migrate_legacy_prices(session, "C1")
            assert moved == 2

            first = (await session.execute(
                select(models.Item).where(models.Item.code == "P1")
            )).scalar_one()
            # القيم ما ضاعتش: انتقلت للعمود
            assert first.half_wholesale_price == 20.0
            assert first.offer_price == 22.0
            # والنسخ اتشالت، والأنواع التانية فضلت في JSON
            assert first.prices_json == {"export_price": 30.0}

            second = (await session.execute(
                select(models.Item).where(models.Item.code == "P2")
            )).scalar_one()
            # العمود اللي فيه قيمة ما اتغيّرش بالنسخة القديمة
            assert second.half_wholesale_price == 12.0
            # والعمود الفاضي خد قيمة JSON
            assert second.offer_price == 18.0
            assert second.prices_json is None

            # idempotent
            assert await pt.migrate_legacy_prices(session, "C1") == 0

    try:
        asyncio.run(body())
    finally:
        asyncio.run(engine.dispose())


def test_display_defaults_per_section(tmp_path):
    engine = _engine(tmp_path, "pt6.db")

    async def body():
        factory = async_sessionmaker(engine, expire_on_commit=False)
        async with engine.begin() as conn:
            await conn.run_sync(models.Base.metadata.create_all)
        async with factory() as session:
            await pt.ensure_price_types(session, "C1")

            # الافتراضي المطلوب: مبيعات/مرتجعات بيع، مشتريات جملة، جرد الاثنين
            defaults = await pt.get_display_defaults(session, "C1")
            assert defaults["sales"] == [
                "selling_price", "wholesale_price",
                "half_wholesale_price", "offer_price"]
            assert defaults["returns"] == [
                "selling_price", "wholesale_price",
                "half_wholesale_price", "offer_price"]
            assert defaults["purchases"] == ["wholesale_price"]
            assert defaults["inventory"] == ["selling_price", "wholesale_price"]

            # اختيار متعدد + رفض مفتاح مش موجود
            saved = await pt.set_display_defaults(session, "C1", {
                "sales": ["selling_price", "offer_price", "ghost"],
                "purchases": ["wholesale_price"],
            }, updated_by="u@example.invalid")
            assert saved["sales"] == ["selling_price", "offer_price"]
            assert saved["purchases"] == ["wholesale_price"]
            # الأقسام اللي ما اتبعتتش تفضل على الافتراضي
            assert saved["returns"] == [
                "selling_price", "wholesale_price",
                "half_wholesale_price", "offer_price"]

    try:
        asyncio.run(body())
    finally:
        asyncio.run(engine.dispose())


def test_item_price_value_reads_columns_and_json():
    # الأنواع اللي كانت أعمدة (نص الجملة/عرض خاص) مصدرها العمود،
    # والأنواع المضافة بس مصدرها prices_json
    item = Item(code="1", name="x", selling_price=10.0, wholesale_price=8.0,
                offer_price=7.5, prices_json={"gold": 9.0})
    assert pt.item_price_value(item, "selling_price") == 10.0
    assert pt.item_price_value(item, "wholesale_price") == 8.0
    # نص الجملة/عرض خاص مصدرهم العمود حتى لو prices_json فيه نسخة قديمة
    assert pt.item_price_value(item, "offer_price") == 7.5
    assert pt.item_price_value(item, "gold") == 9.0
    assert pt.item_price_value(item, "unknown") is None

    pt.set_item_price_value(item, "gold", 11.0)
    assert item.prices_json["gold"] == 11.0
    pt.set_item_price_value(item, "gold", None)
    assert "gold" not in item.prices_json


# ------------------------------------------------------------------
# عبر HTTP حقيقي على الراوتر: مفاتيح القسم، CRUD، ومنع حذف المقفول
# ------------------------------------------------------------------
def _profile(**perms):
    return {
        "role": "employee",
        "company_code": "C1",
        "uid": "u1",
        "email": "u@example.invalid",
        "name": "مستخدم",
        "permissions": perms,
    }


def test_routes_require_keys_and_crud(tmp_path):
    import json as _json

    from fastapi import FastAPI, Request
    from fastapi.testclient import TestClient
    from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine

    from app.core.database import get_db
    from app.routes import settings as settings_routes

    engine = create_async_engine(
        "sqlite+aiosqlite:///" + str(tmp_path / "pt_http.db"))
    factory = async_sessionmaker(engine, expire_on_commit=False)

    async def _tables():
        async with engine.begin() as conn:
            await conn.run_sync(models.Base.metadata.create_all)

    asyncio.run(_tables())

    app = FastAPI()

    @app.middleware("http")
    async def _auth(request: Request, call_next):
        raw = request.headers.get("x-test-profile", "")
        request.state.auth_user = _json.loads(raw) if raw else {}
        return await call_next(request)

    async def _db():
        async with factory() as session:
            yield session

    app.dependency_overrides[get_db] = _db
    app.include_router(settings_routes.router, prefix="/settings")
    client = TestClient(app)

    viewer = _profile(**{"تكويد التسعير": {"إظهار تكويد التسعير": True}})
    editor = _profile(**{"تكويد التسعير": {
        "إظهار تكويد التسعير": True, "تعديل تكويد التسعير": True}})
    nobody = _profile()

    assert client.get("/settings/price-types/C1").status_code == 403
    r = client.get("/settings/price-types/C1",
                   headers={"x-test-profile": _json.dumps(viewer)})
    assert r.status_code == 200, r.text
    body = r.json()
    assert [t["key"] for t in body["types"]] == [
        "selling_price", "wholesale_price",
        "half_wholesale_price", "offer_price"]
    assert body["max_types"] == 6
    # «السعر المعروض» بقى لكل مستخدم في بروفايل الصلاحيات — مفيش نسخة شركة
    assert "display" not in body

    # إضافة بدون مفتاح التعديل: 403
    r = client.post("/settings/price-types/C1", json={"name": "سعر التصدير"},
                    headers={"x-test-profile": _json.dumps(viewer)})
    assert r.status_code == 403
    r = client.post("/settings/price-types/C1", json={"name": "سعر التصدير"},
                    headers={"x-test-profile": _json.dumps(nobody)})
    assert r.status_code == 403

    # إضافة بمفتاح التعديل
    r = client.post("/settings/price-types/C1", json={"name": "سعر التصدير"},
                    headers={"x-test-profile": _json.dumps(editor)})
    assert r.status_code == 200, r.text
    added = [t for t in r.json()["types"] if t["name"] == "سعر التصدير"]
    assert len(added) == 1
    new_id = added[0]["id"]

    # حذف نوع مقفول: 400 برسالة واضحة
    selling_id = next(t["id"] for t in r.json()["types"]
                      if t["key"] == "selling_price")
    r = client.delete(f"/settings/price-types/C1/{selling_id}",
                      headers={"x-test-profile": _json.dumps(editor)})
    assert r.status_code == 400
    assert "أساسي" in r.json()["detail"]

    # حذف النوع الجديد: تمام
    r = client.delete(f"/settings/price-types/C1/{new_id}",
                      headers={"x-test-profile": _json.dumps(editor)})
    assert r.status_code == 200

    # مسار إعداد العرض الشركي اتشال من الاستخدام
    r = client.put("/settings/price-display/C1",
                   json={"defaults": {"sales": ["selling_price"]}},
                   headers={"x-test-profile": _json.dumps(editor)})
    assert r.status_code in (404, 405), r.text

    asyncio.run(engine.dispose())


def test_ceiling_includes_price_types_section():
    from app.core import price_permissions_migration as ppm
    ceiling, _ = ppm.upgrade_price_permissions(
        {"التكويد": {"عرض سعر الجملة": True}}, ceiling=True)
    section = ceiling["تكويد التسعير"]
    assert section["إظهار تكويد التسعير"] is False
    assert section["تعديل تكويد التسعير"] is False


def test_serialize_item_includes_price_values_and_derived():
    from app.core.items_store import serialize_item

    item = Item(
        company_code="C1", code="1", name="صنف",
        selling_price=15.0, wholesale_price=10.0,
        offer_price=12.5,
        prices_json={"gold": 30.0},
        is_deleted=False,
    )
    data = serialize_item(
        item,
        visible={"selling_price", "wholesale_price", "offer_price"},
        price_keys=["selling_price", "wholesale_price", "offer_price"],
    )
    assert data["price_values"]["offer_price"] == 12.5
    # الفرق والنسبة للأنواع الإضافية مقابل سعر الجملة
    assert data["price_derived"]["offer_price"]["diff"] == 2.5
    assert round(data["price_derived"]["offer_price"]["pct"], 4) == 20.0
    # البيع/الجملة مش داخلين في المشتقات الجديدة (لهم أعمدة قديمة)
    assert "selling_price" not in data["price_derived"]
    # نوع غير مسموح برؤيته: قيمته null
    hidden = serialize_item(item, visible={"selling_price"},
                            price_keys=["offer_price"])
    assert hidden["price_values"]["offer_price"] is None


def test_serialize_item_never_leaks_derived_for_hidden_types():
    """الفرق والنسبة ما يتسرّبوش لنوع مقنّع (كانوا بيتحسبوا من القيمة الحقيقية)."""
    from app.core.items_store import serialize_item

    item = Item(
        company_code="C1", code="2", name="صنف",
        selling_price=15.0, wholesale_price=10.0,
        prices_json={"offer_price": 12.5, "gold": 20.0},
        is_deleted=False,
    )
    masked = serialize_item(
        item,
        visible={"selling_price"},
        price_keys=["selling_price", "offer_price", "gold"],
    )
    for key in ("offer_price", "gold"):
        assert masked["price_values"][key] is None
        assert masked["price_derived"][key] == {"diff": None, "pct": None}


def test_serialize_item_shows_company_types_for_cost_viewers():
    """أنواع الشركة الإضافية تظهر لمين يشوف سعر الجملة، وتتقنّع لغيره."""
    from app.core.items_store import serialize_item

    item = Item(
        company_code="C1", code="3", name="صنف",
        selling_price=15.0, wholesale_price=10.0,
        prices_json={"gold": 20.0},
        is_deleted=False,
    )
    keys = ["selling_price", "wholesale_price", "gold"]
    seen = serialize_item(item, visible={"selling_price", "wholesale_price"},
                          price_keys=keys)
    assert seen["price_values"]["gold"] == 20.0
    assert seen["price_derived"]["gold"]["diff"] == 10.0

    hidden = serialize_item(item, visible={"selling_price"}, price_keys=keys)
    assert hidden["price_values"]["gold"] is None


def test_derived_never_leaks_when_wholesale_itself_hidden():
    """مستخدم شايف «نص الجملة» بس (بدون سعر الجملة): مفيش diff ولا pct،
    وإلا سعر الجملة يتحسب عكسيًا = value − diff."""
    from app.core.items_store import serialize_item

    item = Item(
        company_code="C1", code="4", name="صنف",
        selling_price=120.0, wholesale_price=100.0,
        half_wholesale_price=120.0,
        is_deleted=False,
    )
    data = serialize_item(
        item,
        visible={"selling_price", "half_wholesale_price"},
        price_keys=["selling_price", "wholesale_price",
                    "half_wholesale_price"],
    )
    assert data["price_values"]["half_wholesale_price"] == 120.0
    assert data["price_values"]["wholesale_price"] is None
    assert data["price_derived"]["half_wholesale_price"] == {
        "diff": None, "pct": None
    }


def test_company_types_reach_coding_payload():
    """أنواع الشركة توصل لشاشة التكويد عبر prices.coding، ومتقنّعة لغيره."""
    from app.core.items_store import serialize_item

    item = Item(
        company_code="C1", code="5", name="صنف",
        selling_price=15.0, wholesale_price=10.0,
        prices_json={"gold": 20.0},
        is_deleted=False,
    )
    keys = ["selling_price", "wholesale_price", "gold"]
    seen = serialize_item(
        item,
        visible={"selling_price", "wholesale_price"},
        sections={"coding": ["selling_price", "wholesale_price"]},
        price_keys=keys,
    )
    assert seen["prices"]["coding"]["gold"] == 20.0

    hidden = serialize_item(
        item,
        visible={"selling_price"},
        sections={"coding": ["selling_price", "wholesale_price"]},
        price_keys=keys,
    )
    assert hidden["prices"]["coding"]["gold"] is None


def test_broadcast_mask_keeps_derived_and_company_types_in_coding_only():
    """قناع البث: الحقول المشتقة تفضل لمين شايف الجملة، وأنواع التسعير
    المضافة تتوسّع في قسم التكويد بس (ما تزوّدش صلاحية قسم على قسم)."""
    from app.core.sync import _strip_payload_for_profile

    payload = {
        "company_code": "C1",
        "code": "1",
        "category": "items",
        "selling_price": 15.0,
        "wholesale_price": 10.0,
        "price_values": {"selling_price": 15.0, "wholesale_price": 10.0,
                         "gold": 130.0},
        "price_derived": {"gold": {"diff": 120.0, "pct": 92.3}},
        "prices": {
            "coding": {"selling_price": 15.0, "wholesale_price": 10.0,
                       "profit_margin": 5.0, "gold": 130.0},
            "sales": {"selling_price": 15.0, "wholesale_price": 10.0,
                      "half_wholesale_price": 12.0},
        },
    }
    cost_viewer = {
        "role": "employee",
        "permissions": {"التكويد": {"عرض سعر الجملة": True}},
    }
    out = _strip_payload_for_profile(cost_viewer, "coding", payload)
    # المشتقة ظاهرة (كانت بتطلع null)
    assert out["prices"]["coding"]["profit_margin"] == 5.0
    # أنواع الشركة ظاهرة في التكويد
    assert out["price_values"]["gold"] == 130.0
    assert out["prices"]["coding"]["gold"] == 130.0
    # ومتقنّعة في قسم تاني (المستخدم مالوش حق نص الجملة في المبيعات)
    # الحقل بيتشال خالص من القسم غير المسموح (أأمن من null)
    assert out["prices"]["sales"].get("half_wholesale_price") is None

    no_cost = {"role": "employee", "permissions": {"التكويد": {"معاينة": True}}}
    hidden = _strip_payload_for_profile(no_cost, "coding", payload)
    assert hidden["price_values"]["gold"] is None
    assert hidden["price_derived"]["gold"] == {"diff": None, "pct": None}
