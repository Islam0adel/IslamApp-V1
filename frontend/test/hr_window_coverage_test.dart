// شهور نافذة المزامنة: التغطية بتتعلّم من المزامنة، والقراءة من الكاش.
//
// يغطي:
//  1) بصمة النطاق ثابتة مهما كان ترتيب مفاتيح صلاحيات HR أو ترتيب الفروع،
//     والبصمة القديمة (بترتيب مختلف) تفضل مطابقة.
//  2) بعد تجهيز شهور النافذة: حضور وتسويات الشهر بتتقرا من الكاش بدون أي طلب
//     لكل موظف.
//  3) أوفلاين: لو الشهر مش مغطى والشبكة واقعة، بنعرض اللي محفوظ بدل ما الشهر
//     يبقى فاضي.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:islam_app/services/cache_partitions.dart';
import 'package:islam_app/services/hr_service.dart';
import 'package:islam_app/services/permissions_service.dart';

import 'commercial_queue_regression_test.dart' as fake;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = fake.FakeCore();
  FirebaseAuthPlatform.instance = fake.FakeAuth();

  late Directory dir;

  setUpAll(() async {
    dir = Directory.systemTemp.createTempSync('hr_window_');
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

  void rights({List<String> branches = const ['01']}) =>
      PermissionsService().debugSetPermissionsForTest({
        'الموارد البشرية': {
          'canOpenAttendancePage': true,
          'canViewAdjustments': true,
          'canViewEmployees': true,
          'canViewBranchSalaryReport': true,
        }
      },
          role: 'employee',
          loaded: true,
          branches: branches,
          viewableEmployees: null);

  setUp(() async {
    await CachePartitions.box('coding_box').clear();
    rights();
  });

  String monthOf(DateTime dt) =>
      '${dt.year}-${dt.month.toString().padLeft(2, '0')}';
  final String month = monthOf(DateTime.now());

  test('بصمة النطاق ثابتة مهما كان ترتيب المفاتيح والفروع', () {
    final ps = PermissionsService();
    rights(branches: const ['01', '02']);
    final scope = ps.hrCoverageScope;
    final employeeScope = ps.hrEmployeeCoverageScope;

    // نفس الصلاحيات بترتيب مفاتيح مختلف، ونفس الفروع بترتيب مختلف
    ps.debugSetPermissionsForTest({
      'الموارد البشرية': {
        'canViewBranchSalaryReport': true,
        'canViewEmployees': true,
        'canViewAdjustments': true,
        'canOpenAttendancePage': true,
      }
    },
        role: 'employee',
        loaded: true,
        branches: const ['02', '01'],
        viewableEmployees: null);

    expect(ps.hrCoverageScope, scope);
    expect(ps.hrEmployeeCoverageScope, employeeScope);
  });

  test('بصمة قديمة بترتيب مختلف تفضل مطابقة', () {
    final ps = PermissionsService();
    final current = ps.hrEmployeeCoverageScope;
    final decoded = jsonDecode(current) as List;
    final perms = Map<String, dynamic>.from(decoded[3] as Map);
    final legacy = jsonEncode([
      decoded[0],
      decoded[1],
      decoded[2],
      {for (final k in perms.keys.toList().reversed) k: perms[k]},
      (decoded[4] as List).reversed.toList(),
    ]);
    expect(legacy == current, isFalse);
    expect(PermissionsService.scopeMatches(legacy, current), isTrue);
  });

  test('بعد تجهيز النافذة: الشهر بيتقرا من الكاش بدون أي طلب', () async {
    final requests = <String>[];
    await http.runWithClient(() async {
      await HRService().ensureWindowCoverage('C1');
      // 7 شهور × (حضور + تسويات) مرة واحدة، مش لكل موظف
      expect(requests.length, lessThanOrEqualTo(14));
      expect(
          HRService().isAttendanceMonthCovered(
              companyCode: 'C1', employeeCode: 'E1', month: month),
          isTrue);

      requests.clear();
      await HRService().getEmployeeMonthAttendance(
          companyCode: 'C1', employeeCode: 'E1', month: month);
      await HRService().getAdjustmentsForMonth(
          companyCode: 'C1', month: month, branchCode: '01');
      await HRService().getEmployeeAdjustments(
          companyCode: 'C1', employeeCode: 'E1', month: month);
    }, () => MockClient((r) async {
      requests.add('${r.method} ${r.url.path}');
      if (r.url.path.contains('/hr/attendance/list/')) {
        return http.Response(
            jsonEncode([
              {
                'employee_code': 'E1',
                'branch_code': '01',
                'date': '$month-01',
                'status': 'present'
              }
            ]),
            200);
      }
      if (r.url.path.contains('/hr/adjustments/list/')) {
        return http.Response(
            jsonEncode([
              {
                'id': 1,
                'employee_code': 'E1',
                'branch_code': '01',
                'month': month,
                'type': 'bonus',
                'amount': 50
              }
            ]),
            200);
      }
      return http.Response('[]', 200);
    }));
    expect(requests, isEmpty);
  });

  test('أوفلاين: شهر مش مغطى والشبكة واقعة → بنعرض المحفوظ', () async {
    await CachePartitions.box('coding_box').put('C1_hr_attendance', <dynamic>[
      {
        'employee_code': 'E1',
        'branch_code': '01',
        'date': '$month-02',
        'status': 'present'
      }
    ]);
    final rows = await http.runWithClient(
        () => HRService().getEmployeeMonthAttendance(
            companyCode: 'C1', employeeCode: 'E1', month: month),
        () => MockClient(
            (r) async => throw http.ClientException('offline')));
    expect(rows.keys, ['$month-02']);
  });
}
