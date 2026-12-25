// frontend/lib/views/dashboard/commercial/customer_payments_page.dart
import '../../../services/cache_partitions.dart';
import '../../../core/theme.dart';
import '../../../services/page_defaults_service.dart';
import '../../widgets/transaction_date_field.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../../services/commercial_service.dart';
import '../../../services/permissions_service.dart';
import '../../../services/form_draft_store.dart';
import 'commercial_shared.dart';

// صفحة تحصيل مبالغ من العملاء
class CustomerPaymentsPage extends StatefulWidget {
  final String companyCode;
  final String? branchCode;
  final String? userName;
  final JMap? editItem;
  const CustomerPaymentsPage(
      {super.key,
      required this.companyCode,
      this.branchCode,
      this.userName,
      this.editItem});
  // ينشئ كائن الحالة المرتبط بهذه الصفحة
  @override
  State<CustomerPaymentsPage> createState() => _CustomerPaymentsPageState();
}

// حالة الويدجت CustomerPaymentsPage: تدير بيانات الشاشة وتفاعلاتها
class _CustomerPaymentsPageState extends State<CustomerPaymentsPage> {
  final _service = CommercialService();
  final _amount = TextEditingController();
  List<JMap> _customers = [], _branches = [], _methods = [], _safes = [];
  String? _customer, _branch, _method, _safe;
  // تاريخ الحركة
  DateTime _date = DateTime.now();
  bool _busy = false;

  // القيم الافتراضية عند الفتح
  String? _initialCustomer, _initialBranch, _initialMethod, _initialSafe;

  // مسودة الكتابة المحلية
  late final FormDraft _draft = FormDraft(
    pageId: DraftPages.customerPayment,
    recordId: widget.editItem?['id']?.toString(),
    snapshot: _draftSnapshot,
    restore: _draftRestore,
  );

  // يطبّق افتراضيات صفحة التحصيلات المحفوظة على الحقول التي لم تُلمس
  Future<void> _applyPageDefaults() async {
    if (widget.editItem != null) return;
    final company = widget.companyCode;
    await PageDefaultsService().ensureLoaded(company);
    if (!mounted) return;
    final defaults = PageDefaultsService();
    final branch =
        defaults.pick(company, 'collections', 'branch', _branches, 'code');
    final customer =
        defaults.pick(company, 'collections', 'customer', _customers, 'code');
    final method =
        defaults.pick(company, 'collections', 'method', _methods, 'name');
    final safe = defaults.pick(company, 'collections', 'safe', _safes, 'name');
    if (branch == null && customer == null && method == null && safe == null) {
      return;
    }
    setState(() {
      if (branch != null && _branch == _initialBranch) _branch = branch;
      if (customer != null && _customer == _initialCustomer) {
        _customer = customer;
      }
      if (method != null && _method == _initialMethod) _method = method;
      if (safe != null && _safe == _initialSafe) _safe = safe;
      _initialBranch = _branch;
      _initialCustomer = _customer;
      _initialMethod = _method;
      _initialSafe = _safe;
    });
  }

  // يتحقق من البيانات ويحفظها
  @override
  void initState() {
    super.initState();
    _customers = catalog(widget.companyCode, 'customers');
    _branches = catalog(widget.companyCode, 'branches')
        .where((b) => PermissionsService().canAccessBranch('${b['code']}'))
        .toList();
    _methods = catalog(widget.companyCode, 'payment_methods');
    _safes = catalog(widget.companyCode, 'safes');
    _branch = widget.editItem?['branch_code']?.toString() ??
        widget.branchCode ??
        _branches.firstOrNull?['code']?.toString();
    _customer = widget.editItem?['customer_code']?.toString() ??
        _customers.firstOrNull?['code']?.toString();
    _method = ((widget.editItem?['payments'] as List?)?.firstOrNull
                as Map?)?['method']
            ?.toString() ??
        _methods.firstOrNull?['name']?.toString();
    _safe = ((widget.editItem?['payments'] as List?)?.firstOrNull
                as Map?)?['treasury']
            ?.toString() ??
        _safes.firstOrNull?['name']?.toString();
    if (widget.editItem != null)
      _amount.text = '${widget.editItem!['amount'] ?? 0}';
    _initialCustomer = _customer;
    _initialBranch = _branch;
    _initialMethod = _method;
    _initialSafe = _safe;
    _applyPageDefaults();
    _draft.bind([_amount]);
    _draft.load().then((_) {
      if (mounted) setState(() {});
    });
  }

  // يلتقط ما كُتب في الصفحة للمسودة
  Map<String, dynamic> _draftSnapshot() {
    final amount = _amount.text.trim();
    final unchanged = _customer == _initialCustomer &&
        _branch == _initialBranch &&
        _method == _initialMethod &&
        _safe == _initialSafe;
    if (amount.isEmpty && unchanged) return const {};
    return {
      'amount': amount,
      'customer': _customer,
      'branch': _branch,
      'method': _method,
      'safe': _safe,
    };
  }

  // يعيد ما كُتب من المسودة إلى الحقول
  Future<void> _draftRestore(Map<String, dynamic> data) async {
    if (!mounted) return;
    setState(() {
      _amount.text = data['amount']?.toString() ?? '';
      final customer = data['customer']?.toString();
      if (customer != null &&
          _customers.any((c) => '${c['code']}' == customer)) {
        _customer = customer;
      }
      final branch = data['branch']?.toString();
      if (branch != null && _branches.any((b) => '${b['code']}' == branch)) {
        _branch = branch;
      }
      final method = data['method']?.toString();
      if (method != null && _methods.any((m) => '${m['name']}' == method)) {
        _method = method;
      }
      final safe = data['safe']?.toString();
      if (safe != null && _safes.any((s) => '${s['name']}' == safe)) {
        _safe = safe;
      }
    });
  }

