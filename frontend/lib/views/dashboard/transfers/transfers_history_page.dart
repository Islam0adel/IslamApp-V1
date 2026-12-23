// frontend/lib/views/dashboard/transfers/transfers_history_page.dart
import '../../widgets/glass_card.dart';
import '../../../services/cache_partitions.dart';
import '../../widgets/date_range_field.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import '../../../services/permissions_service.dart';
import '../../../services/transfers_service.dart';
import '../commercial/commercial_shared.dart';
import 'stock_transfers_page.dart';

// صفحة معاينة التحويلات المخزنية
/// ⭐ معاينة التحويلات المخزنية — صفحة مستقلة ضمن وحدة التحويلات
/// (الموردين والمشتريات)، بدل مشاركة صفحة السجل مع المبيعات.
class TransfersHistoryPage extends StatefulWidget {
  final String companyCode;
  final String? branchCode;
  final String? userName;
  const TransfersHistoryPage(
      {super.key, required this.companyCode, this.branchCode, this.userName});

  // ينشئ كائن الحالة المرتبط بهذا العنصر
  @override
  State<TransfersHistoryPage> createState() => _TransfersHistoryPageState();
}

// حالة الويدجت TransfersHistoryPage: تدير بيانات الشاشة وتفاعلاتها
class _TransfersHistoryPageState extends State<TransfersHistoryPage> {
  final _service = TransfersService();
  List<JMap> _rows = [];
  // فلتر التاريخ: آخر سبعة أيام افتراضيًا
  DateTime _from = DateRangeField.defaultFrom();
  DateTime _to = DateRangeField.defaultTo();

  // الصفوف داخل نطاق التاريخ المختار
  List<JMap> get _visibleRows => _rows.where((row) {
        final date = DateTime.tryParse(row['date']?.toString() ?? '');
        if (date == null) return true;
        final day = DateTime(date.year, date.month, date.day);
        return !day.isBefore(_from) && !day.isAfter(_to);
      }).toList();
  bool _busy = true;
  StreamSubscription<BoxEvent>? _recordsSubscription;

  /// تجميع أحداث المزامنة المتتابعة في تحميل واحد.
  Timer? _watchDebounce;

  // يهيّئ حالة الشاشة عند إنشائها
  @override
  void initState() {
    super.initState();
    _recordsSubscription =
        CachePartitions.box('stock_transfers_box').watch().listen((_) {
      _watchDebounce?.cancel();
      _watchDebounce = Timer(const Duration(milliseconds: 300), () {
        if (mounted) _load();
      });
    });
    _load();
  }

  // يحرّر الموارد المستخدمة عند إغلاق الشاشة
  @override
  void dispose() {
    _watchDebounce?.cancel();
    _recordsSubscription?.cancel();
    super.dispose();
  }

  // يحمّل بيانات الشاشة
  Future<void> _load() async {
    return CachePartitions.run(() async {
      try {
        _rows = await _service.fetch(widget.companyCode,
            branchCode: widget.branchCode);
      } catch (_) {}
      if (mounted) setState(() => _busy = false);
    });
  }

  // يحدّث البيانات من الخادم
  Future<void> _refreshFromServer() async {
    return CachePartitions.run(() async {
      await _service.fetch(widget.companyCode,
          branchCode: widget.branchCode, forceRefresh: true);
      await _load();
    });
  }

  // يحذف تحويلًا
  Future<void> _delete(JMap r) async {
    return CachePartitions.run(() async {
      try {
        await _service.delete(widget.companyCode, '${r['id']}');
        await _load();
      } catch (e) {
        if (mounted)
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('$e')));
      }
    });
  }

  // يبني واجهة العنصر ويعيد شجرة العناصر
  @override
  Widget build(BuildContext context) => CommercialPageFrame(
        companyCode: widget.companyCode,
        refreshSection: 'transfers',
        title: 'معاينة التحويلات المخزنية',
        child: _busy
            ? const Center(child: CircularProgressIndicator())
            : RefreshIndicator(
                onRefresh: _refreshFromServer,
                child: ListView(
                  padding: const EdgeInsets.all(14),
                  children: [
                    DateRangeField(
                      from: _from,
                      to: _to,
                      onFromChanged: (value) => setState(() => _from = value),
                      onToChanged: (value) => setState(() => _to = value),
                    ),
                    const SizedBox(height: 10),
                    ..._visibleRows.map((r) {
                    final title =
                        'تحويل ${r['serial']} · ${r['from_branch_code']}/${r['from_store_code']} ← ${r['to_branch_code']}/${r['to_store_code']}';
                    final amount = n(r['total'] ??
                        r['amount'] ??
                        ((r['items'] is List)
                            ? (r['items'] as List)
                                .whereType<Map>()
                                .fold<double>(
                                    0,
                                    (sum, item) =>
                                        sum +
                                        n(item['quantity']) * n(item['price']))
                            : 0));
                    return GlassCard(
                      margin: const EdgeInsets.all(4),
                      padding: EdgeInsets.zero,
                      child: ListTile(
                        title: Text(title),
                        subtitle: Text(
                          '${r['date']} · ${money(amount)}'
                          '${r['sync_status'] == 'pending' ? ' · بانتظار المزامنة' : ''}'
                          '${r['sync_status'] == 'error' ? ' · تعذرت المزامنة' : ''}'
                          '${r['sync_status'] == 'conflict' ? ' · تغيّر على جهاز آخر؛ حدّث القائمة' : ''}',
                        ),
                        trailing: Wrap(children: [
                          if (PermissionsService().canEditStockTransfer)
                            IconButton(
                              icon: const Icon(Icons.edit),
                              onPressed: () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => StockTransfersPage(
                                    companyCode: widget.companyCode,
                                    branchCode: widget.branchCode,
                                    userName: widget.userName,
                                    editItem: r,
                                  ),
                                ),
                              ).then((_) => _load()),
                            ),
                          if (PermissionsService()
                              .hasPermission('التحويلات المخزنية', 'حذف'))
                            IconButton(
                                icon: const Icon(Icons.delete_outline),
                                onPressed: () => _delete(r)),
                        ]),
                      ),
                    );
                  }).toList(),
                  ],
                ),
              ),
      );
}
