// اختبارات: كاش فترة السماح المحلي + قراءتها من رد تقرير المرتب.
//
// القاعدة: الحساب المحلي بياخد فترة السماح من الكاش المحلي (اللي بيتغذى
// من رد تقرير السيرفر) بدل ١٥ الثابت، وبيشتغل أوفلاين بدون أي طلب سيرفر.
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:islam_app/models/hr_salary_report_model.dart';
import 'package:islam_app/services/hr_grace_cache.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('مفيش قيمة متخزنة → الافتراضي ١٥ زي الباك', () async {
    expect(await HRGraceCache.read('C1', 'B1'), 15);
  });

  test('القيمة بتتخزن لكل شركة+فرع وتتقرأ تاني', () async {
    await HRGraceCache.write('C1', 'B1', 30);
    await HRGraceCache.write('C1', 'B2', 5);

    expect(await HRGraceCache.read('C1', 'B1'), 30);
    expect(await HRGraceCache.read('C1', 'B2'), 5);
    expect(await HRGraceCache.read('C2', 'B1'), 15,
        reason: 'شركة تانية مالهاش قيمة متخزنة');
  });

  test('الفرع الفاضي (إعدادات الشركة) له مفتاحه المستقل', () async {
    await HRGraceCache.write('C1', '', 45);
    expect(await HRGraceCache.read('C1', ''), 45);
    expect(await HRGraceCache.read('C1', 'B1'), 15);
  });

  test('قيمة غير صالحة (صفر أو أقل) مش بتتخزن', () async {
    await HRGraceCache.write('C1', 'B1', 0);
    expect(await HRGraceCache.read('C1', 'B1'), 15);
  });

  test('رد التقرير بيقرا grace_minutes، ولو مش موجود يرجع ١٥', () {
    final withGrace = HRSalaryReportModel.fromMap({
      'company_code': 'C1',
      'branch_code': 'B1',
      'employee_code': 'E1',
      'grace_minutes': 30,
    });
    expect(withGrace.graceMinutes, 30);

    final legacy = HRSalaryReportModel.fromMap({
      'company_code': 'C1',
      'branch_code': 'B1',
      'employee_code': 'E1',
    });
    expect(legacy.graceMinutes, 15, reason: 'رد قديم من غير الحقل');
  });
}
