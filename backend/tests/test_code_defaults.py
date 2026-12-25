# backend/tests/test_code_defaults.py
"""إعدادات الكود الافتراضي: قراءة/كتابة بمفاتيح القسم، سجل تدقيق، وبث مقلَّم."""
import asyncio

import pytest
from fastapi import HTTPException

from app.core.models import AuditLog, CompanyCodeDefaults


def _profile(**perms):
    return {
        "role": "employee",
        "company_code": "C1",
        "uid": "u1",
        "email": "u@example.invalid",
        "name": "مستخدم",
        "permissions": perms,
    }


class _Req:
    def __init__(self, profile):
        self.state = type("S", (), {"auth_user": profile})()


def test_strip_hides_values_without_visibility_key():
    from app.core.sync import _strip_payload_for_profile
    payload = {
        "company_code": "C1", "prefix": "2001", "item_digits": 5,
        "weight_digits": 5, "reserved_digits": 1, "decimals": 3,
    }
    hidden = _strip_payload_for_profile(
        _profile(), "code_defaults", dict(payload))
    assert "prefix" not in hidden and "item_digits" not in hidden
    assert hidden["company_code"] == "C1"

    shown = _strip_payload_for_profile(
        _profile(**{"الكود الافتراضى": {"إظهار الكود الافتراضى": True}}),
        "code_defaults", dict(payload))
    assert shown["prefix"] == "2001" and shown["decimals"] == 3


def test_section_map_routes_code_defaults():
    from app.core.notification_events import _SECTION_MAP, _can_view_section
    assert _SECTION_MAP["code_defaults"][0] == "code_defaults"
    assert _can_view_section(
        _profile(**{"الكود الافتراضى": {"إظهار الكود الافتراضى": True}}),
        "code_defaults", data_only=True) is True
    assert _can_view_section(
        _profile(), "code_defaults", data_only=True) is False


# ------------------------------------------------------------------
# نقاط النهاية: 403 بدون المفتاح، وحفظ + سجل تدقيق + بث عند النجاح
# ------------------------------------------------------------------
def test_endpoints_require_keys_and_write_audit(tmp_path):
    from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine
    from app.core import models
    from app.routes import settings as settings_routes

    engine = create_async_engine(
        "sqlite+aiosqlite:///" + str(tmp_path / "cd.db"))

    async def body():
        factory = async_sessionmaker(engine, expire_on_commit=False)
        async with engine.begin() as conn:
            await conn.run_sync(models.Base.metadata.create_all)
        async with factory() as session:
            body_in = settings_routes.CodeDefaultsPayload(
                prefix="3002", item_digits=4, weight_digits=6,
                reserved_digits=1, decimals=3)

            # بدون مفتاح الظهور: 403
            with pytest.raises(HTTPException) as view_err:
                await settings_routes.get_code_defaults(
                    "C1", _Req(_profile()), session)
            assert view_err.value.status_code == 403

            # الظهور بدون التعديل: القراءة تمام، والكتابة 403
            viewer = _profile(**{"الكود الافتراضى": {
                "إظهار الكود الافتراضى": True}})
            data = await settings_routes.get_code_defaults("C1", _Req(viewer), session)
            assert data["exists"] is False and data["prefix"] == "2001"
            with pytest.raises(HTTPException) as edit_err:
                await settings_routes.put_code_defaults(
                    "C1", body_in, _Req(viewer), session)
            assert edit_err.value.status_code == 403

            # المفتاحان: الحفظ ينجح ويُسجَّل في سجل التدقيق
            editor = _profile(**{"الكود الافتراضى": {
                "إظهار الكود الافتراضى": True,
                "تعديل الكود الافتراضى": True}})
            saved = await settings_routes.put_code_defaults(
                "C1", body_in, _Req(editor), session)
            assert saved["exists"] is True and saved["prefix"] == "3002"
            assert saved["item_digits"] == 4

            row = await session.get(CompanyCodeDefaults, "C1")
            assert row is not None and row.updated_by == "u@example.invalid"

            from sqlalchemy import select
            logs = (await session.execute(select(AuditLog))).scalars().all()
            assert len(logs) == 1
            assert logs[0].section == "الكود الافتراضى"
            assert logs[0].action == "update"
            assert logs[0].actor_email == "u@example.invalid"
            assert logs[0].details["after"]["prefix"] == "3002"

            # القراءة بعد الحفظ ترجّع نفس القيم
            again = await settings_routes.get_code_defaults(
                "C1", _Req(viewer), session)
            assert again["prefix"] == "3002" and again["decimals"] == 3

    try:
        asyncio.run(body())
    finally:
        asyncio.run(engine.dispose())


