// frontend/test/code_defaults_unit_test.dart
// الوحدة الافتراضية (قطعة/كيلو): قراءة القيمة، ترتيب المصادر، والتكويد بياخد
// وحدة الشركة من الكاش (بدون أي طلب سيرفر).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:islam_app/services/code_defaults_service.dart';
import 'package:islam_app/services/page_defaults_service.dart';
import 'package:islam_app/services/permissions_service.dart';
import 'package:islam_app/views/dashboard/code_defaults_page.dart';
import 'package:islam_app/views/dashboard/coding_page.dart';

Future<void> _drain(WidgetTester tester) async {
  for (var i = 0; i < 40; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)));
  }
}

Directory? _tmp;

// Hive بيجهز برة الـfake async: الفتح جوه testWidgets بيعلّق
Future<void> _setupHive() async {
  _tmp = await Directory.systemTemp.createTemp('hive_coding_unit_');
  Hive.init(_tmp!.path);
  final box = await Hive.openBox('coding_box');
  await box.put('01_branches', [
    {'code': 'B1', 'name': 'فرع 1'},
  ]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(_setupHive);

  tearDownAll(() async {
    await Hive.close();
    _tmp?.deleteSync(recursive: true);
  });

  setUp(() {
    SharedPreferences.setMockInitialValues(
        {'user_email': 'u@example.invalid', 'company_code': 'C1'});
    CodeDefaultsService.instance.clearMemoryForTest();
    PageDefaultsService().clearMemoryForTest();
  });

  group('قراءة الوحدة من الخريطة', () {
    test('default_unit تتحول لـ unit، والقيم القديمة والغريبة تتظبط', () {
      expect(CodeDefaults.fromMap({'default_unit': 'كيلو'}).unit, 'كيلو');
      expect(CodeDefaults.fromMap({'unit': 'قطعة'}).unit, 'قطعة');
      // «وزن» قيمة قديمة معناها كيلو
      expect(CodeDefaults.fromMap({'unit': 'وزن'}).unit, 'كيلو');
      // أي قيمة تانية → مفيش قيمة صالحة → «قطعة»
      expect(CodeDefaults.fromMap({'default_unit': 'طن'}).unit, isNull);
      expect(CodeDefaults.fromMap({'default_unit': 'طن'}).unitOrDefault,
          'قطعة');
      expect(CodeDefaults.fromMap(null).unit, isNull);
      expect(CodeDefaults.fromMap(null).unitOrDefault, 'قطعة');
    });

    test('البث بيحوّل default_unit للكاش والقراءة بتشوفه', () {
      CodeDefaultsService.instance.applyBroadcast({
        'company_code': 'C1',
        'prefix': '2001',
        'item_digits': 5,
        'weight_digits': 5,
        'reserved_digits': 1,
        'decimals': 3,
        'default_unit': 'كيلو',
      });
      expect(CodeDefaultsService.instance.value('C1').unit, 'كيلو');
      expect(CodeDefaultsService.instance.defaultUnit('C1'), 'كيلو');
    });
  });

  group('ترتيب الوحدة: الشركة ← افتراضي الصفحة ← قطعة', () {
    test('إعداد الشركة يغلب الافتراضي المحلي', () async {
      await PageDefaultsService().save(
        companyCode: 'C1',
        userKey: 'u@example.invalid',
        data: {
          'code': {'unit': 'قطعة'}
        },
      );
      CodeDefaultsService.instance.applyBroadcast({
        'company_code': 'C1',
        'default_unit': 'كيلو',
      });
      expect(CodeDefaultsService.instance.defaultUnit('C1'), 'كيلو');
    });

    test('بدون إعداد شركة: الافتراضي المحلي', () async {
      await PageDefaultsService().save(
        companyCode: 'C2',
        userKey: 'u@example.invalid',
        data: {
          'code': {'unit': 'كيلو'}
        },
      );
      PageDefaultsService().clearMemoryForTest();
      await PageDefaultsService().ensureLoaded('C2');
      expect(CodeDefaultsService.instance.defaultUnit('C2'), 'كيلو');
    });

    test('مفيش أي إعداد: قطعة', () {
      expect(CodeDefaultsService.instance.defaultUnit('C3'), 'قطعة');
    });
  });

  testWidgets('صفحة الكود الافتراضي: خانة الوحدة بعرض قيمة الشركة',
      (tester) async {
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
    CodeDefaultsService.instance.applyBroadcast({
      'company_code': 'C1',
      'prefix': '2001',
      'item_digits': 5,
      'weight_digits': 5,
      'reserved_digits': 1,
      'decimals': 3,
      'default_unit': 'كيلو',
    });

    await tester.pumpWidget(
        const MaterialApp(home: CodeDefaultsPage(companyCode: 'C1')));
    await _drain(tester);

    expect(find.text('الوحدة الافتراضية'), findsWidgets);
    expect(find.text('كيلو'), findsWidgets);
  });

  group('مدى القيم زي السيرفر', () {
    test('نفس حدود routes/settings.py', () {
      final high = CodeDefaults.fromMap({
        'itemDigits': 9,
        'weightDigits': 12,
        'reservedDigits': 9,
        'decimals': 7,
      });
      expect(high.itemDigits, 8);
      expect(high.weightDigits, 8);
      expect(high.reservedDigits, 8);
      expect(high.decimals, 6);

      final low = CodeDefaults.fromMap({
        'itemDigits': 0,
        'weightDigits': 0,
        'reservedDigits': 0,
        'decimals': -1,
      });
      expect(low.itemDigits, 1);
      expect(low.weightDigits, 1);
      expect(low.reservedDigits, 1);
      expect(low.decimals, 0);
    });
  });

  testWidgets('الجدول بيتحدث وانت بتكتب + رسالة مدى للقيمة الغلط',
      (tester) async {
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
    CodeDefaultsService.instance.applyBroadcast({
      'company_code': 'C1',
      'prefix': '2001',
      'item_digits': 5,
      'weight_digits': 5,
      'reserved_digits': 1,
      'decimals': 3,
      'default_unit': 'قطعة',
    });

    await tester.pumpWidget(
        const MaterialApp(home: CodeDefaultsPage(companyCode: 'C1')));
    await _drain(tester);

    // قبل الكتابة: 2001 + 5 أرقام = 9، والملصق = 15
    expect(find.text('200100001'), findsWidgets);
    expect(find.text('كود صنف نموذجي'), findsOneWidget);
    expect(find.text('ملصق نموذجي'), findsOneWidget);

    // نكتب 8 في «عدد أرقام الصنف» من غير حفظ: الجدول يتحدث فورًا
    final itemDigitsField = find.ancestor(
        of: find.text('عدد أرقام الصنف'),
        matching: find.byType(TextField)).first;
    await tester.enterText(itemDigitsField, '8');
    await tester.pump();
    // طول كود الصنف = 4 + 8 = 12، والملصق = 12 + 5 + 1 = 18
    expect(find.text('18'), findsWidgets);
    expect(find.text('200100000001'), findsWidgets); // 2001 + 8 + 5 + 1

    // قيمة خارج المدى: رسالة تحت الخانة، ومفيش حفظ
    await tester.enterText(itemDigitsField, '99');
    await tester.pump();
    expect(find.text('من 1 إلى 8'), findsOneWidget);
  });

  testWidgets('التكويد بياخد وحدة الشركة من الكاش', (tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    PermissionsService().debugSetPermissionsForTest(
      {
        'التكويد': {
          'عرض سعر الجملة': true, 'اضافة صنف': true, 'معاينة': true,
        },
      },
      role: 'admin',
      branches: ['all'],
    );
    // إعداد الشركة في الكاش (زي ما البث بيحطه)
    CodeDefaultsService.instance.applyBroadcast({
      'company_code': '01',
      'prefix': '2001',
      'item_digits': 5,
      'weight_digits': 5,
      'reserved_digits': 1,
      'decimals': 3,
      'default_unit': 'كيلو',
    });

    await tester.pumpWidget(const MaterialApp(
      home: CodingPage(companyCode: '01'),
    ));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }

    // خانة الوحدة في التكويد بتعرض وحدة الشركة
    final unitField = find.byType(DropdownButtonFormField<String>);
    expect(unitField, findsWidgets);
    final values = tester
        .widgetList<DropdownButtonFormField<String>>(unitField)
        .map((field) => field.initialValue)
        .toList();
    expect(values, contains('كيلو'));
  });
}
