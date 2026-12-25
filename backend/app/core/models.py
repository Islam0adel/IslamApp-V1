# backend/app/core/models.py
from sqlalchemy import (
    Column,
    String,
    Integer,
    Float,
    Boolean,
    DateTime,
    Date,
    JSON,
    Text,
    Index,
    text,
    UniqueConstraint,
)
from sqlalchemy.sql import func

from app.core.database import Base


# ==========================================
# 1. جدول الشركات (Companies)
# ==========================================
# جدول الشركات (companies)
class Company(Base):
    __tablename__ = "companies"

    code = Column(
        String(50),
        primary_key=True,
        index=True,
        nullable=False,
    )

    name = Column(
        String(255),
        nullable=False,
    )

    is_active = Column(
        Boolean,
        default=True,
    )

    # Existing installations remain legacy until reviewed. Only the explicit
    # company-creation workflow sets this guard for a new company.
    requires_permission_review = Column(Boolean, nullable=False, default=False,
                                        server_default=text('FALSE'))

    created_at = Column(
        DateTime,
        server_default=func.now(),
    )

    updated_at = Column(
        DateTime,
        server_default=func.now(),
        onupdate=func.now(),
    )


# Stored separately so existing company rows remain on their current policy
# until a reviewed configuration is explicitly activated by the new workflow.
# جدول سياسة صلاحيات الشركة (مسوّدة ومفعّلة)
# إعدادات الكود الافتراضي لكل شركة (تخص الشركة كلها، مش جهاز)
class CompanyCodeDefaults(Base):
    __tablename__ = "company_code_defaults"

    company_code = Column(String(50), primary_key=True, nullable=False)
    prefix = Column(String(20), nullable=False, default="2001")
    item_digits = Column(Integer, nullable=False, default=5)
    weight_digits = Column(Integer, nullable=False, default=5)
    reserved_digits = Column(Integer, nullable=False, default=1)
    decimals = Column(Integer, nullable=False, default=3)
    # الوحدة الافتراضية للأصناف الجديدة: «قطعة» أو «كيلو» (تخص الشركة كلها)
    default_unit = Column(String(10), nullable=False, default="قطعة")
    updated_by = Column(String(255), nullable=True)
    updated_at = Column(DateTime, server_default=func.now(), onupdate=func.now())


# أنواع التسعير لكل شركة (تكويد التسعير): البيع والجملة مقفولين
class PriceType(Base):
    __tablename__ = "price_types"

    id = Column(Integer, primary_key=True, index=True, autoincrement=True)
    company_code = Column(String(50), nullable=False, index=True)
    key = Column(String(40), nullable=False)
    name = Column(String(80), nullable=False)
    sort_order = Column(Integer, nullable=False, default=0)
    is_active = Column(Boolean, nullable=False, default=True,
                       server_default="true")
    is_locked = Column(Boolean, nullable=False, default=False,
                       server_default="false")
    created_at = Column(DateTime, server_default=func.now())
    updated_at = Column(DateTime, server_default=func.now(), onupdate=func.now())

    __table_args__ = (
        UniqueConstraint("company_code", "key", name="uq_price_type_company_key"),
    )


# السعر المعروض افتراضيًا في كل صفحة (اختيار متعدد على مستوى الشركة)
class CompanyPriceDisplay(Base):
    __tablename__ = "company_price_display"

    company_code = Column(String(50), primary_key=True, nullable=False)
    defaults = Column(JSON, nullable=True)
    updated_by = Column(String(255), nullable=True)
    updated_at = Column(DateTime, server_default=func.now(), onupdate=func.now())


class CompanyPermissionPolicy(Base):
    __tablename__ = "company_permission_policies"

    company_code = Column(String(50), primary_key=True, nullable=False)
    revision = Column(Integer, nullable=False, default=0)
    draft = Column(JSON, nullable=True)
    draft_base_active_revision = Column(Integer, nullable=True)
    active = Column(JSON, nullable=True)
    active_revision = Column(Integer, nullable=True)
    reviewed_by_uid = Column(String(128), nullable=True)
    reviewed_at = Column(DateTime, nullable=True)
    updated_at = Column(DateTime, server_default=func.now(), onupdate=func.now())


# ==========================================
# 2. جدول الفروع (Branches)
# ==========================================
# جدول فروع الشركة
class Branch(Base):
    __tablename__ = "branches"

    id = Column(
        Integer,
        primary_key=True,
        index=True,
        autoincrement=True,
    )

    company_code = Column(
        String(50),
        nullable=False,
        index=True,
    )

    code = Column(
        String(50),
        nullable=False,
    )

    name = Column(
        String(255),
        nullable=False,
    )

    created_at = Column(
        DateTime,
        server_default=func.now(),
    )

    updated_at = Column(
        DateTime,
        server_default=func.now(),
        onupdate=func.now(),
    )

    __table_args__ = (
        Index(
            'idx_branches_company_code',
            'company_code',
        ),

        Index(
            'idx_branches_company_code_code',
            'company_code',
            'code',
            unique=True,
        ),
    )


# ==========================================
# 3. جدول التكويدات (Coding Records)
# ==========================================
# جدول سجلات الكودنج (الحسابات والأكواد)
class CodingRecord(Base):
    __tablename__ = "coding_records"

    id = Column(
        Integer,
        primary_key=True,
        index=True,
        autoincrement=True,
    )

    company_code = Column(
        String(50),
        nullable=False,
        index=True,
    )

    category = Column(
        String(50),
        nullable=False,
        index=True,
    )

    # Stores can optionally belong to a branch. Null preserves legacy/global
    # stores created before branch-specific stock movement support.
    branch_code = Column(String(50), nullable=True, index=True)

    code = Column(
        String(50),
        nullable=False,
    )

    name = Column(
        String(255),
        nullable=False,
    )

    type = Column(
        String(50),
        default="وارد",
    )

    barcode = Column(
        String(100),
        default="",
    )

    wholesale_price = Column(
        Float,
        default=0.0,
    )

    # True = السعر "غير محدد": سجَّل الصنفَ من لا يملك حق
    # التكلفة فحُجب عنه حقل السعر، فالصفر المخزن غياب قيمة لا
    # صفراً مصرَّحاً به. يُزال فقط عند حفظ سعر صراحةً من مستخدم
    # يملك الحق (بما فيه صفر صريح مقصود). القيمة الافتراضية
    # false للسجلات القائمة تحفظ دلالة أصفارها التاريخية —
    # لا تخمين بأن كل صفر قديم "غير محدد".
    cost_pending = Column(
        Boolean,
        nullable=False,
        default=False,
        server_default="false",
    )

    selling_price = Column(
        Float,
        default=0.0,
    )

    profit_margin = Column(
        Float,
        default=0.0,
    )

    profit_percent = Column(
        Float,
        default=0.0,
    )

    # وقت آخر تعديل
    updated_at = Column(
        DateTime,
        server_default=func.now(),
        onupdate=func.now(),
    )

    # Soft Delete
    #
    # False = السجل طبيعي ويظهر للمستخدم
    # True  = السجل محذوف ويجب حذفه من Hive
    is_deleted = Column(
        Boolean,
        nullable=False,
        default=False,
        server_default="false",
    )

    __table_args__ = (
        Index(
            'idx_coding_company_category',
            'company_code',
            'category',
        ),

        Index(
            'idx_coding_company_category_code',
            'company_code',
            'category',
            'code',
            unique=True,
        ),

        # تسريع /changes
        Index(
            'idx_coding_changes',
            'company_code',
            'updated_at',
        ),

        # تسريع /list التي تستبعد المحذوف
        Index(
            'idx_coding_active',
            'company_code',
            'category',
            'is_deleted',
        ),
    )


