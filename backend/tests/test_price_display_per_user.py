"""«الأسعار المعروضة» لكل مستخدم: بتتحفظ مع الصلاحيات وبتتقرأ من البروفايل.

القرار (إسلام ٢٦ ديسمبر): الإعداد لكل موظف، في مستند صلاحياته، بيتزامن
مع `permissions_changed` زي أي صلاحية، والافتراضي هو سلوك كل صفحة قبل
التغيير لما الحقل مش موجود.
"""
import asyncio
import copy

import pytest

from app.core import price_types as pt
from app.routes import auth, settings, sync
from test_permission_editor_integration import ACTOR, TARGET, fixture, load

DISPLAY_KEY = {"صلاحيات عامة": {"صفحة الصلاحيات(الاعدادات)": True}}
FOUR = ["selling_price", "wholesale_price",
        "half_wholesale_price", "offer_price"]


def _with_key(source):
    """الأدمن في الـfixture مالوش صلاحيات مخزّنة: نمنحه مفتاح الصفحة."""
    source.cached_actor["permissions"] = copy.deepcopy(DISPLAY_KEY)
    source.patch(ACTOR, permissions=copy.deepcopy(DISPLAY_KEY))


# ============================================================
# تنضيف القيمة (fail closed)
# ============================================================

def test_sanitize_keeps_selected_and_fills_missing_sections_with_defaults():
    out = pt.sanitize_user_display({"sales": ["selling_price"]}, FOUR)
    assert out["sales"] == ["selling_price"]
    # القسم الغائب = الافتراضي بالحرف
    assert out["coding"] == FOUR
    assert out["purchases"] == ["wholesale_price"]
    assert out["inventory"] == ["selling_price", "wholesale_price"]
    # كل أقسام العرض السبعة موجودة دايمًا
    assert set(out) == set(pt.DISPLAY_SECTIONS)


def test_sanitize_keeps_an_explicitly_empty_section():
    out = pt.sanitize_user_display({"sales": []}, FOUR)
    assert out["sales"] == []


def test_sanitize_drops_unknown_sections_and_keys_and_duplicates():
    out = pt.sanitize_user_display(
        {"sales": ["selling_price", "selling_price", "export_price", 5],
         "unknown": ["selling_price"]}, FOUR)
    assert out["sales"] == ["selling_price"]
    assert "unknown" not in out


def test_sanitize_malformed_section_falls_back_to_default():
    out = pt.sanitize_user_display({"sales": "selling_price"}, FOUR)
    assert out["sales"] == FOUR


def test_sanitize_rejects_a_non_object():
    with pytest.raises(ValueError):
        pt.sanitize_user_display(["sales"], FOUR)


# ============================================================
# البوابة: مفتاح صفحة الصلاحيات
# ============================================================

def test_price_display_gate_accepts_super_admin_and_page_key_only():
    assert auth._can_edit_price_display({"role": "super_admin"}) is True
    assert auth._can_edit_price_display(
        {"role": "admin", "permissions": DISPLAY_KEY}) is True
    assert auth._can_edit_price_display(
        {"role": "admin", "permissions": {"المبيعات": {"معاينة": True}}}) is False
    assert auth._can_edit_price_display({"role": "employee"}) is False
    # مفتاح التكويد وحده لا يكفي
    assert auth._can_edit_price_display(
        {"role": "admin", "permissions": {"التكويد": {"تعديل الأسعار": True}}}
    ) is False


# ============================================================
# الحفظ مع الصلاحيات
# ============================================================

def test_price_display_is_saved_next_to_permissions(tmp_path, monkeypatch):
    async def run():
        async with fixture(tmp_path, monkeypatch) as (client, source, _, _):
            _with_key(source)
            _, data = await load(client)
            data["price_display"] = {"sales": ["selling_price"],
                                     "purchases": []}
            response = await client.post("/auth/update-permissions", json=data)
            assert response.status_code == 200, response.text
            stored = source.records[TARGET]["price_display"]
            assert stored["sales"] == ["selling_price"]
            # قائمة فاضية = مقصودة، مش افتراضي
            assert stored["purchases"] == []
            # الأقسام اللي ما اتبعتتش بتاخد الافتراضي
            assert stored["coding"] == FOUR
            # والصلاحيات نفسها اتحفظت في نفس الطلب
            assert source.records[TARGET]["permissions"] == data["permissions"]
    asyncio.run(run())


