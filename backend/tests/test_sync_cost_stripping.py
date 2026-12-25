"""البث: موظف بلا حق تكلفة مايوصلهوش أي سعر ولا أي عمود مشتق منه."""
from app.core import sync

NO_COST = {
    "role": "employee", "company_code": "C1",
    "permissions": {"التكويد": {"اضافة صنف": True}},
}
COST_HOLDER = {
    "role": "employee", "company_code": "C1",
    "permissions": {"التكويد": {"اضافة صنف": True, "عرض سعر الجملة": True}},
}

DERIVED = (
    "price_diff", "margin_percent",
    "half_wholesale_diff", "half_wholesale_pct",
    "offer_diff", "offer_pct",
)
PRICES = ("wholesale_price", "half_wholesale_price", "offer_price",
          "profit_margin", "profit_percent")

PAYLOAD = {
    "type": "coding", "action": "update", "category": "items",
    "code": "P1", "name": "صنف", "selling_price": 100.0,
    "wholesale_price": 80.0, "half_wholesale_price": 90.0,
    "offer_price": 85.0, "profit_margin": 20.0, "profit_percent": 20.0,
    "price_diff": 20.0, "margin_percent": 20.0,
    "half_wholesale_diff": 10.0, "half_wholesale_pct": 11.11,
    "offer_diff": 15.0, "offer_pct": 15.0,
}


def test_all_derived_columns_are_covered_by_the_strip_list():
    """كل الأعمدة المشتقة الستة في قائمة الحجب (regression guard)."""
    for field in DERIVED:
        assert field in sync._COST_FIELDS


def test_employee_without_cost_right_gets_no_price_or_derived_field():
    out = sync._strip_payload_for_profile(NO_COST, "coding", dict(PAYLOAD))
    for field in DERIVED + PRICES:
        assert field not in out, field
    # البيانات غير المحمية تفضل زي ما هي
    assert out["code"] == "P1"
    assert out["selling_price"] == 100.0


def test_cost_holder_still_gets_every_field():
    out = sync._strip_payload_for_profile(
        COST_HOLDER, "coding", dict(PAYLOAD))
    for field in DERIVED + PRICES:
        assert out[field] == PAYLOAD[field], field
