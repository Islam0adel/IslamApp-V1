# backend/tests/test_hr_salary_time_and_flex.py

"""
تستات الإصلاحين في حاسبة المرتبات:
1) قراءة الوقت بصيغة "HH:MM:SS" (كانت بترجع صفر).
2) تقريب ساعات المرونة للدقائق (round بدل int) لمطابقة الفرونت.
"""

import asyncio

from app.core.models import (
    Employee,
    HRAttendance,
    HREmployeeSettings,
    HRSettings,
)
from app.services.hr_salary_calculator import _time_to_minutes, calculate_salary


# ============================================================
# أدوات مساعدة: جلسة قاعدة بيانات وهمية بردود متتالية
# ============================================================


# نتيجة استعلام وهمية بنفس الواجهة اللي الحاسبة بتستخدمها
class _FakeResult:
    def __init__(self, one=None, many=None):
        self._one = one
        self._many = many if many is not None else []

    # بترجع صف واحد أو None
    def scalar_one_or_none(self):
        return self._one

    # بترجع القايمة نفسها كـ scalars
    def scalars(self):
        return self

    # كل الصفوف
    def all(self):
        return self._many


# جلسة وهمية بترجع النتائج بالترتيب اللي الحاسبة بتستعلم بيه
class _FakeSession:
    def __init__(self, results):
        self._results = list(results)

    async def execute(self, stmt):
        if not self._results:
            raise AssertionError("استعلام زيادة عن المتوقع")
        return self._results.pop(0)


# يبني جلسة فيها موظف واحد ويوم حضور واحد
def _session(
    check_in,
    check_out,
    work_hours,
    flexible=True,
    late_minutes=0,
    date="2026-11-02",
    month="2026-11",
):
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
        # ⭐ ساعات العمل بقت من إعداد الموظف (مش إعداد الشركة القديم)
        work_hours=work_hours,
    )
    settings = HRSettings(
        company_code="01",
        branch_code="1",
        work_hours_per_day=work_hours,
        late_grace_minutes=15,
        overtime_multiplier=1.5,
        weekly_vacation_day=None,
    )
    attendance = HRAttendance(
        company_code="01",
        employee_code="E1",
        date=date,
        status="present",
        check_in=check_in,
        check_out=check_out,
        late_minutes=late_minutes,
        overtime_minutes=0,
        early_leave_minutes=0,
        is_deleted=False,
    )
    return _FakeSession([
        _FakeResult(one=employee),
        _FakeResult(one=emp_settings),
        _FakeResult(one=settings),
        _FakeResult(many=[attendance]),
        _FakeResult(many=[]),
        _FakeResult(many=[]),
    ]), month, date


# يشغّل الحاسبة على الجلسة الوهمية
def _run(session, month):
    return asyncio.run(
        calculate_salary(session, "01", "E1", month)
    )


# ============================================================
# 1) قراءة الوقت
# ============================================================


# يحوّل HH:MM زي الأول
def test_time_to_minutes_hh_mm():
    assert _time_to_minutes("09:00") == 540
    assert _time_to_minutes("17:30") == 1050
    assert _time_to_minutes("00:00") == 0


# يحوّل HH:MM:SS بأول جزئين بس (ده الإصلاح)
def test_time_to_minutes_hh_mm_ss():
    assert _time_to_minutes("09:00:00") == 540
    assert _time_to_minutes("17:30:00") == 1050
    assert _time_to_minutes("09:00:00.123") == 540


# القيم الفاضية أو التالفة بترجع صفر من غير استثناء
def test_time_to_minutes_bad_input():
    assert _time_to_minutes("") == 0
    assert _time_to_minutes(None) == 0
    assert _time_to_minutes("bad") == 0
    assert _time_to_minutes("9") == 0


# ============================================================
# 2) الإضافي في وضع المرونة
# ============================================================


# وقت بصيغة HH:MM:SS بيتحسب صح في الإضافي (كان بيطلع صفر)
def test_flex_overtime_with_seconds_format():
    session, month, date = _session("08:00:00", "17:00:00", 8.0)
    result = _run(session, month)

    assert result["overtime_minutes_total"] == 60
    detail = next(d for d in result["attendance_details"] if d["date"] == date)
    assert detail["overtime_minutes"] == 60


# ساعات عمل بكسر: الدقائق المطلوبة بتتقرّب (8.33*60 = 499.8 → 500)
def test_flex_required_minutes_rounded():
    session, month, date = _session("08:00", "16:30", 8.33)
    result = _run(session, month)

    # 510 - 500 = 10 (لو كانت int كانت هتبقى 510 - 499 = 11)
    assert result["overtime_minutes_total"] == 10


# الفرق بيظهر كمان لما المتوقع يتساوي المطلوب بالضبط
def test_flex_exact_required_minutes_no_overtime():
    session, month, date = _session("08:00:00", "16:20:00", 8.33)
    result = _run(session, month)

    # 500 - 500 = 0 (لو كانت int كانت هتبقى 500 - 499 = 1)
    assert result["overtime_minutes_total"] == 0


# الشغل أقل من المطلوب مفيش إضافي ولا سالب
def test_flex_less_than_required():
    session, month, date = _session("09:00:00", "15:00:00", 8.0)
    result = _run(session, month)

    assert result["overtime_minutes_total"] == 0


# ============================================================
# 3) دوام ثابت: مفيش تغيير في الحساب
# ============================================================


# التأخير في الدوام الثابت لسه بيخصم ربع يوم عند 20 دقيقة
def test_fixed_hours_delay_unchanged():
    session, month, date = _session(
        "09:20", "17:00", 8.0, flexible=False, late_minutes=20
    )
    result = _run(session, month)

    assert result["late_minutes_total"] == 20
    assert result["delay_deduction_days"] == 0.25
    assert result["overtime_minutes_total"] == 0


# ============================================================
# 3) الإصلاحات الجديدة (٢٥ ديسمبر): +١٤٤٠ وساعات الموظف وأجر الإضافي
# ============================================================


# وردية ليلية مرنة: خروج بعد منتصف الليل بيتقرأ في اليوم التالي
def test_flex_night_shift_reads_after_midnight():
    # ٤ العصر → ١:٣٠ بعد منتصف الليل، وساعات العمل ٩ → ٩ ساعات = ١:٠٠
    session, month, date = _session("16:00", "01:30", 9.0)
    result = _run(session, month)
    assert result["overtime_minutes_total"] == 30


# وردية ليلية مرنة بالظبط على نهاية اليوم = صفر إضافي (مش سالب)
def test_flex_night_shift_exact_no_overtime():
    session, month, date = _session("16:00", "01:00", 9.0)
    result = _run(session, month)
    assert result["overtime_minutes_total"] == 0


# أجر الإضافة بيتحسب على ٩ ساعات (مش ٨): ٣٠٠ جنيه يومية، ٩٠ دقيقة
def test_overtime_bonus_uses_employee_work_hours():
    session, month, date = _session("09:00", "19:30", 9.0)
    result = _run(session, month)

    assert result["overtime_minutes_total"] == 90
    # ٩٠ × (٣٠٠ ÷ ٩ ÷ ٦٠) × ١.٥ = ٧٥.٠
    assert round(result["overtime_bonus"], 2) == 75.0
