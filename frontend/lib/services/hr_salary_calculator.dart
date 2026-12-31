// frontend/lib/services/hr_salary_calculator.dart

import '../core/hr_constants.dart';
import '../models/hr_models.dart';
import 'hr_shift_math.dart';

// استثناء واضح لصيغة شهر غلط في حاسبة الرواتب
/// بيتوقف قبل أي حساب لو الشهر مش بصيغة "YYYY-MM"
///
/// بدل FormatException غامضة من DateTime.parse('$month-01')،
/// والرسالة عربية ومفهومة وبتوضح القيمة اللي وصلت.
class HRInvalidMonthException implements Exception {
  final String month;

  HRInvalidMonthException(this.month);

  @override
  String toString() =>
      'صيغة الشهر غير صحيحة: "$month" (المطلوب YYYY-MM والشهر من 01 إلى 12)';
}

// حاسبة الراتب الشهري (نسخة Dart مطابقة لحاسبة الخادم)
/// حاسبة الراتب الشهري (نسخة Dart مطابقة لـ Python)
///
/// ⚠️ مهم جداً:
/// هذا الملف هو **نسخة طبق الأصل** من:
///   backend/app/services/hr_salary_calculator.py
///
/// أي تعديل في مكان لازم يتعدل في التاني.
/// الاختبارات في test/hr_salary_calculator_test.dart (مفيش fixtures مشتركة مع الباك).
///
/// القواعد (مطابقة للباك):
/// - قيمة اليوم = الراتب الأساسي / 30 (أو / أيام الشهر لو useFixedMonthDays=false)
/// - قيمة الساعة = قيمة اليوم / ساعات العمل (افتراضي 8)
/// - الإجازات (official + weekly + vacation) = مدفوعة بدون خصم
/// - الغياب = خصم حسب delay_rules['absence'] (افتراضي: 3 أيام)
/// - الغياب بإذن = خصم حسب delay_rules['absence_with_permission'] (افتراضي: 1 يوم)
/// - التأخير = خصم حسب delay_rules (يُحدد الشريحة من late_minutes)
/// - الإضافي = (دقائق / 60) × قيمة الساعة × multiplier
/// - ⭐ الأيام المستقبلية لا تُحسب غياب
/// - ⭐ base_pay = elapsed_days × daily_rate (المرتب المستحق)
/// - السجلات المحذوفة (isDeleted) بتتجاهل في الحضور والتسويات (نفس فلتر is_deleted في الباك)
class HRSalaryCalculator {
  HRSalaryCalculator._(); // private constructor (utility class)

  // صيغة الشهر المقبولة: أربع أرقام للسنة ثم شرطة ثم شهر من 01 إلى 12
  static final RegExp _monthPattern = RegExp(r'^\d{4}-(0[1-9]|1[0-2])$');

  // ============================================================
  // Helper: تحديد أيام الخصم من دقائق التأخير
  //
  // الشرائح (مطابقة للباك):
  // - 0-10 دقيقة     → delay_10min
  // - 11-30 دقيقة    → delay_15min
  // - 31-60 دقيقة    → delay_30min
  // - 61-120 دقيقة   → delay_60min
  // - أكثر من 120    → delay_120min
  // ============================================================

  // يحسب أيام الخصم الناتجة عن دقائق التأخير
  static double _getDelayDeductionDays(
    int lateMinutes,
    Map<String, double> rules,
  ) {
    if (lateMinutes <= 10) {
      return rules['delay_10min'] ?? 0.0;
    } else if (lateMinutes <= 30) {
      return rules['delay_15min'] ?? 0.25;
    } else if (lateMinutes <= 60) {
      return rules['delay_30min'] ?? 0.5;
    } else if (lateMinutes <= 120) {
      return rules['delay_60min'] ?? 1.0;
    } else {
      return rules['delay_120min'] ?? 2.0;
    }
  }

