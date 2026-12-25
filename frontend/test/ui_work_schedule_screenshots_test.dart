// test/ui_work_schedule_screenshots_test.dart
// صور مرجعية لتبويب «مواعيد العمل» (الحضور/الانصراف/مرونة/الشهر ثابت/
// ساعات العمل اليومية) في الدارك واللايت على 390 و1440.
// تُولَّد بـ: flutter test --update-goldens test/ui_work_schedule_screenshots_test.dart
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:islam_app/core/theme.dart';
import 'package:islam_app/models/hr_models.dart';
import 'package:islam_app/pages/hr/vacations_page.dart';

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

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await _fonts();
    _dir = Directory.systemTemp.createTempSync('work_schedule_shots_');
    Hive.init(_dir.path);
    await Hive.openBox('form_drafts_box');
    await Hive.openBox('employee_settings_pending_box');
  });

  final settings = HREmployeeSettingsModel(
    companyCode: 'C1',
    employeeCode: 'E1',
    defaultCheckIn: '16:00',
    defaultCheckOut: '01:00',
    workHours: 9,
  );

  for (final dark in [false, true]) {
    for (final size in [const Size(390, 900), const Size(1440, 900)]) {
      final label = '${dark ? 'dark' : 'light'}_${size.width.toInt()}';

      testWidgets('work schedule tab $label', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(MaterialApp(
          theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme,
          debugShowCheckedModeBanner: false,
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              body: WorkScheduleEditor(
                settings: settings,
                onSave: ({
                  required String checkIn,
                  required String checkOut,
                  required bool flexible,
                  required bool useFixedMonthDays,
                  required int workHours,
                }) async {},
                isSaving: false,
              ),
            ),
          ),
        ));
        await _settle(tester);
        await expectLater(find.byType(MaterialApp),
            matchesGoldenFile('goldens/ui_work_schedule_$label.png'));
      });
    }
  }
}
