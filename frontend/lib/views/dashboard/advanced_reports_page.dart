// frontend/lib/views/dashboard/advanced_reports_page.dart
import '../../services/item_price.dart';
import '../../services/cache_partitions.dart';
import 'dart:async';
import '../../services/treasury_transfer_service.dart';
import 'package:flutter/material.dart';
import '../../core/theme.dart';
import 'package:intl/intl.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../services/export_service.dart';
import '../../services/permissions_service.dart';
import '../../views/widgets/glass_card.dart';
import '../../services/stock_balance_service.dart';
import '../widgets/page_refresh_button.dart';

// صفحة التقارير التحليلية المتقدمة
class AdvancedReportsPage extends StatefulWidget {
  final String companyCode;
  final String? selectedBranchCode;
  final int reportId;
  final DateTime fromDate;
  final DateTime toDate;

  const AdvancedReportsPage({
    super.key,
    required this.companyCode,
    this.selectedBranchCode,
    required this.reportId,
    required this.fromDate,
    required this.toDate,
  });

  // ينشئ كائن الحالة المرتبط بهذا العنصر
  @override
  State<AdvancedReportsPage> createState() => _AdvancedReportsPageState();
}

// حالة الويدجت AdvancedReportsPage: تدير بيانات الشاشة وتفاعلاتها
class _AdvancedReportsPageState extends State<AdvancedReportsPage> {
  static const _titles = <int, String>{
    1: 'بيان التدفق النقدي',
    2: 'تحليل هيكل المصروفات',
    4: 'تحليل حجم الفاتورة (Basket Size)',
    5: 'تحليل الخزائن النقدية',
    6: 'الأصناف بطيئة الحركة (Dead Stock)',
    7: 'تحليل دقة الجرد (Shrinkage)',
    8: 'تقييم المخزون و ABC',
    9: 'تحليل أداء الموردين (Vendor Score)',
    10: 'تحليل العوائد والخصومات',
    11: 'تحليل الاتجاهات الموسمية',
    12: 'تحليل هامش الربح الفعلي',
    13: 'تحليل تجميع المنتجات (Basket Analysis)',
    14: 'تحليل المصروفات بالنسبة للمبيعات', // التقرير الجديد
    15: 'صافي ربح الفترة', // ✅ التقرير الجديد
  };

  List<Map<String, dynamic>> _rows = [];
  Map<String, dynamic> _summary = {};
  bool _loading = true;
  StreamSubscription<BoxEvent>? _treasuryEffectsSubscription;

  // متغيرات التاريخ القابلة للتغيير
  late DateTime _fromDate;
  late DateTime _toDate;

  // يعيد عنوان التقرير المحدد
  String get _title => _titles[widget.reportId] ?? 'تقرير تحليلي';

  // ============================================================
  // دوال مساعدة للحصول على اسم الشركة والفرع
  // ============================================================

  // يعيد اسم الشركة من الكود
  Future<String> _getCompanyName() async {
    return CachePartitions.run(() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final name = prefs.getString('company_name');
        if (name != null && name.isNotEmpty) return name;
      } catch (_) {}
      final Box codingBox = CachePartitions.box('coding_box');
      final companyData = codingBox.get("${widget.companyCode}_company");
      if (companyData is Map) {
        final name = companyData['name']?.toString() ??
            companyData['company_name']?.toString() ??
            companyData['companyName']?.toString();
        if (name != null && name.isNotEmpty) return name;
      }
      final directName =
          codingBox.get("${widget.companyCode}_name")?.toString() ??
              codingBox.get("${widget.companyCode}_companyName")?.toString();
      if (directName != null && directName.isNotEmpty) return directName;
      return widget.companyCode;
    });
  }

  // يعيد اسم الفرع من الكود
  String _getBranchName(String? code) {
    if (code == null || code == 'all' || code.isEmpty) return 'كل الفروع';
    final Box codingBox = CachePartitions.box('coding_box');
    final rawData =
        codingBox.get("${widget.companyCode}_branches", defaultValue: []);
    for (var item in rawData) {
      if (item['code']?.toString() == code)
        return item['name']?.toString() ?? code;
    }
    return code;
  }

  // ============================================================
  // تنسيق الأرقام
  // ============================================================

  // ينسّق الرقم للعرض
  String _formatNumber(num value) {
    return NumberFormat('#,##0.00', 'en_US').format(value.toDouble());
  }

