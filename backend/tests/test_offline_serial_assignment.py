"""Loopback test: server-assigned serials for purchases and inventory.

Real routes + SQLite + fake identity, same pattern as journal_client_server.py.
Proves: serial=0/None gets the next number from the server, concurrent saves
never share a number, and a client-sent positive serial is kept as before.

Run: python3 tests/test_offline_serial_assignment.py
"""
import asyncio
import os
import sys
import tempfile
from pathlib import Path
from contextlib import asynccontextmanager

os.environ.setdefault('DATABASE_URL', 'postgresql+asyncpg://u:p@127.0.0.1/unused')
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import httpx
from fastapi import FastAPI
from sqlalchemy.ext.asyncio import create_async_engine, async_sessionmaker
from app.core import models
from app.core.database import get_db
from app.routes import supplier, inventory

folder = tempfile.TemporaryDirectory(prefix='serial_asgi_')
engine = create_async_engine('sqlite+aiosqlite:///' + folder.name + '/serial.db')
factory = async_sessionmaker(engine, expire_on_commit=False)
profile = {'uid': 'uid-admin', 'role': 'super_admin', 'company_code': 'C1',
           'allowed_branches': [], 'permissions': {}}


async def db_override():
    async with factory() as db:
        yield db


@asynccontextmanager
async def lifespan(app):
    async with engine.begin() as conn:
        await conn.run_sync(models.Base.metadata.create_all)
    yield
    await engine.dispose()


app = FastAPI(lifespan=lifespan)
app.dependency_overrides[get_db] = db_override


@app.middleware('http')
async def fixture_identity(request, call_next):
    request.state.auth_user = profile
    return await call_next(request)


async def discard_broadcast(*args, **kwargs):
    pass


supplier.manager.broadcast = discard_broadcast
inventory.manager.broadcast = discard_broadcast
app.include_router(supplier.router, prefix='/supplier')
app.include_router(inventory.router, prefix='/inventory')


def purchase_payload(serial, date='2026-12-03'):
    return {
        'company_code': 'C1', 'branch_code': 'B1', 'store_code': 'S1',
        'serial': serial, 'date': date, 'supplier_name': 'مورد تجريبي',
        'payment_method': 'نقدي', 'treasury': 'خزينة 1',
        'is_add_to_store': True, 'is_add_to_coding': False,
        'employee': 'موظف', 'total_amount': 100.0, 'paid_amount': 100.0,
        'items': [{'code': 'P1', 'name': 'صنف', 'quantity': 1.0,
                   'price': 100.0, 'type': 'شراء', 'discountRate': 0.0,
                   'discountAmount': 0.0, 'total': 100.0}],
    }


def inventory_payload(serial, date):
    return {
        'company_code': 'C1', 'branch_code': 'B1', 'store_code': 'S1',
        'serial': serial, 'date': date, 'inventory_type': 'general',
        'items': [{'code': 'P1', 'name': 'صنف', 'quantity': 1.0,
                   'wholesalePrice': 50.0, 'retailPrice': 60.0,
                   'wholesaleValue': 50.0, 'retailValue': 60.0}],
        'total_wholesale': 50.0, 'total_retail': 60.0,
    }


async def main():
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url='http://t') as c:
        async with router_lifespan():
            # 1) مشتريات: serial=0 مرتين بالتتابع ← 1 ثم 2
            r1 = await c.post('/supplier/save', json=purchase_payload(0))
            assert r1.status_code == 200, r1.text
            assert r1.json()['serial'] == 1, r1.json()
            r2 = await c.post('/supplier/save', json=purchase_payload(0))
            assert r2.json()['serial'] == 2, r2.json()

            # 2) مشتريات: حفظان متزامنان serial=0 ← رقمان مختلفان
            ra, rb = await asyncio.gather(
                c.post('/supplier/save', json=purchase_payload(0, '2026-12-04')),
                c.post('/supplier/save', json=purchase_payload(0, '2026-12-04')),
            )
            pair = sorted([ra.json()['serial'], rb.json()['serial']])
            assert pair == [3, 4], pair

            # 3) توافق عكسي: serial موجب من العميل يُحترم كما كان
            r5 = await c.post('/supplier/save', json=purchase_payload(9, '2026-12-05'))
            assert r5.json()['serial'] == 9, r5.json()

            # 4) جرد: serial=None ثم 0 لنطاقين مختلفين ← 1 لكل نطاق
            i1 = await c.post('/inventory/save', json=inventory_payload(None, '2026-12-03'))
            assert i1.status_code == 200, i1.text
            assert i1.json()['serial'] == 1, i1.json()
            i2 = await c.post('/inventory/save', json=inventory_payload(0, '2026-12-04'))
            assert i2.json()['serial'] == 1, i2.json()

            # 5) جرد: نفس النطاق (يوم+مخزن) مرة أخرى ← 409 كما هو الحال اليوم
            i3 = await c.post('/inventory/save', json=inventory_payload(0, '2026-12-03'))
            assert i3.status_code == 409, i3.text

    print('ALL SERIAL TESTS PASSED')


from contextlib import asynccontextmanager as _acm


@_acm
async def router_lifespan():
    async with engine.begin() as conn:
        await conn.run_sync(models.Base.metadata.create_all)
    yield


asyncio.run(main())
