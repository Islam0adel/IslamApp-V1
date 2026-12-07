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
  const names = ['daily_transactions_box', 'coding_box', 'sales_box'];

  String day(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  Map<String, dynamic> line(String code, String name, double qty,
          double price) =>
      {
        'code': code,
        'name': name,
        'quantity': qty,
        'price': price,
        'total': qty * price,
      };

  Map<String, dynamic> invoice(String id, String date, double total,
          List<Map<String, dynamic>> items,
          {bool deleted = false, String sync = 'synced'}) =>
      {
        'id': id,
        'company_code': 'C1',
        'branch_code': 'B1',
        'serial': id.hashCode.abs() % 1000,
        'date': date,
        'customer_name': 'عميل',
        'items': items,
        'subtotal': total,
        'discount': 0.0,
        'total': total,
        'paid': 0.0,
        'due': total,
        'is_deleted': deleted,
        'sync_status': sync,
      };

  setUpAll(() {
    dir = Directory.systemTemp.createTempSync('basket_report_');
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
          'التقارير': {'تحليل تجميع المنتجات': true},
        },
        role: 'employee',
        branches: ['all']);
    await Hive.box('coding_box').put('C1_suppliers', []);
    final now = DateTime.now();
    final d1 = day(now);
    // اليوميات: حركة كبيرة المفروض متظهرش
    await Hive.box('daily_transactions_box').put('j1', {
      'company_code': 'C1',
      'branch_code': 'B1',
      'serial': 1,
      'type': 'وارد',
      'category': 'Income',
      'treasury': 'A',
      'amount': 999.0,
      'date': d1,
      'statement': 'journal entry'
    });
    await Hive.box('sales_box').put('C1_B1', [
      // فاتورة 1: A×2 + B×1 = 200
      invoice('s1', d1, 200.0, [
        line('A-1', 'صنف A', 2, 50.0),
        line('B-1', 'صنف B', 1, 100.0),
      ]),
      // فاتورة 2: A×1 + C×1 = 80
      invoice('s2', d1, 80.0, [
        line('A-1', 'صنف A', 1, 50.0),
        line('C-1', 'صنف C', 1, 30.0),
      ], sync: 'pending'),
      // فاتورة محذوفة: لازم تتستبعد
      invoice('s3', d1, 700.0, [
        line('D-1', 'صنف D', 7, 100.0),
      ], deleted: true),
    ]);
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

  testWidgets('basket report is built from sales invoices', (tester) async {
    final now = DateTime.now();
    await tester.pumpWidget(MaterialApp(
        home: AdvancedReportsPage(
      companyCode: 'C1',
      selectedBranchCode: 'B1',
      reportId: 13,
      fromDate: now.subtract(const Duration(days: 30)),
      toDate: now,
    )));
    await drain(tester);

    // جدول الأصناف
    expect(find.text('الكود'), findsOneWidget);
    expect(find.text('الصنف'), findsOneWidget);
    expect(find.text('A-1'), findsOneWidget);
    // الصنف A: ظهر في فاتورتين، كمية 3، قيمة 150
    expect(find.text('150.00'), findsWidgets);
    expect(find.text('3.00'), findsWidgets);
    // عدد الفواتير للصنف A = 2 كرقم صحيح (مش 2.00)
    expect(find.text('2'), findsWidgets);
    // الصنف D من الفاتورة المحذوفة ممنوع يظهر
    expect(find.text('D-1'), findsNothing);
    expect(find.text('700.00'), findsNothing);
    // اليوميات (999) ممنوع تظهر
    expect(find.text('999.00'), findsNothing);

    await tester.drag(find.byType(DataTable), const Offset(0, -300));
    await tester.pump(const Duration(milliseconds: 200));

    // الملخص: فاتورتين، 3 أصناف، 4 سطور ÷ 2 = 2 صنف/فاتورة، 280 ÷ 2 = 140
    expect(find.text('عدد الفواتير: 2'), findsOneWidget);
    expect(find.text('عدد الأصناف: 3'), findsOneWidget);
    expect(find.text('متوسط عدد الأصناف في الفاتورة: 2.00'), findsOneWidget);
    expect(find.text('متوسط قيمة الفاتورة: 140.00'), findsOneWidget);
    // أعلى زوج: A + B (مرة واحدة)
    expect(find.textContaining('أعلى زوج 1'), findsOneWidget);
    expect(find.textContaining('A-1 صنف A + B-1 صنف B (1)'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await finish(tester);
  });
}
