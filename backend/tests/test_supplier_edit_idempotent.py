"""إعادة رفع نفس تعديل إذن المشتريات لا تُطبَّق مرتين.

قرار إسلام ٢٠٢٦-١٢-٣٠: لما العميل يبعت نفس الحمولة تاني (رد ضاع أو مهلة)،
السيرفر يرد نجاح بالرقم الحالي بدون كتابة جديدة وبدون إشعارات جديدة،
وأي تعديل حقيقي بعدها يكمل مساره العادي.
"""
import pytest
from sqlalchemy import func, select

from app.core import models
from app.routes import supplier

from tests.test_serial_immutable_on_edit import (  # noqa: F401
    _purchase,
    _request,
    _run,
    _quiet_broadcasts,
)


def _notification_count(db):
    return db.scalar(select(func.count()).select_from(models.Notification))


def test_same_payload_twice_writes_and_notifies_once(tmp_path):
    async def body(db):
        req = _request()
        first = await supplier.save_supplier_transaction(
            req, _purchase(client_ref="local-9-1"), db)
        doc_id = str(first["doc_id"])
        official = first["serial"]
        assert official > 0

        stored = await db.get(models.SupplierRecord, int(doc_id))
        first_updated_at = stored.updated_at
        before_notifications = await _notification_count(db)

        # نفس الحمولة بالحرف — ده اللي بيحصل لما الرد يضيع ويتعاد الرفع
        again = await supplier.save_supplier_transaction(
            req, _purchase(doc_id=doc_id, serial=official), db)

        assert again["action"] == "unchanged"
        assert again["serial"] == official
        assert again["doc_id"] == doc_id

        stored_after = await db.get(models.SupplierRecord, int(doc_id))
        assert stored_after.updated_at == first_updated_at, (
            "إعادة نفس الحمولة ما لازمش تكتب على السجل")
        count = await db.scalar(
            select(func.count()).select_from(models.SupplierRecord))
        assert count == 1, "مافيش سجل جديد"
        assert await _notification_count(db) == before_notifications, (
            "مافيش إشعار جديد لنفس العملية")

    _run(tmp_path, "supplier_idem_same", body)


def test_real_edit_after_duplicate_still_applies(tmp_path):
    async def body(db):
        req = _request()
        first = await supplier.save_supplier_transaction(
            req, _purchase(client_ref="local-9-2"), db)
        doc_id = str(first["doc_id"])
        official = first["serial"]

        duplicate = await supplier.save_supplier_transaction(
            req, _purchase(doc_id=doc_id, serial=official), db)
        assert duplicate["action"] == "unchanged"

        # تعديل حقيقي: السعر اتغيّر → لازم يتطبق
        edited = await supplier.save_supplier_transaction(
            req, _purchase(doc_id=doc_id, serial=official, price=150.0), db)

        assert edited["action"] != "unchanged"
        assert edited["serial"] == official, "التعديل ما يغيّرش رقم الإذن"
        stored = await db.get(models.SupplierRecord, int(doc_id))
        assert stored.total_amount == 300.0, "التعديل الحقيقي لازم يتطبق"

    _run(tmp_path, "supplier_idem_real", body)


def test_duplicate_after_edit_is_ignored_again(tmp_path):
    async def body(db):
        req = _request()
        first = await supplier.save_supplier_transaction(
            req, _purchase(client_ref="local-9-3"), db)
        doc_id = str(first["doc_id"])
        official = first["serial"]

        await supplier.save_supplier_transaction(
            req, _purchase(doc_id=doc_id, serial=official, price=150.0), db)
        stored = await db.get(models.SupplierRecord, int(doc_id))
        after_edit = stored.updated_at

        # نفس التعديل بيتعاد رفعه (رد ضاع) → يتجاهل
        repeat = await supplier.save_supplier_transaction(
            req, _purchase(doc_id=doc_id, serial=official, price=150.0), db)
        assert repeat["action"] == "unchanged"
        stored_again = await db.get(models.SupplierRecord, int(doc_id))
        assert stored_again.updated_at == after_edit
        assert stored_again.total_amount == 300.0

    _run(tmp_path, "supplier_idem_repeat", body)
