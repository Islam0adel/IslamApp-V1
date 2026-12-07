// اختبارات تاريخ حركة التحويل بين الخزائن: حقل الكالندر في صفحة الإدخال،
// فلتر التاريخ في صفحة المعاينة، وطريقة الدخول من كارت الهوم.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:islam_app/core/theme.dart';
import 'package:islam_app/services/permissions_service.dart';
import 'package:islam_app/services/treasury_transfer_service.dart';
import 'package:islam_app/views/dashboard/treasury_transfer_page.dart';
import 'package:islam_app/views/dashboard/treasury_transfers_page.dart';
import 'commercial_queue_regression_test.dart' as f;

String source(String path) => File(path).readAsStringSync();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = f.FakeCore();
  FirebaseAuthPlatform.instance = f.FakeAuth();
  late Directory dir;
  const names = [
    'coding_box',
    TreasuryTransferService.recordsBox,
    TreasuryTransferService.effectsBox,
    TreasuryTransferService.pendingBox,
  ];

  setUpAll(() {
    dir = Directory.systemTemp.createTempSync('treasury_date_');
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
        'تحويلات الخزائن': {'إضافة': true, 'معاينة': true, 'تعديل': true},
      },
      role: 'employee',
      branches: ['all'],
    );
    await Hive.box('coding_box').put('C1_safes', [
      {'code': '1', 'name': 'الرئيسية'},
      {'code': '2', 'name': 'الفرعية'},
    ]);
  });

  group('تاريخ الحركة المخزّن', () {
    test('يتنسّق yyyy-MM-dd', () {
      expect(transferDateValue(DateTime(2026, 12, 7)), '2026-12-07');
      expect(transferDateValue(DateTime(2026, 1, 31)), '2026-01-31');
    });
  });

  group('فلتر تاريخ المعاينة', () {
    final rows = <Map<String, dynamic>>[
      {'id': 'a', 'date': '2026-11-01'},
      {'id': 'b', 'date': '2026-12-07'},
      {'id': 'c', 'date': '2026-12-20'},
      {'id': 'd'},
    ];

    test('بدون فلتر يرجّع كل السجلات', () {
      expect(filterTransfersByDateRange(rows, null, null).length, 4);
    });

    test('من تاريخ فقط', () {
      final out = filterTransfersByDateRange(rows, DateTime(2026, 12, 1), null);
      expect(out.map((r) => r['id']), ['b', 'c']);
    });

    test('إلى تاريخ فقط', () {
      final out = filterTransfersByDateRange(rows, null, DateTime(2026, 11, 30));
      expect(out.map((r) => r['id']), ['a']);
    });

    test('المدى شامل الطرفين ويستثني السجل بلا تاريخ', () {
      final out = filterTransfersByDateRange(
          rows, DateTime(2026, 12, 7), DateTime(2026, 12, 7));
      expect(out.map((r) => r['id']), ['b']);
    });
  });

  group('صفحة الإدخال: حقل التاريخ بالكالندر', () {
    testWidgets('يعرض تاريخ اليوم افتراضيًا ويفتح كالندر عند الضغط',
        (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.lightTheme,
        home: TreasuryTransferPage(
          companyCode: 'C1',
          userName: 'موظف',
          selectedBranchCode: 'B1',
        ),
      ));
      await tester.pumpAndSettle();

      final today = DateFormat('yyyy-MM-dd').format(DateTime.now());
      expect(find.text('التاريخ'), findsOneWidget);
      expect(find.text(today), findsOneWidget);
      // الحقل كالندر لا إدخال نصي
      expect(find.widgetWithText(TextField, today), findsNothing);

      await tester.tap(find.text(today));
      await tester.pumpAndSettle();
      final dialog =
          tester.widget<DatePickerDialog>(find.byType(DatePickerDialog));
      // الكالندر يفتح على تاريخ اليوم
      expect(DateFormat('yyyy-MM-dd').format(dialog.initialDate ?? DateTime(0)),
          today);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('في التعديل يعرض تاريخ الحركة الأصلي', (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.lightTheme,
        home: TreasuryTransferPage(
          companyCode: 'C1',
          userName: 'موظف',
          selectedBranchCode: 'B1',
          editItem: {
            'id': 'r1',
            'serial': 12,
            'from_treasury': 'الرئيسية',
            'to_treasury': 'الفرعية',
            'amount': 100,
            'statement': 'تحويل',
            'date': '2026-11-15',
            'branch_code': 'B1',
          },
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('2026-11-15'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('ربط الدخول من الهوم والمعاينة', () {
    test('كارت الهوم يفتح صفحة الإدخال لمن يملك صلاحية الإضافة', () {
      final src = source('lib/views/dashboard/home_page.dart');
      expect(src.contains("import 'treasury_transfer_page.dart';"), isTrue);
      expect(
        src.contains('PermissionsService().canAddTreasuryTransfer\n'
            '                              ? TreasuryTransferPage('),
        isTrue,
      );
    });

    test('أيقونة المعاينة موجودة في شريط صفحة الإدخال', () {
      final src = source('lib/views/dashboard/treasury_transfer_page.dart');
      expect(src.contains("tooltip: 'معاينة التحويلات'"), isTrue);
      expect(src.contains('TreasuryTransfersPage('), isTrue);
      // التاريخ المخزّن يأتي من الحقل لا من ساعة الجهاز
      expect(src.contains("'date': transferDateValue(_transferDate),"), isTrue);
      expect(src.contains("'date': widget.editItem?['date'] ??"), isFalse);
    });

    test('صفحة المعاينة تعرض فلتر من/إلى', () {
      final src = source('lib/views/dashboard/treasury_transfers_page.dart');
      expect(src.contains("_dateFilterButton('من'"), isTrue);
      expect(src.contains("_dateFilterButton('إلى'"), isTrue);
      expect(src.contains('filterTransfersByDateRange'), isTrue);
    });
  });
}
