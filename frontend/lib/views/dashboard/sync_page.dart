// frontend/lib/views/dashboard/sync_page.dart
// صفحة "المزامنة": العمليات المحفوظة على الجهاز ولم تُرفع (تبويب 1)
// والعمليات التي رفضها الخادم (تبويب 2). كل مستخدم يرى عملياته فقط.
// القراءة من صناديق الطابور المحلية فقط: لا نداءات للخادم ولا جداول ملخصات.
// إعادة الرفع فقط: لا حذف لعملية معلقة في هذه النسخة.
import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../../core/theme.dart';
import '../../services/cache_partitions.dart';
import '../../services/coding_service.dart';
import '../../services/commercial_service.dart';
import '../../services/connectivity_state.dart';
import '../../services/daily_service.dart';
import '../../services/employee_service.dart';
import '../../services/hr_service.dart';
import '../../services/inventory_service.dart';
import '../../services/offline_write_queue.dart';
import '../../services/supplier_service.dart';
import '../../services/supplier_settlement_service.dart';
import '../../services/treasury_transfer_service.dart';
import '../widgets/glass_card.dart';
import 'rejected_operations_page.dart';
import '../../services/price_types_service.dart';

// عملية معلقة واحدة
class PendingOperation {
  final String section;
  final String sectionLabel;
  final String key;
  final Map<String, dynamic> op;
  const PendingOperation(
      {required this.section,
      required this.sectionLabel,
      required this.key,
      required this.op});

  Map<String, dynamic> get data => op['data'] is Map
      ? Map<String, dynamic>.from(op['data'] as Map)
      : <String, dynamic>{};

  String get actionLabel => op['action'] == 'delete' ? 'حذف' : 'حفظ';

  List<String> get summary {
    if (section == 'commercial') {
      final id = op['id']?.toString() ?? '';
      return [if (id.isNotEmpty) 'المستند ${id.length > 8 ? id.substring(0, 8) : id}'];
    }
    if (section == 'price_types') {
      final kind = op['op']?.toString() ?? '';
      final label = switch (kind) {
        'add' => 'إضافة نوع',
        'update' => 'تعديل نوع',
        'delete' => 'حذف نوع',
        'display' => 'السعر المعروض',
        _ => 'تعديل',
      };
      return [label, if (op['name'] != null) op['name'].toString()];
    }
    if (section == 'attendance') {
      final d = data;
      return [
        if ((d['employee_code'] ?? '').toString().isNotEmpty)
          'الموظف ${d['employee_code']}',
        if ((d['date'] ?? '').toString().isNotEmpty) 'التاريخ ${d['date']}',
      ];
    }
    return RejectedOperation(
            section: section,
            sectionLabel: sectionLabel,
            key: key,
            op: op)
        .summary;
  }
}

class SyncPage extends StatefulWidget {
  final String companyCode;
  final int initialTab; // 0 معلّق، 1 مرفوض

  const SyncPage({super.key, required this.companyCode, this.initialTab = 0});

  // صندوق الطابور لكل قسم (نفس الصناديق التي يقرؤها مؤشر الرفع)
  static const Map<String, String> _boxes = {
    'purchases': 'purchases_pending_box',
    'inventory': 'inventory_pending_box',
    'settlements': 'supplier_settlement_pending_box',
    'treasury': 'treasury_pending_box',
    'coding': 'coding_pending_box',
    'vacations': 'vacations_pending_box',
    'employees': 'employees_pending_box',
    'adjustments': 'adjustments_pending_box',
    'journal': 'journal_pending_box',
    'employee_settings': 'employee_settings_pending_box',
    'commercial': 'commercial_pending_box',
    'attendance': 'hr_pending_box',
  };

  static const Map<String, String> _labels = {
    'purchases': 'مشتريات',
    'inventory': 'جرد',
    'settlements': 'تسويات موردين',
    'treasury': 'تحويلات خزنة',
    'coding': 'تكويد',
    'vacations': 'إجازات',
    'employees': 'موظفون',
    'adjustments': 'خصومات وتسويات موظفين',
    'journal': 'اليومية',
    'employee_settings': 'إعدادات موظفين',
    'commercial': 'عمليات تجارية',
    'attendance': 'حضور',
  };

  static const Map<String, String> _commercialKinds = {
    'sales': 'مبيعات',
    'returns': 'مرتجعات مبيعات',
    'customer-payments': 'تحصيلات',
    'transfers': 'تحويلات مخزون',
  };

