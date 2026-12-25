# backend/tests/test_code_defaults_unit.py
"""الوحدة الافتراضية للشركة (قطعة/كيلو): عمود جديد، حفظ، تحقق، وبث مقلَّم."""
import asyncio

import pytest
from fastapi import HTTPException

from app.core.models import CompanyCodeDefaults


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


def _editor():
    return _profile(**{"الكود الافتراضى": {
        "إظهار الكود الافتراضى": True,
        "تعديل الكود الافتراضى": True}})


def test_column_exists_with_piece_default():
    column = CompanyCodeDefaults.__table__.c.default_unit
    assert column.nullable is False
    assert column.default.arg == "قطعة"


def test_normalize_accepts_only_piece_and_kilo():
    from app.routes.settings import normalize_default_unit
    assert normalize_default_unit("كيلو") == "كيلو"
    # «وزن» قيمة قديمة محفوظة معناها كيلو
    assert normalize_default_unit("وزن") == "كيلو"
    assert normalize_default_unit(" قطعة ") == "قطعة"
    # أي قيمة تانية ترجع للافتراضي
    assert normalize_default_unit("طن") == "قطعة"
    assert normalize_default_unit("") == "قطعة"
    assert normalize_default_unit(None) == "قطعة"


def test_strip_hides_unit_without_visibility_key():
    from app.core.sync import _strip_payload_for_profile
    payload = {
        "company_code": "C1", "prefix": "2001", "item_digits": 5,
        "weight_digits": 5, "reserved_digits": 1, "decimals": 3,
        "default_unit": "كيلو",
    }
    hidden = _strip_payload_for_profile(
        _profile(), "code_defaults", dict(payload))
    assert "default_unit" not in hidden

    shown = _strip_payload_for_profile(
        _profile(**{"الكود الافتراضى": {"إظهار الكود الافتراضى": True}}),
        "code_defaults", dict(payload))
    assert shown["default_unit"] == "كيلو"


def test_endpoint_saves_and_normalizes_unit(tmp_path):
    from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine
    from app.core import models
    from app.routes import settings as settings_routes

    engine = create_async_engine(
        "sqlite+aiosqlite:///" + str(tmp_path / "cdu.db"))

    async def body():
        factory = async_sessionmaker(engine, expire_on_commit=False)
        async with engine.begin() as conn:
            await conn.run_sync(models.Base.metadata.create_all)
        async with factory() as session:
            # شركة مالهاش صف: الافتراضي «قطعة»
            viewer = _profile(**{"الكود الافتراضى": {
                "إظهار الكود الافتراضى": True}})
            fresh = await settings_routes.get_code_defaults(
                "C1", _Req(viewer), session)
            assert fresh["exists"] is False
            assert fresh["default_unit"] == "قطعة"

            # حفظ «كيلو»
            kilo = settings_routes.CodeDefaultsPayload(
                prefix="2001", item_digits=5, weight_digits=5,
                reserved_digits=1, decimals=3, default_unit="كيلو")
            saved = await settings_routes.put_code_defaults(
                "C1", kilo, _Req(_editor()), session)
            assert saved["default_unit"] == "كيلو"

            row = await session.get(CompanyCodeDefaults, "C1")
            assert row is not None and row.default_unit == "كيلو"

            again = await settings_routes.get_code_defaults(
                "C1", _Req(viewer), session)
            assert again["default_unit"] == "كيلو"

            # قيمة غير مسموح بها: تتخزّن «قطعة» بدل ما تترفض
            bad = settings_routes.CodeDefaultsPayload(
                prefix="2001", item_digits=5, weight_digits=5,
                reserved_digits=1, decimals=3, default_unit="طن")
            stored = await settings_routes.put_code_defaults(
                "C1", bad, _Req(_editor()), session)
            assert stored["default_unit"] == "قطعة"
            await session.refresh(row)
            assert row.default_unit == "قطعة"

            # حمولة بدون الحقل (عميل قديم): تفضل «قطعة»
            legacy = settings_routes.CodeDefaultsPayload(
                prefix="2001", item_digits=5, weight_digits=5,
                reserved_digits=1, decimals=3)
            assert legacy.default_unit == "قطعة"

    try:
        asyncio.run(body())
    finally:
        asyncio.run(engine.dispose())


def test_edit_key_still_required_for_unit(tmp_path):
    from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine
    from app.core import models
    from app.routes import settings as settings_routes

    engine = create_async_engine(
        "sqlite+aiosqlite:///" + str(tmp_path / "cdu2.db"))

    async def body():
        factory = async_sessionmaker(engine, expire_on_commit=False)
        async with engine.begin() as conn:
            await conn.run_sync(models.Base.metadata.create_all)
        async with factory() as session:
            viewer = _profile(**{"الكود الافتراضى": {
                "إظهار الكود الافتراضى": True}})
            body_in = settings_routes.CodeDefaultsPayload(
                prefix="2001", item_digits=5, weight_digits=5,
                reserved_digits=1, decimals=3, default_unit="كيلو")
            with pytest.raises(HTTPException) as err:
                await settings_routes.put_code_defaults(
                    "C1", body_in, _Req(viewer), session)
            assert err.value.status_code == 403

    try:
        asyncio.run(body())
    finally:
        asyncio.run(engine.dispose())