// ينسّق النسبة المئوية للعرض
  String _formatPercent(num value) {
    return '${NumberFormat('#,##0.00', 'en_US').format(value.toDouble())}%';
  }

  // أعمدة بطبيعتها أعداد صحيحة (شهور، عدد فواتير، أصناف، أيام) تتعرض من غير
  // كسور: 12 مش 12.00. مش بنلمس _formatNumber نفسها عشان باقي التقارير ما تتأثرش.
  // مطابقة على المفتاح الكامل (مش على جزء منه) عشان أي مفتاح فيه "كمية"
  // أو "مباع" يفضل بكسور: الكميات ممكن تكون بالوزن.
  static const Set<String> _integerColumnKeys = {
    'عدد الفواتير',
    'أصناف بها فرق',
    'أيام من آخر حركة',
    'عدد الأصناف',
    'عدد الأصناف البطيئة',
    'عدد المخازن',
    'مخازن بها فروق',
    'عدد الموردين',
  };

  // أعمدة/شرائح قيمتها نسبة مئوية بس اسمها مش فيه "نسبة": تتنسق بعلامة %.
  static const Set<String> _percentKeys = {
    'أثر الخصم',
    'الهامش المستهدف',
    'متوسط الخصم',
  };

  // تصنيفات الوارد اللي بتتحسب مبيعات في تقرير صافي ربح الفترة.
  // التصنيفات الافتراضية اللي السيرفر بيزرعها (backend/app/routes/coding.py
  // DEFAULT_TYPES) فيها تصنيفين وارد بس: "ايراد" و"فيزا"؛ "مبيعات" مضافة
  // كاسم شائع لنفس المعنى. أي تصنيف وارد تاني بيتعامل كإيراد مش مبيعات،
  // واسم التصنيف اللي اتحسب فعلاً بيظهر في شريحة "تصنيفات المبيعات".
  static const Set<String> _salesCategories = {
    'ايراد',
    'فيزا',
    'مبيعات',
  };

  bool _isSalesCategory(String category) {
    String normalize(String v) => v
        .replaceAll('أ', 'ا')
        .replaceAll('إ', 'ا')
        .replaceAll('آ', 'ا')
        .replaceAll('ى', 'ي')
        .trim();
    final target = normalize(category);
    if (target.isEmpty) return false;
    return _salesCategories.map(normalize).contains(target);
  }

  String _formatCell(String key, num value) {
    if (key.contains('شهر') || _integerColumnKeys.contains(key)) {
      return NumberFormat('#,##0', 'en_US').format(value.toDouble());
    }
    if (key.contains('نسبة') ||
        key.contains('%') ||
        _percentKeys.contains(key)) {
      return _formatPercent(value);
    }
    return _formatNumber(value);
  }

  // ============================================================
  // دوال جلب البيانات (نفسها ولكن تستخدم _fromDate, _toDate)
  // ============================================================

  // يحدد هل الفرع ضمن الفرع المحدد
  bool _branchOk(dynamic value) {
    final b = widget.selectedBranchCode;
    return b == null || b.isEmpty || b == 'all' || value?.toString() == b;
  }

  // يحوّل القيمة إلى رقم بأمان
  double _num(dynamic v) =>
      v is num ? v.toDouble() : double.tryParse(v?.toString() ?? '0') ?? 0;

  // يعيد حركات اليومية المحلية
  List<Map<String, dynamic>> _transactions({DateTime? before}) {
    final box = CachePartitions.box('daily_transactions_box');
    final from = DateTime(_fromDate.year, _fromDate.month, _fromDate.day);
    final to = DateTime(_toDate.year, _toDate.month, _toDate.day);
    final result = <Map<String, dynamic>>[];
    for (final raw in box.values) {
      if (raw is! Map) continue;
      if (raw['company_code']?.toString() != widget.companyCode) continue;
      if (raw['category'] == 'transfer_hidden') continue;
      if (!_branchOk(raw['branch_code'])) continue;
      final date =
          DateTime.tryParse(raw['date']?.toString().substring(0, 10) ?? '');
      if (date == null) continue;
      if (before != null) {
        if (!date.isBefore(before)) continue;
      } else if (date.isBefore(from) || date.isAfter(to)) {
        continue;
      }
      result.add(Map<String, dynamic>.from(raw));
    }
    return result;
  }

  // يعيد فواتير المبيعات المحلية داخل الفترة (فاتورة = صف واحد)
  List<Map<String, dynamic>> _salesInvoices() {
    final box = CachePartitions.box('sales_box');
    final from = DateTime(_fromDate.year, _fromDate.month, _fromDate.day);
    final to = DateTime(_toDate.year, _toDate.month, _toDate.day);
    final result = <Map<String, dynamic>>[];
    for (final rawList in box.values) {
      if (rawList is! List) continue;
      for (final raw in rawList.whereType<Map>()) {
        if (raw['is_deleted'] == true) continue;
        if (raw['company_code']?.toString() != widget.companyCode) continue;
        if (!_branchOk(raw['branch_code'])) continue;
        final d = DateTime.tryParse(raw['date']?.toString() ?? '');
        if (d == null || d.isBefore(from) || d.isAfter(to)) continue;
        result.add(Map<String, dynamic>.from(raw));
      }
    }
    return result;
  }

  // آخر تاريخ لكل نوع حركة لكل كود — البحث في البوكس كله، مش فترة التقرير
  Map<String, Map<String, DateTime>> _lastMovements() {
    final result = <String, Map<String, DateTime>>{};
    void mark(String code, String kind, DateTime date) {
      if (code.isEmpty) return;
      final row = result.putIfAbsent(code, () => <String, DateTime>{});
      final current = row[kind];
      if (current == null || date.isAfter(current)) row[kind] = date;
    }

    void scan(String boxName, String kind, {bool transfers = false}) {
      final box = CachePartitions.box(boxName);
      for (final rawList in box.values) {
        if (rawList is! List) continue;
        for (final raw in rawList.whereType<Map>()) {
          if (raw['is_deleted'] == true) continue;
          if (raw['company_code']?.toString() != widget.companyCode) continue;
          if (transfers) {
            if (!_branchOk(raw['from_branch_code']) &&
                !_branchOk(raw['to_branch_code'])) continue;
          } else if (!_branchOk(raw['branch_code'])) {
            continue;
          }
          final date = DateTime.tryParse(raw['date']?.toString() ?? '');
          if (date == null || date.isAfter(_toDate)) continue;
          final items = raw['items'];
          if (items is! List) continue;
          for (final item in items.whereType<Map>()) {
            mark(item['code']?.toString() ?? '', kind, date);
          }
        }
      }
    }

    scan('sales_box', 'sale');
    scan('sales_returns_box', 'return');
    scan('supplier_box', 'purchase');
    scan('stock_transfers_box', 'transfer', transfers: true);
    return result;
  }

  // آخر مستند جرد لكل مخزن (بدون ما مخزن يمسح مخزن)
  Map<String, Map<String, dynamic>> _latestInventoryPerStore() {
    final box = CachePartitions.box('inventory_box');
    final byStore = <String, Map<String, dynamic>>{};
    final dates = <String, DateTime>{};
    for (final rawList in box.values) {
      if (rawList is! List) continue;
      for (final raw in rawList.whereType<Map>()) {
        if (raw['is_deleted'] == true) continue;
        if (raw['company_code']?.toString() != widget.companyCode) continue;
        if (!_branchOk(raw['branch_code'])) continue;
        final d = DateTime.tryParse(raw['date']?.toString() ?? '');
        if (d == null || d.isAfter(_toDate)) continue;
        final store = raw['store_code']?.toString() ?? '';
        final current = dates[store];
        if (current == null || d.isAfter(current)) {
          dates[store] = d;
          byStore[store] = Map<String, dynamic>.from(raw);
        }
      }
    }
    return byStore;
  }

  // يعيد مشتريات الموردين المحلية
  List<Map<String, dynamic>> _purchases() {
    final box = CachePartitions.box('supplier_box');
    final from = DateTime(_fromDate.year, _fromDate.month, _fromDate.day);
    final to = DateTime(_toDate.year, _toDate.month, _toDate.day);
    final result = <Map<String, dynamic>>[];
    for (final rawList in box.values) {
      if (rawList is! List) continue;
      for (final raw in rawList) {
        if (raw is! Map || raw['is_deleted'] == true) continue;
        if (raw['company_code']?.toString() != widget.companyCode ||
            !_branchOk(raw['branch_code'])) continue;
        final d = DateTime.tryParse(raw['date']?.toString() ?? '');
        if (d == null || d.isBefore(from) || d.isAfter(to)) continue;
        result.add(Map<String, dynamic>.from(raw));
      }
    }
    return result;
  }

  // يعيد أصناف المخزون المحلية
  List<Map<String, dynamic>> _inventoryItems() {
    final box = CachePartitions.box('inventory_box');
    final latest = <String, Map<String, dynamic>>{};
    DateTime? latestDate;
    for (final rawList in box.values) {
      if (rawList is! List) continue;
      for (final raw in rawList) {
        if (raw is! Map || raw['is_deleted'] == true) continue;
        if (raw['company_code']?.toString() != widget.companyCode ||
            !_branchOk(raw['branch_code'])) continue;
        final d = DateTime.tryParse(raw['date']?.toString() ?? '');
        if (d == null || d.isAfter(_toDate)) continue;
        if (latestDate == null || d.isAfter(latestDate)) {
          latestDate = d;
          latest.clear();
          final items = raw['items'];
          if (items is List) {
            for (final item in items) {
              if (item is Map)
                latest[item['code']?.toString() ?? ''] =
                    Map<String, dynamic>.from(item);
            }
          }
        }
      }
    }
    return latest.values
        .where((e) => e['code']?.toString().isNotEmpty == true)
        .toList();
  }

  // ============================================================
// ============================================================
// حساب قيمة المخزون الإجمالية بسعر الجملة في تاريخ محدد
// (نفس منطق صفحة البالانس - يأخذ في الاعتبار الجرد + المشتريات
//  + المرتجعات + الأسعار التاريخية)
// ============================================================
// يحسب قيمة المخزون في تاريخ محدد
  Future<double> _inventoryValueAt(DateTime date) async {
    return CachePartitions.run(() async {
      final codingBox = CachePartitions.box('coding_box');

      // 1) جلب كل المخازن
      final rawStores = codingBox.get(
        '${widget.companyCode}_stores',
        defaultValue: [],
      );
      final List<String> stores = [];
      if (rawStores is List) {
        for (final s in rawStores.whereType<Map>()) {
          final code = s['code']?.toString() ?? '';
          if (code.isNotEmpty) stores.add(code);
        }
      }

      // 2) جلب الفروع المطلوبة
      final List<String> branches = [];
      final selectedBranch = widget.selectedBranchCode;
      if (selectedBranch != null &&
          selectedBranch != 'all' &&
          selectedBranch != '') {
        branches.add(selectedBranch);
      } else {
        final rawBranches = codingBox.get(
          '${widget.companyCode}_branches',
          defaultValue: [],
        );
        if (rawBranches is List) {
          for (final b in rawBranches.whereType<Map>()) {
            final code = b['code']?.toString() ?? '';
            if (code.isNotEmpty) branches.add(code);
          }
        }
      }

      // 3) جمع الإجمالي من كل فرع × كل مخزن
      double total = 0.0;
      for (final branchCode in branches) {
        for (final storeCode in stores) {
          final value = await StockBalanceService.calculateTotalWholesale(
            companyCode: widget.companyCode,
            branchCode: branchCode,
            storeCode: storeCode,
            toDate: date,
          );
          total += value;
        }
      }

      return total;
    });
  }

