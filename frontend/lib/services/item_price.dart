// frontend/lib/services/item_price.dart
import 'page_defaults_service.dart';
import 'permissions_service.dart';

/// سعر من أسعار الصنف الأربعة: مفتاح الحقل في الكتالوج والاسم العربي.
class ItemPrice {
  final String field;
  final String label;

  const ItemPrice(this.field, this.label);
}

/// الأسعار الأربعة بترتيب العرض.
const List<ItemPrice> itemPrices = [
  ItemPrice('selling_price', 'سعر البيع'),
  ItemPrice('wholesale_price', 'سعر الجملة'),
  ItemPrice('half_wholesale_price', 'نص الجملة'),
  ItemPrice('offer_price', 'عرض خاص'),
];

/// نفس أسماء الحقول بصيغة camel للكتالوجات القديمة.
const Map<String, String> _camelKeys = {
  'selling_price': 'sellingPrice',
  'wholesale_price': 'wholesalePrice',
  'half_wholesale_price': 'halfWholesalePrice',
  'offer_price': 'offerPrice',
};

/// الأسعار اللي تظهر في قائمة اختيار السعر لصفحة معيّنة: سعر البيع دائمًا،
/// والباقي بمفاتيح عرض القسم نفسه (المبيعات / المشتريات / الجرد / التكويد).
/// قرار التعديل (تعديل الأسعار) بيطبّقه الخادم عند الحفظ.
List<ItemPrice> allowedItemPricesFor(String section) {
  final visible = PermissionsService().visiblePricesFor(section);
  return itemPrices.where((price) => visible.contains(price.field)).toList();
}

/// الافتراضي التاريخي: قائمة المبيعات (البيع والمرتجع).
List<ItemPrice> allowedItemPrices() => allowedItemPricesFor('sales');

/// حقل سعر من صف كتالوج **بقسمه**: الحمولة الجديدة فيها خريطة `prices`
/// مقسمة بالقسم، فالصفحة تقرأ قسمها بس. لو الخريطة موجودة والقسم مش
/// فيها، النتيجة null — مفيش سقوط للحقل المسطّح (ده بيخص الأجهزة القديمة
/// اللي بتقرأ الحقول المسطّحة بنفسها).
dynamic catalogPriceField(
  Map<String, dynamic> row,
  String field,
  String section,
) {
  final prices = row['prices'];
  if (prices is Map) {
    final bucket = prices[section];
    if (bucket is! Map) return null;
    return bucket[field];
  }
  return row[field] ?? row[_camelKeys[field] ?? ''];
}

/// سعر الصنف للحقل المطلوب، أو null لو غير محدد أو مش مسموح للمستخدم.
/// [section] = قسم الصفحة اللي بتقرأ السعر (sales/purchases/inventory/coding).
double? itemPriceOf(
  Map<String, dynamic> product,
  ItemPrice price, {
  String? section,
}) {
  final raw = section == null
      ? (product[price.field] ?? product[_camelKeys[price.field] ?? ''])
      : catalogPriceField(product, price.field, section);
  if (raw == null) return null;
  if (raw is num) return raw.toDouble();
  return double.tryParse(raw.toString());
}

/// السعر المختار والمحفوظ لصفحة إدخال، أو null لو مفيش اختيار محفوظ.
///
/// الصفحات بتستخدمه كـ"اختيار صريح من المستخدم" وتسقط للسلوك القديم
/// لما يكون null، فمفيش أي تغيير في الحساب قبل ما هو يختار بنفسه.
double? savedPagePrice(
  String companyCode,
  String pageKey,
  Map<String, dynamic> product,
) {
  final saved = PageDefaultsService().valueOf(companyCode, pageKey, 'price');
  if (saved == null) return null;
  // كل صفحة بمفاتيح قسمها
  final section = switch (pageKey) {
    'purchases' => 'purchases',
    'inventory' => 'inventory',
    'coding' => 'coding',
    _ => 'sales',
  };
  for (final price in allowedItemPricesFor(section)) {
    if (price.field != saved) continue;
    return itemPriceOf(product, price, section: section);
  }
  return null;
}