def test_endpoint_rejects_bad_values(tmp_path):
    from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine
    from app.core import models
    from app.routes import settings as settings_routes

    engine = create_async_engine(
        "sqlite+aiosqlite:///" + str(tmp_path / "cd2.db"))

    async def body():
        factory = async_sessionmaker(engine, expire_on_commit=False)
        async with engine.begin() as conn:
            await conn.run_sync(models.Base.metadata.create_all)
        async with factory() as session:
            editor = _profile(**{"الكود الافتراضى": {
                "إظهار الكود الافتراضى": True,
                "تعديل الكود الافتراضى": True}})
            bad_prefix = settings_routes.CodeDefaultsPayload(
                prefix="A2001", item_digits=5, weight_digits=5,
                reserved_digits=1, decimals=3)
            with pytest.raises(HTTPException) as err:
                await settings_routes.put_code_defaults(
                    "C1", bad_prefix, _Req(editor), session)
            assert err.value.status_code == 400
            bad_digits = settings_routes.CodeDefaultsPayload(
                prefix="2001", item_digits=0, weight_digits=5,
                reserved_digits=1, decimals=3)
            with pytest.raises(HTTPException) as err2:
                await settings_routes.put_code_defaults(
                    "C1", bad_digits, _Req(editor), session)
            assert err2.value.status_code == 400

    try:
        asyncio.run(body())
    finally:
        asyncio.run(engine.dispose())


def test_ceiling_includes_code_defaults_section():
    """سياسة شركة مفعّلة: القسم لازم يكون في السقف عشان المفاتيح تبقى فعّالة."""
    from app.core import price_permissions_migration as ppm
    ceiling, _ = ppm.upgrade_price_permissions(
        {"التكويد": {"عرض سعر الجملة": True}}, ceiling=True)
    section = ceiling["الكود الافتراضى"]
    assert section["إظهار الكود الافتراضى"] is False
    assert section["تعديل الكود الافتراضى"] is False


# ------------------------------------------------------------------
# عبر HTTP حقيقي على الراوتر (TestClient): المسارات موجودة فعلًا
# ------------------------------------------------------------------
def test_routes_over_http(tmp_path):
    import json as _json

    from fastapi import FastAPI, Request
    from fastapi.testclient import TestClient
    from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine

    from app.core import models
    from app.core.database import get_db
    from app.routes import settings as settings_routes

    engine = create_async_engine(
        "sqlite+aiosqlite:///" + str(tmp_path / "cd_http.db"))
    factory = async_sessionmaker(engine, expire_on_commit=False)

    async def _make_tables():
        async with engine.begin() as conn:
            await conn.run_sync(models.Base.metadata.create_all)

    asyncio.run(_make_tables())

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

    viewer = _profile(**{"الكود الافتراضى": {"إظهار الكود الافتراضى": True}})
    editor = _profile(**{"الكود الافتراضى": {
        "إظهار الكود الافتراضى": True, "تعديل الكود الافتراضى": True}})
    nobody = _profile()

    # 403 بدون مفتاح الظهور
    assert client.get("/settings/code-defaults/C1").status_code == 403
    r = client.get("/settings/code-defaults/C1",
                   headers={"x-test-profile": _json.dumps(viewer)})
    assert r.status_code == 200
    body = r.json()
    assert body["exists"] is False and body["prefix"] == "2001"

    # 403 للكتابة بدون مفتاح التعديل
    payload = {"prefix": "3002", "item_digits": 4, "weight_digits": 6,
               "reserved_digits": 1, "decimals": 3}
    r = client.put("/settings/code-defaults/C1", json=payload,
                   headers={"x-test-profile": _json.dumps(viewer)})
    assert r.status_code == 403
    r = client.put("/settings/code-defaults/C1", json=payload,
                   headers={"x-test-profile": _json.dumps(nobody)})
    assert r.status_code == 403

    # الحفظ بالمفتاحين
    r = client.put("/settings/code-defaults/C1", json=payload,
                   headers={"x-test-profile": _json.dumps(editor)})
    assert r.status_code == 200, r.text
    saved = r.json()
    assert saved["prefix"] == "3002" and saved["exists"] is True

    # القراءة بعد الحفظ
    r = client.get("/settings/code-defaults/C1",
                   headers={"x-test-profile": _json.dumps(viewer)})
    assert r.json()["prefix"] == "3002"

    # قيمة غير صالحة → 400
    bad = dict(payload, prefix="A2001")
    r = client.put("/settings/code-defaults/C1", json=bad,
                   headers={"x-test-profile": _json.dumps(editor)})
    assert r.status_code == 400

    # سجل التدقيق اتكتب
    async def _logs():
        from sqlalchemy import select
        async with factory() as session:
            return (await session.execute(select(AuditLog))).scalars().all()

    logs = asyncio.run(_logs())
    assert len(logs) == 1
    assert logs[0].section == "الكود الافتراضى"
    assert logs[0].details["after"]["prefix"] == "3002"
    asyncio.run(engine.dispose())
