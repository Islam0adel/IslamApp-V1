// frontend/lib/services/stock_balance_service.dart
import '../services/item_price.dart';
import 'cache_partitions.dart';

import 'package:hive_flutter/hive_flutter.dart';
import '../models/inventory_model.dart';
import 'commercial_service.dart';
import 'stock_snapshot_service.dart';
import 'sync_read_access.dart';

// خدمة حساب أرصدة المخزون
class StockBalanceService {
  // هل الصناديق الحية (مبيعات/مرتجعات/تحويلات) متاحة لهذا المستخدم؟
  // المزامنة بتملاها فقط لو عنده معاينة الأنواع التلاتة (sync_read_access.dart)،
  // وساعتها السوكت بيحدّثها أصلًا، فالحساب منها مباشرة. غير كده الحساب من
  // commercial_stock_events_box اللي بتتملا من مزامنة الفتح (مشتقات من السيرفر).
  static bool liveBoxesCoverStock() =>
      SyncReadAccess.allows('sales') &&
      SyncReadAccess.allows('returns') &&
      SyncReadAccess.allows('transfers');

  // تحديث يدوي من السيرفر (زر التحديث فقط). غير كده القراءة من الكاش.
  static Future<void> refreshFromServer(String companyCode,
      {Duration maxWait = const Duration(seconds: 8), bool? liveBoxesCover}) async {
    if (liveBoxesCover ?? liveBoxesCoverStock()) {
      for (final kind in const ['sales', 'returns', 'transfers']) {
        try {
          await CommercialService()
              .fetch(kind, companyCode, forceRefresh: true);
        } catch (_) {}
      }
      return;
    }
    await CommercialService()
        .refreshStockEvents(companyCode, maxWait: maxWait, force: true);
  }

  // تحسب أرصدة الأصناف من حركات المخزون (صورة محفوظة + إصدار قبل الحساب الكامل)
  static Future<List<Map<String, dynamic>>> calculateBalances({
    required String companyCode,
    required String branchCode,
    required String storeCode,
    required DateTime toDate,
    Duration refreshWait = const Duration(seconds: 8),
    bool refreshEvents = false,
    bool? liveBoxesCover,
  }) async {
    return CachePartitions.run(() async {
      final cover = liveBoxesCover ?? liveBoxesCoverStock();
      // الافتراضي: القراءة والحساب من الكاش فقط، من غير أي طلب شبكة.
      // refreshEvents=true: تحديث يدوي من السيرفر (زر التحديث) قبل الحساب.
      if (refreshEvents) {
        await refreshFromServer(companyCode,
            maxWait: refreshWait, liveBoxesCover: cover);
      }
      // صورة المخزون: لو الإصدار ما اتغيرش ومدة التأكيد ما عدّتش، من غير حساب كامل
      try {
        final version =
            '${await StockSnapshot.versionFor(companyCode)}|c${cover ? 1 : 0}';
        final cached = await StockSnapshot.load(
          companyCode: companyCode,
          branchCode: branchCode,
          storeCode: storeCode,
          toDate: toDate,
          version: version,
        );
        if (cached != null) return cached;
        final items = await _computeBalances(
          companyCode: companyCode,
          branchCode: branchCode,
          storeCode: storeCode,
          toDate: toDate,
          liveBoxesCover: cover,
        );
        await StockSnapshot.save(
          companyCode: companyCode,
          branchCode: branchCode,
          storeCode: storeCode,
          toDate: toDate,
          version: version,
          items: items,
        );
        return items;
      } catch (_) {
        // أي مشكلة في الصورة ما تمنعش الحساب
        return _computeBalances(
          companyCode: companyCode,
          branchCode: branchCode,
          storeCode: storeCode,
          toDate: toDate,
          liveBoxesCover: cover,
        );
      }
    });
  }

