# backend/tests/test_price_permissions_extra_keys.py
"""مفاتيح نموذج الـ17 مفتاحًا: سقف الشركة، مفتاح التقارير، والمفاتيح الملغاة."""
from app.core import price_permissions_migration as ppm


def test_ceiling_gets_settlement_amounts_key_open():
    ceiling, changed = ppm.upgrade_price_permissions(
        {"تسويات الموردين": {"معاينة": True}}, ceiling=True)
    assert ceiling["تسويات الموردين"]["عرض المبالغ"] is True
    assert ceiling["تسويات الموردين"]["معاينة"] is True
    assert changed > 0


def test_ceiling_gets_reports_cost_key_closed():
    ceiling, _ = ppm.upgrade_price_permissions({}, ceiling=True)
    assert ceiling["التقارير"][ppm.REPORT_COST_KEY] is False


def test_ceiling_keeps_admin_choice_closed():
    ceiling, _ = ppm.upgrade_price_permissions(
        {"تسويات الموردين": {"عرض المبالغ": False}}, ceiling=True)
    assert ceiling["تسويات الموردين"]["عرض المبالغ"] is False


def test_user_with_old_cost_right_gets_reports_key():
    perms = {"المبيعات": {"عرض سعر الجملة": True}}
    upgraded, _ = ppm.upgrade_price_permissions(perms)
    assert upgraded["التقارير"][ppm.REPORT_COST_KEY] is True


def test_user_without_any_cost_right_stays_closed():
    perms = {"المبيعات": {"إضافة": True}}
    upgraded, _ = ppm.upgrade_price_permissions(perms)
    assert upgraded.get("التقارير", {}).get(ppm.REPORT_COST_KEY) is not True


def test_retired_keys_are_dropped_from_stored_maps():
    perms = {
        "المبيعات": {"تعديل الأسعار": True, "عرض سعر الجملة": True},
        "المشتريات": {"عرض نص الجملة": True, "عرض سعر خاص": True},
        "حركة الجرد": {"عرض سعر البيع": True},
        "التكويد": {"سعر الشراء": True},
    }
    upgraded, _ = ppm.upgrade_price_permissions(perms)
    assert "تعديل الأسعار" not in upgraded["المبيعات"]
    assert "عرض نص الجملة" not in upgraded["المشتريات"]
    assert "عرض سعر خاص" not in upgraded["المشتريات"]
    assert "عرض سعر البيع" not in upgraded["حركة الجرد"]
    assert "سعر الشراء" not in upgraded["التكويد"]


def test_users_migration_marker_bumped_so_it_runs_again():
    # v1 كانت بتوقف الترحيل نهائيًا فالمستخدمون ما خدوش المفتاح الجديد
    assert ppm.MIGRATION_MARKER_DOC == "price_permissions_v2"


def test_settlement_amounts_key_written_true_into_user_maps():
    # المفتاح بيتكتب صريح True في مستند كل مستخدم: بعد كده غيابه = مقفول
    upgraded, _ = ppm.upgrade_price_permissions({"تسويات الموردين": {"معاينة": True}})
    assert upgraded["تسويات الموردين"]["عرض المبالغ"] is True
    # ومستخدم مالوش القسم خالص بياخده برضه
    empty_upgraded, _ = ppm.upgrade_price_permissions({})
    assert empty_upgraded["تسويات الموردين"]["عرض المبالغ"] is True


def test_ceiling_false_hides_amounts_even_if_user_doc_lacks_the_key():
    from app.core.permission_policy import effective_permissions
    from app.core.permissions import has_section_permission

    user_doc_without_key = {"تسويات الموردين": {"معاينة": True}}
    ceiling_false = {"تسويات الموردين": {"معاينة": True, "عرض المبالغ": False}}
    ceiling_true = {"تسويات الموردين": {"معاينة": True, "عرض المبالغ": True}}

    closed = effective_permissions(ceiling_false, user_doc_without_key)
    assert "عرض المبالغ" not in closed.get("تسويات الموردين", {})
    assert has_section_permission(
        {"role": "employee", "permissions": closed, "company_policy_active": True},
        "تسويات الموردين", "عرض المبالغ") is False

    opened = effective_permissions(ceiling_true, user_doc_without_key)
    assert "عرض المبالغ" not in opened.get("تسويات الموردين", {})
    # السقف مفتوح لكن مستند المستخدم لسه من غير المفتاح (قبل الترحيل) = مقفول
    assert has_section_permission(
        {"role": "employee", "permissions": opened, "company_policy_active": True},
        "تسويات الموردين", "عرض المبالغ") is False

    migrated = effective_permissions(
        ceiling_true, {"تسويات الموردين": {"معاينة": True, "عرض المبالغ": True}})
    assert has_section_permission(
        {"role": "employee", "permissions": migrated, "company_policy_active": True},
        "تسويات الموردين", "عرض المبالغ") is True


def test_retired_keys_grant_nothing_on_the_server():
    from app.core import items_store
    from app.core.permissions import has_section_permission

    retired_only = {
        "role": "employee",
        "company_code": "C1",
        "permissions": {
            "المبيعات": {"تعديل الأسعار": True},
            "المشتريات": {"عرض نص الجملة": True, "عرض سعر خاص": True},
            "حركة الجرد": {"عرض سعر البيع": True},
            "التكويد": {"سعر الشراء": True},
        },
    }
    # مفيش حق فعلي من المفاتيح الملغاة
    assert has_section_permission(
        retired_only, "المشتريات", "عرض سعر الجملة") is False
    assert has_section_permission(
        retired_only, "حركة الجرد", "عرض سعر الجملة") is False
    assert has_section_permission(
        retired_only, "المبيعات", "تغيير سعر البيع") is False
    # وأسعار الشراء في المشتريات/الجرد مقفولة
    assert "wholesale_price" not in items_store.section_visible_prices(
        "purchases", retired_only)
    assert "wholesale_price" not in items_store.section_visible_prices(
        "inventory", retired_only)
    # سعر البيع في الجرد عام بطبيعته، مش بفضل المفتاح الملغى
    assert "selling_price" in items_store.section_visible_prices(
        "inventory", retired_only)
