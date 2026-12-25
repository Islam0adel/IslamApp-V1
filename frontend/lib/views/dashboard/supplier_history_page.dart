// frontend/lib/views/dashboard/supplier_history_page.dart
import 'dart:async';

import '../../services/cache_partitions.dart';

import '../widgets/glass_dropdown.dart';
import 'package:flutter/material.dart';
import '../../core/theme.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../services/supplier_service.dart';
import '../../models/supplier_transaction_model.dart';
import '../../views/widgets/glass_card.dart';
import '../../services/item_price.dart';
import '../../services/permissions_service.dart';
import '../../services/export_service.dart';
import '../../services/notification_focus.dart';
import 'supplier_page.dart';

// ============================================================
// صفحة معاينة المشتريات
// ============================================================

// صفحة سجل الموردين
class SupplierHistoryPage extends StatefulWidget {
  final String companyCode;
  final String? selectedBranchCode;
  final String? userName;

  // العنصر المطلوب إظهاره والوميض عليه عند الفتح من إشعار (اختياري)
  final NotificationFocus? focus;

  const SupplierHistoryPage({
    super.key,
    required this.companyCode,
    this.selectedBranchCode,
    this.userName,
    this.focus,
  });

  // ينشئ كائن الحالة المرتبط بهذا العنصر
  @override
  State<SupplierHistoryPage> createState() => _SupplierHistoryPageState();
}

// حالة الويدجت SupplierHistoryPage: تدير بيانات الشاشة وتفاعلاتها
class _SupplierHistoryPageState extends State<SupplierHistoryPage> {
  final SupplierService _supplierService = SupplierService();

  // التحكم في الانتقال إلى عنصر الإشعار والوميض عليه
  late final FocusController _focusCtl = FocusController(widget.focus);

  // يوسّع نطاق التاريخ ليشمل عنصر الإشعار
  void _widenForFocus() {
    final f = widget.focus;
    if (f == null) return;
    final rec =
        NotificationFocus.findRecord(f.section, f.entityId, widget.companyCode);
    final d = DateTime.tryParse((rec?['date'] ?? f.date).toString());
    if (d == null) return;
    final day = DateTime(d.year, d.month, d.day);
    if (day.isBefore(DateTime(_fromDate.year, _fromDate.month, _fromDate.day))) {
      _fromDate = day;
    }
    if (day.isAfter(DateTime(_toDate.year, _toDate.month, _toDate.day))) {
      _toDate = day;
    }
  }

  // هل هذا الأذن هو هدف الإشعار؟
  bool _isFocusTarget(SupplierTransactionModel t) =>
      widget.focus != null &&
      _focusCtl.isTarget({'doc_id': t.docId, 'serial': t.serial});

  // البيانات
  List<SupplierTransactionModel> _transactions = [];
  bool _isLoading = true;
  bool _isInitializing = false;

  // الفلاتر
  String? _selectedSupplierCode = 'all';
  String? _filterStore = 'all';
  DateTime _fromDate = DateTime(DateTime.now().year, DateTime.now().month, 1);
  DateTime _toDate = DateTime.now();

  // القوائم
  List<Map<String, String>> _suppliers = [];
  List<Map<String, String>> _stores = [];

  // التفاصيل
  SupplierTransactionModel? _selectedTransaction;
  bool _showDetails = false;

  // تحديث لحظي من صندوق الموردين المحلي (بدون أي طلب شبكة)
  StreamSubscription? _supplierSub;
  Timer? _watchDebounce;

  // إجماليات الفترة
  double _totalPurchases = 0.0;
  double _totalSettlements = 0.0;
  double _supplierRemaining = 0.0;
  double _previousBalance = 0.0;
  double _totalSupplierBalance = 0.0;

  // إجماليات المشتريات والأرصدة مشتقة من أسعار الجملة: مخفية
  // لمن لا يملك حق التكلفة، وتُعرض '—' بدل أي صفر مضلل،
  // وتُحذف من التصدير والطباعة.
  // يحدد هل يمكن عرض التكلفة
  bool get _canViewCosts =>
      priceColumnVisible('purchases', 'wholesale_price');

  // مبالغ الدفعات في الشاشة دي جاية من تسويات الموردين، فبتتبع مفتاحها
  bool get _canViewSettlementAmounts =>
      PermissionsService().canViewSupplierSettlementAmounts;

  // يهيّئ حالة الشاشة عند إنشائها
  @override
  void initState() {
    super.initState();
    _selectedSupplierCode = 'all';
    _filterStore = 'all';
    // أي تغيير في صندوق الموردين (من WebSocket أو مزامنة خلفية) يعيد التحميل من المحلي
    _supplierSub = CachePartitions.box('supplier_box').watch().listen((_) {
      _watchDebounce?.cancel();
      _watchDebounce = Timer(const Duration(milliseconds: 300), () {
        if (!mounted) return;
        if (_isLoading || _isInitializing || _showDetails) return;
        // لا إعادة تحميل فوق حوار أو شاشة مفتوحة
        if (ModalRoute.of(context)?.isCurrent != true) return;
        _loadData();
      });
    });
    _widenForFocus();
    _initialize();
  }

  // ==========================================================
  // الفروع
  // ==========================================================

  // يحدد هل الفروع كلها محددة
  bool get _isAllBranches {
    final code = widget.selectedBranchCode?.trim();
    return code == null ||
        code.isEmpty ||
        code == 'all' ||
        code == 'الكل' ||
        code == 'كل الفروع';
  }

  // يعيد رمز الفرع الفعلي
  String? get _effectiveBranchCode =>
      _isAllBranches ? null : widget.selectedBranchCode;

  // ==========================================================
  // التهيئة
  // ==========================================================

  // يهيّئ البيانات والصلاحيات
  Future<void> _initialize() async {
    return CachePartitions.run(() async {
      if (_isInitializing) return;
      _isInitializing = true;

      await _loadDropdowns();
      await _loadData();

      if (!mounted) return;

      setState(() {
        _isLoading = false;
        _isInitializing = false;
      });
    });
  }

  // ==========================================================
  // تحميل القوائم
  // ==========================================================

  // يحمّل خيارات القوائم المنسدلة
  Future<void> _loadDropdowns() async {
    return CachePartitions.run(() async {
      final box = CachePartitions.box('coding_box');

      _suppliers = [
        {'code': 'all', 'name': 'كل الموردين'}
      ];
      final suppliers =
          box.get('${widget.companyCode}_suppliers') as List? ?? [];

      for (final item in suppliers) {
        if (item is! Map) continue;

        final code = item['code']?.toString() ?? '';
        final name = item['name']?.toString() ?? '';

        if (code.isEmpty || name.isEmpty) continue;
        _suppliers.add({'code': code, 'name': name});
      }

      _stores = [
        {'code': 'all', 'name': 'كل المخازن'}
      ];
      final stores = box.get('${widget.companyCode}_stores') as List? ?? [];

      for (final item in stores) {
        if (item is! Map) continue;

        final code = item['code']?.toString() ?? '';
        final name = item['name']?.toString() ?? '';

        if (code.isEmpty || name.isEmpty) continue;
        _stores.add({'code': code, 'name': name});
      }

      if (mounted) setState(() {});
    });
  }

  // ==========================================================
  // تحميل بيانات المشتريات
  // ==========================================================

