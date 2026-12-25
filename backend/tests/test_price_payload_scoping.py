"""الحمولة المقسمة بالقسم: كل مستخدم ياخد أسعار الأقسام اللي يملكها بس."""
from app.core import items_store
from app.core.models import Item
from app.core.sync import _strip_payload_for_profile

PROFILE_SALES_ONLY = {
    "role": "employee", "company_id": "C1",
    "permissions": {"المبيعات": {"معاينة": True,
                                 "عرض سعر الجملة": True}},
}
PROFILE_PURCHASES_ONLY = {
    "role": "employee", "company_id": "C1",
    "permissions": {"المشتريات": {"معاينة": True,
                                  "عرض سعر الجملة": True}},
}
PROFILE_NONE = {"role": "employee", "company_id": "C1",
                "permissions": {"المبيعات": {"معاينة": True}}}


def _item():
    row = Item(
        company_code="C1", code="P1", name="صنف", unit="قطعة",
        wholesale_price=10.0, selling_price=25.0,
        half_wholesale_price=20.0, offer_price=22.0,
        profit_margin=15.0, profit_percent=60.0,
        price_diff=15.0, margin_percent=60.0,
        half_wholesale_diff=10.0, half_wholesale_pct=50.0,
        offer_diff=12.0, offer_pct=54.5,
        cost_pending=False, is_deleted=False,
    )
    row.id = 1
    return row


def test_sections_only_include_held_sections():
    sales = items_store.item_price_sections(PROFILE_SALES_ONLY)
    assert sales["sales"] == ["selling_price", "wholesale_price"]
    # المشتريات مش موجودة، والجرد موجود بسعر البيع العلني فقط
    assert "purchases" not in sales
    assert sales.get("inventory") == ["selling_price"]
    assert sales.get("coding") == ["selling_price"]

    purchases = items_store.item_price_sections(PROFILE_PURCHASES_ONLY)
    assert purchases["purchases"] == ["wholesale_price"]
    assert purchases.get("coding") == ["selling_price"]
    # الجرد: سعر البيع علني (قرار إسلام: القسم يفضل زي ما هو)
    assert purchases.get("inventory") == ["selling_price"]

    none = items_store.item_price_sections(PROFILE_NONE)
    # الجرد بياخد سعر البيع العلني كمان (قرار إسلام: القسم زي ما هو)
    assert none == {"sales": ["selling_price"], "coding": ["selling_price"],
                    "inventory": ["selling_price"],
                    "stock": ["selling_price"], "reports": ["selling_price"]}


def test_payload_prices_map_is_scoped():
    row = _item()
    sections = items_store.item_price_sections(PROFILE_SALES_ONLY)
    data = items_store.serialize_item(
        row, visible=items_store.visible_prices(PROFILE_SALES_ONLY),
        sections=sections)
    assert data["prices"]["sales"]["wholesale_price"] == 10.0
    # المشتريات مش في الحمولة، والجرد بسعر البيع العلني
    assert "purchases" not in data["prices"]
    assert data["prices"]["inventory"] == {"selling_price": 25.0}
    # التكويد: سعر البيع العلني بس، من غير أي سعر تكلفة
    assert data["prices"]["coding"] == {"selling_price": 25.0}


def test_payload_without_sections_has_no_prices_key():
    data = items_store.serialize_item(_item(), visible={"selling_price"})
    assert "prices" not in data


def test_broadcast_map_is_stripped_per_recipient():
    row = _item()
    payload = {"data": items_store.serialize_item(
        row, action="update", sections=items_store.all_price_sections())}
    assert set(payload["data"]["prices"]) == {
        "coding", "sales", "purchases", "inventory", "stock", "reports"}

    stripped = _strip_payload_for_profile(
        PROFILE_PURCHASES_ONLY, "coding", dict(payload["data"]))
    assert set(stripped["prices"]) == {
        "purchases", "coding", "stock", "sales", "reports", "inventory"}
    assert stripped["prices"]["inventory"] == {"selling_price": 25.0}
    assert stripped["prices"]["coding"] == {"selling_price": 25.0}
    assert stripped["prices"]["sales"] == {"selling_price": 25.0}
    # سعر التكلفة وصل من قسم المشتريات اللي بيملكه بس
    assert stripped["prices"]["purchases"]["wholesale_price"] == 10.0
    # الحقول المسطّحة برضه مقصوصة على المسموح
    assert stripped.get("half_wholesale_price") is None
    assert stripped.get("offer_price") is None
    assert stripped.get("wholesale_price") == 10.0
