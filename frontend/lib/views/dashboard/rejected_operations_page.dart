// frontend/lib/views/dashboard/rejected_operations_page.dart
import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import 'package:shared_preferences/shared_preferences.dart';
import '../../core/theme.dart';
import '../widgets/glass_card.dart';

import '../../models/inventory_model.dart';
import '../../models/supplier_settlement_model.dart';
import '../../models/supplier_transaction_model.dart';
import '../../models/employee_model.dart';
import '../../pages/hr/employees/employee_form_page.dart';
import '../../services/coding_service.dart';
import '../../services/employee_service.dart';
import '../../services/hr_service.dart';
import '../../services/daily_service.dart';
import 'daily_page.dart';
import 'sync_page.dart';
import '../../services/inventory_service.dart';
import '../../services/conflict_rebase.dart';
import 'conflict_diff_dialog.dart';
import '../../services/offline_write_queue.dart';
import '../../services/supplier_service.dart';
import '../../services/supplier_settlement_service.dart';
import '../../services/treasury_transfer_service.dart';
import 'inventory_page.dart';
import 'supplier_page.dart';
import 'supplier_settlement_page.dart';
import 'treasury_transfer_page.dart';

// عنصر مرفوض واحد معروض في الشاشة
class RejectedOperation {
  final String section; // purchases | inventory | settlements | coding | treasury
  final String sectionLabel;
  final String key;
  final Map<String, dynamic> op;

  const RejectedOperation({
    required this.section,
    required this.sectionLabel,
    required this.key,
    required this.op,
  });

  // الحمولة التي أُنشئت محليًا
  Map<String, dynamic> get data => op['data'] is Map
      ? Map<String, dynamic>.from(op['data'] as Map)
      : <String, dynamic>{};

  // سبب الرفض النصي من الخادم
  String get reason {
    final raw = op['last_error']?.toString() ?? '';
    return raw.isEmpty ? 'رفض الخادم العملية' : raw;
  }

  // سطور وصفية مختصرة (الحقول الموجودة فقط)
  List<String> get summary {
    final d = data;
    String value(List<String> keys) {
      for (final k in keys) {
        final v = d[k]?.toString() ?? '';
        if (v.isNotEmpty && v != 'null' && v != '0') return v;
      }
      return '';
    }

    final parts = <String>[];
    void add(String label, List<String> keys) {
      final v = value(keys);
      if (v.isNotEmpty) parts.add('$label $v');
    }

    switch (section) {
      case 'purchases':
        add('المستند', ['doc_id']);
        add('المورد', ['supplier_name', 'supplier']);
        add('الفاتورة', ['serial']);
        add('القيمة', ['total_amount', 'totalAmount', 'amount']);
        break;
      case 'inventory':
        add('المستند', ['doc_id']);
        add('الجرد', ['serial']);
        add('المخزن', ['store_name', 'store', 'warehouse', 'warehouse_name']);
        add('الكمية', ['total_quantity', 'quantity']);
        break;
      case 'settlements':
        add('المستند', ['doc_id']);
        add('التسوية', ['serial']);
        add('المورد', ['supplier_name', 'supplier']);
        add('المبلغ', ['amount', 'total_amount']);
        break;
      case 'coding':
        add('الكود', ['code']);
        add('الاسم', ['name']);
        add('التصنيف', ['category']);
        break;
      case 'employee_settings':
        add('الموظف', ['employee_code']);
        add('الحضور', ['default_check_in']);
        add('الانصراف', ['default_check_out']);
        break;
      case 'vacations':
        add('الإجازة', ['name']);
        add('الموظف', ['employee_code']);
        add('النوع', ['type']);
        break;
      case 'journal':
        add('الإذن', ['serial', '_local_serial']);
        add('الخزينة', ['treasury']);
        add('المبلغ', ['amount']);
        add('البيان', ['statement']);
        break;
      case 'adjustments':
        add('الموظف', ['employee_code']);
        add('النوع', ['type']);
        add('المبلغ', ['amount']);
        add('السبب', ['reason']);
        break;
      case 'employees':
        add('الكود', ['code']);
        add('الاسم', ['name']);
        add('الوظيفة', ['job_title']);
        break;
      case 'treasury':
        add('التحويل', ['serial']);
        add('من', ['from_treasury']);
        add('إلى', ['to_treasury']);
        add('المبلغ', ['amount']);
        break;
    }
    add('التاريخ', ['date']);
    add('الفرع', ['branch_code']);
    return parts;
  }
}

