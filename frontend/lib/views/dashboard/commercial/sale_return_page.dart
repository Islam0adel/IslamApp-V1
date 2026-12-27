// frontend/lib/views/dashboard/commercial/sale_return_page.dart
import '../../../services/code_defaults_service.dart';
import '../../../services/cache_partitions.dart';
import '../../../services/permissions_service.dart';
import '../../../services/item_price.dart';
import '../../widgets/transaction_date_field.dart';
import '../../../services/page_defaults_service.dart';
import '../../../services/item_code_reader.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';
import '../../../core/theme.dart';
import '../../../services/commercial_service.dart';
import '../../../services/form_draft_store.dart';
import 'commercial_shared.dart';

// صفحة مرتجع مبيعات
class SaleReturnPage extends StatefulWidget {
  final String companyCode;
  final String? selectedBranchCode;
  final String? userName;
  final JMap? editItem;
  const SaleReturnPage(
      {super.key,
      required this.companyCode,
      this.selectedBranchCode,
      this.userName,
      this.editItem});
  // ينشئ كائن الحالة المرتبط بهذه الصفحة
  @override
  State<SaleReturnPage> createState() => _SaleReturnPageState();
}

// حالة الويدجت SaleReturnPage: تدير بيانات الشاشة وتفاعلاتها
class _SaleReturnPageState extends State<SaleReturnPage> {
  final _service = CommercialService();
  List<JMap> _sales = [], _stores = [], _methods = [], _safes = [],
      _customers = [], _allItems = [];
  final _lines = <ReturnLine>[];
  JMap? _sale;
  String? _store, _method, _safe;
  // مرتجع بدون فاتورة: عميل مطلوب وصلاحية صريحة
  String? _customerCode, _customerName;
  // تاريخ الحركة
  DateTime _date = DateTime.now();
  bool _busy = false;
  final List<StreamSubscription<BoxEvent>> _localSubscriptions = [];
  Timer? _catalogDebounce;
  Timer? _watchDebounce;

  /// نبضة تحديث مقصورة على ملخص المرتجع بدل إعادة بناء الصفحة كلها.
  final _totals = ValueNotifier<int>(0);
  double _customerBalance = 0;
  String _settlementMode = 'credit_first';
  final Map<String, double> _alreadyReturned = {};

  // مسودة الكتابة المحلية
  late final FormDraft _draft = FormDraft(
    pageId: DraftPages.saleReturn,
    recordId: widget.editItem?['id']?.toString(),
    snapshot: _draftSnapshot,
    restore: _draftRestore,
  );

  // يعيد أصناف الفاتورة المحددة
  List<JMap> get _invoiceItems => (_sale?['items'] as List? ?? [])
      .whereType<Map>()
      .map((item) => Map<String, dynamic>.from(item))
      .toList();

  // يحسب الكمية المتاحة للإرجاع من الصنف
  double _availableQuantity(JMap item) =>
      (n(item['quantity']) - (_alreadyReturned['${item['code']}'] ?? 0))
          .clamp(0, double.infinity)
          .toDouble();

  /// مرتجع بدون فاتورة: مسموح بالصلاحية، والعميل مطلوب
  bool get _noInvoiceMode =>
      _sale == null && PermissionsService().canReturnWithoutInvoice;

  // يعيد الأصناف المتاحة للسطر
  List<JMap> _optionsFor(ReturnLine line) {
    final source = _sale == null ? _allItems : _invoiceItems;
    return source.where((item) {
      if (_sale != null && _availableQuantity(item) <= 0) return false;
      return !_lines.any((other) =>
          !identical(other, line) &&
          other.product?['code']?.toString() == item['code']?.toString());
    }).toList();
  }

  // يحدد هل يوجد صنف متاح للإرجاع
  bool get _hasAvailableReturnItem {
    if (_lines.any((line) => line.product == null)) return false;
    if (_sale == null) {
      // بدون فاتورة: أي صنف من التكويد متاح
      return PermissionsService().canReturnWithoutInvoice && _allItems.isNotEmpty;
    }
    return _invoiceItems.any((item) =>
        _availableQuantity(item) > 0 &&
        !_lines.any((line) =>
            line.product?['code']?.toString() == item['code']?.toString()));
  }

  // يحسب إجمالي المرتجع
  double get _returnTotal => _lines.fold<double>(
        0,
        (sum, line) => sum + (line.product == null ? 0 : line.amount),
      );

