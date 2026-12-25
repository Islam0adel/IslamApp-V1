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

// الأعمدة والشرائح اللي قيمتها نسبة مئوية لازم تظهر بعلامة %.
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
    dir = Directory.systemTemp.createTempSync('percent_display_');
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
          'التقارير': {
            'تحليل العوائد والخصومات': true,
            'تحليل هامش الربح الفعلي': true,
            // أرقام التكلفة في التقارير بقت بمفتاحها المستقل
            'عرض أسعار التكلفة': true,
          },
          'التكويد': {'عرض سعر الجملة': true},
        },
        role: 'employee',
        branches: ['all']);
    final now = DateTime.now();
    await Hive.box('coding_box').put('C1_items', [
      {'code': 'A-1', 'name': 'صنف A', 'wholesale_price': 10.0, 'selling_price': 15.0},
    ]);
    // مشتريات 200 بخصم 20 → أثر الخصم 10%
    await Hive.box('supplier_box').put('C1_B1', [
      {
        'company_code': 'C1',
        'branch_code': 'B1',
        'store_code': 'S1',
        'supplier_name': 'مورد 1',
        'date': day(now.subtract(const Duration(days: 3))),
        'doc_id': 'p1',
        'serial': 1,
        'total_amount': 200.0,
        'is_deleted': false,
        'items': [
          {
            'code': 'A-1',
            'name': 'صنف A',
            'quantity': 2.0,
            'price': 10.0,
            'total': 20.0,
            'discountAmount': 20.0,
          }
        ],
      },
    ]);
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

  Future<void> pumpReport(WidgetTester tester, int reportId) async {
    // نفصل الشجرة الأول عشان الصفحة تتعمل من جديد بالتقرير الجديد
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    final now = DateTime.now();
    await tester.pumpWidget(MaterialApp(
        home: AdvancedReportsPage(
      companyCode: 'C1',
      selectedBranchCode: 'B1',
      reportId: reportId,
      fromDate: now.subtract(const Duration(days: 30)),
      toDate: now,
    )));
    await drain(tester);
    await tester.drag(find.byType(DataTable), const Offset(0, -300));
    await tester.pump(const Duration(milliseconds: 200));
  }

  testWidgets('percentages are displayed with a percent sign', (tester) async {
    // 10: أثر الخصم = 20 ÷ 200 = 10%
    await pumpReport(tester, 10);
    expect(find.text('أثر الخصم: 10.00%'), findsOneWidget);
    expect(find.text('أثر الخصم: 10.00'), findsNothing);

    // 12: الهامش المستهدف = (15 − 10) ÷ 15 = 33.33%
    await pumpReport(tester, 12);
    expect(find.text('33.33%'), findsWidgets);
    expect(find.text('33.33'), findsNothing);

    expect(tester.takeException(), isNull);
    await finish(tester);
  });
}
