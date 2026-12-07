import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:islam_app/services/permissions_service.dart';
import 'package:islam_app/views/dashboard/reports_page.dart';
import 'commercial_queue_regression_test.dart' as f;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = f.FakeCore();
  FirebaseAuthPlatform.instance = f.FakeAuth();
  late Directory dir;
  const names = ['daily_transactions_box', 'coding_box'];

  String today() {
    final d = DateTime.now();
    final m = d.month.toString().padLeft(2, '0');
    final day = d.day.toString().padLeft(2, '0');
    return '${d.year}-$m-$day';
  }

  setUpAll(() {
    dir = Directory.systemTemp.createTempSync('period_report_total_');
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
          'التقارير': {'تقرير فترة': true, 'تحليل الخزائن النقدية': true},
        },
        role: 'employee',
        branches: ['all']);
    final coding = Hive.box('coding_box');
    await coding.put('C1_safes', [
      {'code': '1', 'name': 'A'},
      {'code': '2', 'name': 'B'}
    ]);
    await coding.put('C1_types', [
      {'code': '1', 'name': 'Income', 'type': 'وارد'}
    ]);
    await coding.put('C1_suppliers', []);
    final box = Hive.box('daily_transactions_box');
    final date = today();
    await box.put('inc_a', {
      'company_code': 'C1',
      'branch_code': 'B1',
      'serial': 1,
      'type': 'وارد',
      'category': 'Income',
      'treasury': 'A',
      'amount': 200.0,
      'date': date,
      'statement': 'income A'
    });
    await box.put('inc_b', {
      'company_code': 'C1',
      'branch_code': 'B1',
      'serial': 2,
      'type': 'وارد',
      'category': 'Income',
      'treasury': 'B',
      'amount': 100.0,
      'date': date,
      'statement': 'income B'
    });
  });

  tearDownAll(() {
    dir.deleteSync(recursive: true);
  });

  Future<void> drain(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 30));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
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

  testWidgets('period report shows an income total row under its items',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
        home: ReportsPage(
            companyCode: 'C1',
            selectedBranchCode: 'B1',
            initialReportType: 2)));
    await drain(tester);

    // بنود الإيراد (خزينة A و B)
    expect(find.text('200.00'), findsWidgets);
    expect(find.text('100.00'), findsWidgets);
    // سطر الإجمالي تحت البنود = مجموع البنود
    expect(find.text('الإجمالي'), findsOneWidget);
    expect(find.text('300.00'), findsWidgets);
    expect(tester.takeException(), isNull);
    await finish(tester);
  });
}
