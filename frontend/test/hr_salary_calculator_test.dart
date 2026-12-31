// اختبارات حاسبة الراتب الشهري (HRSalaryCalculator).
//
// الملف المستهدف: lib/services/hr_salary_calculator.dart (625 سطر بعد إصلاحات 2026-12-09؛ أرقام السطور تحت من النسخة دي).
// كل توقع هنا متأخد من قاعدة موجودة في الكود نفسه، ومكتوب فوقه رقم السطر.
//
// الملف دالة نقية (pure): مفيش Hive ولا HTTP ولا Firebase، عشان كده الاختبار
// بيستخدم flutter_test بس (test() عادي، مش widget tests) وبيتعامل مع الموديلات مباشرة.
//
// ملاحظة: الحاسبة بتقرا DateTime.now() لتحديد الأيام اللي عدّت (سطر 172-184)،
// عشان كده معظم الاختبارات بتستخدم شهر ماضي كامل (2025-03) أو شهر مستقبلي (2030-01)
// عشان النتيجة تبقى ثابتة، وشهر واحد بيستخدم الشهر الحالي مع حساب التوقع من نفس now.
import 'package:flutter_test/flutter_test.dart';

import 'package:islam_app/core/hr_constants.dart';
import 'package:islam_app/models/hr_models.dart';
import 'package:islam_app/services/hr_salary_calculator.dart';

// ============================================================
// مساعدات تجهيز البيانات (مش منطق حساب)
// ============================================================

// إعدادات موظف افتراضية: الجمعة إجازة أسبوعية، شهر ثابت 30 يوم
HREmployeeSettingsModel _settings({
  int? weeklyDay = 5,
  bool flexible = false,
  bool fixedMonthDays = true,
  Map<String, double>? rules,
  int workHours = 8,
}) {
  return HREmployeeSettingsModel(
    companyCode: 'C1',
    employeeCode: 'E1',
    weeklyVacationDay: weeklyDay,
    flexibleHours: flexible,
    useFixedMonthDays: fixedMonthDays,
    delayRules: rules,
    workHours: workHours,
  );
}

// سجل حضور ليوم واحد
HRAttendanceModel _att(
  String date, {
  String status = 'present',
  String checkIn = '09:00',
  String checkOut = '17:00',
  int late = 0,
  int early = 0,
  int overtime = 0,
  String notes = '',
  bool deleted = false,
}) {
  return HRAttendanceModel(
    companyCode: 'C1',
    branchCode: 'B1',
    employeeCode: 'E1',
    date: date,
    status: status,
    checkIn: checkIn,
    checkOut: checkOut,
    lateMinutes: late,
    earlyLeaveMinutes: early,
    overtimeMinutes: overtime,
    notes: notes,
    isDeleted: deleted,
  );
}

// بيملا الشهر بحضور كامل، مع تخطي يوم الإجازة الأسبوعية (أو كل الأيام لو skipWeekday = null)
Map<String, HRAttendanceModel> _fill(
  String month, {
  int? skipWeekday = 5,
  int? upToDay,
}) {
  final first = DateTime.parse('$month-01');
  final days = HRConstants.daysInMonth(first);
  final last = upToDay ?? days;
  final map = <String, HRAttendanceModel>{};
  for (var d = 1; d <= last; d++) {
    final date = DateTime(first.year, first.month, d);
    if (skipWeekday != null && HRConstants.isWeeklyVacation(date, skipWeekday)) {
      continue;
    }
    final str = '$month-${d.toString().padLeft(2, '0')}';
    map[str] = _att(str);
  }
  return map;
}

// نداء الحاسبة بالقيم الافتراضية
Map<String, dynamic> _calc({
  required String month,
  double salary = 3000,
  Map<String, HRAttendanceModel>? attendance,
  List<HRVacationModel>? vacations,
  List<HRAdjustmentModel>? adjustments,
  HREmployeeSettingsModel? settings,
  int graceMinutes = 15,
  double overtimeMultiplier = 1.5,
}) {
  return HRSalaryCalculator.calculate(
    companyCode: 'C1',
    employeeCode: 'E1',
    employeeName: 'موظف تجريبي',
    month: month,
    baseSalary: salary,
    branchCode: 'B1',
    employeeSettings: settings ?? _settings(),
    attendanceByDate: attendance ?? const <String, HRAttendanceModel>{},
    vacations: vacations ?? const <HRVacationModel>[],
    adjustments: adjustments ?? const <HRAdjustmentModel>[],
    graceMinutes: graceMinutes,
    overtimeMultiplier: overtimeMultiplier,
  );
}

// سطر اليوم من تفاصيل الحضور
Map<String, dynamic> _detail(Map<String, dynamic> result, String date) {
  final rows = (result['attendance_details'] as List).cast<Map<String, dynamic>>();
  return rows.firstWhere((row) => row['date'] == date,
      orElse: () => fail('مفيش سطر حضور للتاريخ $date'));
}

// تسوية مالية
HRAdjustmentModel _adj(String type, double amount,
    {String reason = '', String installmentRef = '', bool deleted = false}) {
  return HRAdjustmentModel(
    companyCode: 'C1',
    branchCode: 'B1',
    employeeCode: 'E1',
    month: '2025-03',
    type: type,
    amount: amount,
    reason: reason,
    installmentRef: installmentRef,
    isDeleted: deleted,
  );
}

// إجازة
HRVacationModel _vac(String date,
    {String? branch, String? employee, String name = 'إجازة'}) {
  return HRVacationModel(
    companyCode: 'C1',
    branchCode: branch,
    employeeCode: employee,
    date: date,
    name: name,
  );
}

