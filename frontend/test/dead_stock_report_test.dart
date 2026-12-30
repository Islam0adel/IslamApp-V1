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
    'stock_transfers_box',
    'inventory_box',
  ];

  String day(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  setUpAll(() {
    dir = Directory.systemTemp.createTempSync('dead_stock_report_');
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
          // عمود «القيمة» في التقرير بيظهر بمفتاح التكلفة + مفتاح العرض
          'التقارير': {
            'الأصناف بطيئة الحركة': true,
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
    final today = day(now);
    final in3 = day(now.subtract(const Duration(days: 3)));
    final in5 = day(now.subtract(const Duration(days: 5)));
    final in10 = day(now.subtract(const Duration(days: 10)));
    final in30 = day(now.subtract(const Duration(days: 30)));
    final in200 = day(now.subtract(const Duration(days: 200)));
    final in70 = day(now.subtract(const Duration(days: 70)));

    await Hive.box('coding_box').put('C1_items', [
      {'code': 'A-1', 'name': 'صنف A', 'wholesale_price': 10.0},
      {'code': 'B-1', 'name': 'صنف B', 'wholesale_price': 10.0},
      {'code': 'C-1', 'name': 'صنف C', 'wholesale_price': 10.0},
      {'code': 'E-1', 'name': 'صنف E', 'wholesale_price': 10.0},
    ]);
    // مستند جرد قديم لمخزن S1 (لازم يتستبعد لصالح الأحدث)
    await Hive.box('inventory_box').put('old_s1', [
      {
        'company_code': 'C1',
        'branch_code': 'B1',
        'store_code': 'S1',
        'date': in30,
        'items': [
          {'code': 'A-1', 'name': 'صنف A', 'quantity': 99.0, 'wholesalePrice': 10.0}
        ],
      }
    ]);
    // آخر مستند لكل مخزن
    await Hive.box('inventory_box').put('new_s1', [
      {
        'company_code': 'C1',
        'branch_code': 'B1',
        'store_code': 'S1',
        'date': in5,
        'items': [
          {'code': 'A-1', 'name': 'صنف A', 'quantity': 5.0, 'wholesalePrice': 10.0}
        ],
      }
    ]);
    await Hive.box('inventory_box').put('new_s2', [
      {
        'company_code': 'C1',
        'branch_code': 'B1',
        'store_code': 'S2',
        'date': in3,
        'items': [
          {'code': 'A-1', 'name': 'صنف A', 'quantity': 3.0, 'wholesalePrice': 10.0},
          // كمية كسرية (وزن) عشان نتأكد إن عمود الكمية مازال بكسور
          {'code': 'B-1', 'name': 'صنف B', 'quantity': 2.75, 'wholesalePrice': 10.0},
          {'code': 'E-1', 'name': 'صنف E', 'quantity': 2.0, 'wholesalePrice': 10.0},
        ],
      }
    ]);
    // مبيعات: A آخر بيع من 200 يوم (بطيء)، C اتباع من 5 أيام (مش بطيء)
    await Hive.box('sales_box').put('C1_B1', [
      {
        'id': 's1',
        'company_code': 'C1',
        'branch_code': 'B1',
        'date': in200,
        'total': 20.0,
        'items': [
          {'code': 'A-1', 'name': 'صنف A', 'quantity': 2.0, 'price': 10.0, 'total': 20.0}
        ],
        'is_deleted': false,
        'sync_status': 'synced',
      },
      {
        'id': 's3',
        'company_code': 'C1',
        'branch_code': 'B1',
        'date': in70,
        'total': 10.0,
        'items': [
          {'code': 'E-1', 'name': 'صنف E', 'quantity': 1.0, 'price': 10.0, 'total': 10.0}
        ],
        'is_deleted': false,
        'sync_status': 'synced',
      },
      {
        'id': 's2',
        'company_code': 'C1',
        'branch_code': 'B1',
        'date': in5,
        'total': 10.0,
        'items': [
          {'code': 'C-1', 'name': 'صنف C', 'quantity': 1.0, 'price': 10.0, 'total': 10.0}
        ],
        'is_deleted': false,
        'sync_status': 'synced',
      },
    ]);
    // شراء A من 10 أيام (آخر حركة)
    await Hive.box('supplier_box').put('C1_B1', [
      {
        'company_code': 'C1',
        'branch_code': 'B1',
        'date': in10,
        'total_amount': 50.0,
        'items': [
          {'code': 'A-1', 'name': 'صنف A', 'quantity': 5.0, 'total': 50.0}
        ],
        'is_deleted': false,
      }
    ]);
    // اليوميات: رقم كبير ممنوع يظهر
    await Hive.box('daily_transactions_box').put('j1', {
      'company_code': 'C1',
      'branch_code': 'B1',
      'serial': 1,
      'type': 'وارد',
      'category': 'Income',
      'treasury': 'A',
      'amount': 999.0,
      'date': today,
      'statement': 'journal entry'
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

  testWidgets('dead stock report uses real last movement and 60-day sales rule',
      (tester) async {
    final now = DateTime.now();
    await tester.pumpWidget(MaterialApp(
        home: AdvancedReportsPage(
      companyCode: 'C1',
      selectedBranchCode: 'B1',
      reportId: 6,
      fromDate: now.subtract(const Duration(days: 7)),
      toDate: now,
    )));
    await drain(tester);

    expect(find.text('آخر بيع'), findsOneWidget);
    expect(find.text('مباع آخر 180 يوم'), findsOneWidget);

    // A: كمية 8 (5 + 3 من مخزنين، مش 99 من المستند القديم)، قيمة 80
    expect(find.text('A-1'), findsOneWidget);
    expect(find.text('8.00'), findsWidgets);
    expect(find.text('80.00'), findsWidgets);
    // آخر بيع من 200 يوم وآخر شراء من 10 أيام → آخر حركة من 10 أيام
    expect(find.text(day(now.subtract(const Duration(days: 200)))), findsOneWidget);
    expect(find.text(day(now.subtract(const Duration(days: 10)))), findsWidgets);
    // أيام من آخر حركة = 10 كرقم صحيح (مش 10.00)
    expect(find.text('10'), findsWidgets);
    // B: مفيش بيع ولا شراء → بطيء، كمية 2.75 (وزن، بتظهر بكسور)، قيمة 27.50
    expect(find.text('B-1'), findsOneWidget);
    expect(find.text('2.75'), findsWidgets);
    expect(find.text('27.50'), findsWidgets);
    // E: آخر بيع من 70 يوم → بطيء بعد تحويل المدة لـ60 (كان مستبعد على 90)
    expect(find.text('E-1'), findsOneWidget);
    expect(find.text('20.00'), findsWidgets);
    // E آخر حركة (بيع) من 70 يوم → 70 كرقم صحيح
    expect(find.text('70'), findsWidgets);
    // عمود المباع بقى 180 يوم، فبيع E (من 70 يوم) بقى له قيمة: 1
    expect(find.text('1.00'), findsWidgets);
    // C اتباع من 5 أيام → مش بطيء
    expect(find.text('C-1'), findsNothing);
    // اليوميات ممنوعة
    expect(find.text('999.00'), findsNothing);

    await tester.drag(find.byType(DataTable), const Offset(0, -300));
    await tester.pump(const Duration(milliseconds: 200));
    // عدد الأصناف البطيئة = 3 كرقم صحيح (مش 3.00)
    expect(find.text('عدد الأصناف البطيئة: 3'), findsOneWidget);
    // عمود "مباع آخر 60 يوم" كمية، فمازال بكسور (0.00)
    expect(find.text('0.00'), findsWidgets);
    expect(tester.takeException(), isNull);
    await finish(tester);
  });
}
