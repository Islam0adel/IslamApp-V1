import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:islam_app/services/permissions_service.dart';
import 'package:islam_app/views/dashboard/advanced_reports_page.dart';
import 'commercial_queue_regression_test.dart' as f;

// تقرير 15 (صافي ربح الفترة): المبيعات من تصنيفات المبيعات بس،
// والنسبة لكل بند = قيمة البند ÷ إجمالي المبيعات × 100.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = f.FakeCore();
  FirebaseAuthPlatform.instance = f.FakeAuth();
  late Directory dir;
  const names = [
    'daily_transactions_box',
    'coding_box',
    'sales_box',
    'sales_returns_box',
    'supplier_box',
    'supplier_settlement_box',
    'stock_transfers_box',
    'inventory_box',
    'commercial_stock_events_box',
    'cache_meta_box',
  ];

  String day(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  setUpAll(() {
    dir = Directory.systemTemp.createTempSync('net_profit_report_');
    Hive.init(dir.path);
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    f.currentUid = 'uid-A';
    for (final name in names) {
      await Hive.openBox(name);
      await Hive.box(name).clear();
    }
    PermissionsService().debugSetPermissionsForTest(
        {
          'التقارير': {'صافي ربح الفترة': true},
          'التكويد': {'عرض سعر الجملة': true},
        },
        role: 'employee',
        branches: ['all']);
    final now = DateTime.now();
    final d = day(now.subtract(const Duration(days: 5)));
    // مبيعات: تصنيف "ايراد" 1000
    await Hive.box('daily_transactions_box').put('t1', {
      'id': 't1',
      'company_code': 'C1',
      'branch_code': 'B1',
      'date': d,
      'type': 'وارد',
      'category': 'ايراد',
      'amount': 1000.0,
      'is_deleted': false,
    });
    // وارد بس مش مبيعات: "تحصيل عملاء" 500
    await Hive.box('daily_transactions_box').put('t2', {
      'id': 't2',
      'company_code': 'C1',
      'branch_code': 'B1',
      'date': d,
      'type': 'وارد',
      'category': 'تحصيل عملاء',
      'amount': 500.0,
      'is_deleted': false,
    });
    // أرباح موزعة 100
    await Hive.box('daily_transactions_box').put('t3', {
      'id': 't3',
      'company_code': 'C1',
      'branch_code': 'B1',
      'date': d,
      'type': 'صادر',
      'category': 'ارباح',
      'amount': 100.0,
      'is_deleted': false,
    });
  });

  tearDownAll(() {
    dir.deleteSync(recursive: true);
  });

  Future<void> drain(WidgetTester tester) async {
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      if (find.byType(DataTable).evaluate().isNotEmpty) break;
    }
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await drain(tester);
    var done = false;
    Object? error;
    Hive.close().then((_) {
      done = true;
    }, onError: (Object e) {
      error = e;
      done = true;
    });
    for (var i = 0; i < 30 && !done; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    expect(error, isNull);
    expect(done, true);
  }

  testWidgets('net profit report filters sales by category and shows a '
      'percentage for every row', (tester) async {
    final now = DateTime.now();
    await tester.pumpWidget(MaterialApp(
        home: AdvancedReportsPage(
      companyCode: 'C1',
      selectedBranchCode: 'B1',
      reportId: 15,
      fromDate: now.subtract(const Duration(days: 30)),
      toDate: now,
    )));
    await drain(tester);

    expect(find.text('البند'), findsOneWidget);
    // المبيعات = 1000 (ايراد) بس، مش 1500
    expect(find.textContaining('1,000.00'), findsWidgets);
    expect(find.text('1,500.00'), findsNothing);
    // نسبة صف المبيعات = 100%
    expect(find.text('100.00%'), findsWidgets);
    // الأرباح الموزعة 100 ÷ 1000 = 10%
    expect(find.text('10.00%'), findsWidgets);
    // زيادة الجرد 1300 ÷ 1000 = 130%
    expect(find.text('130.00%'), findsWidgets);
    // إجمالي الأرباح 1400 ÷ 1000 = 140%
    expect(find.text('140.00%'), findsWidgets);
    // صف "نسبة الأرباح من المبيعات" اتشال (النسبة بقت في صف إجمالي الأرباح)
    expect(find.text('نسبة الأرباح من المبيعات'), findsNothing);
    expect(tester.takeException(), isNull);
    await finish(tester);
  });
}