// شاشة العمليات المرفوضة: الخادم رفضها بعد الحفظ المحلي
/// كل عملية محفوظة محليًا ولم يقبلها الخادم تظهر هنا بسببها النصي، مع قرار
/// واحد صريح: تجاهلها (تُسقط من الطابور وتُخفى محليًا) أو الرجوع للقسم لعمل
/// إدخال جديد. لا إعادة محاولة تلقائية لعملية مرفوضة (ستُرفض بنفس السبب).
class RejectedOperationsPage extends StatefulWidget {
  final String companyCode;

  // true = داخل تبويب صفحة المزامنة (بدون شريط علوي)
  final bool embedded;

  const RejectedOperationsPage(
      {super.key, required this.companyCode, this.embedded = false});

  // مجموع العمليات المرفوضة (للمؤشر في الصفحة الرئيسية)
  static int totalRejected(String companyCode) {
    return collect(companyCode).length;
  }

  // يجمع المرفوضات من كل الأقسام (كل قسم يقرأ صندوقه فقط)
  static List<RejectedOperation> collect(String companyCode) {
    final out = <RejectedOperation>[];
    void add(String section, String label,
        List<Map<String, dynamic>> ops) {
      final me = FirebaseAuth.instance.currentUser?.uid ?? '';
      for (final op in ops) {
        final key = op['_key']?.toString() ?? '';
        if (key.isEmpty) continue;
        // كل مستخدم يرى عملياته فقط
        final owner = op['user_uid']?.toString() ?? '';
        if (owner.isNotEmpty && me.isNotEmpty && owner != me) continue;
        out.add(RejectedOperation(
            section: section, sectionLabel: label, key: key, op: op));
      }
    }

    try {
      add('purchases', 'مشتريات', SupplierService().rejectedPurchases(companyCode));
    } catch (_) {}
    try {
      add('inventory', 'جرد', InventoryService().rejectedInventory(companyCode));
    } catch (_) {}
    try {
      add('settlements', 'تسويات موردين',
          SupplierSettlementService().rejectedSettlements(companyCode));
    } catch (_) {}
    try {
      add('coding', 'تكويد', CodingService().rejectedCoding(companyCode));
    } catch (_) {}
    try {
      add('vacations', 'إجازات', HRService().rejectedVacations(companyCode));
    } catch (_) {}
    try {
      add('employee_settings', 'إعدادات موظفين',
          HRService().rejectedEmployeeSettings(companyCode));
    } catch (_) {}
    try {
      add('journal', 'اليومية', DailyService().rejectedJournal(companyCode));
    } catch (_) {}
    try {
      add('adjustments', 'خصومات وتسويات موظفين',
          HRService().rejectedAdjustments(companyCode));
    } catch (_) {}
    try {
      add('employees', 'موظفون', EmployeeService().rejectedEmployees(companyCode));
    } catch (_) {}
    try {
      add('treasury', 'تحويلات خزنة',
          TreasuryTransferService().rejectedTransfers(companyCode));
    } catch (_) {}
    return out;
  }

  // ينشئ كائن الحالة المرتبط بهذا العنصر
  @override
  State<RejectedOperationsPage> createState() => _RejectedOperationsPageState();
}

// حالة شاشة العمليات المرفوضة
class _RejectedOperationsPageState extends State<RejectedOperationsPage> {
  List<RejectedOperation> _items = const [];
  bool _busy = false;

  // يهيّئ حالة الشاشة عند إنشائها
  @override
  void initState() {
    super.initState();
    _reload();
  }

