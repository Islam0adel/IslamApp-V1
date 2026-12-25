// test/item_code_field_typing_test.dart
// خانة كود الصنف في المشتريات: النص اللي بيكتبه المستخدم يفضل زي ما هو
// (ما يتعادش كتابته وانت بتكتب)، زي المبيعات بالحرف.
import 'dart:io';

import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:islam_app/services/code_defaults_service.dart';
import 'package:islam_app/services/form_draft_store.dart';
import 'package:islam_app/services/permissions_service.dart';
import 'package:islam_app/views/dashboard/inventory_page.dart';
import 'package:islam_app/views/dashboard/supplier_page.dart';

import 'commercial_queue_regression_test.dart' as f;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = f.FakeCore();
  FirebaseAuthPlatform.instance = f.FakeAuth();
  late Directory dir;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('code_typing_');
    Hive.init(dir.path);
    for (final name in const [
      'cache_metadata_box',
      'coding_box',
      'supplier_box',
      'supplier_pending_box',
      'supplier_settlement_box',
      'form_drafts_box',
      'product_lookup_box',
      'treasury_effects_box',
      'users_box',
    ]) {
      await Hive.openBox(name);
    }
    await Hive.box('coding_box')
        .put('C1_branches', [{'code': 'B1', 'name': 'فرع'}]);
    await Hive.box('coding_box').put('C1_stores', [{'code': 'S1', 'name': 'مخزن'}]);
    await Hive.box('coding_box').put('C1_suppliers', [{'code': 'P1', 'name': 'مورد'}]);
    await Hive.box('coding_box').put('C1_items', [
      {'code': '200100001', 'name': 'صنف', 'wholesale_price': 10},
    ]);
    SharedPreferences.setMockInitialValues({'company_code': 'C1'});
    f.currentUid = 'uid-A';
    FormDraftStore.ownerOverrideForTest = 'uid-A';
    FormDraftStore.companyOverrideForTest = 'C1';
    CodeDefaultsService.instance.clearMemoryForTest();
    PermissionsService().debugSetPermissionsForTest(
        {
          'حركة الخزينة': {'ادخال اذون': true, 'المعاينة': true},
          'التكويد': {'عرض سعر الجملة': true, 'اضافة صنف': true},
          'صلاحيات عامة': {
            'العمل أوفلاين': true,
            'إظهار حركة الموردين': true,
            'إظهار حركة الجرد': true,
          },
        },
        role: 'employee',
        branches: ['B1']);
  });

  tearDown(() {
    FormDraftStore.ownerOverrideForTest = null;
    FormDraftStore.companyOverrideForTest = null;
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  testWidgets('كتابة كود طويل: النص ما بيتعادش كتابته', (tester) async {
    tester.view.physicalSize = const Size(1000, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: SupplierPage(
              companyCode: 'C1', selectedBranchCode: 'B1', userName: 'u'),
        ),
      ));
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)));
      }

      final fields = find.byType(TextFormField);
      expect(fields, findsWidgets, reason: 'جدول الأصناف ما اتبناش');

      // 15 رقم: أطول من كود الصنف (9) + الوزن (5)
      const typed = '200100001234567';
      await tester.enterText(fields.first, typed);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)));
      }

      final controller =
          tester.widget<TextFormField>(fields.first).controller!;
      expect(controller.text, typed,
          reason: 'خانة الكود اتعادت كتابتها وانت بتكتب');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    }, () => MockClient((r) async => http.Response('[]', 200)));
  });

  testWidgets('الجرد: كتابة كود طويل ما بتعادش كتابته', (tester) async {
    tester.view.physicalSize = const Size(1000, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: InventoryPage(
              companyCode: 'C1', selectedBranchCode: 'B1', branchName: 'B1'),
        ),
      ));
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)));
      }

      final fields = find.byType(TextFormField);
      expect(fields, findsWidgets, reason: 'جدول الجرد ما اتبناش');

      const typed = '200100001234567';
      await tester.enterText(fields.first, typed);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)));
      }

      final controller =
          tester.widget<TextFormField>(fields.first).controller!;
      expect(controller.text, typed,
          reason: 'خانة الكود في الجرد اتعادت كتابتها وانت بتكتب');
      await tester.pumpWidget(const SizedBox());
    }, () => MockClient((r) async => http.Response('[]', 200)));
  });
}
