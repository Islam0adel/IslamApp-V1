// اختبارات واجهة شاشة الفروق وزرار «تحديث وإعادة المحاولة»
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:islam_app/services/conflict_rebase.dart';
import 'package:islam_app/views/dashboard/conflict_diff_dialog.dart';

Widget _host(Widget child) => MaterialApp(
    home: Directionality(
        textDirection: TextDirection.rtl, child: Scaffold(body: child)));

void main() {
  testWidgets('الزرار بيعرض النص وبينادي الدالة ومقفول وقت الانشغال', (t) async {
    var taps = 0;
    await t.pumpWidget(_host(
        ConflictRetryButton(busy: false, onPressed: () => taps++)));
    expect(find.text('تحديث وإعادة المحاولة'), findsOneWidget);
    // TextButton.icon مبقى بيرجّع TextButton بالظبط في فلاتر الحالية، فبنضغط
    // على النص نفسه بدل النوع.
    await t.tap(find.text('تحديث وإعادة المحاولة'));
    expect(taps, 1);
    await t.pumpWidget(
        _host(ConflictRetryButton(busy: true, onPressed: () => taps++)));
    await t.tap(find.text('تحديث وإعادة المحاولة'), warnIfMissed: false);
    expect(taps, 1);
  });

  testWidgets('شاشة الفروق بتعرض القيمتين والاختيار بيرجع للمستخدم', (t) async {
    Map<String, String>? result;
    await t.pumpWidget(_host(Builder(
        builder: (ctx) => TextButton(
            onPressed: () async => result = await showConflictDiffDialog(
                ctx, const [FieldDiff('statement', 'قيمة السيرفر', 'قيمتي')]),
            child: const Text('open')))));
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(find.text('عندك: قيمتي'), findsOneWidget);
    expect(find.text('السيرفر: قيمة السيرفر'), findsOneWidget);
    // الافتراضي شغل المستخدم؛ بنختار السيرفر لحقل واحد
    await t.tap(find.byKey(const ValueKey('server_statement')));
    await t.pump();
    await t.tap(find.text('تأكيد وإعادة المحاولة'));
    await t.pumpAndSettle();
    expect(result, {'statement': 'server'});
  });

  testWidgets('الإلغاء بيسيب الشغل زي ما هو (null)', (t) async {
    Map<String, String>? result = {'x': 'y'};
    await t.pumpWidget(_host(Builder(
        builder: (ctx) => TextButton(
            onPressed: () async => result = await showConflictDiffDialog(
                ctx, const [FieldDiff('a', '1', '2')]),
            child: const Text('open')))));
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    await t.tap(find.text('سيب الشغل زي ما هو'));
    await t.pumpAndSettle();
    expect(result, isNull);
  });

  testWidgets('السجل اتحذف: بنعرض شغل المستخدم والاختيار تجاهل/سيب', (t) async {
    bool? drop;
    await t.pumpWidget(_host(Builder(
        builder: (ctx) => TextButton(
            onPressed: () async => drop = await showServerMissingDialog(
                ctx, const [FieldDiff('statement', '', 'شغلي')]),
            child: const Text('open')))));
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(find.text('• statement: شغلي'), findsOneWidget);
    await t.tap(find.text('سيب الشغل محفوظ'));
    await t.pumpAndSettle();
    expect(drop, false);
  });
}
