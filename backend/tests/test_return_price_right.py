"""سعر بند المرتجع: من لا يملك «تغيير سعر البيع» لا يغيّره — ولو المرتجع
بدون فاتورة (السعر المرجعي = سعر الصنف في جدول الأصناف)."""
import asyncio
import uuid

import pytest
from fastapi import HTTPException
from sqlalchemy import select
from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine

from app.core import models
from app.routes import commercial


PROFILE = {
    "role": "employee", "company_code": "C1", "uid": "u1",
    "permissions": {"المرتجعات": {"إضافة": True, "قبول المرتجع بدون فاتورة": True}},
}


class _Req:
    def __init__(self, payload, profile):
        self._payload = payload
        self.state = type("S", (), {"auth_user": dict(profile)})()

    async def json(self):
        return self._payload


async def _noop(*_a, **_k):
    return None


def _payload(price):
    return {
        "id": str(uuid.uuid4()), "company_code": "C1", "branch_code": "B1",
        "store_code": "S1", "date": "2026-12-24", "sale_id": "",
        "customer_code": "CU1", "customer_name": "عميل",
        "items": [{"code": "P1", "name": "صنف", "quantity": 1, "price": price}],
        "total": price, "settlement_mode": "credit_first",
        "payments": [{"amount": price, "method": "نقدي"}],
    }


async def _with_db(tmp_path, body):
    engine = create_async_engine("sqlite+aiosqlite:///" + str(tmp_path / "ret.db"))
    factory = async_sessionmaker(engine, expire_on_commit=False)
    try:
        async with engine.begin() as conn:
            await conn.run_sync(models.Base.metadata.create_all)
        async with factory() as db:
            db.add(models.Item(company_code="C1", code="P1", name="صنف",
                               selling_price=10.0, wholesale_price=7.0))
            await db.commit()
            return await body(db)
    finally:
        await engine.dispose()


def test_return_without_invoice_rejects_price_change(tmp_path, monkeypatch):
    monkeypatch.setattr(commercial.manager, "broadcast", _noop)

    async def body(db):
        # سعر مختلف عن سعر الصنف (10) بدون حق تغيير سعر البيع = رفض
        with pytest.raises(HTTPException) as exc:
            await commercial.save_kind(
                "returns", _Req(_payload(5.0), PROFILE), db)
        assert exc.value.status_code == 403
        assert "تغيير سعر البيع" in str(exc.value.detail)

        # نفس سعر الصنف يمر من هذا الفحص (مش رفض سعر)
        try:
            await commercial.save_kind(
                "returns", _Req(_payload(10.0), PROFILE), db)
        except HTTPException as denied:
            assert "تغيير سعر البيع" not in str(denied.detail)
        rows = (await db.execute(select(models.SaleReturnRecord))).scalars().all()
        assert len(rows) <= 1

    asyncio.run(_with_db(tmp_path, body))
