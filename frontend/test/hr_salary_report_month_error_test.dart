// تقرير الراتب: شهر بصيغة غلط لازم يوصل للمستخدم كاستثناء واضح
//
// قبل التعديل كان getSalaryReport بيمسك أي استثناء من الحساب المحلي
// (بما فيه HRInvalidMonthException) ويكمّل على الباك، فالرسالة العربية
// عمرها ما كانت توصل للشاشة.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:islam_app/services/cache_partitions.dart';
import 'package:islam_app/services/hr_report_service.dart';
import 'package:islam_app/services/hr_salary_calculator.dart';
import 'package:islam_app/services/permissions_service.dart';

import 'commercial_queue_regression_test.dart' as fake;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = fake.FakeCore();
  FirebaseAuthPlatform.instance = fake.FakeAuth();

  late Directory dir;
  // شهر ماضي كامل عشان التست يبقى مستقل عن تاريخ اليوم: الحاسبة بتحسب الأيام
  // اللي عدّت من الشهر الحالي، فبتتغير نتيجتها مع كل يوم.
  const goodMonth = '2026-11';
  const badMonth = '2025-13';

  setUpAll(() async {
    dir = Directory.systemTemp.createTempSync('hr_month_error_');
    Hive.init(dir.path);
    SharedPreferences.setMockInitialValues({'company_code': 'C1'});
    CachePartitions.enable();
    fake.currentUid = 'U1';
    await CachePartitions.activate('U1', 'C1');
  });

  tearDownAll(() async {
    CachePartitions.suspend();
    await Hive.close();
  });

  setUp(() async {
    PermissionsService().debugSetPermissionsForTest({
      'الموارد البشرية': {
        'canOpenReportPage': true,
        'canViewBranchSalaryReport': true,
        'canViewSalaryAmounts': true,
        'canViewEmployees': true,
      }
    }, role: 'super_admin', loaded: true, branches: const ['01']);

    final box = CachePartitions.box('coding_box');
    await box.clear();
    await box.put('C1_employees', <dynamic>[
      {
        'code': 'E1',
        'name': 'موظف E1',
        'branch_code': '01',
        'salary': 6000.0,
        'is_deleted': false,
      }
    ]);
    await box.put('C1_hr_employee_settings', <dynamic>[
      {'employee_code': 'E1', 'company_code': 'C1'}
    ]);
    await box.put('C1_hr_attendance', <dynamic>[
      for (var day = 1; day <= 30; day++)
        {
          'employee_code': 'E1',
          'branch_code': '01',
          'date': '$goodMonth-${day.toString().padLeft(2, '0')}',
          'status': 'present',
        }
    ]);
    await box.put('C1_hr_adjustments', <dynamic>[]);
    await box.put('C1_hr_vacations', <dynamic>[]);
  });

  test('شهر صح: الحساب المحلي بيوصل ويطلّع تقرير', () async {
    await http.runWithClient(() async {
      final report = await HRReportService().getSalaryReport(
        companyCode: 'C1',
        employeeCode: 'E1',
        month: goodMonth,
        useCache: false,
        includePending: false,
      );
      expect(report, isNotNull);
      final r = report!;
      // الشهر كله عدّى وكل أيامه حضور: الأساس كامل (6000) ومفيش أي خصم غياب
      expect(r.presentDays, 30);
      expect(r.absentDays, 0);
      expect(r.absenceDeduction, 0.0);
      expect(r.netSalary, 6000.0);
    }, () => MockClient((_) async => http.Response('[]', 200,
        headers: {'content-type': 'application/json'})));
  });

  test('شهر بصيغة غلط: بيطلع HRInvalidMonthException ومبيكمّلش على الباك',
      () async {
    final urls = <String>[];
    await http.runWithClient(() async {
      await expectLater(
        HRReportService().getSalaryReport(
          companyCode: 'C1',
          employeeCode: 'E1',
          month: badMonth,
          useCache: false,
          includePending: false,
        ),
        throwsA(isA<HRInvalidMonthException>()),
      );
    }, () => MockClient((request) async {
          urls.add(request.url.toString());
          return http.Response('[]', 200,
              headers: {'content-type': 'application/json'});
        }));

    // مفيش أي محاولة لجلب تقرير الشهر الغلط من الباك
    expect(urls.where((u) => u.contains('/hr/reports/salary/')), isEmpty);
  });
}
