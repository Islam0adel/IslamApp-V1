# backend/app/core/coding_changes_v2.py
"""EXPERIMENT (isolated copy only): commit-safe change feed for coding_records.

Cursor "tx:id" like transactions. Company-wide across categories (the client splits by the
`category` field). Reads are not branch-filtered anywhere in /coding (branch checks are on writes
only), so a record cannot leave a reader's visibility by a branch change: it just comes back updated.
Requires migration 002 (coding_records.tx). Cost fields are projected by the caller's cost right at
serve time, and that right is part of the scope fingerprint.

الأصناف بقت في جدول مستقل (items) وبتوصل في نفس الفيد ده، عشان العميل
يفضل بيقرأ فيدًا واحدًا للكتالوج. أرقام صفوف الأصناف بتزحزح بمسافة ثابتة
(ITEMS_ID_OFFSET) فمفيش تصادم بين id صنف وid تكويد في المؤشر الواحد.
لو عمود tx على جدول الأصناف مش جاهز (قاعدة غير PostgreSQL أو ترحيل ناقص)
الفيد بيرجع لصفوف التكويد وحدها بدل ما يفشل.
"""
from sqlalchemy import text, select
from app.core.changes_v2 import parse_cursor, MAX_ID, bootstrap_cursor  # same cursor rules
from app.core.models import CodingRecord, Item
from app.core import items_migration
from app.core.items_store import ITEM_CATEGORY

# إزاحة أرقام صفوف الأصناف داخل الفيد المشترك
ITEMS_ID_OFFSET = 1_000_000_000

# استعلام SQL اللي بيجيب تغييرات الكودنج بعد المؤشر
SQL = text("""
with w as (select pg_snapshot_xmin(pg_current_snapshot()) wm, pg_snapshot_xmax(pg_current_snapshot()) xm)
select t.id, t.tx::text as tx, w.wm::text as wm, w.xm::text as xm
from w left join lateral (
  select x.id, x.tx from coding_records x
  where x.company_code = :company
    and x.category <> :items_category
    and (x.tx, x.id) > (CAST(CAST(:ctx AS text) AS xid8), :cid) and x.tx < w.wm
  order by x.tx, x.id limit :lim) t on true
""")

# نفس المؤشر لكن على جدولَي التكويد والأصناف معًا
SQL_WITH_ITEMS = text("""
with w as (select pg_snapshot_xmin(pg_current_snapshot()) wm, pg_snapshot_xmax(pg_current_snapshot()) xm)
select t.id, t.tx::text as tx, w.wm::text as wm, w.xm::text as xm
from w left join lateral (
  select x.id, x.tx from (
    select c.id, c.tx from coding_records c
    where c.company_code = :company and c.category <> :items_category
    union all
    select i.id + :offset as id, i.tx from items i where i.company_code = :company
  ) x
  where (x.tx, x.id) > (CAST(CAST(:ctx AS text) AS xid8), :cid) and x.tx < w.wm
  order by x.tx, x.id limit :lim) t on true
""")


# هل السجل يستحق الخروج في الفيد؟ صفوف الأصناف القديمة (اللي اترحلت
# لجدول items) لأ — حماية إضافية فوق شرط SQL، عشان أي صف قديم يوصل
# بالغلط ما يوصلش للجهاز أبدًا.
def feed_visible(doc) -> bool:
    return getattr(doc, "category", None) != ITEM_CATEGORY


# يجيب تغييرات بيانات الكودنج بعد المؤشر للشركة
async def fetch(db, company, cursor, limit, serialize, serialize_item=None):
    ctx, cid = parse_cursor(cursor)
    with_items = serialize_item is not None and items_migration.ITEMS_TX_READY
    # صفوف الأصناف القديمة في coding_records مالهاش لازمة في الفيد:
    # الأصناف بقت تتخدم من جدول items وحدها. استثناؤها هنا يمنع أي صف
    # قديم (أو صف قديم اتحرك بالغلط) من الوصول للأجهزة، والصفوف نفسها
    # تفضل محفوظة في مكانها للرجوع للخلف.
    params = {"company": company, "ctx": str(ctx), "cid": cid,
              "lim": limit + 1, "items_category": ITEM_CATEGORY}
    if with_items:
        params["offset"] = ITEMS_ID_OFFSET
        res = await db.execute(SQL_WITH_ITEMS, params)
    else:
        res = await db.execute(SQL, params)
    rows = res.mappings().all()
    wm, xm = int(rows[0]["wm"]), int(rows[0]["xm"])
    if ctx >= xm:
        return {"invalid": True, "items": [], "next_cursor": cursor, "has_more": False}
    rows = [r for r in rows if r["id"] is not None]
    more = len(rows) > limit
    rows = rows[:limit]
    ids = [r["id"] for r in rows]
    docs = {}
    item_docs = {}
    coding_ids = [i for i in ids if i < ITEMS_ID_OFFSET]
    item_ids = [i - ITEMS_ID_OFFSET for i in ids if i >= ITEMS_ID_OFFSET]
    if coding_ids:
        for d in (await db.execute(select(CodingRecord).where(CodingRecord.id.in_(coding_ids)))).scalars().all():
            if not feed_visible(d):
                continue
            docs[d.id] = d
    if item_ids:
        for d in (await db.execute(select(Item).where(Item.id.in_(item_ids)))).scalars().all():
            # المفتاح برقم الصف في الفيد (مع الإزاحة) عشان يطابق ids
            item_docs[d.id + ITEMS_ID_OFFSET] = d
    out_items = []
    for i in ids:
        if i in docs:
            out_items.append(serialize(docs[i]))
        elif i in item_docs:
            out_items.append(serialize_item(item_docs[i]))
    nxt = f"{int(rows[-1]['tx'])}:{rows[-1]['id']}" if more else f"{wm - 1}:{MAX_ID}"
    return {"invalid": False, "items": out_items, "next_cursor": nxt, "has_more": more}
