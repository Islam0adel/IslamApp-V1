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

// شرائح الملخص اللي بطبيعتها أعداد صحيحة (عدد موردين/أصناف) تظهر من غير كسور.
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
    dir = Directory.systemTemp.createTempSync('integer_counts_');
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
            'تحليل أداء الموردين': true,
            'تحليل هامش الربح الفعلي': true,
            // عمود الهامش عمود تكلفة: محتاج مفتاح عرض أسعار التكلفة
            'عرض أسعار التكلفة': true,
          },
          'التكويد': {'عرض سعر الجملة': true},
        },
        role: 'employee',
        branches: ['all']);
    PermissionsService().debugSetPriceDisplayForTest({
      'reports': ['selling_price', 'wholesale_price'],
    });
    final now = DateTime.now();
    await Hive.box('coding_box').put('C1_items', [
      {'code': 'A-1', 'name': 'صنف A', 'wholesale_price': 10.0, 'selling_price': 15.0},
      {'code': 'B-1', 'name': 'صنف B', 'wholesale_price': 8.0, 'selling_price': 20.0},
    ]);
    await Hive.box('supplier_box').put('C1_B1', [
      {
        'company_code': 'C1',
        'branch_code': 'B1',
        'store_code': 'S1',
        'supplier_name': 'مورد 1',
        'date': day(now.subtract(const Duration(days: 3))),
        'doc_id': 'p1',
        'serial': 1,
        'total_amount': 100.0,
        'is_deleted': false,
        'items': [
          {'code': 'A-1', 'name': 'صنف A', 'quantity': 2.0, 'price': 10.0, 'total': 20.0}
        ],
      },
      {
        'company_code': 'C1',
        'branch_code': 'B1',
        'store_code': 'S1',
        'supplier_name': 'مورد 2',
        'date': day(now.subtract(const Duration(days: 2))),
        'doc_id': 'p2',
        'serial': 2,
        'total_amount': 50.0,
        'is_deleted': false,
        'items': [
          {'code': 'B-1', 'name': 'صنف B', 'quantity': 1.0, 'price': 8.0, 'total': 8.0}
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

  testWidgets('summary counts show whole numbers, money keeps decimals',
      (tester) async {
    // 9: تحليل أداء الموردين → موردين اتنين
    await pumpReport(tester, 9);
    expect(find.text('عدد الموردين: 2'), findsOneWidget);
    expect(find.text('عدد الموردين: 2.00'), findsNothing);

    // 12: تحليل هامش الربح الفعلي → صنفين في التكويد
    await pumpReport(tester, 12);
    expect(find.text('عدد الأصناف: 2'), findsOneWidget);
    expect(find.text('عدد الأصناف: 2.00'), findsNothing);
    // عمود الهامش (نسبة) بيظهر بعلامة %: (15 − 10) ÷ 15 = 33.33%
    expect(find.text('33.33%'), findsWidgets);

    expect(tester.takeException(), isNull);
    await finish(tester);
  });
}
