"""رقم الإذن لا يتغيّر عند التعديل — لكل صفحات الأذونات.

قرار المالك ٢٠٢٦-١٢-٣٠: «المفروض في التعديل ميبقاش فيه تغيير لرقم الإذن
لأنه موجود بالفعل، بس بيتم تعديل بياناته». الاختبارات دي بتشغّل الراوتات
نفسها على SQLite معزولة (مع نفس الفهارس الفريدة الجزئية الموجودة في
الإنتاج) وتتأكد إن رقم السجل المخزّن ثابت، وإن التعارض بقى 409 مش 500.
"""
import asyncio
from types import SimpleNamespace

import pytest
from sqlalchemy import func, select, text
from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine

from app.core import models, schemas
from app.core.database import Base
from app.routes import commercial, inventory, supplier, supplier_settlement, transactions


# ============================================================
# أدوات مشتركة
# ============================================================


def _profile():
    return {
        "uid": "u1",
        "role": "admin",
        "company_code": "C1",
        "allowed_branches": ["B1"],
        "permissions": {
            "المشتريات": {"اضافة": True, "تعديل": True, "حذف": True, "عرض سعر الجملة": True},
            "الجرد": {"اضافة": True, "تعديل": True, "حذف": True},
            "تسويات الموردين": {"إضافة": True, "تعديل": True, "حذف": True},
            "اليومية": {"ادخال اذون": True, "التعديل": True, "الحذف": True},
            "المبيعات": {"إضافة": True, "تعديل": True, "حذف": True, "تغيير سعر البيع": True},
            "التكويد": {"عرض سعر الجملة": True, "اضافة صنف": True},
        },
    }


def _request():
    return SimpleNamespace(state=SimpleNamespace(auth_user=_profile()))


class _JsonRequest:
    """طلب وهمي لمسارات الكوميرشال اللي بتقرا data من request.json()."""

    def __init__(self, payload, profile=None):
        self._payload = payload
        self.state = SimpleNamespace(auth_user=profile or _profile())

    async def json(self):
        return self._payload


def _purchase(doc_id=None, serial=0, client_ref=None, code="I1", price=100.0):
    return schemas.SupplierTransactionModel(
        company_code="C1",
        branch_code="B1",
        store_code="S1",
        serial=serial,
        date="2026-12-29",
        supplier_name="ايهاب نور الدين",
        payment_method="آجل",
        treasury="",
        is_add_to_store=True,
        employee="مستخدم تجربة",
        items=[
            schemas.SupplierItemModel(
                code=code, name="صنف تجربة", quantity=2, price=price,
                type="وارد", discountRate=0, discountAmount=0, total=2 * price,
            )
        ],
        total_amount=2 * price,
        paid_amount=0,
        doc_id=doc_id,
        client_ref=client_ref,
    )


def _settlement(doc_id=None, serial=0, client_ref=None):
    return schemas.SupplierSettlementModel(
        company_code="C1",
        branch_code="B1",
        serial=serial,
        date="2026-12-29",
        supplier_name="ايهاب نور الدين",
        payment_method="نقدي",
        treasury="A",
        amount=1000,
        statement="تسوية تجربة",
        employee="مستخدم تجربة",
        doc_id=doc_id,
        client_ref=client_ref,
    )


def _inventory(doc_id=None, serial=0, client_ref=None, date="2026-12-29", store="S1"):
    return schemas.InventoryModel(
        company_code="C1",
        branch_code="B1",
        store_code=store,
        date=date,
        inventory_type="جرد",
        items=[
            schemas.InventoryItemModel(
                code="I1", name="صنف تجربة", quantity=5,
                wholesalePrice=10, retailPrice=15,
                wholesaleValue=50, retailValue=75,
            )
        ],
        total_wholesale=50,
        total_retail=75,
        serial=serial,
        doc_id=doc_id,
        client_ref=client_ref,
    )


