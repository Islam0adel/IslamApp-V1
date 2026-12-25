"""سويتش «تحديث التكويد» في المشتريات: تحديث الاسم وسعر الجملة فقط،
إنشاء صنف جديد عند غياب الكود، ورفض 403 بدون «تعديل الأسعار»."""
import asyncio
import uuid

import pytest
from fastapi import HTTPException
from sqlalchemy import select
from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine

from app.core import models
from app.routes import supplier

BASE_PERMS = {
    "المشتريات": {"اضافة": True, "تعديل": True},
    "التكويد": {"عرض سعر الجملة": True},
}
WITH_PRICE_EDIT = {
    "المشتريات": {"اضافة": True, "تعديل": True,
                    "تعديل سعر الجملة": True, "عرض سعر الجملة": True},
    "التكويد": {"عرض سعر الجملة": True},
}


class _Req:
    def __init__(self, payload, profile):
        self._payload = payload
        self.state = type("S", (), {"auth_user": dict(profile)})()

    async def json(self):
        return self._payload


async def _noop(*_a, **_k):
    return None


def _payload(code="P1", name="اسم من الفاتورة", price=12.0,
             add=True, unit=None):
    return {
        "company_code": "C1", "branch_code": "B1", "store_code": "S1",
        "serial": 0, "date": "2026-12-24", "supplier_name": "مورد",
        "payment_method": "نقدي", "treasury": "T1",
        "is_add_to_store": False, "is_add_to_coding": add,
        "default_unit": unit, "employee": "مستخدم",
        "items": [{"code": code, "name": name, "quantity": 2,
                   "price": price, "type": "وارد", "discountRate": 0.0,
                   "discountAmount": 0.0, "total": price * 2}],
        "total_amount": price * 2, "paid_amount": price * 2,
    }


async def _with_db(tmp_path, body):
    engine = create_async_engine(
        "sqlite+aiosqlite:///" + str(tmp_path / "doc.db"))
    factory = async_sessionmaker(engine, expire_on_commit=False)
    try:
        async with engine.begin() as conn:
            await conn.run_sync(models.Base.metadata.create_all)
        async with factory() as db:
            return await body(db)
    finally:
        await engine.dispose()


def test_updates_name_and_wholesale_only(tmp_path, monkeypatch):
    monkeypatch.setattr(supplier.manager, "broadcast", _noop)

    async def body(db):
        db.add(models.Item(
            company_code="C1", code="P1", name="اسم قديم",
            wholesale_price=10.0, selling_price=25.0, unit="وزن",
            barcode="BAR-1", half_wholesale_price=20.0, offer_price=22.0))
        await db.commit()

        profile = {"role": "employee", "company_code": "C1", "uid": "u1",
                   "permissions": WITH_PRICE_EDIT}
        await supplier.save_supplier_transaction(
            _Req(_payload(), profile), supplier.SupplierTransactionModel(
                **_payload()), db)

        row = (await db.execute(select(models.Item))).scalars().one()
        assert row.name == "اسم من الفاتورة"
        assert row.wholesale_price == 12.0
        # باقي الحقول ما اتلمستش
        assert row.selling_price == 25.0
        # الوحدة ما اتلمستش (القديمة «وزن» بتتحول عند الإقلاع بالترحيل)
        assert row.unit == "وزن"
        assert row.barcode == "BAR-1"
        assert row.half_wholesale_price == 20.0
        assert row.offer_price == 22.0
        # المشتقات اتعاد حسابها على السعر الجديد
        assert round(row.price_diff, 2) == 13.0
        assert round(row.margin_percent, 2) == 52.0
        assert round(row.half_wholesale_diff, 2) == 8.0

    asyncio.run(_with_db(tmp_path, body))


def test_creates_item_when_code_is_unknown(tmp_path, monkeypatch):
    monkeypatch.setattr(supplier.manager, "broadcast", _noop)

    async def body(db):
        profile = {"role": "employee", "company_code": "C1", "uid": "u1",
                   "permissions": WITH_PRICE_EDIT}
        payload = _payload(code="NEW7", name="صنف جديد", price=15.0,
                           unit="وزن")
        await supplier.save_supplier_transaction(
            _Req(payload, profile), supplier.SupplierTransactionModel(
                **payload), db)

        row = (await db.execute(select(models.Item))).scalars().one()
        assert (row.code, row.name) == ("NEW7", "صنف جديد")
        assert row.wholesale_price == 15.0
        assert row.unit == "كيلو"  # «وزن» القديمة تُخزَّن «كيلو»
        assert row.selling_price == 0.0
        assert row.cost_pending is False

    asyncio.run(_with_db(tmp_path, body))


def test_rejected_without_price_edit_right(tmp_path, monkeypatch):
    monkeypatch.setattr(supplier.manager, "broadcast", _noop)

    async def body(db):
        db.add(models.Item(company_code="C1", code="P1", name="قديم",
                           wholesale_price=10.0, selling_price=25.0))
        await db.commit()
        profile = {"role": "employee", "company_code": "C1", "uid": "u1",
                   "permissions": BASE_PERMS}
        with pytest.raises(HTTPException) as exc:
            await supplier.save_supplier_transaction(
                _Req(_payload(), profile), supplier.SupplierTransactionModel(
                    **_payload()), db)
        assert exc.value.status_code == 403
        assert "تعديل أسعار الأصناف" in str(exc.value.detail)
        # الصنف ما اتلمسش
        row = (await db.execute(select(models.Item))).scalars().one()
        assert row.name == "قديم" and row.wholesale_price == 10.0

    asyncio.run(_with_db(tmp_path, body))


def test_rejected_when_edit_right_without_wholesale_view(tmp_path, monkeypatch):
    """الشرط المزدوج: مفتاح التعديل لوحده مش كفاية — لازم يشوف سعر الجملة
    في نفس الصفحة، وإلا السويتش بيكتب سعر مش شايفه."""
    monkeypatch.setattr(supplier.manager, "broadcast", _noop)

    async def body(db):
        db.add(models.Item(company_code="C1", code="P1", name="قديم",
                           wholesale_price=10.0, selling_price=25.0))
        await db.commit()
        profile = {"role": "employee", "company_code": "C1", "uid": "u1",
                   "permissions": {
                       "حسابات الموردين": {"اضافة": True, "تعديل": True,
                                            "تعديل سعر الجملة": True},
                       "التكويد": {"عرض سعر الجملة": True},
                   }}
        with pytest.raises(HTTPException) as exc:
            await supplier.save_supplier_transaction(
                _Req(_payload(), profile), supplier.SupplierTransactionModel(
                    **_payload()), db)
        assert exc.value.status_code == 403
        row = (await db.execute(select(models.Item))).scalars().one()
        assert row.wholesale_price == 10.0

    asyncio.run(_with_db(tmp_path, body))