// ============================================================
// حساب إجمالي أرصدة الموردين في تاريخ محدد
// ============================================================
// يحسب رصيد الموردين في تاريخ محدد
  Future<double> _supplierBalanceAt(DateTime date) async {
    return CachePartitions.run(() async {
      double total = 0.0;
      final purchases = CachePartitions.box('supplier_box');
      final settlements = CachePartitions.box('supplier_settlement_box');

      // المشتريات
      for (final rawList in purchases.values) {
        if (rawList is! List) continue;
        for (final raw in rawList.whereType<Map>()) {
          if (raw['is_deleted'] == true) continue;
          if (raw['company_code']?.toString() != widget.companyCode) continue;
          if (!_branchOk(raw['branch_code'])) continue;
          final d = DateTime.tryParse(raw['date']?.toString() ?? '');
          if (d == null || d.isAfter(date)) continue;
          total += _num(raw['total_amount']);
        }
      }

      // التسويات
      for (final rawList in settlements.values) {
        if (rawList is! List) continue;
        for (final raw in rawList.whereType<Map>()) {
          if (raw['is_deleted'] == true) continue;
          if (raw['company_code']?.toString() != widget.companyCode) continue;
          if (!_branchOk(raw['branch_code'])) continue;
          final d = DateTime.tryParse(raw['date']?.toString() ?? '');
          if (d == null || d.isAfter(date)) continue;
          total -= _num(raw['amount']);
        }
      }

      return total;
    });
  }

  // يعيد أصناف الترميز المحلية
  List<Map<String, dynamic>> _codingItems() {
    final box = CachePartitions.box('coding_box');
    final raw = box.get('${widget.companyCode}_items', defaultValue: []);
    if (raw is! List) return [];
    return raw
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  // يعيد صفوف الموردين المحلية
  // صفوف تقرير أداء الموردين:
  // - إجمالي المشتريات وعدد الفواتير والخصم والمرتجعات: فترة التقرير بس.
  // - الرصيد المستحق: تراكمي (مشتريات − تسديدات) من أول النظام لتاريخ النهاية.
  // - التقييم: 40% نسبة السداد + 25% حداثة آخر شراء + 20% متوسط الخصم
  //   + 15% نسبة المرتجعات، وكل بند متطبع على 100.
  List<Map<String, dynamic>> _supplierRows() {
    final from = DateTime(_fromDate.year, _fromDate.month, _fromDate.day);
    final to = DateTime(_toDate.year, _toDate.month, _toDate.day);
    final names = <String>{};
    final balance = <String, double>{};
    final purchases = <String, double>{};
    final returns = <String, double>{};
    final discounts = <String, double>{};
    final invoiceCount = <String, int>{};
    final lastPurchase = <String, DateTime>{};
    final settled = <String, double>{};

    for (final rawList in CachePartitions.box('supplier_box').values) {
      if (rawList is! List) continue;
      for (final raw in rawList.whereType<Map>()) {
        if (raw['is_deleted'] == true) continue;
        if (raw['company_code']?.toString() != widget.companyCode) continue;
        if (!_branchOk(raw['branch_code'])) continue;
        final d = DateTime.tryParse(raw['date']?.toString() ?? '');
        if (d == null || d.isAfter(to)) continue;
        final name = raw['supplier_name']?.toString() ?? 'غير محدد';
        final total = _num(raw['total_amount']);
        final isReturn =
            raw['payment_method']?.toString() == 'مرتجع' || total < 0;
        names.add(name);
        balance[name] = (balance[name] ?? 0) + total;
        if (d.isBefore(from)) continue;
        if (isReturn) {
          returns[name] = (returns[name] ?? 0) + total.abs();
          continue;
        }
        purchases[name] = (purchases[name] ?? 0) + total;
        invoiceCount[name] = (invoiceCount[name] ?? 0) + 1;
        final items = raw['items'];
        if (items is List) {
          for (final item in items.whereType<Map>()) {
            discounts[name] =
                (discounts[name] ?? 0) + _num(item['discountAmount']);
          }
        }
        final current = lastPurchase[name];
        if (current == null || d.isAfter(current)) lastPurchase[name] = d;
      }
    }

    for (final rawList in CachePartitions.box('supplier_settlement_box').values) {
      if (rawList is! List) continue;
      for (final raw in rawList.whereType<Map>()) {
        if (raw['is_deleted'] == true) continue;
        if (raw['company_code']?.toString() != widget.companyCode) continue;
        if (!_branchOk(raw['branch_code'])) continue;
        final d = DateTime.tryParse(raw['date']?.toString() ?? '');
        if (d == null || d.isAfter(to)) continue;
        final name = raw['supplier_name']?.toString() ?? 'غير محدد';
        final amount = _num(raw['amount']);
        names.add(name);
        balance[name] = (balance[name] ?? 0) - amount;
        if (d.isBefore(from)) continue;
        settled[name] = (settled[name] ?? 0) + amount;
      }
    }

    final result = <Map<String, dynamic>>[];
    for (final name in names) {
      final purchased = purchases[name] ?? 0.0;
      final paid = settled[name] ?? 0.0;
      final discount = discounts[name] ?? 0.0;
      final returned = returns[name] ?? 0.0;
      final last = lastPurchase[name];
      final paymentPercent = purchased == 0 ? 0.0 : (paid / purchased) * 100;
      final discountPercent = purchased == 0 ? 0.0 : (discount / purchased) * 100;
      final returnsPercent =
          (purchased + returned) == 0 ? 0.0 : (returned / (purchased + returned)) * 100;
      String score;
      if (purchased == 0) {
        score = 'لا يوجد تعامل';
      } else {
        final paymentScore = paymentPercent.clamp(0.0, 100.0);
        final daysSince = to.difference(last!).inDays;
        final recencyScore = daysSince <= 30
            ? 100.0
            : (100 - (daysSince - 30) / 335 * 100).clamp(0.0, 100.0);
        final discountScore = (discountPercent / 10 * 100).clamp(0.0, 100.0);
        final returnsScore = (100 - returnsPercent / 20 * 100).clamp(0.0, 100.0);
        final total = 0.40 * paymentScore +
            0.25 * recencyScore +
            0.20 * discountScore +
            0.15 * returnsScore;
        score = total.round().toString();
      }
      result.add({
        'المورد': name,
        'إجمالي المشتريات': purchased,
        'الرصيد المستحق': balance[name] ?? 0.0,
        'عدد الفواتير': invoiceCount[name] ?? 0,
        'آخر شراء':
            last == null ? 'لا يوجد' : DateFormat('yyyy-MM-dd').format(last),
        'نسبة السداد': paymentPercent,
        'متوسط الخصم': discountPercent,
        'نسبة المرتجعات': returnsPercent,
        'التقييم': score,
      });
    }
    result.sort((a, b) =>
        _num(b['الرصيد المستحق']).compareTo(_num(a['الرصيد المستحق'])));
    return result;
  }

  // ============================================================
  // بناء التقرير
  // ============================================================

  // تقارير تعتمد أرقامها على بيانات التكلفة: لا تُحسب إطلاقاً
  // لمن لا يملك الحق — القيم المحلية مخفية عنه، وأي حساب عليها
  // كان سيُنتج أصفاراً توحي بأرقام حقيقية خاطئة.
  // يبني بيانات التقرير المحدد
  Future<void> _buildReport() async {
    return CachePartitions.run(() async {
      final tx = _transactions();
      final rows = <Map<String, dynamic>>[];
      Map<String, dynamic> summary = {};

      switch (widget.reportId) {
        case 1:
          final byDay = <String, double>{};
          for (final t in tx) {
            final d = t['date'].toString().substring(0, 10);
            final sign = t['type'] == 'وارد' ? 1 : -1;
            byDay[d] = (byDay[d] ?? 0) + sign * _num(t['amount']);
          }
          rows.addAll(byDay.entries
              .map<Map<String, dynamic>>(
                  (e) => {'التاريخ': e.key, 'صافي التدفق': e.value})
              .toList()
            ..sort((a, b) =>
                a['التاريخ'].toString().compareTo(b['التاريخ'].toString())));
          summary = {
            'صافي التدفق':
                rows.fold<double>(0.0, (s, r) => s + _num(r['صافي التدفق'])),
            'متوسط التدفق اليومي': rows.isEmpty
                ? 0
                : rows.fold<double>(0.0, (s, r) => s + _num(r['صافي التدفق'])) /
                    rows.length,
          };
          break;

        case 2:
          final cats = <String, double>{};
          for (final t in tx.where((e) => e['type'] == 'صادر')) {
            final c = t['category']?.toString() ?? 'عام';
            cats[c] = (cats[c] ?? 0) + _num(t['amount']);
          }

          // ✅ إجمالي كل المصروفات (شامل بضاعة وأرباح) لحساب النسب في الجدول
          final totalAllExpenses =
              cats.values.fold<double>(0.0, (s, v) => s + v);

          // ✅ إجمالي المصروفات بدون بضاعة وأرباح
          final totalExpensesWithoutGoodsAndProfit = cats.entries
              .where((e) =>
                  e.key != 'بضاعة' && e.key != 'أرباح' && e.key != 'ارباح')
              .fold<double>(0.0, (s, e) => s + e.value);

          // ✅ إجمالي النسبة = مجموع نسب الفئات المتبقية (بدون بضاعة وأرباح)
          final totalPercentWithoutGoodsAndProfit = totalAllExpenses == 0
              ? 0.0
              : (totalExpensesWithoutGoodsAndProfit / totalAllExpenses) * 100;

          // ✅ ترتيب الأعمدة: الفئة -> النسبة -> المبلغ
          rows.addAll(cats.entries
              .map<Map<String, dynamic>>((e) => {
                    'الفئة': e.key,
                    'النسبة': totalAllExpenses == 0
                        ? 0.0
                        : (e.value / totalAllExpenses) * 100,
                    'المبلغ': e.value,
                  })
              .toList()
            ..sort((a, b) => _num(b['المبلغ']).compareTo(_num(a['المبلغ']))));

          summary = {
            'إجمالي المصروفات': totalExpensesWithoutGoodsAndProfit,
            'إجمالي النسبة': totalPercentWithoutGoodsAndProfit,
          };
          break;

        case 4:
          // الأساس: فواتير المبيعات (total بعد الخصم)، فاتورة = صف واحد.
          // اليوميات دفتر إجمالي مش فواتير، فمش بتتقرأ هنا.
          final byDay = <String, double>{};
          final counts = <String, int>{};
          for (final invoice in _salesInvoices()) {
            final d = invoice['date']?.toString() ?? '';
            if (d.isEmpty) continue;
            byDay[d] = (byDay[d] ?? 0) + _num(invoice['total']);
            counts[d] = (counts[d] ?? 0) + 1;
          }
          // الصفوف مرتبة بالتاريخ تصاعدي (المفاتيح بصيغة yyyy-MM-dd)
          final days = byDay.keys.toList()..sort();
          rows.addAll(days.map((d) => {
                'التاريخ': d,
                'عدد الفواتير': counts[d] ?? 0,
                'إجمالي المبيعات': byDay[d] ?? 0,
                'متوسط الفاتورة': (byDay[d] ?? 0) / ((counts[d] ?? 1)),
              }));
          // متوسط الفترة = إجمالي الفترة ÷ إجمالي عدد الفواتير
          final periodSales = rows.fold<double>(
              0.0, (s, r) => s + _num(r['إجمالي المبيعات']));
          final invoiceCount =
              rows.fold<int>(0, (s, r) => s + _num(r['عدد الفواتير']).toInt());
          summary = {
            'متوسط قيمة الفاتورة':
                invoiceCount == 0 ? 0 : periodSales / invoiceCount,
          };
          break;

        case 5:
          final safes = <String, double>{};
          for (final t in tx) {
            final s = t['treasury']?.toString() ?? 'غير محدد';
            safes[s] = (safes[s] ?? 0) +
                (t['type'] == 'وارد' ? 1 : -1) * _num(t['amount']);
          }
          final effects = TreasuryTransferService().balanceEffects(
              widget.companyCode,
              branchCode: widget.selectedBranchCode,
              fromDate: _fromDate,
              toDate: _toDate);
          for (final entry in effects.entries) {
            safes[entry.key] = (safes[entry.key] ?? 0) + entry.value;
          }
          rows.addAll(safes.entries.map<Map<String, dynamic>>(
              (e) => {'الخزينة': e.key, 'الرصيد': e.value}));
          summary = {
            'إجمالي أرصدة الخزائن': safes.values.fold(0.0, (s, v) => s + v)
          };
          break;

        case 6:
          // آخر حركة = أقصى تاريخ (بيع، مرتجع، شراء، تحويل مخزني) لكل كود،
          // والبحث في البوكس كله مش في فترة التقرير.
          // البطيء = مفيش بيع خلال آخر 60 يوم قبل نهاية الفترة.
          final movements = _lastMovements();
          final coding = _codingItems();
          final names = <String, String>{};
          final costs = <String, double>{};
          for (final item in coding) {
            final code = item['code']?.toString() ?? '';
            if (code.isEmpty) continue;
            names[code] = item['name']?.toString() ?? code;
            costs[code] = _num(catalogPriceField(item, 'wholesale_price', 'reports'));
          }
          // كمية الجرد: مجموع آخر مستند لكل مخزن
          final quantities = <String, double>{};
          for (final doc in _latestInventoryPerStore().values) {
            final items = doc['items'];
            if (items is! List) continue;
            for (final item in items.whereType<Map>()) {
              final code = item['code']?.toString() ?? '';
              if (code.isEmpty) continue;
              quantities[code] = (quantities[code] ?? 0) + _num(item['quantity']);
              names.putIfAbsent(code, () => item['name']?.toString() ?? code);
              costs.putIfAbsent(
                  code,
                  () => _num(catalogPriceField(
                      Map<String, dynamic>.from(item),
                      'wholesale_price',
                      'reports')));
            }
          }
          // الكمية المباعة في آخر 180 يوم قبل نهاية الفترة (عمود معلوماتي).
          // شرط البطيء تحت لسه 60 يوم ومستقل عن العمود ده.
          final windowStart = _toDate.subtract(const Duration(days: 180));
          final soldWindow = <String, double>{};
          final salesBox = CachePartitions.box('sales_box');
          for (final rawList in salesBox.values) {
            if (rawList is! List) continue;
            for (final raw in rawList.whereType<Map>()) {
              if (raw['is_deleted'] == true) continue;
              if (raw['company_code']?.toString() != widget.companyCode) {
                continue;
              }
              if (!_branchOk(raw['branch_code'])) continue;
              final d = DateTime.tryParse(raw['date']?.toString() ?? '');
              if (d == null || d.isBefore(windowStart) || d.isAfter(_toDate)) {
                continue;
              }
              final items = raw['items'];
              if (items is! List) continue;
              for (final item in items.whereType<Map>()) {
                final code = item['code']?.toString() ?? '';
                if (code.isEmpty) continue;
                soldWindow[code] =
                    (soldWindow[code] ?? 0) + _num(item['quantity']);
              }
            }
          }
          String fmt(DateTime? date) =>
              date == null ? 'لا يوجد' : DateFormat('yyyy-MM-dd').format(date);
          for (final code in quantities.keys) {
            final byKind = movements[code] ?? const <String, DateTime>{};
            final lastSale = byKind['sale'];
            if (lastSale != null &&
                _toDate.difference(lastSale).inDays < 60) {
              continue; // اتباع خلال آخر 60 يوم → مش بطيء
            }
            final dates = [
              byKind['sale'],
              byKind['return'],
              byKind['purchase'],
              byKind['transfer'],
            ].whereType<DateTime>().toList()
              ..sort();
            final lastMovement = dates.isEmpty ? null : dates.last;
            final quantity = quantities[code] ?? 0;
            rows.add({
              'الكود': code,
              'الصنف': names[code] ?? code,
              'آخر بيع': fmt(lastSale),
              'آخر شراء': fmt(byKind['purchase']),
              'آخر حركة': fmt(lastMovement),
              'الكمية': quantity,
              'القيمة': quantity * (costs[code] ?? 0),
              'أيام من آخر حركة':
                  lastMovement == null ? 0 : _toDate.difference(lastMovement).inDays,
              'مباع آخر 180 يوم': soldWindow[code] ?? 0,
            });
          }
          rows.sort((a, b) => _num(b['أيام من آخر حركة'])
              .compareTo(_num(a['أيام من آخر حركة'])));
          summary = {
            'عدد الأصناف البطيئة': rows.length,
            'قيمة المخزون البطيء':
                rows.fold<double>(0.0, (s, r) => s + _num(r['القيمة'])),
          };
          break;

        case 7:
          // دقة الجرد: الرصيد النظري من الحركات (مشتريات/مبيعات/مرتجعات/
          // تحويلات فوق آخر جرد) مقابل آخر جرد فعلي — لكل مخزن، وبصف إجمالي.
          final storeNames = <String, String>{};
          final rawStores = CachePartitions.box('coding_box')
              .get('${widget.companyCode}_stores');
          if (rawStores is List) {
            for (final store in rawStores.whereType<Map>()) {
              final code = store['code']?.toString() ?? '';
              if (code.isNotEmpty) {
                storeNames[code] = store['name']?.toString() ?? code;
              }
            }
          }
          var totalTheoretical = 0.0;
          var totalActual = 0.0;
          var totalDiffValue = 0.0;
          var storesWithDiff = 0;
          for (final entry in _latestInventoryPerStore().entries) {
            final storeCode = entry.key;
            final doc = entry.value;
            final branchCode = doc['branch_code']?.toString() ?? '';
            final actualByCode = <String, double>{};
            final costByCode = <String, double>{};
            final items = doc['items'];
            if (items is List) {
              for (final item in items.whereType<Map>()) {
                final code = item['code']?.toString() ?? '';
                if (code.isEmpty) continue;
                actualByCode[code] =
                    (actualByCode[code] ?? 0) + _num(item['quantity']);
                final cost = _num(catalogPriceField(
                    Map<String, dynamic>.from(item),
                    'wholesale_price',
                    'reports'));
                if (cost > 0) costByCode[code] = cost;
              }
            }
            final theoreticalByCode = <String, double>{};
            if (branchCode.isNotEmpty && storeCode.isNotEmpty) {
              try {
                final balances = await StockBalanceService.calculateBalances(
                  companyCode: widget.companyCode,
                  branchCode: branchCode,
                  storeCode: storeCode,
                  toDate: _toDate,
                );
                for (final row in balances) {
                  final code = row['code']?.toString() ?? '';
                  if (code.isEmpty) continue;
                  theoreticalByCode[code] = _num(row['quantity']);
                  // نفس سعر الجملة اللي الخدمة حسبت به قيمة المخزون
                  final cost = _num(row['wholesalePrice']);
                  if (cost > 0) costByCode[code] = cost;
                }
              } catch (e) {
                // مخزن واحد فشل حسابه مايوقفش التقرير كله
                debugPrint('تعذر حساب الرصيد النظري للمخزن $storeCode: $e');
              }
            }
            final codes = <String>{
              ...theoreticalByCode.keys,
              ...actualByCode.keys
            };
            var theoretical = 0.0;
            var actual = 0.0;
            var diffValue = 0.0;
            var diffItems = 0;
            for (final code in codes) {
              final t = theoreticalByCode[code] ?? 0;
              final a = actualByCode[code] ?? 0;
              theoretical += t;
              actual += a;
              if ((a - t).abs() > 0.0001) {
                diffItems++;
                diffValue += (a - t) * (costByCode[code] ?? 0);
              }
            }
            final diff = actual - theoretical;
            totalTheoretical += theoretical;
            totalActual += actual;
            totalDiffValue += diffValue;
            if (diffItems > 0) storesWithDiff++;
            rows.add({
              'المخزن': storeNames[storeCode] ?? storeCode,
              'آخر جرد': doc['date']?.toString() ?? '',
              'الكمية النظرية': theoretical,
              'الكمية الفعلية': actual,
              'الفرق': diff,
              'نسبة الفرق': theoretical == 0 ? 0.0 : (diff / theoretical) * 100,
              'قيمة الفرق': diffValue,
              'أصناف بها فرق': diffItems,
            });
          }
          if (rows.isNotEmpty) {
            final totalDiff = totalActual - totalTheoretical;
            rows.add({
              'المخزن': 'الإجمالي',
              'آخر جرد': '',
              'الكمية النظرية': totalTheoretical,
              'الكمية الفعلية': totalActual,
              'الفرق': totalDiff,
              'نسبة الفرق': totalTheoretical == 0
                  ? 0.0
                  : (totalDiff / totalTheoretical) * 100,
              'قيمة الفرق': totalDiffValue,
              'أصناف بها فرق': rows.fold<int>(
                  0, (s, r) => s + _num(r['أصناف بها فرق']).toInt()),
            });
          }
          summary = {
            'عدد المخازن': rows.isEmpty ? 0 : rows.length - 1,
            'مخازن بها فروق': storesWithDiff,
            'إجمالي الفرق': totalActual - totalTheoretical,
            'قيمة الفرق': totalDiffValue,
          };
          break;

        case 8:
          final items = _inventoryItems();
          final total = items.fold(
              0.0,
              (s, i) =>
                  s +
                  _num(i['quantity']) *
                      _num(catalogPriceField(
                          Map<String, dynamic>.from(i),
                          'wholesale_price',
                          'reports')));
          var cumulative = 0.0;
          items.sort((a, b) => (_num(b['quantity']) *
                  _num(catalogPriceField(Map<String, dynamic>.from(b),
                      'wholesale_price', 'reports')))
              .compareTo(_num(a['quantity']) *
                  _num(catalogPriceField(Map<String, dynamic>.from(a),
                      'wholesale_price', 'reports'))));
          for (final i in items) {
            final value = _num(i['quantity']) *
                _num(catalogPriceField(Map<String, dynamic>.from(i),
                    'wholesale_price', 'reports'));
            cumulative += value;
            rows.add({
              'الكود': i['code'],
              'الصنف': i['name'],
              'الكمية': _num(i['quantity']),
              'قيمة الجملة': value,
              'النسبة التراكمية': total == 0 ? 0 : cumulative / total * 100,
              'ABC': total == 0
                  ? 'C'
                  : cumulative / total <= .80
                      ? 'A'
                      : cumulative / total <= .95
                          ? 'B'
                          : 'C',
            });
          }
          summary = {'إجمالي قيمة المخزون بالجملة': total};
          break;

        case 9:
          rows.addAll(_supplierRows().map((e) => {
                'المورد': e['المورد'],
                'إجمالي المشتريات': e['إجمالي المشتريات'],
                'الرصيد المستحق': e['الرصيد المستحق'],
                'عدد الفواتير': e['عدد الفواتير'],
                'آخر شراء': e['آخر شراء'],
                'نسبة السداد': e['نسبة السداد'],
                'متوسط الخصم': e['متوسط الخصم'],
                'نسبة المرتجعات': e['نسبة المرتجعات'],
                'التقييم': e['التقييم'],
              }));
          summary = {
            'عدد الموردين': rows.length,
            'طريقة التقييم':
                'سداد 40% + حداثة آخر شراء 25% + خصم 20% + مرتجعات 15%',
          };
          break;

        case 10:
          final p = _purchases();
          double discounts = 0, gross = 0;
          for (final x in p) {
            gross += _num(x['total_amount']);
            final its = x['items'];
            if (its is List)
              for (final i in its.whereType<Map>())
                discounts += _num(i['discountAmount']);
          }
          rows.add({
            'إجمالي المشتريات': gross,
            'إجمالي الخصومات المسجلة': discounts,
            'التكلفة بعد الخصم': gross - discounts
          });
          summary = {'أثر الخصم': gross == 0 ? 0 : discounts / gross * 100};
          break;

        case 11:
          final months = <int, double>{};
          for (final t in tx.where((e) => e['type'] == 'وارد')) {
            final d = DateTime.tryParse(t['date']?.toString() ?? '');
            if (d != null)
              months[d.month] = (months[d.month] ?? 0) + _num(t['amount']);
          }
          for (final e in months.entries)
            rows.add({'الشهر': e.key, 'المبيعات': e.value});
          summary = {
            'أفضل شهر': rows.isEmpty
                ? 'لا يوجد'
                : rows.reduce((a, b) =>
                    _num(a['المبيعات']) > _num(b['المبيعات']) ? a : b)['الشهر']
          };
          break;

        case 12:
          final p = _purchases();
          final byCode = <String, double>{};
          for (final x in p) {
            final its = x['items'];
            if (its is List)
              for (final i in its.whereType<Map>()) {
                final c = i['code']?.toString() ?? '';
                byCode[c] = (byCode[c] ?? 0) + _num(i['total']);
              }
          }
          final coding = _codingItems();
          for (final i in coding) {
            final c = i['code']?.toString() ?? '';
            final cost = _num(catalogPriceField(
                Map<String, dynamic>.from(i), 'wholesale_price', 'reports'));
            final sell = _num(catalogPriceField(
                Map<String, dynamic>.from(i), 'selling_price', 'reports'));
            if (c.isNotEmpty && sell > 0) {
              rows.add({
                'الكود': c,
                'الصنف': i['name'],
                'سعر الجملة': cost,
                'سعر البيع': sell,
                'الهامش المستهدف': (sell - cost) / sell * 100,
                'حجم الشراء': byCode[c] ?? 0,
              });
            }
          }
          summary = {'عدد الأصناف': rows.length};
          break;

        case 13:
          // الأساس: فواتير المبيعات — سطر الصنف داخل الفاتورة هو الوحدة
          final invoices = _salesInvoices();
          final itemNames = <String, String>{};
          final itemInvoices = <String, int>{};
          final itemQty = <String, double>{};
          final itemValue = <String, double>{};
          final pairCounts = <String, int>{};
          var totalLines = 0;
          var invoiceTotal = 0.0;
          for (final invoice in invoices) {
            invoiceTotal += _num(invoice['total']);
            final rawItems = invoice['items'];
            if (rawItems is! List) continue;
            final codes = <String>{};
            final perCode = <String, List<double>>{};
            for (final rawItem in rawItems.whereType<Map>()) {
              final code = rawItem['code']?.toString() ?? '';
              if (code.isEmpty) continue;
              totalLines++;
              codes.add(code);
              itemNames[code] ??= rawItem['name']?.toString() ?? code;
              final acc = perCode.putIfAbsent(code, () => <double>[0.0, 0.0]);
              acc[0] += _num(rawItem['quantity']);
              acc[1] += _num(rawItem['total']);
            }
            for (final entry in perCode.entries) {
              itemInvoices[entry.key] = (itemInvoices[entry.key] ?? 0) + 1;
              itemQty[entry.key] = (itemQty[entry.key] ?? 0) + entry.value[0];
              itemValue[entry.key] = (itemValue[entry.key] ?? 0) + entry.value[1];
            }
            // كل زوج أصناف ظهر مع بعض في نفس الفاتورة
            final list = codes.toList()..sort();
            for (var i = 0; i < list.length; i++) {
              for (var j = i + 1; j < list.length; j++) {
                final key = '${list[i]}|${list[j]}';
                pairCounts[key] = (pairCounts[key] ?? 0) + 1;
              }
            }
          }
          final topCodes = itemInvoices.keys.toList()
            ..sort((a, b) =>
                (itemInvoices[b] ?? 0).compareTo(itemInvoices[a] ?? 0));
          rows.addAll(topCodes.take(20).map((code) => {
                'الكود': code,
                'الصنف': itemNames[code] ?? code,
                'عدد الفواتير': itemInvoices[code] ?? 0,
                'الكمية': itemQty[code] ?? 0,
                'القيمة': itemValue[code] ?? 0,
              }));
          final topPairs = pairCounts.keys.toList()
            ..sort(
                (a, b) => (pairCounts[b] ?? 0).compareTo(pairCounts[a] ?? 0));
          final pairs = <String, dynamic>{};
          var pairIndex = 0;
          for (final key in topPairs.take(5)) {
            pairIndex++;
            final parts = key.split('|');
            final left = '${parts[0]} ${itemNames[parts[0]] ?? ''}'.trim();
            final right = '${parts[1]} ${itemNames[parts[1]] ?? ''}'.trim();
            pairs['أعلى زوج $pairIndex'] =
                '$left + $right (${pairCounts[key]})';
          }
          summary = {
            'عدد الفواتير': invoices.length,
            'عدد الأصناف': itemNames.length,
            'متوسط عدد الأصناف في الفاتورة':
                invoices.isEmpty ? 0 : totalLines / invoices.length,
            'متوسط قيمة الفاتورة':
                invoices.isEmpty ? 0 : invoiceTotal / invoices.length,
            ...pairs,
          };
          break;

        // ========== التقرير الجديد: تحليل المصروفات بالنسبة للمبيعات ==========
        // ========== التقرير الجديد: تحليل المصروفات بالنسبة للمبيعات ==========
        case 14:
          final cats = <String, double>{};
          double totalIncome = 0.0;

          for (final t in tx) {
            if (t['type'] == 'وارد') {
              totalIncome += _num(t['amount']);
            } else if (t['type'] == 'صادر') {
              final c = t['category']?.toString() ?? 'عام';
              cats[c] = (cats[c] ?? 0) + _num(t['amount']);
            }
          }

          final denominator = totalIncome == 0 ? 1.0 : totalIncome;

          // ✅ إجمالي المصروفات بدون بضاعة وأرباح
          final totalExpensesWithoutGoodsAndProfit = cats.entries
              .where((e) =>
                  e.key != 'بضاعة' && e.key != 'أرباح' && e.key != 'ارباح')
              .fold<double>(0.0, (s, e) => s + e.value);

          // ✅ ترتيب الأعمدة: الفئة -> النسبة من المبيعات -> المبلغ
          rows.addAll(cats.entries
              .map<Map<String, dynamic>>((e) => {
                    'الفئة': e.key,
                    'النسبة من المبيعات': (e.value / denominator) * 100,
                    'المبلغ': e.value,
                  })
              .toList()
            ..sort((a, b) => _num(b['المبلغ']).compareTo(_num(a['المبلغ']))));

          summary = {
            'إجمالي المبيعات': totalIncome,
            'إجمالي المصروفات': totalExpensesWithoutGoodsAndProfit,
            'نسبة المصروفات للمبيعات': totalIncome == 0
                ? 0
                : (totalExpensesWithoutGoodsAndProfit / totalIncome) * 100,
          };
          break;

        // ========== التقرير الجديد: صافي ربح الفترة ==========
        // ========== التقرير الجديد: صافي ربح الفترة ==========
        case 15:
          final from = DateTime(_fromDate.year, _fromDate.month, _fromDate.day);
          final to = DateTime(_toDate.year, _toDate.month, _toDate.day);

          // =========================================================
          // 1) حساب مبيعات وأرباح الفترة
          // =========================================================
          double totalSales = 0.0; // إجمالي المبيعات
          double totalProfits = 0.0; // الأرباح الموزّعة (تصنيف أرباح)
          double periodIncome = 0.0;
          double periodExpenses = 0.0;

          final salesCategories = <String>{};
          for (final t in tx) {
            final amt = _num(t['amount']);
            if (t['type'] == 'وارد') {
              periodIncome += amt;
              final category = t['category']?.toString().trim() ?? '';
              if (_isSalesCategory(category)) {
                totalSales += amt;
                if (category.isNotEmpty) salesCategories.add(category);
              }
            } else if (t['type'] == 'صادر') {
              periodExpenses += amt;
              final c = t['category']?.toString() ?? '';
              if (c == 'أرباح' || c == 'ارباح') {
                totalProfits += amt;
              }
            }
          }
          final currentCash = periodIncome - periodExpenses;

          // =========================================================
          // 2) حساب الحركات قبل بداية الفترة (للحصول على الرصيد السابق)
          // =========================================================
          final previousTx = _transactions(before: from);
          double previousIncome = 0.0;
          double previousExpenses = 0.0;
          for (final t in previousTx) {
            final amt = _num(t['amount']);
            if (t['type'] == 'وارد')
              previousIncome += amt;
            else if (t['type'] == 'صادر') previousExpenses += amt;
          }
          final previousCash = previousIncome - previousExpenses;

          // =========================================================
          // 3) قيمة المخزون بداية ونهاية الفترة
          // =========================================================
          final startInvValue = await _inventoryValueAt(
            from.subtract(const Duration(days: 1)),
          );
          final endInvValue = await _inventoryValueAt(to);

          // =========================================================
          // 4) أرصدة الموردين بداية ونهاية الفترة
          // =========================================================
          final currentSupplierBalance = await _supplierBalanceAt(to);
          final previousSupplierBalance = await _supplierBalanceAt(
            from.subtract(const Duration(days: 1)),
          );

          // =========================================================
          // 5) صافي الجرد (الحالي والسابق) وصافي الأرباح
          // =========================================================
          final currentNet = endInvValue + currentCash - currentSupplierBalance;
          final previousNet =
              startInvValue + previousCash - previousSupplierBalance;
          final netProfit = currentNet - previousNet;

          // =========================================================
          // 6) زيادة الجرد = المتبقي بعد توزيع الأرباح
          //    (نفس منطق التقرير الموسع: صافي الأرباح - الأرباح الموزعة)
          // =========================================================
          final inventoryIncrease = netProfit - totalProfits;

          // =========================================================
          // 7) إجمالي الأرباح = الأرباح الموزعة + زيادة الجرد
          //    (= صافي الأرباح)
          // =========================================================
          final totalProfit = totalProfits + inventoryIncrease;

          // =========================================================
          // 8) النسب من إجمالي المبيعات
          // =========================================================
          final profitPercentOfSales =
              totalSales == 0 ? 0.0 : (totalProfit / totalSales) * 100;

          // =========================================================
          // 9) بناء الصفوف: النسبة لكل بند = قيمة البند ÷ إجمالي المبيعات
          // =========================================================
          double percentOfSales(double value) =>
              totalSales == 0 ? 0.0 : (value / totalSales) * 100;
          rows.add({
            'البند': 'إجمالي مبيعات الفترة',
            'القيمة': totalSales,
            'النسبة': totalSales == 0 ? 0.0 : 100.0,
          });
          rows.add({
            'البند': 'إجمالي أرباح (تصنيف أرباح)',
            'القيمة': totalProfits,
            'النسبة': percentOfSales(totalProfits),
          });
          rows.add({
            'البند': 'إجمالي زيادة الجرد',
            'القيمة': inventoryIncrease,
            'النسبة': percentOfSales(inventoryIncrease),
          });
          rows.add({
            'البند': 'إجمالي الأرباح',
            'القيمة': totalProfit,
            'النسبة': percentOfSales(totalProfit),
          });

          final salesCategoryList = salesCategories.toList()..sort();
          summary = {
            'إجمالي المبيعات': totalSales,
            'إجمالي الأرباح': totalProfit,
            'نسبة الأرباح من المبيعات': profitPercentOfSales,
            'تصنيفات المبيعات': salesCategoryList.isEmpty
                ? 'لا يوجد'
                : salesCategoryList.join('، '),
          };
          break;
      }

      _rows = _hideCostData(rows);
      _summary = _hideCostSummary(summary);
    });
  }

  // تقارير أرقامها كلها مبنية على سعر الجملة/التكلفة.
  // بتفتح بصلاحية التقرير وحدها، وأي عمود مالي فيها يختفي بدون
  // صلاحية التكلفة؛ الأسماء والكميات والعدد يفضلوا ظاهرين.
  static const Set<int> _costOnlyReportIds = {6, 7, 8, 9, 10, 12, 15};

  // يخفي أعمدة التكلفة/سعر الجملة/الهامش لمن لا يملك صلاحيتها،
  // مع إبقاء التقرير نفسه مفتوحًا حسب صلاحية التقرير وحدها.
  List<Map<String, dynamic>> _hideCostData(List<Map<String, dynamic>> rows) {
    if (PermissionsService().canViewReportCosts) return rows;
    final costOnly = _costOnlyReportIds.contains(widget.reportId);
    return rows
        .map((row) => Map<String, dynamic>.from(row)
          ..removeWhere((key, value) =>
              _isCostColumn(key) || (costOnly && _isMoneyColumn(key))))
        .toList();
  }

  // يحدد هل العمود مالي (قيمة/إجمالي/مبلغ/صافي/سعر)
  bool _isMoneyColumn(String key) {
    return key.contains('قيمة') ||
        key.contains('إجمالي') ||
        key.contains('اجمالي') ||
        key.contains('مبلغ') ||
        key.contains('صافي') ||
        key.contains('سعر');
  }

  // يخفي مفاتيح التكلفة من ملخص التقرير لمن لا يملك صلاحيتها
  Map<String, dynamic> _hideCostSummary(Map<String, dynamic> summary) {
    if (PermissionsService().canViewReportCosts) return summary;
    return Map<String, dynamic>.from(summary)
      ..removeWhere((key, value) => _isCostColumn(key));
  }

  // يحدد هل العمود تابع للتكلفة/سعر الجملة
  bool _isCostColumn(String key) {
    return key.contains('سعر الجملة') ||
        key.contains('التكلفة') ||
        key.contains('تكلفة') ||
        key.contains('الهامش') ||
        key.contains('هامش') ||
        key.contains('الربح') ||
        key.contains('أرباح');
  }

  // ============================================================
  // دورة الحياة
  // ============================================================

  // يهيّئ حالة الشاشة عند إنشائها
  @override
  void initState() {
    super.initState();
    _fromDate = widget.fromDate;
    _toDate = widget.toDate;
    if (widget.reportId == 5 &&
        CachePartitions.isBoxOpen(TreasuryTransferService.effectsBox)) {
      _treasuryEffectsSubscription =
          CachePartitions.box(TreasuryTransferService.effectsBox)
              .watch()
              .listen((_) {
        if (mounted)
          _buildReport().then((_) {
            if (mounted) setState(() {});
          });
      });
    }
    // _buildReport().then((_) { if (mounted) setState(() { _loading = false; }); });
    _buildReport().then((_) {
      if (mounted) setState(() => _loading = false);
    });
  }

  // يحرّر الموارد المستخدمة عند إغلاق الشاشة
  @override
  void dispose() {
    _treasuryEffectsSubscription?.cancel();
    super.dispose();
  }

  // ============================================================
  // دوال اختيار التاريخ
  // ============================================================

  // يفتح نافذة اختيار التاريخ
  Future<void> _selectDate(BuildContext context, bool isFrom) async {
    return CachePartitions.run(() async {
      final picked = await showDatePicker(
        context: context,
        initialDate: isFrom ? _fromDate : _toDate,
        firstDate: DateTime(2020),
        lastDate: DateTime(2030),
        builder: (context, child) => Theme(
          data: Theme.of(context).copyWith(
            colorScheme: const ColorScheme.dark(
              primary: AppTheme.datePickerPrimary,
              onPrimary: AppTheme.datePickerOnPrimary,
              surface: AppTheme.datePickerSurface,
              onSurface: AppTheme.datePickerOnSurface,
            ),
          ),
          child: child!,
        ),
      );
      if (picked != null) {
        setState(() {
          if (isFrom) {
            _fromDate = picked;
            if (_toDate.isBefore(_fromDate)) _toDate = _fromDate;
          } else {
            _toDate = picked;
            if (_fromDate.isAfter(_toDate)) _fromDate = _toDate;
          }
        });
        _buildReport(); // ← غيّرها إلى:
        await _buildReport();
        if (mounted) setState(() {});
      }
    });
  }

  // يبني زر اختيار تاريخ
  Widget _dateButton(String label, DateTime date, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(15),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 10),
        decoration: BoxDecoration(
          color: GlassStyle.fill05For(context),
          borderRadius: BorderRadius.circular(15),
          border: Border.all(color: GlassStyle.line20For(context)),
        ),
        child: Column(
          children: [
            Text(label,
                style: TextStyle(
                    color: AppTheme.textSoftFor(context),
                    fontSize: 12,
                    fontFamily: 'Cairo')),
            const SizedBox(height: 4),
            Text(DateFormat('yyyy-MM-dd').format(date),
                style: TextStyle(
                    color: AppTheme.textMainFor(context),
                    fontSize: 14,
                    fontWeight: FontWeight.bold)),
          ],
        ),
      ),
    );
  }

  // ============================================================
  // دوال التصدير (مع إضافة اسم الشركة والفرع)
  // ============================================================

  // يصدّر البيانات إلى ملف Excel
  Future<void> _exportExcel() async {
    return CachePartitions.run(() async {
      final companyName = await _getCompanyName();
      final branchName = _getBranchName(widget.selectedBranchCode);
      final period =
          'من ${DateFormat('yyyy-MM-dd').format(_fromDate)} إلى ${DateFormat('yyyy-MM-dd').format(_toDate)}';

      final formattedRows = _rows.map((row) {
        final newRow = <String, dynamic>{};
        for (final entry in row.entries) {
          final key = entry.key;
          final value = entry.value;
          if (value is num) {
            newRow[key] = _formatCell(key, value);
          } else {
            newRow[key] = value;
          }
        }
        return newRow;
      }).toList();

      final formattedSummary = <String, dynamic>{};
      for (final entry in _summary.entries) {
        final key = entry.key;
        final value = entry.value;
        if (value is num) {
          formattedSummary[key] = _formatCell(key, value);
        } else {
          formattedSummary[key] = value;
        }
      }

      await ExportService.exportToExcel(
        formattedRows,
        _title,
        _rows.isEmpty ? [] : _rows.first.keys.toList(),
        _rows.isEmpty ? [] : _rows.first.keys.toList(),
        companyName: companyName,
        branchName: branchName,
        period: period,
        summary: formattedSummary,
      );
    });
  }

  // يصدّر التقرير إلى ملف PDF
  Future<void> _exportPdf() async {
    return CachePartitions.run(() async {
      final companyName = await _getCompanyName();
      final branchName = _getBranchName(widget.selectedBranchCode);
      final period =
          'من ${DateFormat('yyyy-MM-dd').format(_fromDate)} إلى ${DateFormat('yyyy-MM-dd').format(_toDate)}';

      // تحويل الصفوف إلى نصوص منسقة للتصدير (للأرقام فقط)
      final formattedRows = _rows.map((row) {
        final newRow = <String, dynamic>{};
        for (final entry in row.entries) {
          final key = entry.key;
          final value = entry.value;
          if (value is num) {
            newRow[key] = _formatCell(key, value);
          } else {
            newRow[key] = value;
          }
        }
        return newRow;
      }).toList();

      // تحويل الملخص إلى نصوص منسقة
      final formattedSummary = <String, dynamic>{};
      for (final entry in _summary.entries) {
        final key = entry.key;
        final value = entry.value;
        if (value is num) {
          formattedSummary[key] = _formatCell(key, value);
        } else {
          formattedSummary[key] = value;
        }
      }

      await ExportService.exportToPDF(
        data: formattedRows,
        title: _title,
        headers: _rows.isEmpty ? [] : _rows.first.keys.toList(),
        keys: _rows.isEmpty ? [] : _rows.first.keys.toList(),
        companyName: companyName,
        branchName: branchName,
        period: period,
        summary: formattedSummary,
      );
    });
  }

  // ============================================================
  // بناء الواجهة
  // ============================================================

  // يبني واجهة العنصر ويعيد شجرة العناصر
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_title, style: const TextStyle(fontFamily: 'Cairo')),
        backgroundColor: AppTheme.appBarBg,
        elevation: 0,
        actions: [
          PageRefreshButton(
            companyCode: widget.companyCode,
            localOnly: true,
            onRefreshed: () async { if (mounted) setState(() {}); },
          ),
          if (PermissionsService().canShareReports)
            PopupMenuButton<String>(
              icon: Icon(Icons.share, color: AppTheme.accentFor(context)),
              onSelected: (value) {
                if (value == 'excel') _exportExcel();
                if (value == 'pdf') _exportPdf();
              },
              itemBuilder: (context) => [
                PopupMenuItem(
                  value: 'excel',
                  child: Row(
                    children: [
                      Icon(Icons.table_chart,
                          color: AppTheme.successFor(context)),
                      SizedBox(width: 8),
                      Text('Excel'),
                    ],
                  ),
                ),
                PopupMenuItem(
                  value: 'pdf',
                  child: Row(
                    children: [
                      Icon(Icons.picture_as_pdf,
                          color: AppTheme.dangerFor(context)),
                      SizedBox(width: 8),
                      Text('PDF'),
                    ],
                  ),
                ),
              ],
            ),
        ],
      ),
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: AppTheme.dashGradientMain(context),
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : Column(
                    children: [
                      // أزرار اختيار التاريخ
                      Row(
                        children: [
                          Expanded(
                              child: _dateButton("من", _fromDate,
                                  () => _selectDate(context, true))),
                          const SizedBox(width: 10),
                          Expanded(
                              child: _dateButton("إلى", _toDate,
                                  () => _selectDate(context, false))),
                        ],
                      ),
                      const SizedBox(height: 8),
                      // معلومات الفرع والفترة مع اسم الشركة
                      GlassCard(
                        child: Padding(
                          padding: const EdgeInsets.all(10),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    FutureBuilder<String>(
                                      future: _getCompanyName(),
                                      builder: (ctx, snapshot) {
                                        final name =
                                            snapshot.data ?? widget.companyCode;
                                        return Text(
                                          name,
                                          style: TextStyle(
                                              color:
                                                  AppTheme.textMainFor(context),
                                              fontFamily: 'Cairo',
                                              fontSize: 14,
                                              fontWeight: FontWeight.bold),
                                        );
                                      },
                                    ),
                                    Text(
                                      'من ${DateFormat('yyyy-MM-dd').format(_fromDate)} إلى ${DateFormat('yyyy-MM-dd').format(_toDate)}',
                                      style: TextStyle(
                                          color: AppTheme.textSoftFor(context),
                                          fontFamily: 'Cairo',
                                          fontSize: 12),
                                    ),
                                  ],
                                ),
                              ),
                              Text(
                                'الفرع: ${_getBranchName(widget.selectedBranchCode)}',
                                style: TextStyle(
                                    color: AppTheme.accentFor(context),
                                    fontFamily: 'Cairo'),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      // جدول التقرير
                      Expanded(
                        child: GlassCard(
                          child: _rows.isEmpty
                              ? Center(
                                  child: Text(
                                    'لا توجد بيانات كافية للفترة المحددة',
                                    style: TextStyle(
                                        color: AppTheme.textSoftFor(context),
                                        fontFamily: 'Cairo'),
                                  ),
                                )
                              : SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  child: SingleChildScrollView(
                                    child: DataTable(
                                      headingRowColor: WidgetStateProperty.all(
                                          GlassStyle.fill10For(context)),
                                      columns: _rows.first.keys
                                          .map((k) => DataColumn(
                                                label: Text(
                                                  k,
                                                  style: TextStyle(
                                                      color: AppTheme.accentFor(
                                                          context),
                                                      fontFamily: 'Cairo'),
                                                ),
                                              ))
                                          .toList(),
                                      rows: _rows
                                          .map(
                                            (r) => DataRow(
                                              cells: r.entries.map(
                                                (entry) {
                                                  final key = entry.key;
                                                  final value = entry.value;
                                                  String displayText;
                                                  if (value is num) {
                                                    displayText =
                                                        _formatCell(key, value);
                                                  } else {
                                                    displayText =
                                                        value.toString();
                                                  }
                                                  return DataCell(
                                                    Text(
                                                      displayText,
                                                      style: TextStyle(
                                                          color: AppTheme
                                                              .textSoftFor(
                                                                  context),
                                                          fontFamily: 'Cairo'),
                                                    ),
                                                  );
                                                },
                                              ).toList(),
                                            ),
                                          )
                                          .toList(),
                                    ),
                                  ),
                                ),
                        ),
                      ),
                      // الإجماليات
                      if (_summary.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: _summary.entries.map(
                              (e) {
                                final key = e.key;
                                final value = e.value;
                                String displayText;
                                if (value is num) {
                                  displayText = _formatCell(key, value);
                                } else {
                                  displayText = value.toString();
                                }
                                return Container(
                                  padding: const EdgeInsets.all(8),
                                  decoration: BoxDecoration(
                                    color: GlassStyle.fill06For(context),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    '$key: $displayText',
                                    style: TextStyle(
                                        color: AppTheme.warningFor(context),
                                        fontFamily: 'Cairo'),
                                  ),
                                );
                              },
                            ).toList(),
                          ),
                        ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}
