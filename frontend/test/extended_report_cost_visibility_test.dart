// التقرير الموسع: بدون صلاحية التكلفة تختفي صفوف التكلفة فقط، وتبقى
// أرقام الإيراد والمصروفات والرصيد ومديونيات الموردين.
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

String source(String path) => File(path).readAsStringSync();

// سطر جوه قسم معين (القسم = Container اللي فيه عنوان القسم)
Finder rowInSection(String sectionTitle, String rowLabel) => find.descendant(
      of: find
          .ancestor(of: find.text(sectionTitle), matching: find.byType(Container))
          .first,
      matching: find.text(rowLabel),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = f.FakeCore();
  FirebaseAuthPlatform.instance = f.FakeAuth();
  late Directory dir;
  const names = [
    'daily_transactions_box',
    'coding_box',
    'supplier_box',
    'supplier_settlement_box',
  ];

  String today() {
    final d = DateTime.now();
    final m = d.month.toString().padLeft(2, '0');
    final day = d.day.toString().padLeft(2, '0');
    return '${d.year}-$m-$day';
  }

  setUpAll(() {
    dir = Directory.systemTemp.createTempSync('extended_cost_');
    Hive.init(dir.path);
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    f.currentUid = 'uid-A';
    for (final name in names) {
      await Hive.openBox(name);
      await Hive.box(name).clear();
    }
    final coding = Hive.box('coding_box');
    await coding.put('C1_safes', [
      {'code': '1', 'name': 'A'},
      {'code': '2', 'name': 'B'}
    ]);
    await coding.put('C1_suppliers', [
      {'name': 'مورد أ'}
    ]);
    await coding.put('C1_stores', []);
    await coding.put('C1_branches', [
      {'code': 'B1'}
    ]);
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
    await box.put('exp_goods', {
      'company_code': 'C1',
      'branch_code': 'B1',
      'serial': 2,
      'type': 'صادر',
      'category': 'بضاعة',
      'treasury': 'A',
      'amount': 50.0,
      'date': date,
      'statement': 'goods'
    });
    await box.put('exp_power', {
      'company_code': 'C1',
      'branch_code': 'B1',
      'serial': 3,
      'type': 'صادر',
      'category': 'كهرباء',
      'treasury': 'A',
      'amount': 30.0,
      'date': date,
      'statement': 'power'
    });
    await Hive.box('supplier_box').put('p1', [
      {
        'company_code': 'C1',
        'branch_code': 'B1',
        'supplier_name': 'مورد أ',
        'total_amount': 500.0,
        'date': date,
        'is_deleted': false
      }
    ]);
  });

  tearDownAll(() {
    dir.deleteSync(recursive: true);
  });

  Future<void> drain(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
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

  testWidgets('بدون صلاحية التكلفة: صفوف التكلفة تختفي والباقي يظهر',
      (tester) async {
    PermissionsService().debugSetPermissionsForTest(
        {
          'التقارير': {'التقرير الموسع (صافي الجرد)': true},
          'حسابات العملاء': {'عرض الأرصدة': true},
        },
        role: 'employee',
        branches: ['all']);
    await tester.pumpWidget(const MaterialApp(
        home: ReportsPage(
            companyCode: 'C1',
            selectedBranchCode: 'B1',
            initialReportType: 3)));
    await drain(tester);

    // الأرقام غير المبنية على التكلفة ظاهرة
    expect(find.text('تفاصيل الإيرادات (الواردات)'), findsOneWidget);
    expect(find.text('الإجمالي المالي'), findsOneWidget);
    expect(find.text('مديونيات الموردين'), findsOneWidget);
    expect(find.text('200.00'), findsWidgets);
    expect(find.text('120.00'), findsWidgets);
    // أرصدة العملاء سطر مستقل في الإجمالي المالي (مش جوه قسم الأصول)
    expect(rowInSection('الإجمالي المالي', 'أرصدة العملاء غير المحصلة'),
        findsOneWidget);
    // صفوف التكلفة مختفية
    expect(find.text('الأصول المملوكة للشركة'), findsNothing);
    expect(find.text('الجرد الفعلي بسعر الجملة'), findsNothing);
    expect(find.text('صافي الجرد الحالي:'), findsNothing);
    expect(find.text('الفرق / صافي الأرباح:'), findsNothing);
    expect(find.text('نسبة الربح:'), findsNothing);
    // مفيش رسالة "غير متاح" للصفحة كلها، بس ملاحظة صغيرة
    expect(find.textContaining('غير متاح'), findsNothing);
    expect(find.textContaining('لا تظهر لصلاحيتك'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await finish(tester);
  });

  test('سطر أرصدة العملاء موجود في العرض وفي تصدير PDF والملخص', () {
    final src = source('lib/views/dashboard/reports_page.dart');
    expect("'أرصدة العملاء غير المحصلة'".allMatches(src).length,
        greaterThanOrEqualTo(4),
        reason: 'مفتاح الملخص + سطر العرض + سطر PDF (الإجمالي المالي وقسم الأصول)');
    // السطر في الملخص مشروط بصلاحية أرصدة العملاء فقط (مش بصلاحية التكلفة)
    expect(
      src.contains("if (canViewCustomers) 'أرصدة العملاء غير المحصلة': "
          "customerTotal,"),
      isTrue,
    );
  });

  testWidgets('بدون صلاحية أرصدة العملاء: السطر يختفي خالص (مش 0.00)',
      (tester) async {
    PermissionsService().debugSetPermissionsForTest(
        {
          'التقارير': {'التقرير الموسع (صافي الجرد)': true},
          'التكويد': {'سعر الشراء': true},
        },
        role: 'employee',
        branches: ['all']);
    await tester.pumpWidget(const MaterialApp(
        home: ReportsPage(
            companyCode: 'C1',
            selectedBranchCode: 'B1',
            initialReportType: 3)));
    await drain(tester);

    expect(find.text('أرصدة العملاء غير المحصلة'), findsNothing);
    expect(find.text('الأصول المملوكة للشركة'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await finish(tester);
  });

  testWidgets('بصلاحية التكلفة: كل الصفوف تظهر', (tester) async {
    PermissionsService().debugSetPermissionsForTest(
        {
          'التقارير': {'التقرير الموسع (صافي الجرد)': true},
          'التكويد': {'سعر الشراء': true},
          'حسابات العملاء': {'عرض الأرصدة': true},
        },
        role: 'employee',
        branches: ['all']);
    await tester.pumpWidget(const MaterialApp(
        home: ReportsPage(
            companyCode: 'C1',
            selectedBranchCode: 'B1',
            initialReportType: 3)));
    await drain(tester);

    expect(find.text('الإجمالي المالي'), findsOneWidget);
    expect(find.text('الأصول المملوكة للشركة'), findsOneWidget);
    expect(find.text('الجرد الفعلي بسعر الجملة'), findsOneWidget);
    expect(find.text('صافي الجرد الحالي:'), findsOneWidget);
    expect(find.text('نسبة الربح:'), findsOneWidget);
    // أرصدة العملاء تظهر مرة واحدة: جوه قسم الأصول فقط (مش في الإجمالي المالي)
    expect(rowInSection('الأصول المملوكة للشركة', 'أرصدة العملاء غير المحصلة'),
        findsOneWidget);
    expect(rowInSection('الإجمالي المالي', 'أرصدة العملاء غير المحصلة'),
        findsNothing);
    expect(find.text('أرصدة العملاء غير المحصلة'), findsOneWidget);
    expect(find.textContaining('لا تظهر لصلاحيتك'), findsNothing);
    expect(tester.takeException(), isNull);
    await finish(tester);
  });
}
