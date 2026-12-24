# backend/app/core/items_migration.py
"""ترحيل الأصناف من جدول التكويد إلى جدول الأصناف المستقل.

- نسخ مش نقل: صفوف coding_records ذات القسم items تفضل كما هي في مكانها،
  والبيانات تُنسخ إلى جدول items — فلو حصل أي خلل في الجدول الجديد
  فالنسخة الأصلية موجودة.
- آمن لو اتعاد: أي كود موجود بالفعل في items بيتخطى، فالتشغيل المتكرر
  لا يكرر صفوفًا ولا يدهس تعديلًا أحدث.
- بيتنفذ مع إنشاء الجداول في أول تشغيل للباك إند، قبل خدمة أي طلب.
- عمود الفيد tx (للمزامنة المرحلية) على PostgreSQL فقط؛ على غيرها
  يتخطاه ويشتغل الفيد العادي.
"""
import logging

from sqlalchemy import text

from app.core.items_store import ITEM_CATEGORY, ITEM_UNIT_DEFAULT

# هل عمود الفيد المرحلي (tx) جاهز على جدول الأصناف؟ يتحدد عند التشغيل.
ITEMS_TX_READY = False

# نسخ صفوف الأصناف بنفس الكود والاسم والباركود والأسعار والعلامات.
# NOT EXISTS بدل ON CONFLICT: نفس المعنى ويعمل على PostgreSQL وSQLite.
COPY_SQL = text("""
INSERT INTO items (
    company_code, code, name, barcode, unit,
    wholesale_price, selling_price, half_wholesale_price, offer_price,
    cost_pending, profit_margin, profit_percent,
    price_diff, margin_percent,
    half_wholesale_diff, half_wholesale_pct, offer_diff, offer_pct,
    updated_at, is_deleted
)
SELECT
    c.company_code, c.code, c.name, COALESCE(c.barcode, ''), :unit,
    COALESCE(c.wholesale_price, 0.0), COALESCE(c.selling_price, 0.0),
    NULL, NULL,
    COALESCE(c.cost_pending, FALSE),
    COALESCE(c.profit_margin, 0.0), COALESCE(c.profit_percent, 0.0),
    COALESCE(c.selling_price, 0.0) - COALESCE(c.wholesale_price, 0.0),
    CASE WHEN COALESCE(c.selling_price, 0.0) = 0.0 THEN NULL
         ELSE (COALESCE(c.selling_price, 0.0) - COALESCE(c.wholesale_price, 0.0))
              / COALESCE(c.selling_price, 0.0) * 100.0 END,
    NULL, NULL, NULL, NULL,
    c.updated_at, COALESCE(c.is_deleted, FALSE)
FROM coding_records c
WHERE c.category = :category
  AND NOT EXISTS (
      SELECT 1 FROM items i
      WHERE i.company_code = c.company_code AND i.code = c.code
  )
""")


# يجهّز عمود الفيد المرحلي (tx) والدالة والمشغّل والفهرس على جدول الأصناف
async def ensure_items_tx(conn) -> bool:
    """PostgreSQL only: tx xid8 + trigger + index، بنفس نمط فيد التكويد.
    يعيد True لو صار العمود جاهزًا."""
    global ITEMS_TX_READY
    if conn.dialect.name != "postgresql":
        return ITEMS_TX_READY
    await conn.execute(text(
        "ALTER TABLE items ADD COLUMN IF NOT EXISTS tx xid8 "
        "NOT NULL DEFAULT pg_current_xact_id()"
    ))
    await conn.execute(text(
        "CREATE OR REPLACE FUNCTION items_touch_tx() RETURNS trigger "
        "LANGUAGE plpgsql AS $$ BEGIN NEW.tx := pg_current_xact_id(); RETURN NEW; END $$"
    ))
    await conn.execute(text(
        "CREATE OR REPLACE TRIGGER items_touch_tx BEFORE INSERT OR UPDATE ON items "
        "FOR EACH ROW EXECUTE FUNCTION items_touch_tx()"
    ))
    await conn.execute(text(
        "CREATE INDEX IF NOT EXISTS items_company_tx_id ON items (company_code, tx, id)"
    ))
    ITEMS_TX_READY = True
    return True


# إعادة حساب الأعمدة المشتقة بعد النسخ: أي صف منسوخ يطلع بأرقامه
# الصحيحة مهما كانت حالة الحقول، ومن غير الاعتماد على حفظ لاحق.
RECOMPUTE_SQL = text("""
UPDATE items SET
    price_diff = CASE WHEN selling_price IS NULL OR wholesale_price IS NULL
        THEN NULL ELSE selling_price - wholesale_price END,
    margin_percent = CASE
        WHEN selling_price IS NULL OR wholesale_price IS NULL
             OR selling_price = 0 THEN NULL
        ELSE (selling_price - wholesale_price) / selling_price * 100.0 END,
    half_wholesale_diff = CASE
        WHEN half_wholesale_price IS NULL OR wholesale_price IS NULL
        THEN NULL ELSE half_wholesale_price - wholesale_price END,
    half_wholesale_pct = CASE
        WHEN half_wholesale_price IS NULL OR wholesale_price IS NULL
             OR half_wholesale_price = 0 THEN NULL
        ELSE (half_wholesale_price - wholesale_price)
             / half_wholesale_price * 100.0 END,
    offer_diff = CASE WHEN offer_price IS NULL OR wholesale_price IS NULL
        THEN NULL ELSE offer_price - wholesale_price END,
    offer_pct = CASE
        WHEN offer_price IS NULL OR wholesale_price IS NULL
             OR offer_price = 0 THEN NULL
        ELSE (offer_price - wholesale_price) / offer_price * 100.0 END
""")