# ==========================================
# 3.5 جدول الأصناف المستقل (Items)
# ==========================================
# الأصناف كانت قسمًا داخل coding_records، وبقيت جدولًا مستقلًا بأسعاره
# الأربعة ووحدة القياس. نفس دلالات التكويد محفوظة: حذف ناعم، توقيت تعديل،
# cost_pending، وفهرس فريد على (الشركة، الكود) يمنع تكرار كود الصنف.
class Item(Base):
    __tablename__ = "items"

    id = Column(
        Integer,
        primary_key=True,
        index=True,
        autoincrement=True,
    )

    company_code = Column(
        String(50),
        nullable=False,
        index=True,
    )

    code = Column(
        String(50),
        nullable=False,
    )

    name = Column(
        String(255),
        nullable=False,
    )

    barcode = Column(
        String(100),
        default="",
    )

    # وحدة القياس: نص حر والقيمة الافتراضية «قطعة»
    unit = Column(
        String(30),
        nullable=False,
        default="قطعة",
        server_default="قطعة",
    )

    wholesale_price = Column(
        Float,
        default=0.0,
    )

    # نص جملة وعرض خاص: يبدأان NULL (غير محدد) لا صفرًا،
    # ولا يدخلان في أي معادلة قائمة.
    half_wholesale_price = Column(
        Float,
        nullable=True,
        default=None,
    )

    offer_price = Column(
        Float,
        nullable=True,
        default=None,
    )

    # أسعار الأنواع الإضافية (تكويد التسعير): {مفتاح النوع: القيمة}
    # سعر البيع والجملة يفضلوا أعمدة حقيقية، والباقي هنا.
    prices_json = Column(
        JSON,
        nullable=True,
        default=None,
    )

    # True = السعر "غير محدد": سجَّل الصنفَ من لا يملك حق
    # التكلفة فحُجب عنه حقل السعر، فالصفر المخزن غياب قيمة لا
    # صفراً مصرَّحاً به. يُزال فقط عند حفظ سعر صراحةً من مستخدم
    # يملك الحق (بما فيه صفر صريح مقصود).
    cost_pending = Column(
        Boolean,
        nullable=False,
        default=False,
        server_default="false",
    )

    selling_price = Column(
        Float,
        default=0.0,
    )

    profit_margin = Column(
        Float,
        default=0.0,
    )

    profit_percent = Column(
        Float,
        default=0.0,
    )

    # الفرق والنسبة: محسوبان ومخزنان، يتحدثان مع أي تغيير في أي سعر.
    # الفرق = سعر البيع − سعر الجملة.
    # النسبة = الفرق ÷ سعر البيع × 100، وNULL لو سعر البيع صفر أو أي سعر غير محدد.
    price_diff = Column(
        Float,
        nullable=True,
        default=None,
    )

    margin_percent = Column(
        Float,
        nullable=True,
        default=None,
    )

    # نفس الحساب لكل سعر من الأسعار الأخرى مقابل سعر الجملة
    half_wholesale_diff = Column(Float, nullable=True, default=None)
    half_wholesale_pct = Column(Float, nullable=True, default=None)
    offer_diff = Column(Float, nullable=True, default=None)
    offer_pct = Column(Float, nullable=True, default=None)

    # وقت آخر تعديل
    updated_at = Column(
        DateTime,
        server_default=func.now(),
        onupdate=func.now(),
    )

    # Soft Delete
    #
    # False = الصنف طبيعي ويظهر للمستخدم
    # True  = الصنف محذوف ويجب حذفه من Hive
    is_deleted = Column(
        Boolean,
        nullable=False,
        default=False,
        server_default="false",
    )

    __table_args__ = (
        # كود الصنف واحد لكل شركة: تكراره معناه رصيد متفرق على صنفين
        Index(
            'idx_items_company_code_unique',
            'company_code',
            'code',
            unique=True,
        ),

        # تسريع /items/changes
        Index(
            'idx_items_changes',
            'company_code',
            'updated_at',
        ),

        # تسريع /items/list التي تستبعد المحذوف
        Index(
            'idx_items_active',
            'company_code',
            'is_deleted',
        ),
    )


