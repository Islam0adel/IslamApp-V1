import 'package:flutter_test/flutter_test.dart';
import 'package:islam_app/services/item_price.dart';

void main() {
  group('mergedItemPrices — نفس مصدر العرض والحفظ', () {
    test('prices هي الأولى', () {
      final out = mergedItemPrices(
        prices: {'offer_price': 12.5, 'half_wholesale_price': 6.0},
        halfWholesale: 5.0,
        offer: 11.0,
      );
      expect(out['offer_price'], 12.5);
      expect(out['half_wholesale_price'], 6.0);
    });

    test('العمود القديم يُقرأ لما النوع مش في prices', () {
      final out = mergedItemPrices(
        prices: {'export_price': 30.0},
        halfWholesale: 5.0,
        offer: 11.0,
      );
      expect(out['export_price'], 30.0);
      expect(out['half_wholesale_price'], 5.0);
      expect(out['offer_price'], 11.0);
    });

    test('مفيش قيمة في الاتنين = النوع مش موجود (حقل فاضي)', () {
      final out = mergedItemPrices(prices: const {});
      expect(out.containsKey('offer_price'), isFalse);
      expect(out.containsKey('half_wholesale_price'), isFalse);
    });

    test('قيمة نصية من الكاش بتتحوّل رقم', () {
      final out = mergedItemPrices(prices: {'offer_price': '9.75'});
      expect(out['offer_price'], 9.75);
    });
  });
}
