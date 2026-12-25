// test/ui_glass_screenshots_test.dart
// صور مرجعية (goldens) لشكل القوائم والكالندر في الفاتح والداكن.
// تُولَّد بـ: flutter test --update-goldens test/ui_glass_screenshots_test.dart
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:islam_app/core/theme.dart';

Future<void> _fonts() async {
  await (FontLoader('Cairo')
        ..addFont(rootBundle.load('assets/fonts/Cairo-Regular.ttf'))
        ..addFont(rootBundle.load('assets/fonts/Cairo-Bold.ttf')))
      .load();
  await (FontLoader('MaterialIcons')
        ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
      .load();
}

Widget _dropdownDemo(ThemeData theme) => MaterialApp(
      theme: theme,
      debugShowCheckedModeBanner: false,
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: DropdownButtonFormField<String>(
                  dropdownColor: AppTheme.dropdownBackground(context),
                  initialValue: 'قطعة',
                  decoration: const InputDecoration(labelText: 'وحدة القياس'),
                  items: const [
                    DropdownMenuItem(value: 'قطعة', child: Text('قطعة')),
                    DropdownMenuItem(value: 'كيلو', child: Text('كيلو')),
                  ],
                  onChanged: (_) {},
                ),
              ),
            ),
          ),
        ),
      ),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(_fonts);

  for (final dark in [false, true]) {
    for (final size in [const Size(390, 700), const Size(1440, 900)]) {
      final label = '${dark ? 'dark' : 'light'}_${size.width.toInt()}';
      testWidgets('dropdown open $label', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
            _dropdownDemo(dark ? AppTheme.darkTheme : AppTheme.lightTheme));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(DropdownButtonFormField<String>));
        await tester.pumpAndSettle();
        await expectLater(find.byType(MaterialApp),
            matchesGoldenFile('goldens/ui_dropdown_$label.png'));
      });

      testWidgets('calendar open $label', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        late BuildContext ctx;
        await tester.pumpWidget(MaterialApp(
          theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme,
          debugShowCheckedModeBanner: false,
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              body: Builder(builder: (c) {
                ctx = c;
                return const SizedBox.shrink();
              }),
            ),
          ),
        ));
        await tester.pumpAndSettle();
        showDatePicker(
          context: ctx,
          initialDate: DateTime(2026, 12, 25),
          firstDate: DateTime(2020),
          lastDate: DateTime(2030),
        );
        await tester.pumpAndSettle();
        await expectLater(find.byType(MaterialApp),
            matchesGoldenFile('goldens/ui_calendar_$label.png'));
      });
    }
  }
}
