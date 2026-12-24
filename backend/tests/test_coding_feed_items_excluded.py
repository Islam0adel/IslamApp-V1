"""صفوف الأصناف القديمة في coding_records ما تطلعش في فيد /coding/changes-v2.

الفلتر مكانين: شرط SQL في الاستعلامين، وحماية بايثون قبل التسلسل.
"""
from types import SimpleNamespace

from app.core import coding_changes_v2 as v2
from app.core.items_store import ITEM_CATEGORY


def test_both_queries_exclude_items_category():
    """شرط الاستثناء موجود في استعلام الفيد العادي وفي استعلام الفيد المشترك."""
    assert v2.SQL.text.count(":items_category") == 1
    assert v2.SQL_WITH_ITEMS.text.count(":items_category") == 1
    assert "category <> :items_category" in v2.SQL.text
    assert "category <> :items_category" in v2.SQL_WITH_ITEMS.text


def test_legacy_item_row_is_not_feed_visible():
    """صف أصناف قديم (نفس قسم items) مرفوض، وأي قسم تاني يمر عادي."""
    assert v2.feed_visible(SimpleNamespace(category=ITEM_CATEGORY)) is False
    assert v2.feed_visible(SimpleNamespace(category="suppliers")) is True
    assert v2.feed_visible(SimpleNamespace(category="customers")) is True
    # سجل بلا قسم (نظريًا) يمر: مش صف أصناف
    assert v2.feed_visible(SimpleNamespace()) is True


class _Res:
    def __init__(self, rows):
        self._rows = rows

    def mappings(self):
        return self

    def scalars(self):
        return self

    def all(self):
        return self._rows


class _FakeDB:
    """جلسة وهمية: استعلام الفيد يرجّع صفوفًا محددة، واستعلامات ORM ترجّع السجلات."""

    def __init__(self, feed_ids, coding_docs, item_docs):
        self.feed_ids = feed_ids
        self.coding_docs = coding_docs
        self.item_docs = item_docs
        self.seen_params = None

    async def execute(self, stmt, params=None):
        if params is not None:
            self.seen_params = params
            return _Res([
                {"id": i, "tx": str(10 + n), "wm": "999999", "xm": "1000000"}
                for n, i in enumerate(self.feed_ids)
            ])
        ids = {d.id for d in (self.coding_docs + self.item_docs)}
        found = [d for d in (self.coding_docs + self.item_docs) if d.id in ids]
        return _Res(found)


def _doc(id_, category):
    return SimpleNamespace(id=id_, category=category, is_deleted=False)


def _run(monkeypatch, feed_ids, coding_docs, item_docs):
    import asyncio
    monkeypatch.setattr(v2.items_migration, "ITEMS_TX_READY", True)
    db = _FakeDB(feed_ids, coding_docs, item_docs)
    out = asyncio.run(v2.fetch(
        db, "C1", "0:0", 50,
        lambda d: {"source": "coding", "category": d.category},
        lambda d: {"source": "items"},
    ))
    return out, db


def test_fetch_drops_legacy_item_row_even_if_sql_returns_it(monkeypatch):
    """لو الاستعلام رجّع صف أصناف قديم بالغلط، التسلسل بيستثنيه."""
    out, db = _run(monkeypatch, [7], [_doc(7, ITEM_CATEGORY)], [])
    assert out["items"] == []
    assert db.seen_params["items_category"] == ITEM_CATEGORY


def test_fetch_still_sends_other_categories(monkeypatch):
    """باقي الأقسام تفضل تطلع من coding_records عادي."""
    out, _ = _run(monkeypatch, [8], [_doc(8, "suppliers")], [])
    assert out["items"] == [{"source": "coding", "category": "suppliers"}]


def test_fetch_still_sends_items_from_items_table(monkeypatch):
    """الأصناف نفسها لسه بتوصل من جدولها (بإزاحة الأرقام)."""
    out, _ = _run(monkeypatch, [v2.ITEMS_ID_OFFSET + 3], [], [_doc(3, ITEM_CATEGORY)])
    assert out["items"] == [{"source": "items"}]
