// الشهر الثابت ٣٠: الشهر الكامل = ٣٠ يومًا مهما كان طوله (قرار إسلام ٢٠٢٦-١٢-٣٠)
import 'package:flutter_test/flutter_test.dart';
import 'package:islam_app/models/hr_models.dart';
import 'package:islam_app/services/hr_salary_calculator.dart';

HREmployeeSettingsModel _settings({required bool fixed}) =>
    HREmployeeSettingsModel(
      companyCode: 'C1',
      employeeCode: 'E1',
      workHours: 9,
      weeklyVacationDay: 5,
      useFixedMonthDays: fixed,
    );

HRAttendanceModel _att(String date, {String status = 'present', int late = 0}) =>
    HRAttendanceModel(
      companyCode: 'C1',
      branchCode: 'B1',
      employeeCode: 'E1',
      date: date,
      status: status,
      checkIn: '09:00',
      checkOut: '17:00',
      lateMinutes: late,
      earlyLeaveMinutes: 0,
      overtimeMinutes: 0,
      notes: '',
      isDeleted: false,
    );

Map<String, dynamic> _calc(String month, {required bool fixed,
    Map<String, HRAttendanceModel>? attendance}) =>
    HRSalaryCalculator.calculate(
      companyCode: 'C1',
      employeeCode: 'E1',
      employeeName: 'موظف تجريبي',
      month: month,
      baseSalary: 6000,
      branchCode: 'B1',
      employeeSettings: _settings(fixed: fixed),
      attendanceByDate: attendance ?? const {},
      vacations: const [],
      adjustments: const [],
      graceMinutes: 15,
      overtimeMultiplier: 1.5,
    );

/// كل أيام العمل في شهر (ما عدا الجمعة) حضور، مع استثناءات محددة.
Map<String, HRAttendanceModel> _monthAttendance(
    int year, int month, int days,
    {Set<int> absent = const {}, Map<int, int> late = const {}}) {
  final out = <String, HRAttendanceModel>{};
  for (var d = 1; d <= days; d++) {
    if (DateTime(year, month, d).weekday == DateTime.friday) continue;
    final date = '$year-${month.toString().padLeft(2, '0')}-'
        '${d.toString().padLeft(2, '0')}';
    out[date] = _att(date,
        status: absent.contains(d) ? 'absent' : 'present',
        late: late[d] ?? 0);
  }
  return out;
}

void main() {
  // ٢٨ / ٢٩ / ٣٠ / ٣١ — السويت مفتوح: الأساس ٦٠٠٠ في الأربعة
  const cases = <String, List<int>>{
    '2026-02': [2026, 2, 28],
    '2024-02': [2024, 2, 29],
    '2026-11': [2026, 11, 30],
    '2026-12': [2026, 12, 31],
  };

  for (final entry in cases.entries) {
    final month = entry.key;
    final days = entry.value[2];
    test('شهر $days يوم مكتمل — السويت مفتوح: الأساس ٦٠٠٠', () {
      final r = _calc(month, fixed: true);
      expect(r['work_days'], days);
      expect(r['base_pay'] as double, closeTo(6000.0, 0.01));
    });

    test('شهر $days يوم مكتمل — السويت مقفول: الأساس ٦٠٠٠ برضه', () {
      final r = _calc(month, fixed: false);
      expect(r['base_pay'] as double, closeTo(6000.0, 0.01));
    });
  }

  test('قيمة اليوم ٢٠٠ مع السويت مفتوح و٢١٤.٢٩ بدون في فبراير', () {
    // غياب يوم واحد = ٣ أيام خصم (قاعدة الغياب)
    final attFixed = _monthAttendance(2026, 2, 28, absent: {2});
    final fixed = _calc('2026-02', fixed: true, attendance: attFixed);
    expect(fixed['absence_deduction'] as double, closeTo(600.0, 0.01));

    final off = _calc('2026-02', fixed: false, attendance: attFixed);
    expect(off['absence_deduction'] as double, closeTo(642.86, 0.01));
  });

  test('مثال إسلام: ٦٠٠٠، فبراير، غايب يومين، متأخر ساعة', () {
    final att = _monthAttendance(2026, 2, 28,
        absent: {2, 3}, late: {4: 60});
    final r = _calc('2026-02', fixed: true, attendance: att);
    expect(r['base_pay'] as double, closeTo(6000.0, 0.01));
    expect(r['absent_days'], 2);
    // ٢ غياب × ٣ أيام = ٦ أيام × ٢٠٠ = ١٢٠٠
    expect(r['absence_deduction'] as double, closeTo(1200.0, 0.01));
    // ٦٠ دقيقة − ١٥ سماحية = ٤٥ → شريحة نص يوم = ١٠٠
    expect(r['late_deduction'] as double, closeTo(100.0, 0.01));
    expect(r['net_salary'] as double, closeTo(4700.0, 0.01));
  });

  test('غياب كتير في شهر ٣١ بيتسقّف على ٣٠ يوم خصم', () {
    final att = _monthAttendance(2026, 12, 31,
        absent: {1, 2, 3, 5, 6, 7, 8, 9, 10, 12, 13});
    final r = _calc('2026-12', fixed: true, attendance: att);
    // ١١ × ٣ = ٣٣ → ٣٠ × ٢٠٠ = ٦٠٠٠ (مش ٦٦٠٠)
    expect(r['absence_deduction'] as double, closeTo(6000.0, 0.01));
  });
}
