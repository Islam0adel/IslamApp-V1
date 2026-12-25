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

  setUpAll(() {
    dir = Directory.systemTemp.createTempSync('seasonal_report_');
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
          'التقارير': {'تحليل الاتجاهات الموسمية': true},
          'التكويد': {'عرض سعر الجملة': true},
        },
        role: 'employee',
        branches: ['all']);
    await Hive.box('coding_box').put('C1_stores', [
      {'code': 'S1', 'name': 'مخزن 1'}
    ]);
    // حركة وارد في ديسمبر → الشهر 12
    await Hive.box('daily_transactions_box').put('t1', {
      'id': 't1',
      'company_code': 'C1',
      'branch_code': 'B1',
      'date': '2025-12-05',
      'type': 'وارد',
      'category': 'مبيعات',
      'amount': 500.0,
      'is_deleted': false,
    });
  });

  tearDownAll(() {
    dir.deleteSync(recursive: true);
  });

  Future<void> drain(WidgetTester tester) async {
    for (var i = 0; i < 25; i++) {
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

  testWidgets('seasonal report shows the month as a whole number',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: AdvancedReportsPage(
      companyCode: 'C1',
      selectedBranchCode: 'B1',
      reportId: 11,
      fromDate: DateTime(2025, 12, 1),
      toDate: DateTime(2025, 12, 31),
    )));
    await drain(tester);

    expect(find.text('الشهر'), findsOneWidget);
    expect(find.text('المبيعات'), findsOneWidget);
    // الشهر رقم صحيح بطبيعته: 12 مش 12.00 (في العمود وفي "أفضل شهر")
    expect(find.text('12'), findsWidgets);
    expect(find.text('12.00'), findsNothing);
    // المبيعات مازالت بالكسور زي أي مبلغ
    expect(find.text('500.00'), findsWidgets);
    expect(tester.takeException(), isNull);
    await finish(tester);
  });
}
