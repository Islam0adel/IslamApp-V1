// frontend/lib/services/stock_snapshot_service.dart
//
// صورة المخزون: إصدار (version) وفرق.
// الحساب الكامل بيحصل مرة واحدة، وبيتحفظ مع إصدار محسوب من مصادر الحركة.
// أي استدعاء بعد كده بنفس الإصدار بيرجّع الصورة المحفوظة بدل إعادة الحساب،
// ولو الإصدار اتغير أو الصورة عدّت مدة التأكيد الدوري بيحصل حساب كامل جديد.

import 'cache_partitions.dart';

class StockSnapshot {
  const StockSnapshot._();

  static const String _boxName = 'stock_snapshot_box';

  // التأكيد الدوري: بعد المدة دي بنعيد الحساب الكامل حتى لو الإصدار زي ما هو
  static const Duration maxAge = Duration(hours: 24);

  // مفتاح الصورة: الشركة/الفرع/المخزن/التاريخ
  static String keyFor(String companyCode, String branchCode, String storeCode,
      DateTime toDate) {
    final day = '${toDate.year}-${toDate.month}-${toDate.day}';
    return '$companyCode|$branchCode|$storeCode|$day';
  }

  // الإصدار: بصمة على مصادر الحركة (عدد الصفوف + أحدث تعديل + عهد الفيد)
  static Future<String> versionFor(String companyCode) async {
    final parts = <String>[];
    for (final boxName in const [
      'inventory_box',
      'supplier_box',
      'sales_box',
      'sales_returns_box',
      'stock_transfers_box',
      'commercial_stock_events_box',
      'coding_box',
    ]) {
      if (!CachePartitions.isBoxOpen(boxName)) {
        parts.add('$boxName:closed');
        continue;
      }
      final box = CachePartitions.box(boxName);
      var count = 0;
      String newest = '';
      for (final key in box.keys) {
        final raw = box.get(key);
        final rows = raw is List ? raw : (raw is Map ? [raw] : const []);
        count += rows.length;
        for (final row in rows) {
          if (row is! Map) continue;
          final stamp = row['updated_at']?.toString() ??
              row['date']?.toString() ??
              '';
          if (stamp.compareTo(newest) > 0) newest = stamp;
        }
      }
      parts.add('$boxName:$count:$newest');
    }
    // عهد فيد المخزون لو محفوظ (يتغير مع إعادة بناء الفيد على السيرفر)
    final epoch = CachePartitions.isBoxOpen('cache_meta_box')
        ? CachePartitions.box('cache_meta_box')
                .get('inventory_v2_epoch_$companyCode')
                ?.toString() ??
            ''
        : '';
    parts.add('epoch:$epoch');
    return parts.join('|');
  }

  // يرجّع الصورة المحفوظة لو الإصدار مطابق ومدة التأكيد ما عدّتش
  static Future<List<Map<String, dynamic>>?> load({
    required String companyCode,
    required String branchCode,
    required String storeCode,
    required DateTime toDate,
    required String version,
    DateTime? now,
  }) async {
    if (!CachePartitions.isBoxOpen(_boxName)) return null;
    final box = CachePartitions.box(_boxName);
    final raw = box.get(keyFor(companyCode, branchCode, storeCode, toDate));
    if (raw is! Map) return null;
    if (raw['version']?.toString() != version) return null;
    final at = DateTime.tryParse(raw['at']?.toString() ?? '');
    if (at == null) return null;
    if ((now ?? DateTime.now()).difference(at) > maxAge) return null;
    final items = raw['items'];
    if (items is! List) return null;
    return items
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  // يحفظ الصورة مع إصدارها
  static Future<void> save({
    required String companyCode,
    required String branchCode,
    required String storeCode,
    required DateTime toDate,
    required String version,
    required List<Map<String, dynamic>> items,
  }) async {
    final box = CachePartitions.isBoxOpen(_boxName)
        ? CachePartitions.box(_boxName)
        : await CachePartitions.openBox(_boxName);
    await box.put(keyFor(companyCode, branchCode, storeCode, toDate), {
      'version': version,
      'at': DateTime.now().toUtc().toIso8601String(),
      'items': items,
    });
  }
}
