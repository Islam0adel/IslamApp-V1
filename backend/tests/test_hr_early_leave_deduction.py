# backend/tests/test_hr_early_leave_deduction.py

"""خصم الانصراف المبكر في حاسبة المرتبات (قرار المالك ٢٠٢٦-١٢-٣٠).

القاعدة: كل يوم حضوره فيه early_leave_minutes > 0 وحالته مش إذن/إجازة
والموظف مش دوام مرن → خصم = دقائق × قيمة الدقيقة، بسقف قيمة يوم واحد.
مفيش سماحية على الانصراف المبكر.
"""

import asyncio

from app.core.models import (
    Employee,
    HRAttendance,
    HREmployeeSettings,
    HRSettings,
)
from app.services.hr_salary_calculator import calculate_salary


class _FakeResult:
    def __init__(self, one=None, many=None):
        self._one = one
        self._many = many if many is not None else []

    def scalar_one_or_none(self):
        return self._one

    def scalars(self):
        return self

    def all(self):
        return self._many


class _FakeSession:
    def __init__(self, results):
        self._results = list(results)

    async def execute(self, stmt):
        if not self._results:
            raise AssertionError("استعلام زيادة عن المتوقع")
        return self._results.pop(0)


def _run(
    *,
    early_minutes=0,
    late=0,
    status="present",
    flexible=False,
    grace=15,
    check_out="17:00",
    work_hours=8,
    month="2026-11",
    date="2026-11-02",
):
    """يشغّل الحاسبة على يوم حضور واحد في شهر ماضي كامل."""
    employee = Employee(
        company_code="01",
        code="E1",
        name="موظف تجريبي",
        branch_code="1",
        salary=9000.0,
        is_deleted=False,
    )
    emp_settings = HREmployeeSettings(
        company_code="01",
        employee_code="E1",
        weekly_vacation_day=None,
        default_check_in="09:00",
        default_check_out="17:00",
        flexible_hours=flexible,
        use_fixed_month_days=True,
        delay_rules={},
        work_hours=work_hours,
    )
    settings = HRSettings(
        company_code="01",
        branch_code="1",
        work_hours_per_day=work_hours,
        late_grace_minutes=grace,
        overtime_multiplier=1.5,
        weekly_vacation_day=None,
    )
    attendance = HRAttendance(
        company_code="01",
        employee_code="E1",
        date=date,
        status=status,
        check_in="09:00",
        check_out=check_out or None,
        late_minutes=late,
        overtime_minutes=0,
        early_leave_minutes=early_minutes,
        is_deleted=False,
    )
    session = _FakeSession([
        _FakeResult(one=employee),
        _FakeResult(one=emp_settings),
        _FakeResult(one=settings),
        _FakeResult(many=[attendance]),
        _FakeResult(many=[]),
        _FakeResult(many=[]),
    ])
    return asyncio.run(calculate_salary(session, "01", "E1", month))


# قيمة الدقيقة: 9000/30 = 300 يومي، /8 ساعات = 37.5 ساعة، /60 = 0.625 دقيقة
MINUTE_RATE = 0.625


def test_early_leave_is_deducted_per_minute():
    report = _run(early_minutes=45)
    expected = round(45 * MINUTE_RATE, 2)
    assert report["early_leave_minutes_total"] == 45
    assert report["early_leave_deduction"] == expected == 28.12


def test_early_leave_has_no_grace():
    """السماحية مالهاش أي علاقة بالانصراف المبكر."""
    tight = _run(early_minutes=45, grace=0)
    wide = _run(early_minutes=45, grace=120)
    assert tight["early_leave_deduction"] == wide["early_leave_deduction"] == 28.12


def test_permission_day_has_no_early_leave_deduction():
    """يوم الإذن بيتخطى بالكامل: مفيش انصراف مبكر، وخصم الإذن زي ما هو."""
    report = _run(early_minutes=45, status="permission")
    assert report["early_leave_deduction"] == 0.0
    assert report["permission_days"] == 1
    # خصم «يوم بإذن» الافتراضي (absence_with_permission = 1) لم يتغيّر
    assert report["permission_deduction"] == 300.0


def test_missing_checkout_has_no_early_leave_deduction():
    report = _run(early_minutes=0, check_out="")
    assert report["early_leave_deduction"] == 0.0


def test_early_leave_is_capped_at_one_day():
    report = _run(early_minutes=100000)
    assert report["early_leave_deduction"] == 300.0  # قيمة يوم واحد


def test_flexible_hours_is_excluded():
    report = _run(early_minutes=45, flexible=True)
    assert report["early_leave_deduction"] == 0.0


def test_grace_zero_is_honored():
    """سماحية صفر إعداد صحيح (قرار إسلام ٢٠٢٦-١٢-٣١) — مش بتتحول ١٥."""
    report = _run(late=15, grace=0)
    assert report["grace_minutes"] == 0
    assert report["late_minutes_total"] == 15
    # شريحة ١١-٣٠ دقيقة = ٠٫٢٥ يوم خصم (قبل السقف؛ الغياب في السيناريو
    # ده لوحده بيعدّي السقف فالمبلغ النهائي بيتوزّع على البندين)
    assert report["delay_deduction_days"] == 0.25
    assert report["attendance_cap_applied"] is True


def test_grace_fifteen_still_ignores_ten_minutes():
    """السماحية ١٥ زي الأول: ١٠ دقايق تأخير مش بتتخصم."""
    report = _run(late=10, grace=15)
    assert report["grace_minutes"] == 15
    assert report["late_minutes_total"] == 0
    assert report["late_deduction"] == 0.0


def test_net_salary_drops_by_exactly_the_deduction():
    without = _run(early_minutes=0)
    with_early = _run(early_minutes=45)
    assert with_early["early_leave_deduction"] == 28.12
    # ٤٥ دقيقة × ٠٫٦٢٥ = ٢٨٫١٢٥: السطر بيظهر ٢٨٫١٢ والصافي بيتقرب لوحده،
    # فالمقارنة بسماحية قرش واحد بدل المساواة الحرفية
    drop = round(without["net_salary"] - with_early["net_salary"], 2)
    assert abs(drop - with_early["early_leave_deduction"]) <= 0.01


def test_late_and_overtime_are_untouched():
    """التأخير والإضافي ما اتغيروش: نفس أرقامهم قبل التعديل."""
    report = _run(early_minutes=45)
    assert report["late_deduction"] == 0.0
    assert report["overtime_bonus"] == 0.0
    assert report["absence_deduction_days"] == 29 * 3


def test_report_exposes_the_grace_minutes_used():
    """الرد بيرجّع فترة السماح الفعلية اللي الحساب استخدمها (من hr_settings)."""
    report = _run(early_minutes=0, grace=25)
    assert report["grace_minutes"] == 25