  // يحسب المبلغ المخصوم من رصيد العميل
  double get _creditAmount => _settlementMode == 'credit_first'
      ? (_returnTotal < _customerBalance ? _returnTotal : _customerBalance)
      : 0;

  // يحسب المبلغ المردود نقدًا
  double get _refundAmount =>
      (_returnTotal - _creditAmount).clamp(0, double.infinity).toDouble();

  // يهيّئ حالة الشاشة عند إنشائها
  @override
  void initState() {
    super.initState();
    for (final name in [
      'sales_box',
      'sales_returns_box',
      'customer_payments_box'
    ]) {
      _localSubscriptions.add(CachePartitions.box(name).watch().listen((_) {
        _watchDebounce?.cancel();
        _watchDebounce = Timer(const Duration(milliseconds: 300), () {
          if (mounted) _refreshSelectedSaleContext();
        });
      }));
    }
    _localSubscriptions.add(CachePartitions.box('coding_box')
        .watch()
        .listen((_) => _onCatalogChanged()));
    _load().then((_) {
      if (!mounted) return;
      _draft.bind(_draftControllers());
      _draft.load().then((_) {
        if (mounted) setState(() {});
      });
    });
  }

  // كل حقول النص التي تهم المسودة
  List<TextEditingController> _draftControllers() => [
        for (final line in _lines) ...[line.code, line.name, line.qty]
      ];

  // يلتقط ما كُتب في المرتجع للمسودة
  Map<String, dynamic> _draftSnapshot() {
    final saleId = _sale?['id']?.toString() ?? '';
    if (saleId.isEmpty) return const {};
    final lines = _lines
        .where((line) =>
            line.product != null ||
            line.qty.text.trim().isNotEmpty ||
            line.name.text.trim().isNotEmpty)
        .map((line) => {
              'code': line.product?['code']?.toString() ?? line.code.text,
              'qty': line.qty.text,
            })
        .toList();
    return {
      'sale': saleId,
      'store': _store,
      'method': _method,
      'safe': _safe,
      'settlement_mode': _settlementMode,
      'lines': lines,
    };
  }

  // يعيد ما كُتب من المسودة إلى المرتجع
  Future<void> _draftRestore(Map<String, dynamic> data) async {
    if (!mounted) return;
    final saleId = data['sale']?.toString();
    if (saleId != null && saleId.isNotEmpty) {
      final sale =
          _sales.where((row) => row['id']?.toString() == saleId).firstOrNull;
      if (sale != null) {
        await _selectSale(sale);
        if (!mounted) return;
      }
    }
    setState(() {
      final store = data['store']?.toString();
      if (store != null && _stores.any((row) => '${row['code']}' == store)) {
        _store = store;
      }
      final method = data['method']?.toString();
      if (method != null &&
          _methods.any((row) => '${row['name']}' == method)) {
        _method = method;
      }
      final safe = data['safe']?.toString();
      if (safe != null && _safes.any((row) => '${row['name']}' == safe)) {
        _safe = safe;
      }
      final mode = data['settlement_mode']?.toString();
      if (mode == 'credit_first' || mode == 'cash_only') {
        _settlementMode = mode!;
      }
      for (final line in _lines) {
        line.dispose();
      }
      _lines.clear();
      for (final row in (data['lines'] as List? ?? const [])) {
        if (row is! Map) continue;
        final code = row['code']?.toString() ?? '';
        final product = _invoiceItems
            .where((item) => item['code']?.toString() == code)
            .firstOrNull;
        final line = ReturnLine(product: product, quantity: n(row['qty']));
        if (product == null) line.code.text = code;
        _lines.add(line);
      }
      if (_hasAvailableReturnItem) _lines.add(ReturnLine());
    });
    _draft.bind(_draftControllers());
  }

