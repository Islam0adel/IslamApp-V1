// frontend/lib/views/dashboard/transfers/stock_transfers_page.dart
import '../../../services/cache_partitions.dart';
import 'dart:async';
import '../../widgets/glass_dropdown.dart';
import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';
import '../../../services/permissions_service.dart';
import '../../../services/stock_balance_service.dart';
import '../../../services/transfers_service.dart';
import '../../../services/commercial_service.dart';
import '../commercial/commercial_shared.dart';
import '../../../services/form_draft_store.dart';

// صفحة تحويل مخزني
class StockTransfersPage extends StatefulWidget {
  final String companyCode;
  final String? branchCode;
  final String? userName;
  final JMap? editItem;
  const StockTransfersPage(
      {super.key,
      required this.companyCode,
      this.branchCode,
      this.userName,
      this.editItem});
  // ينشئ كائن الحالة المرتبط بهذه الصفحة
  @override
  State<StockTransfersPage> createState() => _StockTransfersPageState();
}

// حالة الويدجت StockTransfersPage: تدير بيانات الشاشة وتفاعلاتها
class _StockTransfersPageState extends State<StockTransfersPage> {
  final _service = TransfersService();
  List<JMap> _branches = [], _products = [];

  /// فهرس بحث/كود مجهز مرة ويُعاد بناؤه عند تغيّر كتالوج الأصناف فقط.
  ProductIndex _productIndex = ProductIndex(const [], searchBarcode: false);

  StreamSubscription<BoxEvent>? _catalogSubscription;
  Timer? _catalogDebounce;
  final _items = <SaleLine>[];

  String? _fromBranch, _toBranch, _fromStore, _toStore;
  bool _busy = false;

  // مسودة الكتابة المحلية
  late final FormDraft _draft = FormDraft(
    pageId: DraftPages.stockTransfer,
    recordId: widget.editItem?['id']?.toString(),
    snapshot: _draftSnapshot,
    restore: _draftRestore,
  );

  // يحرّر الموارد المستخدمة عند إغلاق الشاشة
  @override
  // يحرّر الاشتراكات والمؤقتات عند إغلاق الصفحة
  void dispose() {
    _draft.flushNow();
    _draft.dispose();
    _catalogSubscription?.cancel();
    _catalogDebounce?.cancel();
    for (final item in _items) {
      item.dispose();
    }
    super.dispose();
  }

  // كل حقول النص التي تهم المسودة
  List<TextEditingController> _draftControllers() =>
      [for (final item in _items) item.qty];

  // يلتقط ما كُتب في التحويل للمسودة
  Map<String, dynamic> _draftSnapshot() {
    final items = _items
        .map((item) => {
              'code': item.product['code'],
              'name': item.product['name'],
              'qty': item.qty.text,
            })
        .toList();
    if (items.isEmpty) return const {};
    return {
      'from_branch': _fromBranch,
      'to_branch': _toBranch,
      'from_store': _fromStore,
      'to_store': _toStore,
      'items': items,
    };
  }

  // يعيد ما كُتب من المسودة إلى التحويل
  Future<void> _draftRestore(Map<String, dynamic> data) async {
    if (!mounted) return;
    setState(() {
      final fromBranch = data['from_branch']?.toString();
      if (fromBranch != null &&
          _branches.any((b) => '${b['code']}' == fromBranch)) {
        _fromBranch = fromBranch;
      }
      final toBranch = data['to_branch']?.toString();
      if (toBranch != null &&
          _branches.any((b) => '${b['code']}' == toBranch)) {
        _toBranch = toBranch;
      }
      final fromStore = data['from_store']?.toString();
      if (fromStore != null &&
          _fromStores.any((row) => '${row['code']}' == fromStore)) {
        _fromStore = fromStore;
      }
      final toStore = data['to_store']?.toString();
      if (toStore != null &&
          _toStores.any((row) => '${row['code']}' == toStore)) {
        _toStore = toStore;
      }
      for (final item in _items) {
        item.dispose();
      }
      _items.clear();
      for (final row in (data['items'] as List? ?? const [])) {
        if (row is! Map) continue;
        final code = row['code']?.toString() ?? '';
        final product = _productIndex.byCode(code) ??
            <String, dynamic>{
              'code': code,
              'name': row['name']?.toString() ?? '',
            };
        final line = SaleLine(product, 0, 0);
        line.qty.text = row['qty']?.toString() ?? '';
        _items.add(line);
      }
    });
    _draft.bind(_draftControllers());
  }

  // يعيد مخازن الفرع المصدر
  List<JMap> get _fromStores =>
      storesForBranch(widget.companyCode, _fromBranch);

  // يعيد مخازن الفرع الوجهة
  List<JMap> get _toStores => storesForBranch(widget.companyCode, _toBranch);

