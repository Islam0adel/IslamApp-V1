// frontend/lib/views/dashboard/treasury_transfers_page.dart
import '../../services/cache_partitions.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart' show DateFormat;
import '../../core/theme.dart';
import '../../services/permissions_service.dart';
import '../../services/treasury_transfer_service.dart';
import 'treasury_transfer_page.dart';
import '../widgets/date_range_field.dart';

// يفلتر سجلات التحويل بمدى تاريخ شامل الطرفين (المخزّن yyyy-MM-dd)
List<Map<String, dynamic>> filterTransfersByDateRange(
    List<Map<String, dynamic>> rows, DateTime? from, DateTime? to) {
  if (from == null && to == null) return rows;
  final fromDay =
      from == null ? null : DateTime(from.year, from.month, from.day);
  final toDay = to == null ? null : DateTime(to.year, to.month, to.day);
  return rows.where((row) {
    final parsed = DateTime.tryParse(row['date']?.toString() ?? '');
    if (parsed == null) return false;
    final day = DateTime(parsed.year, parsed.month, parsed.day);
    if (fromDay != null && day.isBefore(fromDay)) return false;
    if (toDay != null && day.isAfter(toDay)) return false;
    return true;
  }).toList();
}

// صفحة معاينة التحويلات بين الخزائن
class TreasuryTransfersPage extends StatefulWidget {
  final String companyCode;
  final String? branchCode;
  final String? userName;
  const TreasuryTransfersPage(
      {super.key, required this.companyCode, this.branchCode, this.userName});

  // ينشئ كائن الحالة المرتبط بهذا العنصر
  @override
  State<TreasuryTransfersPage> createState() => _TreasuryTransfersPageState();
}

// حالة الويدجت TreasuryTransfersPage: تدير بيانات الشاشة وتفاعلاتها
class _TreasuryTransfersPageState extends State<TreasuryTransfersPage> {
  final _service = TreasuryTransferService();
  StreamSubscription<BoxEvent>? _subscription;
  bool _busy = false;
  String? _error;
  // فلتر تاريخ الحركة (من / إلى) — بدون فلتر افتراضيًا
  // فلتر التاريخ: آخر سبعة أيام افتراضيًا ويمكن توسيعه
  DateTime? _fromDate = DateRangeField.defaultFrom();
  DateTime? _toDate = DateRangeField.defaultTo();

  // يفتح كالندر فلتر التاريخ (من/إلى)
  Future<void> _pickFilterDate({required bool isFrom}) async {
    return CachePartitions.run(() async {
      final now = DateTime.now();
      final initial = (isFrom ? _fromDate : _toDate) ?? now;
      final picked = await showDatePicker(
        context: context,
        initialDate: initial,
        firstDate: DateTime(2020),
        lastDate: DateTime(2100),
        helpText: isFrom ? 'من تاريخ' : 'إلى تاريخ',
      );
      if (picked == null || !mounted) return;
      setState(() {
        if (isFrom) {
          _fromDate = picked;
        } else {
          _toDate = picked;
        }
      });
    });
  }

  // زر فلتر تاريخ
  Widget _dateFilterButton(String label, DateTime? value, VoidCallback onTap) {
    return OutlinedButton.icon(
      onPressed: onTap,
      icon: const Icon(Icons.calendar_month_rounded, size: 18),
      label: Text(value == null
          ? label
          : '$label ${DateFormat('yyyy-MM-dd').format(value)}'),
    );
  }

  // يهيّئ حالة الشاشة عند إنشائها
  @override
  void initState() {
    super.initState();
    if (CachePartitions.isBoxOpen(TreasuryTransferService.recordsBox)) {
      _subscription = CachePartitions.box(TreasuryTransferService.recordsBox)
          .watch()
          .listen((_) {
        if (mounted) setState(() {});
      });
    }
    if (!_service.hasSnapshot(
        TreasuryTransferService.recordsBox, widget.companyCode)) {
      _refresh(force: false);
    }
  }