# ==========================================
# 4. جدول اليوميات (Transactions)
# ==========================================
# جدول المعاملات اليومية (اليوميات)
class Transaction(Base):
    __tablename__ = "transactions"

    id = Column(
        Integer,
        primary_key=True,
        index=True,
        autoincrement=True,
    )

    company_code = Column(
        String(50),
        nullable=False,
        index=True,
    )

    branch_code = Column(
        String(50),
        nullable=False,
        index=True,
    )

    serial = Column(
        Integer,
        nullable=False,
    )

    treasury = Column(
        String(255),
        nullable=False,
    )

    amount = Column(
        Float,
        nullable=False,
    )

    statement = Column(
        Text,
        default="",
    )

    category = Column(
        String(100),
        default="",
    )

    date = Column(
        String(20),
        nullable=False,
    )

    type = Column(
        String(50),
        default="وارد",
    )

    employee = Column(
        String(255),
        default="غير محدد",
    )

    link_id = Column(String(100), nullable=True)
    supplier_name = Column(String(255), nullable=True)

    # وقت آخر تعديل
    updated_at = Column(
        DateTime,
        server_default=func.now(),
        onupdate=func.now(),
    )

    # Soft Delete
    #
    # السجل لا يتم حذفه من Neon.
    # يتم تغيير هذه القيمة إلى True.
    is_deleted = Column(
        Boolean,
        nullable=False,
        default=False,
        server_default="false",
    )

    __table_args__ = (
        Index(
            'idx_transactions_company_branch_serial',
            'company_code',
            'branch_code',
            'serial',
            unique=True,
        ),

        Index(
            'idx_transactions_company_date',
            'company_code',
            'date',
        ),

        Index(
            'idx_transactions_company_branch',
            'company_code',
            'branch_code',
        ),

        Index(
            'idx_transactions_company_branch_date',
            'company_code',
            'branch_code',
            'date',
        ),

        # مهم جداً للمزامنة التزايدية
        Index(
            'idx_transactions_changes',
            'company_code',
            'updated_at',
        ),

        # مهم لاستعلامات البيانات العادية
        Index(
            'idx_transactions_active',
            'company_code',
            'branch_code',
            'is_deleted',
        ),
    )


# ==========================================
# 5. جدول الجردات (Inventories)
# ==========================================
# جدول سجلات المخزون
class InventoryRecord(Base):
    __tablename__ = "inventory_records"

    id = Column(
        Integer,
        primary_key=True,
        index=True,
        autoincrement=True,
    )

    company_code = Column(
        String(50),
        nullable=False,
        index=True,
    )

    branch_code = Column(
        String(50),
        nullable=False,
        index=True,
    )

    store_code = Column(
        String(50),
        nullable=False,
        index=True,
    )

    date = Column(
        String(20),
        nullable=False,
    )

    inventory_type = Column(
        String(50),
        default="specific",
    )

    items = Column(
        JSON,
        default=list,
    )

    total_wholesale = Column(
        Float,
        default=0.0,
    )

    total_retail = Column(
        Float,
        default=0.0,
    )

    serial = Column(
        Integer,
        nullable=True,
    )

    # سويتش «تحديث التكويد» على الإذن (تحديث/إنشاء صنف بالاسم وسعر الجملة)
    is_add_to_coding = Column(
        Boolean,
        nullable=False,
        default=False,
        server_default="false",
    )

    employee = Column(
        String(255),
        default="غير محدد",
    )

    # وقت آخر تعديل
    updated_at = Column(
        DateTime,
        server_default=func.now(),
        onupdate=func.now(),
    )

    # Soft Delete
    is_deleted = Column(
        Boolean,
        nullable=False,
        default=False,
        server_default="false",
    )

    # مرجع العملية من العميل: يمنع تكرار السجل لو ضاع رد الحفظ وأُعيد رفع نفس العملية
    client_ref = Column(
        String(120),
        nullable=True,
    )

    __table_args__ = (
        # ✅ Partial Unique Index
        # يمنع وجود سجلين نشطين بنفس المفتاح
        # لكن يسمح بوجود سجلات محذوفة متعددة
        Index(
            'idx_inventory_unique_active',
            'company_code',
            'branch_code',
            'store_code',
            'date',
            unique=True,
            postgresql_where=text('is_deleted = FALSE'),
        ),

        Index(
            'idx_inventory_company_serial',
            'company_code',
            'serial',
        ),

        # مهم للمزامنة
        Index(
            'idx_inventory_changes',
            'company_code',
            'updated_at',
        ),

        # مهم للقوائم العادية
        Index(
            'idx_inventory_active',
            'company_code',
            'branch_code',
            'store_code',
            'is_deleted',
        ),
    )


# ==========================================
# 6. جدول حركات الموردين
# ==========================================
# جدول سجلات الموردين
class SupplierRecord(Base):
    __tablename__ = "supplier_records"

    id = Column(
        Integer,
        primary_key=True,
        index=True,
        autoincrement=True,
    )

    company_code = Column(
        String(50),
        nullable=False,
        index=True,
    )

    branch_code = Column(
        String(50),
        nullable=False,
        index=True,
    )

    store_code = Column(
        String(50),
        nullable=False,
        index=True,
    )

    serial = Column(
        Integer,
        nullable=False,
    )

    date = Column(
        String(20),
        nullable=False,
    )

    supplier_name = Column(
        String(255),
        nullable=False,
        index=True,
    )

    payment_method = Column(
        String(100),
        nullable=False,
    )

    treasury = Column(
        String(255),
        nullable=False,
    )

    is_add_to_store = Column(
        Boolean,
        default=False,
    )

    is_add_to_coding = Column(
    Boolean,
    default=False,
)

    employee = Column(
        String(255),
        default="غير محدد",
    )

    items = Column(
        JSON,
        default=list,
    )

    total_amount = Column(
        Float,
        default=0.0,
    )

    paid_amount = Column(
        Float,
        default=0.0,
    )

    # وقت آخر تعديل
    updated_at = Column(
        DateTime,
        server_default=func.now(),
        onupdate=func.now(),
    )

    # Soft Delete
    is_deleted = Column(
        Boolean,
        nullable=False,
        default=False,
        server_default="false",
    )

    # مرجع العملية من العميل: يمنع تكرار السجل لو ضاع رد الحفظ وأُعيد رفع نفس العملية
    client_ref = Column(
        String(120),
        nullable=True,
    )

    __table_args__ = (
    # ✅ Partial Unique Index
    # يمنع وجود سجلين نشطين بنفس المفتاح
    # لكن يسمح بوجود سجلات محذوفة متعددة
    Index(
        'idx_supplier_company_branch_serial_active',
        'company_code',
        'branch_code',
        'serial',
        unique=True,
        postgresql_where=text('is_deleted = FALSE'),
    ),

    Index(
        'idx_supplier_company_supplier_name',
        'company_code',
        'supplier_name',
    ),

    Index(
        'idx_supplier_company_date',
        'company_code',
        'date',
    ),

    Index(
        'idx_supplier_changes',
        'company_code',
        'updated_at',
    ),

    Index(
        'idx_supplier_active',
        'company_code',
        'branch_code',
        'store_code',
        'is_deleted',
    ),
)


