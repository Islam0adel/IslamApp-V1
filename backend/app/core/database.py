# backend/app/core/database.py
import os
from dotenv import load_dotenv
from pathlib import Path
from sqlalchemy.ext.asyncio import create_async_engine, AsyncSession, async_sessionmaker
from sqlalchemy.orm import declarative_base
from sqlalchemy.pool import AsyncAdaptedQueuePool
from sqlalchemy import text
from app.core.pool_health import install_asyncpg_pool_health_check

# إعداد الاتصال بقاعدة البيانات: مسار .env ورابط الاتصال وإنشاء الـengine
BASE_DIR = Path(__file__).resolve().parent.parent.parent
ENV_PATH = Path(r"D:\IslamApp-V1\.env")
load_dotenv(dotenv_path=ENV_PATH)

DATABASE_URL = os.getenv("DATABASE_URL")
if not DATABASE_URL:
    raise ValueError("❌ DATABASE_URL environment variable is not set!")

# ✅ تنظيف الرابط من المعاملات الإضافية
clean_url = DATABASE_URL.split('?')[0]

# ✅ تحويل البروتوكول إلى asyncpg إذا لزم الأمر
if clean_url.startswith("postgresql://"):
    clean_url = clean_url.replace("postgresql://", "postgresql+asyncpg://", 1)

# print(f"🔗 Original URL: {DATABASE_URL[:80]}...")
# print(f"🔗 Clean URL: {clean_url[:80]}...")

engine = create_async_engine(
    clean_url,
    echo=False,
    future=True,
    # Equivalent checkout liveness, one simple-query round trip instead of
    # asyncpg dialect pre-ping's transaction + query + rollback round trips.
    pool_pre_ping=False,
    pool_recycle=300,
    poolclass=AsyncAdaptedQueuePool,
    pool_size=5,
    max_overflow=10,
    connect_args={
        "ssl": True,
        "server_settings": {"application_name": "myapp"}
    }
)

install_asyncpg_pool_health_check(engine)

AsyncSessionLocal = async_sessionmaker(
    engine,
    class_=AsyncSession,
    expire_on_commit=False,
    autocommit=False,
    autoflush=False,
)

Base = declarative_base()


# يفتح جلسة قاعدة بيانات لكل طلب ويقفلها بعده
async def get_db():
    async with AsyncSessionLocal() as session:
        try:
            yield session
        finally:
            await session.close()


