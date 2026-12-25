// frontend/test/code_defaults_page_test.dart
// صفحة «الكود الافتراضى»: مفتاح ظهور + مفتاح تعديل + جدول القيم والمحسوب.
import 'dart:io';

import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:islam_app/services/cache_partitions.dart';
import 'package:islam_app/services/page_defaults_service.dart';
import 'package:islam_app/services/permissions_service.dart';
import 'package:islam_app/views/dashboard/code_defaults_page.dart';

import 'commercial_queue_regression_test.dart' as f;

Future<void> _drain(WidgetTester tester) async {
  for (var i = 0; i < 40; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;

  setUpAll(() async {
    FirebasePlatform.instance = f.FakeCore();
    FirebaseAuthPlatform.instance = f.FakeAuth();
    f.currentUid = 'uid-A';
    dir = Directory.systemTemp.createTempSync('code_defaults_');
    Hive.init(dir.path);
    SharedPreferences.setMockInitialValues(
        {'user_email': 'u@example.invalid', 'company_code': 'C1'});
    CachePartitions.enable();
    CachePartitions.uidOverrideForTest = () => 'uid-A';
    await CachePartitions.activate('uid-A', 'C1');
  });

  tearDownAll(() async {
    CachePartitions.suspend();
    CachePartitions.uidOverrideForTest = null;
    await Hive.close();
    dir.deleteSync(recursive: true);
  });

  setUp(() async {
    PageDefaultsService().clearMemoryForTest();
    PermissionsService().debugSetPermissionsForTest(
      {
        'الكود الافتراضى': {
          'إظهار الكود الافتراضى': true,
          'تعديل الكود الافتراضى': true,
        },
      },
      role: 'employee',
      branches: ['all'],
    );
  });

  testWidgets('الجدول يعرض الحقول الخمسة والقيم المحسوبة', (tester) async {
    await tester.pumpWidget(const MaterialApp(
        home: CodeDefaultsPage(companyCode: 'C1')));
    await _drain(tester);

    expect(find.text('بادئة الشركة'), findsWidgets);
    expect(find.text('عدد أرقام الصنف'), findsWidgets);
    expect(find.text('طول كود الصنف'), findsOneWidget);
    expect(find.text('طول الملصق الكامل'), findsOneWidget);
    expect(find.text('أقصى وزن بالكيلو'), findsOneWidget);
    // 2001 + 5 = 9، والملصق = 9 + 5 + 1 = 15
    expect(find.text('9'), findsWidgets);
    expect(find.text('15'), findsWidgets);
  });

  testWidgets('بدون مفتاح التعديل: الحقول مقفولة ومفيش حفظ', (tester) async {
    PermissionsService().debugSetPermissionsForTest(
      {
        'الكود الافتراضى': {
          'إظهار الكود الافتراضى': true,
          'تعديل الكود الافتراضى': false,
        },
      },
      role: 'employee',
      branches: ['all'],
    );
    await tester.pumpWidget(const MaterialApp(
        home: CodeDefaultsPage(companyCode: 'C1')));
    await _drain(tester);

    expect(find.text('حفظ'), findsNothing);
    final field = tester.widget<TextField>(find.byType(TextField).first);
    expect(field.enabled, isFalse);
  });

  testWidgets('بدون مفتاح الظهور: الصفحة غير متاحة', (tester) async {
    PermissionsService().debugSetPermissionsForTest(
      {'الكود الافتراضى': {'إظهار الكود الافتراضى': false}},
      role: 'employee',
      branches: ['all'],
    );
    await tester.pumpWidget(const MaterialApp(
        home: CodeDefaultsPage(companyCode: 'C1')));
    await _drain(tester);
    expect(find.text('غير متاح لصلاحيتك'), findsOneWidget);
  });
}