# ==========================================
# 7. تسويات الموردين
# ==========================================
# جدول تسويات الموردين
class SupplierSettlementRecord(Base):
    __tablename__ = "supplier_settlements"

    id = Column(
        Integer,
        primary_key=True,
        index=True,
        autoincrement=True,
    )

    company_code = Column(
        String(50),
        nullable=False,
        index=True,
    )

    branch_code = Column(
        String(50),
        nullable=False,
        index=True,
    )

    serial = Column(
        Integer,
        nullable=False,
    )

    date = Column(
        String(20),
        nullable=False,
    )

    supplier_name = Column(
        String(255),
        nullable=False,
        index=True,
    )

    payment_method = Column(
        String(100),
        nullable=False,
    )

    treasury = Column(
        String(255),
        nullable=False,
    )

    amount = Column(
        Float,
        nullable=False,
        default=0.0,
    )

    statement = Column(
        Text,
        default="",
    )

    employee = Column(
        String(255),
        default="غير محدد",
    )

    link_id = Column(String(100), nullable=True)

    updated_at = Column(
        DateTime,
        server_default=func.now(),
        onupdate=func.now(),
    )

    is_deleted = Column(
        Boolean,
        nullable=False,
        default=False,
        server_default="false",
    )

    # مرجع العملية من العميل: يمنع تكرار السجل لو ضاع رد الحفظ وأُعيد رفع نفس العملية
    client_ref = Column(
        String(120),
        nullable=True,
    )

    __table_args__ = (
    # ✅ Partial Unique Index
    Index(
        'idx_settlement_company_branch_serial_active',
        'company_code',
        'branch_code',
        'serial',
        unique=True,
        postgresql_where=text('is_deleted = FALSE'),
    ),

    Index(
        'idx_settlement_company_supplier',
        'company_code',
        'supplier_name',
    ),

    Index(
        'idx_settlement_changes',
        'company_code',
        'updated_at',
    ),

    Index(
        'idx_settlement_active',
        'company_code',
        'branch_code',
        'is_deleted',
    ),
)


# Commercial operations are stored separately from the existing daily cash
# journal. This keeps sales cash balances independent until the user enables
# a future journal integration.
# جدول فواتير المبيعات
class SaleRecord(Base):
    __tablename__ = "sales"
    id = Column(String(36), primary_key=True)
    company_code = Column(String(50), nullable=False, index=True)
    branch_code = Column(String(50), nullable=False, index=True)
    store_code = Column(String(50), nullable=False, index=True)
    serial = Column(Integer, nullable=False)
    date = Column(String(20), nullable=False, index=True)
    customer_code = Column(String(50), nullable=False, default="")
    customer_name = Column(String(255), nullable=False, default="عميل نقدي", index=True)
    cashier = Column(String(255), nullable=False, default="")
    seller = Column(String(255), nullable=False, default="")
    items = Column(JSON, nullable=False, default=list)
    subtotal = Column(Float, nullable=False, default=0.0)
    discount = Column(Float, nullable=False, default=0.0)
    total = Column(Float, nullable=False, default=0.0)
    paid = Column(Float, nullable=False, default=0.0)
    due = Column(Float, nullable=False, default=0.0)
    payments = Column(JSON, nullable=False, default=list)
    employee = Column(String(255), nullable=False, default="")
    updated_at = Column(DateTime, nullable=False, server_default=func.now(), onupdate=func.now())
    is_deleted = Column(Boolean, nullable=False, default=False, server_default="false")
    __table_args__ = (Index("idx_sales_company_branch_serial", "company_code", "branch_code", "serial", unique=True), Index("idx_sales_company_changes", "company_code", "updated_at"))


# جدول مرتجعات المبيعات
class SaleReturnRecord(Base):
    __tablename__ = "sale_returns"
    id = Column(String(36), primary_key=True)
    company_code = Column(String(50), nullable=False, index=True)
    branch_code = Column(String(50), nullable=False, index=True)
    store_code = Column(String(50), nullable=False, index=True)
    serial = Column(Integer, nullable=False)
    date = Column(String(20), nullable=False, index=True)
    sale_id = Column(String(36), nullable=False, default="", index=True)
    invoice_serial = Column(Integer, nullable=False, default=0)
    customer_code = Column(String(50), nullable=False, default="")
    customer_name = Column(String(255), nullable=False, default="عميل نقدي", index=True)
    items = Column(JSON, nullable=False, default=list)
    total = Column(Float, nullable=False, default=0.0)
    settlement_mode = Column(String(30), nullable=False, default="credit_first")
    credit_amount = Column(Float, nullable=False, default=0.0)
    refund_amount = Column(Float, nullable=False, default=0.0)
    payments = Column(JSON, nullable=False, default=list)
    employee = Column(String(255), nullable=False, default="")
    updated_at = Column(DateTime, nullable=False, server_default=func.now(), onupdate=func.now())
    is_deleted = Column(Boolean, nullable=False, default=False, server_default="false")
    __table_args__ = (Index("idx_returns_company_branch_serial", "company_code", "branch_code", "serial", unique=True), Index("idx_returns_company_changes", "company_code", "updated_at"))


# جدول دفعات العملاء
class CustomerPaymentRecord(Base):
    __tablename__ = "customer_payments"
    id = Column(String(36), primary_key=True)
    company_code = Column(String(50), nullable=False, index=True)
    branch_code = Column(String(50), nullable=False, index=True)
    serial = Column(Integer, nullable=False)
    date = Column(String(20), nullable=False, index=True)
    customer_code = Column(String(50), nullable=False, default="")
    customer_name = Column(String(255), nullable=False, default="", index=True)
    amount = Column(Float, nullable=False, default=0.0)
    payments = Column(JSON, nullable=False, default=list)
    statement = Column(Text, nullable=False, default="")
    employee = Column(String(255), nullable=False, default="")
    updated_at = Column(DateTime, nullable=False, server_default=func.now(), onupdate=func.now())
    is_deleted = Column(Boolean, nullable=False, default=False, server_default="false")
    __table_args__ = (Index("idx_customer_payments_company_branch_serial", "company_code", "branch_code", "serial", unique=True), Index("idx_customer_payments_company_changes", "company_code", "updated_at"))


# جدول تحويلات المخازن
class StockTransferRecord(Base):
    __tablename__ = "stock_transfers"
    id = Column(String(36), primary_key=True)
    company_code = Column(String(50), nullable=False, index=True)
    from_branch_code = Column(String(50), nullable=False, index=True)
    from_store_code = Column(String(50), nullable=False, index=True)
    to_branch_code = Column(String(50), nullable=False, index=True)
    to_store_code = Column(String(50), nullable=False, index=True)
    serial = Column(Integer, nullable=False)
    date = Column(String(20), nullable=False, index=True)
    items = Column(JSON, nullable=False, default=list)
    statement = Column(Text, nullable=False, default="")
    employee = Column(String(255), nullable=False, default="")
    updated_at = Column(DateTime, nullable=False, server_default=func.now(), onupdate=func.now())
    is_deleted = Column(Boolean, nullable=False, default=False, server_default="false")
    __table_args__ = (Index("idx_transfers_company_serial", "company_code", "serial", unique=True), Index("idx_transfers_company_changes", "company_code", "updated_at"))


