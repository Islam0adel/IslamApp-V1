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

// تقرير 9 (أداء الموردين): مشتريات الفترة مفصولة عن الرصيد التراكمي،
// وتقييم محسوب من البيانات (سداد 40% + حداثة 25% + خصم 20% + مرتجعات 15%).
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
    dir = Directory.systemTemp.createTempSync('supplier_performance_');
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
          'التقارير': {'تحليل أداء الموردين': true, 'عرض أسعار التكلفة': true},
          'التكويد': {'عرض سعر الجملة': true},
          // بعد الترحيل: حق التكلفة في المشتريات بقى «عرض سعر الجملة»
          'المشتريات': {'عرض سعر الجملة': true},
        },
        role: 'employee',
        branches: ['all']);
    final now = DateTime.now();
    // مورد 1: فاتورتين شراء 1000 + 500 (خصم 50 على الأولى) + سداد 1500
    await Hive.box('supplier_box').put('C1_B1', [
      {
        'company_code': 'C1',
        'branch_code': 'B1',
        'store_code': 'S1',
        'supplier_name': 'مورد 1',
        'date': day(now.subtract(const Duration(days: 10))),
        'doc_id': 'p1',
        'serial': 1,
        'payment_method': 'آجل',
        'total_amount': 1000.0,
        'is_deleted': false,
        'items': [
          {
            'code': 'A-1',
            'name': 'صنف A',
            'quantity': 10.0,
            'price': 100.0,
            'total': 1000.0,
            'discountAmount': 50.0,
          }
        ],
      },
      {
        'company_code': 'C1',
        'branch_code': 'B1',
        'store_code': 'S1',
        'supplier_name': 'مورد 1',
        'date': day(now.subtract(const Duration(days: 40))),
        'doc_id': 'p2',
        'serial': 2,
        'payment_method': 'آجل',
        'total_amount': 500.0,
        'is_deleted': false,
        'items': [
          {
            'code': 'A-1',
            'name': 'صنف A',
            'quantity': 5.0,
            'price': 100.0,
            'total': 500.0,
            'discountAmount': 0.0,
          }
        ],
      },
      // مورد 2: مرتجع 200 بس (مفيش مشتريات)
      {
        'company_code': 'C1',
        'branch_code': 'B1',
        'store_code': 'S1',
        'supplier_name': 'مورد 2',
        'date': day(now.subtract(const Duration(days: 20))),
        'doc_id': 'p3',
        'serial': 3,
        'payment_method': 'مرتجع',
        'total_amount': -200.0,
        'is_deleted': false,
        'items': [],
      },
    ]);
    await Hive.box('supplier_settlement_box').put('C1_B1', [
      {
        'company_code': 'C1',
        'branch_code': 'B1',
        'supplier_name': 'مورد 1',
        'date': day(now.subtract(const Duration(days: 5))),
        'serial': 1,
        'amount': 1500.0,
        'paymentMethod': 'نقدي',
        'is_deleted': false,
      }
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

  testWidgets('supplier report separates period purchases from the balance and '
      'scores suppliers from real data', (tester) async {
    final now = DateTime.now();
    await tester.pumpWidget(MaterialApp(
        home: AdvancedReportsPage(
      companyCode: 'C1',
      selectedBranchCode: 'B1',
      reportId: 9,
      fromDate: now.subtract(const Duration(days: 60)),
      toDate: now,
    )));
    await drain(tester);

    // الأعمدة الجديدة
    expect(find.text('إجمالي المشتريات'), findsOneWidget);
    expect(find.text('الرصيد المستحق'), findsOneWidget);
    expect(find.text('عدد الفواتير'), findsOneWidget);
    expect(find.text('نسبة السداد'), findsOneWidget);
    expect(find.text('متوسط الخصم'), findsOneWidget);
    expect(find.text('نسبة المرتجعات'), findsOneWidget);
    expect(find.text('التقييم'), findsOneWidget);

    // مورد 1: مشتريات 1500، رصيد 0 (1500 − 1500)، سداد 100%، خصم 50 ÷ 1500 = 3.33%
    expect(find.text('مورد 1'), findsOneWidget);
    expect(find.text('1,500.00'), findsWidgets);
    expect(find.text('100.00%'), findsWidgets);
    expect(find.text('3.33%'), findsWidgets);
    // التقييم: 40 + 25 + 6.67 + 15 = 86.67 → 87
    expect(find.text('87'), findsWidgets);

    // مورد 2: مرتجع بس من غير مشتريات
    expect(find.text('مورد 2'), findsOneWidget);
    expect(find.text('لا يوجد تعامل'), findsOneWidget);

    // النص الثابت القديم اتشال
    expect(find.textContaining('يُستكمل'), findsNothing);
    await tester.drag(find.byType(DataTable), const Offset(0, -300));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('سداد 40%'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await finish(tester);
  });
}