  // يهيّئ حالة الشاشة عند إنشائها
  @override
  void initState() {
    super.initState();

    _branches = catalog(widget.companyCode, 'branches')
        .where((b) => PermissionsService().canAccessBranch('${b['code']}'))
        .toList();
    _products = catalog(widget.companyCode, 'items');
    _productIndex = ProductIndex(_products, searchBarcode: false);
    _catalogSubscription = CachePartitions.box('coding_box')
        .watch()
        .listen((_) => _onCatalogChanged());

    _fromBranch = widget.editItem?['from_branch_code']?.toString() ??
        widget.branchCode ??
        _branches.firstOrNull?['code']?.toString();

    _toBranch = widget.editItem?['to_branch_code']?.toString() ??
        _branches
            .where((e) => '${e['code']}' != _fromBranch)
            .firstOrNull?['code']
            ?.toString();

    _fromStore = widget.editItem?['from_store_code']?.toString() ??
        _fromStores.firstOrNull?['code']?.toString();

    _toStore = widget.editItem?['to_store_code']?.toString() ??
        _toStores.firstOrNull?['code']?.toString();

    if (widget.editItem?['items'] is List) {
      for (final item in widget.editItem!['items']) {
        if (item is Map) {
          final product = _productIndex.byCode('${item['code']}') ??
              Map<String, dynamic>.from(item);
          _items.add(
            SaleLine(
              product,
              n(item['quantity']),
              n(item['price']),
            ),
          );
        }
      }
    }
    _draft.bind(_draftControllers());
    _draft.load().then((_) {
      if (mounted) setState(() {});
    });
  }

