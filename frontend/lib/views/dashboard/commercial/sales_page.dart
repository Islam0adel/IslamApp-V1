// frontend/lib/views/dashboard/commercial/sales_page.dart
import '../../../services/code_defaults_service.dart';
import '../../../services/cache_partitions.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../../../core/theme.dart';
import '../../widgets/glass_card.dart';
import '../../../services/commercial_service.dart';
import '../../../services/permissions_service.dart';
import '../../../services/stock_balance_service.dart';
import '../../../services/form_draft_store.dart';
import '../../../services/page_defaults_service.dart';
import '../../widgets/transaction_date_field.dart';
import '../../../services/item_code_reader.dart';
import '../../../services/item_price.dart';
import 'commercial_shared.dart';

// صفحة فاتورة المبيعات
class SalesPage extends StatefulWidget {
  final String companyCode;
  final String? selectedBranchCode;
  final String? userName;
  final JMap? editItem;
  const SalesPage(
      {super.key,
      required this.companyCode,
      this.selectedBranchCode,
      this.userName,
      this.editItem});

  // ينشئ كائن الحالة المرتبط بهذا العنصر
  @override
  State<SalesPage> createState() => _SalesPageState();
}

// حالة الويدجت SalesPage: تدير بيانات الشاشة وتفاعلاتها
class _SalesPageState extends State<SalesPage> {
  // حقول أصغر على الهاتف
  bool _mini = false;
  // أوزان أعمدة سطر الصنف (كود، صنف، كمية، سعر، جملة، إجمالي) وتُضبط بالسحب
  // خلية السعر أوسع (3) عشان السعر يبان مع سهم اختيار السعر على الهاتف
  final List<double> _colW = [2, 4, 2, 3, 2, 2];
  final ValueNotifier<int> _colTick = ValueNotifier<int>(0);

  final _service = CommercialService();
  final _discount = TextEditingController(text: '0');
  final _discountPct = TextEditingController(text: '0');
  final _lines = <SaleLine>[];
  final _payments = <PayLine>[];
  final _form = GlobalKey<FormState>();
  List<JMap> _branches = [],
      _stores = [],
      _customers = [],
      _products = [],
      _methods = [],
      _safes = [],
      _people = [];
  String? _branch, _store, _customer;
  String _cashier = '', _seller = '';
  // تاريخ الحركة: بيتقفل على النهاردة لو مفيش صلاحية تغييره
  DateTime _date = DateTime.now();
  bool _busy = false, _loading = true;

  /// فاتورة آجل؟ الافتراضي: لا (الفاتورة نقدية).
  bool _credit = false;

  /// آخر حقل عدّله المستخدم في الخصم: true = النسبة، false = المبلغ.
  bool _discountByPct = false;

  /// نبضة تحديث مقصورة على قسم الإجماليات والمدفوعات، بدل إعادة بناء الصفحة كلها.
  final _totals = ValueNotifier<int>(0);

  /// فهرس بحث/كود مجهز مرة ويُعاد بناؤه عند تغيّر كتالوج الأصناف فقط.
  ProductIndex _productIndex = ProductIndex(const []);

  StreamSubscription<BoxEvent>? _catalogSubscription;
  Timer? _catalogDebounce;

  // القيم الافتراضية عند الفتح
  String? _initialBranch, _initialStore, _initialCustomer;

  // مسودة الكتابة المحلية
  late final FormDraft _draft = FormDraft(
    pageId: DraftPages.sales,
    recordId: widget.editItem?['id']?.toString(),
    snapshot: _draftSnapshot,
    restore: _draftRestore,
  );

  // ───────────────────────── الحسابات ─────────────────────────
  // يعيد سطور البيع الصالحة
  List<SaleLine> get _validSaleLines => _lines
      .where((line) =>
          (line.product['code']?.toString().isNotEmpty ?? false) &&
          n(line.qty.text) > 0)
      .toList();

  // يحسب إجمالي الأصناف قبل الخصم
  double get _subtotal =>
      _validSaleLines.fold<double>(0.0, (s, e) => s + e.amount);

  // يحسب مبلغ الخصم الفعلي
  /// مبلغ الخصم الفعلي (لا يقل عن صفر ولا يزيد عن مجموع الأصناف).
  double get _discountValue {
    final v = n(_discount.text);
    final sub = _subtotal;
    if (v < 0) return 0;
    return v > sub ? sub : v;
  }

  // يحسب الإجمالي بعد الخصم
  double get _total => _subtotal - _discountValue;

  // يحسب مجموع المبالغ المدخلة
  /// مجموع المبالغ المكتوبة في سطور الدفع.
  double get _enteredTotal =>
      _payments.fold<double>(0.0, (s, e) => s + n(e.amount.text));

  // يحدد هل أُدخل مبلغ
  bool get _hasEnteredAmount => _enteredTotal > 0.0001;

  // يحسب المبلغ المستلم فعليًا
  /// المستلم فعليًا من العميل. نقدًا: لو لم يُكتب مبلغ يُعتبر الدفع كاملًا.
  double get _received =>
      (!_credit && !_hasEnteredAmount) ? _total : _enteredTotal;

  // يحدد هل المبلغ النقدي أقل من الإجمالي
  /// نقدًا وكُتب مبلغ أقل من الإجمالي → غير مسموح إلا بتفعيل الآجل.
  bool get _cashShortfall =>
      !_credit && _hasEnteredAmount && _received < _total - 0.01;

  // يحسب المبلغ المدفوع الصافي
  /// الصافي الذي يدخل الدرج ويُحفظ كمدفوع (لا يزيد عن الإجمالي أبدًا).
  double get _paid {
    if (_received >= _total) return _total;
    if (!_credit && !_cashShortfall) return _total; // فرق تقريب بسيط
    return _received;
  }

  // يحسب الباقي المردود للعميل
  /// الباقي الذي يُرد للعميل من الدرج.
  double get _change => _received > _total + 0.005 ? _received - _total : 0.0;

  // يحسب المتبقي على العميل
  /// المتبقي على العميل (للآجل فقط).
  double get _due =>
      _credit ? (_total - _paid).clamp(0, double.infinity).toDouble() : 0.0;

  // يعيد اسم الدرج المستخدم
  String get _drawerName {
    final entered = _payments.where((p) => n(p.amount.text) > 0);
    final p = entered.isNotEmpty
        ? entered.first
        : (_payments.isNotEmpty ? _payments.first : null);
    return p?.treasury ?? '';
  }

  // يبني سطور الدفع الصافية
  /// سطور الدفع الصافية: المستلم ناقص الباقي المردود من الدرج (أول خزينة).
  List<JMap> _netPayments() {
    final paid = _paid;
    if (paid <= 0.0001) return [];
    final entered = _payments
        .where((p) => n(p.amount.text) > 0)
        .map<JMap>((p) => {
              'method': p.method,
              'treasury': p.treasury,
              'amount': n(p.amount.text)
            })
        .toList();
    if (entered.isEmpty) {
      final first = _payments.isNotEmpty ? _payments.first : null;
      return [
        {
          'method': first?.method ?? '',
          'treasury': first?.treasury ?? '',
          'amount': paid
        }
      ];
    }
    var change = _change;
    if (change > 0.0001) {
      final drawer = '${entered.first['treasury']}';
      final order = <int>[
        for (var i = 0; i < entered.length; i++)
          if ('${entered[i]['treasury']}' == drawer) i,
        for (var i = entered.length - 1; i >= 0; i--)
          if ('${entered[i]['treasury']}' != drawer) i,
      ];
      for (final i in order) {
        if (change <= 0.0001) break;
        final amount = entered[i]['amount'] as double;
        final cut = amount < change ? amount : change;
        entered[i]['amount'] = amount - cut;
        change -= cut;
      }
    }
    return entered.where((e) => (e['amount'] as double) > 0.0001).toList();
  }

  // ───────────────────────── الخصم (مبلغ ⇄ نسبة) ─────────────────────────
  // ينسّق الرقم بخانتين عشريتين
  String _fmt2(double v) {
    var s = v.toStringAsFixed(2);
    if (s.contains('.')) s = s.replaceFirst(RegExp(r'\.?0+$'), '');
    return s;
  }

  // يضبط نص الحقل إذا تغيّر
  void _setText(TextEditingController c, String t) {
    if (c.text != t) c.text = t;
  }

  // يحسب نسبة الخصم من المبلغ
  void _setDiscountPctFromAmount() {
    final sub = _subtotal;
    final pct = sub <= 0 ? 0.0 : _discountValue / sub * 100;
    _setText(_discountPct, _fmt2(pct));
  }

  // يحسب مبلغ الخصم من النسبة
  void _setDiscountAmountFromPct() {
    final pct = n(_discountPct.text).clamp(0, 100).toDouble();
    final amount = ((_subtotal * pct / 100) * 100).round() / 100;
    _setText(_discount, _fmt2(amount));
  }

  // يعيد مزامنة الخصم عند تغيّر الأصناف
  /// عند تغيّر مجموع الأصناف: نُبقي الحقل الذي عدّله المستخدم ثابتًا ونحدّث الآخر.
  void _resyncDiscount() {
    if (_discountByPct) {
      _setDiscountAmountFromPct();
    } else {
      _setDiscountPctFromAmount();
    }
  }

