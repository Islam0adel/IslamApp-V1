"""إعادة رفع نفس العملية بعد ضياع الرد لا تُنشئ سجلًا مكررًا.

السيناريو: الطلب وصل الخادم وحُفظ، وضاع الرد في الشبكة، فالطابور أعاد الرفع.
العميل بيبعت مرجع العملية المحلي في client_ref بدل doc_id، والخادم بيطابق
عليه بدل ما ينشئ سجل جديد. الاختبارات دي بتشتغل على SQLite معزولة ببيانات وهمية.
"""
import asyncio
from types import SimpleNamespace

import pytest
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine

from app.core import models, schemas
from app.core.database import Base
from app.routes import inventory, supplier, supplier_settlement

LOCAL_REF = "local-1796753670345000-1"
OTHER_REF = "local-1796848933196000-1"


def _profile():
    return {
        "uid": "u1",
        "role": "admin",
        "company_code": "C1",
        "allowed_branches": ["B1"],
        "permissions": {
            "حسابات الموردين": {"اضافة": True, "تعديل": True},
            "حركة الجرد": {"اضافة": True, "تعديل": True},
            "تسويات الموردين": {"إضافة": True, "تعديل": True},
            "التكويد": {"عرض سعر الجملة": True, "اضافة صنف": True},
        },
    }


def _request():
    return SimpleNamespace(state=SimpleNamespace(auth_user=_profile()))


def purchase_payload(client_ref, date="2026-12-08"):
    return schemas.SupplierTransactionModel(
        company_code="C1",
        branch_code="B1",
        store_code="S1",
        serial=0,
        date=date,
        supplier_name="ايهاب نور الدين",
        payment_method="نقدي",
        treasury="A",
        is_add_to_store=True,
        employee="مستخدم تجربة",
        items=[
            schemas.SupplierItemModel(
                code="I1",
                name="صنف تجربة",
                quantity=2,
                price=18310,
                type="وارد",
                discountRate=0,
                discountAmount=0,
                total=36620,
            )
        ],
        total_amount=36620,
        paid_amount=0,
        client_ref=client_ref,
    )


def inventory_payload(client_ref, date="2026-12-08"):
    return schemas.InventoryModel(
        company_code="C1",
        branch_code="B1",
        store_code="S1",
        date=date,
        inventory_type="جرد",
        items=[
            schemas.InventoryItemModel(
                code="I1",
                name="صنف تجربة",
                quantity=5,
                wholesalePrice=10,
                retailPrice=15,
                wholesaleValue=50,
                retailValue=75,
            )
        ],
        total_wholesale=50,
        total_retail=75,
        serial=0,
        client_ref=client_ref,
    )


def settlement_payload(client_ref, date="2026-12-08"):
    return schemas.SupplierSettlementModel(
        company_code="C1",
        branch_code="B1",
        serial=0,
        date=date,
        supplier_name="ايهاب نور الدين",
        payment_method="نقدي",
        treasury="A",
        amount=1000,
        statement="تسوية تجربة",
        client_ref=client_ref,
    )


async def _count(db, model):
    return await db.scalar(select(func.count()).select_from(model))


def _run(scenario):
    async def main():
        engine = create_async_engine("sqlite+aiosqlite:///" + str(scenario["tmp"]))
        factory = async_sessionmaker(engine, expire_on_commit=False)
        async with engine.begin() as conn:
            await conn.run_sync(Base.metadata.create_all)
        try:
            async with factory() as db:
                await scenario["body"](db)
        finally:
            await engine.dispose()

    asyncio.run(main())


@pytest.mark.parametrize(
    "kind,section,save,model,payload,count_key",
    [
        ("purchases", "purchases", supplier.save_supplier_transaction,
         models.SupplierRecord, purchase_payload, "doc_id"),
        ("inventory", "inventory", inventory.save_inventory,
         models.InventoryRecord, inventory_payload, "doc_id"),
        ("settlements", "settlements", supplier_settlement.save_settlement,
         models.SupplierSettlementRecord, settlement_payload, "doc_id"),
    ],
)
def test_lost_response_retry_does_not_duplicate(kind, section, save, model, payload, count_key, tmp_path, monkeypatch):
    broadcasts = []

    async def broadcast(*args, **kwargs):
        broadcasts.append(args)

    monkeypatch.setattr(supplier.manager, "broadcast", broadcast)
    monkeypatch.setattr(inventory.manager, "broadcast", broadcast)
    monkeypatch.setattr(supplier_settlement.manager, "broadcast", broadcast)

    async def body(db):
        request = _request()
        first = await save(request, payload(LOCAL_REF), db)
        assert await _count(db, model) == 1, "الحفظ الأول لازم ينشئ سجل واحد"
        first_id = first.get("doc_id") or first.get("id")
        assert str(first_id) not in ("", "None")

        # نفس الطلب تاني (الرد كان ضاع): نفس السجل، بلا نسخة جديدة
        second = await save(request, payload(LOCAL_REF), db)
        assert await _count(db, model) == 1, "إعادة الرفع ما تعملش سجل مكرر"
        second_id = second.get("doc_id") or second.get("id")
        assert str(second_id) == str(first_id), "الرد التاني لازم يشاور على نفس السجل"

        row = await db.scalar(select(model))
        assert row.serial and row.serial > 0, "الرقم الرسمي ما يتمسحش برقم 0 من إعادة الرفع"

        # عملية تانية بمرجع مختلف = سجل تاني مشروع
        third = await save(request, payload(OTHER_REF, "2026-12-09"), db)
        assert await _count(db, model) == 2, "العملية المختلفة لازم تنشئ سجلها"
        assert str(third.get("doc_id") or third.get("id")) != str(first_id)

    scenario = {"tmp": tmp_path / (kind + ".db"), "body": body}
    _run(scenario)


def test_settlement_retry_does_not_duplicate_daily_transaction(tmp_path, monkeypatch):
    """التسوية اللي بتضيف حركة يومية: إعادة الرفع ما تعملش حركة تانية."""
    broadcasts = []

    async def broadcast(*args, **kwargs):
        broadcasts.append(args)

    monkeypatch.setattr(supplier_settlement.manager, "broadcast", broadcast)

    async def body(db):
        request = _request()
        data = settlement_payload(LOCAL_REF)
        data.add_to_daily = True
        await supplier_settlement.save_settlement(request, data, db)
        first = await db.scalar(select(func.count()).select_from(models.SupplierSettlementRecord))
        tx_first = await db.scalar(select(func.count()).select_from(models.Transaction))
        assert first == 1 and tx_first == 1

        retry = settlement_payload(LOCAL_REF)
        retry.add_to_daily = True
        await supplier_settlement.save_settlement(request, retry, db)
        second = await db.scalar(select(func.count()).select_from(models.SupplierSettlementRecord))
        tx_second = await db.scalar(select(func.count()).select_from(models.Transaction))
        assert second == 1, "مافيش تسوية مكررة"
        assert tx_second == 1, "مافيش حركة يومية مكررة"

    scenario = {"tmp": tmp_path / "settlement-daily.db", "body": body}
    _run(scenario)
