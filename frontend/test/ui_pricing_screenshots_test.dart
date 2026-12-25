// test/ui_pricing_screenshots_test.dart
// صور مرجعية لتبويبة «تكويد التسعير» (الأنواع بس) في الدارك واللايت
// على 390 و1440. تُولَّد بـ:
// flutter test --update-goldens test/ui_pricing_screenshots_test.dart
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:islam_app/core/theme.dart';
import 'package:islam_app/services/permissions_service.dart';
import 'package:islam_app/services/price_types_service.dart';
import 'package:islam_app/views/dashboard/price_types_page.dart';

Future<void> _fonts() async {
  await (FontLoader('Cairo')
        ..addFont(rootBundle.load('assets/fonts/Cairo-Regular.ttf'))
        ..addFont(rootBundle.load('assets/fonts/Cairo-Bold.ttf')))
      .load();
  await (FontLoader('MaterialIcons')
        ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
      .load();
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(_fonts);

  for (final dark in [false, true]) {
    for (final size in [const Size(390, 900), const Size(1440, 900)]) {
      final label = '${dark ? 'dark' : 'light'}_${size.width.toInt()}';

      testWidgets('price types page $label', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        PermissionsService().debugSetPermissionsForTest(
          {
            'تكويد التسعير': {
              'إظهار تكويد التسعير': true,
              'تعديل تكويد التسعير': true,
            },
          },
          role: 'employee',
          branches: ['all'],
        );
        PriceTypesService.instance.clearMemoryForTest();
        PriceTypesService.instance.applyBroadcast({
          'company_code': 'C1',
          'types': [
            {'id': 1, 'key': 'selling_price', 'name': 'سعر البيع',
             'sort_order': 0, 'is_active': true, 'is_locked': true},
            {'id': 2, 'key': 'wholesale_price', 'name': 'سعر الجملة',
             'sort_order': 1, 'is_active': true, 'is_locked': true},
            {'id': 3, 'key': 'half_wholesale_price', 'name': 'نص الجملة',
             'sort_order': 2, 'is_active': true, 'is_locked': false},
            {'id': 4, 'key': 'offer_price', 'name': 'عرض خاص',
             'sort_order': 3, 'is_active': true, 'is_locked': false},
            {'id': 5, 'key': 'export_price', 'name': 'سعر التصدير',
             'sort_order': 4, 'is_active': true, 'is_locked': false},
          ],
        });

        await tester.pumpWidget(MaterialApp(
          theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme,
          debugShowCheckedModeBanner: false,
          home: const PriceTypesPage(companyCode: 'C1'),
        ));
        await _settle(tester);
        await expectLater(find.byType(MaterialApp),
            matchesGoldenFile('goldens/ui_price_types_$label.png'));
      });
    }
  }
}
