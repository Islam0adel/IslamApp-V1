// test/ui_live_screenshots_test.dart
// صور من صفحة حقيقية (الكود الافتراضى) والقائمة المنسدلة مفتوحة جواها —
// مش render لكومبوننت على خلفية سودا. تُولَّد بـ:
// flutter test --update-goldens test/ui_live_screenshots_test.dart
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:islam_app/core/theme.dart';
import 'package:islam_app/services/code_defaults_service.dart';
import 'package:islam_app/services/page_defaults_service.dart';
import 'package:islam_app/services/permissions_service.dart';
import 'package:islam_app/views/dashboard/code_defaults_page.dart';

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
    testWidgets('dropdown open inside real page dark=$dark', (tester) async {
      tester.view.physicalSize = const Size(390, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({
        'user_email': 'u@example.invalid',
        'company_code': 'C1',
      });
      PageDefaultsService().clearMemoryForTest();
      CodeDefaultsService.instance.clearMemoryForTest();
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

      await tester.pumpWidget(MaterialApp(
        theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme,
        debugShowCheckedModeBanner: false,
        home: const CodeDefaultsPage(companyCode: 'C1'),
      ));
      await _settle(tester);

      // نفتح قائمة الوحدة جوه الصفحة نفسها
      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pumpAndSettle();
      await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile(
              'goldens/ui_live_dropdown_${dark ? 'dark' : 'light'}_390.png'));
      // نقفل القائمة عشان التست ينضف
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
    });
  }
}