  // يعيد تحميل المرفوضات
  void _reload() {
    final items = RejectedOperationsPage.collect(widget.companyCode);
    if (mounted) setState(() => _items = items);
  }

  // هل الرفض سببه تعارض نسخة (السجل اتعدل عند حد تاني)؟
  bool _isConflict(RejectedOperation item) {
    if (item.op['blocked_conflict'] == true) return true;
    final reason = item.reason;
    return reason.contains('409') || reason.contains('أعد تحميل');
  }

  // يجيب أحدث نسخة من السيرفر، يدمج شغل المستخدم، ويرجّع العملية للطابور
  Future<void> _refreshAndRetry(RejectedOperation item) async {
    setState(() => _busy = true);
    String? failure;
    try {
      await requireOfflineWritePermission();
      var result = await ConflictRebase.retry(
          section: item.section,
          companyCode: widget.companyCode,
          key: item.key,
          op: item.op);
      if (result.outcome == RebaseOutcome.needsConfirmation) {
        if (!mounted) return;
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('السجل اتعدّل عند حد تاني'),
            content: const Text(
                'السجل ده اتعدّل عند مستخدم تاني بعد ما شفته.\n\n'
                'تحب تحذفه برضه؟ الحذف هيمشي على النسخة الجديدة، '
                'والتعديل اللي عمله المستخدم التاني هيتلغى مع الحذف.'),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('سيب الحذف')),
              TextButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('احذفه برضه')),
            ],
          ),
        );
        if (confirmed != true) {
          if (mounted) setState(() => _busy = false);
          return;
        }
        result = await ConflictRebase.retry(
            section: item.section,
            companyCode: widget.companyCode,
            key: item.key,
            op: item.op,
            confirmDelete: true);
      }
      if (result.outcome == RebaseOutcome.needsResolution) {
        if (!mounted) return;
        final choices = await showConflictDiffDialog(context, result.fields);
        if (choices == null) {
          if (mounted) setState(() => _busy = false);
          return;
        }
        result = await ConflictRebase.retry(
            section: item.section,
            companyCode: widget.companyCode,
            key: item.key,
            op: item.op,
            choices: choices);
      }
      switch (result.outcome) {
        case RebaseOutcome.requeued:
          break;
        case RebaseOutcome.needsConfirmation:
        case RebaseOutcome.needsResolution:
          break;
        case RebaseOutcome.serverMissing:
          if (!mounted) return;
          final drop = await showServerMissingDialog(context, result.fields);
          if (drop == true) {
            if (mounted) setState(() => _busy = false);
            await _discard(item);
            return;
          }
          break;
        case RebaseOutcome.unsupported:
          failure = 'القسم ده لسه مش بيدعم إعادة المحاولة بالنسخة الجديدة.';
          break;
      }
    } catch (e) {
      failure = e.toString();
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (failure != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(failure)));
    }
    _reload();
  }

  // يعيد محاولة العملية المرفوضة كما هي بعد مراجعة السبب
  Future<void> _retry(RejectedOperation item) async {
    final agreed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('إعادة محاولة رفع العملية؟'),
        content: Text(
            '${item.sectionLabel} · ${item.summary.take(3).join(' · ')}\n\n'
            'سبب الرفض السابق: ${item.reason}\n\n'
            'هترجع الطابور كما هي وتترفع تاني. لو السبب لسه موجود هترجع هنا '
            'بنفس الرفض.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('إعادة المحاولة')),
        ],
      ),
    );
    if (agreed != true) return;
    if (!mounted) return;
    setState(() => _busy = true);
    String? failure;
    try {
      // بوابة الصلاحية: إعادة المحاولة كتابة، فبتخضع لنفس شرط العمل أوفلاين
      await requireOfflineWritePermission();
      switch (item.section) {
        case 'purchases':
          await SupplierService().retryRejectedPurchase(item.key);
          unawaited(SupplierService()
              .syncPendingPurchases(widget.companyCode));
          break;
        case 'inventory':
          await InventoryService().retryRejectedInventory(item.key);
          unawaited(InventoryService()
              .syncPendingInventory(widget.companyCode));
          break;
        case 'settlements':
          await SupplierSettlementService()
              .retryRejectedSettlement(item.key);
          unawaited(SupplierSettlementService()
              .syncPendingSettlements(widget.companyCode));
          break;
        case 'coding':
          await CodingService().retryRejectedCoding(item.key);
          unawaited(CodingService().syncPendingCoding(widget.companyCode));
          break;
        case 'vacations':
          await HRService().retryRejectedVacation(item.key);
          unawaited(HRService().syncPendingVacations(widget.companyCode));
          break;
        case 'employee_settings':
          await HRService().retryRejectedEmployeeSettings(item.key);
          unawaited(
              HRService().syncPendingEmployeeSettings(widget.companyCode));
          break;
        case 'journal':
          await DailyService().retryRejectedJournal(item.key);
          unawaited(DailyService().syncPendingJournal(widget.companyCode));
          break;
        case 'adjustments':
          await HRService().retryRejectedAdjustment(item.key);
          unawaited(HRService().syncPendingAdjustments(widget.companyCode));
          break;
        case 'employees':
          await EmployeeService().retryRejectedEmployee(item.key);
          unawaited(EmployeeService().syncPendingEmployees(widget.companyCode));
          break;
        case 'treasury':
          await TreasuryTransferService().retryRejectedTransfer(item.key);
          unawaited(TreasuryTransferService()
              .syncPendingTransfers(widget.companyCode));
          break;
      }
    } catch (e) {
      failure = e.toString();
    }
    if (!mounted) return;
    setState(() => _busy = false);
    _reload();
    if (failure != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(failure)),
      );
    }
  }

  // يسقط العملية المرفوضة بقرار المستخدم
  Future<void> _discard(RejectedOperation item) async {
    final agreed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تجاهل العملية المرفوضة؟'),
        content: Text(
            '${item.sectionLabel} · ${item.summary.take(3).join(' · ')}\n\n'
            'لن تُرفع للخادم بعد الآن، وستختفي من القوائم. الإدخال نفسه لن يُحفظ على الخادم — إن كان مطلوبًا فأعد إدخاله من القسم.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('تجاهل')),
        ],
      ),
    );
    if (agreed != true) return;
    setState(() => _busy = true);
    try {
      switch (item.section) {
        case 'purchases':
          await SupplierService()
              .discardRejectedPurchase(widget.companyCode, item.key);
          break;
        case 'inventory':
          await InventoryService().discardRejectedInventory(item.key);
          break;
        case 'settlements':
          await SupplierSettlementService()
              .discardRejectedSettlement(item.key);
          break;
        case 'coding':
          await CodingService().discardRejectedCoding(item.key);
          break;
        case 'vacations':
          await HRService()
              .discardRejectedVacation(widget.companyCode, item.key);
          break;
        case 'employee_settings':
          await HRService()
              .discardRejectedEmployeeSettings(widget.companyCode, item.key);
          break;
        case 'journal':
          await DailyService()
              .discardRejectedJournal(widget.companyCode, item.key);
          break;
        case 'adjustments':
          await HRService()
              .discardRejectedAdjustment(widget.companyCode, item.key);
          break;
        case 'employees':
          await EmployeeService()
              .discardRejectedEmployee(widget.companyCode, item.key);
          break;
        case 'treasury':
          await TreasuryTransferService().discardRejectedTransfer(item.key);
          break;
      }
    } catch (_) {}
    if (!mounted) return;
    setState(() => _busy = false);
    _reload();
  }

  // يفتح القسم نفسه في وضع التعديل على نفس السجل المرفوض.
  // الحفظ من الصفحة يعيد إدراج العملية في الطابور كعملية عادية معلّقة
  // (نفس المفتاح ونفس الهوية، مراجعة أعلى، وبدون سبب الرفض القديم).
  Future<void> _editRejected(RejectedOperation item) async {
    final raw = item.op['data'];
    if (raw is! Map) return;
    final data = Map<String, dynamic>.from(raw);
    final prefs = await SharedPreferences.getInstance();
    final userName = prefs.getString('user_name');
    if (!mounted) return;

    final agreed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تعديل العملية وإعادة رفعها'),
        content: const Text(
            'هتفتح شاشة القسم على نفس السجل. عدّل اللي اتسبب في الرفض واحفظ.\n\n'
            'السجل هيبقى في الطابور من جديد، وهيرجع يترفع تلقائيًا لما النت يبقى موجود. '
            'لو الخادم رفضه تاني، هيرجع هنا بالسبب الجديد.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('تعديل')),
        ],
      ),
    );
    if (agreed != true || !mounted) return;

    Widget? page;
    switch (item.section) {
      case 'purchases':
        page = SupplierPage(
          companyCode: widget.companyCode,
          selectedBranchCode: data['branch_code']?.toString(),
          userName: userName,
          editItem: SupplierTransactionModel.fromMap(data),
        );
        break;
      case 'inventory':
        page = InventoryPage(
          companyCode: widget.companyCode,
          selectedBranchCode: data['branch_code']?.toString(),
          editItem: InventoryModel.fromMap(data),
        );
        break;
      case 'settlements':
        page = SupplierSettlementPage(
          companyCode: widget.companyCode,
          selectedBranchCode: data['branch_code']?.toString(),
          userName: userName,
          editItem: SupplierSettlementModel.fromMap(data),
        );
        break;
      case 'employees':
        if (item.op['action'] == 'delete') {
          page = null;
        } else {
          page = EmployeeFormPage(
            companyCode: widget.companyCode,
            employee: EmployeeModel.fromMap(data),
          );
        }
        break;
      case 'journal':
        if (item.op['action'] == 'delete') {
          page = null;
        } else {
          page = DailyPage(
            companyCode: widget.companyCode,
            selectedBranchCode: data['branch_code']?.toString(),
            userName: userName,
            editItem: {...data, 'serial': data['_local_serial']},
          );
        }
        break;
      case 'treasury':
        page = TreasuryTransferPage(
          companyCode: widget.companyCode,
          userName: userName,
          selectedBranchCode: data['branch_code']?.toString(),
          editItem: data,
        );
        break;
      default:
        page = null;
    }

    if (page == null) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(
            content: Text('التعديل مش متاح للقسم ده — افتح القسم وأعد الإدخال')),
      );
      return;
    }

    await Navigator.push(context, MaterialPageRoute(builder: (_) => page!));
    if (mounted) _reload();
  }

  // يبني الواجهة
  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        extendBodyBehindAppBar: !widget.embedded,
        appBar: widget.embedded
            ? null
            : AppBar(
            backgroundColor: AppTheme.appBarBg,
            elevation: 0,
            iconTheme: IconThemeData(color: AppTheme.textMainFor(context)),
            title: Text('عمليات لم تُقبل من الخادم',
                style: TextStyle(
                    color: AppTheme.textMainFor(context),
                    fontFamily: 'Cairo'))),
        backgroundColor: widget.embedded ? Colors.transparent : null,
        body: Container(
          decoration: widget.embedded
              ? null
              : BoxDecoration(
            gradient: LinearGradient(
              colors: AppTheme.dashGradientIndigo(context),
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
          child: SafeArea(
              child: Padding(
                  padding: EdgeInsets.only(top: widget.embedded ? 0 : kToolbarHeight),
                  child: Column(children: [
          const Padding(
            padding: EdgeInsets.all(12),
            child: Text(
                'هذه عمليات حُفظت على جهازك ورفضها الخادم. البيانات لم تُحفظ على الخادم بعد.'),
          ),
          if (_busy) const LinearProgressIndicator(),
          Expanded(
            child: _items.isEmpty
                ? const Center(child: Text('لا توجد عمليات مرفوضة.'))
                : ListView.builder(
                    padding: const EdgeInsets.all(12),
                    itemCount: _items.length,
                    itemBuilder: (context, index) {
                      final item = _items[index];
                      return GlassCard(
                        margin: const EdgeInsets.only(bottom: 10),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(item.sectionLabel,
                                  style:
                                      Theme.of(context).textTheme.titleMedium),
                              const SizedBox(height: 4),
                              for (final line in item.summary)
                                Text(line,
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodyMedium),
                              const SizedBox(height: 6),
                              Text('سبب الرفض: ${item.reason}',
                                  style: TextStyle(
                                      color:
                                          Theme.of(context).colorScheme.error)),
                              Align(
                                alignment: AlignmentDirectional.centerEnd,
                                // Wrap بدل Row: نفس الشكل لما الأزرار تسع، وينزل سطر لو زرار
                                // «تحديث وإعادة المحاولة» زاد العرض بدل ما يطلع overflow.
                                child: Wrap(
                                  alignment: WrapAlignment.end,
                                  children: [
                                    if (_isConflict(item))
                                      ConflictRetryButton(
                                          busy: _busy,
                                          onPressed: () =>
                                              _refreshAndRetry(item)),
                                    TextButton.icon(
                                      onPressed: _busy
                                          ? null
                                          : () => _retry(item),
                                      icon: const Icon(Icons.refresh),
                                      label: const Text('إعادة المحاولة'),
                                    ),
                                    TextButton.icon(
                                      onPressed: _busy
                                          ? null
                                          : () => _editRejected(item),
                                      icon: const Icon(Icons.edit_outlined),
                                      label: const Text('تعديل'),
                                    ),
                                    TextButton.icon(
                                      onPressed: _busy
                                          ? null
                                          : () => _discard(item),
                                      icon: const Icon(Icons.delete_outline),
                                      label: const Text('تجاهل'),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ])))),
      ),
    );
  }
}

// شريط تنبيه في الصفحة الرئيسية يظهر فقط عند وجود مرفوضات
class RejectedOperationsBanner extends StatefulWidget {
  final String companyCode;

  const RejectedOperationsBanner({super.key, required this.companyCode});

  // ينشئ كائن الحالة المرتبط بهذا العنصر
  @override
  State<RejectedOperationsBanner> createState() =>
      _RejectedOperationsBannerState();
}

// حالة شريط التنبيه
class _RejectedOperationsBannerState extends State<RejectedOperationsBanner> {
  int _count = 0;
  Timer? _timer;

  // يهيّئ حالة الشاشة عند إنشائها
  @override
  void initState() {
    super.initState();
    _load();
    // رفض الخادم يحدث في الخلفية: التنبيه يظهر دون انتظار تفاعل
    _timer = Timer.periodic(const Duration(seconds: 20), (_) => _load());
  }

  // يحرّر الموارد المستخدمة عند إغلاق الشاشة
  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  // يقرأ عدد المرفوضات
  void _load() {
    int count = 0;
    try {
      count = RejectedOperationsPage.totalRejected(widget.companyCode);
    } catch (_) {}
    if (mounted && count != _count) setState(() => _count = count);
  }

  // يفتح الشاشة ثم يعيد القراءة
  Future<void> _open() async {
    await Navigator.push(
        context,
        MaterialPageRoute(
            builder: (_) => SyncPage(
                companyCode: widget.companyCode, initialTab: 1)));
    _load();
  }

  // يبني الواجهة
  @override
  Widget build(BuildContext context) {
    if (_count <= 0) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: Theme.of(context).colorScheme.errorContainer,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          onTap: _open,
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(children: [
              Icon(Icons.report_problem_outlined,
                  color: Theme.of(context).colorScheme.onErrorContainer),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '$_count عملية لم يقبلها الخادم — اضغط للمراجعة',
                  style: TextStyle(
                      color: Theme.of(context).colorScheme.onErrorContainer,
                      fontWeight: FontWeight.bold),
                ),
              ),
              Icon(Icons.chevron_left,
                  color: Theme.of(context).colorScheme.onErrorContainer),
            ]),
          ),
        ),
      ),
    );
  }
}