  // يحرّر الموارد المستخدمة عند إغلاق الشاشة
  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  // يحدّث بيانات الشاشة
  Future<void> _refresh({bool force = true}) async {
    return CachePartitions.run(() async {
      if (_busy) return;
      setState(() {
        _busy = true;
        _error = null;
      });
      try {
        if (force) {
          await _service.sync(widget.companyCode);
        } else {
          await _service.ensureCached(widget.companyCode);
        }
      } catch (_) {
        if (mounted)
          _error = 'تعذر التحديث. المعروض آخر بيانات محفوظة، أعد المحاولة.';
      }
      if (mounted) setState(() => _busy = false);
    });
  }

  // يفتح التحويل للعرض أو التعديل
  Future<void> _open([Map<String, dynamic>? record]) async {
    return CachePartitions.run(() async {
      await Navigator.push(
          context,
          MaterialPageRoute(
              builder: (_) => TreasuryTransferPage(
                  companyCode: widget.companyCode,
                  selectedBranchCode:
                      record?['branch_code']?.toString() ?? widget.branchCode,
                  userName: widget.userName,
                  editItem: record)));
      if (mounted) setState(() {});
    });
  }

  // يحذف تحويلًا
  Future<void> _delete(Map<String, dynamic> record) async {
    return CachePartitions.run(() async {
      final agreed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
                  title: const Text('حذف التحويل؟'),
                  content: Text(
                      'تحويل ${record['serial']} بقيمة ${record['amount']} من ${record['from_treasury']} إلى ${record['to_treasury']}. سيتم عكس أثره على الخزينتين.'),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context, false),
                        child: const Text('إلغاء')),
                    TextButton(
                        onPressed: () => Navigator.pop(context, true),
                        child: const Text('حذف'))
                  ]));
      if (agreed != true ||
          !mounted ||
          !PermissionsService().canDeleteTreasuryTransfer) return;
      setState(() => _busy = true);
      try {
        final result = await _service.delete(record);
        if (mounted)
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(result['refresh_pending'] == true
                  ? 'تم الحذف، لكن تحديث الأرصدة لم يكتمل. اضغط تحديث.'
                  : 'تم حذف التحويل وعكس أثره.')));
      } catch (_) {
        if (mounted)
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text(
                  'لم يتم تأكيد الحذف. حدّث البيانات قبل إعادة المحاولة.')));
      }
      if (mounted) {
        setState(() => _busy = false);
      }
    });
  }

  // يبني واجهة العنصر ويعيد شجرة العناصر
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
      animation: PermissionsService(),
      builder: (context, _) {
        final p = PermissionsService();
        final allRecords = _service.localRecords(widget.companyCode,
            branchCode: widget.branchCode);
        final records =
            filterTransfersByDateRange(allRecords, _fromDate, _toDate);
        return Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              extendBodyBehindAppBar: true,
              appBar: AppBar(
                  backgroundColor: AppTheme.appBarBg,
                  elevation: 0,
                  iconTheme: IconThemeData(color: AppTheme.textMainFor(context)),
                  title: Text('تحويلات الخزائن',
                      style: TextStyle(
                          color: AppTheme.textMainFor(context),
                          fontFamily: 'Cairo')),
                  actions: [
                IconButton(
                    tooltip: 'تحديث',
                    onPressed: _busy ? null : _refresh,
                    icon: const Icon(Icons.refresh)),
                if (p.canAddTreasuryTransfer)
                  IconButton(
                      tooltip: 'تحويل جديد',
                      onPressed: _busy ? null : () => _open(),
                      icon: const Icon(Icons.add)),
              ]),
              body: Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: AppTheme.dashGradientIndigo(context),
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
          child: SafeArea(
              child: Padding(
                  padding: const EdgeInsets.only(top: kToolbarHeight),
                  child: Column(children: [
                const Padding(
                    padding: EdgeInsets.all(12),
                    child: Text(
                        'التحويل يغيّر رصيد الخزينتين، ولا يدخل في إجمالي الوارد والصادر. قسم مستقل عن اليومية وخزائن المبيعات.')),
                Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        _dateFilterButton('من', _fromDate,
                            () => _pickFilterDate(isFrom: true)),
                        _dateFilterButton('إلى', _toDate,
                            () => _pickFilterDate(isFrom: false)),
                        if (_fromDate != null || _toDate != null)
                          TextButton.icon(
                              onPressed: _busy
                                  ? null
                                  : () => setState(() {
                                        _fromDate = null;
                                        _toDate = null;
                                      }),
                              icon: const Icon(Icons.filter_alt_off_rounded,
                                  size: 18),
                              label: const Text('مسح الفلتر')),
                      ],
                    )),
                if (_busy) const LinearProgressIndicator(),
                if (_error != null)
                  Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(_error!,
                          style: TextStyle(
                              color: Theme.of(context).colorScheme.error))),
                Expanded(
                    child: !p.canViewTreasuryTransfers
                        ? Center(
                            child: Text(p.canAddTreasuryTransfer
                                ? 'يمكنك إضافة تحويل جديد من زر +. معاينة السجل تحتاج صلاحية مستقلة.'
                                : 'ليس لديك صلاحية معاينة تحويلات الخزائن.'))
                        : records.isEmpty
                            ? Center(
                                child: Text(allRecords.isEmpty
                                    ? 'لا توجد تحويلات جديدة محفوظة لهذا الفرع.'
                                    : 'لا توجد تحويلات في الفترة المحددة.'))
                            : RefreshIndicator(
                                onRefresh: _refresh,
                                child: ListView.builder(
                                    physics:
                                        const AlwaysScrollableScrollPhysics(),
                                    padding: const EdgeInsets.all(12),
                                    itemCount: records.length,
                                    itemBuilder: (context, index) {
                                      final row = records[index];
                                      return Card(
                                          child: Padding(
                                              padding: const EdgeInsets.all(12),
                                              child: Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment
                                                          .stretch,
                                                  children: [
                                                    Text(
                                                        'تحويل ${row['serial']} · ${row['date']}',
                                                        style: Theme.of(context)
                                                            .textTheme
                                                            .titleMedium),
                                                    Text(
                                                        'من ${row['from_treasury']} إلى ${row['to_treasury']}'),
                                                    Text(
                                                        '${row['amount']} · الفرع ${row['branch_code']}'),
                                                    if ((row['statement']
                                                                ?.toString() ??
                                                            '')
                                                        .isNotEmpty)
                                                      Text(row['statement']
                                                          .toString()),
                                                    if (p.canEditTreasuryTransfer ||
                                                        p
                                                            .canDeleteTreasuryTransfer)
                                                      Wrap(
                                                          alignment:
                                                              WrapAlignment.end,
                                                          children: [
                                                            if (p
                                                                .canEditTreasuryTransfer)
                                                              TextButton.icon(
                                                                  onPressed: _busy
                                                                      ? null
                                                                      : () =>
                                                                          _open(
                                                                              row),
                                                                  icon: const Icon(
                                                                      Icons
                                                                          .edit_outlined),
                                                                  label: const Text(
                                                                      'تعديل')),
                                                            if (p
                                                                .canDeleteTreasuryTransfer)
                                                              TextButton.icon(
                                                                  onPressed: _busy
                                                                      ? null
                                                                      : () =>
                                                                          _delete(
                                                                              row),
                                                                  icon: const Icon(
                                                                      Icons
                                                                          .delete_outline),
                                                                  label:
                                                                      const Text(
                                                                          'حذف')),
                                                          ]),
                                                  ])));
                                    }))),
              ])))),
            ));
      });
}
