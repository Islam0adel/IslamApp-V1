// frontend/lib/views/dashboard/page_defaults_page.dart

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/theme.dart';
import '../../services/cache_partitions.dart';
import '../../services/page_defaults_service.dart';
import '../../services/item_price.dart';
import '../../services/permissions_service.dart';
import '../widgets/glass_card.dart';
import '../widgets/glass_dropdown.dart';
import 'commercial/commercial_shared.dart';

/// مواصفة حقل افتراضي داخل تبويب صفحة.
class _FieldSpec {
  final String key;
  final String label;

  /// مصدر الخيارات: branches / stores / customers / suppliers / safes /
  /// methods / people / types.
  final String source;

  /// اسم المفتاح الذي يُحفظ به الاختيار داخل عنصر الكتالوج.
  final String valueKey;

  final IconData icon;

  /// مفتاح حقل الفرع الذي تُصفّى به المخازن، إن وُجد.
  final String branchKey;

  const _FieldSpec(
    this.key,
    this.label,
    this.source,
    this.valueKey,
    this.icon, {
    this.branchKey = 'branch',
  });
}

/// مواصفة تبويب صفحة إدخال.
class _PageSpec {
  final String key;
  final String title;
  final IconData icon;
  final List<_FieldSpec> fields;

  const _PageSpec(this.key, this.title, this.icon, this.fields);
}

/// صفحة افتراضيات الصفحات: تبويب لكل صفحة إدخال، وتبويب لإعدادات الكود.
class PageDefaultsPage extends StatefulWidget {
  final String companyCode;

  const PageDefaultsPage({super.key, required this.companyCode});

  @override
  State<PageDefaultsPage> createState() => _PageDefaultsPageState();
}

class _PageDefaultsPageState extends State<PageDefaultsPage> {
  // تعريف التبويبات وحقولها. الترتيب هنا هو ترتيب الظهور في الشاشة.
  static const List<_PageSpec> _pages = [
    _PageSpec('sales', 'مبيعات', Icons.point_of_sale_rounded, [
      _FieldSpec('branch', 'الفرع', 'branches', 'code', Icons.account_tree_rounded),
      _FieldSpec('store', 'المخزن', 'stores', 'code', Icons.warehouse_rounded),
      _FieldSpec('customer', 'العميل', 'customers', 'code', Icons.person_rounded),
      _FieldSpec('seller', 'البائع', 'people', 'name', Icons.badge_rounded),
      _FieldSpec('cashier', 'الكاشير', 'people', 'name', Icons.point_of_sale_rounded),
      _FieldSpec('method', 'طريقة الدفع', 'methods', 'name', Icons.payments_rounded),
      _FieldSpec('safe', 'الخزينة', 'safes', 'name', Icons.savings_rounded),
      _FieldSpec('price', 'السعر الافتراضي', 'prices', 'key', Icons.sell_rounded),
    ]),
    // المرتجعات: الفرع إجباري من الشاشة السابقة، والعميل بيجي من الفاتورة
    _PageSpec('returns', 'مرتجعات', Icons.assignment_return_rounded, [
      _FieldSpec('store', 'المخزن', 'stores', 'code', Icons.warehouse_rounded),
      _FieldSpec('price', 'السعر الافتراضي', 'prices', 'key', Icons.sell_rounded),
    ]),
    _PageSpec('purchases', 'مشتريات', Icons.shopping_cart_rounded, [
      _FieldSpec('branch', 'الفرع', 'branches', 'code', Icons.account_tree_rounded),
      _FieldSpec('store', 'المخزن', 'stores', 'code', Icons.warehouse_rounded),
      _FieldSpec('supplier', 'المورد', 'suppliers', 'code', Icons.local_shipping_rounded),
      _FieldSpec('price', 'السعر الافتراضي', 'prices', 'key', Icons.sell_rounded),
    ]),
    _PageSpec('collections', 'تحصيلات', Icons.receipt_long_rounded, [
      _FieldSpec('branch', 'الفرع', 'branches', 'code', Icons.account_tree_rounded),
      _FieldSpec('customer', 'العميل', 'customers', 'code', Icons.person_rounded),
      _FieldSpec('safe', 'الخزينة', 'safes', 'name', Icons.savings_rounded),
      _FieldSpec('method', 'طريقة الدفع', 'methods', 'name', Icons.payments_rounded),
    ]),
    _PageSpec('settlements', 'تسويات موردين', Icons.handshake_rounded, [
      _FieldSpec('supplier', 'المورد', 'suppliers', 'code', Icons.local_shipping_rounded),
      _FieldSpec('safe', 'الخزينة', 'safes', 'name', Icons.savings_rounded),
      _FieldSpec('method', 'طريقة الدفع', 'methods', 'name', Icons.payments_rounded),
    ]),
    _PageSpec('stock_transfer', 'تحويل مخازن', Icons.swap_horiz_rounded, [
      _FieldSpec('from_branch', 'من فرع', 'branches', 'code', Icons.account_tree_rounded),
      _FieldSpec('to_branch', 'إلى فرع', 'branches', 'code', Icons.account_tree_rounded),
      _FieldSpec('from_store', 'من مخزن', 'stores', 'code', Icons.warehouse_rounded,
          branchKey: 'from_branch'),
      _FieldSpec('to_store', 'إلى مخزن', 'stores', 'code', Icons.warehouse_rounded,
          branchKey: 'to_branch'),
    ]),
    _PageSpec('treasury_transfer', 'تحويل خزائن', Icons.compare_arrows_rounded, [
      _FieldSpec('from_safe', 'من خزينة', 'safes', 'name', Icons.savings_rounded),
      _FieldSpec('to_safe', 'إلى خزينة', 'safes', 'name', Icons.savings_rounded),
    ]),
    _PageSpec('inventory', 'الجرد', Icons.inventory_rounded, [
      _FieldSpec('branch', 'الفرع', 'branches', 'code', Icons.account_tree_rounded),
      _FieldSpec('store', 'المخزن', 'stores', 'code', Icons.warehouse_rounded),
      _FieldSpec('inventory_type', 'النوع', 'inventory_types', 'name', Icons.swap_vert_rounded),
      _FieldSpec('price', 'السعر الافتراضي', 'prices', 'key', Icons.sell_rounded),
    ]),
    _PageSpec('journal', 'اليومية', Icons.menu_book_rounded, [
      _FieldSpec('safe', 'الخزينة', 'safes', 'name', Icons.savings_rounded),
      _FieldSpec('category', 'التصنيف', 'categories', 'name', Icons.category_rounded),
    ]),
  ];

