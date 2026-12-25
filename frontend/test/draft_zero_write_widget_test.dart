// اختبار فعلي: فتح كل صفحة فيها مسودة بصفر كتابة لازم ما يكتبش أي مسودة.
// بيئة معزولة، بيانات وهمية، بدون شبكة حقيقية.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:islam_app/services/form_draft_store.dart';
import 'package:islam_app/services/permissions_service.dart';
import 'package:islam_app/views/dashboard/daily_page.dart';
import 'package:islam_app/views/dashboard/coding_page.dart';
import 'package:islam_app/views/dashboard/inventory_page.dart';
import 'package:islam_app/views/dashboard/supplier_page.dart';
import 'package:islam_app/views/dashboard/supplier_settlement_page.dart';
import 'package:islam_app/views/dashboard/treasury_transfer_page.dart';
import 'package:islam_app/views/dashboard/commercial/sales_page.dart';
import 'package:islam_app/views/dashboard/commercial/sale_return_page.dart';
import 'package:islam_app/views/dashboard/commercial/customer_payments_page.dart';
import 'package:islam_app/views/dashboard/transfers/stock_transfers_page.dart';
import 'package:islam_app/pages/hr/attendance_page.dart';
import 'package:islam_app/pages/hr/vacations_page.dart';
import 'package:islam_app/pages/hr/employees/employee_form_page.dart';
import 'commercial_queue_regression_test.dart' as f;