def _sale(record_id="s1", serial=0, total=200.0, base=None):
    return {
        "id": record_id,
        "company_code": "C1",
        "branch_code": "B1",
        "store_code": "S1",
        "serial": serial,
        "date": "2026-12-29",
        "customer_code": "",
        "customer_name": "عميل نقدي",
        "cashier": "",
        "seller": "",
        "items": [
            {"code": "I1", "name": "صنف تجربة", "quantity": 2, "price": 100.0,
             "total": 200.0, "type": "بيع"}
        ],
        "subtotal": total,
        "discount": 0.0,
        "total": total,
        "paid": 0.0,
        "due": total,
        "payments": [],
        "employee": "مستخدم تجربة",
        "base_updated_at": base,
    }


def _journal(serial=0, link_id="L1", amount=500.0):
    return schemas.TransactionModel(
        company_code="C1",
        branch_code="B1",
        serial=serial,
        treasury="A",
        amount=amount,
        statement="قيد تجربة",
        category="بضاعة",
        date="2026-12-29",
        type="مصروف",
        employee="مستخدم تجربة",
        link_id=link_id,
    )


async def _noop_broadcast(*args, **kwargs):
    return None


def _run(tmp_path, name, body, with_unique_index=True):
    async def main():
        engine = create_async_engine(
            "sqlite+aiosqlite:///" + str(tmp_path / (name + ".db")))
        factory = async_sessionmaker(engine, expire_on_commit=False)
        async with engine.begin() as conn:
            await conn.run_sync(Base.metadata.create_all)
            if with_unique_index:
                # نفس الفهرس الفريد الجزئي الموجود في الإنتاج (نسخة SQLite)
                await conn.execute(text(
                    "CREATE UNIQUE INDEX IF NOT EXISTS ux_sup_serial ON "
                    "supplier_records(company_code, branch_code, serial) "
                    "WHERE is_deleted = 0"))
                await conn.execute(text(
                    "CREATE UNIQUE INDEX IF NOT EXISTS ux_set_serial ON "
                    "supplier_settlements(company_code, branch_code, serial) "
                    "WHERE is_deleted = 0"))
        try:
            async with factory() as db:
                await body(db)
        finally:
            await engine.dispose()

    asyncio.run(main())


@pytest.fixture(autouse=True)
def _quiet_broadcasts(monkeypatch):
    for module in (supplier, inventory, supplier_settlement, commercial, transactions):
        monkeypatch.setattr(module.manager, "broadcast", _noop_broadcast)


# ============================================================
# ١) المشتريات
# ============================================================


def test_supplier_edit_never_rewrites_serial(tmp_path):
    async def body(db):
        req = _request()
        first = await supplier.save_supplier_transaction(
            req, _purchase(client_ref="local-1-1"), db)
        doc_id = str(first["doc_id"])
        official = first["serial"]
        assert official > 0

        # إذن تاني واخد رقمًا أعلى — العميل بيبعت رقمه بالغلط في التعديل
        second = await supplier.save_supplier_transaction(
            req, _purchase(serial=official + 1), db)
        assert second["serial"] == official + 1

        updated = await supplier.save_supplier_transaction(
            req, _purchase(doc_id=doc_id, serial=official + 1), db)
        assert updated["serial"] == official, "التعديل ما يغيّرش رقم الإذن"

        stored = await db.get(models.SupplierRecord, int(doc_id))
        assert stored.serial == official
        assert stored.total_amount == 200.0  # البيانات نفسها اتعدلت
        count = await db.scalar(select(func.count()).select_from(models.SupplierRecord))
        assert count == 2

    _run(tmp_path, "supplier_serial", body)


def test_supplier_create_with_taken_serial_is_409_not_500(tmp_path):
    """تعارض الرقم عند الإنشاء يبقى رفضًا مفهومًا لا خطأ خادم مؤقت."""

    async def body(db):
        req = _request()
        first = await supplier.save_supplier_transaction(
            req, _purchase(client_ref="local-2-1"), db)
        taken = first["serial"]

        with pytest.raises(Exception) as exc:
            await supplier.save_supplier_transaction(
                req, _purchase(serial=taken), db)
        assert getattr(exc.value, "status_code", None) == 409, (
            "التعارض لازم يكون 409 مش 500")

    _run(tmp_path, "supplier_conflict", body)


# ============================================================
# ٢) تسويات الموردين
# ============================================================