  // ============================================================
  // الدالة الرئيسية: حساب الراتب
  //
  // ⚠️ هذه دالة نقية (pure, sync):
  // - لا تلمس Hive
  // - لا تلمس HTTP
  // - كل المدخلات من parameters
  //
  // Returns:
  //   Map<String, dynamic> بنفس شكل الباك
  //   (يتحول لـ HRSalaryReportModel في HRReportService)
  // ============================================================

  // يحسب الراتب الشهري ويعيد تفاصيله
  static Map<String, dynamic> calculate({
    required String companyCode,
    required String employeeCode,
    required String month, // "YYYY-MM"
    required String employeeName,
    required double baseSalary,
    required String branchCode,

    // ⭐ فترة العمل: من تاريخ التعيين لتاريخ ترك العمل (YYYY-MM-DD)
    String? hireDate,
    String? endDate,

    // إعدادات الموظف
    required HREmployeeSettingsModel employeeSettings,

    // البيانات
    required Map<String, HRAttendanceModel> attendanceByDate,
    required List<HRVacationModel> vacations,
    required List<HRAdjustmentModel> adjustments,

    // إعدادات HR العامة (افتراضيات)
    int graceMinutes = HRConstants.defaultGraceMinutes,
    double overtimeMultiplier = HRConstants.defaultOvertimeMultiplier,
  }) {
    // ============================================================
    // 0) التحقق من صيغة الشهر
    //
    // التحقق قبل أي حساب عشان الخطأ يطلع واضح ومفهوم بدل
    // FormatException من DateTime.parse('$month-01').
    // ============================================================
    if (!_monthPattern.hasMatch(month)) {
      throw HRInvalidMonthException(month);
    }

    // ============================================================
    // 1) استخراج القيم من الإعدادات
    // ============================================================

    final flexibleHours = employeeSettings.flexibleHours;
    final defaultCheckIn = employeeSettings.defaultCheckIn;
    final defaultCheckOut = employeeSettings.defaultCheckOut;
    final useFixedMonthDays = employeeSettings.useFixedMonthDays;

    // دمج قواعد التأخير: defaults + employee overrides
    // (نفس ما يفعله الباك: DEFAULT_DELAY_RULES ثم emp_settings.delay_rules)
    final delayRules = Map<String, double>.from(
      HRConstants.defaultDelayRules,
    );
    delayRules.addAll(employeeSettings.delayRules);

    // يوم الإجازة الأسبوعي: من إعدادات الموظف بس، زي الباك بالحرف
    // (الباك بياخده من emp_settings.weekly_vacation_day وبيرجّعه زي ما هو)
    final effectiveWeeklyDay = employeeSettings.weeklyVacationDay;

    // ============================================================
    // 2) الحسابات الأساسية
    // ============================================================

    final monthDate = DateTime.parse('$month-01');
    final daysInMonth = HRConstants.daysInMonth(monthDate);

    // ⭐ dailyRate حسب إعداد الموظف
    final dailyRate = useFixedMonthDays
        ? baseSalary / HRConstants.daysPerMonth
        : (daysInMonth > 0 ? baseSalary / daysInMonth : 0.0);

    // ⭐ ساعات العمل اليومية من إعداد الموظف (٩ افتراضيًا) — نفس مصدر
    // المدة المتوقعة في حساب الحضور، مش ثابت ٨.
    final effectiveWorkHours =
        employeeSettings.workHours > 0 ? employeeSettings.workHours.toDouble() : 9.0;
    final hourlyRate =
        effectiveWorkHours > 0 ? dailyRate / effectiveWorkHours : 0.0;
    final minuteRate = hourlyRate / 60;

    // ⭐ الأيام اللي عدّت
    //
    // - شهر ماضي كامل    → elapsedDays = daysInMonth
    // - شهر حالي        → elapsedDays = اليوم الحالي
    // - شهر مستقبلي     → elapsedDays = 0
    final now = DateTime.now();
    final todayDate = DateTime(now.year, now.month, now.day);
    final monthFirst = DateTime(monthDate.year, monthDate.month, 1);
    final monthLast = DateTime(monthDate.year, monthDate.month, daysInMonth);

    // ⭐ فترة العمل داخل الشهر: الموظف لا يُحسب غياب قبل تعيينه
    // ولا بعد ترك العمل.
    DateTime? hireDay;
    if (hireDate != null && hireDate.isNotEmpty) {
      final d = DateTime.tryParse(hireDate);
      if (d != null) hireDay = DateTime(d.year, d.month, d.day);
    }
    DateTime? endDay;
    if (endDate != null && endDate.isNotEmpty) {
      final d = DateTime.tryParse(endDate);
      if (d != null) endDay = DateTime(d.year, d.month, d.day);
    }

    var windowStart = monthFirst;
    var windowEnd = monthLast;
    if (hireDay != null && hireDay.isAfter(windowStart)) windowStart = hireDay;
    if (endDay != null && endDay.isBefore(windowEnd)) windowEnd = endDay;

    final outsideEmployment = windowEnd.isBefore(windowStart);
    final windowDays =
        outsideEmployment ? 0 : _calendarDays(windowStart, windowEnd);

    // ⭐ تاريخ سريان الإجازة الأسبوعية (لا أثر رجعي)
    DateTime? weeklyFrom;
    final wvf = employeeSettings.weeklyVacationFrom;
    if (wvf != null && wvf.isNotEmpty) {
      final d = DateTime.tryParse(wvf);
      if (d != null) weeklyFrom = DateTime(d.year, d.month, d.day);
    }

    int elapsedDays;
    if (outsideEmployment) {
      elapsedDays = 0;
    } else {
      final effEnd = windowEnd.isBefore(monthLast) ? windowEnd : monthLast;
      if (todayDate.isBefore(windowStart)) {
        elapsedDays = 0;
      } else if (todayDate.isAfter(effEnd)) {
        elapsedDays = windowDays;
      } else {
        elapsedDays = _calendarDays(windowStart, todayDate);
      }
    }

    // ============================================================
    // 3) تجهيز الإجازات المطبقة على هذا الموظف
    //
    // المنطق (مطابق للباك):
    // - إجازة موظف محدد → تطبق فقط لو employee_code = الموظف
    // - إجازة فرع محدد → تطبق فقط لو branch_code = الفرع
    // - إجازة عامة → تطبق للجميع
    // ============================================================

    final applicableVacations = <String>{};

    for (final v in vacations) {
      if (v.employeeCode != null) {
        if (v.employeeCode == employeeCode) {
          applicableVacations.add(v.date);
        }
      } else if (v.branchCode != null) {
        if (v.branchCode == branchCode) {
          applicableVacations.add(v.date);
        }
      } else {
        applicableVacations.add(v.date);
      }
    }

    // ============================================================
    // 4) عدادات
    // ============================================================

    int presentDays = 0;
    int absentDays = 0;
    int vacationDays = 0;
    int permissionDays = 0;
    int futureDays = 0;

    int totalLateMinutes = 0;
    int totalEarlyLeaveMinutes = 0;
    int totalOvertimeMinutes = 0;

    double delayDeductionDays = 0.0;
    double absenceDeductionDays = 0.0;
    double permissionDeductionDays = 0.0;

    // خصم الانصراف المبكر (قرار المالك ٢٠٢٦-١٢-٣٠): دقيقة بدقيقة، بلا
    // سماحية، وبسقف قيمة يوم واحد في اليوم الواحد. يوم الإذن (permission)
    // والإجازة والغياب بيتخطوا قبل الوصول هنا، والمرن مستثنى.
    double earlyLeaveDeductionTotal = 0.0;

    final attendanceDetails = <Map<String, dynamic>>[];

    // ============================================================
    // 5) الحلقة الرئيسية على أيام الشهر
    //
    // ⚠️ الأولوية:
    //   1. سجل حضور (لو موجود)
    //   2. يوم مستقبلي (isFuture)
    //   3. إجازة أسبوعية/رسمية
    //   4. غياب
    // ============================================================

    for (int dayNum = 1; dayNum <= daysInMonth; dayNum++) {
      final dateStr = '$month-${dayNum.toString().padLeft(2, '0')}';
      final date = DateTime.parse(dateStr);

      // يوم خارج فترة العمل: مش غياب ومش إجازة
      if (outsideEmployment || date.isBefore(windowStart) || date.isAfter(windowEnd)) {
        attendanceDetails.add({
          'date': dateStr,
          'status': 'outside',
          'note': 'خارج فترة العمل',
          'check_in': null,
          'check_out': null,
          'late_minutes': 0,
          'overtime_minutes': 0,
          'deduction_days': 0.0,
        });
        continue;
      }

      final isWeekly = HRConstants.isWeeklyVacation(date, effectiveWeeklyDay) &&
          (weeklyFrom == null || !date.isBefore(weeklyFrom));
      final isVacation = applicableVacations.contains(dateStr);
      // السجل المحذوف بيتعامل كأنه مش موجود (نفس فلتر is_deleted في الباك)
      final attRaw = attendanceByDate[dateStr];
      final att = (attRaw != null && !attRaw.isDeleted) ? attRaw : null;
      final isFuture = date.isAfter(todayDate);

      // ------------------------------------------------
      // 5.1 فيه سجل حضور → له الأولوية المطلقة
      // ------------------------------------------------
      if (att != null) {
        // إجازة مسجلة يدويًا
        if (att.status == 'vacation') {
          vacationDays++;
          attendanceDetails.add({
            'date': dateStr,
            'status': 'vacation',
            'note': att.notes.isNotEmpty ? att.notes : 'إجازة',
            'check_in': null,
            'check_out': null,
            'late_minutes': 0,
            'overtime_minutes': 0,
            'deduction_days': 0.0,
          });
          continue;
        }

        // غياب مسجل
        if (att.status == 'absent') {
          absentDays++;
          final deduction = delayRules['absence'] ?? 3.0;
          absenceDeductionDays += deduction;
          attendanceDetails.add({
            'date': dateStr,
            'status': 'absent',
            'note': att.notes.isNotEmpty ? att.notes : 'غياب',
            'check_in': null,
            'check_out': null,
            'late_minutes': 0,
            'overtime_minutes': 0,
            'deduction_days': deduction,
          });
          continue;
        }

        // إذن
        if (att.status == 'permission') {
          permissionDays++;
          presentDays++;
          final deduction = delayRules['absence_with_permission'] ?? 1.0;
          permissionDeductionDays += deduction;
          attendanceDetails.add({
            'date': dateStr,
            'status': 'permission',
            'note': att.notes.isNotEmpty ? att.notes : 'إذن',
            'check_in': att.checkIn.isNotEmpty ? att.checkIn : null,
            'check_out': att.checkOut.isNotEmpty ? att.checkOut : null,
            'late_minutes': 0,
            'overtime_minutes': 0,
            'deduction_days': deduction,
          });
          continue;
        }

        // حاضر / متأخر
        presentDays++;
        int late = 0;
        int overtimeMin = 0;
        final earlyLeave = att.earlyLeaveMinutes;

        if (flexibleHours) {
          // مرونة: نفس دالة الحساب المشتركة (بـ+١٤٤٠ للخروج بعد منتصف
          // الليل)، والمدة من إعداد «ساعات العمل» مش من ثابت قديم.
          overtimeMin = flexibleOvertimeMinutes(
            checkIn: att.checkIn,
            checkOut: att.checkOut,
            workMinutes: ((employeeSettings.workHours) * 60).round(),
          );
        } else {
          late = att.lateMinutes;
          overtimeMin = att.overtimeMinutes;
          if (late <= graceMinutes) late = 0;
        }

        totalLateMinutes += late;
        totalEarlyLeaveMinutes += earlyLeave;
        totalOvertimeMinutes += overtimeMin;

        // خصم الانصراف المبكر: الدقائق المخزّنة × قيمة الدقيقة، وبسقف
        // قيمة يوم واحد. مفيش سماحية، والمرن مستثنى.
        if (!flexibleHours && earlyLeave > 0) {
          var earlyAmount = earlyLeave * minuteRate;
          if (earlyAmount > dailyRate) earlyAmount = dailyRate;
          earlyLeaveDeductionTotal += earlyAmount;
        }

        double delayDeduction = 0.0;
        if (late > 0) {
          delayDeduction = _getDelayDeductionDays(late, delayRules);
          delayDeductionDays += delayDeduction;
        }

        final noteSuffix =
            (isWeekly || isVacation) ? ' (عمل في يوم إجازة)' : '';
        final baseNote = att.notes.isNotEmpty ? att.notes : '';

        attendanceDetails.add({
          'date': dateStr,
          'status': att.status,
          'note': baseNote + noteSuffix,
          'check_in': att.checkIn.isNotEmpty ? att.checkIn : null,
          'check_out': att.checkOut.isNotEmpty ? att.checkOut : null,
          'late_minutes': late,
          'overtime_minutes': overtimeMin,
          'deduction_days': delayDeduction,
        });
        continue;
      }

      // ------------------------------------------------
      // 5.2 مفيش سجل حضور
      // ------------------------------------------------
      if (isFuture) {
        futureDays++;
        attendanceDetails.add({
          'date': dateStr,
          'status': 'future',
          'note': 'لم يأتِ بعد',
          'check_in': null,
          'check_out': null,
          'late_minutes': 0,
          'overtime_minutes': 0,
          'deduction_days': 0.0,
        });
        continue;
      }

      if (isWeekly || isVacation) {
        vacationDays++;
        attendanceDetails.add({
          'date': dateStr,
          'status': 'vacation',
          'note': isWeekly ? 'إجازة أسبوعية' : 'إجازة رسمية',
          'check_in': null,
          'check_out': null,
          'late_minutes': 0,
          'overtime_minutes': 0,
          'deduction_days': 0.0,
        });
        continue;
      }

      // غياب (مفيش سجل + يوم ماضي + مفيش إجازة)
      absentDays++;
      final deduction = delayRules['absence'] ?? 3.0;
      absenceDeductionDays += deduction;
      attendanceDetails.add({
        'date': dateStr,
        'status': 'absent',
        'note': 'بدون سجل',
        'check_in': null,
        'check_out': null,
        'late_minutes': 0,
        'overtime_minutes': 0,
        'deduction_days': deduction,
      });
    }

    // ============================================================
    // 6) الحسابات المالية (بناءً على الأيام)
    // ============================================================

    // سقف خصم الحضور = شهر واحد (٣٠ يومًا بقيمة اليوم) — قرار إسلام ٢٠٢٦-١٢-٣٠
    // السقف بيتطبق على (الغياب + التأخير) مجموعين مع بعض، مش كل واحد لوحده.
    // بره السقف تمامًا: الإذن، الانصراف المبكر، السلف، الخصومات المالية والإدارية.
    final attendanceDaysRaw = absenceDeductionDays + delayDeductionDays;
    // السقف شغال في الحالتين (قرار إسلام ٢٠٢٦-١٢-٣١): مع الشهر الثابت السقف
    // ٣٠ يومًا، ولما الشهر مش ثابت السقف = أيام الشهر نفسها (شهر واحد برضه).
    final capDays = useFixedMonthDays
        ? HRConstants.daysPerMonth.toDouble()
        : daysInMonth.toDouble();
    final attendanceCapApplied = attendanceDaysRaw > capDays;
    var absenceDaysCharged = absenceDeductionDays;
    var delayDaysCharged = delayDeductionDays;
    if (attendanceCapApplied) {
      // توزيع السقف بنسبة كل بند من الإجمالي، عشان السطرين يفضلوا ظاهرين
      final factor = capDays / attendanceDaysRaw;
      absenceDaysCharged = absenceDeductionDays * factor;
      delayDaysCharged = delayDeductionDays * factor;
    }
    final absenceDeduction = absenceDaysCharged * dailyRate;
    final permissionDeduction = permissionDeductionDays * dailyRate;
    final delayDeduction = delayDaysCharged * dailyRate;
    final overtimeBonus =
        totalOvertimeMinutes * minuteRate * overtimeMultiplier;

    // خصم الانصراف المبكر (قرار المالك ٢٠٢٦-١٢-٣٠)
    final earlyLeaveDeduction = earlyLeaveDeductionTotal;

    // ============================================================
    // 7) التسويات (مكافآت / خصومات / سلف)
    // ============================================================

    double bonusesTotal = 0.0;
    double deductionsTotal = 0.0;
    double loansTotal = 0.0;

    final adjustmentLines = <Map<String, dynamic>>[];

    for (final adj in adjustments) {
      if (adj.isDeleted) continue; // محذوفة، زي فلتر is_deleted في الباك
      final amount = adj.amount;

      if (adj.type == 'bonus') {
        bonusesTotal += amount;
        adjustmentLines.add({
          'type': 'bonus',
          'label': adj.reason.isNotEmpty ? 'مكافأة: ${adj.reason}' : 'مكافأة',
          'amount': amount,
        });
      } else if (adj.type == 'deduction') {
        deductionsTotal += amount;
        adjustmentLines.add({
          'type': 'deduction',
          'label': adj.reason.isNotEmpty ? 'خصم: ${adj.reason}' : 'خصم',
          'amount': -amount,
        });
      } else if (adj.type == 'loan') {
        loansTotal += amount;
        var label = 'قسط سلفة';
        if (adj.installmentRef.isNotEmpty) {
          label += ' (${adj.installmentRef})';
        }
        if (adj.reason.isNotEmpty) {
          label += ' - ${adj.reason}';
        }
        adjustmentLines.add({
          'type': 'loan',
          'label': label,
          'amount': -amount,
        });
      }
    }

    // ============================================================
    // 8) صافي الراتب
    //
    // ⭐ basePay = المرتب المستحق لحد النهاردة
    // (elapsedDays × dailyRate) — بدل baseSalary الكامل
    // ============================================================

    // ⭐ الشهر الثابت ٣٠ (قرار إسلام ٢٠٢٦-١٢-٣٠): الشهر الكامل = ٣٠ يومًا
    // مهما كان طوله، فمرتب ٦٠٠٠ يفضل ٦٠٠٠. الشهور الجزئية زي ما هي.
    double payDays = elapsedDays.toDouble();
    if (useFixedMonthDays) {
      if (elapsedDays >= daysInMonth) {
        payDays = HRConstants.daysPerMonth.toDouble();
      } else if (payDays > HRConstants.daysPerMonth) {
        payDays = HRConstants.daysPerMonth.toDouble();
      }
    }
    final basePay = payDays * dailyRate;

    // ⭐ الباك مبقاش بيقص لصفر — نطابق نفس السلوك
    final netSalary = basePay -
        absenceDeduction -
        permissionDeduction -
        delayDeduction -
        earlyLeaveDeduction -
        deductionsTotal -
        loansTotal +
        overtimeBonus +
        bonusesTotal;

    final debtRemaining = netSalary < 0 ? -netSalary : 0.0;

    // ============================================================
    // 9) Return Map (نفس شكل الباك بالضبط)
    //
    // ملاحظة: التقريب بـ 2 خانة (round) — مهم للـ JS/Dart
    // لأن العمليات العشرية ممكن تنتج float مش دقيق.
    // ============================================================

    return {
      // معلومات أساسية
      'company_code': companyCode,
      'branch_code': branchCode,
      'employee_code': employeeCode,
      'employee_name': employeeName,
      'month': month,

      // الإعدادات
      'flexible_hours': flexibleHours,
      'use_fixed_month_days': useFixedMonthDays,
      'default_check_in': defaultCheckIn,
      'default_check_out': defaultCheckOut,
      'weekly_vacation_day': effectiveWeeklyDay,

      // الحضور
      'base_salary': _round2(baseSalary),
      'work_days': daysInMonth,
      'elapsed_days': elapsedDays,
      'outside_employment': outsideEmployment,
      'window_start': outsideEmployment
          ? null
          : '${windowStart.year.toString().padLeft(4, '0')}-${windowStart.month.toString().padLeft(2, '0')}-${windowStart.day.toString().padLeft(2, '0')}',
      'window_end': outsideEmployment
          ? null
          : '${windowEnd.year.toString().padLeft(4, '0')}-${windowEnd.month.toString().padLeft(2, '0')}-${windowEnd.day.toString().padLeft(2, '0')}',
      'window_days': windowDays,
      'present_days': presentDays,
      'absent_days': absentDays,
      'vacation_days': vacationDays,
      'future_days': futureDays,
      'permission_days': permissionDays,
      'late_minutes_total': totalLateMinutes,
      'overtime_minutes_total': totalOvertimeMinutes,
      'early_leave_minutes_total': totalEarlyLeaveMinutes,

      // أيام الخصم
      'absence_deduction_days': _round2(absenceDeductionDays),
      'delay_deduction_days': _round2(delayDeductionDays),
      'permission_deduction_days': _round2(permissionDeductionDays),
      // سقف خصم الحضور (غياب + تأخير مجموعين)
      'attendance_deduction_days_raw': _round2(attendanceDaysRaw),
      'attendance_deduction_days_charged':
          _round2(absenceDaysCharged + delayDaysCharged),
      'attendance_cap_days': capDays,
      'attendance_cap_applied': attendanceCapApplied,

      // البنود المالية
      'base_pay': _round2(basePay),
      'absence_deduction': _round2(absenceDeduction),
      'permission_deduction': _round2(permissionDeduction),
      'late_deduction': _round2(delayDeduction),
      'early_leave_deduction': _round2(earlyLeaveDeduction),
      'overtime_bonus': _round2(overtimeBonus),

      'bonuses_total': _round2(bonusesTotal),
      'deductions_total': _round2(deductionsTotal),
      'loans_total': _round2(loansTotal),

      'net_salary': _round2(netSalary),
      'debt_remaining': _round2(debtRemaining), // ⭐ جديد

      // التفاصيل
      'adjustment_lines': adjustmentLines,
      'attendance_details': attendanceDetails,

      // قواعد التأخير المستخدمة (للمراجعة)
      'delay_rules': delayRules,
    };
  }