# ينشئ الجداول ويضيف الأعمدة الناقصة عند بدء التشغيل
async def create_tables():
    async with engine.begin() as conn:
        await conn.run_sync(Base.metadata.create_all)
        # Preserve existing companies as legacy. The create-company route
        # explicitly marks new rows for review; migration grants nothing.
        await conn.execute(text("ALTER TABLE companies ADD COLUMN IF NOT EXISTS requires_permission_review BOOLEAN NOT NULL DEFAULT FALSE"))
        await conn.execute(text("ALTER TABLE company_permission_policies ADD COLUMN IF NOT EXISTS draft_base_active_revision INTEGER NULL"))
        # Additive compatibility for installations where the commercial tables
        # were created by an earlier local build.
        await conn.execute(text("ALTER TABLE sale_returns ADD COLUMN IF NOT EXISTS credit_amount FLOAT NOT NULL DEFAULT 0.0"))
        await conn.execute(text("ALTER TABLE sale_returns ADD COLUMN IF NOT EXISTS refund_amount FLOAT NOT NULL DEFAULT 0.0"))
        await conn.execute(text("ALTER TABLE sale_returns ADD COLUMN IF NOT EXISTS settlement_mode VARCHAR(30) NOT NULL DEFAULT 'credit_first'"))
        await conn.execute(text("ALTER TABLE coding_records ADD COLUMN IF NOT EXISTS branch_code VARCHAR(50) NULL"))
        # أسعار الأنواع الإضافية (تكويد التسعير): عمود JSON اختياري.
        # سعر البيع والجملة يفضلوا أعمدة حقيقية.
        await conn.execute(text(
            "ALTER TABLE items ADD COLUMN IF NOT EXISTS prices_json JSON NULL"))
        # الوحدة الافتراضية للشركة (قطعة/كيلو): عمود إضافي عند الإقلاع،
        # والصفوف القائمة تاخد «قطعة» فمحدش بيشوف فرق.
        await conn.execute(text(
            "ALTER TABLE company_code_defaults ADD COLUMN IF NOT EXISTS "
            "default_unit VARCHAR(10) NOT NULL DEFAULT 'قطعة'"))
        # عمود قبل الكود: يُضاف عند إقلاع النسخة الجديدة قبل خدمة
        # أي طلب، والصفوف التاريخية تُقرأ "صريحة" (FALSE) بما فيها
        # الأصفار القديمة — لا تعبئة رجعية ولا تخمين.
        await conn.execute(text("ALTER TABLE coding_records ADD COLUMN IF NOT EXISTS cost_pending BOOLEAN NOT NULL DEFAULT FALSE"))
        await conn.execute(text("ALTER TABLE transactions ADD COLUMN IF NOT EXISTS link_id VARCHAR(100) NULL"))
        await conn.execute(text("ALTER TABLE transactions ADD COLUMN IF NOT EXISTS supplier_name VARCHAR(255) NULL"))
        await conn.execute(text("ALTER TABLE supplier_settlements ADD COLUMN IF NOT EXISTS link_id VARCHAR(100) NULL"))
        # مرجع العملية من العميل: لو ضاع رد الحفظ وأُعيد رفع نفس العملية
        # يُطابق السجل بدل إنشاء نسخة ثانية (فريد لكل شركة).
        # سويتش «تحديث التكويد» على إذن الجرد: عمود جديد يُضاف عند
        # الإقلاع (نفس نمط بقية الأعمدة المضافة).
        await conn.execute(text(
            "ALTER TABLE inventory_records ADD COLUMN IF NOT EXISTS "
            "is_add_to_coding BOOLEAN NOT NULL DEFAULT FALSE"))
        for _t in ("supplier_records", "inventory_records", "supplier_settlements"):
            await conn.execute(text(
                f"ALTER TABLE {_t} ADD COLUMN IF NOT EXISTS client_ref VARCHAR(120) NULL"
            ))
            await conn.execute(text(
                f"CREATE UNIQUE INDEX IF NOT EXISTS idx_{_t}_client_ref "
                f"ON {_t} (company_code, client_ref) WHERE client_ref IS NOT NULL"
            ))
        # تسويات الموارد البشرية: نفس المرجع لمنع تسوية مكررة على المرتب.
        await conn.execute(text(
            "ALTER TABLE hr_adjustments ADD COLUMN IF NOT EXISTS client_ref VARCHAR(120) NULL"
        ))
        await conn.execute(text(
            "CREATE UNIQUE INDEX IF NOT EXISTS idx_hr_adjustments_client_ref "
            "ON hr_adjustments (company_code, client_ref) WHERE client_ref IS NOT NULL"
        ))
        # تاريخ سريان الإجازة الأسبوعية (منع الأثر الرجعي على شهور سابقة)
        await conn.execute(text(
            "ALTER TABLE hr_employee_settings ADD COLUMN IF NOT EXISTS weekly_vacation_from DATE NULL"
        ))
        await conn.execute(text(
            "ALTER TABLE hr_employee_settings ADD COLUMN IF NOT EXISTS "
            "work_hours INTEGER NOT NULL DEFAULT 9"
        ))
        # جدول الأصناف المستقل: عمود الفيد المرحلي (tx) ثم نسخ أصناف التكويد.
        # النسخ مش النقل (صفوف التكويد تفضل كما هي)، وآمن لو اتعاد:
        # أي كود موجود في items بيتخطى، فمفيش تكرار ولا دهس لتعديل أحدث.
        from app.core import items_migration
        await items_migration.ensure_items_tx(conn)
        _copied_items = await items_migration.migrate_items_from_coding(conn)
        _renamed_units = await items_migration.migrate_unit_rename(conn)
        if _renamed_units:
            print(
                f"✅ تسمية الوحدة: حُوّل {_renamed_units} صنفًا "
                "من «وزن» إلى «كيلو»"
            )
        if _copied_items:
            print(
                f"✅ ترحيل الأصناف: نُسخ {_copied_items} صنفًا "
                "من التكويد إلى جدول الأصناف"
            )
        print("✅ تم إنشاء الجداول في قاعدة البيانات بنجاح (أو تأكيد وجودها)")

    # ترحيل صلاحيات الأسعار (لكل صفحة مفاتيحها) — بعد إنشاء الجداول،
    # وآمن لو اتعاد: بيكتب بس اللي بيتغير.
    try:
        from app.core import price_permissions_migration as ppm
        from app.core.firebase_setup import db as _firestore
        async with AsyncSessionLocal() as _session:
            await ppm.run_price_permissions_migration(_session, _firestore)
    except Exception as _exc:  # noqa: BLE001 - الترحيل ما يوقفش الباك إند
        print(f"⚠️ ترحيل صلاحيات الأسعار لم يكتمل: {_exc}")