  // العمليات المعلقة (غير المرفوضة) لهذا المستخدم وهذه الشركة
  static List<PendingOperation> collectPending(String companyCode) {
    final me = FirebaseAuth.instance.currentUser?.uid ?? '';
    final out = <PendingOperation>[];
    _boxes.forEach((section, boxName) {
      try {
        if (!CachePartitions.isBoxOpen(boxName)) return;
        final box = CachePartitions.box(boxName);
        for (final k in box.keys) {
          final raw = box.get(k);
          if (raw is! Map) continue;
          if (raw['discarded'] == true || raw['blocked_conflict'] == true) {
            continue;
          }
          if (raw['company_code']?.toString() != companyCode) continue;
          final owner = raw['user_uid']?.toString() ?? '';
          if (owner.isNotEmpty && me.isNotEmpty && owner != me) continue;
          var label = _labels[section] ?? section;
          if (section == 'commercial') {
            label = _commercialKinds[raw['kind']?.toString()] ?? label;
          }
          out.add(PendingOperation(
              section: section,
              sectionLabel: label,
              key: k.toString(),
              op: Map<String, dynamic>.from(raw)));
        }
      } catch (_) {}
    });
    // أنواع التسعير: طابورها في companies_box (مش صندوق pending مستقل)
    try {
      final ops = PriceTypesService.instance.pendingOps(companyCode);
      for (var i = 0; i < ops.length; i++) {
        out.add(PendingOperation(
          section: 'price_types',
          sectionLabel: 'تكويد التسعير',
          key: '${companyCode}_price_types_$i',
          op: {'action': 'save', 'data': ops[i], 'op': ops[i]['op']},
        ));
      }
    } catch (_) {}
    return out;
  }

  // يرفع قسمًا واحدًا (نفس دوال الدفع الموجودة، لا مسار جديد)
  static Future<void> syncSection(String section, String companyCode,
      {Map<String, dynamic>? sampleOp}) async {
    switch (section) {
      case 'price_types':
        await PriceTypesService.instance.flushPending(companyCode);
        break;
      case 'purchases':
        await SupplierService().syncPendingPurchases(companyCode);
        break;
      case 'inventory':
        await InventoryService().syncPendingInventory(companyCode);
        break;
      case 'settlements':
        await SupplierSettlementService().syncPendingSettlements(companyCode);
        break;
      case 'treasury':
        await TreasuryTransferService().syncPendingTransfers(companyCode);
        break;
      case 'coding':
        await CodingService().syncPendingCoding(companyCode);
        break;
      case 'vacations':
        await HRService().syncPendingVacations(companyCode);
        break;
      case 'employees':
        await EmployeeService().syncPendingEmployees(companyCode);
        break;
      case 'adjustments':
        await HRService().syncPendingAdjustments(companyCode);
        break;
      case 'journal':
        await DailyService().syncPendingJournal(companyCode);
        break;
      case 'employee_settings':
        await HRService().syncPendingEmployeeSettings(companyCode);
        break;
      case 'commercial':
        await CommercialService().syncPending(companyCode);
        break;
      case 'attendance':
        final data = sampleOp?['data'];
        final emp = data is Map ? data['employee_code']?.toString() ?? '' : '';
        if (emp.isNotEmpty) {
          await HRService()
              .commitPending(companyCode: companyCode, employeeCode: emp);
        }
        break;
    }
  }

  // عدد المعلق + المرفوض (لشارة الإعدادات)
  static int totalCount(String companyCode) {
    int n = 0;
    try {
      n += collectPending(companyCode).length;
    } catch (_) {}
    try {
      n += RejectedOperationsPage.totalRejected(companyCode);
    } catch (_) {}
    return n;
  }

  @override
  State<SyncPage> createState() => _SyncPageState();
}

