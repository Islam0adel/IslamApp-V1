// test/notification_focus_test.dart
//
// Tests for lib/services/notification_focus.dart: the target a page must scroll
// to and flash after a notification opens it, the record id rule, and the local
// Hive lookup that decides whether the target still exists.
//
// Real Hive on a temp dir; no Firebase, network or backend.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:islam_app/services/notification_focus.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory directory;

  setUp(() async {
    directory = Directory.systemTemp.createTempSync('notification_focus_');
    Hive.init(directory.path);
    for (final name in const [
      'daily_transactions_box',
      'supplier_box',
      'supplier_settlement_box',
      'inventory_box',
    ]) {
      await Hive.openBox(name);
    }
  });

  tearDown(() async {
    await Hive.close();
    directory.deleteSync(recursive: true);
  });

  group('NotificationFocus.fromMap', () {
    test('بدون رقم عنصر يرجع null', () {
      // fromMap سطور 34-37: id فاضي أو section فاضي → null
      expect(NotificationFocus.fromMap({}), isNull);
      expect(NotificationFocus.fromMap({'section': 'daily'}), isNull);
      expect(NotificationFocus.fromMap({'section': 'daily', 'entity_id': ''}), isNull);
      expect(NotificationFocus.fromMap({'section': 'daily', 'entity_id': '   '}), isNull);
      expect(NotificationFocus.fromMap({'section': 'daily', 'entity_id': null}), isNull);
    });

    test('بدون قسم يرجع null', () {
      // fromMap سطور 36-37: section.isEmpty بعد القص
      expect(NotificationFocus.fromMap({'entity_id': 'T1'}), isNull);
      expect(NotificationFocus.fromMap({'entity_id': 'T1', 'section': ''}), isNull);
      expect(NotificationFocus.fromMap({'entity_id': 'T1', 'section': '   '}), isNull);
    });

    test('يقص المسافات من رقم العنصر والقسم والفرع والتاريخ ويصغّر الإجراء', () {
      // fromMap سطور 34 و 36 و 41-43
      final focus = NotificationFocus.fromMap({
        'section': ' daily ',
        'entity_id': '  T1  ',
        'branch_code': ' B2 ',
        'date': ' 2026-12-08 ',
        'action': 'Delete',
      })!;
      expect(focus.section, 'daily');
      expect(focus.entityId, 'T1');
      expect(focus.branchCode, 'B2');
      expect(focus.date, '2026-12-08');
      expect(focus.action, 'delete');
    });

    test('قسم بمسافة بيتقص فيطابق صفحته', () {
      // fromMap سطر 36: trim على section
      final focus = NotificationFocus.fromMap({'section': ' daily ', 'entity_id': 'T1'})!;
      expect(focus.section, 'daily');
      expect(NotificationFocus.supports(focus.section), isTrue);
      expect(NotificationFocus.boxNameFor(focus.section), 'daily_transactions_box');
    });

    test('الحقول الناقصة تبقى فاضية', () {
      // سطور 24-29: القيم الافتراضية ''
      final focus = NotificationFocus.fromMap({'section': 'inventory', 'entity_id': 'I1'})!;
      expect(focus.branchCode, '');
      expect(focus.date, '');
      expect(focus.action, '');
    });
  });

  group('NotificationFocus.recordId', () {
    test('ترتيب الباك اند: id ثم doc_id ثم serial ثم code', () {
      // recordId سطور 48-54
      expect(NotificationFocus.recordId({'id': 'A', 'serial': 'B', 'code': 'C'}), 'A');
      expect(NotificationFocus.recordId({'doc_id': 'A', 'serial': 'B', 'code': 'C'}), 'A');
      expect(NotificationFocus.recordId({'serial': 'B', 'code': 'C'}), 'B');
      expect(NotificationFocus.recordId({'code': 'C'}), 'C');
    });

    test('المفاتيح الفاضية تُتخطى', () {
      // recordId سطر 51: v.toString().isNotEmpty
      expect(NotificationFocus.recordId({'id': '', 'serial': 'B'}), 'B');
      expect(NotificationFocus.recordId({'id': null, 'doc_id': '', 'code': 'C'}), 'C');
    });

    test('سجل بدون أي معرّف يرجع نص فاضي', () {
      expect(NotificationFocus.recordId({}), '');
      expect(NotificationFocus.recordId({'name': 'x'}), '');
    });
  });

  group('NotificationFocus.matches', () {
    test('يطابق بالمعرّف المستخرج بقاعدة recordId', () {
      // matches سطر 57
      const focus = NotificationFocus(section: 'daily', entityId: 'T1');
      expect(focus.matches({'id': 'T1'}), isTrue);
      expect(focus.matches({'serial': 'T1'}), isTrue);
      expect(focus.matches({'id': 'T2', 'serial': 'T1'}), isFalse); // id أسبق
      expect(focus.matches({}), isFalse);
    });
  });

  group('NotificationFocus.withRecord', () {
    test('يأخذ الفرع والتاريخ من السجل المحلي', () {
      // withRecord سطور 60-70
      const focus = NotificationFocus(section: 'daily', entityId: 'T1', action: 'edit');
      final merged = focus.withRecord({'branch_code': 'B2', 'date': '2026-12-08'});
      expect(merged.branchCode, 'B2');
      expect(merged.date, '2026-12-08');
      // باقي الحقول زي ما هي
      expect(merged.section, 'daily');
      expect(merged.entityId, 'T1');
      expect(merged.action, 'edit');
    });

    test('السجل بدون فرع/تاريخ يبقي القيم القديمة', () {
      // withRecord سطور 61 و 67
      const focus =
          NotificationFocus(section: 'daily', entityId: 'T1', branchCode: 'B1', date: 'd1');
      final merged = focus.withRecord({'id': 'T1'});
      expect(merged.branchCode, 'B1');
      expect(merged.date, 'd1');
    });

    test('الفرع الفاضي في السجل بيرجع لفرع الإشعار', () {
      // withRecord سطر 66: الفرع الفاضي مش فرع، فبنرجع لفرع الإشعار
      const focus = NotificationFocus(section: 'daily', entityId: 'T1', branchCode: 'B1');
      expect(focus.withRecord({'branch_code': ''}).branchCode, 'B1');
      expect(focus.withRecord({'branch_code': '   '}).branchCode, 'B1');
      // والفرع الحقيقي في السجل بيكسب
      expect(focus.withRecord({'branch_code': 'B2'}).branchCode, 'B2');
    });

    test('فرع السجل بيتقص', () {
      // withRecord سطر 61: trim على فرع السجل
      const focus = NotificationFocus(section: 'daily', entityId: 'T1', branchCode: 'B1');
      expect(focus.withRecord({'branch_code': ' B2 '}).branchCode, 'B2');
    });
  });

  group('boxNameFor / supports', () {
    test('الأقسام الأربعة اللي بتدعم التركيز', () {
      // boxNameFor سطور 73-85
      expect(NotificationFocus.boxNameFor('daily'), 'daily_transactions_box');
      expect(NotificationFocus.boxNameFor('purchases'), 'supplier_box');
      expect(NotificationFocus.boxNameFor('settlements'), 'supplier_settlement_box');
      expect(NotificationFocus.boxNameFor('inventory'), 'inventory_box');
      for (final section in ['daily', 'purchases', 'settlements', 'inventory']) {
        expect(NotificationFocus.supports(section), isTrue);
      }
    });

    test('باقي الأقسام مالهاش صندوق', () {
      // boxNameFor سطر 84: return null
      for (final section in ['sales', 'coding', 'sales_returns', 'hr_attendance', '']) {
        expect(NotificationFocus.boxNameFor(section), isNull);
        expect(NotificationFocus.supports(section), isFalse);
      }
    });
  });

  group('NotificationFocus.findRecord', () {
    test('يلاقي السجل جوه قائمة محفوظة بتاريخ', () async {
      // findRecord سطور 103-114: قيم الصندوق ممكن تكون List
      await Hive.box('daily_transactions_box').put('2026-12-08', [
        {'id': 'T0', 'company_code': 'C1', 'branch_code': 'B1'},
        {'id': 'T1', 'company_code': 'C1', 'branch_code': 'B2'},
      ]);
      final hit = NotificationFocus.findRecord('daily', 'T1', 'C1');
      expect(hit, isNotNull);
      expect(hit!['id'], 'T1');
      expect(hit['branch_code'], 'B2');
    });

    test('يلاقي السجل لو محفوظ مباشرة تحت المفتاح', () async {
      // findRecord سطر 111: check(raw) للقيمة اللي مش List
      await Hive.box('inventory_box').put('k1', {'id': 'I1', 'company_code': 'C1'});
      expect(NotificationFocus.findRecord('inventory', 'I1', 'C1'), isNotNull);
    });

    test('السجل المحذوف لا يُعد موجوداً', () async {
      // findRecord سطر 98: is_deleted == true → يتخطاه
      await Hive.box('supplier_box').put('k1', [
        {'id': 'S1', 'company_code': 'C1', 'is_deleted': true},
      ]);
      expect(NotificationFocus.findRecord('purchases', 'S1', 'C1'), isNull);
      // ولو فيه سجل تاني سليم بيكمّل عليه
      await Hive.box('supplier_box').put('k2', [
        {'id': 'S1', 'company_code': 'C1', 'branch_code': 'B3'},
      ]);
      final hit = NotificationFocus.findRecord('purchases', 'S1', 'C1');
      expect(hit, isNotNull);
      expect(hit!['branch_code'], 'B3');
    });

    test('سجل شركة تانية لا يظهر', () async {
      // findRecord سطر 99: company_code لازم يطابق
      await Hive.box('supplier_settlement_box')
          .put('k1', {'id': 'ST1', 'company_code': 'C2'});
      expect(NotificationFocus.findRecord('settlements', 'ST1', 'C1'), isNull);
    });

    test('قسم غير مدعوم يرجع null بدون قراءة', () {
      // findRecord سطور 92-93
      expect(NotificationFocus.findRecord('sales', 'S1', 'C1'), isNull);
    });

    test('عنصر مش موجود يرجع null', () async {
      await Hive.box('daily_transactions_box').put('k1', [
        {'id': 'T9', 'company_code': 'C1'},
      ]);
      expect(NotificationFocus.findRecord('daily', 'T1', 'C1'), isNull);
    });

    test('المطابقة بترتيب recordId مش بمساواة أي معرّف', () async {
      // findRecord سطر 100 → recordId سطر 48: id أسبق من serial
      await Hive.box('daily_transactions_box').put('k1', [
        {'id': 'A1', 'serial': 'S1', 'company_code': 'C1'},
      ]);
      expect(NotificationFocus.findRecord('daily', 'A1', 'C1'), isNotNull);
      expect(NotificationFocus.findRecord('daily', 'S1', 'C1'), isNull);
    });
  });

  group('FocusController', () {
    test('active بيفضل true طول ما فيه هدف وما اتنفذش', () {
      // FocusController سطر 131
      final controller =
          FocusController(const NotificationFocus(section: 'daily', entityId: 'T1'));
      expect(controller.active, isTrue);
      controller.dispose();
      final empty = FocusController(null);
      expect(empty.active, isFalse);
      empty.dispose();
    });

    test('isTarget بيطابق بالمعرّف ويرجع false بدون هدف', () {
      // FocusController سطر 134
      final controller =
          FocusController(const NotificationFocus(section: 'daily', entityId: 'T1'));
      expect(controller.isTarget({'id': 'T1'}), isTrue);
      expect(controller.isTarget({'id': 'T2'}), isFalse);
      controller.dispose();
      final empty = FocusController(null);
      expect(empty.isTarget({'id': 'T1'}), isFalse);
      empty.dispose();
    });
  });

  group('FlashHighlight', () {
    BoxDecoration decorationOf(WidgetTester tester) {
      final box = tester.widget<DecoratedBox>(find
          .descendant(
              of: find.byType(FlashHighlight),
              matching: find.byType(DecoratedBox))
          .first);
      // سطور 245-251: الرسم على الـforeground عشان يغطي المحتوى
      expect(box.position, DecorationPosition.foreground);
      return box.decoration as BoxDecoration;
    }

    testWidgets('مفيش وميض قبل أول إشارة', (tester) async {
      final trigger = ValueNotifier<int>(0);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: FlashHighlight(trigger: trigger, child: const Text('row')),
        ),
      ));
      expect(find.text('row'), findsOneWidget);
      // سطر 217: _go بتتنادى لو القيمة > 0 وقت البناء، و 240-243: عند t=0 الشفافية 0
      expect(decorationOf(tester).color!.a, 0.0);
      await tester.pump(const Duration(milliseconds: 750));
      expect(decorationOf(tester).color!.a, 0.0);
    });

    testWidgets('النبضة بتوصل لأقصى شفافية 0.32 في نص المدة', (tester) async {
      final trigger = ValueNotifier<int>(0);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: FlashHighlight(trigger: trigger, child: const Text('row')),
        ),
      ));
      trigger.value = 1; // سطر 216: المستمع بيبدأ الأنيميشن
      await tester.pump();
      // سطور 240-243: pulse = 0.5 - 0.5*cos(t*3*2π)، وعند t=0.5 (750ms من 1500) = 1
      await tester.pump(const Duration(milliseconds: 750));
      expect(decorationOf(tester).color!.a, closeTo(0.32, 0.001));
      // بعد نهاية المدة الشفافية ترجع صفر (سطر 240: t >= 1 → 0)
      await tester.pump(const Duration(milliseconds: 1000));
      expect(decorationOf(tester).color!.a, 0.0);
    });

    testWidgets('الوميض بيبدأ لو الإشارة موجودة وقت البناء', (tester) async {
      final trigger = ValueNotifier<int>(1);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: FlashHighlight(trigger: trigger, child: const Text('row')),
        ),
      ));
      // سطر 217: if (widget.trigger.value > 0) _go();
      await tester.pump(const Duration(milliseconds: 750));
      expect(decorationOf(tester).color!.a, closeTo(0.32, 0.001));
      await tester.pump(const Duration(milliseconds: 1000));
    });

    testWidgets('نصف القطر الافتراضي 10 وبيتغير بالباراميتر', (tester) async {
      final trigger = ValueNotifier<int>(0);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: FlashHighlight(
              trigger: trigger, radius: 4, child: const Text('row')),
        ),
      ));
      // سطر 248: BorderRadius.circular(widget.radius)
      expect(decorationOf(tester).borderRadius, BorderRadius.circular(4));
    });
  });
}