def test_price_display_ignores_keys_that_are_not_company_types(tmp_path, monkeypatch):
    async def run():
        async with fixture(tmp_path, monkeypatch) as (client, source, _, _):
            _with_key(source)
            _, data = await load(client)
            data["price_display"] = {"sales": ["selling_price", "export_price"]}
            response = await client.post("/auth/update-permissions", json=data)
            assert response.status_code == 200, response.text
            assert source.records[TARGET]["price_display"]["sales"] == [
                "selling_price"]
    asyncio.run(run())


def test_price_display_requires_the_permissions_page_key(tmp_path, monkeypatch):
    async def run():
        async with fixture(tmp_path, monkeypatch) as (client, source, _, _):
            # من غير منح المفتاح للأدمن
            _, data = await load(client)
            data["price_display"] = {"sales": ["selling_price"]}
            response = await client.post("/auth/update-permissions", json=data)
            assert response.status_code == 403, response.text
            assert "price_display" not in source.records[TARGET]
            # ولا حاجة اتكتبت ولا اتعمل كوميت
            assert source.records[TARGET]["permissions"] == {}
            assert source.commits == 0
    asyncio.run(run())


def test_price_display_malformed_payload_is_rejected(tmp_path, monkeypatch):
    async def run():
        async with fixture(tmp_path, monkeypatch) as (client, source, _, _):
            _with_key(source)
            _, data = await load(client)
            data["price_display"] = "sales"
            response = await client.post("/auth/update-permissions", json=data)
            assert response.status_code == 422, response.text
            assert "price_display" not in source.records[TARGET]
    asyncio.run(run())


def test_editor_read_exposes_the_stored_price_display(tmp_path, monkeypatch):
    async def run():
        async with fixture(tmp_path, monkeypatch) as (client, source, _, _):
            _with_key(source)
            source.patch(TARGET, price_display={"sales": ["offer_price"]})
            value, _ = await load(client)
            assert value["price_display"] == {"sales": ["offer_price"]}
    asyncio.run(run())


def test_editor_read_returns_null_when_never_set(tmp_path, monkeypatch):
    async def run():
        async with fixture(tmp_path, monkeypatch) as (client, _, _, _):
            value, _ = await load(client)
            assert value.get("price_display") is None
    asyncio.run(run())


# ============================================================
# المزامنة: تغييره لازم يبعت permissions_changed
# ============================================================

def test_profile_signature_changes_with_price_display():
    base = {"role": "employee", "permissions": {}, "is_active": True}
    before = sync._profile_signature(base)
    after = sync._profile_signature(
        {**base, "price_display": {"sales": ["selling_price"]}})
    assert before != after
    # ونفس القيمة = نفس البصمة (مفيش إشعار زيادة)
    assert after == sync._profile_signature(
        {**base, "price_display": {"sales": ["selling_price"]}})


# ============================================================
# مصدر واحد: مفيش نسخة شركة في البث أو الـGET
# ============================================================

def test_company_price_display_route_is_retired():
    paths = {getattr(route, "path", "") for route in settings.router.routes}
    assert "/price-display/{company_code}" not in paths
    assert not any("price-display" in path for path in paths)


def test_session_profile_returns_price_display():
    """الحقل لازم يوصل للجهاز فعلاً من /auth/session-profile.

    ده السبب الجذري: الحقل كان بيتخزن على المستند وما بيطلعش في رد
    البروفايل، فالجهاز كان بيفضل على الافتراضي (الأربعة).
    """
    import asyncio

    import httpx
    from fastapi import FastAPI, Request

    from app.routes import auth

    profile = {
        "uid": "uid-1", "email": "u@example.invalid", "company_code": "",
        "role": "employee", "job_code": "1", "is_active": True,
        "permissions": {"التكويد": {"معاينة": True}},
        "allowed_branches": ["all"],
        "price_display": {"coding": ["selling_price"]},
    }

    app = FastAPI()

    @app.middleware("http")
    async def identity(request: Request, call_next):
        request.state.auth_user = dict(profile)
        return await call_next(request)

    app.include_router(auth.router, prefix="/auth")

    async def run():
        async with httpx.AsyncClient(
                transport=httpx.ASGITransport(app=app),
                base_url="http://fixture") as client:
            response = await client.get("/auth/session-profile")
            assert response.status_code == 200, response.text
            body = response.json()
            assert body["price_display"] == {"coding": ["selling_price"]}
            # وباقي الحقول زي ما هي
            assert body["permissions"] == profile["permissions"]

    asyncio.run(run())