  // يحمّل بيانات الشاشة
  Future<void> _loadData() async {
    return CachePartitions.run(() async {
      if (mounted) setState(() => _isLoading = true);

      try {
        String? supplierName;
        if (_selectedSupplierCode != null && _selectedSupplierCode != 'all') {
          final found = _suppliers.firstWhere(
            (s) => s['code'] == _selectedSupplierCode,
            orElse: () => {},
          );
          supplierName = found['name'];
        }

        final startDate = DateFormat('yyyy-MM-dd').format(_fromDate);
        final endDate = DateFormat('yyyy-MM-dd').format(_toDate);

        // ==========================================================
        // 1) مشتريات الفترة
        // ==========================================================

        final transactions = await _supplierService.getSupplierTransactions(
          companyCode: widget.companyCode,
          branchCode: _effectiveBranchCode,
          supplierName: supplierName,
          startDate: startDate,
          endDate: endDate,
        );

        List<SupplierTransactionModel> filtered = transactions;
        if (_filterStore != null && _filterStore != 'all') {
          filtered =
              filtered.where((t) => t.storeCode == _filterStore).toList();
        }

        filtered.sort((a, b) {
          final dateCompare = b.date.compareTo(a.date);
          if (dateCompare != 0) return dateCompare;
          return b.serial.compareTo(a.serial);
        });

        final purchasesTotal = filtered.fold<double>(
          0.0,
          (sum, item) => sum + item.totalAmount,
        );

        // ==========================================================
        // 2) تسويات الفترة (من _fromDate إلى _toDate)
        // ==========================================================

        final settlementTotal = await _calculateSettlementTotal(
          supplierName: supplierName,
          startDate: _fromDate,
          endDate: _toDate,
        );

        // ==========================================================
        // 3) الرصيد السابق (قبل _fromDate)
        // ==========================================================

        final previousPurchases =
            await _supplierService.getSupplierTransactions(
          companyCode: widget.companyCode,
          branchCode: _effectiveBranchCode,
          supplierName: supplierName,
          startDate: null,
          endDate: DateFormat('yyyy-MM-dd')
              .format(_fromDate.subtract(const Duration(days: 1))),
        );

        double prevPurchasesTotal = previousPurchases.fold<double>(
            0.0, (sum, item) => sum + item.totalAmount);

        // حساب تسويات الرصيد السابق (بدون حد أدنى)
        double prevSettlementsTotal = await _calculateSettlementTotal(
          supplierName: supplierName,
          // startDate غير موجود -> جميع التسويات قبل endDate
          endDate: _fromDate.subtract(const Duration(days: 1)),
        );

        // ==========================================================
        // 4) حساب الإجماليات
        // ==========================================================

        final remaining = purchasesTotal - settlementTotal;
        final previousBalance = prevPurchasesTotal - prevSettlementsTotal;
        final totalBalance = previousBalance + remaining;

        if (!mounted) return;

        setState(() {
          _transactions = filtered;
          _totalPurchases = purchasesTotal;
          _totalSettlements = settlementTotal;
          _supplierRemaining = remaining;
          _previousBalance = previousBalance;
          _totalSupplierBalance = totalBalance;
          _isLoading = false;
        });
      } catch (e) {
        print('❌ خطأ في تحميل حركات الموردين: $e');
        if (!mounted) return;
        setState(() {
          _transactions = [];
          _totalPurchases = 0.0;
          _totalSettlements = 0.0;
          _supplierRemaining = 0.0;
          _previousBalance = 0.0;
          _totalSupplierBalance = 0.0;
          _isLoading = false;
        });
      }
    });
  }

  // ==========================================================
  // حساب إجمالي تسويات المورد
  // ==========================================================

  // يحسب إجمالي التسويات
  Future<double> _calculateSettlementTotal({
    String? supplierName,
    DateTime? startDate,
    DateTime? endDate,
  }) async {
    return CachePartitions.run(() async {
      double total = 0.0;
      final box = CachePartitions.box('supplier_settlement_box');

      final endDateStr = endDate != null
          ? DateFormat('yyyy-MM-dd').format(endDate)
          : DateFormat('yyyy-MM-dd').format(_toDate);

      final startDateStr = startDate != null
          ? DateFormat('yyyy-MM-dd').format(startDate)
          : null; // بدون حد أدنى -> جميع التسويات قبل endDate

      for (final key in box.keys) {
        final raw = box.get(key);
        if (raw is! List) continue;

        for (final item in raw) {
          if (item is! Map) continue;

          final map = Map<String, dynamic>.from(item);

          if (map['is_deleted'] == true) continue;
          if (map['company_code']?.toString() != widget.companyCode) continue;

          if (!_isAllBranches &&
              map['branch_code']?.toString() != widget.selectedBranchCode) {
            continue;
          }

          if (supplierName != null &&
              map['supplier_name']?.toString() != supplierName) {
            continue;
          }

          final date = map['date']?.toString() ?? '';
          if (date.isEmpty) continue;

          // التحقق من الحد الأدنى (إن وُجد)
          if (startDateStr != null && date.compareTo(startDateStr) < 0)
            continue;
          // التحقق من الحد الأعلى
          if (date.compareTo(endDateStr) > 0) continue;

          total += _toDouble(map['amount']);
        }
      }

      return total;
    });
  }

  // ==========================================================
  // أسماء البيانات
  // ==========================================================

  // يعيد اسم المخزن من الكود
  String _getStoreName(String? code) {
    if (code == null || code == 'all') return 'كل المخازن';

    final found = _stores.firstWhere(
      (s) => s['code'] == code,
      orElse: () => {},
    );

    return found['name'] ?? code;
  }

  // يعيد اسم الفرع من الكود
  String _getBranchName(String? codeOrName) {
    if (codeOrName == null ||
        codeOrName.isEmpty ||
        codeOrName == 'all' ||
        codeOrName == 'الكل' ||
        codeOrName == 'كل الفروع') {
      return 'كل الفروع';
    }

    final box = CachePartitions.box('coding_box');
    final raw = box.get('${widget.companyCode}_branches', defaultValue: []);

    if (raw is List) {
      for (final item in raw) {
        if (item is! Map) continue;

        if (item['code']?.toString() == codeOrName ||
            item['name']?.toString() == codeOrName) {
          return item['name']?.toString() ?? codeOrName;
        }
      }
    }

    return codeOrName;
  }

  // يعيد اسم الشركة من الكود
  Future<String> _getCompanyName() async {
    return CachePartitions.run(() async {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString('company_name') ?? 'شركتي';
    });
  }

  // يحوّل قيمة ديناميكية إلى عدد عشري بأمان
  double _toDouble(dynamic value) {
    if (value is num) return value.toDouble();
    return double.tryParse(value?.toString() ?? '0') ?? 0.0;
  }

  // ينسّق المبلغ كعملة للعرض
  String _formatCurrency(double amount) =>
      NumberFormat('#,##0.00', 'en_US').format(amount);

  // ==========================================================
  // التفاصيل والتنقل
  // ==========================================================

  // يعرض تفاصيل الحركة
  void _showTransactionDetails(SupplierTransactionModel model) {
    setState(() {
      _selectedTransaction = model;
      _showDetails = true;
    });
  }

  // يعود إلى القائمة
  void _goBackToList() {
    setState(() {
      _showDetails = false;
      _selectedTransaction = null;
    });
  }