  // ============================================================
  // Helper: تقريب لـ 2 خانة عشرية بنفس سلوك round() في Python
  //
  // ⚠️ الفرق عن (value * 100).round() / 100:
  // - Python بيقرّب القيمة الثنائية الدقيقة، مش تمثيلها العشري المختصر:
  //   2.675 في الـ double أقل من 2.675 فعليًا، فبتطلع 2.67 مش 2.68.
  // - الحالة الحدّية (نصف بالظبط) بتتقرب للزوجي: 0.125 → 0.12 مش 0.13.
  // - الضرب في 100 الأول بيضيف خطأ تقريب تاني، فبيغيّر نتايج زي
  //   28.125 و 100.005.
  // عشان كده بنفك الـ double لكسر دقيق (BigInt ÷ 2^n) ونقرّب عليه.
  // ============================================================

  // يقرّب الرقم إلى خانتين عشريتين (نصف للزوجي على القيمة الثنائية الدقيقة)
  static double _round2(double value) {
    if (!value.isFinite || value == 0) return value; // بتحفظ -0.0 زي Python
    final negative = value < 0;
    final rounded = _roundHalfEven(negative ? -value : value, 2);
    return negative ? -rounded : rounded;
  }

  // يقرّب قيمة موجبة لعدد خانات عشرية بنصف-للزوجي على كسرها الثنائي الدقيق
  static double _roundHalfEven(double magnitude, int digits) {
    // نفك القيمة لكسر دقيق: magnitude = numerator ÷ 2^powerOfTwo
    // (الضرب في 2 بيغيّر الأس بس، فمفيش أي فقد في الدقة)
    var scaled = magnitude;
    var powerOfTwo = 0;
    while (scaled != scaled.truncateToDouble()) {
      scaled *= 2;
      powerOfTwo++;
    }

    final scale = BigInt.from(10).pow(digits);
    var units = BigInt.from(scaled) * scale;

    if (powerOfTwo > 0) {
      final denominator = BigInt.one << powerOfTwo;
      var quotient = units ~/ denominator;
      final remainder = units % denominator;
      final twiceRemainder = remainder << 1;
      // أكبر من النصف → فوق، أقل → تحت، والنصف بالظبط → للزوجي
      if (twiceRemainder > denominator ||
          (twiceRemainder == denominator && quotient.isOdd)) {
        quotient += BigInt.one;
      }
      units = quotient;
    }

    return units.toDouble() / scale.toDouble();
  }

