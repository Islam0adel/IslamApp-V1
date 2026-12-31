# backend/app/services/hr_salary_calculator.py

"""
حساب الراتب الشهري للموظف

القواعد الجديدة (بناءً على delay_rules من إعدادات الموظف):
- قيمة اليوم = الراتب الأساسي / 30
- قيمة الساعة = قيمة اليوم / ساعات العمل (افتراضي 8)
- الإجازات (official + weekly + vacation) = مدفوعة بدون خصم
- الغياب = خصم حسب delay_rules['absence'] (افتراضي: 3 يوم)
- الغياب بإذن = خصم حسب delay_rules['absence_with_permission'] (افتراضي: 1 يوم)
- التأخير = خصم حسب delay_rules (يُحدد الشريحة من late_minutes)
- الإضافي = (دقائق / 60) × قيمة الساعة × multiplier
"""

from typing import Optional
from datetime import datetime
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.models import (
    Employee,
    HRAttendance,
    HRVacation,
    HRAdjustment,
    HRSettings,
    HREmployeeSettings,
)


# ============================================================
# قيم افتراضية (لو مفيش إعدادات)
# ============================================================

# ثوابت حساب الراتب (ساعات العمل الافتراضية وغيرها)
DEFAULT_WORK_HOURS_PER_DAY = 8.0
DEFAULT_LATE_GRACE_MINUTES = 15
DEFAULT_OVERTIME_MULTIPLIER = 1.5
DEFAULT_WEEKLY_VACATION_DAY = 5  # الجمعة
DEFAULT_DAYS_PER_MONTH = 30


# ============================================================
# ✅ قواعد الخصم الافتراضية للتأخير والغياب
#
# كل قيمة = عدد أيام الخصم
# مثال: delay_15min = 0.25 → خصم ربع يوم
# ============================================================

DEFAULT_DELAY_RULES = {
    'delay_10min': 0.0,                 # حتى 10 دقائق → بدون خصم
    'delay_15min': 0.25,                # 10-30 دقيقة → ربع يوم
    'delay_30min': 0.5,                 # 30-60 دقيقة → نصف يوم
    'delay_60min': 1.0,                 # 60-120 دقيقة → يوم كامل
    'delay_120min': 2.0,                # أكثر من 120 دقيقة → يومان
    'absence': 3.0,                     # غياب بدون إذن → يوم كامل
    'absence_with_permission': 1.0,     # غياب بإذن → نصف يوم
}


# يحوّل وقت HH:MM أو HH:MM:SS إلى دقائق من منتصف الليل (أول جزئين فقط)
def _time_to_minutes(t: str) -> int:
    """يحوّل 'HH:MM' أو 'HH:MM:SS' إلى عدد دقائق من منتصف الليل"""
    if not t:
        return 0
    try:
        parts = t.split(':')
        return int(parts[0]) * 60 + int(parts[1])
    except (ValueError, IndexError, AttributeError):
        return 0


# ============================================================
# Helper: تحديد أيام الخصم من دقائق التأخير
# ============================================================


# يحسب أيام خصم التأخير حسب دقائق التأخير وقواعد الشركة
def _get_delay_deduction_days(late_minutes: int, rules: dict) -> float:
    """
    يرجع عدد أيام الخصم حسب دقائق التأخير

    الشرائح:
    - 0-10 دقيقة     → delay_10min
    - 11-30 دقيقة    → delay_15min
    - 31-60 دقيقة    → delay_30min
    - 61-120 دقيقة   → delay_60min
    - أكثر من 120    → delay_120min
    """
    if late_minutes <= 10:
        return float(rules.get('delay_10min', 0.0))
    elif late_minutes <= 30:
        return float(rules.get('delay_15min', 0.25))
    elif late_minutes <= 60:
        return float(rules.get('delay_30min', 0.5))
    elif late_minutes <= 120:
        return float(rules.get('delay_60min', 1.0))
    else:
        return float(rules.get('delay_120min', 2.0))


# ============================================================
# Helper: جلب إعدادات HR
# ============================================================