  // يحدّث القوائم عند تغيّر الكتالوج
  /// تحديث قوائم المخازن وطرق الدفع والخزائن عند مزامنة الكتالوج دون لمس
  /// سطور المرتجع أو الفاتورة المختارة.
  void _onCatalogChanged() {
    _catalogDebounce?.cancel();
    _catalogDebounce = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      setState(() {
        final branch = widget.editItem?['branch_code']?.toString() ??
            widget.selectedBranchCode;
        _stores = storesForBranch(widget.companyCode, branch);
        _methods = catalog(widget.companyCode, 'payment_methods');
        _safes = catalog(widget.companyCode, 'safes');
      });
    });
  }

  // يحرّر الموارد المستخدمة عند إغلاق الشاشة
  @override
  // يحرّر الاشتراكات والمؤقتات عند إغلاق الصفحة
  void dispose() {
    _draft.flushNow();
    _draft.dispose();
    _catalogDebounce?.cancel();
    _watchDebounce?.cancel();
    _totals.dispose();
    for (final subscription in _localSubscriptions) {
      subscription.cancel();
    }
    for (final line in _lines) {
      line.dispose();
    }
    super.dispose();
  }

  // يحدّث بيانات الفاتورة المحددة من الخادم
  Future<void> _refreshSelectedSaleContext() async {
    return CachePartitions.run(() async {
      final selectedId = _sale?['id']?.toString();
      try {
        _sales = await _service.fetch('sales', widget.companyCode,
            branchCode: widget.editItem?['branch_code']?.toString() ??
                widget.selectedBranchCode);
        if (selectedId == null) {
          if (mounted) setState(() {});
          return;
        }
        final refreshedSale = _sales
            .where((row) => row['id']?.toString() == selectedId)
            .firstOrNull;
        if (refreshedSale == null) return;
        final state = await _service.returnableSale(
            widget.companyCode, selectedId,
            toDate: DateFormat('yyyy-MM-dd').format(DateTime.now()),
            excludeReturnId: widget.editItem?['id']?.toString());
        final remaining = state['remaining_quantities'] is Map
            ? Map<String, dynamic>.from(state['remaining_quantities'] as Map)
            : <String, dynamic>{};
        _alreadyReturned.clear();
        for (final item
            in (refreshedSale['items'] as List? ?? []).whereType<Map>()) {
          final code = '${item['code']}';
          _alreadyReturned[code] = (n(item['quantity']) - n(remaining[code]))
              .clamp(0, double.infinity)
              .toDouble();
        }
        _sale = refreshedSale;
        _customerBalance = n(state['customer_balance']);
        if (mounted) setState(() {});
      } catch (_) {}
    });
  }

  // يحمّل بيانات الشاشة
  Future<void> _load() async {
    return CachePartitions.run(() async {
      final branch = widget.editItem?['branch_code']?.toString() ??
          widget.selectedBranchCode;
      try {
        _sales = await _service.fetch('sales', widget.companyCode,
            branchCode: branch);
      } catch (_) {}
      _stores = storesForBranch(widget.companyCode, branch);
      _methods = catalog(widget.companyCode, 'payment_methods');
      _safes = catalog(widget.companyCode, 'safes');
      _customers = catalog(widget.companyCode, 'customers');
      _allItems = catalog(widget.companyCode, 'items');
      _method = _methods.firstOrNull?['name']?.toString();
      _safe = _safes.firstOrNull?['name']?.toString();
      if (widget.editItem == null && _store == null) {
        await PageDefaultsService().ensureLoaded(widget.companyCode);
        _store = PageDefaultsService().pick(widget.companyCode, 'returns',
            'store', _stores, 'code');
      }
      if (widget.editItem != null) {
        _store = widget.editItem!['store_code']?.toString();
        _settlementMode =
            widget.editItem!['settlement_mode']?.toString() ?? 'credit_first';
        final payment = (widget.editItem!['payments'] as List?)?.firstOrNull;
        if (payment is Map) {
          _method = payment['method']?.toString();
          _safe = payment['treasury']?.toString();
        }
        final sale = _sales
            .where((row) =>
                row['id']?.toString() ==
                widget.editItem!['sale_id']?.toString())
            .firstOrNull;
        if (sale != null) await _selectSale(sale);
      }
      if (mounted) setState(() {});
    });
  }

  // يختار الفاتورة ويحمّل بياناتها
  Future<void> _selectSale(JMap? value) async {
    return CachePartitions.run(() async {
      for (final line in _lines) {
        line.dispose();
      }
      _lines.clear();
      _alreadyReturned.clear();
      _customerBalance = 0;
      _sale = value;
      if (value != null) {
        try {
          final state = await _service.returnableSale(
            widget.companyCode,
            '${value['id']}',
            toDate: DateFormat('yyyy-MM-dd').format(DateTime.now()),
            excludeReturnId: widget.editItem?['id']?.toString(),
          );
          final remaining = state['remaining_quantities'] is Map
              ? Map<String, dynamic>.from(state['remaining_quantities'] as Map)
              : <String, dynamic>{};
          for (final item in _invoiceItems) {
            final code = '${item['code']}';
            _alreadyReturned[code] = (n(item['quantity']) - n(remaining[code]))
                .clamp(0, double.infinity)
                .toDouble();
          }
          _customerBalance = n(state['customer_balance']);
        } catch (_) {}
        if (widget.editItem != null &&
            widget.editItem!['sale_id']?.toString() ==
                value['id']?.toString() &&
            widget.editItem!['items'] is List) {
          for (final item
              in (widget.editItem!['items'] as List).whereType<Map>()) {
            final product = _invoiceItems
                .where((row) =>
                    row['code']?.toString() == item['code']?.toString())
                .firstOrNull;
            if (product != null) {
              _lines.add(
                  ReturnLine(product: product, quantity: n(item['quantity'])));
            }
          }
        }
        if (_hasAvailableReturnItem) _lines.add(ReturnLine());
      }
      _draft.bind(_draftControllers());
      if (mounted) setState(() {});
    });
  }

  // يضيف سطر مرتجع جديدًا
  void _addReturnLine() {
    if (_sale == null && !PermissionsService().canReturnWithoutInvoice) return;
    if (!_hasAvailableReturnItem) return;
    final line = ReturnLine();
    setState(() => _lines.add(line));
    _draft.bind(_draftControllers());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) line.nameFocus.requestFocus();
    });
  }

  // قائمة الأسعار المسموحة للمستخدم في المرتجع: نفس منطق البيع،
  // بمفاتيح العرض وحدها (وقرار «تغيير سعر البيع» على الخادم).
  Widget _pricePicker(ReturnLine line) {
    final options =
        allowedItemPricesFor('returns', companyCode: widget.companyCode);
    if (options.length < 2) return const SizedBox.shrink();
    return PopupMenuButton<String>(
      tooltip: 'اختيار السعر',
      padding: EdgeInsets.zero,
      icon: const Icon(Icons.arrow_drop_down, size: 18),
      onSelected: (field) {
        final product = line.product;
        if (product == null) return;
        for (final price in options) {
          if (price.field != field) continue;
          final value = itemPriceOf(Map<String, dynamic>.from(product), price,
              section: 'returns');
          if (value != null && mounted) {
            setState(() => line.price.text = plain(value));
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

  // يختار صنف المرتجع للسطر
  void _selectReturnProduct(ReturnLine line, JMap product,
      {double? quantity, bool setCode = true}) {
    if (_lines.any((other) =>
        !identical(other, line) &&
        other.product?['code']?.toString() == product['code']?.toString())) {
      return;
    }
    line.product = product;
    if (setCode) line.code.text = '${product['code'] ?? ''}';
    line.name.text = '${product['name'] ?? ''}';
    if (quantity != null && quantity > 0) {
      line.qty.text = quantity == quantity.roundToDouble()
          ? quantity.toInt().toString()
          : quantity.toString();
    } else if (n(line.qty.text) <= 0) {
      line.qty.text = '1';
    }
    // السعر: المختار في الافتراضيات، وإلا سعر الفاتورة (المرتجع لازم
    // يطابق البيع)، وإلا **أول سعر فعّال** من مفتاح العرض.
    final chosen = savedPagePrice(widget.companyCode, 'returns', product);
    final _effective =
        effectivePriceKeysFor('returns', companyCode: widget.companyCode);
    final _firstKey = _effective.isEmpty ? 'selling_price' : _effective.first;
    line.price.text = chosen == null
        ? '${product['price'] ?? product[_firstKey] ?? product['selling_price'] ?? ''}'
        : plain(chosen);
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) line.qtyFocus.requestFocus();
    });
  }

  // يعالج إدخال كود صنف المرتجع
  // يقرأ الكود أثناء الكتابة: الصنف يظهر أول ما الكود يكتمل،
  // والكمية تظهر لما أرقام الوزن تكتمل.
  void _onReturnCodeChanged(ReturnLine line, String value) {
    final options = _optionsFor(line);
    final resolved = resolveItemCode<JMap>(
      value.trim(),
      CodeDefaultsService.instance.value(widget.companyCode),
      (code) => options
          .where((item) =>
              item['code']?.toString().toLowerCase() == code.toLowerCase())
          .firstOrNull,
    );
    final product = resolved.item;
    if (product == null) {
      if (line.product != null) setState(() => line.product = null);
      return;
    }
    if (line.product?['code']?.toString() == product['code']?.toString()) {
      if (resolved.fromLabel) {
        setState(() => line.qty.text = resolved.quantity ==
                resolved.quantity.roundToDouble()
            ? resolved.quantity.toInt().toString()
            : resolved.quantity.toString());
      }
      return;
    }
    _selectReturnProduct(line, product,
        quantity: resolved.fromLabel ? resolved.quantity : null,
        setCode: false);
  }

  void _submitReturnProduct(ReturnLine line, String value) {
    final query = value.trim().toLowerCase();
    final options = _optionsFor(line);
    // الكود ممكن يكون ملصق وزن: نطابق جزء الصنف والكمية تيجي من الوزن
    final resolved = resolveItemCode<JMap>(
      value.trim(),
      CodeDefaultsService.instance.value(widget.companyCode),
      (code) => options
          .where((item) =>
              item['code']?.toString().toLowerCase() == code.toLowerCase())
          .firstOrNull,
    );
    final product = resolved.item ??
        options
            .where((item) =>
                item['code']?.toString().toLowerCase() == query ||
                item['name']?.toString().toLowerCase() == query)
            .firstOrNull;
    if (product != null) {
      _selectReturnProduct(line, product,
          quantity: resolved.fromLabel ? resolved.quantity : null,
          setCode: true);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('اختر صنفًا من أصناف فاتورة البيع'),
      ));
      line.qtyFocus.requestFocus();
    }
  }

  // يعالج إدخال كمية المرتجع
  void _submitReturnQuantity(int index) {
    final line = _lines[index];
    final product = line.product;
    if (product != null &&
        n(line.qty.text) > _availableQuantity(product) + .0001) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('الكمية أكبر من المتاح للصنف ${product['name']}'),
      ));
      return;
    }
    if (index == _lines.length - 1) {
      _addReturnLine();
    } else {
      final next = _lines[index + 1];
      if (next.product == null) {
        next.nameFocus.requestFocus();
      } else {
        next.qtyFocus.requestFocus();
      }
    }
  }

  // يبني رأس عمود في جدول المرتجع
  Widget _returnHeader(String title, double width) => SizedBox(
        width: width,
        child: Text(title,
            textAlign: TextAlign.center,
            style: TextStyle(
                fontFamily: 'Cairo',
                fontWeight: FontWeight.bold,
                color: AppTheme.accentFor(context),
                fontSize: 12)),
      );

  // يبني جدول أصناف المرتجع
  Widget _buildReturnItemsTable() {
    if (_sale == null && !_noInvoiceMode) return const SizedBox.shrink();
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: SizedBox(
        width: 760,
        child: Column(children: [
          Row(children: [
            _returnHeader('الكود', 100),
            const SizedBox(width: 5),
            _returnHeader('الصنف', 220),
            const SizedBox(width: 5),
            _returnHeader('المتاح', 80),
            const SizedBox(width: 5),
            _returnHeader('كمية المرتجع', 105),
            const SizedBox(width: 5),
            _returnHeader('السعر', 90),
            const SizedBox(width: 5),
            _returnHeader('الإجمالي', 100),
            const SizedBox(width: 40),
          ]),
          const SizedBox(height: 4),
          ...List.generate(_lines.length, (index) {
            final line = _lines[index];
            final options = _optionsFor(line);
            return Container(
              padding: const EdgeInsets.symmetric(vertical: 4),
              decoration: BoxDecoration(
                  border: Border(
                      bottom: BorderSide(
                color: AppTheme.textHintFor(context).withValues(alpha: .25),
              ))),
              child: Row(children: [
                SizedBox(
                    width: 100,
                    child: TextField(
                      controller: line.code,
                      textAlign: TextAlign.center,
                      textInputAction: TextInputAction.next,
                      onChanged: (value) => _onReturnCodeChanged(line, value),
                      onSubmitted: (value) => _submitReturnProduct(line, value),
                      decoration: const InputDecoration(
                          hintText: 'الكود', isDense: true),
                    )),
                const SizedBox(width: 5),
                SizedBox(
                    width: 220,
                    child: RawAutocomplete<JMap>(
                      textEditingController: line.name,
                      focusNode: line.nameFocus,
                      displayStringForOption: (item) => '${item['name'] ?? ''}',
                      optionsBuilder: (value) {
                        final query = value.text.trim().toLowerCase();
                        if (query.isEmpty) return options;
                        return options.where((item) =>
                            '${item['code']} ${item['name']}'
                                .toLowerCase()
                                .contains(query));
                      },
                      optionsViewBuilder: (context, onSelected, options) =>
                          Material(
                        elevation: 4,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 200),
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
                      onSelected: (item) => _selectReturnProduct(line, item),
                      fieldViewBuilder:
                          (context, controller, focusNode, onSubmitted) =>
                              TextField(
                        controller: controller,
                        focusNode: focusNode,
                        textInputAction: TextInputAction.next,
                        onChanged: (value) {
                          if (line.product != null &&
                              line.product!['name']?.toString().toLowerCase() !=
                                  value.trim().toLowerCase()) {
                            line.product = null;
                            line.code.clear();
                            line.qty.clear();
                            setState(() {});
                          }
                        },
                        onSubmitted: (value) =>
                            _submitReturnProduct(line, value),
                        decoration: const InputDecoration(
                            hintText: 'الصنف', isDense: true),
                      ),
                    )),
                const SizedBox(width: 5),
                SizedBox(
                    width: 80,
                    child: Text(
                      line.product == null
                          ? '—'
                          : (_sale == null
                              ? '—'
                              : money(_availableQuantity(line.product!))),
                      textAlign: TextAlign.center,
                    )),
                const SizedBox(width: 5),
                SizedBox(
                    width: 105,
                    child: TextField(
                      controller: line.qty,
                      focusNode: line.qtyFocus,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      textInputAction: index == _lines.length - 1
                          ? TextInputAction.done
                          : TextInputAction.next,
                      onChanged: (_) => _totals.value++,
                      onSubmitted: (_) => _submitReturnQuantity(index),
                      decoration: const InputDecoration(
                          hintText: 'الكمية', isDense: true),
                    )),
                const SizedBox(width: 5),
                SizedBox(
                    width: 118,
                    child: Row(children: [
                      Expanded(
                        child: TextField(
                          controller: line.price,
                          focusNode: line.priceFocus,
                          enabled:
                              PermissionsService().canChangeSellingPrice,
                          keyboardType: const TextInputType.numberWithOptions(
                              decimal: true),
                          textAlign: TextAlign.center,
                          onChanged: (_) => _totals.value++,
                          decoration: const InputDecoration(
                              hintText: 'السعر', isDense: true),
                        ),
                      ),
                      _pricePicker(line),
                    ])),
                const SizedBox(width: 5),
                SizedBox(
                    width: 100,
                    child: ListenableBuilder(
                      listenable: line.qty,
                      builder: (context, _) => Text(money(line.amount),
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontWeight: FontWeight.bold)),
                    )),
                SizedBox(
                    width: 40,
                    child: IconButton(
                      tooltip: 'حذف الصنف',
                      icon: const Icon(Icons.delete_outline, size: 20),
                      onPressed: () {
                        line.dispose();
                        setState(() => _lines.removeAt(index));
                        _draft.bind(_draftControllers());
                      },
                    )),
              ]),
            );
          }),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: !_hasAvailableReturnItem ? null : _addReturnLine,
              icon: const Icon(Icons.add),
              label: const Text('إضافة صنف من الفاتورة'),
            ),
          ),
        ]),
      ),
    );
  }

  // يتحقق من البيانات ويحفظها
  Future<void> _save() async {
    return CachePartitions.run(() async {
      final selectedLines = _lines
          .where((line) => line.product != null && n(line.qty.text) > 0)
          .toList();
      if (_store == null || _returnTotal <= 0 || selectedLines.isEmpty) return;
      if (_sale == null) {
        if (!PermissionsService().canReturnWithoutInvoice) return;
        if (_customerCode == null || _customerCode!.isEmpty) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text('اختر العميل قبل حفظ مرتجع بدون فاتورة')));
          return;
        }
      }
      if (_lines.any(
          (line) => line.product == null && line.name.text.trim().isNotEmpty)) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('أكمل اختيار الصنف من فاتورة البيع أو امسح السطر'),
        ));
        return;
      }
      if (_refundAmount > 0 && (_method == null || _safe == null)) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('اختر طريقة الدفع والخزينة لرد المبلغ')));
        return;
      }
      for (final line in selectedLines) {
        if (_sale == null) break;
        final item = line.product!;
        if (n(line.qty.text) > _availableQuantity(item) + .0001) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(
                  'الكمية المرتجعة للصنف ${item['name']} أكبر من المتاح')));
          return;
        }
      }
      setState(() => _busy = true);
      try {
        final items = selectedLines
            .map((line) => {
                  'code': line.product!['code'],
                  'name': line.product!['name'],
                  'quantity': n(line.qty.text),
                  'price': n(line.price.text),
                  'total': line.amount,
                })
            .toList();
        await _service.save('returns', {
          'id': widget.editItem?['id']?.toString() ?? _service.newId(),
          'company_code': widget.companyCode,
          'branch_code':
              _sale?['branch_code']?.toString() ??
                  widget.selectedBranchCode ??
                  '',
          'store_code': _store,
          if (widget.editItem != null)
            'base_updated_at': widget.editItem!['updated_at'],
          'serial': widget.editItem?['serial'] ?? 0,
          'date': widget.editItem?['date'] ??
              DateFormat('yyyy-MM-dd').format(_date),
          'sale_id': _sale?['id'] ?? '',
          'invoice_serial': _sale?['serial'] ?? 0,
          'customer_code': _sale?['customer_code'] ?? _customerCode ?? '',
          'customer_name':
              _sale?['customer_name'] ?? _customerName ?? 'عميل نقدي',
          'items': items,
          'total': _returnTotal,
          'settlement_mode': _settlementMode,
          'credit_amount': _creditAmount.clamp(0, _returnTotal),
          'refund_amount': _refundAmount,
          'payments': _refundAmount > 0
              ? [
                  {
                    'method': _method,
                    'treasury': _safe,
                    'amount': _refundAmount
                  }
                ]
              : [],
          'employee': widget.userName ?? '',
        });
        // دخل الطابور أو حُفظ على الخادم: المسودة انتهت مهمتها
        await _draft.clear();
        if (mounted)
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('تم حفظ المرتجع')));
        await _selectSale(null);
      } catch (e) {
        if (mounted)
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('$e')));
      } finally {
        if (mounted) setState(() => _busy = false);
      }
    });
  }

  // يبني واجهة العنصر ويعيد شجرة العناصر
  // رقم الإذن المعروض فوق: بيتحسب مرة لكل فرع (عرض فقط، السيرفر يخصص الفعلي)
  final Map<String, int> _serialMemo = {};
  String? _serialLabel(String? branch) {
    if (widget.editItem != null) return 'إذن رقم: ${widget.editItem!['serial']}';
    if (branch == null || branch.isEmpty) return null;
    final n = _serialMemo.putIfAbsent(branch,
        () => _service.nextSerialPreview('returns', widget.companyCode, branch));
    return 'إذن رقم: $n';
  }

  @override
  Widget build(BuildContext context) => CommercialPageFrame(
        companyCode: widget.companyCode,
        lastSyncKey: 'last_sync_returns_${widget.companyCode}',
        refreshSection: 'returns',
        serialLabel: _serialLabel(_sale?['branch_code']?.toString()),
        title: widget.editItem == null ? 'مرتجع مبيعات' : 'تعديل مرتجع مبيعات',
        child: ListView(padding: const EdgeInsets.all(16), children: [
          FormDraftBar(draft: _draft, onResolved: () => setState(() {})),
          DropdownButtonFormField<JMap>(
            dropdownColor: AppTheme.dropdownBackground(context),
            initialValue: _sale,
            decoration: const InputDecoration(labelText: 'فاتورة البيع'),
            items: _sales
                .map((sale) => DropdownMenuItem(
                      value: sale,
                      child: Text(
                          'فاتورة ${sale['serial']} · ${sale['customer_name']} · ${sale['date']}'),
                    ))
                .toList(),
            onChanged: _selectSale,
          ),
          if (PermissionsService().canReturnWithoutInvoice &&
              widget.editItem == null) ...[
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                onPressed: () => setState(() {
                  _sale = null;
                  _customerCode = null;
                  _customerName = null;
                  for (final line in _lines) {
                    line.dispose();
                  }
                  _lines.clear();
                  _lines.add(ReturnLine());
                }),
                icon: const Icon(Icons.receipt_long_rounded, size: 16),
                label: const Text('مرتجع بدون فاتورة',
                    style: TextStyle(fontFamily: 'Cairo', fontSize: 12)),
              ),
            ),
            if (_sale == null) ...[
              DropdownButtonFormField<String>(
                dropdownColor: AppTheme.dropdownBackground(context),
                initialValue: _customers
                        .any((c) => '${c['code']}' == _customerCode)
                    ? _customerCode
                    : null,
                decoration: const InputDecoration(labelText: 'العميل'),
                items: _customers
                    .map((customer) => DropdownMenuItem<String>(
                          value: '${customer['code']}',
                          child: Text('${customer['name']}'),
                        ))
                    .toList(),
                onChanged: (value) => setState(() {
                  _customerCode = value;
                  _customerName = _customers
                      .firstWhere((c) => '${c['code']}' == value,
                          orElse: () => <String, dynamic>{})['name']
                      ?.toString();
                }),
              ),
              const SizedBox(height: 6),
              Text(
                'بدون فاتورة: العميل مطلوب، والتسوية بتتحسب على رصيده.',
                style: TextStyle(
                    color: AppTheme.textHintFor(context),
                    fontSize: 11,
                    fontFamily: 'Cairo'),
              ),
            ],
          ],
          const SizedBox(height: 10),
          TransactionDateField(
            value: _date,
            onChanged: (value) => setState(() => _date = value),
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            dropdownColor: AppTheme.dropdownBackground(context),
            initialValue: _stores.any((store) => '${store['code']}' == _store)
                ? _store
                : null,
            decoration:
                const InputDecoration(labelText: 'المخزن الذي يستقبل المرتجع'),
            items: _stores
                .map((store) => DropdownMenuItem(
                      value: '${store['code']}',
                      child: Text('${store['name']}'),
                    ))
                .toList(),
            onChanged: (value) => setState(() => _store = value),
          ),
          const SizedBox(height: 12),
          _buildReturnItemsTable(),
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(
            dropdownColor: AppTheme.dropdownBackground(context),
            initialValue: _settlementMode,
            decoration:
                const InputDecoration(labelText: 'طريقة تسوية قيمة المرتجع'),
            items: const [
              DropdownMenuItem(
                  value: 'credit_first',
                  child: Text('خصم من مديونية العميل أولًا ثم رد الزيادة')),
              DropdownMenuItem(
                  value: 'cash_refund',
                  child: Text('رد كامل قيمة المرتجع من الخزينة')),
            ],
            onChanged: (value) =>
                setState(() => _settlementMode = value ?? 'credit_first'),
          ),
          const SizedBox(height: 8),
          ListenableBuilder(
            listenable: _totals,
            builder: (context, _) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                      'رصيد العميل الآجل: ${money(_customerBalance)} · قيمة المرتجع: ${money(_returnTotal)} · تخصم من المديونية: ${money(_creditAmount)} · المردود من الخزينة: ${money(_refundAmount)}'),
                  if (_refundAmount > 0) ...[
                    DropdownButtonFormField<String>(
                      dropdownColor: AppTheme.dropdownBackground(context),
                      initialValue: _methods
                              .any((method) => '${method['name']}' == _method)
                          ? _method
                          : null,
                      decoration:
                          const InputDecoration(labelText: 'طريقة رد المبلغ'),
                      items: _methods
                          .map((method) => DropdownMenuItem(
                                value: '${method['name']}',
                                child: Text('${method['name']}'),
                              ))
                          .toList(),
                      onChanged: (value) => setState(() => _method = value),
                    ),
                    DropdownButtonFormField<String>(
                      dropdownColor: AppTheme.dropdownBackground(context),
                      initialValue:
                          _safes.any((safe) => '${safe['name']}' == _safe)
                              ? _safe
                              : null,
                      decoration: const InputDecoration(
                          labelText: 'الخزينة التي سيخرج منها المبلغ'),
                      items: _safes
                          .map((safe) => DropdownMenuItem(
                                value: '${safe['name']}',
                                child: Text('${safe['name']}'),
                              ))
                          .toList(),
                      onChanged: (value) => setState(() => _safe = value),
                    ),
                  ],
                ]),
          ),
          FilledButton.icon(
            onPressed: _busy ? null : _save,
            icon: const Icon(Icons.save),
            label:
                Text(widget.editItem == null ? 'حفظ المرتجع' : 'حفظ التعديل'),
          ),
        ]),
      );
}