  /// عدد الأيام التقويمية بين تاريخين شاملًا الطرفين.
  ///
  /// الحساب بيتم على UTC عشان تحويل التوقيت الصيفي (ساعة قدّام/ورا) ما
  /// ينقصش يوم: الفارق بين ١ أبريل و٣٠ أبريل في القاهرة ٢٨ يوم و٢٣ ساعة،
  /// و`inDays` بيقص الكسر فيطلع ٢٩ يوم بدل ٣٠.
  static int _calendarDays(DateTime from, DateTime to) {
    final a = DateTime.utc(from.year, from.month, from.day);
    final b = DateTime.utc(to.year, to.month, to.day);
    return b.difference(a).inDays + 1;
  }

}

// ============================================================
// نهاية ملف hr_salary_calculator.dart
//
// ملخص:
// - HRSalaryCalculator.calculate() — دالة نقية (pure, sync)
// - المدخلات: بيانات الموظف + الحضور + الإجازات + التسويات + الإعدادات
// - المخرجات: Map بنفس شكل الباك (HRSalaryReportModel.fromMap)
//
// ⚠️ توافق مع الباك:
// - DEFAULT_DELAY_RULES: 3.0 للغياب، 1.0 للغياب بإذن
// - daily_rate = base_salary / 30 (أو / أيام الشهر لو use_fixed_month_days=false)
// - delay_deduction: 5 شرائح (10/15/30/60/120 دقيقة)
// - الأولوية في الحلقة: سجل حضور → مستقبلي → إجازة → غياب
// - base_pay = elapsed_days × daily_rate (المرتب المستحق)
// - الراتب الصافي ممكن يبقى سالب (مديونية على الموظف): مفيش قص لصفر، و debt_remaining = قيمة السالب
// - التقريب = round(x, 2) في Python بالحرف (نصف للزوجي على القيمة الثنائية الدقيقة)
// - weekly_vacation_day في الناتج = يوم إعدادات الموظف اللي الحساب استخدمه فعلاً
// - شهر بصيغة غلط بيرمي HRInvalidMonthException قبل أي حساب
//
// 🧪 اختبار التطابق:
// - الاختبارات في: test/hr_salary_calculator_test.dart
// - مفيش ملف fixtures مشترك بين Python و Dart؛ المطابقة بتتراجع من الكود في الاتنين
// - أي اختلاف = bug في واحد منهم
// ============================================================