  // ───────────────────────── دورة الحياة ─────────────────────────
  // يهيّئ حالة الشاشة عند إنشائها
  @override
  void initState() {
    super.initState();
    // مفاتيح الكتالوج بس (اللي القوائم بتقرأها): أي مفتاح تاني ما يعملش حاجة
    _catalogSubscription = CachePartitions.box('coding_box')
        .watch()
        .listen((event) {
      if (!_isCatalogKey(event.key)) return;
      _onCatalogChanged();
    });
    _load();
  }

  // مفاتيح الكتالوج اللي الشاشة بتقرأها (مش صفوف بيانات ولا مفاتيح مشتقة)
  bool _isCatalogKey(dynamic key) {
    final text = key?.toString() ?? '';
    if (text.isEmpty) return false;
    const suffixes = [
      '_branches',
      '_customers',
      '_items',
      '_payment_methods',
      '_safes',
      '_employees',
    ];
    return suffixes.any(text.endsWith) && text.startsWith(widget.companyCode);
  }

  // يحدّث القوائم عند تغيّر الكتالوج
  /// تحديث قوائم الكتالوج عند مزامنتها من Hive دون لمس سطور الفاتورة أو المدفوعات
  /// أو الاختيارات الحالية. مُجمَّع لفترة قصيرة حتى لا تتكرر مع دفعة مزامنة واحدة.
  void _onCatalogChanged() {
    _catalogDebounce?.cancel();
    _catalogDebounce = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      setState(() {
        _branches = catalog(widget.companyCode, 'branches')
            .where((b) => PermissionsService().canAccessBranch('${b['code']}'))
            .toList();
        _customers = catalog(widget.companyCode, 'customers');
        _products = catalog(widget.companyCode, 'items');
        _productIndex = ProductIndex(_products);
        _methods = catalog(widget.companyCode, 'payment_methods');
        _safes = catalog(widget.companyCode, 'safes');
        if (_methods.isEmpty)
          _methods = [
            {'name': 'نقدي'}
          ];
        if (_safes.isEmpty)
          _safes = [
            {'name': 'نقدي'}
          ];
        _stores = storesForBranch(widget.companyCode, _branch);
      });
    });
  }

  // يحرّر الموارد المستخدمة عند إغلاق الشاشة
  @override
  void dispose() {
    _draft.flushNow();
    _draft.dispose();
    _catalogSubscription?.cancel();
    _catalogDebounce?.cancel();
    _totals.dispose();
    _discount.dispose();
    _discountPct.dispose();
    for (final x in _lines) {
      x.dispose();
    }
    for (final p in _payments) {
      p.dispose();
    }
    super.dispose();
  }

  // يحدّث الإجماليات ويعيد المزامنة
  /// تحديث مقصور على السطر المتأثر وقسم الإجماليات بدل إعادة بناء الصفحة كلها.
  void _bumpTotals() {
    if (!mounted) return;
    _resyncDiscount();
    _totals.value++;
  }

  // ينشئ سطر بيع جديدًا
  SaleLine _newSaleLine(JMap product, double quantity, double price) {
    final line = SaleLine(product, quantity, price);
    line.qty.addListener(_bumpTotals);
    line.price.addListener(_bumpTotals);
    return line;
  }

  // يحمّل بيانات الشاشة
  Future<void> _load() async {
    return CachePartitions.run(() async {
      final company = widget.companyCode;
      await PageDefaultsService().ensureLoaded(company);
      _branches = catalog(company, 'branches');
      _customers = catalog(company, 'customers');
      _products = catalog(company, 'items');
      _productIndex = ProductIndex(_products);
      _methods = catalog(company, 'payment_methods');
      _safes = catalog(company, 'safes');
      final users = CachePartitions.box('users_box')
          .get('company_$company', defaultValue: []);
      if (users is List)
        _people = users
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      final employees = CachePartitions.box('coding_box')
          .get('${company}_employees', defaultValue: []);
      if (employees is List) {
        for (final raw in employees.whereType<Map>()) {
          final employee = Map<String, dynamic>.from(raw);
          if (employee['is_deleted'] == true ||
              employee['status']?.toString() == 'inactive') continue;
          if (!_people.any((u) =>
              (u['name'] ?? u['user_name'] ?? u['email'])?.toString() ==
              employee['name']?.toString())) {
            _people.add({
              'name': employee['name']?.toString() ?? '',
              'status': employee['status'] ?? 'active'
            });
          }
        }
      }
      final allowed = _branches
          .where((b) => PermissionsService().canAccessBranch('${b['code']}'))
          .toList();
      _branches = allowed;
      final defaults = PageDefaultsService();
      final defaultBranch = defaults.pick(company, 'sales', 'branch', allowed, 'code');
      _branch = widget.editItem?['branch_code']?.toString() ??
          defaultBranch ??
          (allowed.any((b) => '${b['code']}' == widget.selectedBranchCode)
              ? widget.selectedBranchCode
              : allowed.firstOrNull?['code']?.toString());
      _stores = storesForBranch(company, _branch);
      _store = widget.editItem?['store_code']?.toString() ??
          defaults.pick(company, 'sales', 'store', _stores, 'code') ??
          _stores.firstOrNull?['code']?.toString();
      _customer = widget.editItem?['customer_code']?.toString() ??
          defaults.pick(company, 'sales', 'customer', _customers, 'code') ??
          _customers.firstOrNull?['code']?.toString();
      _cashier = widget.editItem?['cashier']?.toString() ??
          defaults.pick(company, 'sales', 'cashier', _people, 'name') ??
          widget.userName ??
          '';
      _seller = widget.editItem?['seller']?.toString() ??
          defaults.pick(company, 'sales', 'seller', _people, 'name') ??
          '';
      if (_cashier.isNotEmpty &&
          !_people.any((u) =>
              (u['name'] ?? u['user_name'] ?? u['email'])?.toString() ==
              _cashier)) _people.add({'name': _cashier});
      if (_seller.isNotEmpty &&
          !_people.any((u) =>
              (u['name'] ?? u['user_name'] ?? u['email'])?.toString() ==
              _seller)) _people.add({'name': _seller});
      if (_methods.isEmpty)
        _methods = [
          {'name': 'نقدي'}
        ];
      if (_safes.isEmpty)
        _safes = [
          {'name': 'نقدي'}
        ];
      if (_methods.isNotEmpty && _safes.isNotEmpty)
        _payments.add(PayLine(
            method: defaults.pick(company, 'sales', 'method', _methods, 'name') ??
                '${_methods.first['name']}',
            treasury:
                defaults.pick(company, 'sales', 'safe', _safes, 'name') ??
                    '${_safes.first['name']}'));
      if (widget.editItem != null) {
        final d = widget.editItem!;
        final editDate = DateTime.tryParse(d['date']?.toString() ?? '');
        if (editDate != null) _date = editDate;
        _credit = n(d['due']) > 0.009;
        _discount.text = '${d['discount'] ?? 0}';
        if (d['items'] is List)
          for (final item in d['items']) {
            if (item is Map) {
              final p = _productIndex.byCode('${item['code']}') ??
                  Map<String, dynamic>.from(item);
              _lines
                  .add(_newSaleLine(p, n(item['quantity']), n(item['price'])));
            }
          }
        if (d['payments'] is List && (d['payments'] as List).isNotEmpty) {
          for (final payment in _payments) {
            payment.dispose();
          }
          _payments.clear();
          for (final p in d['payments']) {
            if (p is Map)
              _payments.add(PayLine(
                  method: '${p['method'] ?? ''}',
                  treasury: '${p['treasury'] ?? ''}',
                  value: n(p['amount'])));
          }
        }
      }
      _ensureEntryRow();
      _discountByPct = false;
      _setDiscountPctFromAmount();
      _initialBranch = _branch;
      _initialStore = _store;
      _initialCustomer = _customer;
      _draft.bind(_draftControllers());
      _draft.load().then((_) {
        if (mounted) setState(() {});
      });
      if (mounted) setState(() => _loading = false);
    });
  }

  // كل حقول النص التي تهم المسودة
  List<TextEditingController> _draftControllers() => [
        _discount,
        _discountPct,
        for (final line in _lines) ...[
          line.code,
          line.name,
          line.qty,
          line.price
        ],
        for (final payment in _payments) payment.amount,
      ];

  // يلتقط ما كُتب في الفاتورة للمسودة
  Map<String, dynamic> _draftSnapshot() {
    final lines = _lines
        .where((line) =>
            !line.isEmpty ||
            line.qty.text.trim().isNotEmpty ||
            line.price.text.trim().isNotEmpty)
        .map((line) => {
              'code': line.code.text,
              'name': line.name.text,
              'qty': line.qty.text,
              'price': line.price.text,
            })
        .toList();
    final payments = _payments
        .where((payment) => payment.amount.text.trim().isNotEmpty)
        .map((payment) => {
              'method': payment.method,
              'treasury': payment.treasury,
              'amount': payment.amount.text,
            })
        .toList();
    final discount = _discount.text.trim();
    final discountPct = _discountPct.text.trim();
    final discountTouched = (discount.isNotEmpty && discount != '0') ||
        (discountPct.isNotEmpty && discountPct != '0');
    final unchanged = _branch == _initialBranch &&
        _store == _initialStore &&
        _customer == _initialCustomer;
    if (lines.isEmpty &&
        payments.isEmpty &&
        !discountTouched &&
        !_credit &&
        unchanged) {
      return const {};
    }
    return {
      'branch': _branch,
      'store': _store,
      'customer': _customer,
      'credit': _credit,
      'discount': _discount.text,
      'discount_pct': _discountPct.text,
      'discount_by_pct': _discountByPct,
      'lines': lines,
      'payments': payments,
    };
  }

  // يعيد ما كُتب من المسودة إلى الفاتورة
  Future<void> _draftRestore(Map<String, dynamic> data) async {
    if (!mounted) return;
    final branch = data['branch']?.toString();
    final oldLines = List<SaleLine>.from(_lines);
    final oldPayments = List<PayLine>.from(_payments);
    setState(() {
      if (branch != null && _branches.any((b) => '${b['code']}' == branch)) {
        _branch = branch;
        _stores = storesForBranch(widget.companyCode, _branch);
      }
      final store = data['store']?.toString();
      if (store != null && _stores.any((s) => '${s['code']}' == store)) {
        _store = store;
      }
      final customer = data['customer']?.toString();
      if (customer != null &&
          _customers.any((c) => '${c['code']}' == customer)) {
        _customer = customer;
      }
      _credit = data['credit'] == true;
      _discountByPct = data['discount_by_pct'] == true;
      _lines.clear();
      for (final row in (data['lines'] as List? ?? const [])) {
        if (row is! Map) continue;
        final code = row['code']?.toString() ?? '';
        final name = row['name']?.toString() ?? '';
        final product = code.isEmpty
            ? <String, dynamic>{}
            : (_productIndex.byCodeOrBarcode(code) ??
                <String, dynamic>{'code': code, 'name': name});
        final line = _newSaleLine(product, 0, 0);
        line.code.text = code;
        line.name.text = name;
        line.qty.text = row['qty']?.toString() ?? '';
        line.price.text = row['price']?.toString() ?? '';
        _lines.add(line);
      }
      _payments.clear();
      for (final row in (data['payments'] as List? ?? const [])) {
        if (row is! Map) continue;
        _payments.add(PayLine(
          method: row['method']?.toString() ?? '',
          treasury: row['treasury']?.toString() ?? '',
          value: n(row['amount']?.toString() ?? ''),
        ));
      }
      if (_payments.isEmpty && _methods.isNotEmpty && _safes.isNotEmpty) {
        _payments.add(PayLine(
            method: '${_methods.first['name']}',
            treasury: '${_safes.first['name']}'));
      }
      _discount.text = data['discount']?.toString() ?? '0';
      _discountPct.text = data['discount_pct']?.toString() ?? '0';
      _ensureEntryRow();
    });
    _draft.bind(_draftControllers());
    _bumpTotals();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final line in oldLines) {
        line.dispose();
      }
      for (final payment in oldPayments) {
        payment.dispose();
      }
    });
  }

  // ───────────────────────── سطور الأصناف ─────────────────────────
  // الصف الأول (index 0) هو دائمًا «صف الإدخال» الجاهز. عند Enter أو إضافة صنف
  // يبقى صف الإدخال مكانه في الأعلى وينزل الصنف المُدخل تحته.

  // يضمن وجود صف إدخال فارغ
  void _ensureEntryRow() {
    if (_lines.isEmpty || !_lines.first.isEmpty) {
      _lines.insert(0, _newSaleLine({}, 0, 0));
    }
    // سطور جديدة تعني حقولًا جديدة للمسودة
    _draft.bind(_draftControllers());
  }

  // ينقل التركيز إلى صف الإدخال
  void _focusEntryRow() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _lines.isNotEmpty) _lines.first.codeFocus.requestFocus();
    });
  }

  // يبدأ إدخال سطر جديد
  void _startNewEntry() {
    setState(_ensureEntryRow);
    _focusEntryRow();
  }

  // ينهي إدخال السطر وينزله إلى القائمة
  /// إنهاء السطر (Enter في الكمية/السعر أو زر ✓): ينزل السطر ويظهر صف إدخال جديد أعلاه.
  void _finishLine(SaleLine line) {
    final hasProduct = line.product['code']?.toString().isNotEmpty ?? false;
    if (!hasProduct) {
      line.codeFocus.requestFocus();
      return;
    }
    if (n(line.qty.text) <= 0) {
      line.qtyFocus.requestFocus();
      return;
    }
    _startNewEntry();
  }

  // يحذف سطر بيع
  void _removeLine(SaleLine line) {
    setState(() {
      _lines.remove(line);
      _ensureEntryRow();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => line.dispose());
  }

  // يختار الصنف للسطر
  void _selectSaleProduct(SaleLine line, JMap product,
      {double? quantity, bool focusQty = true, bool setCode = true}) {
    final sameProduct =
        line.product['code']?.toString() == product['code']?.toString();
    final oldPrice = line.price.text.trim();
    line.product = product;
    if (setCode) line.code.text = '${product['code'] ?? ''}';
    line.name.text = '${product['name'] ?? ''}';
    if (quantity != null) line.qty.text = plain(quantity);
    if (!sameProduct || oldPrice.isEmpty) {
      // السعر المختار في الافتراضيات، وإلا **أول سعر فعّال** من مفتاح
      // العرض (مش سعر البيع ثابت): سعر البيع بيظهر بس لو داخل المفتاح
      // أو مفيش أي سعر مختار.
      final _effective =
          effectivePriceKeysFor('sales', companyCode: widget.companyCode);
      final _firstKey =
          _effective.isEmpty ? 'selling_price' : _effective.first;
      line.price.text = plain(
          savedPagePrice(widget.companyCode, 'sales', product) ??
              n(catalogPriceField(
                  Map<String, dynamic>.from(product), _firstKey, 'sales')));
    }
    if (mounted) setState(() {});
    if (focusQty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) line.qtyFocus.requestFocus();
      });
    }
  }

  // يقرأ الكود بالشكل الجديد: الكود كما هو، أو ملصق داخلي فيه الوزن
  ResolvedItemCode<JMap> _resolveCode(String raw) => resolveItemCode<JMap>(
        raw,
        CodeDefaultsService.instance.value(widget.companyCode),
        _productIndex.byCodeOrBarcode,
      );

  // يقرأ الكود أثناء الكتابة: الاسم يظهر أول ما كود الصنف يكتمل،
  // والكمية تظهر لما أرقام الوزن تكتمل. نفس سلوك فاتورة المشتريات.
  void _onCodeChanged(SaleLine line, String value) {
    final resolved = _resolveCode(value);
    final product = resolved.item;
    if (product == null) {
      if (line.product.isNotEmpty) {
        setState(() {
          line.product = {};
          line.name.clear();
          line.price.text = '';
        });
      }
      return;
    }
    final same =
        line.product['code']?.toString() == product['code']?.toString();
    if (same) {
      if (resolved.fromLabel) {
        setState(() => line.qty.text = plain(resolved.quantity));
      }
      return;
    }
    _selectSaleProduct(
      line,
      product,
      quantity: resolved.fromLabel ? resolved.quantity : null,
      focusQty: false,
      setCode: false,
    );
  }

  // يعالج إدخال كود الصنف
  void _submitSaleCode(SaleLine line) {
    final value = line.code.text.trim();
    final resolved = value.isEmpty
        ? const ResolvedItemCode<JMap>()
        : _resolveCode(value);
    final product = resolved.item;
    if (product == null) {
      line.nameFocus.requestFocus();
      return;
    }
    _selectSaleProduct(line, product,
        quantity:
            n(line.qty.text) == 0 ? resolved.quantity : null);
  }

  // يضيف صنفًا من المسح
  /// إضافة صنف من مسح الكاميرا: لو موجود تزيد كميته، وإلا يُدخل في صف الإدخال وينزل تحته.
  void _addProduct(JMap p, {double quantity = 1.0}) {
    final existing = _lines
        .where((x) => '${x.product['code']}' == '${p['code']}')
        .firstOrNull;
    if (existing != null) {
      existing.qty.text = plain(n(existing.qty.text) + quantity);
      _message('زادت كمية ${p['name']} إلى ${existing.qty.text}');
      return;
    }
    setState(_ensureEntryRow);
    _selectSaleProduct(_lines.first, p,
        quantity: quantity, focusQty: false);
    setState(_ensureEntryRow);
    _message('تمت إضافة ${p['name']}');
  }

  // يفتح الماسح ويضيف الصنف
  Future<void> _scan() async {
    return CachePartitions.run(() async {
      final side = (MediaQuery.of(context).size.shortestSide - 48)
          .clamp(240.0, 450.0)
          .toDouble();
      var handled = false;
      final value = await showDialog<String>(
        context: context,
        builder: (dialogContext) => Dialog(
          clipBehavior: Clip.antiAlias,
          child: SizedBox(
            width: side,
            height: side,
            child: Stack(fit: StackFit.expand, children: [
              MobileScanner(onDetect: (capture) {
                if (handled || capture.barcodes.isEmpty) return;
                final raw = capture.barcodes.first.rawValue;
                if (raw == null || raw.isEmpty) return;
                handled = true;
                Navigator.pop(dialogContext, raw);
              }),
              PositionedDirectional(
                top: 4,
                end: 4,
                child: IconButton(
                  tooltip: 'إغلاق',
                  icon: const Icon(Icons.close, color: Colors.white),
                  onPressed: () => Navigator.pop(dialogContext),
                ),
              ),
            ]),
          ),
        ),
      );
      if (value == null || !mounted) return;
      final resolved = _resolveCode(value);
      final p = resolved.item;
      if (p != null) {
        _addProduct(p, quantity: resolved.quantity);
      } else {
        _message('الكود غير موجود في التكويد');
      }
    });
  }

  // يعرض رسالة للمستخدم
  void _message(String text) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.clearSnackBars();
    messenger.showSnackBar(SnackBar(
        content: Text(text,
            textAlign: TextAlign.center,
            style: const TextStyle(fontFamily: 'Cairo'))));
  }

  // ───────────────────────── عناصر الواجهة المشتركة ─────────────────────────
  // يبني تنسيق الحقل
  InputDecoration _fieldDecoration(String label,
          {String? hint,
          String? suffixText,
          String? errorText,
          Widget? suffixIcon,
          bool alwaysFloat = false}) =>
      InputDecoration(
          labelText: label,
          hintText: hint,
          suffixText: suffixText,
          errorText: errorText,
          suffixIcon: suffixIcon,
          floatingLabelBehavior:
              alwaysFloat ? FloatingLabelBehavior.always : null,
          isDense: true,
          border: const OutlineInputBorder(),
          labelStyle: _mini ? const TextStyle(fontSize: 11) : null,
          contentPadding: _mini
              ? const EdgeInsets.symmetric(horizontal: 8, vertical: 7)
              : const EdgeInsets.symmetric(horizontal: 12, vertical: 12));

  // يبني حقولًا متجاوبة مع العرض
  /// يوزّع الحقول في أعمدة حسب عرض الشاشة (1 / 2 / 3 / 6 أعمدة).
  // ignore: unused_element
  Widget _responsiveFields(List<Widget> children, {double spacing = 10}) =>
      LayoutBuilder(builder: (context, c) {
        final w = c.maxWidth;
        final cols = w >= 1000
            ? 6
            : w >= 720
                ? 3
                : w >= 380
                    ? 2
                    : 1;
        final itemW = ((w - spacing * (cols - 1)) / cols).floorToDouble();
        return Wrap(spacing: spacing, runSpacing: spacing, children: [
          for (final child in children) SizedBox(width: itemW, child: child)
        ]);
      });

  // يبني بطاقات متجاوبة مع العرض
  /// بطاقات أرقام (إجمالي/مستلم/باقي...) تتوزع على عمودين في الهاتف وصف واحد في الشاشات الكبيرة.
  Widget _tileWrap(List<Widget> tiles, {double spacing = 8}) =>
      LayoutBuilder(builder: (context, c) {
        final n = tiles.length;
        if (n == 0) return const SizedBox.shrink();
        final w = c.maxWidth;
        final cols = w >= 640 ? (n > 4 ? 4 : n) : (n == 1 ? 1 : 2);
        final itemW = ((w - spacing * (cols - 1)) / cols).floorToDouble();
        return Wrap(spacing: spacing, runSpacing: spacing, children: [
          for (final t in tiles) SizedBox(width: itemW, child: t)
        ]);
      });

  // يبني بطاقة إحصائية
  Widget _statTile(String label, String value,
      {Color? color, bool big = false}) {
    final c = color ?? AppTheme.accentFor(context);
    return Container(
      constraints: const BoxConstraints(minHeight: 68),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
          color: c.withAlpha(AppTheme.isDark(context) ? 26 : 15),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: c.withAlpha(110))),
      child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(label,
                style: TextStyle(fontSize: 12, fontFamily: 'Cairo', color: c)),
            const SizedBox(height: 2),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: Text(value,
                  style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      fontFamily: 'Cairo',
                      color: c)),
            ),
          ]),
    );
  }

  // يبني عنوان قسم
  Widget _sectionTitle(String text, IconData icon) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(children: [
          Icon(icon, size: 20, color: AppTheme.accentFor(context)),
          const SizedBox(width: 6),
          Text(text,
              style: TextStyle(
                  fontFamily: 'Cairo',
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: AppTheme.textMainFor(context))),
        ]),
      );

  // يبني قائمة منسدلة
  Widget _drop(String label, String? value, List<JMap> list,
          ValueChanged<String?> onChanged) =>
      DropdownButtonFormField<String>(
        dropdownColor: AppTheme.dropdownBackground(context),
          isExpanded: true,
          style: _mini
              ? TextStyle(fontSize: 12, color: AppTheme.textMainFor(context))
              : null,
          initialValue: list.any((e) => '${e['code']}' == value) ? value : null,
          decoration: _fieldDecoration(label),
          items: list
              .map((e) => DropdownMenuItem(
                  value: '${e['code']}',
                  child: Text('${e['name']}', overflow: TextOverflow.ellipsis)))
              .toList(),
          onChanged: onChanged);

  // يبني قائمة منسدلة للأشخاص
  Widget _peopleDrop(
      String label, String current, ValueChanged<String?> onChanged) {
    final names = _people
        .map(
            (u) => (u['name'] ?? u['user_name'] ?? u['email'] ?? '').toString())
        .where((n) => n.isNotEmpty)
        .toSet()
        .toList();
    return DropdownButtonFormField<String>(
      dropdownColor: AppTheme.dropdownBackground(context),
        isExpanded: true,
        style: _mini
            ? TextStyle(fontSize: 12, color: AppTheme.textMainFor(context))
            : null,
        initialValue: names.contains(current) ? current : null,
        decoration: _fieldDecoration(label),
        items: names
            .map((n) => DropdownMenuItem(
                value: n, child: Text(n, overflow: TextOverflow.ellipsis)))
            .toList(),
        onChanged: onChanged);
  }

  // يبني زر المسح
  Widget _scanButton() => SizedBox(
        height: _mini ? 38 : 48,
        child: FilledButton.tonalIcon(
          style: AppTheme.isDark(context)
              ? FilledButton.styleFrom(
                  backgroundColor: Colors.white.withValues(alpha: 0.05),
                  foregroundColor: AppTheme.textMainFor(context),
                  side: BorderSide(color: GlassStyle.cardBorder(context)))
              : null,
          onPressed: _scan,
          icon: const Icon(Icons.qr_code_scanner),
          label: const FittedBox(
              fit: BoxFit.scaleDown, child: Text('مسح بالكاميرا')),
        ),
      );

  // ───────────────────────── جدول الأصناف ─────────────────────────
  // يبني خلية إدخال في سطر البيع
  Widget _saleCell(
          {required String label,
          required bool compact,
          required TextEditingController controller,
          required FocusNode focusNode,
          TextInputType keyboard = TextInputType.text,
          TextInputAction action = TextInputAction.next,
          bool enabled = true,
          ValueChanged<String>? onChanged,
          ValueChanged<String>? onSubmitted}) =>
      TextField(
        cursorWidth: 3,
        controller: controller,
        focusNode: focusNode,
        enabled: enabled,
        keyboardType: keyboard,
        textInputAction: action,
        textAlign: TextAlign.center,
        onChanged: onChanged,
        onSubmitted: onSubmitted,
        style: const TextStyle(fontSize: 16, fontFamily: 'Cairo'),
        decoration: InputDecoration(
            hintText: compact ? null : label,
            labelText: compact ? label : null,
            isDense: true,
            contentPadding: EdgeInsets.symmetric(
                horizontal: 6, vertical: compact ? 12 : 10),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(8))),
      );

  // يبني حقل الكود
  Widget _codeField(SaleLine line, {required bool compact}) => _saleCell(
      label: 'الكود',
      compact: compact,
      controller: line.code,
      focusNode: line.codeFocus,
      onChanged: (value) => _onCodeChanged(line, value),
      onSubmitted: (_) => _submitSaleCode(line));

  // يبني حقل اسم الصنف
  Widget _nameField(SaleLine line, {required bool compact}) =>
      LayoutBuilder(builder: (context, c) {
        final fieldWidth = c.maxWidth;
        final optionsWidth = fieldWidth < 260 ? 260.0 : fieldWidth;
        return RawAutocomplete<JMap>(
          textEditingController: line.name,
          focusNode: line.nameFocus,
          displayStringForOption: (item) => '${item['name'] ?? ''}',
          optionsBuilder: (value) => _productIndex.search(value.text),
          optionsViewBuilder: (context, onSelected, options) => Align(
            alignment: Alignment.topLeft,
            child: Material(
              elevation: 4,
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(
                width: optionsWidth,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 220),
                  child: ListView(
                    padding: EdgeInsets.zero,
                    shrinkWrap: true,
                    children: options
                        .map((item) => ListTile(
                              dense: true,
                              title: Text('${item['name']}'),
                              subtitle: Text('${item['code']}'),
                              onTap: () => onSelected(item),
                            ))
                        .toList(),
                  ),
                ),
              ),
            ),
          ),
          onSelected: (item) => _selectSaleProduct(line, item,
              quantity: n(line.qty.text) == 0 ? 1.0 : null),
          fieldViewBuilder:
              (context, controller, focusNode, onFieldSubmitted) => _saleCell(
                  label: 'الصنف',
                  compact: compact,
                  controller: controller,
                  focusNode: focusNode,
                  onChanged: (value) {
                    if (line.product.isNotEmpty &&
                        line.product['name']?.toString().toLowerCase() !=
                            value.trim().toLowerCase()) {
                      line.product = {};
                      line.code.clear();
                      line.price.text = '';
                    }
                  },
                  onSubmitted: (value) {
                    final item = _products
                        .where((p) =>
                            p['name']?.toString().toLowerCase() ==
                                value.trim().toLowerCase() ||
                            p['code']?.toString() == value.trim())
                        .firstOrNull;
                    if (item == null) {
                      _message('اختر الصنف من قائمة الاقتراحات');
                    } else {
                      _selectSaleProduct(line, item,
                          quantity: n(line.qty.text) == 0 ? 1.0 : null);
                    }
                  }),
        );
      });

  // يبني حقل الكمية
  Widget _qtyField(SaleLine line, {required bool compact}) => _saleCell(
      label: 'الكمية',
      compact: compact,
      controller: line.qty,
      focusNode: line.qtyFocus,
      keyboard: const TextInputType.numberWithOptions(decimal: true),
      action: PermissionsService().canChangeSellingPrice
          ? TextInputAction.next
          : TextInputAction.done,
      onSubmitted: (_) => PermissionsService().canChangeSellingPrice
          ? line.priceFocus.requestFocus()
          : _finishLine(line));

  // يبني قائمة اختيار السعر (الأسعار المسموحة للمستخدم فقط)
  Widget _pricePicker(SaleLine line) {
    // القائمة بمفاتيح العرض وحدها: السعر اللي له صلاحية رؤيته يظهر،
    // وقرار «تغيير سعر البيع» بيطبّقه الخادم عند الحفظ (403).
    final options = allowedItemPricesFor('sales', companyCode: widget.companyCode);
    if (options.length < 2) return const SizedBox.shrink();
    return PopupMenuButton<String>(
      tooltip: 'اختيار السعر',
      padding: EdgeInsets.zero,
      icon: const Icon(Icons.arrow_drop_down, size: 18),
      onSelected: (field) {
        for (final price in options) {
          if (price.field != field) continue;
          final value =
              itemPriceOf(line.product, price, section: 'sales');
          if (value != null && mounted) {
            setState(() {
              line.price.text = plain(value);
            });
          }
          break;
        }
      },
      itemBuilder: (context) => [
        for (final price in options)
          PopupMenuItem<String>(
            value: price.field,
            child: Text(price.label,
                style: const TextStyle(fontFamily: 'Cairo', fontSize: 13)),
          ),
      ],
    );
  }

  // يبني حقل السعر
  Widget _priceField(SaleLine line, {required bool compact}) => Row(
        children: [
          Expanded(
            child: _saleCell(
                label: 'السعر',
                compact: compact,
                controller: line.price,
                focusNode: line.priceFocus,
                keyboard:
                    const TextInputType.numberWithOptions(decimal: true),
                enabled: PermissionsService().canChangeSellingPrice,
                action: TextInputAction.done,
                onSubmitted: (_) => _finishLine(line)),
          ),
          _pricePicker(line),
        ],
      );

  // يبني مربع إجمالي السطر
  Widget _totalBox(SaleLine line) => InputDecorator(
        decoration: InputDecoration(
            labelText: 'الإجمالي',
            isDense: true,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 6, vertical: 12),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(8))),
        child: SizedBox(
          width: double.infinity,
          child: Text(money(line.amount),
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                  fontSize: 14,
                  fontFamily: 'Cairo',
                  fontWeight: FontWeight.bold)),
        ),
      );

  // يبني زر إجراء السطر
  /// صف الإدخال (الأول): زر ✓ لإنزال الصنف. باقي الصفوف: زر حذف.
  Widget _rowAction(SaleLine line, int index) {
    if (index == 0) {
      final ready = (line.product['code']?.toString().isNotEmpty ?? false) &&
          n(line.qty.text) > 0;
      return IconButton(
        tooltip: 'إضافة الصنف وإدخال صنف جديد',
        icon: const Icon(Icons.check_circle_outline),
        color: AppTheme.accentFor(context),
        onPressed: ready ? () => _finishLine(line) : null,
      );
    }
    return IconButton(
      tooltip: 'حذف الصنف',
      icon: const Icon(Icons.delete_outline, size: 22),
      onPressed: () => _removeLine(line),
    );
  }

  // يبني تنسيق خلفية السطر
  BoxDecoration _rowDecoration(bool isEntry) {
    return BoxDecoration(
      color: GlassStyle.cardFill(context),
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: GlassStyle.cardBorder(context), width: 1),
    );
  }

  // يبني خلية رأس الجدول
  Widget _headerCell(String label, int flex) => Expanded(
        flex: flex,
        child: Text(label,
            textAlign: TextAlign.center,
            style: TextStyle(
                fontFamily: 'Cairo',
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: AppTheme.textMutedFor(context))),
      );

  // يبني رأس جدول الأصناف
  Widget _tableHeader() {
    final showWholesale =
        PermissionsService().canViewWholesaleInSale &&
            priceColumnVisible('sales', 'wholesale_price',
                companyCode: widget.companyCode);
    final cols = <(String, int)>[
      ('الكود', 0),
      ('الصنف', 1),
      ('الكمية', 2),
      // السعر المختار من قائمة الأسعار (افتراضيًا سعر البيع)
      ('السعر', 3),
      if (showWholesale) ('الجملة', 4),
      ('الإجمالي', 5),
    ];
    return LayoutBuilder(builder: (context, c) {
      return ListenableBuilder(
        listenable: _colTick,
        builder: (context, _) => Padding(
          padding: const EdgeInsets.fromLTRB(7.5, 0, 7.5, 2),
          child: Row(children: [
            for (var k = 0; k < cols.length; k++) ...[
              if (k > 0) const SizedBox(width: 6),
              _headerCell(cols[k].$1, (_colW[cols[k].$2] * 100).round()),
            ],
            const SizedBox(width: 48),
          ]),
        ),
      );
    });
  }

  // يبني صفًا للشاشات العريضة
  /// صف للشاشات العريضة (لاب توب/تابلت): كل الحقول في سطر واحد وبعرض مرن بدون سكرول أفقي.
  Widget _buildWideRow(int index) {
    final line = _lines[index];
    final showWholesale =
        PermissionsService().canViewWholesaleInSale &&
            priceColumnVisible('sales', 'wholesale_price',
                companyCode: widget.companyCode);
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 3),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      decoration: _rowDecoration(index == 0),
      child: Row(children: [
        Expanded(flex: (_colW[0] * 100).round(), child: _codeField(line, compact: false)),
        const SizedBox(width: 6),
        Expanded(flex: (_colW[1] * 100).round(), child: _nameField(line, compact: false)),
        const SizedBox(width: 6),
        Expanded(flex: (_colW[2] * 100).round(), child: _qtyField(line, compact: false)),
        const SizedBox(width: 6),
        Expanded(flex: (_colW[3] * 100).round(), child: _priceField(line, compact: false)),
        if (showWholesale) ...[
          const SizedBox(width: 6),
          Expanded(
              flex: (_colW[4] * 100).round(),
              child: Text(
                  money(n(line.product['wholesale_price'] ??
                      line.product['wholesalePrice'])),
                  textAlign: TextAlign.center)),
        ],
        const SizedBox(width: 6),
        Expanded(
            flex: (_colW[5] * 100).round(),
            child: Text(money(line.amount),
                textAlign: TextAlign.center,
                style: const TextStyle(fontWeight: FontWeight.bold))),
        SizedBox(width: 42, child: _rowAction(line, index)),
      ]),
    );
  }

  // ignore: unused_element
  // يبني صفًا مضغوطًا للهاتف
  /// بطاقة للهاتف: الكود والصنف في سطر، والكمية والسعر والإجمالي في سطر.
  Widget _buildCompactRow(int index) {
    final line = _lines[index];
    final showWholesale =
        PermissionsService().canViewWholesaleInSale &&
            priceColumnVisible('sales', 'wholesale_price',
                companyCode: widget.companyCode);
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.fromLTRB(8, 8, 4, 8),
      decoration: _rowDecoration(index == 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(flex: 2, child: _codeField(line, compact: true)),
          const SizedBox(width: 6),
          Expanded(flex: 4, child: _nameField(line, compact: true)),
          SizedBox(width: 44, child: _rowAction(line, index)),
        ]),
        const SizedBox(height: 8),
        Padding(
          padding: const EdgeInsetsDirectional.only(end: 4),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: _qtyField(line, compact: true)),
            const SizedBox(width: 6),
            Expanded(child: _priceField(line, compact: true)),
            const SizedBox(width: 6),
            Expanded(child: _totalBox(line)),
          ]),
        ),
        if (showWholesale)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
                'سعر الجملة: ${money(n(line.product['wholesale_price'] ?? line.product['wholesalePrice']))}',
                style: TextStyle(
                    fontSize: 12, color: Theme.of(context).hintColor)),
          ),
      ]),
    );
  }

  // يبني صف السطر حسب عرض الشاشة
  /// صف واحد: يُعيد بناء نفسه عند تغيّر كميته أو سعره فقط.
  Widget _lineRow(int index, bool wide) {
    final line = _lines[index];
    return KeyedSubtree(
      key: ObjectKey(line),
      child: ListenableBuilder(
        listenable: Listenable.merge([line.qty, line.price, _colTick]),
        builder: (context, _) {
          final i = _lines.indexOf(line);
          if (i < 0) return const SizedBox.shrink();
          return wide ? _buildWideRow(i) : _buildCompactRow(i);
        },
      ),
    );
  }

  // يبني قسم أصناف البيع
  Widget _buildSalesItems() => LayoutBuilder(builder: (context, c) {
        const wide = true; // سطر واحد لكل صنف على كل المقاسات
        // على الهاتف عرض الجدول أوسع من الشاشة ويُمرَّر أفقيًا لرؤية باقي الأعمدة
        const minTableWidth = 720.0;
        final table = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (wide) _tableHeader(),
              for (var i = 0; i < _lines.length; i++) _lineRow(i, wide),
            ]);
        return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (c.maxWidth < minTableWidth)
                SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: SizedBox(width: minTableWidth, child: table))
              else
                table,
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                    onPressed: _startNewEntry,
                    icon: const Icon(Icons.add),
                    label: const Text('إضافة صنف')),
              ),
            ]);
      });

  // ───────────────────────── الخصم والإجمالي ─────────────────────────
  // يبني قسم الخصم والإجماليات
  Widget _buildDiscountAndTotals() => LayoutBuilder(builder: (context, c) {
        final wide = c.maxWidth >= 600;
        final amountField = TextField(
          controller: _discount,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: _fieldDecoration('الخصم (مبلغ)'),
          onChanged: (_) {
            _discountByPct = false;
            _setDiscountPctFromAmount();
            _totals.value++;
          },
        );
        final pctField = TextField(
          controller: _discountPct,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: _fieldDecoration('نسبة الخصم',
              suffixText: '%',
              errorText:
                  n(_discountPct.text) > 100 ? 'الحد الأقصى 100%' : null),
          onChanged: (_) {
            _discountByPct = true;
            _setDiscountAmountFromPct();
            _totals.value++;
          },
        );
        final fields =
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: amountField),
          const SizedBox(width: 10),
          Expanded(child: pctField),
        ]);
        final tiles = _tileWrap([
          _statTile('المجموع قبل الخصم', money(_subtotal)),
          _statTile('قيمة الخصم', money(_discountValue),
              color: AppTheme.dangerFor(context)),
        ]);
        if (wide) {
          return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: fields),
            const SizedBox(width: 12),
            Expanded(child: tiles),
          ]);
        }
        return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [fields, const SizedBox(height: 10), tiles]);
      });

  // ───────────────────────── الدفع ─────────────────────────
  // يبني شارة نصية ملونة
  Widget _badge(String text, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
            color: color, borderRadius: BorderRadius.circular(20)),
        child: Text(text,
            style: TextStyle(
                color: AppTheme.onAccentFor(context),
                fontSize: 11,
                fontWeight: FontWeight.bold,
                fontFamily: 'Cairo')),
      );

  // يبني مفتاح البيع الآجل
  Widget _creditSwitch() {
    final color = _credit
        ? AppTheme.warningOrangeFor(context)
        : AppTheme.extraTealFor(context);
    return Material(
      color: color.withAlpha(28),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: color.withAlpha(160)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Row(children: [
          Icon(_credit ? Icons.schedule : Icons.payments_outlined,
              color: color, size: 22),
          const SizedBox(width: 10),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                Row(children: [
                  const Text('فاتورة آجل',
                      style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontFamily: 'Cairo',
                          fontSize: 13)),
                  const SizedBox(width: 8),
                  _badge(_credit ? 'مفعّل' : 'متوقف', color),
                ]),
                const SizedBox(height: 2),
                Text(
                  _credit
                      ? 'المتبقي بعد المدفوع يُسجَّل على العميل: ${nameOf(_customers, _customer ?? '')}'
                      : 'فاتورة نقدية: تُحصَّل كاملة، واترك المبلغ فارغًا للدفع الكامل.',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontFamily: 'Cairo', fontSize: 11),
                ),
              ])),
          const SizedBox(width: 8),
          Switch(
              value: _credit,
              onChanged: _busy ? null : (v) => setState(() => _credit = v)),
        ]),
      ),
    );
  }

  // يملأ المبلغ المتبقي في سطر الدفع
  void _fillPayment(int index) {
    var others = 0.0;
    for (var i = 0; i < _payments.length; i++) {
      if (i != index) others += n(_payments[i].amount.text);
    }
    final remaining = _total - others;
    _payments[index].amount.text = remaining > 0 ? _fmt2(remaining) : '';
    _totals.value++;
  }

  // يبني سطر دفع
  Widget _payRow(int index) {
    final payment = _payments[index];
    final methodField = DropdownButtonFormField<String>(
      dropdownColor: AppTheme.dropdownBackground(context),
      isExpanded: true,
      initialValue: _methods.any((item) => '${item['name']}' == payment.method)
          ? payment.method
          : null,
      decoration: _fieldDecoration('طريقة الدفع'),
      items: _methods
          .map((item) => DropdownMenuItem(
                value: '${item['name']}',
                child: Text('${item['name']}', overflow: TextOverflow.ellipsis),
              ))
          .toList(),
      onChanged: (value) => setState(() => payment.method = value ?? ''),
    );
    final safeField = DropdownButtonFormField<String>(
      dropdownColor: AppTheme.dropdownBackground(context),
      isExpanded: true,
      initialValue: _safes.any((item) => '${item['name']}' == payment.treasury)
          ? payment.treasury
          : null,
      decoration: _fieldDecoration('الخزينة'),
      items: _safes
          .map((item) => DropdownMenuItem(
                value: '${item['name']}',
                child: Text('${item['name']}', overflow: TextOverflow.ellipsis),
              ))
          .toList(),
      onChanged: (value) => setState(() => payment.treasury = value ?? ''),
    );
    final amountField = TextField(
      controller: payment.amount,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      decoration: _fieldDecoration('المبلغ',
          hint: (index == 0 && !_credit) ? money(_total) : '0',
          alwaysFloat: true,
          suffixIcon: IconButton(
            tooltip: 'تعبئة المتبقي',
            icon: const Icon(Icons.done_all, size: 18),
            onPressed: () => _fillPayment(index),
          )),
      onChanged: (_) => _totals.value++,
    );
    final removeButton = IconButton(
      tooltip: 'حذف طريقة الدفع',
      onPressed: _payments.length == 1
          ? null
          : () {
              final removed = _payments[index];
              setState(() => _payments.removeAt(index));
              WidgetsBinding.instance
                  .addPostFrameCallback((_) => removed.dispose());
            },
      icon: const Icon(Icons.remove_circle_outline),
    );

    return LayoutBuilder(builder: (context, constraints) {
      if (constraints.maxWidth < 560) {
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(children: [
            Row(children: [
              Expanded(child: methodField),
              const SizedBox(width: 8),
              Expanded(child: safeField),
            ]),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(child: amountField),
              removeButton,
            ]),
          ]),
        );
      }
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(children: [
          Expanded(child: methodField),
          const SizedBox(width: 8),
          Expanded(child: safeField),
          const SizedBox(width: 8),
          SizedBox(width: 150, child: amountField),
          removeButton,
        ]),
      );
    });
  }

  // يبني صندوق تحذير
  Widget _warningBox(String text) => Container(
        margin: const EdgeInsets.only(top: 8),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: AppTheme.dangerFor(context).withAlpha(26),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AppTheme.dangerFor(context).withAlpha(140)),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Icons.warning_amber_rounded,
              color: AppTheme.dangerFor(context), size: 20),
          const SizedBox(width: 8),
          Expanded(
              child: Text(text,
                  style: TextStyle(
                      fontFamily: 'Cairo',
                      fontSize: 13,
                      color: AppTheme.dangerFor(context)))),
        ]),
      );

  // يبني حالة الدفع
  Widget _paymentStatus() {
    final tiles = <Widget>[
      _statTile('الإجمالي المطلوب', money(_total), big: true),
      _statTile(_credit ? 'المدفوع الآن' : 'المستلم', money(_received),
          color: AppTheme.infoSoftFor(context)),
      if (_change > 0.005)
        _statTile('الباقي للعميل', money(_change),
            color: AppTheme.successFor(context)),
      if (_credit)
        _statTile('المتبقي على العميل', money(_due),
            color: _due > 0.005
                ? AppTheme.warningOrangeFor(context)
                : AppTheme.successFor(context)),
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _tileWrap(tiles),
      if (_change > 0.005)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
              'يُسلَّم الباقي للعميل من الدرج${_drawerName.isEmpty ? '' : ' ($_drawerName)'} ولا يُحسب ضمن المدفوع.',
              style: TextStyle(
                  fontFamily: 'Cairo',
                  fontSize: 12,
                  color: Theme.of(context).hintColor)),
        ),
      if (_cashShortfall)
        _warningBox(
            'المبلغ المستلم أقل من الإجمالي بمقدار ${money(_total - _received)}. أكمل المبلغ أو امسحه ليُعتبر الدفع كاملًا، أو فعّل «فاتورة آجل» لتسجيل المتبقي على العميل.'),
    ]);
  }

  // يبني قسم الدفع
  Widget _buildPaymentSection() =>
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(
            _credit
                ? 'المبلغ المدفوع الآن (اختياري)'
                : 'المبلغ المستلم من العميل',
            style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.bold,
                fontFamily: 'Cairo')),
        const SizedBox(height: 2),
        Text(
            _credit
                ? 'اتركه فارغًا لتسجيل كامل الفاتورة آجل.'
                : 'اتركه فارغًا للدفع الكامل، أو اكتب المبلغ المستلم ليُحسب الباقي للعميل.',
            style: TextStyle(
                fontFamily: 'Cairo',
                fontSize: 12,
                color: Theme.of(context).hintColor)),
        const SizedBox(height: 6),
        ..._payments.asMap().entries.map((e) => _payRow(e.key)),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
              onPressed: () => setState(() => _payments.add(PayLine(
                  method: '${_methods.first['name']}',
                  treasury: '${_safes.first['name']}'))),
              icon: const Icon(Icons.add),
              label: const Text('إضافة طريقة دفع')),
        ),
        const SizedBox(height: 6),
        _paymentStatus(),
        const SizedBox(height: 10),
        _creditSwitch(),
      ]);

  // ───────────────────────── الحفظ والطباعة ─────────────────────────
  // يتحقق من البيانات ويحفظها
  Future<void> _save({bool printAfter = false, bool shareAfter = false}) async {
    return CachePartitions.run(() async {
      if (_branch == null || _store == null || _validSaleLines.isEmpty) {
        _message('اختر الفرع والمخزن وأضف صنفًا واحدًا على الأقل');
        return;
      }
      if (_lines.any((line) => !line.isEmpty && line.product['code'] == null)) {
        _message('أكمل اختيار الصنف في كل سطر بدأته');
        return;
      }
      if (_credit && (_customer == null || _customer!.isEmpty)) {
        _message('اختر العميل لتسجيل فاتورة الآجل');
        return;
      }
      if (_cashShortfall) {
        _message(
            'المبلغ المستلم أقل من الإجمالي. أكمله أو امسحه، أو فعّل «فاتورة آجل».');
        return;
      }
      final payments = _netPayments();
      if (payments
          .any((p) => '${p['method']}'.isEmpty || '${p['treasury']}'.isEmpty)) {
        _message('حدد طريقة الدفع والخزينة لكل مبلغ مدفوع');
        return;
      }
      setState(() => _busy = true);
      try {
        // لقطة من القيم قبل أي انتظار حتى لا تتغير أثناء الحفظ.
        final customer = _customers.firstWhere(
            (e) => '${e['code']}' == _customer,
            orElse: () => {'name': 'عميل نقدي'});
        final received = _received, change = _change;
        final data = <String, dynamic>{
          'id': widget.editItem?['id']?.toString() ?? _service.newId(),
          'company_code': widget.companyCode,
          'branch_code': _branch,
          'store_code': _store,
          if (widget.editItem != null)
            'base_updated_at': widget.editItem!['updated_at'],
          'serial': widget.editItem?['serial'] ?? 0,
          'date': widget.editItem?['date'] ??
              DateFormat('yyyy-MM-dd').format(_date),
          'customer_code': _customer ?? '',
          'customer_name': customer['name'] ?? 'عميل نقدي',
          'cashier': _cashier,
          'seller': _seller,
          'items': _validSaleLines
              .map((l) => {
                    'code': l.product['code'],
                    'name': l.product['name'],
                    'quantity': n(l.qty.text),
                    'price': n(l.price.text),
                    'total': l.amount
                  })
              .toList(),
          'subtotal': _subtotal,
          'discount': _discountValue,
          'total': _total,
          'paid': _paid,
          'due': _due,
          'payments': payments,
          'employee': widget.userName ?? '',
        };
        final stock = await StockBalanceService.calculateBalances(
            companyCode: widget.companyCode,
            branchCode: _branch!,
            storeCode: _store!,
            toDate: DateTime.now(),
            refreshWait: const Duration(seconds: 2));
        final available = {
          for (final row in stock) '${row['code']}': n(row['quantity'])
        };
        if (widget.editItem != null &&
            widget.editItem!['branch_code']?.toString() == _branch &&
            widget.editItem!['store_code']?.toString() == _store &&
            widget.editItem!['items'] is List) {
          for (final old
              in (widget.editItem!['items'] as List).whereType<Map>()) {
            final code = '${old['code']}';
            available[code] = (available[code] ?? 0) + n(old['quantity']);
          }
        }
        final grouped = <String, double>{};
        for (final line in _validSaleLines) {
          grouped['${line.product['code']}'] =
              (grouped['${line.product['code']}'] ?? 0) + n(line.qty.text);
        }
        final shortage = grouped.entries
            .where((e) => e.value > (available[e.key] ?? 0) + .0001)
            .firstOrNull;
        if (shortage != null) {
          _message('الكمية المطلوبة أكبر من رصيد الصنف ${shortage.key}');
          return;
        }
        final saved = await _service.save('sales', data);
        // دخل الطابور أو حُفظ على الخادم: المسودة انتهت مهمتها
        await _draft.clear();
        if (printAfter || shareAfter) {
          // المستلم والباقي للعميل للطباعة فقط ولا يُرسلان مع الحفظ.
          await _outputInvoice({
            ...data,
            'serial': saved['serial'] ?? data['serial'],
            'tendered': received,
            'change': change
          }, share: shareAfter);
        }
        if (mounted)
          _message(saved['pending_sync'] == true
              ? 'تم حفظ الفاتورة على الجهاز، وجارٍ مزامنتها في الخلفية · رقم محلي ${saved['serial']}'
              : 'تم حفظ الفاتورة رقم ${saved['serial']}');
        if (widget.editItem == null && mounted) {
          final defaultMethod = _methods.isNotEmpty
              ? '${_methods.first['name'] ?? 'نقدي'}'
              : 'نقدي';
          final defaultSafe =
              _safes.isNotEmpty ? '${_safes.first['name'] ?? 'نقدي'}' : 'نقدي';
          final oldLines = List<SaleLine>.from(_lines);
          final oldPayments = List<PayLine>.from(_payments);
          _lines.clear();
          _payments
            ..clear()
            ..add(PayLine(method: defaultMethod, treasury: defaultSafe));
          _ensureEntryRow();
          _discount.text = '0';
          _discountPct.text = '0';
          _discountByPct = false;
          _credit = false;
          setState(() {});
          WidgetsBinding.instance.addPostFrameCallback((_) {
            for (final line in oldLines) {
              line.dispose();
            }
            for (final payment in oldPayments) {
              payment.dispose();
            }
          });
          _focusEntryRow();
        }
      } catch (e) {
        _message('$e');
      } finally {
        if (mounted) setState(() => _busy = false);
      }
    });
  }

  // يعيد بيانات مسودة الطباعة
  JMap _draftPrintData() => {
        'serial': widget.editItem?['serial'] ?? 'مسودة',
        'date': DateFormat('yyyy-MM-dd').format(DateTime.now()),
        'customer_name': nameOf(_customers, _customer ?? ''),
        'branch_code': _branch,
        'store_code': _store,
        'items': _validSaleLines
            .map((l) => {
                  'name': l.product['name'],
                  'quantity': n(l.qty.text),
                  'price': n(l.price.text),
                  'total': l.amount
                })
            .toList(),
        'subtotal': _subtotal,
        'discount': _discountValue,
        'total': _total,
        'paid': _paid,
        'due': _due,
        'tendered': _received,
        'change': _change,
      };

  // ينشئ ملف PDF للفاتورة
  Future<Uint8List> _invoicePdf(JMap data) async {
    return CachePartitions.run(() async {
      final doc = pw.Document();
      final font =
          pw.Font.ttf(await rootBundle.load('assets/fonts/Cairo-Regular.ttf'));
      final isCredit = n(data['due']) > 0.005;
      final hasChange = data['tendered'] != null && n(data['change']) > 0.005;
      doc.addPage(pw.Page(
          pageFormat: PdfPageFormat.a5,
          theme: pw.ThemeData.withFont(base: font),
          build: (ctx) => pw.Directionality(
              textDirection: pw.TextDirection.rtl,
              child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                  children: [
                    pw.Center(
                        child: pw.Text(
                            'فاتورة مبيعات رقم ${data['serial'] ?? ''}',
                            style: pw.TextStyle(
                                fontSize: 18, fontWeight: pw.FontWeight.bold))),
                    pw.SizedBox(height: 8),
                    pw.Text(
                        'التاريخ: ${data['date']}     العميل: ${data['customer_name']}'),
                    pw.Text(
                        'الفرع: ${nameOf(_branches, '${data['branch_code']}')}     المخزن: ${nameOf(_stores, '${data['store_code']}')}'),
                    pw.Text('نوع الفاتورة: ${isCredit ? 'آجل' : 'نقدي'}'),
                    pw.SizedBox(height: 10),
                    pw.Table.fromTextArray(
                        headers: ['الصنف', 'الكمية', 'السعر', 'الإجمالي'],
                        data: (data['items'] as List)
                            .map((e) => [
                                  '${e['name']}',
                                  '${e['quantity']}',
                                  money(n(e['price'])),
                                  money(n(e['total']))
                                ])
                            .toList()),
                    pw.SizedBox(height: 10),
                    pw.Text(
                        'الإجمالي قبل الخصم: ${money(n(data['subtotal']))}'),
                    pw.Text('الخصم: ${money(n(data['discount']))}'),
                    pw.Text('الإجمالي: ${money(n(data['total']))}'),
                    if (hasChange)
                      pw.Text(
                          'المستلم من العميل: ${money(n(data['tendered']))}'),
                    if (hasChange)
                      pw.Text('الباقي للعميل: ${money(n(data['change']))}'),
                    pw.Text('المدفوع: ${money(n(data['paid']))}'),
                    if (isCredit)
                      pw.Text('المتبقي على العميل: ${money(n(data['due']))}'),
                  ]))));
      return doc.save();
    });
  }

  // يطبع الفاتورة أو يشاركها
  Future<void> _outputInvoice(JMap data, {required bool share}) async {
    return CachePartitions.run(() async {
      final bytes = await _invoicePdf(data);
      if (share) {
        await Printing.sharePdf(
            bytes: bytes, filename: 'sale-${data['serial']}.pdf');
      } else {
        await Printing.layoutPdf(onLayout: (_) async => bytes);
      }
    });
  }

  // يبني أزرار الإجراءات
  Widget _buildActions({bool mini = false}) {
    final canPrint = PermissionsService().hasPermission('المبيعات', 'طباعة');
    final canShare = PermissionsService().hasPermission('المبيعات', 'مشاركة');
    final h = mini ? 38.0 : 44.0;
    final pad = EdgeInsets.symmetric(horizontal: mini ? 10 : 14);
    Widget out(VoidCallback f, IconData i, String t) => SizedBox(
        height: h,
        child: OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
                padding: pad, visualDensity: VisualDensity.compact),
            onPressed: _busy ? null : f,
            icon: Icon(i, size: 18),
            label: Text(t, style: const TextStyle(fontSize: 12))));
    final buttons = <Widget>[
      SizedBox(
          height: h,
          child: FilledButton.icon(
              style: FilledButton.styleFrom(
                  padding: pad, visualDensity: VisualDensity.compact),
              onPressed: _busy ? null : () => _save(),
              icon: const Icon(Icons.save, size: 18),
              label: const Text('حفظ'))),
      if (canPrint) ...[
        out(() => _save(printAfter: true), Icons.print, 'حفظ وطباعة'),
        out(() => _outputInvoice(_draftPrintData(), share: false),
            Icons.print_outlined, 'طباعة بدون حفظ'),
      ],
      if (canShare)
        out(() => _save(shareAfter: true), Icons.share, 'حفظ ومشاركة PDF'),
    ];
    if (mini) {
      return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [
            for (var i = 0; i < buttons.length; i++) ...[
              if (i > 0) const SizedBox(width: 6),
              buttons[i],
            ]
          ]));
    }
    // شبكة 2×2 محاذية للبداية: أزرار بنفس العرض بدون زر شارد
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (var i = 0; i < buttons.length; i += 2) ...[
        if (i > 0) const SizedBox(height: 8),
        Row(children: [
          Expanded(child: buttons[i]),
          const SizedBox(width: 8),
          Expanded(
              child: i + 1 < buttons.length
                  ? buttons[i + 1]
                  : const SizedBox.shrink()),
        ]),
      ]
    ]);
  }

  // شريط سفلي ثابت على الموبايل: الإجمالي المطلوب + الحفظ
  Widget _mobileBar() => ListenableBuilder(
      listenable: _totals,
      builder: (context, _) => Container(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
            decoration: BoxDecoration(
                color: const Color(0xCC020617),
                border: Border(
                    top: BorderSide(color: GlassStyle.line10For(context)))),
            child: Row(children: [
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                    Text('الإجمالي المطلوب',
                        style: TextStyle(
                            fontSize: 11,
                            color: AppTheme.textMutedFor(context))),
                    Text(money(_total),
                        style: const TextStyle(
                            fontSize: 18, fontWeight: FontWeight.bold)),
                  ])),
              const SizedBox(width: 10),
              Expanded(child: _buildActions(mini: true)),
            ]),
          ));


  // ───────────────────────── البناء ─────────────────────────
  // رقم الإذن المعروض فوق: بيتحسب مرة لكل فرع (عرض فقط، السيرفر يخصص الفعلي)
  final Map<String, int> _serialMemo = {};
  String? _serialLabel(String? branch) {
    final edit = widget.editItem?['serial'];
    if (widget.editItem != null) return 'إذن رقم: $edit';
    if (branch == null || branch.isEmpty) return null;
    final n = _serialMemo.putIfAbsent(
        branch, () => _service.nextSerialPreview('sales', widget.companyCode, branch));
    return 'إذن رقم: $n';
  }

  // حقول الرأس: على الهاتف ستة حقول في سطرين، وعلى الشاشات الكبيرة الأساسية + خيارات إضافية
  List<Widget> _headerFields(bool mobile) {
    final prevMini = _mini;
    _mini = true; // حقول الرأس أصغر على كل المقاسات
    final branch = _drop('الفرع', _branch, _branches, (v) {
                            setState(() {
                              _branch = v;
                              _stores = storesForBranch(widget.companyCode, v);
                              if (!_stores.any((e) => '${e['code']}' == _store))
                                _store =
                                    _stores.firstOrNull?['code']?.toString();
                            });
                          });
    final store = _drop('المخزن', _store, _stores,
                              (v) => setState(() => _store = v));
    final customer = _drop('العميل', _customer, _customers,
                              (v) => setState(() => _customer = v));
    final cashier = _peopleDrop('الكاشير', _cashier,
                                    (v) => setState(() => _cashier = v ?? ''));
    final seller = _peopleDrop('البائع', _seller,
                                    (v) => setState(() => _seller = v ?? ''));
    final scan = _scanButton();
    final dateField = TransactionDateField(
      value: _date,
      onChanged: (value) => setState(() => _date = value),
    );
    _mini = prevMini;
    if (mobile) {
      Widget row(List<Widget> w) => Row(children: [
            for (var i = 0; i < w.length; i++) ...[
              if (i > 0) const SizedBox(width: 6),
              Expanded(child: w[i]),
            ]
          ]);
      return [
        row([branch, store, customer]),
        const SizedBox(height: 6),
        row([cashier, seller, scan]),
        const SizedBox(height: 6),
        row([dateField]),
      ];
    }
    return [
      Row(children: [
        for (final w in [branch, store, customer, cashier, seller, scan]) ...[
          Expanded(child: w),
          if (w != scan) const SizedBox(width: 6),
        ]
      ]),
      const SizedBox(height: 6),
      Row(children: [
        Expanded(child: dateField),
        const SizedBox(width: 6),
        const Spacer(flex: 5),
      ]),
    ];
  }

  // يبني واجهة العنصر ويعيد شجرة العناصر
  @override
  Widget build(BuildContext context) => CommercialPageFrame(
        companyCode: widget.companyCode,
        lastSyncKey: 'last_sync_sales_${widget.companyCode}',
        refreshSection: 'sales',
        serialLabel: _serialLabel(_branch),
        title:
            widget.editItem == null ? 'فاتورة مبيعات' : 'تعديل فاتورة مبيعات',
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : Form(
                key: _form,
                child: LayoutBuilder(builder: (context, c) {
                  final pad = c.maxWidth < 600 ? 10.0 : 16.0;
                  final mobile = c.maxWidth < 600;
                  _mini = mobile;
                  final wide2 = c.maxWidth >= 1000;
                  return Column(children: [
                   Expanded(child: Align(
                    alignment: Alignment.topCenter,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: wide2 ? 1400 : 1100),
                      child: wide2
                      ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Expanded(
                              child: ListView(
                                  padding: EdgeInsets.all(pad),
                                  children: [
                        FormDraftBar(
                            draft: _draft, onResolved: () => setState(() {})),
                        ..._headerFields(mobile),
                        const SizedBox(height: 14),
                        ListenableBuilder(
                          listenable: _totals,
                          builder: (context, _) => _sectionTitle(
                              'الأصناف (${_validSaleLines.length})',
                              Icons.shopping_cart_outlined),
                        ),
                        _buildSalesItems(),
                              ])),
                          SizedBox(
                              width: 460,
                              child: ListView(
                                  padding: EdgeInsets.all(pad),
                                  children: [
                        const SizedBox(height: 12),
                        ListenableBuilder(
                          listenable: _totals,
                          builder: (context, _) => Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                GlassCard(
                                    margin: const EdgeInsets.all(4),
                                    padding: const EdgeInsets.all(12),
                                    child: _buildDiscountAndTotals()),
                                const SizedBox(height: 8),
                                GlassCard(
                                    margin: const EdgeInsets.all(4),
                                    padding: const EdgeInsets.all(12),
                                    child: _buildPaymentSection()),
                              ]),
                        ),
                                    const SizedBox(height: 14),
                                    Align(
                                        alignment: AlignmentDirectional.centerStart,
                                        child: _buildActions()),
                        if (_busy)
                          const Padding(
                              padding: EdgeInsets.all(16),
                              child:
                                  Center(child: CircularProgressIndicator())),
                              ])),
                        ])
                      : ListView(padding: EdgeInsets.all(pad), children: [
                        FormDraftBar(
                            draft: _draft, onResolved: () => setState(() {})),
                        ..._headerFields(mobile),
                        const SizedBox(height: 14),
                        ListenableBuilder(
                          listenable: _totals,
                          builder: (context, _) => _sectionTitle(
                              'الأصناف (${_validSaleLines.length})',
                              Icons.shopping_cart_outlined),
                        ),
                        _buildSalesItems(),
                        const SizedBox(height: 12),
                        ListenableBuilder(
                          listenable: _totals,
                          builder: (context, _) => Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                GlassCard(
                                    margin: const EdgeInsets.all(4),
                                    padding: const EdgeInsets.all(12),
                                    child: _buildDiscountAndTotals()),
                                const SizedBox(height: 8),
                                GlassCard(
                                    margin: const EdgeInsets.all(4),
                                    padding: const EdgeInsets.all(12),
                                    child: _buildPaymentSection()),
                              ]),
                        ),
                        const SizedBox(height: 14),
                        if (!mobile) _buildActions(),
                        if (_busy)
                          const Padding(
                              padding: EdgeInsets.all(16),
                              child:
                                  Center(child: CircularProgressIndicator())),
                      ]),
                    ),
                  )),
                  if (mobile) _mobileBar(),
                  ]);
                })),
      );
}