class _SyncPageState extends State<SyncPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;
  Timer? _timer;
  List<PendingOperation> _pending = const [];
  int _rejected = 0;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(
        length: 2,
        vsync: this,
        initialIndex: widget.initialTab.clamp(0, 1));
    _refresh();
    unawaited(_probeConnection());
    _timer = Timer.periodic(const Duration(milliseconds: 1500), (_) => _refresh());
  }

  // نداء واحد عند الفتح (سقفه ٣ ثواني) عشان الحالة الحقيقية تظهر بدل "غير معروف"
  Future<void> _probeConnection() async {
    try {
      await ConnectivityState.reachable();
    } catch (_) {}
    if (!mounted) return;
    setState(() {});
  }

  @override
  void dispose() {
    _timer?.cancel();
    _tabs.dispose();
    super.dispose();
  }

  void _refresh() {
    List<PendingOperation> p = const [];
    int r = 0;
    try {
      p = SyncPage.collectPending(widget.companyCode);
    } catch (_) {}
    try {
      r = RejectedOperationsPage.totalRejected(widget.companyCode);
    } catch (_) {}
    if (!mounted) return;
    if (p.length != _pending.length ||
        r != _rejected ||
        _differs(p, _pending)) {
      setState(() {
        _pending = p;
        _rejected = r;
      });
    }
  }

  bool _differs(List<PendingOperation> a, List<PendingOperation> b) {
    if (a.length != b.length) return true;
    for (var i = 0; i < a.length; i++) {
      if (a[i].key != b[i].key || a[i].section != b[i].section) return true;
    }
    return false;
  }

  // إعادة رفع: نفس بوابة الصلاحية ونفس بوابة المستخدم (الطابور نفسه يرفض عمليات غيرك)
  Future<void> _reupload(List<PendingOperation> items) async {
    if (_busy || items.isEmpty) return;
    setState(() => _busy = true);
    String? failure;
    try {
      await requireOfflineWritePermission();
      // إعادة الرفع اليدوي بتتجاوز تباعد المحاولات لدورة واحدة
      OfflineWriteQueue.instance.forceNextDrain = true;
      final sections = <String, Map<String, dynamic>>{};
      for (final i in items) {
        sections.putIfAbsent(i.section, () => i.op);
      }
      for (final e in sections.entries) {
        await SyncPage.syncSection(e.key, widget.companyCode, sampleOp: e.value);
      }
    } catch (e) {
      failure = friendlyConnectivityError(e);
    }
    if (!mounted) return;
    setState(() => _busy = false);
    _refresh();
    final left = _pending.length;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(failure ??
            (left == 0
                ? 'اترفع كل حاجة.'
                : 'لسه $left عملية في الانتظار. هتتحاول تاني تلقائيًا.'))));
  }

  String get _connLabel {
    switch (ConnectivityState.status) {
      case Connectivity.online:
        return 'متصل';
      case Connectivity.offline:
        return 'أوفلاين';
      case Connectivity.unknown:
        return 'غير معروف';
    }
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        extendBodyBehindAppBar: true,
        appBar: AppBar(
          backgroundColor: AppTheme.appBarBg,
          elevation: 0,
          iconTheme: IconThemeData(color: AppTheme.textMainFor(context)),
          title: Text('المزامنة',
              style: TextStyle(
                  color: AppTheme.textMainFor(context), fontFamily: 'Cairo')),
          bottom: TabBar(
            controller: _tabs,
            labelColor: AppTheme.textMainFor(context),
            tabs: [
              Tab(text: 'في الانتظار (${_pending.length})'),
              Tab(text: 'مرفوضة ($_rejected)'),
            ],
          ),
        ),
        body: Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: AppTheme.dashGradientDeep(context),
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
          child: SafeArea(
            child: Padding(
              padding: EdgeInsets.zero,
              child: Column(children: [
                _header(context),
                if (_busy) const LinearProgressIndicator(),
                Expanded(
                  child: TabBarView(controller: _tabs, children: [
                    _pendingList(context),
                    RejectedOperationsPage(
                        companyCode: widget.companyCode, embedded: true),
                  ]),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _header(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Row(children: [
        Expanded(
          child: Text(
              'الاتصال: $_connLabel · في الانتظار ${_pending.length} · مرفوضة $_rejected',
              style: Theme.of(context).textTheme.bodyMedium),
        ),
        FilledButton.icon(
          onPressed: (_busy || _pending.isEmpty) ? null : () => _reupload(_pending),
          icon: const Icon(Icons.cloud_upload_outlined),
          label: const Text('إعادة رفع الكل'),
        ),
      ]),
    );
  }

  // تأكيد ثم تجاهل عملية مشتريات معلّقة (بلا رفع للخادم)
  Future<void> _discardPendingPurchase(PendingOperation item) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تجاهل العملية؟'),
        content: const Text(
            'العملية دي هتتشال من الانتظار ومش هتترفع تاني. '
            'استخدمها بس لو متأكد إنها خلصت على السيرفر.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('رجوع'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('تجاهل'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await SupplierService().discardPendingPurchase(item.key);
      _refresh();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تعذّر تجاهل العملية: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _pendingList(BuildContext context) {
    if (_pending.isEmpty) {
      return const Center(child: Text('مفيش عمليات في الانتظار.'));
    }
    return ListView.builder(
      padding: const EdgeInsets.all(12),
      itemCount: _pending.length,
      itemBuilder: (context, i) {
        final item = _pending[i];
        final err = item.op['last_error']?.toString() ?? '';
        return GlassCard(
          margin: const EdgeInsets.only(bottom: 10),
          child: ListTile(
            title: Text('${item.sectionLabel} · ${item.actionLabel}'),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final line in item.summary) Text(line),
                if (err.isNotEmpty)
                  Text('آخر محاولة: $err',
                      style:
                          TextStyle(color: Theme.of(context).colorScheme.error)),
              ],
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: 'إعادة رفع',
                  icon: const Icon(Icons.refresh),
                  onPressed: _busy ? null : () => _reupload([item]),
                ),
                // تجاهل عملية مشتريات خلصت على الخادم والرد ضاع — القائمة
                // أصلاً مفلترة على عمليات المستخدم الحالي وحده.
                if (item.section == 'purchases')
                  IconButton(
                    tooltip: 'تجاهل',
                    icon: const Icon(Icons.delete_outline),
                    onPressed:
                        _busy ? null : () => _discardPendingPurchase(item),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
