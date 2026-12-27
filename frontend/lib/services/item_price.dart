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

/// قسم العرض ← قسم مفاتيح الرؤية في الصلاحيات.
///
/// القاعدة (قرار إسلام): الظاهر = الصلاحية ∩ مفتاح العرض، ومفتاح العرض
/// هو الحاكم الأخير. الأقسام اللي مالهاش مفاتيح أسعار في الكتالوج بتاخد
/// مفاتيح قسمها الأصلي زي ما كانت (مفيش فقدان رؤية لأي حد):
///   * «المرتجعات» مالهاش مفاتيح أسعار في الكتالوج → مفاتيحها من المبيعات،
///     لكن **عرضها** من صف «المرتجعات» نفسه (وده اللي بقى له أثر).
///   * «رصيد المخزون» صفحة مستقلة: عرضها من صفها، ومفاتيحها زي ما كانت.
const Map<String, String> _permissionSectionFor = {
  'returns': 'sales',
  'stock': 'inventory',
};

/// مفاتيح الصلاحية اللي تحكم أسعار قسم العرض ده.
String permissionSectionFor(String section) =>
    _permissionSectionFor[section] ?? section;

/// الأسعار الفعّالة في قسم — **القاعدة الوحيدة** اللي كل حاجة بتشتق منها.
///
/// قرار إسلام (٢٦ ديسمبر):
///  * مفتاح العرض للقسم فاضي (أو مش محدد) → سعر البيع فقط.
///  * مفتاح العرض فيه أسعار → سعر البيع يظهر **لو داخل المفتاح** (مالوش
///    مفتاح صلاحية)، والباقي بشرط الصلاحية (والأنواع الإضافية اللي مالهاش
///    مفتاح رؤية بتتبع سعر الجملة).
///  * لو الناتج فاضي (المفتاح فيه سعر والصلاحية مقفولة) → سعر البيع
///    كشبكة أمان عشان الصفحة ما تبقاش بلا سعر.
List<String> effectivePriceKeysFor(String section, {String? companyCode}) {
  final company = companyCode ?? '';
  final display = company.isEmpty
      ? (kDefaultPriceDisplay[section] ?? const <String>[])
      : PriceTypesService.instance.displayKeys(company, section);
  if (display.isEmpty) return const ['selling_price'];
  final permissions = PermissionsService()
      .visiblePricesFor(permissionSectionFor(section));
  final types = company.isEmpty
      ? kDefaultPriceTypes
      : PriceTypesService.instance.types(company);
  final out = <String>[];
  for (final type in types) {
    if (!display.contains(type.key)) continue;
    // سعر البيع: الحاكم الوحيد ظهوره في مفتاح العرض (مفيش مفتاح صلاحية له)
    if (type.key == 'selling_price') {
      out.add(type.key);
      continue;
    }
    if (permissions.contains(type.key)) {
      out.add(type.key);
      continue;
    }
    // أنواع الشركة الإضافية: مالهاش مفتاح رؤية → تتبع مفتاح التكلفة
    final isLegacy = kDefaultPriceTypes.any((known) => known.key == type.key);
    if (!isLegacy && permissions.contains('wholesale_price')) {
      out.add(type.key);
    }
  }
  if (out.isEmpty) return const ['selling_price'];
  return out;
}

/// مفاتيح الأسعار الظاهرة في قسم (بأسمائها) — مشتقة من القاعدة الوحيدة.
List<ItemPrice> visiblePriceKeysFor(String section, {String? companyCode}) {
  final company = companyCode ?? '';
  final types = company.isEmpty
      ? kDefaultPriceTypes
      : PriceTypesService.instance.types(company);
  final keys = effectivePriceKeysFor(section, companyCode: company);
  return [
    for (final key in keys)
      ItemPrice(
        key,
        types
            .firstWhere((type) => type.key == key,
                orElse: () => PriceTypeInfo(
                    id: 0, key: key, name: key, sortOrder: 0))
            .name,
      ),
  ];
}

/// نفس القائمة (القاعدة فيها شبكة الأمان)، ومحفوظة كاسم قديم للصفحات.
List<ItemPrice> allowedItemPricesFor(String section, {String? companyCode}) =>
    visiblePriceKeysFor(section, companyCode: companyCode);

/// هل يظهر هذا السعر في صفحة معيّنة؟ (مشتقة من القاعدة الوحيدة)
bool priceColumnVisible(String section, String key, {String? companyCode}) =>
    effectivePriceKeysFor(section, companyCode: companyCode).contains(key);

/// هل حقل **الإدخال** لهذا السعر متاح؟ (الصلاحية وحدها)
///
/// قرار إسلام: «الإعداد اسمه السعر المعروض، فبيتحكم في العرض بس: أعمدة
/// الجداول والقوايم والمنسدلات. حقول الإدخال مبتتلمسش أبدًا — سطر الشراء
/// لازم يفضل فيه خانة سعره مهما كان الإعداد، وإلا الشراء يتعطل».
/// يعني: مفتاح العرض بيخفي العرض، ومش بيعطّل الإدخال.
bool priceInputEnabled(String section, String key) {
  if (key == 'selling_price') return true;
  return PermissionsService()
      .visiblePricesFor(permissionSectionFor(section))
      .contains(key);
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
    // المرتجعات ليها صف عرض خاص بيها (مفاتيح صلاحيتها من المبيعات)
    'returns' => 'returns',
    _ => 'sales',
  };
  for (final price in allowedItemPricesFor(section)) {
    if (price.field != saved) continue;
    return itemPriceOf(product, price, section: section);
  }
  return null;
}