  // يحرّر الموارد المستخدمة عند إغلاق الشاشة
  @override
  void dispose() {
    _draft.flushNow();
    _draft.dispose();
    _amount.dispose();
    super.dispose();
  }

  // يتحقق من البيانات ويحفظها
  Future<void> _save() async {
    return CachePartitions.run(() async {
      if (_branch == null ||
          _customer == null ||
          _method == null ||
          _safe == null ||
          n(_amount.text) <= 0) return;
      setState(() => _busy = true);
      try {
        final c = _customers.firstWhere((e) => '${e['code']}' == _customer);
        await _service.save('customer-payments', {
          'id': widget.editItem?['id']?.toString() ?? _service.newId(),
          'company_code': widget.companyCode,
          'branch_code': _branch,
          if (widget.editItem != null)
            'base_updated_at': widget.editItem!['updated_at'],
          'serial': widget.editItem?['serial'] ?? 0,
          'date': widget.editItem?['date'] ??
              DateFormat('yyyy-MM-dd').format(_date),
          'customer_code': _customer,
          'customer_name': c['name'],
          'amount': n(_amount.text),
          'payments': [
            {'method': _method, 'treasury': _safe, 'amount': n(_amount.text)}
          ],
          'statement': 'تحصيل مديونية عميل',
          'employee': widget.userName ?? ''
        });
        // دخل الطابور أو حُفظ على الخادم: المسودة انتهت مهمتها
        await _draft.clear();
        if (widget.editItem == null) _amount.clear();
        if (mounted)
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('تم حفظ التحصيل')));
      } catch (e) {
        if (mounted)
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('$e')));
      } finally {
        if (mounted) setState(() => _busy = false);
      }
    });
  }

  // يبني واجهة الصفحة
  // رقم الإذن المعروض فوق: بيتحسب مرة لكل فرع (عرض فقط، السيرفر يخصص الفعلي)
  final Map<String, int> _serialMemo = {};
  String? _serialLabel(String? branch) {
    if (widget.editItem != null) return 'إذن رقم: ${widget.editItem!['serial']}';
    if (branch == null || branch.isEmpty) return null;
    final n = _serialMemo.putIfAbsent(branch,
        () => _service.nextSerialPreview('customer-payments', widget.companyCode, branch));
    return 'إذن رقم: $n';
  }

  @override
  Widget build(BuildContext context) => CommercialPageFrame(
        companyCode: widget.companyCode,
        lastSyncKey: 'last_sync_customer_payments_${widget.companyCode}',
        refreshSection: 'customer-payments',
        serialLabel: _serialLabel(_branch),
        title: 'تحصيل من عميل',
      child: ListView(padding: const EdgeInsets.all(16), children: [
        FormDraftBar(draft: _draft, onResolved: () => setState(() {})),
        TransactionDateField(
          value: _date,
          onChanged: (value) => setState(() => _date = value),
        ),
        const SizedBox(height: 10),
        DropdownButtonFormField<String>(
          dropdownColor: AppTheme.dropdownBackground(context),
            initialValue: _customers.any((c) => '${c['code']}' == _customer)
                ? _customer
                : null,
            decoration: const InputDecoration(labelText: 'العميل'),
            items: _customers
                .map((c) => DropdownMenuItem(
                    value: '${c['code']}', child: Text('${c['name']}')))
                .toList(),
            onChanged: (v) => setState(() => _customer = v)),
        DropdownButtonFormField<String>(
          dropdownColor: AppTheme.dropdownBackground(context),
            initialValue: _branches.any((b) => '${b['code']}' == _branch)
                ? _branch
                : null,
            decoration: const InputDecoration(labelText: 'الفرع'),
            items: _branches
                .map((b) => DropdownMenuItem(
                    value: '${b['code']}', child: Text('${b['name']}')))
                .toList(),
            onChanged: (v) => setState(() => _branch = v)),
        TextField(
            controller: _amount,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'المبلغ المحصل')),
        DropdownButtonFormField<String>(
          dropdownColor: AppTheme.dropdownBackground(context),
            initialValue:
                _methods.any((m) => '${m['name']}' == _method) ? _method : null,
            decoration: const InputDecoration(labelText: 'طريقة الدفع'),
            items: _methods
                .map((m) => DropdownMenuItem(
                    value: '${m['name']}', child: Text('${m['name']}')))
                .toList(),
            onChanged: (v) => setState(() => _method = v)),
        DropdownButtonFormField<String>(
          dropdownColor: AppTheme.dropdownBackground(context),
            initialValue:
                _safes.any((s) => '${s['name']}' == _safe) ? _safe : null,
            decoration: const InputDecoration(labelText: 'الخزينة'),
            items: _safes
                .map((s) => DropdownMenuItem(
                    value: '${s['name']}', child: Text('${s['name']}')))
                .toList(),
            onChanged: (v) => setState(() => _safe = v)),
        const SizedBox(height: 14),
        FilledButton.icon(
            onPressed: _busy ? null : _save,
            icon: const Icon(Icons.save),
            label: const Text('تسجيل التحصيل'))
      ]));
}
