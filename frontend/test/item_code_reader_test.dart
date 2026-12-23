// اختبار قراءة الكود الداخلي (ملصق الوزن) والدولي
import 'package:flutter_test/flutter_test.dart';

import 'package:islam_app/services/item_code_reader.dart';
import 'package:islam_app/services/page_defaults_service.dart';

void main() {
  const code = CodeDefaults(); // 2001 + 5 + 5 + 1 = 15، 3 خانات عشرية

  group('ItemCodeReader', () {
    test('ملصق داخلي: كود الصنف والوزن', () {
      final parsed = const ItemCodeReader(code).parse('200100001100000');
      expect(parsed.isInternalLabel, true);
      expect(parsed.itemCode, '200100001');
      expect(parsed.quantity, 10.0);
    });

    test('وزن جرامات', () {
      final parsed = const ItemCodeReader(code).parse('200100001000100');
      expect(parsed.itemCode, '200100001');
      expect(parsed.quantity, 0.01);
    });

    test('وزن صفر يبقى الكمية 1', () {
      final parsed = const ItemCodeReader(code).parse('200100001000000');
      expect(parsed.isInternalLabel, true);
      expect(parsed.quantity, 1.0);
    });

    test('كود صنف 7 أرقام: الصنف اتحدد والوزن لسه', () {
      final parsed = const ItemCodeReader(code).parse('200100001');
      expect(parsed.itemCode, '200100001');
      expect(parsed.isInternalLabel, true);
      expect(parsed.hasWeight, false);
      expect(parsed.quantity, 1.0);
    });

    test('الرقم المحجوز في الآخر اختياري', () {
      final withReserved = const ItemCodeReader(code).parse('200100001100000');
      final withoutReserved = const ItemCodeReader(code).parse('20010000110000');
      expect(withReserved.quantity, 10.0);
      expect(withoutReserved.quantity, 10.0);
      expect(withoutReserved.hasWeight, true);
      expect(withoutReserved.itemCode, '200100001');
    });

    test('كتابة تدريجية: الصنف يظهر قبل الوزن', () {
      final parsed = const ItemCodeReader(code).parse('2001000');
      expect(parsed.itemCode, '2001000');
      expect(parsed.hasWeight, false);
    });

    test('باركود دولي بيتقري قطعة', () {
      final parsed = const ItemCodeReader(code).parse('6221031001234');
      expect(parsed.isInternalLabel, false);
      expect(parsed.itemCode, '6221031001234');
      expect(parsed.quantity, 1.0);
    });

    test('كود بنفس الطول وبادئة تانية مش داخلي', () {
      final parsed = const ItemCodeReader(code).parse('300100001100000');
      expect(parsed.isInternalLabel, false);
    });

    test('نص مش أرقام بيرجع زي ما هو', () {
      final parsed = const ItemCodeReader(code).parse('ABC-12');
      expect(parsed.itemCode, 'ABC-12');
      expect(parsed.quantity, 1.0);
    });

    test('خانات عشرية 2 مع بادئة رقمين', () {
      const small = CodeDefaults(prefix: '20', decimals: 2);
      final parsed = const ItemCodeReader(small).parse('2000001012500');
      expect(parsed.itemCode, '2000001');
      expect(parsed.quantity, 12.5);
    });
  });

  group('resolveItemCode', () {
    final products = <Map<String, dynamic>>[
      {'code': '200100001', 'name': 'صنف أ'},
      {'code': '555', 'name': 'صنف ب', 'barcode': '6221031001234'},
    ];
    Map<String, dynamic>? lookup(String value) => products
        .where((p) => p['code'] == value || p['barcode'] == value)
        .firstOrNull;

    test('ملصق وزن بيطابق جزء الصنف وياخد الكمية', () {
      final r = resolveItemCode<Map<String, dynamic>>(
          '200100001100000', code, lookup);
      expect(r.item?['code'], '200100001');
      expect(r.quantity, 10.0);
      expect(r.fromLabel, true);
    });

    test('باركود مسجّل بيمشي زي ما هو', () {
      final r = resolveItemCode<Map<String, dynamic>>(
          '6221031001234', code, lookup);
      expect(r.item?['code'], '555');
      expect(r.quantity, 1.0);
      expect(r.fromLabel, false);
    });

    test('كود غير معروف بيرجع فاضي', () {
      final r = resolveItemCode<Map<String, dynamic>>(
          '200100009100000', code, lookup);
      expect(r.item, isNull);
    });

    test('الصنف موجود بكوده الكامل والملصق مش في التكويد', () {
      final r = resolveItemCode<Map<String, dynamic>>(
          '555', code, lookup);
      expect(r.item?['code'], '555');
      expect(r.quantity, 1.0);
    });
  });
}