# ==========================================
# 8. إشعارات المستخدمين وسجل التدقيق
# ==========================================
# جدول الإشعارات (صندوق الوارد)
class Notification(Base):
    __tablename__ = "notifications"

    id = Column(Integer, primary_key=True, autoincrement=True, index=True)
    event_id = Column(String(36), nullable=False, index=True)
    recipient_uid = Column(String(128), nullable=False, index=True)
    recipient_email = Column(String(255), nullable=False, index=True)
    company_code = Column(String(50), nullable=False, index=True)
    branch_code = Column(String(50), nullable=False, default="")
    section = Column(String(50), nullable=False, index=True)
    action = Column(String(20), nullable=False)
    actor_uid = Column(String(128), nullable=False, default="")
    actor_name = Column(String(255), nullable=False, default="")
    title = Column(String(255), nullable=False)
    body = Column(Text, nullable=False, default="")
    entity_id = Column(String(255), nullable=False, default="")
    created_at = Column(DateTime, nullable=False, server_default=func.now(), index=True)
    is_read = Column(Boolean, nullable=False, default=False, server_default="false")
    read_at = Column(DateTime, nullable=True)

    __table_args__ = (
        UniqueConstraint("event_id", "recipient_uid", name="uq_notifications_event_recipient"),
        Index("idx_notifications_recipient_company_created", "recipient_uid", "company_code", "created_at"),
    )


# جدول تفضيلات الإشعارات لكل مستخدم
class NotificationPreference(Base):
    __tablename__ = "notification_preferences"

    id = Column(Integer, primary_key=True, autoincrement=True)
    user_uid = Column(String(128), nullable=False, index=True)
    user_email = Column(String(255), nullable=False, index=True)
    company_code = Column(String(50), nullable=False, index=True)
    sections = Column(JSON, nullable=False, default=dict)
    actions = Column(JSON, nullable=False, default=dict)
    retention_days = Column(Integer, nullable=False, default=90)
    updated_at = Column(DateTime, nullable=False, server_default=func.now(), onupdate=func.now())

    __table_args__ = (
        UniqueConstraint("user_uid", "company_code", name="uq_notification_preferences_user_company"),
    )


# جدول سجل التدقيق (من عمل إيه ومتى)
class AuditLog(Base):
    __tablename__ = "audit_logs"

    id = Column(Integer, primary_key=True, autoincrement=True)
    event_id = Column(String(36), nullable=False, index=True)
    company_code = Column(String(50), nullable=False, index=True)
    branch_code = Column(String(50), nullable=False, default="")
    actor_uid = Column(String(128), nullable=False, default="")
    actor_email = Column(String(255), nullable=False, default="")
    actor_name = Column(String(255), nullable=False, default="")
    section = Column(String(50), nullable=False, index=True)
    action = Column(String(20), nullable=False)
    entity_id = Column(String(255), nullable=False, default="")
    details = Column(JSON, nullable=False, default=dict)
    created_at = Column(DateTime, nullable=False, server_default=func.now(), index=True)


# ==========================================
# 9. كتالوج المنتجات والبحث بالباركود
# ==========================================
# جدول كتالوج المنتجات
class ProductCatalog(Base):
    __tablename__ = "product_catalog"

    barcode = Column(String(14), primary_key=True, nullable=False)
    product_name = Column(String(500), nullable=False, default="")
    brand = Column(String(500), nullable=False, default="")
    quantity = Column(String(120), nullable=False, default="")
    category = Column(String(500), nullable=False, default="")
    manufacturer = Column(String(500), nullable=False, default="")
    origin_country = Column(String(200), nullable=False, default="")
    verification_status = Column(String(30), nullable=False, default="partial")
    product_source = Column(String(100), nullable=False, default="")
    product_source_url = Column(Text, nullable=False, default="")
    product_updated_at = Column(DateTime, nullable=True)
    price_amount = Column(Float, nullable=True)
    price_min = Column(Float, nullable=True)
    price_max = Column(Float, nullable=True)
    price_type = Column(String(30), nullable=False, default="unavailable")
    price_unit = Column(String(50), nullable=False, default="unit")
    price_source = Column(String(200), nullable=False, default="")
    price_source_url = Column(Text, nullable=False, default="")
    price_observed_at = Column(DateTime, nullable=True)
    price_updated_at = Column(DateTime, nullable=True)
    price_checked_at = Column(DateTime, nullable=True)
    created_at = Column(DateTime, nullable=False, server_default=func.now())
    updated_at = Column(DateTime, nullable=False, server_default=func.now(), onupdate=func.now())


