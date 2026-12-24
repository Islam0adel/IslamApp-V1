// اختبار شاشة افتراضيات الصفحات: بتبني، بتقرا المحفوظ، وتبويب الكود بيحسب صح
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:islam_app/services/cache_partitions.dart';
import 'package:islam_app/services/page_defaults_service.dart';
import 'package:islam_app/views/dashboard/page_defaults_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;

  setUpAll(() async {
    dir = Directory.systemTemp.createTempSync('page_defaults_');
    SharedPreferences.setMockInitialValues({'company_code': 'C1'});
    Hive.init(dir.path);
    CachePartitions.enable();
    CachePartitions.uidOverrideForTest = () => 'U1';
    await CachePartitions.activate('U1', 'C1');
  });

  tearDownAll(() async {
    CachePartitions.uidOverrideForTest = null;
    CachePartitions.suspend();
    await Hive.close();
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'user_email': 'u1@example.com',
      'user_name': 'مستخدم',
      'company_code': 'C1',
    });
    final box = CachePartitions.box('coding_box');
    await box.clear();
    await box.put('C1_branches', <dynamic>[
      {'code': '01', 'name': 'الفرع الرئيسي', 'is_deleted': false},
    ]);
    await box.put('C1_stores', <dynamic>[
      {'code': '1', 'name': 'مخزن أ', 'branch_code': '01', 'is_deleted': false},
      {'code': '3', 'name': 'مخزن ج', 'branch_code': '01', 'is_deleted': false},
    ]);
    await box.put('C1_customers', <dynamic>[
      {'code': '7', 'name': 'عميل س', 'is_deleted': false},
    ]);
    await box.put('C1_safes', <dynamic>[
      {'name': 'الخزينة الرئيسية', 'is_deleted': false},
    ]);
    await box.put('C1_payment_methods', <dynamic>[
      {'name': 'نقدي', 'is_deleted': false},
    ]);
    await box.put('C1_employees', <dynamic>[
      {'name': 'موظف أ', 'is_deleted': false, 'status': 'active'},
    ]);
    await PageDefaultsService().clear(
      companyCode: 'C1',
      userKey: 'u1@example.com',
    );
  });

  testWidgets('الشاشة بتبني وبتعرض التبويبات', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: PageDefaultsPage(companyCode: 'C1')),
    );
    await tester.pumpAndSettle();

    expect(find.text('افتراضيات الصفحات'), findsOneWidget);
    expect(find.text('مبيعات'), findsOneWidget);
    expect(find.text('الكود الافتراضي'), findsOneWidget);
    // الحقول الافتراضية لتبويب المبيعات
    expect(find.text('المخزن'), findsOneWidget);
    expect(find.text('العميل'), findsOneWidget);
    expect(find.text('البائع'), findsOneWidget);
  });

  testWidgets('الافتراضي المحفوظ بيظهر في الشاشة', (tester) async {
    await PageDefaultsService().save(
      companyCode: 'C1',
      userKey: 'u1@example.com',
      data: {
        'sales': {'store': '3'},
      },
    );

    await tester.pumpWidget(
      const MaterialApp(home: PageDefaultsPage(companyCode: 'C1')),
    );
    await tester.pumpAndSettle();

    expect(find.text('مخزن ج'), findsOneWidget);
  });

  testWidgets('تبويب الكود بيعرض الحساب والنماذج', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: PageDefaultsPage(companyCode: 'C1')),
    );
    await tester.pumpAndSettle();

    DefaultTabController.of(tester.element(find.byType(TabBar))).animateTo(9);
    await tester.pumpAndSettle();

    expect(find.text('بادئة الشركة'), findsOneWidget);
    expect(find.text('200100001'), findsOneWidget);
    expect(find.text('200100001100000'), findsOneWidget);
    expect(find.text('99.999 كجم'), findsOneWidget);
  });

  testWidgets('تغيير البادئة بيغيّر النموذج', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: PageDefaultsPage(companyCode: 'C1')),
    );
    await tester.pumpAndSettle();

    DefaultTabController.of(tester.element(find.byType(TabBar))).animateTo(9);
    await tester.pumpAndSettle();

    await tester.enterText(
      find.widgetWithText(TextField, 'بادئة الشركة'),
      '20',
    );
    await tester.pumpAndSettle();

    expect(find.text('2000001'), findsOneWidget);
  });

  testWidgets('الحفظ بيحفظ إعدادات الكود', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: PageDefaultsPage(companyCode: 'C1')),
    );
    await tester.pumpAndSettle();

    DefaultTabController.of(tester.element(find.byType(TabBar))).animateTo(9);
    await tester.pumpAndSettle();

    await tester.enterText(
      find.widgetWithText(TextField, 'بادئة الشركة'),
      '55',
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.save_rounded));
    await tester.pumpAndSettle();

    expect(PageDefaultsService().codeDefaults('C1').prefix, '55');
    expect(find.text('تم حفظ الافتراضيات'), findsOneWidget);
  });

  testWidgets('مفيش overflow على عرض 390', (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      const MaterialApp(home: PageDefaultsPage(companyCode: 'C1')),
    );
    await tester.pumpAndSettle();

    // أي overflow بيرمي استثناء في التست، فمجرد المرور معناه الشاشة سليمة.
    expect(tester.takeException(), isNull);

    DefaultTabController.of(tester.element(find.byType(TabBar))).animateTo(9);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('بادئة الشركة'), findsOneWidget);
  });

}
