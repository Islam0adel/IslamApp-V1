"""صلاحيات الأسعار لكل صفحة (22 مفتاحًا): مفيش تسريب بين الأقسام."""
from app.core import items_store

def _profile(**sections):
    return {"role": "employee", "company_code": "C1", "uid": "u",
            "permissions": sections}


def test_trimmed_key_set():
    # الحقول اللي عليها مفاتيح عرض: التكويد 4 + المبيعات 4 + المشتريات 1 + الجرد 1
    # الحقول المُصدَّرة: التكويد 4 + المبيعات 4 + المشتريات 1 + الجرد 2
    # (الجرد: جملة بمفتاح + سعر بيع علني)
    fields = sum(len(items_store.SECTION_PRICES[section])
                 for section in ("coding", "sales", "purchases",
                                 "inventory"))
    assert fields == 11
    assert len(items_store.SECTION_EDIT_KEYS) == 4
    assert len(items_store.PRICE_VIEW_KEYS) == 4


def test_selling_price_visible_in_coding_and_sales_without_key():
    nobody = _profile()
    for section in ("coding", "sales"):
        assert "selling_price" in items_store.section_visible_prices(
            section, nobody)
    # المشتريات مالها سعر بيع أصلاً؛ الجرد سعر البيع فيه ظاهر للجميع
    assert "selling_price" not in items_store.section_visible_prices(
        "purchases", nobody)
    assert "selling_price" in items_store.section_visible_prices(
        "inventory", nobody)


def test_no_cross_section_leak():
    coding = _profile(التكويد={"عرض سعر الجملة": True})
    assert items_store.section_visible_prices(
        "coding", coding) == {"selling_price", "wholesale_price"}
    for section in ("sales", "purchases", "inventory"):
        assert items_store.section_visible_prices(
            section, coding) <= {"selling_price"}

    purchases = _profile(المشتريات={"عرض سعر الجملة": True})
    assert items_store.section_visible_prices(
        "purchases", purchases) == {"wholesale_price"}
    # الجرد: سعر البيع ظاهر للجميع، والجملة بمفتاحها
    assert items_store.section_visible_prices(
        "inventory", purchases) == {"selling_price"}
    assert items_store.section_visible_prices(
        "coding", purchases) == {"selling_price"}

    sales_half = _profile(المبيعات={"عرض نص الجملة": True})
    assert items_store.section_visible_prices(
        "sales", sales_half) == {"selling_price", "half_wholesale_price"}
    assert items_store.section_visible_prices(
        "coding", sales_half) == {"selling_price"}


def test_stock_page_key_grants_wholesale_only():
    stock = _profile(**{"رصيد المخزون": {"عرض سعر الجملة": True}})
    assert items_store.section_visible_prices("stock", stock) == {
        "selling_price", "wholesale_price"}
    assert items_store.section_visible_prices(
        "coding", stock) == {"selling_price"}


def test_edit_key_governs_the_whole_page_only():
    sales_editor = _profile(المبيعات={"تغيير سعر البيع": True})
    # تغيير سعر البيع يفتح كل أسعار المبيعات
    for field in ("selling_price", "wholesale_price",
                  "half_wholesale_price", "offer_price"):
        assert items_store.section_may_edit_price(
            "sales", field, sales_editor) is True
    # ومابيفتحش أي صفحة تانية
    for section in ("coding", "purchases", "inventory"):
        assert items_store.section_may_edit_prices(
            section, sales_editor) is False
    # المشتريات: مفتاحها يفتح الجملة بس (مالهاش أسعار تانية)
    buyer = _profile(المشتريات={"تعديل سعر الجملة": True})
    assert items_store.section_may_edit_price(
        "purchases", "wholesale_price", buyer) is True
    assert items_store.section_may_edit_price(
        "purchases", "selling_price", buyer) is False


def test_purchases_and_inventory_price_sets():
    assert items_store.SECTION_PRICES["purchases"] == ("wholesale_price",)
    assert items_store.SECTION_PRICES["inventory"] == (
        "wholesale_price", "selling_price")


def test_catalog_union_is_the_union_of_sections():
    coding = _profile(التكويد={"عرض سعر الجملة": True})
    assert items_store.visible_prices(coding) == {
        "selling_price", "wholesale_price"}
    assert items_store.may_view_costs(_profile()) is False
    assert items_store.may_view_costs(coding) is True