final _pages = <String, ({String id, Widget Function() build})>{
  'journal': (id: DraftPages.journal, build: () => const DailyPage(companyCode: 'C1', selectedBranchCode: 'B1', branchName: 'B1')),
  'sales': (id: DraftPages.sales, build: () => const SalesPage(companyCode: 'C1', selectedBranchCode: 'B1', userName: 'u')),
  'sale_return': (id: DraftPages.saleReturn, build: () => const SaleReturnPage(companyCode: 'C1', selectedBranchCode: 'B1', userName: 'u')),
  'customer_payment': (id: DraftPages.customerPayment, build: () => const CustomerPaymentsPage(companyCode: 'C1', branchCode: 'B1', userName: 'u')),
  'treasury_transfer': (id: DraftPages.treasuryTransfer, build: () => const TreasuryTransferPage(companyCode: 'C1', userName: 'u', selectedBranchCode: 'B1')),
  'supplier_settlement': (id: DraftPages.supplierSettlement, build: () => const SupplierSettlementPage(companyCode: 'C1', selectedBranchCode: 'B1', userName: 'u')),
  'purchase': (id: DraftPages.purchase, build: () => const SupplierPage(companyCode: 'C1', selectedBranchCode: 'B1', userName: 'u')),
  'inventory': (id: DraftPages.inventory, build: () => const InventoryPage(companyCode: 'C1', selectedBranchCode: 'B1', branchName: 'B1')),
  'stock_transfer': (id: DraftPages.stockTransfer, build: () => const StockTransfersPage(companyCode: 'C1', branchCode: 'B1', userName: 'u')),
  'attendance': (id: DraftPages.attendance, build: () => const AttendancePage()),
  'vacation': (id: DraftPages.vacation, build: () => const VacationsPage()),
  'coding': (id: DraftPages.coding, build: () => const CodingPage(companyCode: 'C1')),
  'employee_form': (id: DraftPages.employee, build: () => const EmployeeFormPage(companyCode: 'C1')),
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = f.FakeCore();
  FirebaseAuthPlatform.instance = f.FakeAuth();
  late Directory dir;
  var inited = false;
  var seeded = false;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'company_code': 'C1'});
    f.currentUid = 'uid-A';
    FormDraftStore.ownerOverrideForTest = 'uid-A';
    FormDraftStore.companyOverrideForTest = 'C1';
    PermissionsService().debugSetPermissionsForTest(
        {
          'حركة الخزينة': {'ادخال اذون': true, 'المعاينة': true, 'التعديل': true, 'شاشات الارصدة': true},
          'التكويد': {'عرض سعر الجملة': true, 'اضافة صنف': true, 'معاينة': true},
          'صلاحيات عامة': {'العمل أوفلاين': true}
        },
        role: 'employee',
        branches: ['B1']);
  });

  Future<void> prep() async {
    if (!inited) {
      dir = Directory.systemTemp.createTempSync('draft_zero_');
      Hive.init(dir.path);
      inited = true;
    }
    for (final b in const ['adjustments_pending_box', 'cache_metadata_box', 'coding_pending_box', 'commercial_pending_box', 'commercial_stock_events_box', 'companies_box', 'customer_payments_box', 'daily_transactions_box', 'employee_settings_pending_box', 'employees_pending_box', 'form_drafts_box', 'hr_pending_box', 'inventory_box', 'inventory_pending_box', 'journal_import_batches_box', 'journal_pending_box', 'journal_save_intents_box', 'notification_settings_box', 'notifications_box', 'product_lookup_box', 'purchases_pending_box', 'sales_box', 'sales_returns_box', 'stock_transfers_box', 'supplier_box', 'supplier_settlement_box', 'supplier_settlement_pending_box', 'treasury_effects_box', 'treasury_pending_box', 'treasury_transfers_box', 'users_box', 'vacations_pending_box']) {
      final box = await Hive.openBox(b);
      if (b == 'form_drafts_box') await box.clear();
    }
    final coding = await Hive.openBox('coding_box');
    if (seeded) return;
    seeded = true;
    await coding.put('C1_safes', [{'code': '1', 'name': 'A'}, {'code': '2', 'name': 'B'}]);
    await coding.put('C1_types', [{'code': '1', 'name': 'Income', 'type': 'وارد'}]);
  }

  tearDown(() {
    FormDraftStore.ownerOverrideForTest = null;
    FormDraftStore.companyOverrideForTest = null;
  });

  Future<void> closeAll(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
  }

  Future<void> spin(WidgetTester tester, int seconds) async {
    for (var i = 0; i < seconds * 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    }
  }

  Future<List<String>> storedKeys(WidgetTester tester) async {
    return (await tester.runAsync(() async {
      final box = await Hive.openBox(FormDraftStore.boxName);
      return box.keys.map((e) => e.toString()).toList();
    }))!;
  }

  for (final entry in _pages.entries) {
    testWidgets('صفر كتابة: ${entry.key} يفتح ويستنى 3 ثواني من غير أي مسودة', (tester) async {
    await tester.runAsync(prep);
      tester.view.physicalSize = const Size(1000, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
            home: Directionality(textDirection: TextDirection.rtl, child: entry.value.build())));
        await spin(tester, 3);
        final keys = await storedKeys(tester);
        // لا تغيير في العرض: الصفحة اتبنت فعلاً
        expect(find.byType(Scaffold), findsWidgets);
        expect(keys, isEmpty, reason: 'اتكتبت مسودة من غير أي كتابة: $keys');
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await spin(tester, 1);
      }, () => MockClient((r) async => http.Response(r.url.path.contains('list') || r.url.path.endsWith('s') ? '[]' : '{}', 200)));
      await closeAll(tester);
    });
  }

  testWidgets('FormDraft: discard و clear يلغوا المؤقت المعلق', (tester) async {
    await tester.runAsync(prep);
    final c = TextEditingController();
    var value = '';
    final d = FormDraft(
        pageId: DraftPages.sales,
        snapshot: () => value.isEmpty ? {} : {'v': value},
        restore: (_) async {});
    d.bind([c]);
    value = 'x';
    c.text = 'x';
    await tester.runAsync(() => d.discard());
    await tester.pump(const Duration(seconds: 3));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    expect(await storedKeys(tester), isEmpty);
    c.text = 'xy';
    await tester.runAsync(() => d.clear());
    await tester.pump(const Duration(seconds: 3));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    expect(await storedKeys(tester), isEmpty);
    d.dispose();
    await closeAll(tester);
  });
}