  bool _loading = true;
  bool _saving = false;

  // الوحدة الافتراضية للأصناف الجديدة (تبويب الكود)
  String _defaultUnit = 'قطعة';
  String _userKey = '';
  Map<String, dynamic> _data = <String, dynamic>{};

  // كتالوجات جاهزة للقراءة من الكاش
  Map<String, List<JMap>> _catalogs = <String, List<JMap>>{};

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    super.dispose();
  }

  // يحمّل الافتراضيات والكتالوجات من الكاش
  Future<void> _load() async {
    return CachePartitions.run(() async {
      final prefs = await SharedPreferences.getInstance();
      final email = prefs.getString('user_email') ?? '';
      final name = prefs.getString('user_name') ?? '';
      _userKey = email.isNotEmpty ? email : (name.isNotEmpty ? name : 'default');

      final data = await PageDefaultsService().load(
        companyCode: widget.companyCode,
        userKey: _userKey,
      );

      final company = widget.companyCode;
      final employees = <JMap>[];
      final rawEmployees =
          CachePartitions.box('coding_box').get('${company}_employees',
              defaultValue: []);
      if (rawEmployees is List) {
        for (final row in rawEmployees.whereType<Map>()) {
          final employee = Map<String, dynamic>.from(row);
          if (employee['is_deleted'] == true) continue;
          if (employee['status']?.toString() == 'inactive') continue;
          employees.add(employee);
        }
      }
      final users = <JMap>[];
      final rawUsers =
          CachePartitions.box('users_box').get('company_$company', defaultValue: []);
      if (rawUsers is List) {
        for (final row in rawUsers.whereType<Map>()) {
          users.add(Map<String, dynamic>.from(row));
        }
      }
      final people = <JMap>[
        for (final user in users)
          {
            'name': (user['name'] ?? user['user_name'] ?? user['email'])
                ?.toString() ??
                '',
          },
        for (final employee in employees)
          if (!users.any((user) =>
              (user['name'] ?? user['user_name'] ?? user['email'])?.toString() ==
              employee['name']?.toString()))
            {'name': employee['name']?.toString() ?? ''},
      ].where((person) => '${person['name']}'.isNotEmpty).toList();

      final branches = catalog(company, 'branches')
          .where((branch) => PermissionsService().canAccessBranch('${branch['code']}'))
          .toList();

      final catalogs = <String, List<JMap>>{
        'branches': branches,
        'stores': catalog(company, 'stores'),
        'customers': catalog(company, 'customers'),
        'suppliers': catalog(company, 'suppliers'),
        'safes': catalog(company, 'safes'),
        'methods': catalog(company, 'payment_methods'),
        'people': people,
        'categories': catalog(company, 'types'),
        'inventory_types': const [
          {'name': 'general', 'label': 'جرد عام'},
          {'name': 'specific', 'label': 'جرد محدد'},
        ],
      };

      if (!mounted) return;
      setState(() {
        _data = Map<String, dynamic>.from(data);
        _catalogs = catalogs;
        final savedUnit = data['code'] is Map
            ? (data['code'] as Map)['unit']?.toString()
            : null;
        // «وزن» قيمة قديمة محفوظة: تُقرأ «كيلو»
        final normalized = savedUnit == 'وزن' ? 'كيلو' : savedUnit;
        _defaultUnit =
            (normalized == 'كيلو' || normalized == 'قطعة') ? normalized! : 'قطعة';
        _loading = false;
      });
    });
  }

  // يعيد خريطة التبويب الحالية، وينشئها لو مش موجودة
  Map<String, dynamic> _pageMap(String pageKey) {
    final existing = _data[pageKey];
    if (existing is Map) return Map<String, dynamic>.from(existing);
    return <String, dynamic>{};
  }

  // يحفظ قيمة افتراضية واحدة
  void _setValue(String pageKey, String fieldKey, String value) {
    setState(() {
      final page = _pageMap(pageKey);
      if (value.isEmpty) {
        page.remove(fieldKey);
      } else {
        page[fieldKey] = value;
      }
      if (page.isEmpty) {
        _data.remove(pageKey);
      } else {
        _data[pageKey] = page;
      }
    });
  }

  // يقرأ إعدادات الكود من الحقول

  // يحفظ كل الافتراضيات
  Future<void> _save() async {
    setState(() => _saving = true);
    final data = Map<String, dynamic>.from(_data);
    // قيم الكود الافتراضي بقت في صفحتها المستقلة؛ هنا نحافظ عليها ونحدّث الوحدة
    final previousCode = data['code'] is Map
        ? Map<String, dynamic>.from(data['code'] as Map)
        : <String, dynamic>{};
    data['code'] = {
      ...previousCode,
      'unit': _defaultUnit,
    };
    await PageDefaultsService().save(
      companyCode: widget.companyCode,
      userKey: _userKey,
      data: data,
    );
    if (!mounted) return;
    setState(() => _saving = false);
    _message('تم حفظ الافتراضيات');
  }

  // يستعيد إعدادات الكود الافتراضية

  // يعرض رسالة قصيرة
  void _message(String text) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.clearSnackBars();
    messenger.showSnackBar(SnackBar(
      content: Text(
        text,
        textAlign: TextAlign.center,
        style: const TextStyle(fontFamily: 'Cairo'),
      ),
    ));
  }

  // خيارات الحقل حسب مصدره، مع تصفية المخازن بالفرع المختار
  List<JMap> _optionsFor(String pageKey, _FieldSpec field) {
    // الأسعار خيارات ثابتة مصفّاة بصلاحيات العرض، مش من كتالوج
    if (field.source == 'prices') {
      // المشتريات والجرد تقييمهما بالتكلفة: الخيار الوحيد سعر الجملة
      if (pageKey == 'purchases' || pageKey == 'inventory') {
        return [
          <String, dynamic>{
            'key': 'wholesale_price',
            'label': 'سعر الجملة',
          },
        ];
      }
      return [
        for (final price in allowedItemPrices())
          <String, dynamic>{'key': price.field, 'label': price.label},
      ];
    }
    // وحدات القياس: قيمتان فقط (نفس قيم الخادم)
    if (field.source == 'units') {
      return [
        <String, dynamic>{'key': 'قطعة', 'label': 'قطعة'},
        <String, dynamic>{'key': 'وزن', 'label': 'وزن'},
      ];
    }
    final source = _catalogs[field.source] ?? const <JMap>[];
    if (field.source != 'stores') return source;
    final branch = _pageMap(pageKey)[field.branchKey]?.toString();
    if (branch == null || branch.isEmpty) return source;
    return source.where((store) {
      final assigned = store['branch_code']?.toString() ?? '';
      return assigned.isEmpty || assigned == branch;
    }).toList();
  }

  // يبني قائمة منسدلة لحقل واحد
  Widget _buildField(String pageKey, _FieldSpec field) {
    final options = _optionsFor(pageKey, field);
    final current = _pageMap(pageKey)[field.key]?.toString() ?? '';
    final exists = options.any(
      (option) => '${option[field.valueKey]}' == current,
    );
    final value = exists ? current : '';

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(field.icon, size: 14, color: AppTheme.accentFor(context)),
              const SizedBox(width: 6),
              Text(
                field.label,
                style: TextStyle(
                  color: AppTheme.textSoftFor(context),
                  fontSize: 12,
                  fontFamily: 'Cairo',
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          GlassDropdownField<String>(
            value: value,
            isExpanded: true,
            decoration: InputDecoration(
              filled: true,
              fillColor: GlassStyle.fill03For(context),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide.none,
              ),
              contentPadding:
                  const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
            ),
            style: TextStyle(
              color: AppTheme.textMainFor(context),
              fontSize: 13,
              fontFamily: 'Cairo',
            ),
            items: [
              const DropdownMenuItem<String>(
                value: '',
                child: Text(
                  'بدون افتراضي',
                  style: TextStyle(fontFamily: 'Cairo', fontSize: 13),
                ),
              ),
              for (final option in options)
                DropdownMenuItem<String>(
                  value: '${option[field.valueKey]}',
                  child: Text(
                    '${option['label'] ?? option['name'] ?? option[field.valueKey]}',
                    style: const TextStyle(fontFamily: 'Cairo', fontSize: 13),
                  ),
                ),
            ],
            onChanged: (selected) =>
                _setValue(pageKey, field.key, selected ?? ''),
          ),
          if (options.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'مفيش بيانات في التكويد لهذا الحقل',
                style: TextStyle(
                  color: AppTheme.textHintFor(context),
                  fontSize: 11,
                  fontFamily: 'Cairo',
                ),
              ),
            ),
        ],
      ),
    );
  }

  // يبني جسم تبويب صفحة
  Widget _buildPageTab(_PageSpec page) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: [
        Text(
          'الافتراضي اللي هيظهر أول ما تفتح صفحة ${page.title}. تقدر تسيبه فاضي.',
          style: TextStyle(
            color: AppTheme.textHintFor(context),
            fontSize: 12,
            fontFamily: 'Cairo',
          ),
        ),
        const SizedBox(height: 14),
        GlassCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            children: [
              for (final field in page.fields) _buildField(page.key, field),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: _pages.length,
      child: Scaffold(
        extendBodyBehindAppBar: true,
        body: Stack(
          children: [
            Positioned.fill(
              child: Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: AppTheme.settingsGradient(context),
                  ),
                ),
              ),
            ),
            SafeArea(
              child: _loading
                  ? Center(
                      child: CircularProgressIndicator(
                        color: AppTheme.accentFor(context),
                      ),
                    )
                  : Column(
                      children: [
                        Padding(
                          padding: const EdgeInsets.all(16),
                          child: Row(
                            children: [
                              IconButton(
                                icon: Icon(
                                  Icons.arrow_back_ios_new_rounded,
                                  color: AppTheme.textMainFor(context),
                                ),
                                onPressed: () => Navigator.pop(context),
                              ),
                              Expanded(
                                child: Text(
                                  'افتراضيات الصفحات',
                                  style: TextStyle(
                                    color: AppTheme.textMainFor(context),
                                    fontSize: 20,
                                    fontWeight: FontWeight.bold,
                                    fontFamily: 'Cairo',
                                  ),
                                  textAlign: TextAlign.center,
                                ),
                              ),
                              Container(
                                decoration: BoxDecoration(
                                  color: GlassStyle.fill10For(context),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: IconButton(
                                  icon: _saving
                                      ? SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: AppTheme.accentFor(context),
                                          ),
                                        )
                                      : Icon(
                                          Icons.save_rounded,
                                          color: AppTheme.accentFor(context),
                                        ),
                                  onPressed: _saving ? null : _save,
                                ),
                              ),
                            ],
                          ),
                        ),
                        TabBar(
                          isScrollable: true,
                          indicatorColor: AppTheme.accentFor(context),
                          labelColor: AppTheme.accentFor(context),
                          unselectedLabelColor: AppTheme.textHintFor(context),
                          labelStyle: const TextStyle(
                            fontFamily: 'Cairo',
                            fontWeight: FontWeight.bold,
                            fontSize: 13,
                          ),
                          unselectedLabelStyle: const TextStyle(
                            fontFamily: 'Cairo',
                            fontSize: 13,
                          ),
                          tabs: [
                            for (final page in _pages) Tab(text: page.title),
                          ],
                        ),
                        Expanded(
                          child: TabBarView(
                            children: [
                              for (final page in _pages) _buildPageTab(page),
                            ],
                          ),
                        ),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
