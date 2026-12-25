// frontend/lib/views/dashboard/supplier_settlement_history_page.dart
import 'dart:async';

import '../../services/cache_partitions.dart';

import '../widgets/glass_dropdown.dart';
import 'package:flutter/material.dart';
import '../../core/theme.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../models/supplier_settlement_model.dart';
import '../../services/supplier_service.dart';
import '../../services/supplier_settlement_service.dart';
import '../../services/permissions_service.dart';
import '../../services/export_service.dart';
import '../../services/notification_focus.dart';
import '../../views/widgets/glass_card.dart';
import 'supplier_settlement_page.dart';

// صفحة سجل تسويات الموردين
class SupplierSettlementHistoryPage extends StatefulWidget {
  final String companyCode;
  final String? selectedBranchCode;

  // العنصر المطلوب إظهاره والوميض عليه عند الفتح من إشعار (اختياري)
  final NotificationFocus? focus;

  const SupplierSettlementHistoryPage({
    super.key,
    required this.companyCode,
    this.selectedBranchCode,
    this.focus,
  });

  // ينشئ كائن الحالة المرتبط بهذا العنصر
  @override
  State<SupplierSettlementHistoryPage> createState() =>
      _SupplierSettlementHistoryPageState();
}

// حالة صفحة سجل تسويات الموردين
class _SupplierSettlementHistoryPageState
    extends State<SupplierSettlementHistoryPage> {
  final SupplierService _supplierService = SupplierService();
  final SupplierSettlementService _settlementService =
      SupplierSettlementService();

  // التحكم في الانتقال إلى عنصر الإشعار والوميض عليه
  late final FocusController _focusCtl = FocusController(widget.focus);

  // يوسّع نطاق التاريخ ويلغي فلتر المورد ليشمل عنصر الإشعار
  void _widenForFocus() {
    final f = widget.focus;
    if (f == null) return;
    final rec =
        NotificationFocus.findRecord(f.section, f.entityId, widget.companyCode);
    final d = DateTime.tryParse((rec?['date'] ?? f.date).toString());
    if (d != null) {
      final day = DateTime(d.year, d.month, d.day);
      if (day.isBefore(
          DateTime(_fromDate.year, _fromDate.month, _fromDate.day))) {
        _fromDate = day;
      }
      if (day.isAfter(DateTime(_toDate.year, _toDate.month, _toDate.day))) {
        _toDate = day;
      }
    }
    _selectedSupplier = null;
  }

  List<Map<String, dynamic>> _allSettlements = [];
  List<Map<String, dynamic>> _filteredSettlements = [];
  List<String> _suppliers = [];

  String? _selectedSupplier;
  DateTime _fromDate = DateTime(DateTime.now().year, DateTime.now().month, 1);
  DateTime _toDate = DateTime.now();

  double _totalPurchases = 0.0;
  double _totalSettlements = 0.0;
  double _remainingBalance = 0.0;
  double _previousBalance = 0.0;
  double _totalSupplierBalance = 0.0;

  bool _isLoading = true;

  // تحديث لحظي من صندوق التسويات المحلي (بدون أي طلب شبكة)
  StreamSubscription? _settlementSub;
  Timer? _watchDebounce;

  // يهيّئ حالة الشاشة عند إنشائها
  @override
  void initState() {
    super.initState();
    // أي تغيير في صندوق التسويات (من WebSocket أو مزامنة خلفية) يعيد التحميل من المحلي
    _settlementSub =
        CachePartitions.box('supplier_settlement_box').watch().listen((_) {
      _watchDebounce?.cancel();
      _watchDebounce = Timer(const Duration(milliseconds: 300), () {
        if (!mounted) return;
        if (_isLoading) return;
        // لا إعادة تحميل فوق حوار أو شاشة مفتوحة
        if (ModalRoute.of(context)?.isCurrent != true) return;
        _loadData();
      });
    });
    _widenForFocus();
    _loadData();
  }

  // يحرّر الموارد المستخدمة عند إغلاق الشاشة
  @override
  void dispose() {
    _watchDebounce?.cancel();
    _settlementSub?.cancel();
    _focusCtl.dispose();
    super.dispose();
  }

  // ============================================================
  // تحميل التسويات من Hive
  // ============================================================

  // يحمّل بيانات الشاشة
  Future<void> _loadData() async {
    return CachePartitions.run(() async {
      if (mounted) setState(() => _isLoading = true);

      try {
        final box = CachePartitions.box('supplier_settlement_box');
        final List<Map<String, dynamic>> data = [];

        for (final key in box.keys) {
          final raw = box.get(key);
          if (raw is! List) continue;

          for (final value in raw) {
            if (value is! Map) continue;

            final map = Map<String, dynamic>.from(value);

            if (map['is_deleted'] == true) continue;
            if (map['company_code']?.toString() != widget.companyCode) {
              continue;
            }

            if (widget.selectedBranchCode != null &&
                widget.selectedBranchCode != 'all' &&
                map['branch_code']?.toString() != widget.selectedBranchCode) {
              continue;
            }

            data.add(map);
          }
        }

        data.sort(
          (a, b) => (b['date']?.toString() ?? '')
              .compareTo(a['date']?.toString() ?? ''),
        );

        final supplierSet = <String>{};

        for (final item in data) {
          final name = item['supplier_name']?.toString().trim() ?? '';
          if (name.isNotEmpty) supplierSet.add(name);
        }

        _allSettlements = data;
        _suppliers = supplierSet.toList()..sort();

        await _applyFilters();

        if (mounted) {
          setState(() => _isLoading = false);
        }
      } catch (e) {
        debugPrint('❌ خطأ في تحميل معاينة التسويات: $e');
        if (mounted) setState(() => _isLoading = false);
      }
    });
  }

  // ============================================================
  // الفلترة + حساب إجماليات الفترة
  // ============================================================

  // يطبق البحث والمرشحات على القائمة
  Future<void> _applyFilters() async {
    return CachePartitions.run(() async {
      final from = DateFormat('yyyy-MM-dd').format(_fromDate);
      final to = DateFormat('yyyy-MM-dd').format(_toDate);

      _filteredSettlements = _allSettlements.where((item) {
        final date = item['date']?.toString() ?? '';
        if (date.compareTo(from) < 0 || date.compareTo(to) > 0) return false;
        if (_selectedSupplier != null &&
            _selectedSupplier!.isNotEmpty &&
            item['supplier_name']?.toString() != _selectedSupplier)
          return false;
        return true;
      }).toList();

      await _calculatePeriodTotals(); // إعادة حساب الإجماليات بعد الفلترة

      if (mounted) setState(() {});
    });
  }

  // ============================================================
  // حساب:
  // المشتريات
  // الدفعات
  // المتبقي
  // ============================================================

  // يحسب إجماليات الفترة
  Future<void> _calculatePeriodTotals() async {
    return CachePartitions.run(() async {
      try {
        final fromDateStr = DateFormat('yyyy-MM-dd').format(_fromDate);
        final toDateStr = DateFormat('yyyy-MM-dd').format(_toDate);

        final purchases = await _supplierService.getSupplierTransactions(
          companyCode: widget.companyCode,
          branchCode: widget.selectedBranchCode,
          supplierName: _selectedSupplier,
          startDate: fromDateStr,
          endDate: toDateStr,
        );

        double purchasesTotal = 0.0;
        for (final purchase in purchases) {
          purchasesTotal += purchase.totalAmount;
        }

        double settlementsTotal = 0.0;
        for (final item in _filteredSettlements) {
          settlementsTotal += _toDouble(item['amount']);
        }

        // الرصيد السابق (قبل تاريخ البداية)
        final previousPurchases =
            await _supplierService.getSupplierTransactions(
          companyCode: widget.companyCode,
          branchCode: widget.selectedBranchCode,
          supplierName: _selectedSupplier,
          startDate: null,
          endDate: DateFormat('yyyy-MM-dd')
              .format(_fromDate.subtract(const Duration(days: 1))),
        );

        double prevPurchasesTotal = 0.0;
        for (final p in previousPurchases) {
          prevPurchasesTotal += p.totalAmount;
        }

        double prevSettlementsTotal = 0.0;
        final box = CachePartitions.box('supplier_settlement_box');
        final beforeDate = DateFormat('yyyy-MM-dd')
            .format(_fromDate.subtract(const Duration(days: 1)));

        for (final key in box.keys) {
          final raw = box.get(key);
          if (raw is! List) continue;

          for (final item in raw) {
            if (item is! Map) continue;
            final map = Map<String, dynamic>.from(item);
            if (map['is_deleted'] == true) continue;
            if (map['company_code']?.toString() != widget.companyCode) continue;
            if (widget.selectedBranchCode != null &&
                widget.selectedBranchCode != 'all' &&
                map['branch_code']?.toString() != widget.selectedBranchCode)
              continue;
            if (_selectedSupplier != null &&
                map['supplier_name']?.toString() != _selectedSupplier) continue;
            final date = map['date']?.toString() ?? '';
            if (date.compareTo(beforeDate) > 0) continue;
            prevSettlementsTotal += _toDouble(map['amount']);
          }
        }

        final previousBalance = prevPurchasesTotal - prevSettlementsTotal;
        final remaining = purchasesTotal - settlementsTotal;
        final totalBalance = previousBalance + remaining;

        _totalPurchases = purchasesTotal;
        _totalSettlements = settlementsTotal;
        _remainingBalance = remaining;
        _previousBalance = previousBalance;
        _totalSupplierBalance = totalBalance;

        if (mounted) setState(() {});
      } catch (e) {
        debugPrint('❌ خطأ في حساب إجماليات المورد: $e');
        _totalPurchases = 0.0;
        _totalSettlements = 0.0;
        _remainingBalance = 0.0;
        _previousBalance = 0.0;
        _totalSupplierBalance = 0.0;
      }
    });
  }

  // يحوّل قيمة ديناميكية إلى عدد عشري بأمان
  double _toDouble(dynamic value) {
    double result;
    if (value is num) {
      result = value.toDouble();
    } else {
      result = double.tryParse(value?.toString() ?? '0') ?? 0.0;
    }
    // تصحيح الصفر السالب
    if (result.abs() < 0.0001) {
      result = 0.0;
    }
    return result;
  }

  // ============================================================
  // اسم الخزينة
  // ============================================================

  // يعيد اسم الخزينة
  String _getTreasuryName(String? codeOrName) {
    if (codeOrName == null || codeOrName.isEmpty) {
      return 'غير محدد';
    }

    final box = CachePartitions.box('coding_box');
    final raw = box.get(
      '${widget.companyCode}_safes',
      defaultValue: [],
    );

    if (raw is List) {
      for (final item in raw) {
        if (item is Map &&
            (item['code']?.toString() == codeOrName ||
                item['name']?.toString() == codeOrName)) {
          return item['name']?.toString() ?? codeOrName;
        }
      }
    }

    return codeOrName;
  }

  // ============================================================
  // اسم الفرع
  // ============================================================

  // يعيد اسم الفرع من الكود
  String _getBranchName(String? codeOrName) {
    if (codeOrName == null || codeOrName.isEmpty || codeOrName == 'all') {
      return 'كل الفروع';
    }

    final box = CachePartitions.box('coding_box');
    final raw = box.get(
      '${widget.companyCode}_branches',
      defaultValue: [],
    );

    if (raw is List) {
      for (final item in raw) {
        if (item is Map &&
            (item['code']?.toString() == codeOrName ||
                item['name']?.toString() == codeOrName)) {
          return item['name']?.toString() ?? codeOrName;
        }
      }
    }

    return codeOrName;
  }

  // ============================================================
  // تنسيق المبلغ
  // ============================================================

  // ينسّق المبلغ كعملة للعرض
  String _formatCurrency(dynamic value) {
    double numValue = _toDouble(value);
    // تصحيح الصفر السالب
    if (numValue.abs() < 0.0001) {
      numValue = 0.0;
    }
    return NumberFormat('#,##0.00', 'en_US').format(numValue);
  }

  // ============================================================
  // اختيار التاريخ
  // ============================================================

  // يفتح نافذة اختيار التاريخ
  Future<void> _pickDate(bool isFrom) async {
    return CachePartitions.run(() async {
      final picked = await showDatePicker(
        context: context,
        initialDate: isFrom ? _fromDate : _toDate,
        firstDate: DateTime(2020),
        lastDate: DateTime(2101),
      );

      if (picked == null) return;

      setState(() {
        if (isFrom) {
          _fromDate = picked;
        } else {
          _toDate = picked;
        }
      });

      await _applyFilters();
    });
  }

  // ============================================================
  // إعادة تعيين الفلاتر
  // ============================================================

  // يمسح كل المرشحات
  Future<void> _clearFilters() async {
    return CachePartitions.run(() async {
      setState(() {
        _selectedSupplier = null;
        _fromDate = DateTime(DateTime.now().year, DateTime.now().month, 1);
        _toDate = DateTime.now();
      });

      await _applyFilters();
    });
  }

  // ============================================================
  // إجمالي الدفعات
  // ============================================================

  // يعيد إجمالي التسويات
  // مبالغ التسويات: مفتاح «تسويات الموردين/عرض المبالغ»
  bool get _canViewAmounts =>
      PermissionsService().canViewSupplierSettlementAmounts;

  double get _totalAmount => _totalSettlements;

  // ============================================================
  // تعديل التسوية
  // ============================================================

  // يعدّل تسوية
  Future<void> _editSettlement(
    Map<String, dynamic> item,
  ) async {
    return CachePartitions.run(() async {
      final model = SupplierSettlementModel.fromMap(item);

      final result = await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => SupplierSettlementPage(
            companyCode: widget.companyCode,
            selectedBranchCode: widget.selectedBranchCode,
            userName: item['employee']?.toString(),
            editItem: model,
          ),
        ),
      );

      if (result == true) {
        await _loadData();
      }
    });
  }

  // ============================================================
  // حذف التسوية
  // ============================================================

  // يحذف تسوية
  Future<void> _deleteSettlement(
    Map<String, dynamic> item,
  ) async {
    return CachePartitions.run(() async {
      final docId = item['doc_id']?.toString();

      if (docId == null || docId.isEmpty) {
        _showSnackBar(
          'رقم الحركة غير موجود',
          AppTheme.dangerStrongFor(context),
        );
        return;
      }

      final confirm = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          backgroundColor: AppTheme.dialogBackground(context),
          title: Text(
            'تأكيد الحذف',
            style: TextStyle(
              color: AppTheme.textMainFor(context),
              fontFamily: 'Cairo',
            ),
          ),
          content: Text(
            'هل تريد حذف الدفعة رقم ${item['serial'] ?? ''}؟',
            style: TextStyle(
              color: AppTheme.textSoftFor(context),
              fontFamily: 'Cairo',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(
                'إلغاء',
                style: TextStyle(color: AppTheme.textSoftFor(context)),
              ),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(
                'حذف',
                style: TextStyle(color: AppTheme.dangerFor(context)),
              ),
            ),
          ],
        ),
      );

      if (confirm != true) return;

      final success = await _settlementService.deleteSettlement(
        widget.companyCode,
        docId,
      );

      if (success) {
        _showSnackBar(
          'تم حذف الدفعة بنجاح',
          AppTheme.successStrongFor(context),
        );
        await _loadData();
      } else {
        _showSnackBar(
          'فشل حذف الدفعة',
          AppTheme.dangerStrongFor(context),
        );
      }
    });
  }

  // ============================================================
  // تصدير Excel
  // ============================================================

  // يصدّر البيانات إلى ملف Excel
  Future<void> _exportExcel() async {
    return CachePartitions.run(() async {
      if (_filteredSettlements.isEmpty) {
        _showSnackBar(
            'لا توجد بيانات للتصدير', AppTheme.warningOrangeFor(context));
        return;
      }

      try {
        final prefs = await SharedPreferences.getInstance();
        final companyName = prefs.getString('company_name') ?? 'شركتي';
        final branchName = _getBranchName(widget.selectedBranchCode);
        final period = '${DateFormat('yyyy-MM-dd').format(_fromDate)} إلى '
            '${DateFormat('yyyy-MM-dd').format(_toDate)}';

        final data = _filteredSettlements
            .map((item) => {
                  'رقم الإذن': item['serial'] ?? '',
                  'التاريخ': item['date'] ?? '',
                  'الفرع': _getBranchName(
                    item['branch_code']?.toString(),
                  ),
                  'المورد': item['supplier_name'] ?? '',
                  'طريقة الدفع': item['payment_method'] ?? '',
                  'الخزينة': _getTreasuryName(
                    item['treasury']?.toString(),
                  ),
                  if (_canViewAmounts) 'المبلغ': item['amount'] ?? 0,
                  'البيان': item['statement'] ?? '',
                  'الموظف': item['employee'] ?? 'غير محدد',
                })
            .toList();

        final headers = [
          'رقم الإذن',
          'التاريخ',
          'الفرع',
          'المورد',
          'طريقة الدفع',
          'الخزينة',
          if (_canViewAmounts) 'المبلغ',
          'البيان',
          'الموظف',
        ];

        await ExportService.exportToExcel(
          data,
          'تقرير تسويات الموردين',
          headers,
          headers,
          companyName: companyName,
          branchName: branchName,
          period: period,
          supplierName: _selectedSupplier,
          summary: {
            if (_canViewAmounts) 'إجمالي المشتريات': _totalPurchases,
            if (_canViewAmounts) 'إجمالي الدفعات': _totalSettlements,
            if (_canViewAmounts) 'المتبقي': _remainingBalance,
          },
        );

        _showSnackBar(
          'تم تصدير Excel بنجاح',
          AppTheme.successStrongFor(context),
        );
      } catch (e) {
        _showSnackBar(
          'فشل تصدير Excel: $e',
          AppTheme.dangerStrongFor(context),
        );
      }
    });
  }

  // ============================================================
  // تصدير PDF
  // ============================================================

  // يصدّر البيانات إلى ملف PDF
  Future<void> _exportPDF() async {
    return CachePartitions.run(() async {
      if (_filteredSettlements.isEmpty) {
        _showSnackBar(
            'لا توجد بيانات للتصدير', AppTheme.warningOrangeFor(context));
        return;
      }

      try {
        final prefs = await SharedPreferences.getInstance();
        final companyName = prefs.getString('company_name') ?? 'شركتي';
        final branchName = _getBranchName(widget.selectedBranchCode);
        final period = '${DateFormat('yyyy-MM-dd').format(_fromDate)} إلى '
            '${DateFormat('yyyy-MM-dd').format(_toDate)}';

        final data = _filteredSettlements
            .map((item) => {
                  'رقم الإذن': item['serial'] ?? '',
                  'التاريخ': item['date'] ?? '',
                  'الفرع': _getBranchName(
                    item['branch_code']?.toString(),
                  ),
                  'المورد': item['supplier_name'] ?? '',
                  'طريقة الدفع': item['payment_method'] ?? '',
                  'الخزينة': _getTreasuryName(
                    item['treasury']?.toString(),
                  ),
                  if (_canViewAmounts) 'المبلغ': item['amount'] ?? 0,
                  'البيان': item['statement'] ?? '',
                  'الموظف': item['employee'] ?? 'غير محدد',
                })
            .toList();

        final headers = [
          'رقم الإذن',
          'التاريخ',
          'الفرع',
          'المورد',
          'طريقة الدفع',
          'الخزينة',
          if (_canViewAmounts) 'المبلغ',
          'البيان',
          'الموظف',
        ];

        await ExportService.exportToPDF(
          data: data,
          title: 'تقرير تسويات الموردين',
          headers: headers,
          keys: headers,
          companyName: companyName,
          branchName: branchName,
          period: period,
          supplierName: _selectedSupplier,
          summary: {
            if (_canViewAmounts) 'totalPurchases': _totalPurchases,
            if (_canViewAmounts) 'totalAmount': _totalSettlements,
            if (_canViewAmounts) 'remainingBalance': _remainingBalance,
          },
          totalAmount: _canViewAmounts ? _totalSettlements : null,
        );

        _showSnackBar(
          'تم تصدير PDF بنجاح',
          AppTheme.successStrongFor(context),
        );
      } catch (e) {
        _showSnackBar(
          'فشل تصدير PDF: $e',
          AppTheme.dangerStrongFor(context),
        );
      }
    });
  }

  // ============================================================
  // SnackBar
  // ============================================================

  // يعرض رسالة سريعة بالنص واللون المحددين
  void _showSnackBar(
    String message,
    Color color,
  ) {
    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          message,
          textAlign: TextAlign.center,
          style: const TextStyle(fontFamily: 'Cairo'),
        ),
        backgroundColor: color,
      ),
    );
  }

  // ============================================================
  // بطاقة الإجماليات
  // ============================================================

  // يبني بطاقة الإجماليات
  Widget _buildTotalsCard() {
    // قائمة العناصر الخمسة
    // كل المبالغ بمفتاح «تسويات الموردين/عرض المبالغ»
    final items = [
      if (_canViewAmounts)
        _buildTotalItem(
            'الرصيد السابق', _previousBalance, AppTheme.infoFor(context)),
      if (_canViewAmounts)
        _buildTotalItem(
            'مشتريات الفترة', _totalPurchases, AppTheme.accentFor(context)),
      if (_canViewAmounts)
        _buildTotalItem(
            'دفعات الفترة', _totalSettlements, AppTheme.dangerFor(context)),
      if (_canViewAmounts)
        _buildTotalItem(
            'المتبقي', _remainingBalance, AppTheme.successFor(context)),
      if (_canViewAmounts)
        _buildTotalItem('إجمالي رصيد المورد', _totalSupplierBalance,
            AppTheme.extraPurpleFor(context)),
    ];

    // على الشاشات الصغيرة: 3 في السطر الأول و 2 في الثاني
    final firstRowItems = [
      items[1],
      items[2],
      items[3]
    ]; // مشتريات, دفعات, المتبقي
    final secondRowItems = [
      items[0],
      items[4]
    ]; // الرصيد السابق, إجمالي رصيد المورد

    return GlassCard(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
        child: Column(
          children: [
            // السطر الأول (3 عناصر)
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children:
                  firstRowItems.map((item) => Expanded(child: item)).toList(),
            ),
            const SizedBox(height: 8),
            // السطر الثاني (2 عناصر)
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children:
                  secondRowItems.map((item) => Expanded(child: item)).toList(),
            ),
          ],
        ),
      ),
    );
  }

  // يبني عنصر إجمالي
  Widget _buildTotalItem(String title, double value, Color color) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          title,
          style: TextStyle(
            color: AppTheme.textMutedFor(context),
            fontFamily: 'Cairo',
            fontSize: 10,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          _formatCurrency(value),
          style: TextStyle(
            color: color,
            fontSize: 15,
            fontWeight: FontWeight.bold,
          ),
        ),
      ],
    );
  }

  // ============================================================
  // بطاقة الحركة
  // ============================================================

  // يبني بطاقة تسوية
  Widget _buildSettlementCard(
    Map<String, dynamic> item,
  ) {
    return Card(
      color: GlassStyle.fill05For(context),
      margin: const EdgeInsets.symmetric(
        horizontal: 6,
        vertical: 4,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => _showDetails(item),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            children: [
              Row(
                children: [
                  CircleAvatar(
                    radius: 17,
                    backgroundColor: GlassStyle.warningFill15For(context),
                    child: Text(
                      '${item['serial'] ?? ''}',
                      style: TextStyle(
                        color: AppTheme.warningFor(context),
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
                          item['supplier_name']?.toString() ?? '',
                          style: TextStyle(
                            color: AppTheme.textMainFor(context),
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Text(
                          'إذن رقم: ${item['serial'] ?? ''}',
                          style: TextStyle(
                            color: AppTheme.accentFor(context),
                            fontSize: 10,
                            fontFamily: 'Cairo',
                          ),
                        ),
                        Text(
                          'التاريخ: ${item['date'] ?? ''}',
                          style: TextStyle(
                            color: AppTheme.textMutedFor(context),
                            fontSize: 10,
                          ),
                        ),
                        Text(
                          'الفرع: ${_getBranchName(item['branch_code']?.toString())}',
                          style: TextStyle(
                            color: AppTheme.successFor(context),
                            fontSize: 10,
                            fontFamily: 'Cairo',
                          ),
                        ),
                        Text(
                          'الموظف: ${item['employee']?.toString() ?? 'غير محدد'}',
                          style: TextStyle(
                            color: AppTheme.textHintFor(context),
                            fontSize: 10,
                            fontFamily: 'Cairo',
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (_canViewAmounts)
                    Text(
                      _formatCurrency(item['amount']),
                      style: TextStyle(
                        color: AppTheme.dangerFor(context),
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: [
                  _infoChip(
                    'الخزينة',
                    _getTreasuryName(
                      item['treasury']?.toString(),
                    ),
                    AppTheme.infoFor(context),
                  ),
                  _infoChip(
                    'طريقة الدفع',
                    item['payment_method']?.toString() ?? '',
                    AppTheme.accentFor(context),
                  ),
                ],
              ),
              const SizedBox(height: 6),

              // ✅ أزرار التعديل والحذف حسب الصلاحيات
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (PermissionsService().canEditSupplierSettlement)
                    TextButton.icon(
                      onPressed: () => _editSettlement(item),
                      icon: Icon(
                        Icons.edit,
                        color: AppTheme.warningFor(context),
                        size: 18,
                      ),
                      label: Text(
                        'تعديل',
                        style: TextStyle(
                          color: AppTheme.warningFor(context),
                          fontFamily: 'Cairo',
                          fontSize: 11,
                        ),
                      ),
                    ),
                  if (PermissionsService().canDeleteSupplierSettlement)
                    TextButton.icon(
                      onPressed: () => _deleteSettlement(item),
                      icon: Icon(
                        Icons.delete,
                        color: AppTheme.dangerFor(context),
                        size: 18,
                      ),
                      label: Text(
                        'حذف',
                        style: TextStyle(
                          color: AppTheme.dangerFor(context),
                          fontFamily: 'Cairo',
                          fontSize: 11,
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  // يبني شريحة معلومات
  Widget _infoChip(
    String label,
    String value,
    Color color,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: 8,
        vertical: 4,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(7),
        border: Border.all(
          color: color.withValues(alpha: 0.2),
        ),
      ),
      child: Text(
        '$label: $value',
        style: TextStyle(
          color: color,
          fontSize: 10,
        ),
      ),
    );
  }

  // ============================================================
  // تفاصيل الدفعة
  // ============================================================

  // يعرض تفاصيل التسوية
  void _showDetails(
    Map<String, dynamic> item,
  ) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppTheme.dialogBackground(context),
        title: Text(
          'تفاصيل الدفعة',
          style: TextStyle(
            color: AppTheme.textMainFor(context),
            fontFamily: 'Cairo',
          ),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _detailText('رقم الإذن', '${item['serial'] ?? ''}'),
            _detailText('التاريخ', '${item['date'] ?? ''}'),
            _detailText(
              'الفرع',
              _getBranchName(item['branch_code']?.toString()),
            ),
            _detailText(
              'المورد',
              '${item['supplier_name'] ?? ''}',
            ),
            if (_canViewAmounts)
              _detailText(
                'المبلغ',
                _formatCurrency(item['amount']),
              ),
            _detailText(
              'طريقة الدفع',
              '${item['payment_method'] ?? ''}',
            ),
            _detailText(
              'الخزينة',
              _getTreasuryName(
                item['treasury']?.toString(),
              ),
            ),
            _detailText(
              'البيان',
              '${item['statement'] ?? ''}',
            ),
            _detailText(
              'الموظف',
              '${item['employee'] ?? 'غير محدد'}',
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(
              'إغلاق',
              style: TextStyle(
                color: AppTheme.accentFor(context),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // يبني نص تفصيل
  Widget _detailText(
    String label,
    String value,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: RichText(
        text: TextSpan(
          children: [
            TextSpan(
              text: '$label: ',
              style: TextStyle(
                color: AppTheme.textHintFor(context),
                fontFamily: 'Cairo',
              ),
            ),
            TextSpan(
              text: value,
              style: TextStyle(
                color: AppTheme.textMainFor(context),
                fontFamily: 'Cairo',
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ============================================================
  // Build
  // ============================================================

  // يبني واجهة العنصر ويعيد شجرة العناصر
  @override
  Widget build(BuildContext context) {
    if (_focusCtl.active && !_isLoading) {
      _focusCtl.maybeRun(_filteredSettlements.indexWhere(_focusCtl.isTarget),
          estimatedRowHeight: 120);
    }
    if (!PermissionsService().canShowSupplierSettlements) {
      return Scaffold(
        appBar: AppBar(
          title: Text(
            'معاينة التسويات',
            style: TextStyle(
                color: AppTheme.textMainFor(context), fontFamily: 'Cairo'),
          ),
          backgroundColor: AppTheme.appBarBg,
        ),
        body: Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: AppTheme.dashGradientMain(context),
            ),
          ),
          child: Center(
            child: Text(
              'ليس لديك صلاحية لعرض التسويات',
              style: TextStyle(
                  color: AppTheme.textSoftFor(context), fontFamily: 'Cairo'),
            ),
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(
          'معاينة تسويات الموردين',
          style: TextStyle(
            color: AppTheme.textMainFor(context),
            fontFamily: 'Cairo',
            fontSize: 16,
            fontWeight: FontWeight.bold,
          ),
        ),
        backgroundColor: AppTheme.appBarBg,
        elevation: 0,
        centerTitle: true,
        actions: [
          if (PermissionsService().canExportSupplierSettlement)
            IconButton(
              icon: Icon(Icons.download, color: AppTheme.infoFor(context)),
              onPressed: _exportExcel,
            ),
          if (PermissionsService().canExportSupplierSettlement)
            IconButton(
              icon: Icon(Icons.picture_as_pdf,
                  color: AppTheme.dangerFor(context)),
              onPressed: _exportPDF,
            ),
          IconButton(
            icon: Icon(Icons.refresh, color: AppTheme.textMainFor(context)),
            onPressed: _loadData,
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
              : CustomScrollView(
                  controller: widget.focus == null ? null : _focusCtl.scroll,
                  slivers: [
                    // الفلاتر
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 4),
                        child: GlassCard(
                          child: Padding(
                            padding: const EdgeInsets.all(8),
                            child: Column(
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: GlassDropdownField<String?>(
                                        initialValue: _selectedSupplier,
                                        dropdownColor:
                                            AppTheme.dropdownBackground(
                                                context),
                                        style: TextStyle(
                                            color:
                                                AppTheme.textMainFor(context),
                                            fontSize: 12),
                                        decoration: InputDecoration(
                                          labelText: 'المورد',
                                          labelStyle: TextStyle(
                                              color:
                                                  AppTheme.textSoftFor(context),
                                              fontSize: 10),
                                          isDense: true,
                                        ),
                                        items: [
                                          const DropdownMenuItem<String?>(
                                            value: null,
                                            child: Text('كل الموردين'),
                                          ),
                                          ..._suppliers.map(
                                            (name) => DropdownMenuItem<String?>(
                                              value: name,
                                              child: Text(name),
                                            ),
                                          ),
                                        ],
                                        onChanged: (value) async {
                                          return CachePartitions.run(() async {
                                            setState(() =>
                                                _selectedSupplier = value);
                                            await _applyFilters();
                                          });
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
                                const SizedBox(height: 6),
                                Row(
                                  children: [
                                    Expanded(
                                      child: _dateButton('من', _fromDate,
                                          () => _pickDate(true)),
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: _dateButton('إلى', _toDate,
                                          () => _pickDate(false)),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    // الإجماليات
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            vertical: 6, horizontal: 4),
                        child: _buildTotalsCard(),
                      ),
                    ),
                    // قائمة التسويات
                    SliverList(
                      delegate: SliverChildBuilderDelegate(
                        (context, index) {
                          if (_filteredSettlements.isEmpty) {
                            return Center(
                              child: Padding(
                                padding: EdgeInsets.all(20),
                                child: Text(
                                  'لا توجد دفعات',
                                  style: TextStyle(
                                      color: AppTheme.textMutedFor(context),
                                      fontFamily: 'Cairo'),
                                ),
                              ),
                            );
                          }
                          final card = _buildSettlementCard(
                              _filteredSettlements[index]);
                          if (widget.focus != null &&
                              _focusCtl.isTarget(_filteredSettlements[index])) {
                            return KeyedSubtree(
                              key: _focusCtl.key,
                              child: FlashHighlight(
                                  trigger: _focusCtl.flash, child: card),
                            );
                          }
                          return card;
                        },
                        childCount: _filteredSettlements.isEmpty
                            ? 1
                            : _filteredSettlements.length,
                      ),
                    ),
                    // إجمالي الدفعات في الأسفل
                    SliverToBoxAdapter(
                      child: Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: GlassStyle.fill05For(context),
                          border: Border(
                              top: BorderSide(
                                  color: GlassStyle.line24For(context))),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceAround,
                          children: [
                            if (_canViewAmounts) ...[
                              Text(
                                'إجمالي الدفعات',
                                style: TextStyle(
                                  color: AppTheme.textMutedFor(context),
                                  fontFamily: 'Cairo',
                                ),
                              ),
                              Text(
                                _formatCurrency(_totalAmount),
                                style: TextStyle(
                                  color: AppTheme.dangerFor(context),
                                  fontSize: 18,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }

  // ============================================================
  // زر التاريخ
  // ============================================================

  // يبني زر التاريخ
  Widget _dateButton(
    String label,
    DateTime date,
    VoidCallback onTap,
  ) {
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: 8,
          vertical: 7,
        ),
        decoration: BoxDecoration(
          color: GlassStyle.fill05For(context),
          borderRadius: BorderRadius.circular(7),
          border: Border.all(
            color: GlassStyle.line24For(context),
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              '$label: ',
              style: TextStyle(
                color: AppTheme.textMutedFor(context),
                fontSize: 10,
              ),
            ),
            Text(
              DateFormat('yyyy-MM-dd').format(date),
              style: TextStyle(
                color: AppTheme.textMainFor(context),
                fontSize: 10,
              ),
            ),
            const SizedBox(width: 4),
            Icon(
              Icons.calendar_today,
              color: AppTheme.warningFor(context),
              size: 12,
            ),
          ],
        ),
      ),
    );
  }
}