# تسمية الوحدة: «وزن» بقت «كيلو». آمن لو اتعاد (شرط WHERE بيمنع أي أثر تاني).
UNIT_RENAME_SQL = text(
    "UPDATE items SET unit = 'كيلو' WHERE unit = 'وزن'"
)


# يحوّل قيم الوحدة القديمة المخزنة ويعيد عدد الصفوف المتغيرة
async def migrate_unit_rename(conn) -> int:
    try:
        result = await conn.execute(UNIT_RENAME_SQL)
        return int(result.rowcount or 0)
    except Exception as exc:  # noqa: BLE001 - الترحيل ما يوقفش الباك إند
        _log.warning("items unit rename failed: %s", exc)
        return 0


# نفس النسخ لصف واحد بالكود: يُستخدم لو النسخ الجماعي فشل، عشان صف
# واحد بايظ ما يوقفش تشغيل الباك إند كله.
COPY_ONE_SQL = text(COPY_SQL.text + "\n  AND c.code = :code\n")

_log = logging.getLogger(__name__)


# يقرأ رقمًا واحدًا من استعلام (أو -1 لو الاستعلام نفسه غير متاح)
async def _scalar(conn, sql: str, params: dict) -> int:
    try:
        return int((await conn.execute(text(sql), params)).scalar() or 0)
    except Exception as exc:  # noqa: BLE001 - الترحيل ما يفشلش عشان عدّاد
        _log.warning("items migration counter failed: %s", exc)
        return -1


# ينسخ صفًا صفًا ويتخطى الصفوف الناقصة بتسجيلها
async def _copy_rows_one_by_one(conn) -> int:
    try:
        rows = (await conn.execute(
            text("SELECT DISTINCT code FROM coding_records "
                 "WHERE category = :category"),
            {"category": ITEM_CATEGORY},
        )).all()
    except Exception as exc:  # noqa: BLE001
        _log.warning("items migration: cannot list source codes: %s", exc)
        return 0
    copied = 0
    skipped = 0
    for row in rows:
        code = str(row[0]) if row and row[0] is not None else ""
        if not code:
            skipped += 1
            _log.warning("items migration: skipped a row with empty code")
            continue
        try:
            async with conn.begin_nested():
                result = await conn.execute(COPY_ONE_SQL, {
                    "unit": ITEM_UNIT_DEFAULT,
                    "category": ITEM_CATEGORY,
                    "code": code,
                })
                copied += int(result.rowcount or 0)
        except Exception as exc:  # noqa: BLE001 - صف بايظ يتخطى ويتسجل
            skipped += 1
            _log.warning(
                "items migration: skipped code %s (%s)", code, exc)
    if skipped:
        print(f"⚠️ ترحيل الأصناف: تخطّى {skipped} صفًا — التفاصيل في اللوج")
    return copied


# ينسخ أصناف التكويد إلى جدول الأصناف ويعيد عدد الصفوف المنسوخة
async def migrate_items_from_coding(conn) -> int:
    """نسخ آمن: فشل النسخ الجماعي يتحول لنسخ صفًا صفًا، وأي فشل لا
    يوقف تشغيل الباك إند — الجدول الجديد يبدأ بما نجح فقط."""
    params = {"unit": ITEM_UNIT_DEFAULT, "category": ITEM_CATEGORY}
    source_total = await _scalar(
        conn,
        "SELECT count(*) FROM coding_records WHERE category = :category",
        {"category": ITEM_CATEGORY},
    )
    copied = 0
    try:
        result = await conn.execute(COPY_SQL, params)
        copied = int(result.rowcount or 0)
    except Exception as exc:  # noqa: BLE001 - الترحيل ما يوقفش الباك إند
        _log.warning(
            "items migration: bulk copy failed (%s) — falling back "
            "to row-by-row", exc)
        print("⚠️ ترحيل الأصناف: النسخ الجماعي فشل، جارٍ النسخ صفًا صفًا")
        try:
            copied = await _copy_rows_one_by_one(conn)
        except Exception as inner:  # noqa: BLE001
            _log.warning("items migration: row-by-row copy failed: %s", inner)
            copied = 0
    try:
        await conn.execute(RECOMPUTE_SQL)
    except Exception as exc:  # noqa: BLE001 - حساب لاحق ما يوقفش الترحيل
        _log.warning("items migration: derived recompute failed: %s", exc)
    target_total = await _scalar(conn, "SELECT count(*) FROM items", {})
    print(
        f"ℹ️ ترحيل الأصناف: صفوف التكويد {source_total} · "
        f"نُسخ الآن {copied} · إجمالي جدول الأصناف {target_total}"
    )
    return copied