# يجيب إعدادات الموارد البشرية للشركة أو الموظف
async def _get_settings(
    db: AsyncSession,
    company_code: str,
    branch_code: Optional[str] = None,
) -> dict:
    """
    يجيب إعدادات HR:
    - الأول: إعدادات الفرع (لو موجودة)
    - الثاني: إعدادات الشركة (branch_code = null)
    - الثالث: القيم الافتراضية
    """

    # 1) إعدادات الفرع
    if branch_code:
        stmt = select(HRSettings).where(
            HRSettings.company_code == company_code,
            HRSettings.branch_code == branch_code,
        )
        result = await db.execute(stmt)
        settings = result.scalar_one_or_none()
        if settings:
            return {
                # صفر سماحية قيمة صحيحة (قرار إسلام ٢٠٢٦-١٢-٣١): بنفرّق بين
                # «مفيش إعداد» (None) و«السماحية صفر»
                'grace_minutes': (
                    settings.late_grace_minutes
                    if settings.late_grace_minutes is not None
                    else DEFAULT_LATE_GRACE_MINUTES),
                'overtime_multiplier': settings.overtime_multiplier or DEFAULT_OVERTIME_MULTIPLIER,
                'weekly_vacation_day': settings.weekly_vacation_day if settings.weekly_vacation_day is not None else DEFAULT_WEEKLY_VACATION_DAY,
            }

    # 2) إعدادات الشركة
    stmt = select(HRSettings).where(
        HRSettings.company_code == company_code,
        HRSettings.branch_code.is_(None),
    )
    result = await db.execute(stmt)
    settings = result.scalar_one_or_none()
    if settings:
        return {
            # صفر سماحية قيمة صحيحة (قرار إسلام ٢٠٢٦-١٢-٣١): بنفرّق بين
            # «مفيش إعداد» (None) و«السماحية صفر»
            'grace_minutes': (
                settings.late_grace_minutes
                if settings.late_grace_minutes is not None
                else DEFAULT_LATE_GRACE_MINUTES),
            'overtime_multiplier': settings.overtime_multiplier or DEFAULT_OVERTIME_MULTIPLIER,
            'weekly_vacation_day': settings.weekly_vacation_day if settings.weekly_vacation_day is not None else DEFAULT_WEEKLY_VACATION_DAY,
        }

    # 3) افتراضي
    return {
        'grace_minutes': DEFAULT_LATE_GRACE_MINUTES,
        'overtime_multiplier': DEFAULT_OVERTIME_MULTIPLIER,
        'weekly_vacation_day': DEFAULT_WEEKLY_VACATION_DAY,
    }


# ============================================================
# Helper: عدد أيام الشهر
# ============================================================


# يرجّع عدد أيام الشهر من نص YYYY-MM
def _days_in_month(month: str) -> int:
    """month = 'YYYY-MM' → عدد أيام الشهر"""
    parts = month.split('-')
    year = int(parts[0])
    m = int(parts[1])
    if m == 12:
        nxt = datetime(year + 1, 1, 1)
    else:
        nxt = datetime(year, m + 1, 1)
    cur = datetime(year, m, 1)
    return (nxt - cur).days


# ============================================================
# Helper: هل التاريخ إجازة أسبوعية؟
# ============================================================


# يحدد هل التاريخ يوافق يوم الإجازة الأسبوعية
def _is_weekly_vacation(date_str: str, weekly_day: int) -> bool:
    """
    date_str = 'YYYY-MM-DD'
    weekly_day = 0 (الأحد) ... 5 (الجمعة) ... 6 (السبت)
    """
    try:
        dt = datetime.strptime(date_str, '%Y-%m-%d')
        py_day = dt.weekday()  # 0=Mon
        our_day = (py_day + 1) % 7  # 0=Sun
        return our_day == weekly_day
    except (ValueError, TypeError):
        return False


# ============================================================
# الدالة الرئيسية: حساب الراتب
# ============================================================


# يحسب راتب الموظف الشهري من الحضور والإجازات والتسويات
def pay_days_for(elapsed_days: int, days_in_month: int,
                 use_fixed_month_days: bool) -> float:
    """عدد الأيام المدفوعة في الشهر.

    الشهر الثابت ٣٠ (قرار إسلام ٢٠٢٦-١٢-٣٠): الشهر الكامل = ٣٠ يومًا مهما
    كان طوله (٢٨/٢٩/٣٠/٣١)، فمرتب ٦٠٠٠ يفضل ٦٠٠٠. الشهور الجزئية بتفضل
    بالتقسيم على ٣٠ زي ما هي.
    """
    if not use_fixed_month_days:
        return float(elapsed_days)
    if elapsed_days >= days_in_month:
        return float(DEFAULT_DAYS_PER_MONTH)
    return float(min(elapsed_days, DEFAULT_DAYS_PER_MONTH))