  // الحساب الكامل من الحركات (يُستدعى عند أول مرة أو تغيّر الإصدار أو التأكيد الدوري)
  static Future<List<Map<String, dynamic>>> _computeBalances({
    required String companyCode,
    required String branchCode,
    required String storeCode,
    required DateTime toDate,
    required bool liveBoxesCover,
  }) async {
    return CachePartitions.run(() async {
      final inventoryBox = CachePartitions.box('inventory_box');
      final supplierBox = CachePartitions.box('supplier_box');
      final codingBox = CachePartitions.box('coding_box');
      final salesBox = CachePartitions.box('sales_box');
      final returnsBox = CachePartitions.box('sales_returns_box');
      final transfersBox = CachePartitions.box('stock_transfers_box');
      final commercialEventBox =
          CachePartitions.box('commercial_stock_events_box');
      final rawCommercialEvents = commercialEventBox.get(companyCode);
      // لو الصناديق الحية متاحة للمستخدم فهي الأساس (بيحدّثها السوكت)، حتى لو فيه
      // لقطة مشتقات قديمة متبقية. غير كده الأساس صندوق المشتقات من مزامنة الفتح.
      final hasCommercialSnapshot = !liveBoxesCover && rawCommercialEvents is List;

      final selectedDay = DateTime(toDate.year, toDate.month, toDate.day);

      // ============================================================
      // 1) تحميل أصناف التكويد (كـ Fallback فقط)
      // ============================================================
      final Map<String, Map<String, dynamic>> codingItems = {};

      final rawItems = codingBox.get('${companyCode}_items');
      if (rawItems is List) {
        for (final raw in rawItems) {
          if (raw is! Map) continue;
          final item = Map<String, dynamic>.from(raw);
          if (_toBool(item['is_deleted']) == true) continue;

          final code = item['code']?.toString() ?? '';
          if (code.isNotEmpty) codingItems[code] = item;
        }
      }

      // ============================================================
      // 2) جمع الجردات - Dedup حسب doc_id
      // ============================================================
      final Map<String, InventoryModel> uniqueInventories = {};

      for (final key in inventoryBox.keys) {
        final raw = inventoryBox.get(key);
        if (raw is! List) continue;

        for (final value in raw) {
          if (value is! Map) continue;

          final item = Map<String, dynamic>.from(value);

          if (_toBool(item['is_deleted']) == true) continue;
          if (item['company_code']?.toString() != companyCode) continue;
          if (item['branch_code']?.toString() != branchCode) continue;
          if (item['store_code']?.toString() != storeCode) continue;

          final date = DateTime.tryParse(item['date']?.toString() ?? '');
          if (date == null) continue;

          final day = DateTime(date.year, date.month, date.day);
          if (day.isAfter(selectedDay)) continue;

          try {
            final inv = InventoryModel.fromMap(item);
            final docId = inv.docId ?? '';
            if (docId.isEmpty) continue;

            final existing = uniqueInventories[docId];
            if (existing == null || inv.updatedAt.isAfter(existing.updatedAt)) {
              uniqueInventories[docId] = inv;
            }
          } catch (_) {}
        }
      }

      final dedupedInventories = uniqueInventories.values.toList();
      dedupedInventories.sort((a, b) {
        final dateCompare = a.date.compareTo(b.date);
        if (dateCompare != 0) return dateCompare;

        final aPriority = a.inventoryType == 'general' ? 2 : 1;
        final bPriority = b.inventoryType == 'general' ? 2 : 1;
        if (aPriority != bPriority) return aPriority.compareTo(bPriority);

        final updatedCompare = a.updatedAt.compareTo(b.updatedAt);
        if (updatedCompare != 0) return updatedCompare;

        return (a.serial ?? 0).compareTo(b.serial ?? 0);
      });

      // ============================================================
      // 3) جمع المشتريات - Dedup حسب doc_id
      // ============================================================
      final Map<String, Map<String, dynamic>> uniquePurchases = {};

      for (final key in supplierBox.keys) {
        final raw = supplierBox.get(key);
        if (raw is! List) continue;

        for (final value in raw) {
          if (value is! Map) continue;

          final purchase = Map<String, dynamic>.from(value);

          if (_toBool(purchase['is_deleted']) == true) continue;
          if (purchase['company_code']?.toString() != companyCode) continue;
          if (purchase['branch_code']?.toString() != branchCode) continue;
          if (purchase['store_code']?.toString() != storeCode) continue;
          if (_toBool(purchase['is_add_to_store']) != true) continue;

          final date = DateTime.tryParse(purchase['date']?.toString() ?? '');
          if (date == null) continue;

          final day = DateTime(date.year, date.month, date.day);
          if (day.isAfter(selectedDay)) continue;

          final docId = purchase['doc_id']?.toString() ?? '';
          if (docId.isEmpty) continue;

          final existing = uniquePurchases[docId];
          if (existing == null) {
            uniquePurchases[docId] = purchase;
          } else {
            final existingUpd = _parseDate(existing['updated_at']);
            final currentUpd = _parseDate(purchase['updated_at']);
            if (currentUpd.isAfter(existingUpd)) {
              uniquePurchases[docId] = purchase;
            }
          }
        }
      }

      final purchases = uniquePurchases.values.toList();
      purchases.sort((a, b) {
        final dateCompare = (a['date']?.toString() ?? '')
            .compareTo(b['date']?.toString() ?? '');
        if (dateCompare != 0) return dateCompare;

        final serialA = int.tryParse(a['serial']?.toString() ?? '0') ?? 0;
        final serialB = int.tryParse(b['serial']?.toString() ?? '0') ?? 0;
        if (serialA != serialB) return serialA.compareTo(serialB);

        return _parseDate(a['updated_at'])
            .compareTo(_parseDate(b['updated_at']));
      });

      // ============================================================
      // 4) بناء الـ Timeline
      // ============================================================
      final List<_StockEvent> events = [];

      for (final inventory in dedupedInventories) {
        events.add(_StockEvent(
          date: DateTime.parse(inventory.date),
          priority: inventory.inventoryType == 'general' ? 2 : 1,
          type: 'inventory',
          data: inventory,
        ));
      }

      for (final purchase in purchases) {
        events.add(_StockEvent(
          date: DateTime.parse(purchase['date'].toString()),
          priority: 0,
          type: 'purchase',
          data: purchase,
        ));
      }

      // Match local pending versions before branch/store/date filtering: an edit
      // can move a record out of this view, so its old snapshot must leave too.
      // Eligibility is unchanged: pending/error, not deleted, same company.
      List<Map<String, dynamic>> pendingRecords(Box box) => box.values
          .whereType<List>()
          .expand((items) => items)
          .whereType<Map>()
          .map((raw) => Map<String, dynamic>.from(raw))
          .where((row) =>
              {'pending', 'error'}.contains(row['sync_status']) &&
              row['is_deleted'] != true &&
              row['company_code']?.toString() == companyCode)
          .toList();
      final pendingSales = pendingRecords(salesBox);
      final pendingReturns = pendingRecords(returnsBox);
      final pendingTransfers = pendingRecords(transfersBox);
      final replacedSnapshotEvents = <String>{};
      void replaceEvents(List<Map<String, dynamic>> rows, String eventType,
          {String suffix = ''}) {
        for (final row in rows) {
          final id = row['id']?.toString() ?? '';
          if (id.isNotEmpty)
            replacedSnapshotEvents.add('$eventType|$id$suffix');
        }
      }

      replaceEvents(pendingSales, 'sale');
      replaceEvents(pendingReturns, 'return');
      replaceEvents(pendingTransfers, 'transfer_out', suffix: ':transfer_out');
      replaceEvents(pendingTransfers, 'transfer_in', suffix: ':transfer_in');

      if (hasCommercialSnapshot) {
        for (final value in rawCommercialEvents) {
          if (value is! Map) continue;
          final record = Map<String, dynamic>.from(value);
          if (replacedSnapshotEvents
              .contains("${record['event_type']}|${record['id']}")) continue;
          if (record['company_code']?.toString() != companyCode ||
              record['branch_code']?.toString() != branchCode ||
              record['store_code']?.toString() != storeCode) continue;
          final date = DateTime.tryParse(record['date']?.toString() ?? '');
          if (date == null ||
              DateTime(date.year, date.month, date.day).isAfter(selectedDay))
            continue;
          events.add(
              _StockEvent(date: date, priority: 3, type: 'commercial', data: {
            'items': record['items'],
            'positive': record['positive'] == true,
          }));
        }
      }

      void addCommercialEvents(Box box, String eventType, bool positive) {
        for (final key in box.keys) {
          final raw = box.get(key);
          if (raw is! List) continue;
          for (final value in raw) {
            if (value is! Map) continue;
            final record = Map<String, dynamic>.from(value);
            if (_toBool(record['is_deleted']) ||
                record['company_code']?.toString() != companyCode) continue;
            if (record['branch_code']?.toString() != branchCode ||
                record['store_code']?.toString() != storeCode) continue;
            final date = DateTime.tryParse(record['date']?.toString() ?? '');
            if (date == null ||
                DateTime(date.year, date.month, date.day).isAfter(selectedDay))
              continue;
            events.add(_StockEvent(
                date: date,
                priority: 3,
                type: eventType,
                data: {'items': record['items'], 'positive': positive}));
          }
        }
      }

      // Sales reduce stock; customer returns restore it in the selected store.
      if (!hasCommercialSnapshot) {
        addCommercialEvents(salesBox, 'commercial', false);
        addCommercialEvents(returnsBox, 'commercial', true);
      } else {
        // Apply this device's unsynchronized operations on top of the last server snapshot.
        void addPendingEvents(Box box, bool positive) {
          for (final raw
              in box.values.whereType<List>().expand((items) => items)) {
            if (raw is! Map) continue;
            final record = Map<String, dynamic>.from(raw);
            if (record['sync_status'] != 'pending' &&
                record['sync_status'] != 'error') continue;
            if (record['is_deleted'] == true ||
                record['company_code']?.toString() != companyCode ||
                record['branch_code']?.toString() != branchCode ||
                record['store_code']?.toString() != storeCode) continue;
            final date = DateTime.tryParse(record['date']?.toString() ?? '');
            if (date == null ||
                DateTime(date.year, date.month, date.day).isAfter(selectedDay))
              continue;
            events.add(
                _StockEvent(date: date, priority: 3, type: 'commercial', data: {
              'items': record['items'],
              'positive': positive,
            }));
          }
        }

        addPendingEvents(salesBox, false);
        addPendingEvents(returnsBox, true);
        for (final raw
            in transfersBox.values.whereType<List>().expand((items) => items)) {
          if (raw is! Map) continue;
          final transfer = Map<String, dynamic>.from(raw);
          if (transfer['sync_status'] != 'pending' &&
              transfer['sync_status'] != 'error') continue;
          if (transfer['is_deleted'] == true ||
              transfer['company_code']?.toString() != companyCode) continue;
          final date = DateTime.tryParse(transfer['date']?.toString() ?? '');
          if (date == null ||
              DateTime(date.year, date.month, date.day).isAfter(selectedDay))
            continue;
          final outgoing =
              transfer['from_branch_code']?.toString() == branchCode &&
                  transfer['from_store_code']?.toString() == storeCode;
          final incoming =
              transfer['to_branch_code']?.toString() == branchCode &&
                  transfer['to_store_code']?.toString() == storeCode;
          if (outgoing || incoming) {
            events.add(
                _StockEvent(date: date, priority: 3, type: 'commercial', data: {
              'items': transfer['items'],
              'positive': incoming,
            }));
          }
        }
      }

      if (!hasCommercialSnapshot) {
        // Each transfer appears as an outgoing or incoming event for the selected
        // branch/store. It is never treated as a purchase or sale.
        for (final key in transfersBox.keys) {
          final raw = transfersBox.get(key);
          if (raw is! List) continue;
          for (final value in raw) {
            if (value is! Map) continue;
            final transfer = Map<String, dynamic>.from(value);
            if (_toBool(transfer['is_deleted']) ||
                transfer['company_code']?.toString() != companyCode) continue;
            final date = DateTime.tryParse(transfer['date']?.toString() ?? '');
            if (date == null ||
                DateTime(date.year, date.month, date.day).isAfter(selectedDay))
              continue;
            final isOutgoing =
                transfer['from_branch_code']?.toString() == branchCode &&
                    transfer['from_store_code']?.toString() == storeCode;
            final isIncoming =
                transfer['to_branch_code']?.toString() == branchCode &&
                    transfer['to_store_code']?.toString() == storeCode;
            if (!isOutgoing && !isIncoming) continue;
            events.add(_StockEvent(
                date: date,
                priority: 3,
                type: 'commercial',
                data: {'items': transfer['items'], 'positive': isIncoming}));
          }
        }
      }

      events.sort((a, b) {
        final dateCompare = a.date.compareTo(b.date);
        if (dateCompare != 0) return dateCompare;
        return a.priority.compareTo(b.priority);
      });

      // ============================================================
      // 5) تطبيق الأحداث بالترتيب مع تتبّع الأسعار التاريخية
      // ============================================================
      final Map<String, double> balances = {};

      // الأسعار التاريخية - آخر سعر معروف لكل صنف حتى تاريخ الحساب
      final Map<String, double> wholesalePrices = {};
      final Map<String, double> retailPrices = {};

      for (final event in events) {
        // ----- جرد -----
        if (event.type == 'inventory') {
          final inventory = event.data as InventoryModel;

          if (inventory.inventoryType == 'general') {
            // الجرد العام يعيد ضبط الكميات والأسعار معاً
            balances.clear();
            wholesalePrices.clear();
            retailPrices.clear();
          }

          for (final item in inventory.items) {
            final code = item.code;
            if (code.isEmpty) continue;

            // تحديث الكمية
            balances[code] = (balances[code] ?? 0.0) + item.quantity;

            // تحديث الأسعار (فقط لو موجودة في الجرد، أي > 0)
            if (item.wholesalePrice > 0) {
              wholesalePrices[code] = item.wholesalePrice;
            }
            if (item.retailPrice > 0) {
              retailPrices[code] = item.retailPrice;
            }
          }
          continue;
        }

        if (event.type == 'commercial') {
          final commercial = event.data as Map<String, dynamic>;
          final rawItems = commercial['items'];
          if (rawItems is! List) continue;
          final sign = commercial['positive'] == true ? 1.0 : -1.0;
          for (final rawProduct in rawItems) {
            if (rawProduct is! Map) continue;
            final product = Map<String, dynamic>.from(rawProduct);
            final code = product['code']?.toString() ?? '';
            if (code.isEmpty) continue;
            final qty = _toDouble(product['quantity']);
            balances[code] = (balances[code] ?? 0.0) + sign * qty.abs();
          }
          continue;
        }

        // ----- مشتريات -----
        final purchase = event.data as Map<String, dynamic>;

        final isReturn = purchase['payment_method']?.toString() == 'مرتجع' ||
            (_toDouble(purchase['total_amount']) < 0);

        final rawItems = purchase['items'];
        if (rawItems is! List) continue;

        for (final rawProduct in rawItems) {
          if (rawProduct is! Map) continue;

          final product = Map<String, dynamic>.from(rawProduct);
          final code = product['code']?.toString() ?? '';
          if (code.isEmpty) continue;

          double qty = _toDouble(product['quantity']);
          final price = _toDouble(product['price']);

          if (isReturn) {
            balances[code] = (balances[code] ?? 0.0) - qty.abs();
          } else {
            balances[code] = (balances[code] ?? 0.0) + qty;

            // سعر الشراء من فاتورة المورد يحدّث سعر الجملة فقط
            // (لا يلمس سعر البيع، لأن البيع يأتي من الجرد)
            if (price > 0) {
              wholesalePrices[code] = price;
            }
          }
        }
      }

      // ============================================================
      // 6) حذف الأرصدة الصفرية
      // ============================================================
      balances.removeWhere((code, quantity) => quantity == 0);

      // ============================================================
      // 7) تجهيز البيانات مع الأسعار التاريخية
      // ============================================================
      final List<Map<String, dynamic>> itemsData = [];

      balances.forEach((code, quantity) {
        // Fallback: التكويد الحالي (لو لا يوجد سعر تاريخي)
        final codingItem = codingItems[code] ?? {};

        // سعر الجملة التاريخي، أو من التكويد
        final wholesalePrice = wholesalePrices[code] ??
            _toDouble(
              catalogPriceField(codingItem, 'wholesale_price', 'stock') ??
                  codingItem['wholesalePrice'] ??
                  0,
            );

        // سعر البيع التاريخي، أو من التكويد
        final sellingPrice = retailPrices[code] ??
            _toDouble(
              catalogPriceField(codingItem, 'selling_price', 'stock') ?? 0,
            );

        itemsData.add({
          'code': code,
          'name': codingItem['name'] ?? 'غير معروف',
          'quantity': quantity,
          'wholesalePrice': wholesalePrice,
          'sellingPrice': sellingPrice,
          'totalWholesale': quantity * wholesalePrice,
          'totalRetail': quantity * sellingPrice,
          // علامة اختيارية: هل السعر تاريخي أم من التكويد الحالي
          'priceSource': wholesalePrices.containsKey(code) ||
                  retailPrices.containsKey(code)
              ? 'historical'
              : 'coding',
        });
      });

      itemsData.sort(
        (a, b) => a['code'].toString().compareTo(b['code'].toString()),
      );

      return itemsData;
    });
  }