# ==========================================
# 10. جدول الموظفين (Employees)
#
# مستقل تمامًا عن CodingRecord
# مصمم للتوسع (HR System)
# ==========================================
# جدول الموظفين
class Employee(Base):
    __tablename__ = "employees"

    id = Column(
        Integer,
        primary_key=True,
        index=True,
        autoincrement=True,
    )

    company_code = Column(
        String(50),
        nullable=False,
        index=True,
    )

    # كود الموظف (نفس منطق coding: 1, 2, 3...)
    code = Column(
        String(50),
        nullable=False,
    )

    # ============ بيانات أساسية ============

    name = Column(
        String(255),
        nullable=False,
    )

    phone = Column(
        String(50),
        nullable=True,
    )

    email = Column(
        String(255),
        nullable=True,
    )

    national_id = Column(
        String(50),
        nullable=True,
    )

    address = Column(
        Text,
        nullable=True,
    )

    gender = Column(
        String(20),
        nullable=True,
    )  # male / female

    birth_date = Column(
        DateTime,
        nullable=True,
    )

    # ============ بيانات وظيفية ============

    job_title = Column(
        String(100),
        nullable=True,
    )

    department = Column(
        String(100),
        nullable=True,
    )

    branch_code = Column(
        String(50),
        nullable=True,
        index=True,
    )

    hire_date = Column(
        DateTime,
        nullable=True,
    )

    end_date = Column(
        DateTime,
        nullable=True,
    )

    salary = Column(
        Float,
        default=0.0,
    )

    contract_type = Column(
        String(30),
        nullable=True,
    )  # permanent / temporary / part-time

    status = Column(
        String(30),
        default="active",
        nullable=False,
    )  # active / on_leave / suspended / terminated

    manager_uid = Column(
        String(128),
        nullable=True,
    )

    # ============ الربط بـ Firebase Auth (اختياري) ============

    user_uid = Column(
        String(128),
        nullable=True,
        index=True,
    )

    user_email = Column(
        String(255),
        nullable=True,
        index=True,
    )

    # ============ بيانات إضافية ============

    emergency_contact = Column(
        String(100),
        nullable=True,
    )

    bank_account = Column(
        String(100),
        nullable=True,
    )

    bank_name = Column(
        String(100),
        nullable=True,
    )

    notes = Column(
        Text,
        nullable=True,
    )

    # حقول مرنة للتوسع المستقبلي (HR)
    meta = Column(
        JSON,
        default=dict,
    )

    # ============ مزامنة وحذف ============

    updated_at = Column(
        DateTime,
        server_default=func.now(),
        onupdate=func.now(),
    )

    is_deleted = Column(
        Boolean,
        nullable=False,
        default=False,
        server_default="false",
    )

    __table_args__ = (
        UniqueConstraint(
            "company_code",
            "code",
            name="uq_employees_company_code",
        ),

        Index(
            "idx_employees_company_code",
            "company_code",
            "code",
        ),

        Index(
            "idx_employees_changes",
            "company_code",
            "updated_at",
        ),

        Index(
            "idx_employees_active",
            "company_code",
            "is_deleted",
        ),

        Index(
            "idx_employees_user_uid",
            "user_uid",
        ),

        Index(
            "idx_employees_branch",
            "company_code",
            "branch_code",
        ),
    )


# ==========================================
# 11. الحضور اليومي (HR Attendance)
#
# سجل واحد لكل موظف في اليوم
# ==========================================
# جدول حضور الموظفين
class HRAttendance(Base):
    __tablename__ = "hr_attendance"

    id = Column(
        Integer,
        primary_key=True,
        index=True,
        autoincrement=True,
    )

    company_code = Column(
        String(50),
        nullable=False,
        index=True,
    )

    branch_code = Column(
        String(50),
        nullable=False,
        index=True,
    )

    # ربط بـ employees.code
    employee_code = Column(
        String(50),
        nullable=False,
        index=True,
    )

    # التاريخ (نص ISO: YYYY-MM-DD) — مثل Transaction.date
    date = Column(
        String(20),
        nullable=False,
    )

    # present / absent / vacation / late / half_day
    status = Column(
        String(30),
        nullable=False,
        default="present",
    )

    # الأوقات (نص HH:MM)
    check_in = Column(
        String(10),
        nullable=True,
    )

    check_out = Column(
        String(10),
        nullable=True,
    )

    # دقائق
    late_minutes = Column(
        Integer,
        default=0,
    )

    early_leave_minutes = Column(
        Integer,
        default=0,
    )

    overtime_minutes = Column(
        Integer,
        default=0,
    )

    notes = Column(
        Text,
        nullable=True,
    )

    # who created (email)
    created_by = Column(
        String(255),
        nullable=True,
    )

    updated_at = Column(
        DateTime,
        server_default=func.now(),
        onupdate=func.now(),
    )

    is_deleted = Column(
        Boolean,
        nullable=False,
        default=False,
        server_default="false",
    )

    __table_args__ = (
        # سجل واحد لكل موظف في اليوم
        Index(
            'idx_hr_attendance_unique',
            'company_code',
            'employee_code',
            'date',
            unique=True,
        ),

        # للمزامنة
        Index(
            'idx_hr_attendance_changes',
            'company_code',
            'updated_at',
        ),

        # لاستعلامات اليوم
        Index(
            'idx_hr_attendance_date',
            'company_code',
            'branch_code',
            'date',
        ),

        # لاستعلامات الموظف
        Index(
            'idx_hr_attendance_employee',
            'company_code',
            'employee_code',
            'date',
        ),
    )


# ==========================================
# 12. الإجازات الرسمية والأسبوعية
# ==========================================
# جدول إجازات الموظفين
class HRVacation(Base):
    __tablename__ = "hr_vacations"

    id = Column(
        Integer,
        primary_key=True,
        index=True,
        autoincrement=True,
    )

    company_code = Column(
        String(50),
        nullable=False,
        index=True,
    )

    # null = كل الفروع، غير كده فرع محدد
    branch_code = Column(
        String(50),
        nullable=True,
        index=True,
    )
        # ✅ NEW: null = إجازة عامة، غير كده لموظف محدد
    employee_code = Column(
        String(50),
        nullable=True,
        index=True,
    )

    date = Column(
        String(20),
        nullable=False,
    )

    name = Column(
        String(255),
        nullable=False,
    )

    # official (عيد/مناسبة) أو weekly (يوم راحة أسبوعي)
    type = Column(
        String(30),
        nullable=False,
        default="official",
    )

    created_by = Column(
        String(255),
        nullable=True,
    )

    updated_at = Column(
        DateTime,
        server_default=func.now(),
        onupdate=func.now(),
    )

    is_deleted = Column(
        Boolean,
        nullable=False,
        default=False,
        server_default="false",
    )

    __table_args__ = (
        # منع تكرار (شركة + تاريخ) لو كل الفروع وكل الموظفين
        Index(
            'idx_hr_vacations_all_branches',
            'company_code',
            'date',
            unique=True,
            postgresql_where=text(
                'branch_code IS NULL AND employee_code IS NULL AND is_deleted = FALSE'
            ),
        ),

        # منع تكرار (شركة + فرع + تاريخ) لو فرع محدد وكل الموظفين
        Index(
            'idx_hr_vacations_branch',
            'company_code',
            'branch_code',
            'date',
            unique=True,
            postgresql_where=text(
                'branch_code IS NOT NULL AND employee_code IS NULL AND is_deleted = FALSE'
            ),
        ),

        # ✅ NEW: منع تكرار (شركة + موظف + تاريخ) لو موظف محدد
        Index(
            'idx_hr_vacations_employee',
            'company_code',
            'employee_code',
            'date',
            unique=True,
            postgresql_where=text(
                'employee_code IS NOT NULL AND is_deleted = FALSE'
            ),
        ),

        # للمزامنة
        Index(
            'idx_hr_vacations_changes',
            'company_code',
            'updated_at',
        ),
    )


