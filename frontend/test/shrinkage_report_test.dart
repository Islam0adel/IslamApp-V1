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

  String day(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  setUpAll(() {
    dir = Directory.systemTemp.createTempSync('shrinkage_report_');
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
          // عمود القيمة في التقرير محتاج مفتاح عرض أسعار التكلفة
          'التقارير': {'تحليل دقة الجرد': true, 'عرض أسعار التكلفة': true},
          'التكويد': {'عرض سعر الجملة': true},
          'المبيعات': {'معاينة': true},
          'المرتجعات': {'معاينة': true},
          'التحويلات المخزنية': {'معاينة': true},
        },
        role: 'employee',
        branches: ['all']);
    PermissionsService().debugSetPriceDisplayForTest({
      'reports': ['selling_price', 'wholesale_price'],
    });
    final now = DateTime.now();
    final countDate = day(now.subtract(const Duration(days: 5)));
    final saleDate = day(now.subtract(const Duration(days: 2)));
    final purchaseDate = day(now.subtract(const Duration(days: 3)));
    await Hive.box('coding_box').put('C1_stores', [
      {'code': 'S1', 'name': 'مخزن 1'},
      {'code': 'S2', 'name': 'مخزن 2'},
    ]);
    // مخزن 1: جرد فعلي 8 وحدات من الصنف A
    await Hive.box('inventory_box').put('C1_B1', [
      {
        'company_code': 'C1',
        'branch_code': 'B1',
        'store_code': 'S1',
        'date': countDate,
        'inventory_type': 'general',
        'doc_id': 'inv1',
        'serial': 1,
        'updated_at': now.toUtc().toIso8601String(),
        'is_deleted': false,
        'items': [
          {
            'code': 'A-1',
            'name': 'صنف A',
            'quantity': 8.0,
            'wholesalePrice': 10.0,
            'retailPrice': 15.0,
          }
        ],
      },
      // مخزن 2: جرد فعلي 5 وحدات
      {
        'company_code': 'C1',
        'branch_code': 'B1',
        'store_code': 'S2',
        'date': countDate,
        'inventory_type': 'general',
        'doc_id': 'inv2',
        'serial': 2,
        'updated_at': now.toUtc().toIso8601String(),
        'is_deleted': false,
        'items': [
          {
            'code': 'A-1',
            'name': 'صنف A',
            'quantity': 5.0,
            'wholesalePrice': 10.0,
            'retailPrice': 15.0,
          }
        ],
      },
    ]);
    // مخزن 1: بيع 2 وحدة بعد الجرد → النظري = 8 − 2 = 6
    await Hive.box('sales_box').put('C1_B1', [
      {
        'id': 's1',
        'company_code': 'C1',
        'branch_code': 'B1',
        'store_code': 'S1',
        'date': saleDate,
        'total': 20.0,
        'items': [
          {
            'code': 'A-1',
            'name': 'صنف A',
            'quantity': 2.0,
            'price': 10.0,
            'total': 20.0
          }
        ],
        'is_deleted': false,
        'sync_status': 'synced',
      }
    ]);
    // مخزن 2: مشتريات 3 وحدات بعد الجرد → النظري = 5 + 3 = 8
    await Hive.box('supplier_box').put('C1_B1', [
      {
        'company_code': 'C1',
        'branch_code': 'B1',
        'store_code': 'S2',
        'date': purchaseDate,
        'doc_id': 'p1',
        'serial': 1,
        'is_add_to_store': true,
        'is_deleted': false,
        'total_amount': 30.0,
        'updated_at': now.toUtc().toIso8601String(),
        'items': [
          {
            'code': 'A-1',
            'name': 'صنف A',
            'quantity': 3.0,
            'price': 10.0,
            'total': 30.0,
          }
        ],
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

  testWidgets(
      'shrinkage report compares theoretical balance with the count and signs '
      'the value as actual minus theoretical', (tester) async {
    final now = DateTime.now();
    await tester.pumpWidget(MaterialApp(
        home: AdvancedReportsPage(
      companyCode: 'C1',
      selectedBranchCode: 'B1',
      reportId: 7,
      fromDate: now.subtract(const Duration(days: 30)),
      toDate: now,
    )));
    await drain(tester);

    expect(find.text('المخزن'), findsOneWidget);
    expect(find.text('الكمية النظرية'), findsOneWidget);
    expect(find.text('الكمية الفعلية'), findsOneWidget);
    expect(find.textContaining('قيمة الفرق'), findsWidgets);

    // مخزن 1 (زيادة): نظري 6 (8 جرد − 2 بيع)، فعلي 8
    // الفرق = الفعلي − النظري = +2، وقيمته = 2 × 10 = +20
    expect(find.text('مخزن 1'), findsOneWidget);
    expect(find.text('6.00'), findsWidgets);
    expect(find.text('2.00'), findsWidgets);
    expect(find.text('33.33%'), findsWidgets);
    expect(find.text('20.00'), findsWidgets);
    expect(find.text('-20.00'), findsNothing);

    // مخزن 2 (عجز): نظري 8 (5 جرد + 3 مشتريات)، فعلي 5
    // الفرق = 5 − 8 = −3، وقيمته = −3 × 10 = −30
    expect(find.text('مخزن 2'), findsOneWidget);
    expect(find.text('-3.00'), findsWidgets);
    expect(find.text('-37.50%'), findsWidgets);
    expect(find.text('-30.00'), findsWidgets);

    // أصناف بها فرق = 1 لكل مخزن كرقم صحيح (مش 1.00)
    expect(find.text('1'), findsWidgets);

    // صف الإجمالي: نظري 14، فعلي 13، قيمة 20 + (−30) = −10
    expect(find.text('الإجمالي'), findsOneWidget);
    expect(find.text('-10.00'), findsWidgets);
    // إجمالي أصناف بها فرق = 2 كرقم صحيح
    expect(find.text('2'), findsWidgets);

    await tester.drag(find.byType(DataTable), const Offset(0, -300));
    await tester.pump(const Duration(milliseconds: 200));
    // شرائح الملخص: أعداد صحيحة (مش 2.00)
    expect(find.text('عدد المخازن: 2'), findsOneWidget);
    expect(find.text('مخازن بها فروق: 2'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await finish(tester);
  });
}
