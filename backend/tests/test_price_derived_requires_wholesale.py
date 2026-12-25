"""الفرق والنسبة لأي نوع تسعير بيظهروا بس لو «سعر الجملة» ظاهر للمستخدم.

قرار إسلام (٢٦ ديسمبر): مقفولة = مفيش فرق ولا نسبة لأي نوع — الأساسيان
والأنواع المضافة — حتى لو المستخدم شايف قيمة النوع نفسه. القاعدة واحدة في
`serialize_item` وفي قناع البث `_strip_payload_for_profile`.
"""
from app.core import items_store
from app.core.models import Item
from app.core.sync import _strip_payload_for_profile

PRICE_KEYS = ["selling_price", "wholesale_price", "half_wholesale_price",
              "offer_price", "export_price"]

# شايف نص الجملة وعرض خاص في التكويد، ومش شايف سعر الجملة
PROFILE_NO_WHOLESALE = {
    "role": "employee", "company_id": "C1",
    "permissions": {"التكويد": {
        "معاينة": True,
        "عرض نص الجملة": True,
        "عرض سعر خاص": True,
    }},
}

# شايف سعر الجملة في التكويد (فبيشوف الأرباح والفرق والنسبة)
PROFILE_WITH_WHOLESALE = {
    "role": "employee", "company_id": "C1",
    "permissions": {"التكويد": {
        "معاينة": True,
        "عرض سعر الجملة": True,
        "عرض نص الجملة": True,
        "عرض سعر خاص": True,
    }},
}


def _item():
    row = Item(
        company_code="C1", code="P1", name="صنف", unit="قطعة",
        wholesale_price=10.0, selling_price=25.0,
        half_wholesale_price=20.0, offer_price=22.0,
        profit_margin=15.0, profit_percent=60.0,
        price_diff=15.0, margin_percent=60.0,
        half_wholesale_diff=10.0, half_wholesale_pct=50.0,
        offer_diff=12.0, offer_pct=54.5,
        prices_json={"export_price": 30.0},
        cost_pending=False, is_deleted=False,
    )
    row.id = 1
    return row


def _payload(profile):
    return items_store.serialize_item(
        _item(),
        action="update",
        visible=items_store.visible_prices(profile),
        sections=items_store.item_price_sections(profile),
        price_keys=PRICE_KEYS,
    )


def _no_derived(entry):
    return entry == {"diff": None, "pct": None}


# ============================================================
# serialize_item
# ============================================================

def test_values_visible_without_wholesale_but_no_derived_numbers():
    data = _payload(PROFILE_NO_WHOLESALE)
    # القيم نفسها ظاهرة (المستخدم مالك مفتاح عرض نص الجملة/عرض خاص)
    assert data["price_values"]["half_wholesale_price"] == 20.0
    assert data["price_values"]["offer_price"] == 22.0
    # سعر الجملة نفسه مقنّع
    assert data["price_values"]["wholesale_price"] is None
    # ومفيش فرق ولا نسبة لأي نوع — حتى اللي قيمته ظاهرة
    for key in ("half_wholesale_price", "offer_price", "export_price"):
        assert _no_derived(data["price_derived"][key]), key
    # النوع المضاف بيتبع مفتاح التكلفة: قيمته مقنّعة كمان
    assert data["price_values"]["export_price"] is None


def test_wholesale_visible_gives_derived_for_every_type():
    data = _payload(PROFILE_WITH_WHOLESALE)
    assert data["price_values"]["wholesale_price"] == 10.0
    assert data["price_values"]["export_price"] == 30.0
    assert data["price_derived"]["half_wholesale_price"] == {
        "diff": 10.0, "pct": 50.0}
    assert data["price_derived"]["offer_price"] == {"diff": 12.0, "pct": 54.54545454545454}
    assert data["price_derived"]["export_price"] == {"diff": 20.0, "pct": 66.66666666666666}
    # الأساسيان مالهمش مشتقات (الجملة هو الأساس)
    assert "selling_price" not in data["price_derived"]
    assert "wholesale_price" not in data["price_derived"]


def test_coding_section_has_no_diff_or_pct_without_wholesale():
    data = _payload(PROFILE_NO_WHOLESALE)
    coding = data["prices"]["coding"]
    assert coding["half_wholesale_price"] == 20.0
    assert coding["offer_price"] == 22.0
    # ولا حقل مشتق واحد في القسم
    assert not [k for k in coding if k.endswith("_diff") or k.endswith("_pct")]
    assert "profit_margin" not in coding and "price_diff" not in coding


def test_coding_section_has_derived_with_wholesale():
    coding = _payload(PROFILE_WITH_WHOLESALE)["prices"]["coding"]
    assert coding["price_diff"] == 15.0
    assert coding["half_wholesale_diff"] == 10.0
    assert coding["offer_pct"] == 54.5
    # النوع المضاف في القسم: قيمته بس، من غير مشتقات مكررة فيه
    assert coding["export_price"] == 30.0
    assert "export_price_diff" not in coding


# ============================================================
# قناع البث
# ============================================================

def test_broadcast_mask_clears_derived_without_wholesale():
    payload = _payload(PROFILE_WITH_WHOLESALE)
    assert payload["price_derived"]["export_price"]["diff"] == 20.0

    stripped = _strip_payload_for_profile(
        PROFILE_NO_WHOLESALE, "coding", dict(payload))
    # القيم اللي المستخدم مالك مفتاحها تفضل
    assert stripped["price_values"]["half_wholesale_price"] == 20.0
    # وكل المشتقات تتصفّر
    for key, entry in stripped["price_derived"].items():
        assert _no_derived(entry), key
    # وأقسام الأسعار من غير أي حقل مشتق
    for section, fields in stripped["prices"].items():
        assert not [k for k in fields
                    if k.endswith("_diff") or k.endswith("_pct")], section


def test_broadcast_mask_keeps_derived_with_wholesale():
    payload = _payload(PROFILE_WITH_WHOLESALE)
    stripped = _strip_payload_for_profile(
        PROFILE_WITH_WHOLESALE, "coding", dict(payload))
    assert stripped["price_derived"]["export_price"] == {
        "diff": 20.0, "pct": 66.66666666666666}
    assert stripped["prices"]["coding"]["half_wholesale_diff"] == 10.0


# ============================================================
# خطة العرض لكل موظف ما تكسرش القاعدة
# ============================================================

def test_display_plan_is_separate_from_derived_gating():
    """إعداد العرض بيقلّل الأنواع المعروضة، ومش بيدخل في حساب المشتقات:
    نفس الحمولة والقناع، بس الواجهة بتخفي النوع. الاختيار ما يمنحش
    فرقًا ولا نسبة."""
    payload = _payload(PROFILE_WITH_WHOLESALE)
    # مستخدم شايف سعر البيع بس في خطة العرض — الحمولة زي ما هي
    visible_only_selling = items_store.item_price_sections(
        {"role": "employee", "company_id": "C1",
         "permissions": {"التكويد": {"معاينة": True}}})
    assert visible_only_selling["coding"] == ["selling_price"]
    stripped = _strip_payload_for_profile(
        {"role": "employee", "company_id": "C1",
         "permissions": {"التكويد": {"معاينة": True}}},
        "coding", dict(payload))
    assert stripped["prices"]["coding"] == {"selling_price": 25.0}
    for key, entry in stripped["price_derived"].items():
        assert _no_derived(entry), key
