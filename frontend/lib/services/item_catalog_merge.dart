// frontend/lib/services/item_catalog_merge.dart
// دمج كتالوج الأصناف في قايمة الاقتراحات: الصنف اللي اتغير بس
// (إضافة/تعديل/حذف)، بدون إعادة قراءة البوكس ولا إعادة تحميل الصفحة.

/// هل المفتاح هو كتالوج أصناف الشركة؟
bool isItemsCatalogKey(dynamic key, String companyCode) =>
    key?.toString() == '${companyCode}_items';

/// يبني قايمة الاقتراحات من قيم كتالوج التكويد.
/// [withSellingPrice] بتضيف سعر البيع (شاشة الجرد بتستخدمه).
List<Map<String, String>> itemLookupFromCatalog(
  dynamic raw, {
  required bool withSellingPrice,
  required String? Function(Map<String, dynamic> item, String field) price,
}) {
  final list = <Map<String, String>>[];
  if (raw is List) {
    for (final element in raw) {
      if (element is! Map) continue;
      final code = element['code']?.toString() ?? '';
      final name = element['name']?.toString() ?? '';
      if (code.isEmpty || name.isEmpty) continue;
      final item = Map<String, dynamic>.from(element);
      list.add({
        'code': code,
        'name': name,
        'wholesale_price': (price(item, 'wholesale_price') ?? '0').toString(),
        if (withSellingPrice)
          'selling_price': (price(item, 'selling_price') ?? '0').toString(),
      });
    }
  }
  return list;
}

/// هل في فرق بين القايمة الحالية والقايمة الجديدة؟
bool itemLookupChanged(
    List<Map<String, String>> current, List<Map<String, String>> incoming) {
  if (current.length != incoming.length) return true;
  final byCode = {for (final item in incoming) item['code']!: item};
  for (final item in current) {
    final fresh = byCode[item['code']];
    if (fresh == null) return true;
    for (final key in fresh.keys) {
      if (fresh[key] != item[key]) return true;
    }
  }
  return false;
}

/// يدمج الجديد في القايمة الحالية: بيلمس الأصناف اللي اتغيرت بس.
/// (إضافة اللي مش موجود، استبدال اللي اتعدل، شيل اللي اتحذف)
void mergeItemLookup(
    List<Map<String, String>> current, List<Map<String, String>> incoming) {
  final incomingByCode = {for (final item in incoming) item['code']!: item};
  for (final entry in incoming) {
    final index = current.indexWhere((item) => item['code'] == entry['code']);
    if (index < 0) {
      current.add(entry);
      continue;
    }
    final existing = current[index];
    final same = entry.keys.every((key) => existing[key] == entry[key]);
    if (!same) current[index] = entry; // الصف اللي اتعدل بس
  }
  current.removeWhere((item) => !incomingByCode.containsKey(item['code']));
}
