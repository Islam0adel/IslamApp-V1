// حفظ/رجوع «ساعات العمل اليومية» من تبويب «مواعيد العمل» نفسه.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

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

Future<void> _pump(
  WidgetTester tester,
  HREmployeeSettingsModel settings,
  Future<void> Function({
    required String checkIn,
    required String checkOut,
    required bool flexible,
    required bool useFixedMonthDays,
    required int workHours,
  }) onSave,
) async {
  tester.view.physicalSize = const Size(430, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        body: WorkScheduleEditor(
          settings: settings,
          onSave: onSave,
          isSaving: false,
        ),
      ),
    ),
  ));
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await _fonts();
    _dir = Directory.systemTemp.createTempSync('work_hours_page_');
    Hive.init(_dir.path);
    await Hive.openBox('form_drafts_box');
  });

  testWidgets('القيمة بتتعرض من الإعداد (٨)', (tester) async {
    final settings = HREmployeeSettingsModel(
      companyCode: 'C1',
      employeeCode: 'E1',
      workHours: 8,
    );
    await _pump(tester, settings, ({
      required String checkIn,
      required String checkOut,
      required bool flexible,
      required bool useFixedMonthDays,
      required int workHours,
    }) async {});
    expect(find.text('8'), findsOneWidget);
    expect(find.text('9'), findsNothing);
  });

  testWidgets('الزيادة والحفظ بيرجّعوا القيمة الجديدة', (tester) async {
    final settings = HREmployeeSettingsModel(
      companyCode: 'C1',
      employeeCode: 'E1',
      workHours: 9,
    );
    int? saved;
    await _pump(tester, settings, ({
      required String checkIn,
      required String checkOut,
      required bool flexible,
      required bool useFixedMonthDays,
      required int workHours,
    }) async {
      saved = workHours;
    });

    await tester.tap(find.byIcon(Icons.add_circle_outline_rounded));
    await tester.pump();
    expect(find.text('10'), findsOneWidget);

    await tester.tap(find.text('حفظ'));
    await tester.pump();
    expect(saved, 10);
  });

  testWidgets('النقصان ما ينزلش تحت ١', (tester) async {
    final settings = HREmployeeSettingsModel(
      companyCode: 'C1',
      employeeCode: 'E1',
      workHours: 1,
    );
    await _pump(tester, settings, ({
      required String checkIn,
      required String checkOut,
      required bool flexible,
      required bool useFixedMonthDays,
      required int workHours,
    }) async {});
    await tester.tap(find.byIcon(Icons.remove_circle_outline_rounded));
    await tester.pump();
    expect(find.text('1'), findsOneWidget);
  });
}