# ==========================================
# 13. التسويات المالية (خصم / مكافأة / سلفة)
#
# كل صف = بند واحد في شهر معين
# السلفة = صفوف متعددة (قسط لكل شهر)
# ==========================================
# جدول تسويات الموظفين (خصومات ومكافآت وسلف)
class HRAdjustment(Base):
    __tablename__ = "hr_adjustments"

    # مرجع العملية من العميل: يمنع تكرار التسوية لو ضاع رد الحفظ وأُعيد رفع نفس العملية
    client_ref = Column(
        String(120),
        nullable=True,
    )

    id = Column(
        Integer,
        primary_key=True,
        index=True,
        autoincrement=True,
    )

    company_code = Column(
        String(50),
        nullable=False,
        index=True,
    )

    branch_code = Column(
        String(50),
        nullable=False,
        index=True,
    )

    employee_code = Column(
        String(50),
        nullable=False,
        index=True,
    )

    # الشهر (YYYY-MM)
    month = Column(
        String(7),
        nullable=False,
        index=True,
    )

    date = Column(
        String(20),
        nullable=True,
        index=True,
    )

    # deduction / bonus / loan
    type = Column(
        String(30),
        nullable=False,
    )

    amount = Column(
        Float,
        nullable=False,
        default=0.0,
    )

    reason = Column(
        Text,
        nullable=True,
    )

    # للسلف فقط: مرجع القسط (1/3، 2/3...)
    installment_ref = Column(
        String(30),
        nullable=True,
    )

    # حالة (approved / pending / cancelled)
    status = Column(
        String(30),
        nullable=False,
        default="approved",
    )

    created_by = Column(
        String(255),
        nullable=True,
    )

    updated_at = Column(
        DateTime,
        server_default=func.now(),
        onupdate=func.now(),
    )

    is_deleted = Column(
        Boolean,
        nullable=False,
        default=False,
        server_default="false",
    )

    __table_args__ = (
        Index(
            'idx_hr_adjustments_emp_month',
            'company_code',
            'employee_code',
            'month',
        ),

        Index(
            'idx_hr_adjustments_emp_date',
            'company_code',
            'employee_code',
            'date',
        ),

        Index(
            'idx_hr_adjustments_changes',
            'company_code',
            'updated_at',
        ),

        Index(
            'idx_hr_adjustments_active',
            'company_code',
            'branch_code',
            'is_deleted',
        ),
    )


# ==========================================
# 14. إعدادات HR (اختياري — للمرونة)
#
# لو مش موجود، بنستخدم الافتراضيات
# ==========================================
# جدول إعدادات الموارد البشرية للشركة
class HRSettings(Base):
    __tablename__ = "hr_settings"

    id = Column(
        Integer,
        primary_key=True,
        index=True,
        autoincrement=True,
    )

    company_code = Column(
        String(50),
        nullable=False,
        index=True,
    )

    # null = إعدادات الشركة (default)، غير كده إعدادات فرع
    branch_code = Column(
        String(50),
        nullable=True,
        index=True,
    )

    # ملاحظة: عمود قديم غير مستخدم (ساعات العمل بقت في
    # hr_employee_settings.work_hours). سايب في الجدول بدون migration حذف.
    work_hours_per_day = Column(
        Float,
        default=8.0,
    )

    # فترة سماح للتأخير (دقائق)
    late_grace_minutes = Column(
        Integer,
        default=15,
    )

    # معامل الإضافي
    overtime_multiplier = Column(
        Float,
        default=1.5,
    )

    # يوم الراحة الأسبوعي (0=الأحد، 5=الجمعة، 6=السبت)
    weekly_vacation_day = Column(
        Integer,
        default=5,  # الجمعة
    )

    updated_at = Column(
        DateTime,
        server_default=func.now(),
        onupdate=func.now(),
    )

    __table_args__ = (
        Index(
            'idx_hr_settings_company_branch',
            'company_code',
            'branch_code',
            unique=True,
        ),
    )


# ==========================================
# 15. إعدادات الموظف في HR
#
# - يوم الإجازة الأسبوعي
# - مواعيد العمل الثابتة
# - مرونة المواعيد
# ==========================================
# جدول إعدادات الموارد البشرية لكل موظف
class HREmployeeSettings(Base):
    __tablename__ = "hr_employee_settings"

    id = Column(
        Integer,
        primary_key=True,
        index=True,
        autoincrement=True,
    )

    company_code = Column(
        String(50),
        nullable=False,
        index=True,
    )

    employee_code = Column(
        String(50),
        nullable=False,
        index=True,
    )

    # 0=الأحد, 1=الاثنين, ..., 5=الجمعة, 6=السبت
    # null = لا يوجد إجازة أسبوعية
    weekly_vacation_day = Column(
        Integer,
        nullable=True,
    )

    # ⭐ تاريخ سريان الإجازة الأسبوعية: تُحسب من هذا اليوم فقط
    # (لا أثر رجعي على شهور سابقة). null = من بداية الخدمة.
    weekly_vacation_from = Column(
        Date,
        nullable=True,
    )

    # مواعيد العمل الثابتة (HH:MM)
    default_check_in = Column(
        String(10),
        default="09:00",
    )

    default_check_out = Column(
        String(10),
        default="17:00",
    )

    # مرونة المواعيد: لو true، حساب الحضور بالمدة مش بالتوقيت
    flexible_hours = Column(
        Boolean,
        default=False,
    )

    # ساعات العمل اليومية (٩ افتراضيًا) — مدة اليوم المتوقعة
    work_hours = Column(
        Integer,
        default=9,
    )

    updated_at = Column(
        DateTime,
        server_default=func.now(),
        onupdate=func.now(),
    )

    __table_args__ = (
        UniqueConstraint(
            "company_code",
            "employee_code",
            name="uq_hr_employee_settings",
        ),
        Index(
            "idx_hr_employee_settings",
            "company_code",
            "employee_code",
        ),
    )
    # قواعد الخصم للتأخير/الغياب (JSON)
    # {
    #   "delay_10min": 0.0,
    #   "delay_15min": 0.25,
    #   "delay_30min": 0.5,
    #   "delay_60min": 1.0,
    #   "delay_120min": 2.0,
    #   "absence": 1.0,
    #   "absence_with_permission": 0.5
    # }
    delay_rules = Column(
        JSON,
        default=dict,
    )
    use_fixed_month_days = Column(
        Boolean,
        nullable=False,
        default=True,
        server_default="true",
    )


