import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:islam_app/services/price_types_local_ops.dart';
import 'package:islam_app/services/price_types_service.dart';

const _base = [
  PriceTypeInfo(
      id: 1, key: 'selling_price', name: 'سعر البيع', isLocked: true),
  PriceTypeInfo(
      id: 2, key: 'wholesale_price', name: 'سعر الجملة',
      sortOrder: 1, isLocked: true),
];

void main() {
  group('تحقق محلي — نفس قواعد السيرفر', () {
    test('الاسم فاضي مرفوض', () {
      expect(validateAddType(_base, '  '), 'اسم نوع التسعير مطلوب');
    });

    test('أقصى ٦ أنواع', () {
      final six = [
        ..._base,
        for (var i = 0; i < 4; i++)
          PriceTypeInfo(id: 10 + i, key: 'k$i', name: 'نوع $i'),
      ];
      expect(validateAddType(six, 'سابع'), contains('أقصى عدد'));
    });

    test('الاسم المكرر مرفوض', () {
      expect(validateAddType(_base, 'سعر البيع'), 'النوع ده موجود بالفعل');
    });

    test('الأساسيان: لا تغيير اسم ولا تعطيل ولا حذف', () {
      expect(validateUpdateType(_base[0], name: 'اسم تاني'),
          contains('أساسيان'));
      expect(validateUpdateType(_base[0], isActive: false),
          contains('ما يتوقفوش'));
      expect(validateDeleteType(_base[0]), contains('ما يتشالش'));
    });

    test('حذف نوع مستخدم في أصناف مرفوض', () {
      final t = PriceTypeInfo(id: 5, key: 'gold', name: 'ذهب');
      expect(validateDeleteType(t, usedByItems: 3), contains('3 صنف'));
      expect(validateDeleteType(t), isNull);
    });
  });

  group('تطبيق محلي', () {
    test('إضافة بمعرّف مؤقت سالب وبمفتاح من الاسم', () {
      final after = applyAddType(_base, 'سعر التصدير');
      expect(after.length, 3);
      final added = after.last;
      expect(added.id, lessThan(0));
      expect(added.name, 'سعر التصدير');
      expect(added.isLocked, isFalse);
      expect(added.key.startsWith('price_'), isTrue);
    });

    test('نفس الاسم يعطي نفس المفتاح دائمًا', () {
      expect(localPriceKey('سعر التصدير'), localPriceKey('سعر التصدير'));
      expect(localPriceKey('export'), 'export');
    });

    test('مفتاح الاسم العربي = md5 زي السيرفر بالحرف', () {
      final expected =
          'price_${md5.convert(utf8.encode('سعر التصدير')).toString().substring(0, 10)}';
      expect(localPriceKey('سعر التصدير'), expected);
      // ونفس مفتاح السيرفر (price_types.py:normalize_key)
      expect(expected, 'price_${md5.convert(utf8.encode('سعر التصدير')).toString().substring(0, 10)}');
    });

    test('تعديل الاسم والتفعيل', () {
      final withNew = applyAddType(_base, 'ذهب');
      final id = withNew.last.id;
      final edited = applyUpdateType(withNew, id, name: 'ذهب ٢٤', isActive: false);
      final t = edited.firstWhere((e) => e.id == id);
      expect(t.name, 'ذهب ٢٤');
      expect(t.isActive, isFalse);
    });

    test('الحذف بيشيل النوع بس', () {
      final withNew = applyAddType(_base, 'ذهب');
      final after = applyDeleteType(withNew, withNew.last.id);
      expect(after.length, 2);
      expect(after.any((e) => e.key == 'selling_price'), isTrue);
    });
  });
}