def attendance_days_charged_for(absence_days: float, delay_days: float,
                                use_fixed_month_days: bool,
                                days_in_month: int):
    """أيام خصم الحضور بعد السقف — السقف شهر واحد على (الغياب + التأخير).

    السقف شغال سواء الشهر الثابت مفعّل أو لأ (قرار إسلام ٢٠٢٦-١٢-٣١):
    مع الشهر الثابت السقف ٣٠ يومًا، ومن غيره السقف أيام الشهر نفسها.
    السقف بيتطبق على مجموع البندين مع بعض، مش كل واحد لوحده، وبيتوزع
    بنسبة كل بند من الإجمالي عشان السطرين يفضلوا ظاهرين.
    بيرجع (أيام الغياب المحسوبة، أيام التأخير المحسوبة، هل السقف اشتغل).
    """
    cap = float(DEFAULT_DAYS_PER_MONTH if use_fixed_month_days
                else days_in_month)
    total = float(absence_days) + float(delay_days)
    if total <= cap:
        return float(absence_days), float(delay_days), False
    factor = cap / total
    return (float(absence_days) * factor, float(delay_days) * factor, True)


async def calculate_salary(
    db: AsyncSession,
    company_code: str,
    employee_code: str,
    month: str,  # "YYYY-MM"
) -> dict:
    """
    يحسب راتب موظف في شهر معين

    Returns:
        dict يحتوي على كل التفاصيل + البنود
    """

    # ============================================================
    # 1) الموظف
    # ============================================================
    stmt = select(Employee).where(
        Employee.company_code == company_code,
        Employee.code == employee_code,
        Employee.is_deleted.is_(False),
    )
    result = await db.execute(stmt)
    employee = result.scalar_one_or_none()

    if not employee:
        raise ValueError(f"الموظف [{employee_code}] غير موجود")

    base_salary = employee.salary or 0.0
    branch_code = employee.branch_code or "1"

    # ============================================================
    # 2) إعدادات الموظف
    # ============================================================
    stmt = select(HREmployeeSettings).where(
        HREmployeeSettings.company_code == company_code,
        HREmployeeSettings.employee_code == employee_code,
    )
    result = await db.execute(stmt)
    emp_settings = result.scalar_one_or_none()

    # القيم الافتراضية
    weekly_day = emp_settings.weekly_vacation_day if emp_settings else None
    # ⭐ الإجازة الأسبوعية تُحسب من تاريخ إقرارها فقط (لا أثر رجعي)
    _wvf = getattr(emp_settings, 'weekly_vacation_from', None) if emp_settings else None
    weekly_from_str = None
    if _wvf is not None:
        weekly_from_str = (_wvf.date() if hasattr(_wvf, 'date') else _wvf).strftime('%Y-%m-%d')
    default_check_in = emp_settings.default_check_in if emp_settings else "09:00"
    default_check_out = emp_settings.default_check_out if emp_settings else "17:00"
    flexible_hours = emp_settings.flexible_hours if emp_settings else False
    # ⭐ ساعات العمل اليومية من إعداد الموظف (٩ افتراضيًا) — المصدر الوحيد
    emp_work_hours = (
        emp_settings.work_hours
        if emp_settings is not None and emp_settings.work_hours
        else 9
    )
        # ⭐ جديد: هل الشهر ثابت 30 يوم؟
    use_fixed_month_days = (
        emp_settings.use_fixed_month_days
        if emp_settings
        else True
    )

    # ✅ قواعد التأخير من إعدادات الموظف (مع defaults)
    delay_rules = dict(DEFAULT_DELAY_RULES)
    if emp_settings and isinstance(emp_settings.delay_rules, dict):
        for k, v in emp_settings.delay_rules.items():
            if isinstance(v, (int, float)):
                delay_rules[k] = float(v)

    # ============================================================
    # 3) إعدادات HR العامة
    # ============================================================
    settings = await _get_settings(db, company_code, branch_code)
    # ⭐ المدة من إعداد الموظف (اتحطت فوق)، مش من إعداد الشركة القديم
    work_hours = emp_work_hours
    grace_minutes = settings['grace_minutes']
    overtime_multiplier = settings['overtime_multiplier']
    weekly_vacation_day = settings['weekly_vacation_day']

       # ============================================================
    # 4) الحسابات الأساسية
    # ============================================================
    days_in_month = _days_in_month(month)

    # ⭐ فترة العمل داخل الشهر: من تاريخ التعيين لتاريخ ترك العمل.
    # الموظف لا يُحسب غياب قبل تعيينه ولا بعد تركه.
    month_first_date = datetime.strptime(f"{month}-01", '%Y-%m-%d').date()
    month_last_date = datetime(
        month_first_date.year, month_first_date.month, days_in_month
    ).date()

    window_start = month_first_date
    window_end = month_last_date
    if employee.hire_date is not None:
        _hire = employee.hire_date.date() if hasattr(employee.hire_date, 'date') else employee.hire_date
        if _hire > window_start:
            window_start = _hire
    if employee.end_date is not None:
        _end = employee.end_date.date() if hasattr(employee.end_date, 'date') else employee.end_date
        if _end < window_end:
            window_end = _end

    outside_employment = window_end < window_start
    window_days = 0 if outside_employment else (window_end - window_start).days + 1

    # ⭐ daily_rate حسب إعداد الموظف
    if use_fixed_month_days:
        daily_rate = base_salary / DEFAULT_DAYS_PER_MONTH  # 30
    else:
        daily_rate = base_salary / days_in_month if days_in_month > 0 else 0

    hourly_rate = daily_rate / work_hours if work_hours > 0 else 0
    minute_rate = hourly_rate / 60

    # ⭐ حساب الأيام اللي عدّت من الشهر
    today = datetime.now().date()
    selected_month_first = datetime.strptime(
        f"{month}-01", '%Y-%m-%d'
    ).date()
    selected_month_last = datetime(
        selected_month_first.year,
        selected_month_first.month,
        days_in_month,
    ).date()

    if outside_employment:
        elapsed_days = 0
    else:
        _eff_end = min(selected_month_last, window_end)
        if today < window_start:
            elapsed_days = 0
        elif today > _eff_end:
            elapsed_days = window_days
        else:
            elapsed_days = (today - window_start).days + 1

    # ============================================================
    # 5) حضور الشهر
    # ============================================================
    stmt = select(HRAttendance).where(
        HRAttendance.company_code == company_code,
        HRAttendance.employee_code == employee_code,
        HRAttendance.date.like(f"{month}-%"),
        HRAttendance.is_deleted.is_(False),
    )
    result = await db.execute(stmt)
    attendance_docs = result.scalars().all()

    attendance_by_date = {a.date: a for a in attendance_docs}

    # ============================================================
    # 6) إجازات الشهر (رسمية + أسبوعية + موظف)
    # ============================================================
    stmt = select(HRVacation).where(
        HRVacation.company_code == company_code,
        HRVacation.date.like(f"{month}-%"),
        HRVacation.is_deleted.is_(False),
    )
    result = await db.execute(stmt)
    vacation_docs = result.scalars().all()

    applicable_vacations = set()
    for v in vacation_docs:
        if v.employee_code is not None:
            if v.employee_code == employee_code:
                applicable_vacations.add(v.date)
        elif v.branch_code is not None:
            if v.branch_code == branch_code:
                applicable_vacations.add(v.date)
        else:
            applicable_vacations.add(v.date)

    # ============================================================
    # 7) حساب الحضور والغياب (بناءً على delay_rules)
    # ============================================================
    present_days = 0
    absent_days = 0
    vacation_days = 0
    permission_days = 0
    total_late_minutes = 0
    total_early_leave_minutes = 0
    total_overtime_minutes = 0
    # ⭐ جديد: عدد الأيام المستقبلية (لسه ما جاتش)
    future_days = 0

    # ✅ عدادات أيام الخصم
    delay_deduction_days = 0.0
    absence_deduction_days = 0.0
    permission_deduction_days = 0.0

    # ✅ خصم الانصراف المبكر (قرار المالك ٢٠٢٦-١٢-٣٠): دقيقة بدقيقة،
    # بلا سماحية، بسقف قيمة يوم واحد في اليوم الواحد. يوم الإذن
    # (permission) والإجازة والغياب بيتخطوا قبل الوصول هنا، والمرن مستثنى.
    early_leave_deduction_total = 0.0

    attendance_details = []

    for day_num in range(1, days_in_month + 1):
        date_str = f"{month}-{day_num:02d}"

        try:
            _loop_day = datetime.strptime(date_str, '%Y-%m-%d').date()
        except (ValueError, TypeError):
            _loop_day = None

        # يوم خارج فترة العمل: مش غياب ومش إجازة
        if outside_employment or (
            _loop_day is not None
            and (_loop_day < window_start or _loop_day > window_end)
        ):
            attendance_details.append({
                'date': date_str, 'status': 'outside',
                'note': 'خارج فترة العمل', 'check_in': None, 'check_out': None,
                'late_minutes': 0, 'overtime_minutes': 0,
                'deduction_days': 0.0,
            })
            continue

        is_weekly = (
            _is_weekly_vacation(date_str, weekly_day)
            and (weekly_from_str is None or date_str >= weekly_from_str)
        ) if weekly_day is not None else False
        is_vacation = date_str in applicable_vacations
        att = attendance_by_date.get(date_str)

        try:
            day_date = datetime.strptime(date_str, '%Y-%m-%d').date()
            today_date = datetime.now().date()
            is_future = day_date > today_date
        except (ValueError, TypeError):
            is_future = False

        # ====================================================
        # ✅ الأولوية: سجل الحضور أولاً (حتى لو يوم إجازة)
        # ====================================================
        if att is not None:

            # إجازة مسجلة يدويًا
            if att.status == 'vacation':
                vacation_days += 1
                attendance_details.append({
                    'date': date_str, 'status': 'vacation',
                    'note': 'إجازة', 'check_in': None, 'check_out': None,
                    'late_minutes': 0, 'overtime_minutes': 0,
                    'deduction_days': 0.0,
                })
                continue

            # غياب مسجل
            if att.status == 'absent':
                absent_days += 1
                deduction = float(delay_rules.get('absence', 3.0))
                absence_deduction_days += deduction
                attendance_details.append({
                    'date': date_str, 'status': 'absent',
                    'note': att.notes or 'غياب',
                    'check_in': None, 'check_out': None,
                    'late_minutes': 0, 'overtime_minutes': 0,
                    'deduction_days': deduction,
                })
                continue

            # إذن (غياب بإذن)
            if att.status == 'permission':
                permission_days += 1
                present_days += 1
                deduction = float(delay_rules.get('absence_with_permission', 1.0))
                permission_deduction_days += deduction
                attendance_details.append({
                    'date': date_str, 'status': 'permission',
                    'note': att.notes or 'إذن',
                    'check_in': att.check_in, 'check_out': att.check_out,
                    'late_minutes': 0, 'overtime_minutes': 0,
                    'deduction_days': deduction,
                })
                continue

            # ====================================================
            # ✅ حاضر / متأخر
            # ====================================================
            present_days += 1
            late = 0
            overtime_min = 0
            early_leave = (att.early_leave_minutes or 0)

            if flexible_hours:
                # مرونة: الإضافي فقط لو worked > required
                # (لا يوجد تأخير في حالة المرونة)
                if att.check_in and att.check_out:
                    in_min = _time_to_minutes(att.check_in)
                    out_min = _time_to_minutes(att.check_out)
                    # ⭐ خروج بعد منتصف الليل يُقرأ في اليوم التالي
                    if out_min <= in_min:
                        out_min += 24 * 60
                    worked_min = out_min - in_min
                    required_min = round(work_hours * 60)  # تقريب زي الفرونت (workHours*60).round()

                    if worked_min > required_min:
                        overtime_min = worked_min - required_min
                    # else: late = 0, overtime_min = 0
            else:
                # دوام ثابت
                late = att.late_minutes or 0
                overtime_min = att.overtime_minutes or 0
                if late <= grace_minutes:
                    late = 0

            total_late_minutes += late
            total_early_leave_minutes += early_leave
            total_overtime_minutes += overtime_min

            # خصم الانصراف المبكر: الدقائق المخزّنة × قيمة الدقيقة،
            # وبسقف قيمة يوم واحد. مفيش سماحية، والمرن مستثنى.
            if not flexible_hours and early_leave > 0:
                _early_amount = early_leave * minute_rate
                if _early_amount > daily_rate:
                    _early_amount = daily_rate
                early_leave_deduction_total += _early_amount

            delay_deduction = 0.0
            if late > 0:
                delay_deduction = _get_delay_deduction_days(late, delay_rules)
                delay_deduction_days += delay_deduction

            note_suffix = ' (عمل في يوم إجازة)' if (is_weekly or is_vacation) else ''
            attendance_details.append({
                'date': date_str,
                'status': att.status,
                'note': (att.notes or '') + note_suffix,
                'check_in': att.check_in,
                'check_out': att.check_out,
                'late_minutes': late,
                'overtime_minutes': overtime_min,
                'deduction_days': delay_deduction,
            })
            continue

        # ====================================================
        # مفيش سجل حضور
        # ====================================================
        if is_future:
            future_days += 1
            attendance_details.append({
                'date': date_str, 'status': 'future',
                'note': 'لم يأتِ بعد', 'check_in': None, 'check_out': None,
                'late_minutes': 0, 'overtime_minutes': 0,
                'deduction_days': 0.0,
            })
            continue

        if is_weekly or is_vacation:
            vacation_days += 1
            attendance_details.append({
                'date': date_str, 'status': 'vacation',
                'note': 'إجازة أسبوعية' if is_weekly else 'إجازة رسمية',
                'check_in': None, 'check_out': None,
                'late_minutes': 0, 'overtime_minutes': 0,
                'deduction_days': 0.0,
            })
            continue

        # غياب (بدون سجل + يوم ماضي + مفيش إجازة)
        absent_days += 1
        deduction = float(delay_rules.get('absence', 3.0))
        absence_deduction_days += deduction
        attendance_details.append({
            'date': date_str, 'status': 'absent',
            'note': 'بدون سجل', 'check_in': None, 'check_out': None,
            'late_minutes': 0, 'overtime_minutes': 0,
            'deduction_days': deduction,
        })

    # ============================================================
    # 8) حساب البنود المالية (بناءً على الأيام)
    # ============================================================
    # خصم الغياب بسقف ٣٠ يومًا لما الشهر ثابت ٣٠ (قرار إسلام ٢٠٢٦-١٢-٣٠)
    attendance_cap_days = float(DEFAULT_DAYS_PER_MONTH
                                if use_fixed_month_days else days_in_month)
    absence_days_charged, delay_days_charged, attendance_cap_applied = (
        attendance_days_charged_for(
            absence_deduction_days, delay_deduction_days,
            use_fixed_month_days, days_in_month))
    absence_deduction = absence_days_charged * daily_rate
    permission_deduction = permission_deduction_days * daily_rate
    delay_deduction = delay_days_charged * daily_rate
    overtime_bonus = total_overtime_minutes * minute_rate * overtime_multiplier

    # خصم الانصراف المبكر (قرار المالك ٢٠٢٦-١٢-٣٠)
    early_leave_deduction = early_leave_deduction_total

    # ============================================================
    # 9) التسويات (مكافآت / خصومات / سلف)
    # ============================================================
    stmt = select(HRAdjustment).where(
        HRAdjustment.company_code == company_code,
        HRAdjustment.employee_code == employee_code,
        HRAdjustment.month == month,
        HRAdjustment.is_deleted.is_(False),
    )
    result = await db.execute(stmt)
    adjustments = result.scalars().all()

    bonuses_total = 0.0
    deductions_total = 0.0
    loans_total = 0.0

    adjustment_lines = []

    for adj in adjustments:
        amount = adj.amount or 0.0
        if adj.type == 'bonus':
            bonuses_total += amount
            adjustment_lines.append({
                'type': 'bonus',
                'label': f"مكافأة{': ' + adj.reason if adj.reason else ''}",
                'amount': amount,
            })
        elif adj.type == 'deduction':
            deductions_total += amount
            adjustment_lines.append({
                'type': 'deduction',
                'label': f"خصم{': ' + adj.reason if adj.reason else ''}",
                'amount': -amount,
            })
        elif adj.type == 'loan':
            loans_total += amount
            label = "قسط سلفة"
            if adj.installment_ref:
                label += f" ({adj.installment_ref})"
            if adj.reason:
                label += f" - {adj.reason}"
            adjustment_lines.append({
                'type': 'loan',
                'label': label,
                'amount': -amount,
            })

    # ============================================================
    # 10) صافي الراتب
    # ============================================================
    # ⭐ الشهر الثابت ٣٠ (قرار إسلام ٢٠٢٦-١٢-٣٠): الشهر الكامل = ٣٠ يومًا
    # مهما كان طوله (٢٨/٢٩/٣٠/٣١)، فمرتب ٦٠٠٠ يفضل ٦٠٠٠. الشهور الجزئية
    # (تعيين/ترك في نص الشهر) بتفضل بالتقسيم على ٣٠ زي ما هي.
    base_pay = pay_days_for(
        elapsed_days, days_in_month, use_fixed_month_days) * daily_rate

    net_salary = (
        base_pay
        - absence_deduction
        - permission_deduction
        - delay_deduction
        - early_leave_deduction
        - deductions_total
        - loans_total
        + overtime_bonus
        + bonuses_total
    )

    # # لو الصافي سالب، نخليه صفر
    # if net_salary < 0:
    #     net_salary = 0.0

    # ============================================================
    # 11) النتيجة النهائية
    # ============================================================
    return {
        'company_code': company_code,
        'branch_code': branch_code,
        'employee_code': employee_code,
        'employee_name': employee.name,
        'month': month,

        # الإعدادات
        'flexible_hours': flexible_hours,
        'default_check_in': default_check_in,
        'default_check_out': default_check_out,
        'weekly_vacation_day': weekly_day,
        'use_fixed_month_days': use_fixed_month_days,

        # الحضور
        'base_salary': round(base_salary, 2),
        'work_days': days_in_month,
        'elapsed_days': elapsed_days,     # ⭐ جديد
        'outside_employment': outside_employment,
        'window_start': window_start.strftime('%Y-%m-%d') if not outside_employment else None,
        'window_end': window_end.strftime('%Y-%m-%d') if not outside_employment else None,
        'window_days': window_days,
        'present_days': present_days,
        'absent_days': absent_days,
        'vacation_days': vacation_days,
        'future_days': future_days,       # ⭐ جديد
        'absent_days': absent_days,
        'vacation_days': vacation_days,
        'future_days': future_days,
        'permission_days': permission_days,
        'late_minutes_total': total_late_minutes,
        'overtime_minutes_total': total_overtime_minutes,
        'early_leave_minutes_total': total_early_leave_minutes,

        # ✅ أيام الخصم (جديد)
        'absence_deduction_days': round(absence_deduction_days, 2),
        'delay_deduction_days': round(delay_deduction_days, 2),
        'permission_deduction_days': round(permission_deduction_days, 2),
        # سقف خصم الحضور (غياب + تأخير مجموعين)
        'attendance_deduction_days_raw': round(
            absence_deduction_days + delay_deduction_days, 2),
        'attendance_deduction_days_charged': round(
            absence_days_charged + delay_days_charged, 2),
        'attendance_cap_days': attendance_cap_days,
        'attendance_cap_applied': attendance_cap_applied,

        # البنود المالية
        'base_pay': round(base_pay, 2),
        'absence_deduction': round(absence_deduction, 2),
        'permission_deduction': round(permission_deduction, 2),
        'late_deduction': round(delay_deduction, 2),
        'early_leave_deduction': round(early_leave_deduction, 2),
        'overtime_bonus': round(overtime_bonus, 2),

        'bonuses_total': round(bonuses_total, 2),
        'deductions_total': round(deductions_total, 2),
        'loans_total': round(loans_total, 2),

         'net_salary': round(net_salary, 2),
        'debt_remaining': round(max(0.0, -net_salary), 2),  # ⭐ جديد

        # التفاصيل
        'adjustment_lines': adjustment_lines,
        'attendance_details': attendance_details,

        # ✅ قواعد التأخير المستخدمة (للمراجعة)
        'delay_rules': delay_rules,

        # فترة السماح الفعلية اللي الحساب استخدمها (من hr_settings) —
        # بترجع للعميل عشان حسابه المحلي يستخدم نفس الرقم أوفلاين.
        'grace_minutes': grace_minutes,
    }
