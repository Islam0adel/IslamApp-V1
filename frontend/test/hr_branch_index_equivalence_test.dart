// فهارس إجمالي الرواتب: نفس الأرقام بالحرف مقارنة بمسار الحساب لكل موظف
// على حدة، ومن غير أي طلب شبكة.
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
import 'package:islam_app/services/permissions_service.dart';

import 'commercial_queue_regression_test.dart' as fake;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = fake.FakeCore();
  FirebaseAuthPlatform.instance = fake.FakeAuth();

  late Directory dir;
  final month = '2026-12';

  setUpAll(() async {
    dir = Directory.systemTemp.createTempSync('hr_branch_index_');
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
      for (final code in ['E1', 'E2', 'E3'])
        {
          'code': code,
          'name': 'موظف $code',
          'branch_code': '01',
          'salary': 6000.0,
          'is_deleted': false,
        }
    ]);
    await box.put('C1_hr_employee_settings', <dynamic>[
      for (final code in ['E1', 'E2', 'E3'])
        {
          'employee_code': code,
          'company_code': 'C1',
          'work_days': 26,
          'daily_hours': 8,
        }
    ]);
    await box.put('C1_hr_attendance', <dynamic>[
      for (final code in ['E1', 'E2', 'E3'])
        for (var day = 1; day <= 20; day++)
          {
            'employee_code': code,
            'branch_code': '01',
            'date': '$month-${day.toString().padLeft(2, '0')}',
            'status': day == 20 ? 'absent' : 'present',
            'late_minutes': day == 5 ? 30 : 0,
          }
    ]);
    await box.put('C1_hr_adjustments', <dynamic>[
      {
        'id': 1,
        'employee_code': 'E1',
        'branch_code': '01',
        'month': month,
        'type': 'bonus',
        'amount': 250.0,
      },
      {
        'id': 2,
        'employee_code': 'E2',
        'branch_code': '01',
        'month': month,
        'type': 'deduction',
        'amount': 100.0,
      },
      {
        'id': 3,
        'employee_code': 'E3',
        'branch_code': '01',
        'month': month,
        'type': 'loan',
        'amount': 500.0,
      },
    ]);
    await box.put('C1_hr_vacations', <dynamic>[
      {
        'id': 9,
        'branch_code': '01',
        'date': '$month-10',
        'type': 'official',
      }
    ]);
  });

  test('إجمالي الرواتب بالفهارس = مجموع الحساب الفردي، وبدون أي طلب', () async {
    final requests = <String>[];
    await http.runWithClient(() async {
      final totals = await HRReportService()
          .getBranchSalariesTotals(companyCode: 'C1', month: month);
      expect(totals, isNotNull);
      // مسار الإجمالي بالفهارس: صفر طلب
      expect(requests, isEmpty);
      requests.clear();

      double sumNet = 0;
      for (final code in ['E1', 'E2', 'E3']) {
        final report = await HRReportService().getSalaryReport(
          companyCode: 'C1',
          employeeCode: code,
          month: month,
          useCache: false,
        );
        expect(report, isNotNull, reason: code);
        sumNet += report!.netSalary;
      }
      final totalsMap = totals!['totals'] as Map;
      expect(
        (totalsMap['total_net_salary'] as num).toDouble(),
        closeTo(sumNet, 0.011),
      );
      final rows = (totals['employees'] as List).whereType<Map>().toList();
      expect(rows.length, 3);
      expect(rows.map((r) => r['employee_code']).toList(), ['E1', 'E2', 'E3']);
    }, () => MockClient((r) async {
      requests.add(r.url.path);
      return http.Response('{}', 500);
    }));
    // الطلبات اللي فوق كلها من مسار المقارنة (قراءة موظف واحد لشهر غير معلّم)،
    // مش من مسار الإجمالي.
  });
}
