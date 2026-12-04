// frontend/lib/views/dashboard/commercial/customer_balances_page.dart
import '../../widgets/glass_card.dart';
import '../../../services/cache_partitions.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import '../../../services/commercial_service.dart';
import 'commercial_shared.dart';

// صفحة أرصدة العملاء
class CustomerBalancesPage extends StatefulWidget {
  final String companyCode;
  final String? branchCode;
  const CustomerBalancesPage(
      {super.key, required this.companyCode, this.branchCode});
  @override
  State<CustomerBalancesPage> createState() => _CustomerBalancesPageState();
}

// حالة الويدجت CustomerBalancesPage: تدير بيانات الشاشة وتفاعلاتها
class _CustomerBalancesPageState extends State<CustomerBalancesPage> {
  final _service = CommercialService();
  List<JMap> _rows = [];
  bool _busy = true;
  final List<StreamSubscription<BoxEvent>> _subscriptions = [];

  /// تجميع أحداث المزامنة المتتابعة في تحميل واحد.
  Timer? _watchDebounce;
  // يهيّئ الحالة ويشترك في تغيّرات التخزين المحلي
  @override
  void initState() {
    super.initState();
    for (final name in [
      'sales_box',
      'sales_returns_box',
      'customer_payments_box'
    ]) {
      _subscriptions.add(CachePartitions.box(name).watch().listen((_) {
        _watchDebounce?.cancel();
        _watchDebounce = Timer(const Duration(milliseconds: 300), () {
          if (mounted) _load();
        });
      }));
    }
    _load();
  }

  // يحمّل بيانات الشاشة
  @override
  void dispose() {
    _watchDebounce?.cancel();
    for (final subscription in _subscriptions) {
      subscription.cancel();
    }
    super.dispose();
  }

  // يحمّل بيانات الشاشة
  Future<void> _load() async {
    return CachePartitions.run(() async {
      try {
        final balances = await _service.customerBalances(widget.companyCode,
            branchCode: widget.branchCode);
        _rows = balances
            .map((r) => {
                  'code': r['customer_code'],
                  'name': r['customer_name'],
                  'balance': n(r['balance'])
                })
            .toList();
      } catch (_) {}
      if (mounted) setState(() => _busy = false);
    });
  }

  // يحدّث البيانات من الخادم
  Future<void> _refreshFromServer() async {
    return CachePartitions.run(() async {
      await _service.customerBalances(widget.companyCode,
          branchCode: widget.branchCode, forceRefresh: true);
      await _load();
    });
  }

  // يبني واجهة الصفحة
  @override
  Widget build(BuildContext context) => CommercialPageFrame(
        companyCode: widget.companyCode,
        lastSyncKey: 'last_sync_sales_${widget.companyCode}',
        refreshSection: 'sales',
        title: 'أرصدة العملاء',
      child: _busy
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _refreshFromServer,
              child: ListView(
                padding: const EdgeInsets.all(14),
                children: _rows
                    .map<Widget>((r) => GlassCard(
                          margin: const EdgeInsets.all(4),
                          padding: EdgeInsets.zero,
                          child: ListTile(
                            title: Text('${r['name']}'),
                            subtitle: Text('كود ${r['code']}'),
                            trailing: Text(
                              money(n(r['balance'])),
                              style:
                                  const TextStyle(fontWeight: FontWeight.bold),
                            ),
                          ),
                        ))
                    .toList(),
              )));
}