void main() {
  // ============================================================
  // 1) الحالة العادية: شهر ماضي كامل، حضور كل الأيام ما عدا الجمعة
  // ============================================================

  test('شهر ماضي كامل: المرتب المستحق = أيام الشهر × قيمة اليوم ومفيش خصومات', () {
    final r = _calc(month: '2025-03', attendance: _fill('2025-03'));

    // سطر 157: عدد أيام الشهر من التقويم
    expect(r['work_days'], 31);
    // سطر 178-179: شهر عدّى بالكامل → elapsedDays = أيام الشهر
    expect(r['elapsed_days'], 31);
    // سطر 160-161: useFixedMonthDays = true → قيمة اليوم = الراتب / 30
    // سطر 473: base_pay = elapsedDays × قيمة اليوم = 31 × 100
    expect(r['base_pay'], 3000.0);
    // سطر 245-250 + 377-389: يوم الجمعة بدون سجل = إجازة أسبوعية مدفوعة (4 جمع في مارس 2025)
    expect(r['vacation_days'], 4);
    expect(r['present_days'], 27);
    expect(r['absent_days'], 0);
    expect(r['future_days'], 0);
    // سطر 412-419: مفيش أي خصم ومفيش إضافي
    expect(r['absence_deduction'], 0.0);
    expect(r['permission_deduction'], 0.0);
    expect(r['late_deduction'], 0.0);
    expect(r['overtime_bonus'], 0.0);
    expect(r['bonuses_total'], 0.0);
    expect(r['deductions_total'], 0.0);
    expect(r['loans_total'], 0.0);
    // سطر 476-483: صافي = base_pay - الخصومات + الإضافات
    expect(r['net_salary'], 3000.0);
    // سطر 485: مفيش مديونية لأن الصافي موجب
    expect(r['debt_remaining'], 0.0);
    // سطر 241-406: سطر تفاصيل لكل يوم في الشهر
    expect((r['attendance_details'] as List).length, 31);
  });

  // ============================================================
  // 2) الشهر الحالي: استحقاق جزئي والأيام الجاية future
  // ============================================================

  test('الشهر الحالي: المرتب المستحق لحد النهاردة بس والأيام الجاية مش غياب', () {
    final now = DateTime.now();
    final month = '${now.year}-${now.month.toString().padLeft(2, '0')}';
    final days = HRConstants.daysInMonth(DateTime(now.year, now.month, 1));
    final attendance = _fill(month, upToDay: now.day);

    final r = _calc(month: month, attendance: attendance);

    // سطر 182-183: الشهر الحالي → elapsedDays = اليوم الحالي
    expect(r['elapsed_days'], now.day);
    // سطر 473: base_pay = اليوم الحالي × قيمة اليوم (100)
    expect(r['base_pay'], (now.day > 30 ? 30 : now.day) * 100.0);
    // سطر 250 + 362-375: أي يوم بعد النهاردة = future ومش بيتحسب غياب
    expect(r['future_days'], days - now.day);
    expect(r['absent_days'], 0);
    expect(r['net_salary'], (now.day > 30 ? 30 : now.day) * 100.0);
  });

  test('شهر مستقبلي: صفر استحقاق وكل الأيام future ومفيش غياب', () {
    final r = _calc(month: '2030-01');

    // سطر 180-181: شهر مستقبلي → elapsedDays = 0
    expect(r['elapsed_days'], 0);
    // سطر 250 + 362-375: الأولوية للمستقبلي قبل الإجازة الأسبوعية والغياب
    expect(r['future_days'], 31);
    expect(r['absent_days'], 0);
    expect(r['vacation_days'], 0);
    expect(r['present_days'], 0);
    expect(r['base_pay'], 0.0);
    expect(r['net_salary'], 0.0);
    expect(r['debt_remaining'], 0.0);
  });

  // ============================================================
  // 3) قيمة اليوم: ثابت 30 يوم مقابل أيام الشهر الحقيقية
  // ============================================================

  test('use_fixed_month_days=false: قيمة اليوم = الراتب ÷ أيام الشهر', () {
    final r = _calc(
      month: '2025-03',
      attendance: _fill('2025-03'),
      settings: _settings(fixedMonthDays: false),
    );

    // سطر 160-162: ثابت = false → قيمة اليوم = 3000 / 31
    // سطر 473: 31 يوم × (3000/31) = 3000 بالظبط بعد التقريب
    expect(r['base_pay'], 3000.0);
    // سطر 504: العلم بيرجع في الناتج زي ما دخل
    expect(r['use_fixed_month_days'], false);
  });

  test('use_fixed_month_days=true في فبراير: ٣٠ يومًا × (الراتب ÷ 30)', () {
    final r = _calc(month: '2025-02', attendance: _fill('2025-02'));

    // سطر 157: فبراير 2025 = 28 يوم
    expect(r['work_days'], 28);
    // سطر 160-161 + 473: 28 × (3000/30) = 2800 (أقل من الراتب الأساسي)
    expect(r['base_pay'], 3000.0);
    expect(r['net_salary'], 3000.0);
  });

  // ============================================================
  // 4) الغياب
  // ============================================================

  test('غياب مسجل: خصم 3 أيام لكل يوم غياب', () {
    final attendance = _fill('2025-03');
    attendance['2025-03-03'] = _att('2025-03-03', status: 'absent');

    final r = _calc(month: '2025-03', attendance: attendance);

    // سطر 273-276: الحالة absent → خصم delayRules['absence'] الافتراضي 3.0
    expect(r['absent_days'], 1);
    expect(r['absence_deduction_days'], 3.0);
    // سطر 412: 3 × 100
    expect(r['absence_deduction'], 300.0);
    // سطر 476-483: 3100 - 300
    expect(r['net_salary'], 2700.0);
    // سطر 280: ملاحظة السجل بتتعرض زي ما هي
    expect(_detail(r, '2025-03-03')['note'], 'غياب');
  });

  test('يوم عدّى من غير سجل: بيتحسب غياب بملاحظة "بدون سجل"', () {
    final attendance = _fill('2025-03')..remove('2025-03-04');

    final r = _calc(month: '2025-03', attendance: attendance);

    // سطر 392-405: مفيش سجل + يوم عدّى + مفيش إجازة = غياب
    expect(r['absent_days'], 1);
    expect(_detail(r, '2025-03-04')['status'], 'absent');
    expect(_detail(r, '2025-03-04')['note'], 'بدون سجل');
    expect(r['absence_deduction'], 300.0);
  });

  test('قاعدة absence من إعدادات الموظف بتتغلب على الافتراضي', () {
    final attendance = _fill('2025-03');
    attendance['2025-03-03'] = _att('2025-03-03', status: 'absent');

    final r = _calc(
      month: '2025-03',
      attendance: attendance,
      settings: _settings(rules: {'absence': 1.5}),
    );

    // سطر 143-146: defaults + إعدادات الموظف فوقها
    expect(r['delay_rules']['absence'], 1.5);
    expect(r['absence_deduction_days'], 1.5);
    // سطر 412: 1.5 × 100
    expect(r['absence_deduction'], 150.0);
    expect(r['net_salary'], 2850.0);
  });

  // ============================================================
  // 5) الإذن
  // ============================================================

  test('إذن: بيتحسب حضور + خصم يوم كامل', () {
    final attendance = _fill('2025-03');
    attendance['2025-03-03'] = _att('2025-03-03', status: 'permission');

    final r = _calc(month: '2025-03', attendance: attendance);

    // سطر 291-295: إذن → permissionDays + presentDays + خصم absence_with_permission = 1.0
    expect(r['permission_days'], 1);
    expect(r['present_days'], 27);
    expect(r['permission_deduction_days'], 1.0);
    // سطر 413: 1 × 100
    expect(r['permission_deduction'], 100.0);
    expect(r['net_salary'], 2900.0);
  });

  // ============================================================
  // 6) التأخير: الشرائح وفترة السماح
  // ============================================================

  test('شرائح التأخير: كل شريحة بتدي عدد أيام خصم مختلف', () {
    // سطر 60-75: الشرائح 10 / 30 / 60 / 120 دقيقة
    const cases = <int, double>{
      10: 0.0, // delay_10min
      11: 0.25, // delay_15min
      30: 0.25, // لسه في شريحة 15
      31: 0.5, // delay_30min
      60: 0.5, // لسه في شريحة 30
      61: 1.0, // delay_60min
      120: 1.0, // لسه في شريحة 60
      121: 2.0, // delay_120min
    };

    cases.forEach((minutes, expectedDays) {
      final attendance = _fill('2025-03');
      attendance['2025-03-03'] = _att('2025-03-03', late: minutes);

      // graceMinutes = 0 عشان نقيس الشريحة نفسها مش فترة السماح
      final r = _calc(
        month: '2025-03',
        attendance: attendance,
        graceMinutes: 0,
      );

      // سطر 332: مجموع دقائق التأخير
      expect(r['late_minutes_total'], minutes, reason: 'دقائق: $minutes');
      // سطر 336-340: أيام الخصم من الشريحة
      expect(r['delay_deduction_days'], expectedDays,
          reason: 'دقائق: $minutes');
      // سطر 414: أيام الخصم × قيمة اليوم
      expect(r['late_deduction'], expectedDays * 100.0,
          reason: 'دقائق: $minutes');
    });
  });

  test('فترة السماح: التأخير لحد 15 دقيقة بيتلغي قبل حساب الخصم', () {
    // سطر 327-329: late <= graceMinutes → late = 0
    for (final minutes in [0, 5, 15]) {
      final attendance = _fill('2025-03');
      attendance['2025-03-03'] = _att('2025-03-03', late: minutes);
      final r = _calc(month: '2025-03', attendance: attendance);

      expect(r['late_minutes_total'], 0, reason: 'دقائق: $minutes');
      expect(r['delay_deduction_days'], 0.0, reason: 'دقائق: $minutes');
      expect(_detail(r, '2025-03-03')['late_minutes'], 0,
          reason: 'دقائق: $minutes');
    }

    // 16 دقيقة = أول دقيقة بعد السماح → شريحة delay_15min
    final attendance = _fill('2025-03');
    attendance['2025-03-03'] = _att('2025-03-03', late: 16);
    final r = _calc(month: '2025-03', attendance: attendance);

    expect(r['late_minutes_total'], 16);
    expect(r['delay_deduction_days'], 0.25);
    expect(r['late_deduction'], 25.0);
    expect(r['net_salary'], 2975.0);
  });

  // ============================================================
  // 7) الإضافي
  // ============================================================

  test('الإضافي = دقائق × قيمة الدقيقة × المعامل', () {
    final attendance = _fill('2025-03');
    attendance['2025-03-03'] = _att('2025-03-03', overtime: 120);

    final r = _calc(month: '2025-03', attendance: attendance);

    // سطر 164-165: قيمة الساعة = 100/8 = 12.5، قيمة الدقيقة = 12.5/60
    // سطر 415-416: 120 × (100/8/60) × 1.5 = 37.5
    expect(r['overtime_minutes_total'], 120);
    expect(r['overtime_bonus'], 37.5);
    expect(r['net_salary'], 3037.5);
  });

  test('معامل الإضافي المخصص بيتطبق', () {
    final attendance = _fill('2025-03');
    attendance['2025-03-03'] = _att('2025-03-03', overtime: 120);

    final r = _calc(
      month: '2025-03',
      attendance: attendance,
      overtimeMultiplier: 2.0,
    );

    // سطر 415-416: 120 × 0.208333... × 2 = 50
    expect(r['overtime_bonus'], 50.0);
    expect(r['net_salary'], 3050.0);
  });

  test('ساعات العمل = صفر: بترجع للافتراضي ٩ (مفيش قسمة على صفر)', () {
    final attendance = _fill('2025-03');
    attendance['2025-03-03'] = _att('2025-03-03', overtime: 120);

    final r = _calc(
      month: '2025-03',
      attendance: attendance,
      settings: _settings(workHours: 0),
    );

    // صفر مش إعداد صالح: بنرجع للافتراضي ٩ ساعات، والقسمة على صفر مأمونة
    // ١٢٠ دقيقة × (١٠٠ ÷ ٩ ÷ ٦٠) × ١.٥ = ٣٣.٣٣
    expect(r['overtime_bonus'], 33.33);
  });

  // ============================================================
  // 8) ساعات مرنة
  // ============================================================

  test('ساعات مرنة: الإضافي من فرق الدخول والخروج والتأخير المسجل بيتجاهل', () {
    final attendance = _fill('2025-03');
    attendance['2025-03-03'] =
        _att('2025-03-03', checkIn: '09:00', checkOut: '18:30', late: 90);

    final r = _calc(
      month: '2025-03',
      attendance: attendance,
      settings: _settings(flexible: true),
    );

    // سطر 315-325: المرونة بتحسب المدة (570 دقيقة) - المطلوب (480) = 90 إضافي
    // وسطر 326-330 بيتخطى خالص → التأخير المسجل (90) بيتجاهل
    expect(r['overtime_minutes_total'], 90);
    expect(r['late_minutes_total'], 0);
    expect(r['delay_deduction_days'], 0.0);
    // سطر 415-416: 90 × 0.208333... × 1.5 = 28.125 بالظبط (حالة نصف)
    // والتقريب الزوجي بيطلّع 28.12 مش 28.13
    expect(r['overtime_bonus'], 28.12);
    expect(r['net_salary'], 3028.12);
  });

  test('ساعات مرنة: المدة بتتقرا من إعداد «ساعات العمل» (٩)', () {
    final attendance = _fill('2025-03');
    attendance['2025-03-03'] =
        _att('2025-03-03', checkIn: '09:00', checkOut: '18:30', late: 90);

    final r = _calc(
      month: '2025-03',
      attendance: attendance,
      settings: _settings(flexible: true, workHours: 9),
    );

    // ٩ ساعات من ٩:٠٠ = ٦:٠٠ م → ٥٧٠ − ٥٤٠ = ٣٠ دقيقة إضافي
    expect(r['overtime_minutes_total'], 30);
    expect(r['late_minutes_total'], 0);
  });

  test('ساعات مرنة: خروج بعد منتصف الليل بيتقرأ +١٤٤٠', () {
    final attendance = _fill('2025-03');
    attendance['2025-03-03'] =
        _att('2025-03-03', checkIn: '16:00', checkOut: '01:30');

    final r = _calc(
      month: '2025-03',
      attendance: attendance,
      settings: _settings(flexible: true, workHours: 9),
    );

    // ٩ ساعات من ٤ العصر = ١:٠٠ → ١:٣٠ = ٣٠ دقيقة إضافي (مش سالب)
    expect(r['overtime_minutes_total'], 30);
  });

  test('ساعات مرنة: مدة أقل من المطلوب = مفيش إضافي ومفيش خصم تأخير', () {
    final attendance = _fill('2025-03');
    attendance['2025-03-03'] =
        _att('2025-03-03', checkIn: '09:00', checkOut: '15:00');

    final r = _calc(
      month: '2025-03',
      attendance: attendance,
      settings: _settings(flexible: true),
    );

    // سطر 322: الإضافي بس لو workedMin > requiredMin (360 < 480)
    // سطر 418-419: خصم الخروج المبكر ثابت صفر
    expect(r['overtime_minutes_total'], 0);
    expect(r['overtime_bonus'], 0.0);
    expect(r['early_leave_minutes_total'], 0);
    expect(r['early_leave_deduction'], 0.0);
    expect(r['net_salary'], 3000.0);
  });

  test('أجر الإضافة على ٩ ساعات: ٩٠ دقيقة = ٢٥.٠ (مش ٢٨.١٢)', () {
    final attendance = _fill('2025-03');
    attendance['2025-03-03'] =
        _att('2025-03-03', checkIn: '09:00', checkOut: '19:30');

    final r = _calc(
      month: '2025-03',
      salary: 3000,
      attendance: attendance,
      settings: _settings(flexible: true, workHours: 9),
    );

    // يومية ١٠٠ (شهر ٣٠ يوم) ÷ ٩ ساعات = ١١.١١/ساعة → ٩٠ دقيقة × ١.٥
    expect(r['overtime_minutes_total'], 90);
    expect(r['overtime_bonus'], 25.0);
  });

  test('نفس الحالة بإعداد ٨ ساعات = ١٥٠ دقيقة و٤٦.٨٨', () {
    final attendance = _fill('2025-03');
    attendance['2025-03-03'] =
        _att('2025-03-03', checkIn: '09:00', checkOut: '19:30');

    final r = _calc(
      month: '2025-03',
      salary: 3000,
      attendance: attendance,
      settings: _settings(flexible: true, workHours: 8),
    );

    expect(r['overtime_minutes_total'], 150);
    expect(r['overtime_bonus'], 46.88);
  });

  // ============================================================
  // 9) التسويات: مكافأة / خصم / سلفة
  // ============================================================

  test('التسويات: الإجماليات والسطور والأنواع غير المعروفة بتتجاهل', () {
    final r = _calc(
      month: '2025-03',
      attendance: _fill('2025-03'),
      adjustments: [
        _adj('bonus', 200, reason: 'أداء'),
        _adj('deduction', 50),
        _adj('loan', 100, installmentRef: '1/3', reason: 'سلفة طبية'),
        _adj('other', 999), // نوع مش معروف → بيتجاهل بالكامل
      ],
    );

    // سطر 435-441: مكافأة → إجمالي موجب وسطر بالمبلغ موجب
    expect(r['bonuses_total'], 200.0);
    // سطر 442-448: خصم → إجمالي موجب وسطر بالمبلغ سالب
    expect(r['deductions_total'], 50.0);
    // سطر 449-463: سلفة → إجمالي موجب وسطر بالمبلغ سالب
    expect(r['loans_total'], 100.0);
    // سطر 476-483: 3100 + 200 - 50 - 100
    expect(r['net_salary'], 3050.0);

    final lines = (r['adjustment_lines'] as List).cast<Map<String, dynamic>>();
    // سطر 431-464: النوع غير المعروف مبيضيفش سطر
    expect(lines.length, 3);
    expect(lines[0]['label'], 'مكافأة: أداء');
    expect(lines[0]['amount'], 200.0);
    // سطر 446: من غير سبب → التسمية "خصم" بس
    expect(lines[1]['label'], 'خصم');
    expect(lines[1]['amount'], -50.0);
    expect(lines[2]['label'], 'قسط سلفة (1/3) - سلفة طبية');
    expect(lines[2]['amount'], -100.0);
  });

  test('صافي سالب: مبيتقصّش لصفر والمديونية = قيمة السالب', () {
    final r = _calc(
      month: '2025-03',
      attendance: _fill('2025-03'),
      adjustments: [_adj('deduction', 5000)],
    );

    // سطر 475-476: الباك مبقاش بيقص لصفر — الصافي بيفضل سالب
    expect(r['net_salary'], -2000.0);
    // سطر 485: debt_remaining = -netSalary
    expect(r['debt_remaining'], 2000.0);
  });

  // ============================================================
  // 10) نطاق الإجازات
  // ============================================================

  test('الإجازات: عامة / فرع / موظف — وكل واحدة بتطبق على نطاقها بس', () {
    final attendance = _fill('2025-03', skipWeekday: null);
    // بنشيل سجلات الأيام اللي عليها إجازة مطبقة عشان تتحسب إجازة مش حضور
    attendance.remove('2025-03-05');
    attendance.remove('2025-03-06');
    attendance.remove('2025-03-10');

    final r = _calc(
      month: '2025-03',
      attendance: attendance,
      // من غير إجازة أسبوعية عشان الحساب يبقى صافي
      settings: _settings(weeklyDay: null),
      vacations: [
        _vac('2025-03-05', branch: 'B1', name: 'إجازة الفرع'), // تطبق
        _vac('2025-03-06', name: 'إجازة عامة'), // تطبق
        _vac('2025-03-10', employee: 'E1', name: 'إجازة الموظف'), // تطبق
        _vac('2025-03-11', employee: 'E2', name: 'موظف تاني'), // متطبقش
        _vac('2025-03-12', branch: 'B2', name: 'فرع تاني'), // متطبقش
      ],
    );

    // سطر 197-209: إجازة الموظف لازم تطابق الكود، إجازة الفرع لازم تطابق الفرع، العامة للجميع
    expect(r['vacation_days'], 3);
    expect(r['present_days'], 28);
    expect(r['absent_days'], 0);
    // سطر 34 + 412: الإجازة مدفوعة بدون خصم
    expect(r['absence_deduction'], 0.0);
    expect(r['net_salary'], 3000.0);
  });

  test('سجل حضور في يوم إجازة أسبوعية: بيتحسب حضور والملاحظة بتوضح كده', () {
    final attendance = _fill('2025-03');
    // 2025-03-07 جمعة، وبنجيب لها سجل حضور
    attendance['2025-03-07'] = _att('2025-03-07');

    final r = _calc(month: '2025-03', attendance: attendance);

    // سطر 255-357: سجل الحضور له الأولوية المطلقة حتى لو اليوم إجازة
    expect(r['present_days'], 28);
    expect(r['vacation_days'], 3);
    expect(_detail(r, '2025-03-07')['status'], 'present');
    // سطر 342-349: لاحقة الملاحظة " (عمل في يوم إجازة)"
    expect(_detail(r, '2025-03-07')['note'], contains('عمل في يوم إجازة'));
  });

  test('يوم الإجازة الأسبوعي في الناتج = يوم إعدادات الموظف اللي الحساب استخدمه', () {
    // إعدادات الموظف الأحد (0)، والحضور مليان ما عدا الأحد
    final r = _calc(
      month: '2025-03',
      attendance: _fill('2025-03', skipWeekday: 0),
      settings: _settings(weeklyDay: 0),
    );

    // سطر 150: اليوم بيتقرا من الإعدادات وبيرجع زي ما هو
    expect(r['weekly_vacation_day'], 0);
    // مارس 2025 فيه 5 أحد → إجازة أسبوعية 5 أيام
    expect(r['vacation_days'], 5);
    expect(r['present_days'], 26);
  });

  test('مفيش يوم إجازة أسبوعي في الإعدادات: الناتج null ومفيش إجازة أسبوعية', () {
    final r = _calc(
      month: '2025-03',
      attendance: _fill('2025-03', skipWeekday: null),
      settings: _settings(weeklyDay: null),
    );

    // سطر 150: الحساب والناتج الاتنين null
    expect(r['weekly_vacation_day'], isNull);
    expect(r['vacation_days'], 0);
    expect(r['present_days'], 31);
    expect(r['net_salary'], 3000.0);
  });

  // ============================================================
  // 11) الحدود والحالات الفارغة والاستثناءات
  // ============================================================

  test('راتب أساسي صفر: كل البنود صفر ومفيش مديونية', () {
    final r = _calc(
      month: '2025-03',
      salary: 0,
      attendance: _fill('2025-03'),
    );

    // سطر 160-162: قيمة اليوم = 0
    expect(r['base_pay'], 0.0);
    expect(r['net_salary'], 0.0);
    expect(r['debt_remaining'], 0.0);
    expect(r['present_days'], 27);
  });

  test('مفيش سجل مطابق للشهر: كل الأيام غياب (وسجل بره الشهر بيتجاهل)', () {
    // حالة 1: مفيش أي سجل خالص
    final empty = _calc(month: '2025-03', settings: _settings(weeklyDay: null));

    // سطر 392-405: مفيش سجل + مفيش إجازة = غياب
    expect(empty['present_days'], 0);
    expect(empty['absent_days'], 31);
    expect(empty['absence_deduction_days'], 93.0); // 31 × 3
    // سطر 412 + 476: 3100 - 9300
    expect(empty['net_salary'], 0.0);
    expect(empty['debt_remaining'], 0.0);
    expect((empty['attendance_details'] as List).length, 31);

    // حالة 2: فيه سجل بس بتاريخ بره الشهر (فبراير مع حساب مارس)
    final otherMonth = _calc(
      month: '2025-03',
      attendance: {'2025-02-28': _att('2025-02-28')},
      settings: _settings(weeklyDay: null),
    );

    // سطر 242-249: المفتاح المقروء من attendanceByDate هو "$month-DD" بس
    expect(otherMonth['present_days'], 0);
    expect(otherMonth['absent_days'], 31);
  });

  // ============================================================
  // خصم الانصراف المبكر (قرار المالك ٢٠٢٦-١٢-٣٠)
  //
  // القاعدة: دقائق × قيمة الدقيقة، بلا سماحية، بسقف قيمة يوم واحد،
  // ويوم الإذن/الإجازة والموظف المرن مستثنين.
  // قيمة الدقيقة هنا: 3000/30 = 100 يومي، /8 ساعات = 12.5، /60 = 0.208333
  // ============================================================

  test('الانصراف المبكر بيتخصم دقيقة بدقيقة', () {
    final attendance = _fill('2025-03');
    attendance['2025-03-03'] = _att('2025-03-03', early: 45);

    final r = _calc(month: '2025-03', attendance: attendance);

    expect(r['early_leave_minutes_total'], 45);
    expect(r['early_leave_deduction'] as double, closeTo(9.38, 0.01));
    expect(r['net_salary'] as double, closeTo(2990.62, 0.01));
  });

  test('مفيش سماحية على الانصراف المبكر (عكس التأخير)', () {
    final attendance = _fill('2025-03');
    attendance['2025-03-03'] = _att('2025-03-03', early: 45);

    final tight = _calc(month: '2025-03', attendance: attendance, graceMinutes: 0);
    final wide = _calc(month: '2025-03', attendance: attendance, graceMinutes: 120);

    expect(tight['early_leave_deduction'] as double, closeTo(9.38, 0.01));
    expect(wide['early_leave_deduction'] as double, closeTo(9.38, 0.01),
        reason: 'السماحية بتاعة التأخير مالهاش علاقة بالانصراف');
  });

  test('يوم الإذن: مفيش خصم انصراف، وخصم الإذن زي ما هو', () {
    final attendance = _fill('2025-03');
    attendance['2025-03-03'] = _att('2025-03-03',
        status: 'permission', early: 45, checkOut: '');

    final r = _calc(month: '2025-03', attendance: attendance);

    expect(r['early_leave_deduction'], 0.0);
    expect(r['permission_days'], 1);
    expect(r['permission_deduction'] as double, closeTo(100.0, 0.01),
        reason: 'absence_with_permission = يوم واحد زي ما هو');
  });

  test('يوم من غير بصمة خروج: مفيش خصم انصراف', () {
    final attendance = _fill('2025-03');
    attendance['2025-03-03'] = _att('2025-03-03', early: 0, checkOut: '');

    final r = _calc(month: '2025-03', attendance: attendance);
    expect(r['early_leave_deduction'], 0.0);
  });

  test('سقف خصم اليوم = قيمة يوم واحد', () {
    final attendance = _fill('2025-03');
    attendance['2025-03-03'] = _att('2025-03-03', early: 100000);

    final r = _calc(month: '2025-03', attendance: attendance);
    expect(r['early_leave_deduction'] as double, closeTo(100.0, 0.01));
  });

  test('الدوام المرن مستثنى من خصم الانصراف', () {
    final attendance = _fill('2025-03');
    attendance['2025-03-03'] = _att('2025-03-03', early: 45);

    final r = _calc(
      month: '2025-03',
      attendance: attendance,
      settings: _settings(flexible: true),
    );
    expect(r['early_leave_deduction'], 0.0);
  });

  test('الصافي بينزل بمقدار الخصم بالظبط', () {
    final without = _fill('2025-03');
    final withEarly = _fill('2025-03');
    withEarly['2025-03-03'] = _att('2025-03-03', early: 45);

    final a = _calc(month: '2025-03', attendance: without);
    final b = _calc(month: '2025-03', attendance: withEarly);

    final diff = (a['net_salary'] as double) - (b['net_salary'] as double);
    expect(diff, closeTo(b['early_leave_deduction'] as double, 0.01));
  });

  test('شهر بصيغة غلط بيرمي HRInvalidMonthException قبل أي حساب', () {
    // سطر 128: التحقق بيحصل أول حاجة جوه calculate
    // سطر 11: تعريف الاستثناء ورسالته العربية
    for (final bad in [
      '2025-13',
      '2025-00',
      '2025-1',
      '2025-3',
      '2025-03-01',
      'مش-شهر',
      '',
    ]) {
      expect(() => _calc(month: bad),
          throwsA(isA<HRInvalidMonthException>()), reason: bad);
    }

    // الرسالة بتذكر القيمة اللي وصلت
    expect(
      () => _calc(month: '2025-13'),
      throwsA(predicate((e) =>
          e is HRInvalidMonthException && e.toString().contains('2025-13'))),
    );

    // الشهر الصح لسه بيعدّي عادي
    expect(_calc(month: '2025-03')['month'], '2025-03');
  });

  // ============================================================
  // 12) السجلات المحذوفة (isDeleted): بتتجاهل زي فلتر is_deleted في الباك
  // ============================================================

  test('سجل حضور محذوف: بيتجاهل واليوم بيرجع غياب "بدون سجل"', () {
    final attendance = _fill('2025-03');
    attendance['2025-03-04'] = _att('2025-03-04', deleted: true);

    final r = _calc(month: '2025-03', attendance: attendance);

    // سطر 249: السجل المحذوف بيتحول null قبل فحص الأولوية
    // سطر 393: فبقى يوم ماضي من غير سجل → غياب
    expect(r['present_days'], 26);
    expect(r['absent_days'], 1);
    expect(r['absence_deduction_days'], 3.0);
    expect(r['absence_deduction'], 300.0);
    expect(r['net_salary'], 2700.0);
    expect(_detail(r, '2025-03-04')['status'], 'absent');
    expect(_detail(r, '2025-03-04')['note'], 'بدون سجل');
  });

  test('سجل غياب محذوف: مبيطبقش حالة الغياب، واليوم يبقى غياب "بدون سجل" بنفس الخصم', () {
    final attendance = _fill('2025-03');
    attendance['2025-03-04'] =
        _att('2025-03-04', status: 'absent', deleted: true);

    final r = _calc(month: '2025-03', attendance: attendance);

    // سطر 249 + 393: السجل المحذوف بيتشال، واليوم بيرجع من فرع "مفيش سجل"
    expect(r['absent_days'], 1);
    expect(r['absence_deduction'], 300.0);
    expect(r['net_salary'], 2700.0);
    // الملاحظة بقت من فرع "مفيش سجل" مش "غياب" بتاع السجل المحذوف
    expect(_detail(r, '2025-03-04')['note'], 'بدون سجل');
  });

  test('سجل محذوف في يوم إجازة أسبوعية: اليوم بيرجع إجازة مش حضور', () {
    final attendance = _fill('2025-03');
    attendance['2025-03-07'] = _att('2025-03-07', deleted: true);

    final r = _calc(month: '2025-03', attendance: attendance);

    // سطر 249 + 377: مفيش سجل → الجمعة إجازة أسبوعية مدفوعة
    expect(r['present_days'], 27);
    expect(r['vacation_days'], 4);
    expect(r['absent_days'], 0);
    expect(r['net_salary'], 3000.0);
    expect(_detail(r, '2025-03-07')['status'], 'vacation');
    expect(_detail(r, '2025-03-07')['note'], 'إجازة أسبوعية');
  });

  test('كل سجلات الشهر محذوفة = نفس نتيجة مفيش سجلات خالص', () {
    final deleted = _fill('2025-03');
    for (final date in deleted.keys.toList()) {
      deleted[date] = _att(date, deleted: true);
    }

    final withDeleted = _calc(month: '2025-03', attendance: deleted);
    final noRecords = _calc(month: '2025-03');

    for (final key in [
      'present_days',
      'absent_days',
      'vacation_days',
      'absence_deduction_days',
      'net_salary',
      'debt_remaining',
    ]) {
      expect(withDeleted[key], noRecords[key], reason: key);
    }

    expect(withDeleted['present_days'], 0);
    expect(withDeleted['absent_days'], 27);
    expect(withDeleted['vacation_days'], 4);
    expect(withDeleted['absence_deduction_days'], 81.0);
    // 27 × 3 = 81 يومًا مقصوصة على 30 يومًا (سقف الشهر) → 3000، والصافي = 3000 - 3000
    expect(withDeleted['net_salary'], 0.0);
    expect(withDeleted['debt_remaining'], 0.0);
  });

  // ============================================================
  // سقف خصم الغياب = الشهر، والسلف مش داخلة في السقف
  // ============================================================

  test('السقف: 15 يوم غياب لوحده = شهر كامل خصم مش أكتر', () {
    final attendance = _fill('2025-04');
    final keys = attendance.keys.toList()..sort();
    for (final d in keys.take(15)) {
      attendance[d] = _att(d, status: 'absent');
    }

    final r = _calc(month: '2025-04', salary: 6000, attendance: attendance);

    // 15 × 3 = 45 يوم خصم، مقصوصة على 30 يومًا؛ قيمة اليوم 6000 ÷ 30 = 200
    expect(r['absent_days'], 15);
    expect(r['absence_deduction_days'], 45.0);
    expect(r['attendance_deduction_days_raw'], 45.0);
    expect(r['attendance_deduction_days_charged'], 30.0);
    expect(r['attendance_cap_applied'], true);
    expect(r['base_pay'], 6000.0);
    expect(r['absence_deduction'], 6000.0);
    expect(r['late_deduction'], 0.0);
    expect(r['net_salary'], 0.0);
    expect(r['debt_remaining'], 0.0);
  });

  test('السقف: تأخير كتير لوحده = شهر كامل خصم مش أكتر', () {
    final attendance = _fill('2025-04');
    final keys = attendance.keys.toList()..sort();
    for (final d in keys.take(15)) {
      attendance[d] = _att(d, late: 5);
    }

    final r = _calc(
      month: '2025-04',
      salary: 6000,
      attendance: attendance,
      settings: _settings(rules: {'delay_10min': 3.0}),
      graceMinutes: 0,
    );

    // 15 يوم × 3 أيام خصم تأخير = 45 → بسقف 30 يومًا
    expect(r['delay_deduction_days'], 45.0);
    expect(r['attendance_deduction_days_charged'], 30.0);
    expect(r['absence_deduction'], 0.0);
    expect(r['late_deduction'], 6000.0);
    expect(r['net_salary'], 0.0);
    expect(r['debt_remaining'], 0.0);
  });

  test('السقف: الغياب والتأخير مجموعين مع بعض مش كل واحد لوحده', () {
    final attendance = _fill('2025-04');
    final keys = attendance.keys.toList()..sort();
    for (final d in keys.take(10)) {
      attendance[d] = _att(d, status: 'absent');
    }
    for (final d in keys.skip(10).take(5)) {
      attendance[d] = _att(d, late: 5);
    }

    final r = _calc(
      month: '2025-04',
      salary: 6000,
      attendance: attendance,
      settings: _settings(rules: {'delay_10min': 3.0}),
      graceMinutes: 0,
    );

    // غياب 10 × 3 = 30 + تأخير 5 × 3 = 15 → 45، بسقف 30
    // التوزيع بنسبة كل بند: 30 × 30/45 = 20 يومًا و 15 × 30/45 = 10 أيام
    expect(r['absence_deduction_days'], 30.0);
    expect(r['delay_deduction_days'], 15.0);
    expect(r['attendance_deduction_days_raw'], 45.0);
    expect(r['attendance_deduction_days_charged'], 30.0);
    expect(r['absence_deduction'], 4000.0);
    expect(r['late_deduction'], 2000.0);
    expect(r['absence_deduction'] + r['late_deduction'], 6000.0);
    expect(r['net_salary'], 0.0);
  });

  test('السقف شغال والشهر الثابت مقفول: غياب 15 يوم في شهر 30 يوم', () {
    final attendance = _fill('2025-04');
    final keys = attendance.keys.toList()..sort();
    for (final d in keys.take(15)) {
      attendance[d] = _att(d, status: 'absent');
    }

    final r = _calc(
      month: '2025-04',
      salary: 6000,
      attendance: attendance,
      settings: _settings(fixedMonthDays: false),
    );

    // الشهر مش ثابت: قيمة اليوم 6000 ÷ 30 = 200، والسقف أيام الشهر = 30
    expect(r['absence_deduction_days'], 45.0);
    expect(r['attendance_cap_days'], 30.0);
    expect(r['attendance_cap_applied'], true);
    expect(r['absence_deduction'], 6000.0);
    expect(r['net_salary'], 0.0);
    expect(r['debt_remaining'], 0.0);
  });

  test('السقف شغال والشهر الثابت مقفول: شهر 31 يوم السقف 31 يوم', () {
    final attendance = _fill('2025-03');
    final keys = attendance.keys.toList()..sort();
    for (final d in keys.take(15)) {
      attendance[d] = _att(d, status: 'absent');
    }

    final r = _calc(
      month: '2025-03',
      salary: 6000,
      attendance: attendance,
      settings: _settings(fixedMonthDays: false),
    );

    // قيمة اليوم 6000 ÷ 31، والسقف أيام الشهر 31 → خصم = المرتب كامل
    expect(r['attendance_cap_days'], 31.0);
    expect(r['attendance_cap_applied'], true);
    expect(r['absence_deduction'] as double, closeTo(6000.0, 0.01));
    expect(r['net_salary'] as double, closeTo(0.0, 0.01));
  });

  test('السلف بره السقف: سلفة أكبر من الصافي بتخلي الصافي سالب', () {
    final attendance = _fill('2025-04');
    final keys = attendance.keys.toList()..sort();
    for (final d in keys.take(15)) {
      attendance[d] = _att(d, status: 'absent');
    }

    final r = _calc(
      month: '2025-04',
      salary: 6000,
      attendance: attendance,
      adjustments: [_adj('loan', 2000)],
    );

    // السقف على الحضور بس: 6000 خصم حضور + 2000 سلفة → صافي -2000
    expect(r['absence_deduction'], 6000.0);
    expect(r['loans_total'], 2000.0);
    expect(r['net_salary'], -2000.0);
    expect(r['debt_remaining'], 2000.0);
  });

  // ============================================================
  // 10) نطاق الإجازات
  // ============================================================

  test('الإجازات: عامة / فرع / موظف — وكل واحدة بتطبق على نطاقها بس', () {
    final attendance = _fill('2025-03', skipWeekday: null);
    // بنشيل سجلات الأيام اللي عليها إجازة مطبقة عشان تتحسب إجازة مش حضور
    attendance.remove('2025-03-05');
    attendance.remove('2025-03-06');
    attendance.remove('2025-03-10');

    final r = _calc(
      month: '2025-03',
      attendance: attendance,
      // من غير إجازة أسبوعية عشان الحساب يبقى صافي
      settings: _settings(weeklyDay: null),
      vacations: [
        _vac('2025-03-05', branch: 'B1', name: 'إجازة الفرع'), // تطبق
        _vac('2025-03-06', name: 'إجازة عامة'), // تطبق
        _vac('2025-03-10', employee: 'E1', name: 'إجازة الموظف'), // تطبق
        _vac('2025-03-11', employee: 'E2', name: 'موظف تاني'), // متطبقش
        _vac('2025-03-12', branch: 'B2', name: 'فرع تاني'), // متطبقش
      ],
    );

    // سطر 197-209: إجازة الموظف لازم تطابق الكود، إجازة الفرع لازم تطابق الفرع، العامة للجميع
    expect(r['vacation_days'], 3);
    expect(r['present_days'], 28);
    expect(r['absent_days'], 0);
    // سطر 34 + 412: الإجازة مدفوعة بدون خصم
    expect(r['absence_deduction'], 0.0);
    expect(r['net_salary'], 3000.0);
  });

  test('سجل حضور في يوم إجازة أسبوعية: بيتحسب حضور والملاحظة بتوضح كده', () {
    final attendance = _fill('2025-03');
    // 2025-03-07 جمعة، وبنجيب لها سجل حضور
    attendance['2025-03-07'] = _att('2025-03-07');

    final r = _calc(month: '2025-03', attendance: attendance);

    // سطر 255-357: سجل الحضور له الأولوية المطلقة حتى لو اليوم إجازة
    expect(r['present_days'], 28);
    expect(r['vacation_days'], 3);
    expect(_detail(r, '2025-03-07')['status'], 'present');
    // سطر 342-349: لاحقة الملاحظة " (عمل في يوم إجازة)"
    expect(_detail(r, '2025-03-07')['note'], contains('عمل في يوم إجازة'));
  });

  test('يوم الإجازة الأسبوعي في الناتج = يوم إعدادات الموظف اللي الحساب استخدمه', () {
    // إعدادات الموظف الأحد (0)، والحضور مليان ما عدا الأحد
    final r = _calc(
      month: '2025-03',
      attendance: _fill('2025-03', skipWeekday: 0),
      settings: _settings(weeklyDay: 0),
    );

    // سطر 150: اليوم بيتقرا من الإعدادات وبيرجع زي ما هو
    expect(r['weekly_vacation_day'], 0);
    // مارس 2025 فيه 5 أحد → إجازة أسبوعية 5 أيام
    expect(r['vacation_days'], 5);
    expect(r['present_days'], 26);
  });

  test('مفيش يوم إجازة أسبوعي في الإعدادات: الناتج null ومفيش إجازة أسبوعية', () {
    final r = _calc(
      month: '2025-03',
      attendance: _fill('2025-03', skipWeekday: null),
      settings: _settings(weeklyDay: null),
    );

    // سطر 150: الحساب والناتج الاتنين null
    expect(r['weekly_vacation_day'], isNull);
    expect(r['vacation_days'], 0);
    expect(r['present_days'], 31);
    expect(r['net_salary'], 3000.0);
  });

  // ============================================================
  // 11) الحدود والحالات الفارغة والاستثناءات
  // ============================================================

  test('راتب أساسي صفر: كل البنود صفر ومفيش مديونية', () {
    final r = _calc(
      month: '2025-03',
      salary: 0,
      attendance: _fill('2025-03'),
    );

    // سطر 160-162: قيمة اليوم = 0
    expect(r['base_pay'], 0.0);
    expect(r['net_salary'], 0.0);
    expect(r['debt_remaining'], 0.0);
    expect(r['present_days'], 27);
  });

  test('مفيش سجل مطابق للشهر: كل الأيام غياب (وسجل بره الشهر بيتجاهل)', () {
    // حالة 1: مفيش أي سجل خالص
    final empty = _calc(month: '2025-03', settings: _settings(weeklyDay: null));

    // سطر 392-405: مفيش سجل + مفيش إجازة = غياب
    expect(empty['present_days'], 0);
    expect(empty['absent_days'], 31);
    expect(empty['absence_deduction_days'], 93.0); // 31 × 3
    // سطر 412 + 476: 3100 - 9300
    expect(empty['net_salary'], 0.0);
    expect(empty['debt_remaining'], 0.0);
    expect((empty['attendance_details'] as List).length, 31);

    // حالة 2: فيه سجل بس بتاريخ بره الشهر (فبراير مع حساب مارس)
    final otherMonth = _calc(
      month: '2025-03',
      attendance: {'2025-02-28': _att('2025-02-28')},
      settings: _settings(weeklyDay: null),
    );

    // سطر 242-249: المفتاح المقروء من attendanceByDate هو "$month-DD" بس
    expect(otherMonth['present_days'], 0);
    expect(otherMonth['absent_days'], 31);
  });

  // ============================================================
  // خصم الانصراف المبكر (قرار المالك ٢٠٢٦-١٢-٣٠)
  //
  // القاعدة: دقائق × قيمة الدقيقة، بلا سماحية، بسقف قيمة يوم واحد،
  // ويوم الإذن/الإجازة والموظف المرن مستثنين.
  // قيمة الدقيقة هنا: 3000/30 = 100 يومي، /8 ساعات = 12.5، /60 = 0.208333
  // ============================================================

  test('الانصراف المبكر بيتخصم دقيقة بدقيقة', () {
    final attendance = _fill('2025-03');
    attendance['2025-03-03'] = _att('2025-03-03', early: 45);

    final r = _calc(month: '2025-03', attendance: attendance);

    expect(r['early_leave_minutes_total'], 45);
    expect(r['early_leave_deduction'] as double, closeTo(9.38, 0.01));
    expect(r['net_salary'] as double, closeTo(2990.62, 0.01));
  });

  test('مفيش سماحية على الانصراف المبكر (عكس التأخير)', () {
    final attendance = _fill('2025-03');
    attendance['2025-03-03'] = _att('2025-03-03', early: 45);

    final tight = _calc(month: '2025-03', attendance: attendance, graceMinutes: 0);
    final wide = _calc(month: '2025-03', attendance: attendance, graceMinutes: 120);

    expect(tight['early_leave_deduction'] as double, closeTo(9.38, 0.01));
    expect(wide['early_leave_deduction'] as double, closeTo(9.38, 0.01),
        reason: 'السماحية بتاعة التأخير مالهاش علاقة بالانصراف');
  });

  test('يوم الإذن: مفيش خصم انصراف، وخصم الإذن زي ما هو', () {
    final attendance = _fill('2025-03');
    attendance['2025-03-03'] = _att('2025-03-03',
        status: 'permission', early: 45, checkOut: '');

    final r = _calc(month: '2025-03', attendance: attendance);

    expect(r['early_leave_deduction'], 0.0);
    expect(r['permission_days'], 1);
    expect(r['permission_deduction'] as double, closeTo(100.0, 0.01),
        reason: 'absence_with_permission = يوم واحد زي ما هو');
  });

  test('يوم من غير بصمة خروج: مفيش خصم انصراف', () {
    final attendance = _fill('2025-03');
    attendance['2025-03-03'] = _att('2025-03-03', early: 0, checkOut: '');

    final r = _calc(month: '2025-03', attendance: attendance);
    expect(r['early_leave_deduction'], 0.0);
  });

  test('سقف خصم اليوم = قيمة يوم واحد', () {
    final attendance = _fill('2025-03');
    attendance['2025-03-03'] = _att('2025-03-03', early: 100000);

    final r = _calc(month: '2025-03', attendance: attendance);
    expect(r['early_leave_deduction'] as double, closeTo(100.0, 0.01));
  });

  test('الدوام المرن مستثنى من خصم الانصراف', () {
    final attendance = _fill('2025-03');
    attendance['2025-03-03'] = _att('2025-03-03', early: 45);

    final r = _calc(
      month: '2025-03',
      attendance: attendance,
      settings: _settings(flexible: true),
    );
    expect(r['early_leave_deduction'], 0.0);
  });

  test('الصافي بينزل بمقدار الخصم بالظبط', () {
    final without = _fill('2025-03');
    final withEarly = _fill('2025-03');
    withEarly['2025-03-03'] = _att('2025-03-03', early: 45);

    final a = _calc(month: '2025-03', attendance: without);
    final b = _calc(month: '2025-03', attendance: withEarly);

    final diff = (a['net_salary'] as double) - (b['net_salary'] as double);
    expect(diff, closeTo(b['early_leave_deduction'] as double, 0.01));
  });

  test('شهر بصيغة غلط بيرمي HRInvalidMonthException قبل أي حساب', () {
    // سطر 128: التحقق بيحصل أول حاجة جوه calculate
    // سطر 11: تعريف الاستثناء ورسالته العربية
    for (final bad in [
      '2025-13',
      '2025-00',
      '2025-1',
      '2025-3',
      '2025-03-01',
      'مش-شهر',
      '',
    ]) {
      expect(() => _calc(month: bad),
          throwsA(isA<HRInvalidMonthException>()), reason: bad);
    }

    // الرسالة بتذكر القيمة اللي وصلت
    expect(
      () => _calc(month: '2025-13'),
      throwsA(predicate((e) =>
          e is HRInvalidMonthException && e.toString().contains('2025-13'))),
    );

    // الشهر الصح لسه بيعدّي عادي
    expect(_calc(month: '2025-03')['month'], '2025-03');
  });

  // ============================================================
  // 12) السجلات المحذوفة (isDeleted): بتتجاهل زي فلتر is_deleted في الباك
  // ============================================================

  test('سجل حضور محذوف: بيتجاهل واليوم بيرجع غياب "بدون سجل"', () {
    final attendance = _fill('2025-03');
    attendance['2025-03-04'] = _att('2025-03-04', deleted: true);

    final r = _calc(month: '2025-03', attendance: attendance);

    // سطر 249: السجل المحذوف بيتحول null قبل فحص الأولوية
    // سطر 393: فبقى يوم ماضي من غير سجل → غياب
    expect(r['present_days'], 26);
    expect(r['absent_days'], 1);
    expect(r['absence_deduction_days'], 3.0);
    expect(r['absence_deduction'], 300.0);
    expect(r['net_salary'], 2700.0);
    expect(_detail(r, '2025-03-04')['status'], 'absent');
    expect(_detail(r, '2025-03-04')['note'], 'بدون سجل');
  });

  test('سجل غياب محذوف: مبيطبقش حالة الغياب، واليوم يبقى غياب "بدون سجل" بنفس الخصم', () {
    final attendance = _fill('2025-03');
    attendance['2025-03-04'] =
        _att('2025-03-04', status: 'absent', deleted: true);

    final r = _calc(month: '2025-03', attendance: attendance);

    // سطر 249 + 393: السجل المحذوف بيتشال، واليوم بيرجع من فرع "مفيش سجل"
    expect(r['absent_days'], 1);
    expect(r['absence_deduction'], 300.0);
    expect(r['net_salary'], 2700.0);
    // الملاحظة بقت من فرع "مفيش سجل" مش "غياب" بتاع السجل المحذوف
    expect(_detail(r, '2025-03-04')['note'], 'بدون سجل');
  });

  test('سجل محذوف في يوم إجازة أسبوعية: اليوم بيرجع إجازة مش حضور', () {
    final attendance = _fill('2025-03');
    attendance['2025-03-07'] = _att('2025-03-07', deleted: true);

    final r = _calc(month: '2025-03', attendance: attendance);

    // سطر 249 + 377: مفيش سجل → الجمعة إجازة أسبوعية مدفوعة
    expect(r['present_days'], 27);
    expect(r['vacation_days'], 4);
    expect(r['absent_days'], 0);
    expect(r['net_salary'], 3000.0);
    expect(_detail(r, '2025-03-07')['status'], 'vacation');
    expect(_detail(r, '2025-03-07')['note'], 'إجازة أسبوعية');
  });

  test('كل سجلات الشهر محذوفة = نفس نتيجة مفيش سجلات خالص', () {
    final deleted = _fill('2025-03');
    for (final date in deleted.keys.toList()) {
      deleted[date] = _att(date, deleted: true);
    }

    final withDeleted = _calc(month: '2025-03', attendance: deleted);
    final noRecords = _calc(month: '2025-03');

    for (final key in [
      'present_days',
      'absent_days',
      'vacation_days',
      'absence_deduction_days',
      'net_salary',
      'debt_remaining',
    ]) {
      expect(withDeleted[key], noRecords[key], reason: key);
    }

    expect(withDeleted['present_days'], 0);
    expect(withDeleted['absent_days'], 27);
    expect(withDeleted['vacation_days'], 4);
    expect(withDeleted['absence_deduction_days'], 81.0);
    // 27 × 3 = 81 يومًا مقصوصة على 30 يومًا (سقف الشهر) → 3000، والصافي = 3000 - 3000
    expect(withDeleted['net_salary'], 0.0);
    expect(withDeleted['debt_remaining'], 0.0);
  });

  // ============================================================
  // سقف خصم الغياب = الشهر، والسلف مش داخلة في السقف
  // ============================================================

  test('سقف الغياب: 15 يوم غياب في شهر 30 يوم = خصم شهر كامل مش أكتر', () {
    final attendance = _fill('2025-04');
    final keys = attendance.keys.toList()..sort();
    for (final d in keys.take(15)) {
      attendance[d] = _att(d, status: 'absent');
    }

    final r = _calc(month: '2025-04', salary: 6000, attendance: attendance);

    // 15 × 3 = 45 يوم خصم، مقصوصة على 30 يومًا؛ قيمة اليوم 6000 ÷ 30 = 200
    expect(r['absent_days'], 15);
    expect(r['absence_deduction_days'], 45.0);
    expect(r['base_pay'], 6000.0);
    expect(r['absence_deduction'], 6000.0);
    expect(r['net_salary'], 0.0);
    expect(r['debt_remaining'], 0.0);
  });

  test('السلف بره السقف: سلفة أكبر من الصافي بتخلي الصافي سالب', () {
    final attendance = _fill('2025-04');
    final keys = attendance.keys.toList()..sort();
    for (final d in keys.take(15)) {
      attendance[d] = _att(d, status: 'absent');
    }

    final r = _calc(
      month: '2025-04',
      salary: 6000,
      attendance: attendance,
      adjustments: [_adj('loan', 2000)],
    );

    // السقف على الغياب بس: 6000 خصم غياب + 2000 سلفة → صافي -2000
    expect(r['absence_deduction'], 6000.0);
    expect(r['loans_total'], 2000.0);
    expect(r['net_salary'], -2000.0);
    expect(r['debt_remaining'], 2000.0);
  });

  test('تسوية محذوفة: بتتشال من الإجماليات ومن السطور', () {
    final r = _calc(
      month: '2025-03',
      attendance: _fill('2025-03'),
      adjustments: [
        _adj('bonus', 200, deleted: true), // محذوفة → متتعدش
        _adj('bonus', 100),
        _adj('deduction', 50, deleted: true), // محذوفة → متتعدش
        _adj('loan', 100),
      ],
    );

    // سطر 432: القفز قبل تجميع أي مبلغ
    expect(r['bonuses_total'], 100.0);
    expect(r['deductions_total'], 0.0);
    expect(r['loans_total'], 100.0);
    // سطر 476: 3100 + 100 - 100
    expect(r['net_salary'], 3000.0);

    final lines = (r['adjustment_lines'] as List).cast<Map<String, dynamic>>();
    expect(lines.length, 2);
    expect(lines[0]['label'], 'مكافأة');
    expect(lines[0]['amount'], 100.0);
    expect(lines[1]['amount'], -100.0);
  });

  test('لو كل التسويات محذوفة: مفيش سطور ومفيش أثر على الصافي', () {
    final r = _calc(
      month: '2025-03',
      attendance: _fill('2025-03'),
      adjustments: [
        _adj('bonus', 500, deleted: true),
        _adj('loan', 300, deleted: true),
      ],
    );

    expect(r['bonuses_total'], 0.0);
    expect(r['loans_total'], 0.0);
    expect((r['adjustment_lines'] as List).isEmpty, isTrue);
    expect(r['net_salary'], 3000.0);
  });

  // ============================================================
  // 13) التقريب: نفس round(x, 2) في Python
  // ============================================================

  test('2.675 بتنزل لـ2.67 زي Python (مش 2.68)', () {
    final r = _calc(
      month: '2025-03',
      attendance: _fill('2025-03'),
      adjustments: [_adj('bonus', 2.675)],
    );

    // سطر 564: القيمة الثنائية لـ2.675 أقل من 2.675 الحقيقية فبتنزل
    expect(r['bonuses_total'], 2.67);
  });

  test('حالة النصف بالظبط بتتقرب للزوجي: 0.125 → 0.12', () {
    final r = _calc(
      month: '2025-03',
      attendance: _fill('2025-03'),
      adjustments: [_adj('bonus', 0.125)],
    );

    // سطر 572: 12.5 → 12 (زوجي) مش 13
    expect(r['bonuses_total'], 0.12);
    expect(r['net_salary'], 3000.12);
  });

  test('الصافي السالب بيتقرب بنفس القاعدة', () {
    final r = _calc(
      month: '2025-03',
      attendance: _fill('2025-03'),
      adjustments: [_adj('deduction', 3100.125)],
    );

    // سطر 564: 3100.125 → 3100.12 (12 زوجي)، والصافي -0.125 → -0.12
    expect(r['deductions_total'], 3100.12);
    expect(r['net_salary'], -100.12);
    expect(r['debt_remaining'], 100.12);
  });
}
