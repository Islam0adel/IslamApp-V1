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

  Map<String, dynamic> invoice(String id, String date, double total,
          {bool deleted = false, String sync = 'synced'}) =>
      {
        'id': id,
        'company_code': 'C1',
        'branch_code': 'B1',
        'serial': id.hashCode.abs() % 1000,
        'date': date,
        'customer_name': 'عميل',
        'subtotal': total,
        'discount': 0.0,
        'total': total,
        'paid': 0.0,
        'due': total,
        'items': [],
        'is_deleted': deleted,
        'sync_status': sync,
      };

  setUpAll(() {
    dir = Directory.systemTemp.createTempSync('invoice_size_report_');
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
          'التقارير': {'تحليل حجم الفاتورة': true},
        },
        role: 'employee',
        branches: ['all']);
    await Hive.box('coding_box').put('C1_suppliers', []);
    final now = DateTime.now();
    final d1 = day(now);
    final d2 = day(now.subtract(const Duration(days: 1)));
    // اليوميات: حركة واحدة كبيرة — المفروض متظهرش في التقرير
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
      invoice('s1', d1, 200.0),
      invoice('s2', d1, 100.0, sync: 'pending'),
      invoice('s3', d2, 100.0),
      invoice('s4', d1, 500.0, deleted: true),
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

  testWidgets('invoice size report reads sales invoices, not the daily journal',
      (tester) async {
    final now = DateTime.now();
    await tester.pumpWidget(MaterialApp(
        home: AdvancedReportsPage(
      companyCode: 'C1',
      selectedBranchCode: 'B1',
      reportId: 4,
      fromDate: now.subtract(const Duration(days: 30)),
      toDate: now,
    )));
    await drain(tester);

    // الأعمدة بقت فواتير
    expect(find.text('عدد الفواتير'), findsOneWidget);
    // يوم 1: فاتورتين 200 + 100 = 300، متوسط 150
    expect(find.text('300.00'), findsWidgets);
    // عدد فواتير اليوم = 2 كرقم صحيح (مش 2.00)
    expect(find.text('2'), findsWidgets);
    expect(find.text('150.00'), findsWidgets);
    // يوم 2: فاتورة واحدة 100
    expect(find.text('100.00'), findsWidgets);
    // عدد فواتير اليوم = 1 كرقم صحيح (مش 1.00)
    expect(find.text('1'), findsWidgets);
    // حركة اليوميات (999) والفاتورة المحذوفة (500) مالهمش وجود
    expect(find.text('999.00'), findsNothing);
    expect(find.text('500.00'), findsNothing);

    // الملخص = إجمالي الفترة ÷ عدد الفواتير = 400 ÷ 3 = 133.33
    // (لو كان متوسط المتوسطات كان هيبقى 125.00)
    await tester.drag(find.byType(DataTable), const Offset(0, -300));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('متوسط قيمة الفاتورة'), findsOneWidget);
    expect(find.text('متوسط قيمة الفاتورة: 133.33'), findsOneWidget);
    expect(find.text('125.00'), findsNothing);

    // الترتيب: صف الأمس قبل صف النهاردة
    final texts = tester
        .widgetList<Text>(find.descendant(
            of: find.byType(DataTable), matching: find.byType(Text)))
        .map((w) => w.data)
        .toList();
    final first = texts.indexOf(day(now.subtract(const Duration(days: 1))));
    final second = texts.indexOf(day(now));
    expect(first, isNot(-1));
    expect(second, isNot(-1));
    expect(first < second, isTrue);
    expect(tester.takeException(), isNull);
    await finish(tester);
  });
}