# ==========================================
# 16. FCM Device Tokens (Push Notifications)
# ==========================================
# جدول رموز FCM لأجهزة المستخدمين
class UserFcmToken(Base):
    """
    رموز الأجهزة المسجّلة لإشعارات النظام (FCM).
    مستخدم واحد قد يملك عدة أجهزة.
    """
    __tablename__ = "user_fcm_tokens"

    id = Column(
        Integer,
        primary_key=True,
        autoincrement=True,
    )

    user_uid = Column(
        String(128),
        nullable=False,
        index=True,
    )

    company_code = Column(
        String(50),
        nullable=False,
        index=True,
    )

    fcm_token = Column(
        Text,
        nullable=False,
        unique=True,
    )

    # web / android / ios
    platform = Column(
        String(20),
        nullable=False,
        default="web",
    )

    created_at = Column(
        DateTime,
        nullable=False,
        server_default=func.now(),
    )

    updated_at = Column(
        DateTime,
        nullable=False,
        server_default=func.now(),
        onupdate=func.now(),
    )

    __table_args__ = (
        Index("idx_fcm_tokens_user_company", "user_uid", "company_code"),
        Index("idx_fcm_tokens_company", "company_code"),
    )


# جدول تحويلات الخزائن (تحويل مستقل واحد)
class TreasuryTransferRecord(Base):
    """One independent transfer, not two daily-journal vouchers."""
    __tablename__ = "treasury_transfers"
    id = Column(String(36), primary_key=True)
    company_code = Column(String(50), nullable=False, index=True)
    branch_code = Column(String(50), nullable=False, index=True)
    serial = Column(Integer, nullable=False)
    from_treasury = Column(String(255), nullable=False)
    to_treasury = Column(String(255), nullable=False)
    amount = Column(Float, nullable=False)
    statement = Column(Text, nullable=False, default="")
    date = Column(String(20), nullable=False, index=True)
    employee = Column(String(255), nullable=False, default="غير معروف")
    created_by_uid = Column(String(128), nullable=False, default="")
    updated_at = Column(DateTime, nullable=False, server_default=func.now(), onupdate=func.now())
    is_deleted = Column(Boolean, nullable=False, default=False, server_default="false")
    __table_args__ = (
        Index("idx_treasury_transfers_company_branch_serial", "company_code", "branch_code", "serial", unique=True),
        Index("idx_treasury_transfers_company_changes", "company_code", "updated_at"),
    )


# جدول إيصالات إنشاء العمليات التجارية لمنع تكرار الإنشاء
class CommercialCreationReceipt(Base):
    """Owner-bound proof of one commercial create, not a second document copy."""
    __tablename__ = "commercial_creation_receipts"
    kind = Column(String(32), primary_key=True)
    record_id = Column(String(100), primary_key=True)
    owner_uid = Column(String(128), nullable=False)
    company_code = Column(String(50), nullable=False)
    request_hash = Column(String(64), nullable=False)
    record_hash = Column(String(64), nullable=False)
    original_serial = Column(Integer, nullable=False)
    record_updated_at = Column(DateTime, nullable=False)
    created_at = Column(DateTime, nullable=False, server_default=func.now())


# جدول إيصالات حفظ اليومية لمنع تكرار الحفظ
class JournalSaveReceipt(Base):
    """Immutable owner-bound acknowledgement of a journal save intention."""
    __tablename__ = "journal_save_receipts"
    operation_id = Column(String(64), primary_key=True)
    owner_uid = Column(String(128), nullable=False)
    company_code = Column(String(50), nullable=False)
    branch_code = Column(String(50), nullable=False)
    request_hash = Column(String(64), nullable=False)
    transaction_id = Column(Integer, nullable=False)
    original_serial = Column(Integer, nullable=False)
    created_at = Column(DateTime, nullable=False, server_default=func.now())


# جدول حالة تزامن الخزائن للشركة (ساعة المعاملات)
class TreasurySyncState(Base):
    """Transactional per-company clock, held through treasury commit."""
    __tablename__ = 'treasury_sync_states'
    company_code = Column(String(50), primary_key=True)
    revision = Column(Integer, nullable=False, default=0)
    initialized = Column(Boolean, nullable=False, default=False)


# جدول آخر حالة لكل تحويل خزينة (يشمل المحذوف)
class TreasurySyncEntry(Base):
    """Latest state per transfer, including tombstones. No unbounded event history."""
    __tablename__ = 'treasury_sync_entries'
    company_code = Column(String(50), primary_key=True)
    transfer_id = Column(String(36), primary_key=True)
    revision = Column(Integer, nullable=False)
    payload = Column(JSON, nullable=False)
    __table_args__ = (Index('idx_treasury_sync_revision', 'company_code', 'revision'),)


# جدول مفاتيح المرور (Passkeys) — مفتاح عام واحد لكل جهاز مسجَّل
class PasskeyCredential(Base):
    """Public key credential bound to an account (Firebase uid), one row per device."""
    __tablename__ = 'passkey_credentials'
    id = Column(String(64), primary_key=True)
    credential_id = Column(String(512), nullable=False, unique=True, index=True)
    user_uid = Column(String(128), nullable=False, index=True)
    email = Column(String(320), nullable=False)
    public_key = Column(Text, nullable=False)
    alg = Column(Integer, nullable=False)
    sign_count = Column(Integer, nullable=False, default=0)
    rp_id = Column(String(255), nullable=False)
    device_label = Column(String(120), nullable=True)
    transports = Column(String(120), nullable=True)
    aaguid = Column(String(64), nullable=True)
    created_at = Column(DateTime, nullable=False, server_default=func.now())
    last_used_at = Column(DateTime, nullable=True)


# جدول تحديات WebAuthn المؤقتة (تُستهلك مرة واحدة وتنتهي بعد دقائق)
class PasskeyChallenge(Base):
    """Single-use WebAuthn challenge, deleted on use or expiry."""
    __tablename__ = 'passkey_challenges'
    id = Column(String(64), primary_key=True)
    challenge = Column(String(255), nullable=False, unique=True, index=True)
    purpose = Column(String(20), nullable=False)
    user_uid = Column(String(128), nullable=True)
    rp_id = Column(String(255), nullable=False)
    created_at = Column(DateTime, nullable=False, server_default=func.now())
    expires_at = Column(DateTime, nullable=False)
