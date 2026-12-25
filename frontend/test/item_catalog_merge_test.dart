// test/item_catalog_merge_test.dart
// التحديث اللحظي لكتالوج الأصناف: الصنف اللي اتغير بس، بدون إعادة تحميل.

import 'package:flutter_test/flutter_test.dart';

import 'package:islam_app/services/item_catalog_merge.dart';


void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('مفاتيح الكتالوج', () {
    test('مفتاح الأصناف بس، وأي مفتاح تاني مرفوض', () {
      expect(isItemsCatalogKey('C1_items', 'C1'), isTrue);
      expect(isItemsCatalogKey('C1_items_old', 'C1'), isFalse);
      expect(isItemsCatalogKey('C1_branches', 'C1'), isFalse);
      expect(isItemsCatalogKey('C1_balances_all', 'C1'), isFalse);
      expect(isItemsCatalogKey('C1_7', 'C1'), isFalse);
      expect(isItemsCatalogKey(null, 'C1'), isFalse);
      expect(isItemsCatalogKey('C2_items', 'C1'), isFalse);
    });
  });

  group('دمج الكتالوج في قايمة الاقتراحات', () {
    List<Map<String, String>> base() => [
          {'code': '1', 'name': 'صنف 1', 'wholesale_price': '10'},
          {'code': '2', 'name': 'صنف 2', 'wholesale_price': '20'},
        ];

    test('صف اتضاف: يتضاف لوحده والباقي زي ما هو', () {
      final current = base();
      final unchanged = current[0];
      final incoming = [
        ...base(),
        {'code': '3', 'name': 'صنف 3', 'wholesale_price': '30'},
      ];
      expect(itemLookupChanged(current, incoming), isTrue);
      mergeItemLookup(current, incoming);
      expect(current.length, 3);
      expect(current.last['code'], '3');
      // الصفوف التانية ما اتبدلتش (نفس الكائن)
      expect(identical(current[0], unchanged), isTrue);
    });

    test('صف اتعدل: بيتستبدل هو بس', () {
      final current = base();
      final unchanged = current[1];
      final incoming = [
        {'code': '1', 'name': 'صنف 1 معدّل', 'wholesale_price': '11'},
        base()[1],
      ];
      mergeItemLookup(current, incoming);
      expect(current.first['name'], 'صنف 1 معدّل');
      expect(current.first['wholesale_price'], '11');
      expect(identical(current[1], unchanged), isTrue);
    });

    test('صف اتمسح: بيتشال من القايمة', () {
      final current = base();
      final incoming = [base()[0]];
      mergeItemLookup(current, incoming);
      expect(current.length, 1);
      expect(current.single['code'], '1');
    });

    test('نفس القيم: مفيش تغيير مطلوب', () {
      final current = base();
      expect(itemLookupChanged(current, base()), isFalse);
    });

    test('قايمة فاضية أو قيمة غلط ما تكسرش', () {
      expect(itemLookupFromCatalog(null,
              withSellingPrice: false, price: (item, field) => '0')
          .isEmpty, isTrue);
      expect(itemLookupFromCatalog(['x', 5],
              withSellingPrice: false, price: (item, field) => '0')
          .isEmpty, isTrue);
    });
  });
}
