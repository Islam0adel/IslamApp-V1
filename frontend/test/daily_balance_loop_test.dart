// test/daily_balance_loop_test.dart
// حلقة التحميل في صفحة اليومية: مستمع البوكس لازم يتجاهل مفاتيح الأرصدة،
// وكتابة الأرصدة ما تتكررش لو القيمة زي ما هي.
import 'dart:io';

import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

// import 'package:islam_app/services/cache_partitions.dart';
// import 'package:islam_app/services/daily_service.dart';
import 'package:islam_app/services/form_draft_store.dart';
import 'package:islam_app/services/permissions_service.dart';
import 'package:islam_app/views/dashboard/daily_page.dart';

import 'commercial_queue_regression_test.dart' as f;

late Directory _dir;
var _seeded = false;

Future<void> _prep() async {
  if (!_seeded) {
    _dir = Directory.systemTemp.createTempSync('daily_loop_');
    Hive.init(_dir.path);
    _seeded = true;
  }
  for (final name in const [
    'cache_metadata_box',
    'coding_box',
    'daily_transactions_box',
    'form_drafts_box',
    'journal_pending_box',
    'journal_save_intents_box',
    'journal_import_batches_box',
    'supplier_settlement_box',
    'treasury_effects_box',
    'users_box',
  ]) {
    await Hive.openBox(name);
  }
  final coding = Hive.box('coding_box');
  if (!coding.containsKey('C1_safes')) {
    await coding.put('C1_safes', [
      {'code': '1', 'name': 'A'},
      {'code': '2', 'name': 'B'},
    ]);
  }
  if (!coding.containsKey('C1_types')) {
    await coding.put('C1_types', [
      {'code': '1', 'name': 'Income', 'type': 'وارد'},
    ]);
  }
}

Future<void> _spin(WidgetTester tester, int seconds) async {
  for (var i = 0; i < seconds * 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)));
  }
}

Future<void> _pump(WidgetTester tester) async {
  await tester.runAsync(_prep);
  tester.view.physicalSize = const Size(1000, 1800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await http.runWithClient(() async {
    await tester.pumpWidget(MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: const DailyPage(
            companyCode: 'C1', selectedBranchCode: 'B1', branchName: 'B1'),
      ),
    ));
    await _spin(tester, 2);
  }, () => MockClient((r) async => http.Response('[]', 200)));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = f.FakeCore();
  FirebaseAuthPlatform.instance = f.FakeAuth();

  setUp(() {
    SharedPreferences.setMockInitialValues({'company_code': 'C1'});
    f.currentUid = 'uid-A';
    FormDraftStore.ownerOverrideForTest = 'uid-A';
    FormDraftStore.companyOverrideForTest = 'C1';
    PermissionsService().debugSetPermissionsForTest(
        {
          'حركة الخزينة': {
            'ادخال اذون': true,
            'المعاينة': true,
            'التعديل': true,
            'شاشات الارصدة': true,
          },
          'التكويد': {'عرض سعر الجملة': true, 'اضافة صنف': true},
          'صلاحيات عامة': {'العمل أوفلاين': true},
        },
        role: 'employee',
        branches: ['B1']);
  });

  tearDown(() {
    FormDraftStore.ownerOverrideForTest = null;
    FormDraftStore.companyOverrideForTest = null;
  });

  testWidgets('حدث على مفتاح الأرصدة ما بيعملش إعادة تحميل', (tester) async {
    await _pump(tester);
    expect(find.textContaining('إذن رقم:'), findsOneWidget);
    final before = tester.widget<Text>(find.textContaining('إذن رقم:')).data;

    // نكتب مفتاح أرصدة بقيم جديدة جوه البوكس اللي الصفحة بتسمع عليه
    await tester.runAsync(() async {
      await Hive.box('daily_transactions_box').put('C1_balances_B1', {'A': 99.0});
    });
    await _spin(tester, 1);

    expect(find.textContaining('إذن رقم:'), findsOneWidget);
    expect(tester.widget<Text>(find.textContaining('إذن رقم:')).data, before);
    // ومفيش شاشة تحميل كاملة ظهرت
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('صف يومية جديد بيعمل إعادة تحميل (الرقم بيتحدث)', (tester) async {
    await _pump(tester);
    expect(find.text('إذن رقم: 1'), findsOneWidget);

    await tester.runAsync(() async {
      await Hive.box('daily_transactions_box').put('C1_7', {
        'company_code': 'C1',
        'branch_code': 'B1',
        'serial': 7,
        'amount': 10.0,
        'type': 'وارد',
        'treasury': 'A',
        'category': 'Income',
        'date': '2026-12-25',
        'statement': 'row',
      });
    });
    await _spin(tester, 1);

    expect(find.text('إذن رقم: 8'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('الأرصدة بتتحدث من ValueNotifier مش من rebuild للصفحة',
      (tester) async {
    await _pump(tester);
    // شبكة الأرصدة جوه ValueListenableBuilder
    expect(find.byType(ValueListenableBuilder<int>), findsWidgets);
    await tester.pumpWidget(const SizedBox());
  });
}