  // يحدّث القوائم عند تغيّر الكتالوج
  /// تحديث قوائم الفروع والأصناف عند مزامنة الكتالوج دون لمس الأصناف المضافة
  /// أو الاختيارات الحالية. الفروع تُرشَّح بنفس صلاحيات الوصول.
  void _onCatalogChanged() {
    _catalogDebounce?.cancel();
    _catalogDebounce = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      setState(() {
        _branches = catalog(widget.companyCode, 'branches')
            .where((b) => PermissionsService().canAccessBranch('${b['code']}'))
            .toList();
        _products = catalog(widget.companyCode, 'items');
        _productIndex = ProductIndex(_products, searchBarcode: false);
      });
    });
  }

  // يتحقق من البيانات ويحفظها
  Future<void> _save() async {
    return CachePartitions.run(() async {
      if (_fromBranch == null ||
          _toBranch == null ||
          _fromStore == null ||
          _toStore == null ||
          _items.isEmpty) {
        return;
      }

      setState(() => _busy = true);

      try {
        final stock = await StockBalanceService.calculateBalances(
          companyCode: widget.companyCode,
          branchCode: _fromBranch!,
          storeCode: _fromStore!,
          toDate: DateTime.now(),
          refreshWait: const Duration(seconds: 2),
        );

        final balances = {
          for (final s in stock) '${s['code']}': n(s['quantity']),
        };

        if (widget.editItem != null &&
            widget.editItem!['from_branch_code']?.toString() == _fromBranch &&
            widget.editItem!['from_store_code']?.toString() == _fromStore &&
            widget.editItem!['items'] is List) {
          for (final old
              in (widget.editItem!['items'] as List).whereType<Map>()) {
            final code = '${old['code']}';
            balances[code] = (balances[code] ?? 0) + n(old['quantity']);
          }
        }

        for (final item in _items) {
          if (n(item.qty.text) > (balances['${item.product['code']}'] ?? 0)) {
            throw Exception(
              'الكمية غير متاحة في المخزن المصدر للصنف '
              '${item.product['name']}',
            );
          }
        }

        await _service.save({
          'id': widget.editItem?['id']?.toString() ?? _service.newId(),
          'company_code': widget.companyCode,
          if (widget.editItem != null)
            'base_updated_at': widget.editItem!['updated_at'],
          'from_branch_code': _fromBranch,
          'from_store_code': _fromStore,
          'to_branch_code': _toBranch,
          'to_store_code': _toStore,
          'serial': widget.editItem?['serial'] ?? 0,
          'date': widget.editItem?['date'] ??
              DateFormat('yyyy-MM-dd').format(DateTime.now()),
          'items': _items
              .map((item) => {
                    'code': item.product['code'],
                    'name': item.product['name'],
                    'quantity': n(item.qty.text),
                    'price': n(item.price.text),
                  })
              .toList(),
          'statement': widget.editItem?['statement'] ?? '',
          'employee': widget.userName ?? '',
        });

        // دخل الطابور أو حُفظ على الخادم: المسودة انتهت مهمتها
        await _draft.clear();
        if (widget.editItem == null) {
          for (final item in _items) {
            item.dispose();
          }
          _items.clear();
        }

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('تم حفظ التحويل')),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('$e')),
          );
        }
      } finally {
        if (mounted) setState(() => _busy = false);
      }
    });
  }

  // يبني قائمة منسدلة
  Widget _dd(
    String title,
    String? value,
    List<JMap> list,
    ValueChanged<String?> onChanged,
  ) {
    return GlassDropdownField<String>(
      initialValue: list.any((e) => '${e['code']}' == value) ? value : null,
      decoration: InputDecoration(labelText: title),
      items: list
          .map(
            (e) => DropdownMenuItem(
              value: '${e['code']}',
              child: Text('${e['name']}'),
            ),
          )
          .toList(),
      onChanged: onChanged,
    );
  }

  // رقم الإذن المعروض فوق: على مستوى الشركة (نفس ترقيم السيرفر)، عرض فقط
  int? _serialMemo;
  String _serialLabel() {
    if (widget.editItem != null) return 'إذن رقم: ${widget.editItem!['serial']}';
    _serialMemo ??=
        CommercialService().nextSerialPreview('transfers', widget.companyCode, null);
    return 'إذن رقم: $_serialMemo';
  }

  // يبني واجهة العنصر ويعيد شجرة العناصر
  @override
  Widget build(BuildContext context) {
    return CommercialPageFrame(
        companyCode: widget.companyCode,
        serialLabel: _serialLabel(),
        refreshSection: 'transfers',
        title: widget.editItem == null ? 'تحويل مخزني' : 'تعديل تحويل مخزني',
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          FormDraftBar(draft: _draft, onResolved: () => setState(() {})),
          Wrap(
            spacing: 12,
            runSpacing: 8,
            children: [
              SizedBox(
                width: 220,
                child: _dd('من فرع', _fromBranch, _branches, (value) {
                  setState(() {
                    _fromBranch = value;
                    if (!_fromStores.any(
                      (e) => '${e['code']}' == _fromStore,
                    )) {
                      _fromStore = _fromStores.firstOrNull?['code']?.toString();
                    }
                  });
                }),
              ),
              SizedBox(
                width: 220,
                child: _dd(
                  'من مخزن',
                  _fromStore,
                  _fromStores,
                  (value) => setState(() => _fromStore = value),
                ),
              ),
              SizedBox(
                width: 220,
                child: _dd('إلى فرع', _toBranch, _branches, (value) {
                  setState(() {
                    _toBranch = value;
                    if (!_toStores.any(
                      (e) => '${e['code']}' == _toStore,
                    )) {
                      _toStore = _toStores.firstOrNull?['code']?.toString();
                    }
                  });
                }),
              ),
              SizedBox(
                width: 220,
                child: _dd(
                  'إلى مخزن',
                  _toStore,
                  _toStores,
                  (value) => setState(() => _toStore = value),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Autocomplete<JMap>(
            displayStringForOption: (e) => '${e['code']} — ${e['name']}',
            optionsBuilder: (value) => _productIndex.search(
              value.text,
              limit: null,
              trimQuery: false,
              emptyReturnsAll: true,
            ),
            onSelected: (product) {
              if (!_items.any(
                (item) => '${item.product['code']}' == '${product['code']}',
              )) {
                setState(() => _items.add(SaleLine(product, 1, 0)));
                _draft.bind(_draftControllers());
              }
            },
            optionsViewBuilder: (context, onSelected, options) {
              final w = (MediaQuery.sizeOf(context).width - 32)
                  .clamp(200.0, 420.0)
                  .toDouble();
              return Align(
                alignment: AlignmentDirectional.topStart,
                child: Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Material(
                    type: MaterialType.transparency,
                    child: GlassMenuBox(
                      width: w,
                      maxHeight: 240,
                      child: ListView.builder(
                        padding: EdgeInsets.zero,
                        shrinkWrap: true,
                        itemCount: options.length,
                        itemBuilder: (context, index) {
                          final option = options.elementAt(index);
                          return InkWell(
                            onTap: () => onSelected(option),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 10),
                              child: Text(
                                '${option['code']} — ${option['name']}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontFamily: 'Cairo',
                                    fontSize: 13,
                                    color: Theme.of(context)
                                        .textTheme
                                        .bodyMedium
                                        ?.color),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
              );
            },
            fieldViewBuilder: (context, controller, focusNode, onSubmit) {
              return TextField(
                controller: controller,
                focusNode: focusNode,
                decoration: const InputDecoration(
                  labelText: 'ابحث عن صنف لإضافته',
                ),
              );
            },
          ),
          ..._items.map(
            (item) => ListTile(
              title: Text('${item.product['name']}'),
              trailing: SizedBox(
                width: 90,
                child: TextField(
                  controller: item.qty,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'الكمية'),
                ),
              ),
            ),
          ),
          FilledButton.icon(
            onPressed: _busy ? null : _save,
            icon: const Icon(Icons.save),
            label: Text(
              widget.editItem == null ? 'حفظ التحويل' : 'حفظ التعديل',
            ),
          ),
        ],
      ),
    );
  }
}