  // يفتح الحركة للتعديل
  void _editTransaction(SupplierTransactionModel model) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (c) => SupplierPage(
          companyCode: widget.companyCode,
          selectedBranchCode: model.branchCode,
          userName: widget.userName,
          editItem: model,
        ),
      ),
    ).then((_) => _loadData());
  }

  // يطلب تأكيد الحذف ثم ينفذه
  void _confirmDelete(SupplierTransactionModel model) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.dialogBackground(context),
        title: Text(
          'تأكيد الحذف',
          style: TextStyle(
              color: AppTheme.textMainFor(context), fontFamily: 'Cairo'),
        ),
        content: Text(
          'هل أنت متأكد من حذف فاتورة المورد رقم ${model.serial}؟',
          style: TextStyle(
              color: AppTheme.textSoftFor(context), fontFamily: 'Cairo'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('إلغاء',
                style: TextStyle(
                    color: AppTheme.textMainFor(context), fontFamily: 'Cairo')),
          ),
          TextButton(
            onPressed: () async {
              return CachePartitions.run(() async {
                Navigator.pop(ctx);

                if (model.docId == null) {
                  _showSnackBar('رقم الحركة غير موجود',
                      AppTheme.dangerStrongFor(context));
                  return;
                }

                final deleted =
                    await _supplierService.deleteSupplierTransaction(
                  widget.companyCode,
                  model.docId!,
                );

                if (deleted) {
                  _showSnackBar('تم حذف الفاتورة بنجاح',
                      AppTheme.successStrongFor(context));
                  await _loadData();
                } else {
                  _showSnackBar(
                      'فشل حذف الفاتورة', AppTheme.dangerStrongFor(context));
                }
              });
            },
            child: Text('حذف',
                style: TextStyle(
                    color: AppTheme.dangerStrongFor(context),
                    fontFamily: 'Cairo')),
          ),
        ],
      ),
    );
  }

  // ==========================================================
  // التصدير العام
  // ==========================================================

  // يصدّر البيانات إلى ملف Excel
  Future<void> _exportExcel() async {
    return CachePartitions.run(() async {
      if (_transactions.isEmpty) {
        _showSnackBar(
            'لا توجد بيانات للتصدير', AppTheme.warningOrangeFor(context));
        return;
      }

      try {
        final companyName = await _getCompanyName();
        final branchName = _isAllBranches
            ? 'كل الفروع'
            : _getBranchName(widget.selectedBranchCode);
        final period =
            '${DateFormat('yyyy-MM-dd').format(_fromDate)} إلى ${DateFormat('yyyy-MM-dd').format(_toDate)}';

        final data = _transactions
            .map((t) => {
                  'رقم الإذن': t.serial,
                  'التاريخ': t.date,
                  'الفرع': _getBranchName(t.branchCode),
                  'المورد': t.supplierName,
                  'المخزن': _getStoreName(t.storeCode),
                  if (_canViewCosts) 'إجمالي الفاتورة': t.totalAmount,
                  'عدد الأصناف': t.items.length,
                  'إضافة للمخزن': t.isAddToStore ? 'نعم' : 'لا',
                  'الموظف': t.employee,
                })
            .toList();

        final headers = [
          'رقم الإذن',
          'التاريخ',
          'الفرع',
          'المورد',
          'المخزن',
          if (_canViewCosts) 'إجمالي الفاتورة',
          'عدد الأصناف',
          'إضافة للمخزن',
          'الموظف',
        ];

        await ExportService.exportToExcel(
          data,
          'تقرير المشتريات',
          headers,
          headers,
          companyName: companyName,
          branchName: branchName,
          period: period,
          supplierName: _selectedSupplierCode == 'all'
              ? null
              : _getSupplierName(_selectedSupplierCode),
          summary: {
            if (_canViewCosts) 'إجمالي المشتريات': _totalPurchases,
            if (_canViewSettlementAmounts) 'إجمالي الدفعات': _totalSettlements,
            if (_canViewCosts) 'المتبقي': _supplierRemaining,
          },
        );

        _showSnackBar(
            'تم تصدير Excel بنجاح', AppTheme.successStrongFor(context));
      } catch (e) {
        _showSnackBar('فشل التصدير: $e', AppTheme.dangerStrongFor(context));
      }
    });
  }

  // يصدّر البيانات إلى ملف PDF
  Future<void> _exportPDF() async {
    return CachePartitions.run(() async {
      if (_transactions.isEmpty) {
        _showSnackBar(
            'لا توجد بيانات للتصدير', AppTheme.warningOrangeFor(context));
        return;
      }

      try {
        final companyName = await _getCompanyName();
        final branchName = _isAllBranches
            ? 'كل الفروع'
            : _getBranchName(widget.selectedBranchCode);
        final period =
            '${DateFormat('yyyy-MM-dd').format(_fromDate)} إلى ${DateFormat('yyyy-MM-dd').format(_toDate)}';

        final data = _transactions
            .map((t) => {
                  'رقم الإذن': t.serial,
                  'التاريخ': t.date,
                  'الفرع': _getBranchName(t.branchCode),
                  'المورد': t.supplierName,
                  'المخزن': _getStoreName(t.storeCode),
                  if (_canViewCosts) 'إجمالي الفاتورة': t.totalAmount,
                  'عدد الأصناف': t.items.length,
                  'إضافة للمخزن': t.isAddToStore ? 'نعم' : 'لا',
                  'الموظف': t.employee,
                })
            .toList();

        final headers = [
          'رقم الإذن',
          'التاريخ',
          'الفرع',
          'المورد',
          'المخزن',
          if (_canViewCosts) 'إجمالي الفاتورة',
          'عدد الأصناف',
          'إضافة للمخزن',
          'الموظف',
        ];

        await ExportService.exportToPDF(
          data: data,
          title: 'تقرير المشتريات',
          headers: headers,
          keys: headers,
          companyName: companyName,
          branchName: branchName,
          period: period,
          supplierName: _selectedSupplierCode == 'all'
              ? null
              : _getSupplierName(_selectedSupplierCode),
          summary: {
            if (_canViewCosts) 'totalAmount': _totalPurchases,
            if (_canViewSettlementAmounts) 'إجمالي الدفعات': _totalSettlements,
            if (_canViewCosts) 'المتبقي': _supplierRemaining,
          },
          totalAmount: _canViewCosts ? _totalPurchases : null,
        );

        _showSnackBar('تم تصدير PDF بنجاح', AppTheme.successStrongFor(context));
      } catch (e) {
        _showSnackBar('فشل التصدير: $e', AppTheme.dangerStrongFor(context));
      }
    });
  }

  // يعيد اسم المورد من كوده
  String? _getSupplierName(String? code) {
    if (code == null || code == 'all') return null;

    final found = _suppliers.firstWhere(
      (s) => s['code'] == code,
      orElse: () => {},
    );

    return found['name'];
  }

  // ==========================================================
  // تصدير إذن واحد
  // ==========================================================

  // يصدّر حركة واحدة إلى Excel
  Future<void> _exportSingleExcel(SupplierTransactionModel inv) async {
    return CachePartitions.run(() async {
      try {
        final companyName = await _getCompanyName();
        final branchName = _getBranchName(inv.branchCode);

        // السعر والخصم والإجمالي بيانات جملة: لا تُصدَّر لمن لا يملك
        // مفتاح «المشتريات/عرض سعر الجملة» — نفس شرط الشاشة.
        final canCosts = _canViewCosts;
        final data = inv.items
            .map((item) => {
                  'الكود': item.code,
                  'الصنف': item.name,
                  'الكمية': item.quantity,
                  if (canCosts) 'السعر': item.price,
                  'نسبة الخصم': item.discountRate,
                  if (canCosts) 'مبلغ الخصم': item.discountAmount,
                  if (canCosts) 'الإجمالي': item.total,
                })
            .toList();

        final headers = [
          'الكود',
          'الصنف',
          'الكمية',
          if (canCosts) 'السعر',
          'نسبة الخصم',
          if (canCosts) 'مبلغ الخصم',
          if (canCosts) 'الإجمالي',
        ];

        final totalQuantity =
            inv.items.fold<double>(0.0, (sum, item) => sum + item.quantity);

        await ExportService.exportToExcel(
          data,
          'حركة_مورد_${inv.serial}_${inv.date}',
          headers,
          headers,
          companyName: companyName,
          branchName: branchName,
          storeName: _getStoreName(inv.storeCode),
          serial: inv.serial.toString(),
          date: inv.date,
          supplierName: inv.supplierName,
          employee: inv.employee,
          summary: {
            'إجمالي الكمية': totalQuantity,
            if (canCosts) 'إجمالي المشتريات': inv.totalAmount,
          },
        );

        _showSnackBar(
            'تم تصدير الإذن بنجاح', AppTheme.successStrongFor(context));
      } catch (e) {
        _showSnackBar('فشل التصدير: $e', AppTheme.dangerStrongFor(context));
      }
    });
  }

  // يصدّر حركة واحدة إلى PDF
  Future<void> _exportSinglePDF(SupplierTransactionModel inv) async {
    return CachePartitions.run(() async {
      try {
        final companyName = await _getCompanyName();
        final branchName = _getBranchName(inv.branchCode);

        // السعر والخصم والإجمالي بيانات جملة: لا تُصدَّر لمن لا يملك
        // مفتاح «المشتريات/عرض سعر الجملة» — نفس شرط الشاشة.
        final canCosts = _canViewCosts;
        final data = inv.items
            .map((item) => {
                  'الكود': item.code,
                  'الصنف': item.name,
                  'الكمية': item.quantity,
                  if (canCosts) 'السعر': item.price,
                  'نسبة الخصم': item.discountRate,
                  if (canCosts) 'مبلغ الخصم': item.discountAmount,
                  if (canCosts) 'الإجمالي': item.total,
                })
            .toList();

        final headers = [
          'الكود',
          'الصنف',
          'الكمية',
          if (canCosts) 'السعر',
          'نسبة الخصم',
          if (canCosts) 'مبلغ الخصم',
          if (canCosts) 'الإجمالي',
        ];

        final totalQuantity =
            inv.items.fold<double>(0.0, (sum, item) => sum + item.quantity);

        await ExportService.exportToPDF(
          data: data,
          title: 'حركة مورد - ${inv.supplierName}',
          headers: headers,
          keys: headers,
          companyName: companyName,
          branchName: branchName,
          storeName: _getStoreName(inv.storeCode),
          serial: inv.serial.toString(),
          date: inv.date,
          supplierName: inv.supplierName,
          employee: inv.employee,
          summary: {
            'totalQuantity': totalQuantity,
            if (canCosts) 'totalAmount': inv.totalAmount,
          },
          totalAmount: canCosts ? inv.totalAmount : null,
        );

        _showSnackBar(
            'تم تصدير الإذن بنجاح', AppTheme.successStrongFor(context));
      } catch (e) {
        _showSnackBar('فشل التصدير: $e', AppTheme.dangerStrongFor(context));
      }
    });
  }

  // ==========================================================
  // تقرير تفصيلي للمشتريات حسب المورد والفترة
  // ==========================================================

  // يعيد بيانات تقرير المورد
  List<Map<String, dynamic>> _getSupplierReportData() {
    final data = <Map<String, dynamic>>[];

    for (final transaction in _transactions) {
      for (final item in transaction.items) {
        data.add({
          'التاريخ': transaction.date,
          'رقم الإذن': transaction.serial,
          'المورد': transaction.supplierName,
          'الكود': item.code,
          'الصنف': item.name,
          'الكمية': item.quantity,
          if (_canViewCosts) 'السعر': item.price,
          if (_canViewCosts) 'الإجمالي': item.total,
        });
      }
    }

    return data;
  }

  // يصدّر تقرير أصناف المورد
  Future<void> _exportSupplierItemReport({required bool pdf}) async {
    return CachePartitions.run(() async {
      if (_transactions.isEmpty) {
        _showSnackBar(
            'لا توجد بيانات للتقرير', AppTheme.warningOrangeFor(context));
        return;
      }

      try {
        final companyName = await _getCompanyName();
        final branchName = _isAllBranches
            ? 'كل الفروع'
            : _getBranchName(widget.selectedBranchCode);
        final period =
            '${DateFormat('yyyy-MM-dd').format(_fromDate)} إلى ${DateFormat('yyyy-MM-dd').format(_toDate)}';
        final data = _getSupplierReportData();
        final headers = [
          'التاريخ',
          'رقم الإذن',
          'المورد',
          'الكود',
          'الصنف',
          'الكمية',
          if (_canViewCosts) 'السعر',
          if (_canViewCosts) 'الإجمالي',
        ];

        if (pdf) {
          await ExportService.exportToPDF(
            data: data,
            title: 'تقرير تفصيلي لمشتريات المورد',
            headers: headers,
            keys: headers,
            companyName: companyName,
            branchName: branchName,
            period: period,
            supplierName: _selectedSupplierCode == 'all'
                ? null
                : _getSupplierName(_selectedSupplierCode),
            summary: {
              if (_canViewCosts) 'إجمالي المشتريات': _totalPurchases,
              'إجمالي الدفعات': _totalSettlements,
              if (_canViewCosts) 'المتبقي للمورد': _supplierRemaining,
            },
            totalAmount: _canViewCosts ? _totalPurchases : null,
          );
        } else {
          await ExportService.exportToExcel(
            data,
            'تقرير تفصيلي لمشتريات المورد',
            headers,
            headers,
            companyName: companyName,
            branchName: branchName,
            period: period,
            supplierName: _selectedSupplierCode == 'all'
                ? null
                : _getSupplierName(_selectedSupplierCode),
            summary: {
              if (_canViewCosts) 'إجمالي المشتريات': _totalPurchases,
              'إجمالي الدفعات': _totalSettlements,
              if (_canViewCosts) 'المتبقي للمورد': _supplierRemaining,
            },
          );
        }

        _showSnackBar(pdf ? 'تم تصدير PDF بنجاح' : 'تم تصدير Excel بنجاح',
            AppTheme.successStrongFor(context));
      } catch (e) {
        _showSnackBar('فشل التصدير: $e', AppTheme.dangerStrongFor(context));
      }
    });
  }

  // يعرض تقرير أصناف المورد
  void _showSupplierItemReport() {
    final data = _getSupplierReportData();

    if (data.isEmpty) {
      _showSnackBar(
          'لا توجد بيانات للتقرير', AppTheme.warningOrangeFor(context));
      return;
    }

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.dialogBackground(context),
        title: Text(
          'تقرير مشتريات المورد',
          style: TextStyle(
              color: AppTheme.textMainFor(context), fontFamily: 'Cairo'),
        ),
        content: SizedBox(
          width: 1100,
          height: MediaQuery.of(context).size.height * 0.75,
          child: Column(
            children: [
              Row(
                children: [
                  if (_canViewCosts)
                    Expanded(
                        child: _buildSummaryBox(
                            'إجمالي المشتريات',
                            _formatCurrency(_totalPurchases),
                            AppTheme.successFor(context))),
                  const SizedBox(width: 6),
                  if (_canViewSettlementAmounts)
                    Expanded(
                        child: _buildSummaryBox(
                            'إجمالي الدفعات',
                            _formatCurrency(_totalSettlements),
                            AppTheme.dangerFor(context))),
                  const SizedBox(width: 6),
                  if (_canViewCosts)
                    Expanded(
                        child: _buildSummaryBox(
                            'المتبقي للمورد',
                            _formatCurrency(_supplierRemaining),
                            _supplierRemaining >= 0
                                ? AppTheme.accentFor(context)
                                : AppTheme.warningOrangeSoftFor(context))),
                ],
              ),
              const SizedBox(height: 8),
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SingleChildScrollView(
                    child: DataTable(
                      headingRowColor: WidgetStateProperty.all(
                          GlassStyle.fill10For(context)),
                      columns: [
                        DataColumn(
                            label: Text('التاريخ',
                                style: TextStyle(
                                    color: AppTheme.accentFor(context)))),
                        DataColumn(
                            label: Text('الإذن',
                                style: TextStyle(
                                    color: AppTheme.accentFor(context)))),
                        DataColumn(
                            label: Text('المورد',
                                style: TextStyle(
                                    color: AppTheme.accentFor(context)))),
                        DataColumn(
                            label: Text('الكود',
                                style: TextStyle(
                                    color: AppTheme.accentFor(context)))),
                        DataColumn(
                            label: Text('الصنف',
                                style: TextStyle(
                                    color: AppTheme.accentFor(context)))),
                        DataColumn(
                            label: Text('الكمية',
                                style: TextStyle(
                                    color: AppTheme.accentFor(context)))),
                        if (_canViewCosts)
                          DataColumn(
                              label: Text('السعر',
                                  style: TextStyle(
                                      color: AppTheme.successFor(context)))),
                        if (_canViewCosts)
                          DataColumn(
                              label: Text('الإجمالي',
                                  style: TextStyle(
                                      color: AppTheme.successFor(context)))),
                      ],
                      rows: data
                          .map((row) => DataRow(cells: [
                                DataCell(Text(row['التاريخ'].toString(),
                                    style: TextStyle(
                                        color: AppTheme.textSoftFor(context)))),
                                DataCell(Text(row['رقم الإذن'].toString(),
                                    style: TextStyle(
                                        color: AppTheme.textSoftFor(context)))),
                                DataCell(Text(row['المورد'].toString(),
                                    style: TextStyle(
                                        color: AppTheme.textMainFor(context)))),
                                DataCell(Text(row['الكود'].toString(),
                                    style: TextStyle(
                                        color: AppTheme.textSoftFor(context)))),
                                DataCell(Text(row['الصنف'].toString(),
                                    style: TextStyle(
                                        color: AppTheme.textMainFor(context)))),
                                DataCell(Text(row['الكمية'].toString(),
                                    style: TextStyle(
                                        color: AppTheme.textSoftFor(context)))),
                                if (_canViewCosts)
                                  DataCell(Text(
                                      _formatCurrency(_toDouble(row['السعر'])),
                                      style: TextStyle(
                                          color:
                                              AppTheme.successFor(context)))),
                                if (_canViewCosts)
                                  DataCell(Text(
                                      _formatCurrency(
                                          _toDouble(row['الإجمالي'])),
                                      style: TextStyle(
                                          color:
                                              AppTheme.successFor(context)))),
                              ]))
                          .toList(),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          if (PermissionsService().canExportSupplier)
            TextButton.icon(
              onPressed: () => _exportSupplierItemReport(pdf: false),
              icon: Icon(Icons.download, color: AppTheme.infoFor(context)),
              label: Text('Excel',
                  style: TextStyle(color: AppTheme.infoFor(context))),
            ),
          if (PermissionsService().canExportSupplier)
            TextButton.icon(
              onPressed: () => _exportSupplierItemReport(pdf: true),
              icon: Icon(Icons.picture_as_pdf,
                  color: AppTheme.dangerFor(context)),
              label: Text('PDF',
                  style: TextStyle(color: AppTheme.dangerFor(context))),
            ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('إغلاق',
                style: TextStyle(color: AppTheme.textMainFor(context))),
          ),
        ],
      ),
    );
  }

  // ==========================================================
  // SnackBar
  // ==========================================================

  // يعرض رسالة سريعة بالنص واللون المحددين
  void _showSnackBar(String message, Color color) {
    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          message,
          textAlign: TextAlign.center,
          style: const TextStyle(fontFamily: 'Cairo'),
        ),
        backgroundColor: color,
        duration: const Duration(seconds: 3),
      ),
    );
  }

  // ==========================================================
  // Build
  // ==========================================================

  // يبني واجهة العنصر ويعيد شجرة العناصر
  @override
  Widget build(BuildContext context) {
    if (!PermissionsService().canViewSupplierHistory) {
      return Scaffold(
        appBar: AppBar(
          title: Text(
            'معاينة المشتريات',
            style: TextStyle(
              color: AppTheme.textMainFor(context),
              fontFamily: 'Cairo',
            ),
          ),
          backgroundColor: AppTheme.appBarBg,
          elevation: 0,
        ),
        body: Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: AppTheme.dashGradientMain(context),
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
          child: Center(
            child: Text(
              'ليس لديك صلاحية لعرض المشتريات',
              style: TextStyle(
                color: AppTheme.textSoftFor(context),
                fontFamily: 'Cairo',
                fontSize: 16,
              ),
            ),
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(
          _showDetails ? 'تفاصيل الحركة' : 'معاينة المشتريات',
          style: TextStyle(
            color: AppTheme.textMainFor(context),
            fontFamily: 'Cairo',
          ),
        ),
        backgroundColor: AppTheme.appBarBg,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back, color: AppTheme.textMainFor(context)),
          onPressed:
              _showDetails ? _goBackToList : () => Navigator.pop(context),
        ),
        actions: [
          if (!_showDetails && PermissionsService().canExportSupplier)
            IconButton(
              icon: Icon(Icons.download, color: AppTheme.infoFor(context)),
              onPressed: _exportExcel,
              tooltip: 'تصدير Excel',
            ),
          if (!_showDetails && PermissionsService().canExportSupplier)
            IconButton(
              icon: Icon(Icons.picture_as_pdf,
                  color: AppTheme.dangerFor(context)),
              onPressed: _exportPDF,
              tooltip: 'تصدير PDF',
            ),
          if (!_showDetails && PermissionsService().canAddSupplierTransaction)
            IconButton(
              icon: Icon(Icons.assignment_return,
                  color: AppTheme.dangerFor(context)),
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (c) => SupplierPage(
                    companyCode: widget.companyCode,
                    selectedBranchCode: widget.selectedBranchCode,
                    userName: widget.userName,
                    startAsReturn: true,
                  ),
                ),
              ).then((_) => _loadData()),
              tooltip: 'فتح مرتجع',
            ),
          if (!_showDetails)
            IconButton(
              icon: Icon(Icons.summarize, color: AppTheme.accentFor(context)),
              onPressed: _showSupplierItemReport,
              tooltip: 'تقرير تفصيلي',
            ),
          if (!_showDetails)
            IconButton(
              icon: Icon(Icons.refresh, color: AppTheme.textMainFor(context)),
              onPressed: () async {
                return CachePartitions.run(() async {
                  setState(() => _isLoading = true);

                  try {
                    await _supplierService
                        .syncChangesFromServer(widget.companyCode);
                    await _loadData();
                  } catch (e) {
                    _showSnackBar(
                        'فشل التحديث: $e', AppTheme.dangerStrongFor(context));
                  } finally {
                    if (mounted) setState(() => _isLoading = false);
                  }
                });
              },
              tooltip: 'تحديث من السيرفر',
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
          child: _isLoading
              ? Center(
                  child: CircularProgressIndicator(
                      color: AppTheme.textMainFor(context)))
              : _showDetails && _selectedTransaction != null
                  ? _buildDetailsView(_selectedTransaction!)
                  : _buildListView(),
        ),
      ),
    );
  }

  // ==========================================================
  // القائمة
  // ==========================================================

  // يبني عرض القائمة
  Widget _buildListView() {
    final bool isMobile = MediaQuery.of(context).size.width < 600;

    if (_focusCtl.active) {
      _focusCtl.maybeRun(_transactions.indexWhere(_isFocusTarget),
          estimatedRowHeight: 150);
    }

    return CustomScrollView(
      controller: widget.focus == null ? null : _focusCtl.scroll,
      slivers: [
        // الفلاتر
        SliverToBoxAdapter(
          child: GlassCard(
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: isMobile
                  ? SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          SizedBox(width: 130, child: _buildSupplierFilter()),
                          const SizedBox(width: 6),
                          SizedBox(width: 130, child: _buildStoreFilter()),
                          const SizedBox(width: 6),
                          SizedBox(
                            width: 110,
                            child: _buildDatePicker(
                              label: 'من',
                              date: _fromDate,
                              onChanged: (d) {
                                if (d == null) return;
                                setState(() => _fromDate = d);
                                _loadData();
                              },
                            ),
                          ),
                          const SizedBox(width: 6),
                          SizedBox(
                            width: 110,
                            child: _buildDatePicker(
                              label: 'إلى',
                              date: _toDate,
                              onChanged: (d) {
                                if (d == null) return;
                                setState(() => _toDate = d);
                                _loadData();
                              },
                            ),
                          ),
                          IconButton(
                            icon: Icon(Icons.clear,
                                color: AppTheme.textSoftFor(context), size: 18),
                            onPressed: _clearFilters,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(),
                          ),
                        ],
                      ),
                    )
                  : Row(
                      children: [
                        Expanded(child: _buildSupplierFilter()),
                        const SizedBox(width: 12),
                        Expanded(child: _buildStoreFilter()),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _buildDatePicker(
                            label: 'من',
                            date: _fromDate,
                            onChanged: (d) {
                              if (d == null) return;
                              setState(() => _fromDate = d);
                              _loadData();
                            },
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _buildDatePicker(
                            label: 'إلى',
                            date: _toDate,
                            onChanged: (d) {
                              if (d == null) return;
                              setState(() => _toDate = d);
                              _loadData();
                            },
                          ),
                        ),
                        IconButton(
                          icon: Icon(Icons.clear,
                              color: AppTheme.textSoftFor(context)),
                          onPressed: _clearFilters,
                        ),
                      ],
                    ),
            ),
          ),
        ),
        // الإجماليات
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: _buildPeriodSummary(),
          ),
        ),
        // قائمة الأذون
        SliverList(
          delegate: SliverChildBuilderDelegate(
            (context, index) {
              if (_transactions.isEmpty) {
                return Center(
                  child: Padding(
                    padding: EdgeInsets.all(20),
                    child: Text(
                      'لا توجد مشتريات',
                      style: TextStyle(
                          color: AppTheme.textSoftFor(context),
                          fontFamily: 'Cairo'),
                    ),
                  ),
                );
              }
              final card = _buildTransactionCard(_transactions[index]);
              if (_isFocusTarget(_transactions[index])) {
                return KeyedSubtree(
                  key: _focusCtl.key,
                  child: FlashHighlight(trigger: _focusCtl.flash, child: card),
                );
              }
              return card;
            },
            childCount: _transactions.isEmpty ? 1 : _transactions.length,
          ),
        ),
      ],
    );
  }

  // ==========================================================
  // إجماليات الفترة
  // ==========================================================

  // يبني ملخص الفترة
  Widget _buildPeriodSummary() {
    // كل مربع بيتحسب لوحده؛ أي مربع مقفول بيتشال من الصف من غير ما
    // يزحزح ترتيب الباقي (قبل كده كان بياخد العناصر بالفهرس).
    final previous = _canViewCosts
        ? _buildSummaryBox('الرصيد السابق', _formatCurrency(_previousBalance),
            AppTheme.infoFor(context))
        : null;
    final purchases = _canViewCosts
        ? _buildSummaryBox('مشتريات الفترة', _formatCurrency(_totalPurchases),
            AppTheme.successFor(context))
        : null;
    final payments = _canViewSettlementAmounts
        ? _buildSummaryBox('دفعات الفترة', _formatCurrency(_totalSettlements),
            AppTheme.dangerFor(context))
        : null;
    final remaining = _canViewCosts
        ? _buildSummaryBox(
            'المتبقي',
            _formatCurrency(_supplierRemaining),
            _supplierRemaining >= 0
                ? AppTheme.accentFor(context)
                : AppTheme.warningOrangeSoftFor(context))
        : null;
    final totalBalance = _canViewCosts
        ? _buildSummaryBox('إجمالي رصيد المورد',
            _formatCurrency(_totalSupplierBalance), AppTheme.extraPurpleFor(context))
        : null;

    // نفس الترتيب القديم: (مشتريات، دفعات، المتبقي) ثم (الرصيد السابق، الإجمالي)
    final firstRow = [purchases, payments, remaining].whereType<Widget>().toList();
    final secondRow = [previous, totalBalance].whereType<Widget>().toList();
    if (firstRow.isEmpty && secondRow.isEmpty) return const SizedBox.shrink();

    return GlassCard(
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          children: [
            if (firstRow.isNotEmpty)
              Row(
                children:
                    firstRow.map((item) => Expanded(child: item)).toList(),
              ),
            if (firstRow.isNotEmpty && secondRow.isNotEmpty)
              const SizedBox(height: 8),
            if (secondRow.isNotEmpty)
              Row(
                children:
                    secondRow.map((item) => Expanded(child: item)).toList(),
              ),
          ],
        ),
      ),
    );
  }

  // يبني مربع ملخص
  Widget _buildSummaryBox(String label, String value, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.2)),
      ),
      child: Column(
        children: [
          Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: AppTheme.textMutedFor(context),
              fontSize: 9,
              fontFamily: 'Cairo',
            ),
          ),
          const SizedBox(height: 3),
          Text(
            value,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: color,
              fontSize: 12,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }

  // ==========================================================
  // بطاقة الفاتورة
  // ==========================================================

  // يبني بطاقة حركة
  Widget _buildTransactionCard(SupplierTransactionModel t) {
    return Card(
      color: GlassStyle.fill05For(context),
      margin: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => _showTransactionDetails(t),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  CircleAvatar(
                    radius: 16,
                    backgroundColor: GlassStyle.accentFill15For(context),
                    child: Text(
                      '${t.serial}',
                      style: TextStyle(
                        color: AppTheme.accentFor(context),
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          t.supplierName,
                          style: TextStyle(
                            color: AppTheme.textMainFor(context),
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Text(
                          'إذن رقم: ${t.serial}',
                          style: TextStyle(
                            color: AppTheme.accentFor(context),
                            fontSize: 10,
                            fontFamily: 'Cairo',
                          ),
                        ),
                        Text(
                          'التاريخ: ${t.date}',
                          style: TextStyle(
                            color: AppTheme.textMutedFor(context),
                            fontSize: 10,
                          ),
                        ),
                        Text(
                          'الفرع: ${_getBranchName(t.branchCode)}',
                          style: TextStyle(
                            color: AppTheme.successFor(context),
                            fontSize: 10,
                            fontFamily: 'Cairo',
                          ),
                        ),
                        Text(
                          'الموظف: ${t.employee.isEmpty ? 'غير محدد' : t.employee}',
                          style: TextStyle(
                            color: AppTheme.textHintFor(context),
                            fontSize: 10,
                            fontFamily: 'Cairo',
                          ),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: t.isAddToStore
                          ? GlassStyle.successFill15For(context)
                          : GlassStyle.neutralFill15For(context),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: t.isAddToStore
                            ? GlassStyle.successBorder30For(context)
                            : GlassStyle.neutralBorder30For(context),
                      ),
                    ),
                    child: Text(
                      t.isAddToStore ? 'مضاف للمخزن' : 'بدون إضافة',
                      style: TextStyle(
                        color: t.isAddToStore
                            ? AppTheme.successFor(context)
                            : AppTheme.neutralFor(context),
                        fontSize: 8,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: [
                  _buildInfoChip('المخزن', _getStoreName(t.storeCode),
                      AppTheme.infoFor(context), false),
                  if (_canViewCosts)
                    _buildInfoChip('الإجمالي', _formatCurrency(t.totalAmount),
                        AppTheme.successFor(context), false),
                  _buildInfoChip('الأصناف', t.items.length.toString(),
                      AppTheme.warningOrangeFor(context), false),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (PermissionsService().canEditSupplierTransaction)
                    IconButton(
                      icon: Icon(Icons.edit,
                          color: AppTheme.warningOrangeFor(context), size: 18),
                      onPressed: () => _editTransaction(t),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                    ),
                  if (PermissionsService().canDeleteSupplierTransaction)
                    IconButton(
                      icon: Icon(Icons.delete,
                          color: AppTheme.dangerStrongFor(context), size: 18),
                      onPressed: () => _confirmDelete(t),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                    ),
                  IconButton(
                    icon: Icon(Icons.arrow_forward_ios,
                        color: AppTheme.accentFor(context), size: 16),
                    onPressed: () => _showTransactionDetails(t),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ==========================================================
  // Info Chip
  // ==========================================================

  // يبني شريحة معلومات بأيقونة ونص
  Widget _buildInfoChip(
      String label, String value, Color color, bool isMobile) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.15), width: 0.5),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label,
              style: TextStyle(
                  color: AppTheme.textMutedFor(context),
                  fontSize: isMobile ? 8 : 10)),
          const SizedBox(width: 4),
          Text(value,
              style: TextStyle(
                  color: color,
                  fontSize: isMobile ? 9 : 11,
                  fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }

  // ==========================================================
  // فلتر المورد
  // ==========================================================

  // يبني مرشح المورد
  Widget _buildSupplierFilter() {
    return GlassDropdownField<String?>(
      initialValue: _selectedSupplierCode,
      dropdownColor: AppTheme.dropdownBackground(context),
      style: TextStyle(color: AppTheme.textMainFor(context), fontSize: 12),
      decoration: InputDecoration(
        labelText: 'المورد',
        labelStyle:
            TextStyle(color: AppTheme.textSoftFor(context), fontSize: 10),
        isDense: true,
        contentPadding: EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        border: OutlineInputBorder(
            borderSide: BorderSide(color: GlassStyle.line24For(context))),
        enabledBorder: OutlineInputBorder(
            borderSide: BorderSide(color: GlassStyle.line24For(context))),
        focusedBorder: OutlineInputBorder(
            borderSide: BorderSide(color: AppTheme.accentFor(context))),
      ),
      items: _suppliers
          .map(
            (s) => DropdownMenuItem<String?>(
              value: s['code'],
              child:
                  Text(s['name'] ?? '', style: const TextStyle(fontSize: 10)),
            ),
          )
          .toList(),
      onChanged: (val) {
        setState(() => _selectedSupplierCode = val ?? 'all');
        _loadData();
      },
    );
  }

  // ==========================================================
  // فلتر المخزن
  // ==========================================================

  // يبني مرشح المخزن
  Widget _buildStoreFilter() {
    return GlassDropdownField<String?>(
      initialValue: _filterStore,
      dropdownColor: AppTheme.dropdownBackground(context),
      style: TextStyle(color: AppTheme.textMainFor(context), fontSize: 12),
      decoration: InputDecoration(
        labelText: 'المخزن',
        labelStyle:
            TextStyle(color: AppTheme.textSoftFor(context), fontSize: 10),
        isDense: true,
        contentPadding: EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        border: OutlineInputBorder(
            borderSide: BorderSide(color: GlassStyle.line24For(context))),
        enabledBorder: OutlineInputBorder(
            borderSide: BorderSide(color: GlassStyle.line24For(context))),
        focusedBorder: OutlineInputBorder(
            borderSide: BorderSide(color: AppTheme.accentFor(context))),
      ),
      items: _stores
          .map(
            (s) => DropdownMenuItem<String?>(
              value: s['code'],
              child:
                  Text(s['name'] ?? '', style: const TextStyle(fontSize: 10)),
            ),
          )
          .toList(),
      onChanged: (val) {
        setState(() => _filterStore = val ?? 'all');
        _loadData();
      },
    );
  }

  // ==========================================================
  // التاريخ
  // ==========================================================

  // يبني حقل التاريخ
  Widget _buildDatePicker({
    required String label,
    required DateTime date,
    required Function(DateTime?) onChanged,
  }) {
    return GestureDetector(
      onTap: () async {
        return CachePartitions.run(() async {
          final picked = await showDatePicker(
            context: context,
            initialDate: date,
            firstDate: DateTime(2020),
            lastDate: DateTime(2101),
          );

          if (picked != null) onChanged(picked);
        });
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        decoration: BoxDecoration(
          color: GlassStyle.fill05For(context),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: GlassStyle.line24For(context)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('$label: ',
                style: TextStyle(
                    color: AppTheme.textMutedFor(context), fontSize: 10)),
            const SizedBox(width: 4),
            Text(
              DateFormat('yyyy-MM-dd').format(date),
              style:
                  TextStyle(color: AppTheme.textMainFor(context), fontSize: 11),
            ),
            Icon(Icons.calendar_today,
                color: AppTheme.warningFor(context), size: 12),
          ],
        ),
      ),
    );
  }

  // ==========================================================
  // إعادة الفلاتر
  // ==========================================================

  // يمسح كل المرشحات
  void _clearFilters() {
    setState(() {
      _selectedSupplierCode = 'all';
      _filterStore = 'all';
      _fromDate = DateTime(DateTime.now().year, DateTime.now().month, 1);
      _toDate = DateTime.now();
    });

    _loadData();
  }

  // ==========================================================
  // تفاصيل الفاتورة
  // ==========================================================

  // يبني عرض التفاصيل
  Widget _buildDetailsView(SupplierTransactionModel t) {
    final bool isMobile = MediaQuery.of(context).size.width < 600;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GlassCard(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'إذن رقم ${t.serial}',
                              style: TextStyle(
                                color: AppTheme.textMainFor(context),
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                                fontFamily: 'Cairo',
                              ),
                            ),
                            Text(
                              'المورد: ${t.supplierName}',
                              style: TextStyle(
                                color: AppTheme.textSoftFor(context),
                                fontSize: 14,
                                fontFamily: 'Cairo',
                              ),
                            ),
                            Text(
                              'الفرع: ${_getBranchName(t.branchCode)}',
                              style: TextStyle(
                                color: AppTheme.successFor(context),
                                fontSize: 12,
                                fontFamily: 'Cairo',
                              ),
                            ),
                            Text(
                              'المخزن: ${_getStoreName(t.storeCode)}',
                              style: TextStyle(
                                color: AppTheme.textMutedFor(context),
                                fontSize: 12,
                                fontFamily: 'Cairo',
                              ),
                            ),
                            Text(
                              'التاريخ: ${t.date}',
                              style: TextStyle(
                                color: AppTheme.textMutedFor(context),
                                fontSize: 12,
                                fontFamily: 'Cairo',
                              ),
                            ),
                            Text(
                              'الموظف: ${t.employee.isEmpty ? 'غير محدد' : t.employee}',
                              style: TextStyle(
                                color: AppTheme.textHintFor(context),
                                fontSize: 11,
                                fontFamily: 'Cairo',
                              ),
                            ),
                          ],
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: t.isAddToStore
                              ? GlassStyle.successFill15For(context)
                              : GlassStyle.neutralFill15For(context),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: t.isAddToStore
                                ? GlassStyle.successBorder30For(context)
                                : GlassStyle.neutralBorder30For(context),
                          ),
                        ),
                        child: Text(
                          t.isAddToStore ? 'مضاف للمخزن' : 'بدون إضافة',
                          style: TextStyle(
                            color: t.isAddToStore
                                ? AppTheme.successFor(context)
                                : AppTheme.neutralFor(context),
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                  Divider(color: GlassStyle.line24For(context), height: 16),
                  Row(
                    children: [
                      Expanded(
                          child: _buildDetailItem('المخزن',
                              _getStoreName(t.storeCode), Icons.store)),
                      if (_canViewCosts)
                        Expanded(
                            child: _buildDetailItem(
                                'الإجمالي',
                                _formatCurrency(t.totalAmount),
                                Icons.attach_money,
                                color: AppTheme.successFor(context))),
                      Expanded(
                          child: _buildDetailItem('عدد الأصناف',
                              t.items.length.toString(), Icons.list_alt,
                              color: AppTheme.infoFor(context))),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      if (PermissionsService().canEditSupplierTransaction)
                        TextButton.icon(
                          onPressed: () => _editTransaction(t),
                          icon: Icon(Icons.edit,
                              color: AppTheme.warningOrangeFor(context),
                              size: 16),
                          label: Text('تعديل',
                              style: TextStyle(
                                  color: AppTheme.warningOrangeFor(context),
                                  fontSize: 12,
                                  fontFamily: 'Cairo')),
                        ),
                      if (PermissionsService().canDeleteSupplierTransaction)
                        TextButton.icon(
                          onPressed: () => _confirmDelete(t),
                          icon: Icon(Icons.delete,
                              color: AppTheme.dangerStrongFor(context),
                              size: 16),
                          label: Text('حذف',
                              style: TextStyle(
                                  color: AppTheme.dangerStrongFor(context),
                                  fontSize: 12,
                                  fontFamily: 'Cairo')),
                        ),
                      if (PermissionsService().canExportSupplier)
                        TextButton.icon(
                          onPressed: () => _exportSingleExcel(t),
                          icon: Icon(Icons.download,
                              color: AppTheme.infoFor(context), size: 16),
                          label: Text('Excel',
                              style: TextStyle(
                                  color: AppTheme.infoFor(context),
                                  fontSize: 12)),
                        ),
                      if (PermissionsService().canExportSupplier)
                        TextButton.icon(
                          onPressed: () => _exportSinglePDF(t),
                          icon: Icon(Icons.picture_as_pdf,
                              color: AppTheme.dangerFor(context), size: 16),
                          label: Text('PDF',
                              style: TextStyle(
                                  color: AppTheme.dangerFor(context),
                                  fontSize: 12)),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          GlassCard(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'تفاصيل الأصناف',
                    style: TextStyle(
                      color: AppTheme.accentFor(context),
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      fontFamily: 'Cairo',
                    ),
                  ),
                  const SizedBox(height: 8),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
                    decoration: BoxDecoration(
                      color: GlassStyle.fill10For(context),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: isMobile
                        ? _buildMobileItemsTable(t)
                        : _buildDesktopItemsTable(t),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          GlassCard(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: [
                  Column(
                    children: [
                      Text(
                        'إجمالي الكميات',
                        style: TextStyle(
                          color: AppTheme.textMutedFor(context),
                          fontSize: 11,
                          fontFamily: 'Cairo',
                        ),
                      ),
                      Text(
                        NumberFormat('0.########', 'en_US').format(t.items
                            .fold<double>(0.0, (sum, i) => sum + i.quantity)),
                        style: TextStyle(
                          color: AppTheme.accentFor(context),
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                  Container(
                      width: 1,
                      height: 30,
                      color: GlassStyle.line24For(context)),
                  if (_canViewCosts)
                    Column(
                    children: [
                      Text(
                        'إجمالي المشتريات',
                        style: TextStyle(
                          color: AppTheme.textMutedFor(context),
                          fontSize: 11,
                          fontFamily: 'Cairo',
                        ),
                      ),
                      Text(
                        _formatCurrency(t.totalAmount),
                        style: TextStyle(
                          color: AppTheme.successFor(context),
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ==========================================================
  // جدول الأصناف للموبايل
  // ==========================================================

  // يبني جدول الأصناف للهاتف
  Widget _buildMobileItemsTable(SupplierTransactionModel t) {
    const double colWidth = 55.0;
    const double nameWidth = 70.0;

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _tableHeader('#', 30, AppTheme.accentAltFor(context)),
              _tableHeader('الكود', colWidth, AppTheme.accentAltFor(context)),
              _tableHeader('الصنف', nameWidth, AppTheme.accentAltFor(context)),
              _tableHeader('الكمية', colWidth, AppTheme.accentAltFor(context)),
              if (_canViewCosts)
                _tableHeader('السعر', colWidth, AppTheme.successFor(context)),
              _tableHeader('الخصم%', colWidth, AppTheme.warningFor(context)),
              if (_canViewCosts)
                _tableHeader(
                    'مبلغ الخصم', colWidth, AppTheme.warningFor(context)),
              if (_canViewCosts)
                _tableHeader(
                    'الإجمالي', colWidth, AppTheme.successFor(context)),
            ],
          ),
          const SizedBox(height: 4),
          ...t.items.asMap().entries.map((entry) {
            final index = entry.key;
            final item = entry.value;

            return Row(
              children: [
                _tableCell('${index + 1}', 30, AppTheme.textHintFor(context)),
                _tableCell(item.code, colWidth, AppTheme.textSoftFor(context)),
                _tableCell(item.name, nameWidth, AppTheme.textMainFor(context)),
                _tableCell(
                    NumberFormat('0.########', 'en_US').format(item.quantity),
                    colWidth,
                    AppTheme.textSoftFor(context)),
                if (_canViewCosts)
                  _tableCell(_formatCurrency(item.price), colWidth,
                      AppTheme.successFor(context)),
                _tableCell(item.discountRate.toStringAsFixed(1), colWidth,
                    AppTheme.warningFor(context)),
                if (_canViewCosts)
                  _tableCell(_formatCurrency(item.discountAmount), colWidth,
                      AppTheme.warningFor(context)),
                if (_canViewCosts)
                  _tableCell(_formatCurrency(item.total), colWidth,
                      AppTheme.successFor(context)),
              ],
            );
          }),
        ],
      ),
    );
  }

  // ==========================================================
  // جدول الأصناف لسطح المكتب
  // ==========================================================

  // يبني جدول الأصناف لسطح المكتب
  Widget _buildDesktopItemsTable(SupplierTransactionModel t) {
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              flex: 1,
              child: Text('#',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      color: AppTheme.accentAltFor(context),
                      fontWeight: FontWeight.bold,
                      fontSize: 9)),
            ),
            Expanded(
              flex: 1,
              child: Text('الكود',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      color: AppTheme.accentAltFor(context),
                      fontWeight: FontWeight.bold,
                      fontSize: 9)),
            ),
            Expanded(
              flex: 2,
              child: Text('الصنف',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      color: AppTheme.accentAltFor(context),
                      fontWeight: FontWeight.bold,
                      fontSize: 9)),
            ),
            Expanded(
              flex: 1,
              child: Text('الكمية',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      color: AppTheme.accentAltFor(context),
                      fontWeight: FontWeight.bold,
                      fontSize: 9)),
            ),
            if (_canViewCosts)
              Expanded(
                flex: 1,
                child: Text('السعر',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        color: AppTheme.successFor(context),
                        fontWeight: FontWeight.bold,
                        fontSize: 9)),
              ),
            Expanded(
              flex: 1,
              child: Text('الخصم%',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      color: AppTheme.warningFor(context),
                      fontWeight: FontWeight.bold,
                      fontSize: 9)),
            ),
            if (_canViewCosts)
              Expanded(
                flex: 1,
                child: Text('مبلغ الخصم',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        color: AppTheme.warningFor(context),
                        fontWeight: FontWeight.bold,
                        fontSize: 9)),
              ),
            if (_canViewCosts)
              Expanded(
                flex: 1,
                child: Text('الإجمالي',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        color: AppTheme.successFor(context),
                        fontWeight: FontWeight.bold,
                        fontSize: 9)),
              ),
          ],
        ),
        Divider(color: GlassStyle.line10For(context)),
        ...t.items.asMap().entries.map((entry) {
          final index = entry.key;
          final item = entry.value;

          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                Expanded(
                    flex: 1,
                    child: _tableDesktopText(
                        '${index + 1}', AppTheme.textHintFor(context))),
                Expanded(
                    flex: 1,
                    child: _tableDesktopText(
                        item.code, AppTheme.textSoftFor(context))),
                Expanded(
                    flex: 2,
                    child: _tableDesktopText(
                        item.name, AppTheme.textMainFor(context))),
                Expanded(
                    flex: 1,
                    child: _tableDesktopText(
                        NumberFormat('0.########', 'en_US')
                            .format(item.quantity),
                        AppTheme.textSoftFor(context))),
                if (_canViewCosts)
                  Expanded(
                      flex: 1,
                      child: _tableDesktopText(_formatCurrency(item.price),
                          AppTheme.successFor(context))),
                Expanded(
                    flex: 1,
                    child: _tableDesktopText(
                        item.discountRate.toStringAsFixed(1),
                        AppTheme.warningFor(context))),
                if (_canViewCosts)
                  Expanded(
                      flex: 1,
                      child: _tableDesktopText(
                          _formatCurrency(item.discountAmount),
                          AppTheme.warningFor(context))),
                if (_canViewCosts)
                  Expanded(
                      flex: 1,
                      child: _tableDesktopText(_formatCurrency(item.total),
                          AppTheme.successFor(context))),
              ],
            ),
          );
        }),
      ],
    );
  }

  // ==========================================================
  // Table helpers
  // ==========================================================

  // يبني رأس عمود
  Widget _tableHeader(String text, double width, Color color) {
    return SizedBox(
      width: width,
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: TextStyle(
          color: color,
          fontWeight: FontWeight.bold,
          fontSize: 8,
        ),
      ),
    );
  }

  // يبني خلية جدول
  Widget _tableCell(String text, double width, Color color) {
    return SizedBox(
      width: width,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
        child: Text(
          text,
          textAlign: TextAlign.center,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: color, fontSize: 8),
        ),
      ),
    );
  }

  // يبني نص الجدول لسطح المكتب
  Widget _tableDesktopText(String text, Color color) {
    return Text(
      text,
      textAlign: TextAlign.center,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(color: color, fontSize: 9),
    );
  }

  // ==========================================================
  // Detail item
  // ==========================================================

  // يبني عنصر تفصيل
  Widget _buildDetailItem(
    String label,
    String value,
    IconData icon, {
    Color? color,
  }) {
    return Row(
      children: [
        Icon(icon, color: AppTheme.accentFor(context), size: 14),
        const SizedBox(width: 4),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(
                  color: AppTheme.textMutedFor(context),
                  fontSize: 9,
                  fontFamily: 'Cairo',
                ),
              ),
              Text(
                value,
                style: TextStyle(
                  color: color ?? AppTheme.textMainFor(context),
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  fontFamily: 'Cairo',
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ],
    );
  }

  // يحرّر الموارد المستخدمة عند إغلاق الشاشة
  @override
  void dispose() {
    _watchDebounce?.cancel();
    _supplierSub?.cancel();
    _focusCtl.dispose();
    super.dispose();
  }
}
