"""Stale-write gates: base version is mandatory on real edits and on deletes."""
import asyncio
import datetime
from contextlib import asynccontextmanager
from types import SimpleNamespace

import pytest
from fastapi import HTTPException
from sqlalchemy.ext.asyncio import create_async_engine, async_sessionmaker

from app.core import models
from app.routes import commercial, transactions


def _profile(**changes):
    profile = {
        'uid': 'owner',
        'company_code': 'C1',
        'role': 'employee',
        'company_policy_active': True,
        'allowed_branches': ['B1'],
        'permissions': {'المبيعات': {'تعديل': True, 'حذف': True}},
    }
    profile.update(changes)
    return SimpleNamespace(state=SimpleNamespace(auth_user=profile))


def _sale_payload(**changes):
    data = {
        'id': 'doc1', 'company_code': 'C1', 'branch_code': 'B1', 'date': '2026-11-22',
        'store_code': 'S1', 'items': [{'code': 'P1', 'quantity': 1, 'price': 10, 'total': 10}],
        'subtotal': 10, 'total': 10, 'paid': 10,
        'payments': [{'method': 'cash', 'treasury': 'A', 'amount': 10}],
    }
    data.update(changes)
    return data


@asynccontextmanager
async def _db(tmp_path, monkeypatch):
    engine = create_async_engine('sqlite+aiosqlite:///' + str(tmp_path / 'gates.db'))
    factory = async_sessionmaker(engine, expire_on_commit=False)
    async with engine.begin() as conn:
        await conn.run_sync(models.Base.metadata.create_all)
    async with factory() as db:
        db.add(models.CodingRecord(company_code='C1', branch_code='B1', category='items',
                                   code='P1', name='Fixture', selling_price=10, cost_pending=False))
        await db.commit()

    async def broadcast(*args):
        return None

    monkeypatch.setattr(commercial.manager, 'broadcast', broadcast)
    monkeypatch.setattr(transactions.manager, 'broadcast', broadcast)
    try:
        yield factory
    finally:
        await engine.dispose()


def _seed_sale(record_id='doc1'):
    async def seed(factory):
        async with factory() as db:
            db.add(models.SaleRecord(id=record_id, company_code='C1', branch_code='B1',
                                     date='2026-11-22', store_code='S1', serial=1,
                                     customer_code='', customer_name='Fixture',
                                     cashier='', seller='', employee='',
                                     items=[], payments=[], discount=0, due=0,
                                     subtotal=10, total=10, paid=10,
                                     updated_at=datetime.datetime(2026, 11, 22, 9, 0, 0)))
            await db.commit()
    return seed


def test_commercial_delete_requires_matching_base(tmp_path, monkeypatch):
    async def run():
        async with _db(tmp_path, monkeypatch) as factory:
            await _seed_sale()(factory)
            # نسخة قديمة → 409
            async with factory() as db:
                with pytest.raises(HTTPException) as failure:
                    await commercial.delete_kind(
                        'sales', 'C1', 'doc1', _profile(), db,
                        commercial.CommercialDeleteIntent(
                            operation_id='op-0123456789abcdef',
                            base_updated_at='2000-01-01T00:00:00'))
                assert failure.value.status_code == 409
            # من غير نسخة → 409
            async with factory() as db:
                with pytest.raises(HTTPException) as failure:
                    await commercial.delete_kind(
                        'sales', 'C1', 'doc1', _profile(), db,
                        commercial.CommercialDeleteIntent(operation_id='op-0123456789abcdef'))
                assert failure.value.status_code == 409
            # النسخة المطابقة → الحذف يمشي
            async with factory() as db:
                result = await commercial.delete_kind(
                    'sales', 'C1', 'doc1', _profile(), db,
                    commercial.CommercialDeleteIntent(
                        operation_id='op-0123456789abcdef',
                        base_updated_at='2026-11-22T09:00:00'))
                assert result['status'] == 'success'
            async with factory() as db:
                record = await db.get(models.SaleRecord, 'doc1')
                assert record.is_deleted is True
    asyncio.run(run())


def test_commercial_delete_without_intent_keeps_legacy_contract(tmp_path, monkeypatch):
    async def run():
        async with _db(tmp_path, monkeypatch) as factory:
            await _seed_sale()(factory)
            async with factory() as db:
                result = await commercial.delete_kind('sales', 'C1', 'doc1', _profile(), db)
                assert result['status'] == 'success'
    asyncio.run(run())


def test_daily_delete_requires_matching_base(tmp_path, monkeypatch):
    async def run():
        async with _db(tmp_path, monkeypatch) as factory:
            async with factory() as db:
                db.add(models.Transaction(company_code='C1', branch_code='B1', serial=1,
                                          date='2026-11-22', category='مبيعات', statement='memo',
                                          treasury='A', amount=10,
                                          updated_at=datetime.datetime(2026, 11, 22, 9, 0, 0)))
                await db.commit()
            profile = SimpleNamespace(state=SimpleNamespace(auth_user={
                'uid': 'owner', 'company_code': 'C1', 'role': 'employee',
                'company_policy_active': True, 'allowed_branches': ['all'],
                'permissions': {'حركة الخزينة': {'الحذف': True}},
            }))
            async with factory() as db:
                with pytest.raises(HTTPException) as failure:
                    await transactions.delete_transaction(
                        profile, 'C1', 'B1', 1, db,
                        transactions.TransactionDeleteIntent(
                            operation_id='op-0123456789abcdef',
                            base_updated_at='2000-01-01T00:00:00'))
                assert failure.value.status_code == 409
            async with factory() as db:
                with pytest.raises(HTTPException) as failure:
                    await transactions.delete_transaction(
                        profile, 'C1', 'B1', 1, db,
                        transactions.TransactionDeleteIntent(operation_id='op-0123456789abcdef'))
                assert failure.value.status_code == 409
    asyncio.run(run())
