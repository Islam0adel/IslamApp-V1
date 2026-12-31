"""الشهر الثابت ٣٠: الشهر الكامل = ٣٠ يومًا مهما كان طوله.

قرار إسلام ٢٠٢٦-١٢-٣٠: مرتب ٦٠٠٠ يفضل ٦٠٠٠ في ٢٨/٢٩/٣٠/٣١، والشهور
الجزئية تفضل بالتقسيم على ٣٠، وخصم الغياب بسقف ٣٠ يومًا.
"""
import pytest

from app.services.hr_salary_calculator import (
    DEFAULT_DAYS_PER_MONTH,
    attendance_days_charged_for,
    pay_days_for,
)


@pytest.mark.parametrize("days_in_month", [28, 29, 30, 31])
def test_complete_month_pays_thirty_days_when_fixed(days_in_month):
    assert pay_days_for(days_in_month, days_in_month, True) == 30.0
    # ٦٠٠٠ ÷ ٣٠ = ٢٠٠ × ٣٠ = ٦٠٠٠
    assert pay_days_for(days_in_month, days_in_month, True) * 200 == 6000.0


@pytest.mark.parametrize("days_in_month", [28, 29, 30, 31])
def test_complete_month_unchanged_when_not_fixed(days_in_month):
    assert pay_days_for(days_in_month, days_in_month, False) == float(
        days_in_month)


def test_partial_month_prorated_on_thirty():
    # تعيين يوم ٢٠ في شهر ٢٨ يومًا → ٩ أيام
    assert pay_days_for(9, 28, True) == 9.0
    # تعيين يوم ٢٠ في شهر ٣١ يومًا → ١٢ يومًا (أقل من ٣٠)
    assert pay_days_for(12, 31, True) == 12.0


def test_absence_alone_capped_at_thirty_days_when_fixed():
    # ١١ يوم غياب × ٣ أيام لكل غياب = ٣٣ → بسقف ٣٠، والتأخير مش موجود
    absence, delay, capped = attendance_days_charged_for(33.0, 0.0, True, 31)
    assert capped is True
    assert absence == float(DEFAULT_DAYS_PER_MONTH)
    assert delay == 0.0
    # ٣٠ يومًا × ٢٠٠ = ٦٠٠٠ = شهر كامل من مرتب ٦٠٠٠
    assert (absence + delay) * 200 == 6000.0
    # من غير الشهر الثابت السقف = أيام الشهر: 33 من 31 → مقصوصة على 31
    assert attendance_days_charged_for(33.0, 0.0, False, 31) == (31.0, 0.0, True)
    # شهر 30 يوم والسويت مقفول: السقف 30
    assert attendance_days_charged_for(33.0, 0.0, False, 30) == (30.0, 0.0, True)
    # أقل من أيام الشهر: مفيش سقف
    assert attendance_days_charged_for(20.0, 0.0, False, 31) == (20.0, 0.0, False)
    # أقل من السقف زي ما هو
    assert attendance_days_charged_for(6.0, 0.0, True, 31) == (6.0, 0.0, False)


def test_delay_alone_capped_at_thirty_days_when_fixed():
    # ١٥ يوم تأخير × ٣ أيام لكل يوم = ٤٥ → بسقف ٣٠
    absence, delay, capped = attendance_days_charged_for(0.0, 45.0, True, 30)
    assert capped is True
    assert absence == 0.0
    assert delay == float(DEFAULT_DAYS_PER_MONTH)
    assert (absence + delay) * 200 == 6000.0


def test_absence_and_delay_capped_together():
    # ١٠ أيام غياب (٣٠ يوم) + ٥ أيام تأخير (١٥ يوم) = ٤٥ → بسقف ٣٠
    absence, delay, capped = attendance_days_charged_for(30.0, 15.0, True, 30)
    assert capped is True
    # التوزيع بنسبة كل بند: ٣٠ × ٣٠/٤٥ = ٢٠ و ١٥ × ٣٠/٤٥ = ١٠
    assert round(absence, 4) == 20.0
    assert round(delay, 4) == 10.0
    assert round((absence + delay) * 200, 2) == 6000.0
    # لو كل بند لوحده كان أقل من السقف، السقف مش بيشتغل
    assert attendance_days_charged_for(30.0, 0.0, True, 30)[2] is False


def test_loans_and_financial_deductions_outside_the_cap():
    # السقف على الحضور بس: سلفة ٢٠٠٠ فوق شهر كامل خصم = صافي -٢٠٠٠
    absence, delay, _ = attendance_days_charged_for(45.0, 0.0, True, 30)
    attendance_deduction = (absence + delay) * 200
    loan = 2000.0
    net = 6000.0 - attendance_deduction - loan
    assert attendance_deduction == 6000.0
    assert net == -2000.0
    assert -net == 2000.0  # debt_remaining
