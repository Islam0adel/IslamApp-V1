// test/price_display_permissions_test.dart
// «الأسعار المعروضة» لكل موظف: بتوصل مع بروفايل الصلاحيات، بتتقرأ من
// المحرر، والشكل البايظ بيرجع للافتراضي من غير ما يوقف البرنامج.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:islam_app/services/permission_editor_snapshot.dart';
import 'package:islam_app/services/permissions_service.dart';
import 'package:islam_app/services/price_types_service.dart';
import 'package:islam_app/views/widgets/price_display_selector.dart';

Map<String, dynamic> _editorPayload({dynamic priceDisplay}) => {
      'email': 'target@example.invalid',
      'uid': 'target-uid',
      'profile_version': 'v1',
      'company_policy_active': false,
      'permissions': <String, dynamic>{},
      if (priceDisplay != null) 'price_display': priceDisplay,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('price_display في محرر الصلاحيات', () {
    test('بيتقرا زي ما هو محفوظ', () {
      final editor = PermissionEditorSnapshot.fromJson(_editorPayload(
          priceDisplay: {
        'sales': ['selling_price', 'offer_price'],
        'purchases': <String>[],
      }));
      expect(editor.priceDisplay['sales'], ['selling_price', 'offer_price']);
      expect(editor.priceDisplay['purchases'], isEmpty);
      // القسم الغائب = مش محدد
      expect(editor.priceDisplay.containsKey('coding'), isFalse);
    });

    test('مش موجود = خريطة فاضية (الواجهة تعرض الافتراضي)', () {
      final editor = PermissionEditorSnapshot.fromJson(_editorPayload());
      expect(editor.priceDisplay, isEmpty);
    });

    test('شكل بايظ بيتشال بدل ما يوقف المحرر', () {
      final editor = PermissionEditorSnapshot.fromJson(
          _editorPayload(priceDisplay: 'sales'));
      expect(editor.priceDisplay, isEmpty);
      expect(editor.email, 'target@example.invalid');
    });

    test('قيم غير نصية جوه القسم بتتجاهل', () {
      final editor = PermissionEditorSnapshot.fromJson(_editorPayload(
          priceDisplay: {
        'sales': ['selling_price', 5, null],
      }));
      expect(editor.priceDisplay['sales'], ['selling_price']);
    });
  });

  group('تنضيف price_display الجاي من السيرفر', () {
    test('بيسقط الأقسام البايظة ويحتفظ بالقوائم', () {
      final out = PermissionsService.normalizePriceDisplay({
        'sales': ['selling_price'],
        'purchases': 'wholesale_price',
        'coding': <String>[],
      });
      expect(out['sales'], ['selling_price']);
      expect(out.containsKey('purchases'), isFalse);
      expect(out['coding'], isEmpty);
    });

    test('مش خريطة = فاضي', () {
      expect(PermissionsService.normalizePriceDisplay('x'), isEmpty);
      expect(PermissionsService.normalizePriceDisplay(null), isEmpty);
    });
  });

  group('القراءة في الصفحات', () {
    test('من غير إعداد محفوظ: الافتراضي بالحرف', () {
      PriceTypesService.instance.clearMemoryForTest();
      expect(PriceTypesService.instance.displayKeys('C1', 'sales'),
          kDefaultPriceDisplay['sales']);
      expect(PriceTypesService.instance.displayKeys('C1', 'purchases'),
          kDefaultPriceDisplay['purchases']);
    });
  });

  group('اختيار الأسعار المعروضة', () {
    List<String> selected = [];

    Widget harness({bool enabled = true}) => MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => PriceDisplaySelector(
                section: 'sales',
                selected: selected,
                types: kDefaultPriceTypes,
                enabled: enabled,
                onChanged: (next) => setState(() => selected = next),
              ),
            ),
          ),
        );

    setUp(() => selected = ['selling_price']);

    testWidgets('الضغط بيضيف ويشيل', (tester) async {
      await tester.pumpWidget(harness());
      await tester.pumpAndSettle();
      expect(find.text('الأسعار المعروضة في المبيعات'), findsOneWidget);
      await tester.tap(find.text('عرض خاص'));
      await tester.pumpAndSettle();
      expect(selected, ['selling_price', 'offer_price']);
      await tester.tap(find.text('سعر البيع'));
      await tester.pumpAndSettle();
      expect(selected, ['offer_price']);
    });

    testWidgets('تحديد الكل بيختار كل الأنواع وإلغاء الكل بيفضّي', (tester) async {
      await tester.pumpWidget(harness());
      await tester.pumpAndSettle();
      await tester.tap(find.text('تحديد كل الأسعار'));
      await tester.pumpAndSettle();
      expect(selected, kDefaultPriceTypes.map((t) => t.key).toList());
      await tester.tap(find.text('إلغاء كل الأسعار'));
      await tester.pumpAndSettle();
      expect(selected, isEmpty);
    });

    testWidgets('أزرار الكل بتختفي لما المستخدم مش قادر يعدّل', (tester) async {
      await tester.pumpWidget(harness(enabled: false));
      await tester.pumpAndSettle();
      expect(find.text('تحديد كل الأسعار'), findsNothing);
      expect(find.text('إلغاء كل الأسعار'), findsNothing);
    });

    testWidgets('مقفول لما المستخدم مش قادر يعدّل', (tester) async {
      await tester.pumpWidget(harness(enabled: false));
      await tester.pumpAndSettle();
      await tester.tap(find.text('عرض خاص'));
      await tester.pumpAndSettle();
      expect(selected, ['selling_price']);
    });
  });

  group('JSON خام من السيرفر (زي اللي بيوصل في release)', () {
    // jsonDecode بيرجّع List<dynamic> جوه Map<String, dynamic> — مش
    // List<String>. أي cast مباشر بيرمي في الـrelease بأسماء مبهمة.
    final raw = jsonDecode('''
      {"email":"t@e.invalid","uid":"u","profile_version":"v1",
       "company_policy_active":false,"permissions":{},
       "price_display":{"sales":["selling_price"],"purchases":[],
                        "coding":["offer_price",5,null],"stock":"x"}}
    ''') as Map<String, dynamic>;

    test('اللقطة بتقرا JSON خام من غير ما تقع', () {
      final editor = PermissionEditorSnapshot.fromJson(raw);
      expect(editor.priceDisplay['sales'], ['selling_price']);
      expect(editor.priceDisplay['purchases'], isEmpty);
      expect(editor.priceDisplay['coding'], ['offer_price']);
      expect(editor.priceDisplay.containsKey('stock'), isFalse);
    });

    test('نسخة المسودة للشاشة بتتبني من JSON خام كـList<String>', () {
      final editor = PermissionEditorSnapshot.fromJson(raw);
      final draft = editor.priceDisplayDraft;
      expect(draft, isA<Map<String, List<String>>>());
      // نفس اللي الشاشة بتعمله عند الحفظ/النسخ
      final copy = Map<String, List<String>>.from(draft);
      expect(copy['sales'], ['selling_price']);
      expect(copy['purchases'], isEmpty);
      expect(copy.containsKey('stock'), isFalse);
    });

    test('الخدمة بتنضّف JSON خام لنفس الشكل', () {
      final out = PermissionsService.normalizePriceDisplay(
          raw['price_display']);
      expect(out['sales'], ['selling_price']);
      expect(out['coding'], ['offer_price']);
      expect(out.containsKey('stock'), isFalse);
      // والقيم كلها List<String> مش dynamic
      for (final value in out.values) {
        expect(value, isA<List<String>>());
      }
    });
  });

  test('كل قسم صلاحيات ليه أسعار معروضة معرّف في الخريطة', () {
    // الأقسام السبعة اللي ليها سعر — والباقي مالهاش
    expect(kPermissionSectionToDisplay.values.toSet(), {
      'sales', 'returns', 'purchases', 'inventory', 'coding', 'stock',
      'reports',
    });
    for (final key in kPermissionSectionToDisplay.values) {
      expect(kDefaultPriceDisplay.containsKey(key), isTrue, reason: key);
    }
  });
}