  // تحسب إجمالي قيمة الجملة للمخزون
  static Future<double> calculateTotalWholesale({
    required String companyCode,
    required String branchCode,
    required String storeCode,
    required DateTime toDate,
    bool refreshEvents = false,
  }) async {
    return CachePartitions.run(() async {
      final items = await calculateBalances(
        companyCode: companyCode,
        branchCode: branchCode,
        storeCode: storeCode,
        toDate: toDate,
        refreshEvents: refreshEvents,
      );

      double total = 0.0;
      for (final item in items) {
        total += (item['totalWholesale'] as double);
      }
      return total;
    });
  }

  // ============================================================
  // Helpers
  // ============================================================

  // يحوّل قيمة ديناميكية إلى عدد عشري بأمان
  static double _toDouble(dynamic value) {
    if (value is num) return value.toDouble();
    return double.tryParse(value?.toString() ?? '0') ?? 0.0;
  }

  // يحوّل قيمة ديناميكية إلى قيمة منطقية بأمان
  static bool _toBool(dynamic value) {
    if (value is bool) return value;
    if (value is String) {
      return value.toLowerCase() == 'true' || value == '1';
    }
    if (value is num) return value != 0;
    return false;
  }

  // يحوّل قيمة إلى تاريخ بأمان
  static DateTime _parseDate(dynamic value) {
    if (value == null) return DateTime.fromMillisecondsSinceEpoch(0);
    try {
      return DateTime.parse(value.toString());
    } catch (_) {
      return DateTime.fromMillisecondsSinceEpoch(0);
    }
  }
}

// ============================================================
// حدث داخلي
// ============================================================

// حدث مخزون واحد داخل الحساب
class _StockEvent {
  final DateTime date;
  final int priority;
  final String type;
  final dynamic data;

  const _StockEvent({
    required this.date,
    required this.priority,
    required this.type,
    required this.data,
  });
}
