// frontend/lib/services/item_price.dart
import 'page_defaults_service.dart';
import 'permissions_service.dart';
import 'price_types_service.dart';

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

/// الأسعار اللي تظهر في قائمة اختيار السعر لصفحة معيّنة.
///
/// المصدر بقى تكويد التسعير: أنواع الشركة الفعّالة، والمعروض منها في الصفحة
/// حسب إعداد «السعر المعروض» (`price_types_service`)، متقاطعًا مع مفاتيح
/// الرؤية في القسم. لو الشركة لسه ما اترحّلتش، الأنواع الافتراضية الأربعة
/// والإعداد الافتراضي بيشتغلوا زي الأول.
List<ItemPrice> allowedItemPricesFor(String section, {String? companyCode}) {
  final visible = PermissionsService().visiblePricesFor(section);
  final company = companyCode ?? '';
  final types = company.isEmpty
      ? kDefaultPriceTypes
      : PriceTypesService.instance.types(company);
  final display = company.isEmpty
      ? (kDefaultPriceDisplay[section] ?? const <String>[])
      : PriceTypesService.instance.displayKeys(company, section);

  final options = <ItemPrice>[];
  for (final type in types) {
    if (!display.contains(type.key)) continue;
    // سعر البيع متاح دائمًا (زي PUBLIC_PRICES)، والباقي بمفتاح رؤية القسم
    if (type.key != 'selling_price' && !visible.contains(type.key)) continue;
    options.add(ItemPrice(type.key, type.name));
  }
  // ضمان وجود خيار واحد على الأقل: سعر البيع
  if (options.isEmpty) options.add(const ItemPrice('selling_price', 'سعر البيع'));
  return options;
}

/// هل يظهر عمود/سطر هذا السعر في صفحة معيّنة؟
///
/// شرطان مع بعض: مفتاح الرؤية القديم في القسم (ما يتنازلش عنه أبدًا)،
/// وإعداد «السعر المعروض» للصفحة. الإعداد بيقلّل العرض بس — عمره ما
/// بيزوّد صلاحية حد.
bool priceColumnVisible(String section, String key, {String? companyCode}) {
  final company = companyCode ?? '';
  final display = company.isEmpty
      ? (kDefaultPriceDisplay[section] ?? const <String>[])
      : PriceTypesService.instance.displayKeys(company, section);
  if (!display.contains(key)) return false;
  // سعر البيع متاح دائمًا في صفحاته (زي PUBLIC_PRICES في الباك إند)
  if (key == 'selling_price') return true;
  return PermissionsService().visiblePricesFor(section).contains(key);
}

/// دمج أسعار الصنف عند التحميل: `prices` أولًا، ولو النوع مش موجود
/// نرجع للعمود القديم (نص الجملة / عرض خاص). الفاضي = النوع مش محدد.
Map<String, double> mergedItemPrices({
  Map<String, dynamic>? prices,
  double? halfWholesale,
  double? offer,
}) {
  final out = <String, double>{};
  final raw = prices ?? const <String, dynamic>{};
  for (final entry in raw.entries) {
    final value = entry.value;
    final parsed = value is num ? value.toDouble() : double.tryParse('$value');
    if (parsed != null) out[entry.key] = parsed;
  }
  if (halfWholesale != null) {
    out.putIfAbsent('half_wholesale_price', () => halfWholesale);
  }
  if (offer != null) {
    out.putIfAbsent('offer_price', () => offer);
  }
  return out;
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
