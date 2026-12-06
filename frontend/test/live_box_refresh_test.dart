// التحديث اللحظي من الصناديق المحلية: لا يفتح أي طلب شبكة.
//
// يغطي:
//  1) StockBalanceService.calculateBalances(refreshEvents: false) لا يطلب حركة المخزون،
//     والسلوك الافتراضي (بدون المعامل) ما زال يجددها كما قبل التغيير.
//  2) شروط "محلي بالكامل" في HRService التي تعتمد عليها صفحتا الحضور والإجازات
//     قبل أي إعادة تحميل من حدث WebSocket.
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
import 'package:islam_app/services/stock_balance_service.dart';

import 'commercial_queue_regression_test.dart' as fake;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;

  setUpAll(() async {
    FirebasePlatform.instance = fake.FakeCore();
    FirebaseAuthPlatform.instance = fake.FakeAuth();
    dir = Directory.systemTemp.createTempSync('live_box_');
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

  group('StockBalanceService: معامل refreshEvents', () {
    test('refreshEvents=false لا يرسل طلب حركة المخزون', () async {
      var stockEventsRequests = 0;
      await http.runWithClient(
        () async {
          final items = await StockBalanceService.calculateBalances(
            companyCode: 'C1',
            branchCode: '1',
            storeCode: 'S1',
            toDate: DateTime(2026, 12, 6),
            refreshEvents: false,
          );
          expect(items, isA<List<Map<String, dynamic>>>());
        },
        () => MockClient((request) async {
          if (request.url.path.contains('/commercial/stock-events/')) {
            stockEventsRequests++;
          }
          return http.Response('[]', 200);
        }),
      );
      expect(stockEventsRequests, 0);
    });

    test('الافتراضي (بدون المعامل) لا يرسل أي طلب: القراءة من الكاش فقط', () async {
      // العقد القديم كان بيجدد حركة المخزون من الشبكة عند كل فتح. المستخدم قرر
      // إن القراءة والحساب من الكاش والسيرفر للتحديث اليدوي فقط.
      final box = CachePartitions.box('commercial_stock_events_box');
      await box.delete('C1_synced_at');

      var stockEventsRequests = 0;
      await http.runWithClient(
        () async {
          await StockBalanceService.calculateBalances(
            companyCode: 'C1',
            branchCode: '1',
            storeCode: 'S1',
            toDate: DateTime(2026, 12, 6),
          );
        },
        () => MockClient((request) async {
          if (request.url.path.contains('/commercial/stock-events/')) {
            stockEventsRequests++;
          }
          return http.Response('[]', 200);
        }),
      );
      expect(stockEventsRequests, 0);
    });

    test('refreshEvents=true (زر التحديث اليدوي) يجدد حركة المخزون', () async {
      // نمسح بصمة آخر تجديد حتى لا يسقط الطلب بسبب نافذة الـ30 ثانية
      final box = CachePartitions.box('commercial_stock_events_box');
      await box.delete('C1_synced_at');

      var stockEventsRequests = 0;
      await http.runWithClient(
        () async {
          await StockBalanceService.calculateBalances(
            companyCode: 'C1',
            branchCode: '1',
            storeCode: 'S1',
            toDate: DateTime(2026, 12, 6),
            refreshEvents: true,
          );
        },
        () => MockClient((request) async {
          if (request.url.path.contains('/commercial/stock-events/')) {
            stockEventsRequests++;
          }
          return http.Response('[]', 200);
        }),
      );
      expect(stockEventsRequests, 1);
    });
  });

  group('HRService: شروط "محلي بالكامل"', () {
    final codingBox = () => CachePartitions.box('coding_box');

    setUp(() async {
      await codingBox().clear();
    });

    test('بدون إعدادات الموظف: مش محلي', () async {
      final service = HRService();
      await codingBox().put('C1_hr_vacations', <dynamic>[]);
      expect(
        service.isEmployeeDataLocal(
            companyCode: 'C1', employeeCode: 'E1'),
        isFalse,
      );
    });

    test('إعدادات وإجازات موجودة: محلي، وشهر غير مغطى للتسويات يمنعه', () async {
      final service = HRService();
      await codingBox().put('C1_hr_vacations', <dynamic>[]);
      await codingBox().put('C1_hr_employee_settings', <dynamic>[
        {'employee_code': 'E1', 'work_days': 26}
      ]);
      expect(
        service.isEmployeeDataLocal(
            companyCode: 'C1', employeeCode: 'E1'),
        isTrue,
      );
      // التسويات لشهر مش مغطى: الصفحة تمنع إعادة التحميل (ممكن تفتح طلب شبكة)
      expect(
        service.isEmployeeDataLocal(
            companyCode: 'C1',
            employeeCode: 'E1',
            adjustmentsMonth: '2026-12'),
        isFalse,
      );
    });

    test('إعدادات موظف غير موجود في صندوق متزامن: افتراضي من الكاش بدون طلب',
        () async {
      // القاعدة الجديدة: الصفحة ما بتروحش للسيرفر لصف ناقص (السيرفر أصلًا
      // بيرجع الافتراضي والسوكت بيضيف أي صف جديد).
      await codingBox().put('C1_hr_employee_settings', <dynamic>[]);
      // مستخدم عنده مزامنة الإعدادات (يعني الصندوق اتعمل له full sync)
      PermissionsService().debugSetPermissionsForTest({
        'الموارد البشرية': {'canOpenAttendancePage': true}
      },
          role: 'employee',
          loaded: true,
          branches: const ['B1'],
          viewableEmployees: const ['E9']);
      addTearDown(() => PermissionsService().reset());
      var requests = 0;
      final model = await http.runWithClient(
        () => HRService()
            .getEmployeeSettings(companyCode: 'C1', employeeCode: 'E9'),
        () => MockClient((request) async {
          requests++;
          return http.Response('{}', 200);
        }),
      );
      expect(model.employeeCode, 'E9');
      expect(requests, 0);
    });

    test('شهر الحضور غير المغطى مش محلي', () async {
      final service = HRService();
      expect(
        service.isAttendanceMonthCovered(
            companyCode: 'C1', employeeCode: 'E1', month: '2026-12'),
        isFalse,
      );
    });
  });
}
