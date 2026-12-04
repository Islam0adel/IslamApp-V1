"""الكود التلقائي المتكرر: إعادة ترقيم للفئات الآمنة، ورفض واضح للفروع/المخازن.

كل الحالات بتتنفذ على قاعدة SQLite حقيقية (نفس نمط باقي الاختبارات) مع
تعطيل طبقة الصلاحيات فقط، لأن الاختبار عن منطق التصادم مش عن الصلاحيات.
"""
import asyncio
from types import SimpleNamespace

import pytest
from fastapi import HTTPException
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine

from app.core import models, schemas
from app.routes import coding, employees

PROFILE = {"role": "admin", "company_code": "C1", "uid": "fixture"}


def _request():
    return SimpleNamespace(state=SimpleNamespace(auth_user=dict(PROFILE)))


async def _with_db(tmp_path, body):
    engine = create_async_engine("sqlite+aiosqlite:///" + str(tmp_path / "codes.db"))
    factory = async_sessionmaker(engine, expire_on_commit=False)
    try:
        async with engine.begin() as connection:
            await connection.run_sync(models.Base.metadata.create_all)
        async with factory() as db:
            return await body(db)
    finally:
        await engine.dispose()


async def _noop(*args, **kwargs):
    return None


def _coding_patch(monkeypatch):
    monkeypatch.setattr(coding, "require_section_permission", lambda *a, **k: dict(PROFILE))
    monkeypatch.setattr(coding.manager, "broadcast", _noop)


def _seed(db, category, code, name="موجود"):
    db.add(models.CodingRecord(company_code="C1", category=category, code=code, name=name))
    return db.commit()


def test_safe_category_duplicate_is_renumbered(tmp_path, monkeypatch):
    """الخزائن: كود 3 موجود → الجديد ياخد 4 والسجل القديم ما يتلمسش."""
    _coding_patch(monkeypatch)

    async def body(db):
        await _seed(db, "safes", "3", name="خزنة قديمة")
        data = schemas.CodingModel(
            company_code="C1", category="safes", code="3",
            name="خزنة جديدة", provisional_code=True,
        )
        result = await coding.save_code(data, _request(), db)
        assert result["code"] == "4", result
        rows = (await db.execute(
            select(models.CodingRecord).where(models.CodingRecord.category == "safes")
            .order_by(models.CodingRecord.code)
        )).scalars().all()
        assert [(r.code, r.name) for r in rows] == [("3", "خزنة قديمة"), ("4", "خزنة جديدة")]

    asyncio.run(_with_db(tmp_path, body))


def test_branch_duplicate_is_rejected_not_overwritten(tmp_path, monkeypatch):
    """الفروع: كود متكرر → 409 ورسالة واضحة، والسجل القديم ما يتغيّرش."""
    _coding_patch(monkeypatch)

    async def body(db):
        await _seed(db, "branches", "2", name="فرع القاهرة")
        data = schemas.CodingModel(
            company_code="C1", category="branches", code="2",
            name="فرع تاني", provisional_code=True,
        )
        with pytest.raises(HTTPException) as err:
            await coding.save_code(data, _request(), db)
        assert err.value.status_code == 409
        assert "مستخدم بالفعل" in err.value.detail
        rows = (await db.execute(select(models.CodingRecord))).scalars().all()
        assert [(r.code, r.name) for r in rows] == [("2", "فرع القاهرة")]

    asyncio.run(_with_db(tmp_path, body))


def test_customer_duplicate_is_renumbered(tmp_path, monkeypatch):
    """العملاء: إعادة ترقيم (المراجع المعلقة بتتعالج في الفرونت)."""
    _coding_patch(monkeypatch)

    async def body(db):
        await _seed(db, "customers", "7", name="عميل أ")
        data = schemas.CodingModel(
            company_code="C1", category="customers", code="7",
            name="عميل ب", provisional_code=True,
        )
        result = await coding.save_code(data, _request(), db)
        assert result["code"] == "8"
        assert await db.scalar(select(func.count()).select_from(models.CodingRecord)) == 2

    asyncio.run(_with_db(tmp_path, body))


def test_old_client_without_flag_keeps_previous_behaviour(tmp_path, monkeypatch):
    """عميل قديم ما بيبعتش provisional_code: التعديل بنفس الكود يفضل update زي اليوم."""
    _coding_patch(monkeypatch)

    async def body(db):
        await _seed(db, "branches", "2", name="فرع القاهرة")
        data = schemas.CodingModel(
            company_code="C1", category="branches", code="2", name="فرع القاهرة (معدّل)",
        )
        result = await coding.save_code(data, _request(), db)
        assert result["action"] == "update"
        row = await db.scalar(select(models.CodingRecord))
        assert row.name == "فرع القاهرة (معدّل)"

    asyncio.run(_with_db(tmp_path, body))


def test_employee_duplicate_code_is_rejected(tmp_path, monkeypatch):
    """الموظفين: كود متكرر → 409 بدل استبدال الموظف القديم."""
    monkeypatch.setattr(employees, "require_section_permission", lambda *a, **k: dict(PROFILE))
    monkeypatch.setattr(employees.manager, "broadcast", _noop)
    monkeypatch.setattr(employees.manager, "notify_hr_link_changed", _noop)

    async def body(db):
        db.add(models.Employee(company_code="C1", code="5", name="موظف قديم", salary=10.0))
        await db.commit()
        data = schemas.EmployeeModel(
            company_code="C1", code="5", name="موظف جديد",
            salary=10.0, provisional_code=True,
        )
        with pytest.raises(HTTPException) as err:
            await employees.save_employee(data, _request(), db)
        assert err.value.status_code == 409
        row = await db.scalar(select(models.Employee))
        assert row.name == "موظف قديم"

    asyncio.run(_with_db(tmp_path, body))


def test_employee_empty_code_generates_next_under_lock(tmp_path, monkeypatch):
    """موظف بكود فاضي: السيرفر يولّد max+1 (مع القفل الجديد)."""
    monkeypatch.setattr(employees, "require_section_permission", lambda *a, **k: dict(PROFILE))
    monkeypatch.setattr(employees.manager, "broadcast", _noop)
    monkeypatch.setattr(employees.manager, "notify_hr_link_changed", _noop)

    async def body(db):
        db.add(models.Employee(company_code="C1", code="4", name="موظف ٤", salary=10.0))
        await db.commit()
        data = schemas.EmployeeModel(company_code="C1", code="", name="موظف ٥", salary=10.0)
        result = await employees.save_employee(data, _request(), db)
        assert result["status"] == "success"
        codes = sorted(r.code for r in (await db.execute(select(models.Employee))).scalars().all())
        assert codes == ["4", "5"]

    asyncio.run(_with_db(tmp_path, body))