def test_settlement_edit_never_rewrites_serial(tmp_path):
    async def body(db):
        req = _request()
        first = await supplier_settlement.save_settlement(
            req, _settlement(client_ref="local-3-1"), db)
        doc_id = str(first["doc_id"])
        official = first["serial"]

        await supplier_settlement.save_settlement(
            req, _settlement(serial=official + 1), db)

        updated = await supplier_settlement.save_settlement(
            req, _settlement(doc_id=doc_id, serial=official + 1), db)
        assert updated["serial"] == official

        stored = await db.get(models.SupplierSettlementRecord, int(doc_id))
        assert stored.serial == official
        assert stored.amount == 1000

    _run(tmp_path, "settlement_serial", body)


# ============================================================
# ٣) الجرد
# ============================================================


def test_inventory_edit_never_rewrites_serial(tmp_path):
    async def body(db):
        req = _request()
        first = await inventory.save_inventory(
            req, _inventory(client_ref="local-4-1"), db)
        doc_id = str(first["doc_id"])
        official = first["serial"]

        await inventory.save_inventory(
            req, _inventory(serial=official + 1, date="2026-12-30"), db)

        updated = await inventory.save_inventory(
            req, _inventory(doc_id=doc_id, serial=official + 1), db)
        assert updated["serial"] == official

        stored = await db.get(models.InventoryRecord, int(doc_id))
        assert stored.serial == official

    _run(tmp_path, "inventory_serial", body)


def test_inventory_edit_to_taken_date_is_409(tmp_path):
    """نقل جرد لتاريخ عليه جرد نشط = رفض 409 واضح مش 500 ولا كتابة."""

    async def body(db):
        req = _request()
        first = await inventory.save_inventory(
            req, _inventory(client_ref="local-5-1", date="2026-12-29"), db)
        await inventory.save_inventory(
            req, _inventory(client_ref="local-5-2", date="2026-12-30"), db)
        doc_id = str(first["doc_id"])

        with pytest.raises(Exception) as exc:
            await inventory.save_inventory(
                req, _inventory(doc_id=doc_id, date="2026-12-30"), db)
        assert getattr(exc.value, "status_code", None) == 409

        stored = await db.get(models.InventoryRecord, int(doc_id))
        assert stored.date == "2026-12-29", "الرفض ما يغيّرش تاريخ الجرد"

    _run(tmp_path, "inventory_date_conflict", body)


# ============================================================
# ٤) المبيعات (الكوميرشال)
# ============================================================


def test_sales_edit_never_rewrites_serial(tmp_path):
    async def body(db):
        first = await commercial.save_kind(
            "sales", _JsonRequest(_sale("s1", serial=0)), db)
        official = first["serial"]
        assert official > 0

        await commercial.save_kind(
            "sales", _JsonRequest(_sale("s2", serial=0)), db)

        updated = await commercial.save_kind(
            "sales",
            _JsonRequest(_sale("s1", serial=official + 1,
                               base=first["updated_at"])), db)
        assert updated["serial"] == official

        stored = await db.get(models.SaleRecord, "s1")
        assert stored.serial == official
        assert stored.total == 200.0

    _run(tmp_path, "sales_serial", body)


# ============================================================
# ٥) اليوميات
# ============================================================


def test_journal_edit_keeps_serial_when_client_sends_zero(tmp_path):
    async def body(db):
        req = _request()
        first = await transactions.save_transaction(req, _journal(serial=0), db)
        official = first["serial"]
        assert official > 0

        # قيد تاني بياخد الرقم اللي بعده
        await transactions.save_transaction(
            req, _journal(serial=0, link_id="L2"), db)

        # تعديل القيد الأول والعميل بيبعت 0 (زي حالة الـprovisional)
        updated = await transactions.save_transaction(
            req, _journal(serial=0, amount=750.0), db)
        assert updated["serial"] == official, "التعديل ما يعيدش ترقيم الإذن"

        stored = await db.scalar(select(models.Transaction).where(
            models.Transaction.link_id == "L1"))
        assert stored.serial == official
        assert stored.amount == 750.0

    _run(tmp_path, "journal_serial", body, with_unique_index=False)
