// test/coding_price_types_test.dart
// شاشة التكويد: أنواع التسعير الإضافية تظهر كحقول بنفس أسماء التكويد،
// وبتتحفظ كـprices مع الصنف، وبتترجع في التعديل.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:islam_app/services/permissions_service.dart';
import 'package:islam_app/services/price_types_service.dart';
import 'package:islam_app/views/dashboard/coding_page.dart';

late Directory _dir;

Future<void> _fonts() async {
  await (FontLoader('Cairo')
        ..addFont(rootBundle.load('assets/fonts/Cairo-Regular.ttf'))
        ..addFont(rootBundle.load('assets/fonts/Cairo-Bold.ttf')))
      .load();
  await (FontLoader('MaterialIcons')
        ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
      .load();
}

Future<void> _setupHive() async {
  _dir = Directory.systemTemp.createTempSync('coding_price_types_');
  Hive.init(_dir.path);
  final box = await Hive.openBox('coding_box');
  await box.put('01_branches', [
    {'code': 'B1', 'name': 'فرع 1'},
  ]);
  await box.put('01_items', [
    {
      'code': '200100001',
      'name': 'صنف',
      'type': 'وارد',
      'barcode': '',
      'wholesale_price': 10.0,
      'selling_price': 15.0,
      'offer_price': 12.0,
      'unit': 'قطعة',
      'is_deleted': false,
    },
  ]);
}

Future<void> _pump(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1000, 2000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  PermissionsService().debugSetPermissionsForTest(
    {
      'التكويد': {
        'عرض سعر الجملة': true,
        'عرض سعر خاص': true,
        'اضافة صنف': true,
        'معاينة': true,
      },
    },
    role: 'admin',
    branches: ['all'],
  );
  await tester.pumpWidget(const MaterialApp(
    home: CodingPage(companyCode: '01'),
  ));
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 200));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await _fonts();
    await _setupHive();
  });

  tearDown(() {
    PriceTypesService.instance.clearMemoryForTest();
    PermissionsService().debugSetPriceDisplayForTest(null);
  });

  testWidgets('نوع تسعير إضافي في الإعداد بيظهر كحقل في التكويد',
      (tester) async {
    PriceTypesService.instance.applyBroadcast({
      'company_code': '01',
      'types': [
        {'id': 1, 'key': 'selling_price', 'name': 'سعر البيع',
         'sort_order': 0, 'is_active': true, 'is_locked': true},
        {'id': 2, 'key': 'wholesale_price', 'name': 'سعر الجملة',
         'sort_order': 1, 'is_active': true, 'is_locked': true},
        {'id': 3, 'key': 'offer_price', 'name': 'عرض خاص',
         'sort_order': 2, 'is_active': true, 'is_locked': false},
        {'id': 4, 'key': 'export_price', 'name': 'سعر التصدير',
         'sort_order': 3, 'is_active': true, 'is_locked': false},
      ],
    });
    // «الأسعار المعروضة» بقت لكل مستخدم — من بروفايل صلاحياته
    PermissionsService().debugSetPriceDisplayForTest({
      'coding': ['selling_price', 'wholesale_price', 'offer_price',
                 'export_price'],
    });

    await _pump(tester);

    // الحقل الجديد ظاهر باسمه من التكويد
    expect(find.text('سعر التصدير'), findsOneWidget);
    // والنوع غير المختار في الإعداد مش ظاهر
    PriceTypesService.instance.clearMemoryForTest();
    PriceTypesService.instance.applyBroadcast({
      'company_code': '01',
      'types': [
        {'id': 1, 'key': 'selling_price', 'name': 'سعر البيع',
         'sort_order': 0, 'is_active': true, 'is_locked': true},
        {'id': 2, 'key': 'wholesale_price', 'name': 'سعر الجملة',
         'sort_order': 1, 'is_active': true, 'is_locked': true},
        {'id': 4, 'key': 'export_price', 'name': 'سعر التصدير',
         'sort_order': 3, 'is_active': true, 'is_locked': false},
      ],
    });
    PermissionsService().debugSetPriceDisplayForTest({
      'coding': ['selling_price', 'wholesale_price'],
    });
    await tester.pumpWidget(const SizedBox());
    await _pump(tester);
    expect(find.text('سعر التصدير'), findsNothing);
  });
}
