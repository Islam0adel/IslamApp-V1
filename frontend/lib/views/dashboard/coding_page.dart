// frontend/lib/views/dashboard/coding_page.dart
import 'dart:async';

import '../../services/cache_partitions.dart';
import 'package:flutter/material.dart';
import '../../core/theme.dart';
import '../../views/widgets/glass_card.dart';
import '../../services/code_defaults_service.dart';
import '../../services/coding_service.dart';
import '../../services/item_price.dart';
import '../../services/price_types_service.dart';
import '../../models/coding_model.dart';
import 'package:hive_flutter/hive_flutter.dart';
import '../../services/permissions_service.dart';
import '../../services/form_draft_store.dart';
import 'price_types_page.dart';

// امتداد يعيد أول عنصر أو null
extension _CodingFirstOrNull<T> on Iterable<T> {
  // يعيد أول عنصر في المجموعة أو null
  T? get firstOrNull {
    final iterator = this.iterator;
    return iterator.moveNext() ? iterator.current : null;
  }
}

// صفحة إضافة أصناف الترميز
class CodingPage extends StatefulWidget {
  final String companyCode;
  const CodingPage({super.key, required this.companyCode});

  // ينشئ كائن الحالة المرتبط بهذا العنصر
  @override
  State<CodingPage> createState() => _CodingPageState();
}

// حالة الويدجت CodingPage: تدير بيانات الشاشة وتفاعلاتها
class _CodingPageState extends State<CodingPage> with TickerProviderStateMixin {
  final CodingService _codingService = CodingService();

  bool _isLoading = false;
  bool _saveInFlight = false;
  bool _isEditMode = false;

  // تحديث لحظي من صندوق التكويد المحلي (بدون أي طلب شبكة)
  StreamSubscription? _codingSub;
  Timer? _watchDebounce;

  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _codeController = TextEditingController();
  final TextEditingController _barcodeController = TextEditingController();
  final TextEditingController _wholesalePriceController =
      TextEditingController();
  // هل الصنف المفتوح للتعديل موسوم "سعر غير محدد"
  bool _editingCostPending = false;
  final TextEditingController _sellingPriceController = TextEditingController();
  // الأصناف: سعر نص الجملة وسعر العرض الخاص (فارغ = غير محدد)
  // حقول أسعار طلب المستخدم مسحها بالزرار (نص الجملة/عرض خاص)
  final Set<String> _clearedPrices = <String>{};

  // متحكمات كل أسعار الأنواع (مفتاح النوع ← متحكم) — المصدر الوحيد
  // للحقول والحفظ والتحميل والمسح (نص الجملة وعرض خاص بقوا أنواعًا).
  final Map<String, TextEditingController> _extraPriceControllers = {};

  // وحدة قياس الصنف: قيمتان فقط
  String _unitValue = "قطعة";

  String _selectedCategory = "items";
  String? _selectedType;
  String? _selectedStoreBranch;
  List<Map<String, String>> _storeBranches = [];

  // مسودة الكتابة المحلية
  late final FormDraft _draft = FormDraft(
    pageId: DraftPages.coding,
    recordId: null,
    snapshot: _draftSnapshot,
    restore: _draftRestore,
  );

  // يهيّئ حالة الشاشة عند إنشائها
  @override
  void initState() {
    super.initState();
    // الوحدة الافتراضية من إعداد الشركة في الكاش (قطعة/كيلو)
    _unitValue = CodeDefaultsService.instance.defaultUnit(widget.companyCode);
    final rawBranches = CachePartitions.box('coding_box')
        .get('${widget.companyCode}_branches', defaultValue: []);
    if (rawBranches is List) {
      _storeBranches = rawBranches
          .whereType<Map>()
          .map((e) => {
                'code': e['code']?.toString() ?? '',
                'name': e['name']?.toString() ?? '',
              })
          .where((e) =>
              e['code']!.isNotEmpty &&
              PermissionsService().canAccessBranch(e['code']!))
          .toList();
    }
    _selectedStoreBranch = _storeBranches.firstOrNull?['code'];
    _draft.bind([
      _nameController,
      _codeController,
      _barcodeController,
      _wholesalePriceController,
      _sellingPriceController,
    ]);
    _loadNextCode();
    _draft.load().then((_) {
      if (mounted) setState(() {});
    });

    // أي تغيير في صندوق التكويد (من WebSocket أو مزامنة خلفية) يحدّث الكود التالي من المحلي
    _codingSub = CachePartitions.box('coding_box').watch().listen((_) {
      _watchDebounce?.cancel();
      _watchDebounce = Timer(const Duration(milliseconds: 300), () {
        if (!mounted) return;
        if (_isLoading || _saveInFlight || _isEditMode) return;
        // لا إعادة تحميل فوق حوار أو شاشة مفتوحة
        if (ModalRoute.of(context)?.isCurrent != true) return;
        _loadNextCode();
      });
    });
  }

  // يلتقط ما كُتب في الصفحة للمسودة
  Map<String, dynamic> _draftSnapshot() {
    final name = _nameController.text.trim();
    final barcode = _barcodeController.text.trim();
    final wholesale = _wholesalePriceController.text.trim();
    final selling = _sellingPriceController.text.trim();
    if (name.isEmpty &&
        barcode.isEmpty &&
        wholesale.isEmpty &&
        selling.isEmpty &&
        _selectedType == null) {
      return const {};
    }
    return {
      'name': _nameController.text,
      'code': _codeController.text,
      'barcode': _barcodeController.text,
      'wholesale': _wholesalePriceController.text,
      'selling': _sellingPriceController.text,
      'category': _selectedCategory,
      'type': _selectedType,
      'branch': _selectedStoreBranch,
    };
  }

  // يعيد ما كُتب من المسودة إلى الحقول
  Future<void> _draftRestore(Map<String, dynamic> data) async {
    if (!mounted) return;
    setState(() {
      final category = data['category']?.toString();
      if (category != null && category.isNotEmpty) {
        _selectedCategory = category;
        _isEditMode = false;
      }
      final type = data['type']?.toString();
      _selectedType = (type == null || type.isEmpty) ? null : type;
      final branch = data['branch']?.toString();
      if (branch != null && branch.isNotEmpty) _selectedStoreBranch = branch;
      _nameController.text = data['name']?.toString() ?? '';
      _codeController.text = data['code']?.toString() ?? '';
      _barcodeController.text = data['barcode']?.toString() ?? '';
      _wholesalePriceController.text = data['wholesale']?.toString() ?? '';
      _sellingPriceController.text = data['selling']?.toString() ?? '';
    });
  }

  // الفئات اللي كودها تلقائي ومقفول (كلها ما عدا الأصناف) وقت الإضافة
  bool get _autoCodeCategory => _selectedCategory != "items";

  // يحمّل كود الترميز التالي
  Future<void> _loadNextCode() async {
    return CachePartitions.run(() async {
      if (_isEditMode) return;

      try {
        final Box codingBox = CachePartitions.box('coding_box');
        final String localKey = "${widget.companyCode}_$_selectedCategory";
        int maxCode = 0;
        final categoryAtStart = _selectedCategory;

        List<CodingModel> items = [];

        if (codingBox.containsKey(localKey)) {
          final rawData = codingBox.get(localKey);
          if (rawData is List) {
            items = rawData
                .map((item) =>
                    CodingModel.fromMap(Map<String, dynamic>.from(item as Map)))
                .toList();
          }
        }

        if (items.isEmpty) {
          items = await _codingService.getCodingList(
            companyCode: widget.companyCode,
            category: _selectedCategory,
          );
        }

        for (var item in items) {
          int current = int.tryParse(item.code) ?? 0;
          if (current > maxCode) maxCode = current;
        }
        // الكود التالي تلقائي ومقفول في كل الفئات ما عدا الأصناف (يدخلها المستخدم)
        if (mounted &&
            _autoCodeCategory &&
            categoryAtStart == _selectedCategory) {
          setState(() {
            _codeController.text = (maxCode + 1).toString();
          });
        }
      } catch (e) {
        if (mounted) {
          setState(() {
            if (_autoCodeCategory) _codeController.text = "1";
          });
        }
      }
    });
  }

  // يبني واجهة العنصر ويعيد شجرة العناصر
  @override
  Widget build(BuildContext context) {
    bool canView = PermissionsService().canViewCoding;
    bool canAdd = _canAddSelectedCategory();
    // صلاحية تعديل الأسعار (رؤية كل سعر بتتحدد في حقله)
    final canEditPrices = PermissionsService().canEditItemPrices;
    bool canOpenAny = canView ||
        PermissionsService().canAddCodingItem ||
        PermissionsService().canAddStore ||
        PermissionsService().canAddBranch ||
        PermissionsService().canAddSafe ||
        PermissionsService().canAddSupplier ||
        PermissionsService().canAddCustomer ||
        PermissionsService().canAddPaymentMethod ||
        PermissionsService().canAddBank;

    if (!canOpenAny) {
      return Scaffold(
        appBar: AppBar(
          title: Text("شاشة التكويد",
              style: TextStyle(
                  fontFamily: 'Cairo', color: AppTheme.textMainFor(context))),
          backgroundColor: AppTheme.appBarBg,
          elevation: 0,
        ),
        extendBodyBehindAppBar: true,
        body: Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: AppTheme.dashGradientMain(context),
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
          child: Center(
            child: Text(
              "ليس لديك صلاحية للوصول إلى التكويد",
              style: TextStyle(
                  color: AppTheme.textSoftFor(context),
                  fontFamily: 'Cairo',
                  fontSize: 16),
            ),
          ),
        ),
      );
    }

    return PopScope(
      // السماح بالرجوع الطبيعي لتعمل إيماءة السحب من الحافة على iOS
      canPop: true,
      child: Scaffold(
        extendBodyBehindAppBar: true,
        appBar: AppBar(
          title: Text("شاشة التكويد",
              style: TextStyle(
                  fontFamily: 'Cairo', color: AppTheme.textMainFor(context))),
          backgroundColor: AppTheme.appBarBg,
          elevation: 0,
        ),
        body: Container(
          width: double.infinity,
          height: double.infinity,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: AppTheme.dashGradientMain(context),
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
          // تمتد الواجهة خلف شريط المتصفح السفلي، ويُضاف هامش سفلي في نهاية المحتوى ليبقى آخر عنصر ظاهرًا فوق الشريط.
          child: SafeArea(
            bottom: false,
            child: _isLoading
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CircularProgressIndicator(
                            color: AppTheme.textMainFor(context)),
                        if (_saveInFlight) ...[
                          const SizedBox(height: 12),
                          Text("جارٍ الحفظ…",
                              style: TextStyle(
                                  fontFamily: 'Cairo',
                                  fontSize: 13,
                                  color: AppTheme.textMainFor(context))),
                        ],
                      ],
                    ),
                  )
                : SingleChildScrollView(
                    padding: EdgeInsets.fromLTRB(15, 15, 15, 15 + MediaQuery.viewPaddingOf(context).bottom),
                    child: Column(
                      children: [
                        FormDraftBar(
                            draft: _draft, onResolved: () => setState(() {})),
                        GlassCard(
                          child: Column(
                            children: [
                              Align(
                                  alignment: Alignment.centerRight,
                                  child: Text("اختر القسم",
                                      style: TextStyle(
                                          color: AppTheme.warningFor(context),
                                          fontSize: 14,
                                          fontFamily: 'Cairo'))),
                              const SizedBox(height: 15),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                alignment: WrapAlignment.center,
                                children: [
                                  if (PermissionsService().canViewCoding ||
                                      PermissionsService().canAddSafe)
                                    _buildTinyCategory("safes", "الخزائن",
                                        Icons.account_balance_wallet),
                                  if (PermissionsService().canViewCoding ||
                                      PermissionsService().canAddCodingItem)
                                    _buildTinyCategory(
                                        "items", "الأصناف", Icons.inventory_2),
                                  if (PermissionsService().canViewCoding ||
                                      PermissionsService().canAddSupplier)
                                    _buildTinyCategory("suppliers", "الموردين",
                                        Icons.local_shipping),
                                  if (PermissionsService().canViewCoding ||
                                      PermissionsService().canAddCustomer)
                                    _buildTinyCategory(
                                        "customers", "العملاء", Icons.groups),
                                  if (PermissionsService().canViewCoding ||
                                      PermissionsService().canAddStore)
                                    _buildTinyCategory(
                                        "stores", "المخازن", Icons.store),
                                  if (PermissionsService().canViewCoding ||
                                      PermissionsService().canAddCodingItem)
                                    _buildTinyCategory(
                                        "types", "التصنيف", Icons.payments),
                                  if (PermissionsService().canViewCoding ||
                                      PermissionsService().canAddPaymentMethod)
                                    _buildTinyCategory("payment_methods",
                                        "طرق الدفع", Icons.credit_card),
                                  if (PermissionsService().canViewCoding ||
                                      PermissionsService().canAddBank)
                                    _buildTinyCategory("banks", "البنوك",
                                        Icons.account_balance),
                                  if (PermissionsService().canViewCoding ||
                                      PermissionsService().canAddBranch)
                                    _buildTinyCategory(
                                        "branches", "الفروع", Icons.storefront),
                                  // تبويبة تكويد التسعير: صفحة مستقلة
                                  if (PermissionsService().canShowPriceTypes)
                                    InkWell(
                                      onTap: () => Navigator.push(
                                        context,
                                        MaterialPageRoute(
                                            builder: (_) => PriceTypesPage(
                                                companyCode:
                                                    widget.companyCode)),
                                      ),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 10, vertical: 6),
                                        decoration: BoxDecoration(
                                          color: GlassStyle.fill05For(context),
                                          borderRadius:
                                              BorderRadius.circular(8),
                                          border: Border.all(
                                              color: GlassStyle.line10For(
                                                  context)),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(Icons.price_change_outlined,
                                                size: 14,
                                                color: AppTheme.accentFor(
                                                    context)),
                                            const SizedBox(width: 4),
                                            Text('التسعير',
                                                style: TextStyle(
                                                    color:
                                                        AppTheme.textMainFor(
                                                            context),
                                                    fontFamily: 'Cairo',
                                                    fontSize: 12)),
                                          ],
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 20),
                        if (canAdd)
                          GlassCard(
                            child: Column(
                              children: [
                                _buildField("الاسم / البيان", _nameController,
                                    Icons.edit),
                                const SizedBox(height: 10),
                                _buildField(
                                    "الكود", _codeController, Icons.qr_code,
                                    enabled: true,
                                    readOnly:
                                        _autoCodeCategory && !_isEditMode),
                                if (_selectedCategory == "stores") ...[
                                  const SizedBox(height: 10),
                                  DropdownButtonFormField<String>(
                                    dropdownColor: AppTheme.dropdownBackground(context),
                                    initialValue: _storeBranches.any((e) =>
                                            e['code'] == _selectedStoreBranch)
                                        ? _selectedStoreBranch
                                        : null,
                                    decoration: const InputDecoration(
                                        labelText: 'الفرع التابع له المخزن'),
                                    items: [
                                      const DropdownMenuItem(
                                          value: '',
                                          child: Text('كل الفروع (مخزن عام)')),
                                      ..._storeBranches.map((e) =>
                                          DropdownMenuItem(
                                              value: e['code'],
                                              child: Text(e['name'] ?? '')))
                                    ],
                                    onChanged: (value) => setState(
                                        () => _selectedStoreBranch = value),
                                  ),
                                ],
                                if (_selectedCategory == "types") ...[
                                  const SizedBox(height: 10),
                                  DropdownButtonFormField<String>(
                                    initialValue: _selectedType,
                                    dropdownColor:
                                        AppTheme.dropdownBackground(context),
                                    style: TextStyle(
                                        color: AppTheme.textMainFor(context),
                                        fontSize: 14,
                                        fontFamily: 'Cairo'),
                                    decoration: InputDecoration(
                                      labelText: "نوع التصنيف (وارد / صادر)",
                                      labelStyle: TextStyle(
                                          color: AppTheme.textSoftFor(context),
                                          fontSize: 12,
                                          fontFamily: 'Cairo'),
                                      prefixIcon: Icon(Icons.swap_horiz,
                                          color: AppTheme.warningFor(context),
                                          size: 18),
                                      filled: true,
                                      fillColor: GlassStyle.fill03For(context),
                                      border: OutlineInputBorder(
                                          borderRadius:
                                              BorderRadius.circular(10),
                                          borderSide: BorderSide.none),
                                      contentPadding:
                                          const EdgeInsets.symmetric(
                                              vertical: 8, horizontal: 12),
                                    ),
                                    items: const [
                                      DropdownMenuItem(
                                          value: "وارد",
                                          child: Text("وارد",
                                              style: TextStyle(
                                                  fontFamily: 'Cairo'))),
                                      DropdownMenuItem(
                                          value: "صادر",
                                          child: Text("صادر",
                                              style: TextStyle(
                                                  fontFamily: 'Cairo'))),
                                    ],
                                    onChanged: (val) {
                                      setState(() {
                                        _selectedType = val;
                                      });
                                    },
                                  ),
                                ],
                                if (_selectedCategory == "items") ...[
                                  const SizedBox(height: 10),
                                  _buildField("الباركود", _barcodeController,
                                      Icons.barcode_reader),
                                  const SizedBox(height: 10),
                                  _buildUnitField(),
                                  const SizedBox(height: 10),
                                  // حقول التكلفة (الجملة/الربح): تُخفى كلياً
                                  // لمن لا يملك حقها — الخادم لا يقبلها منه
                                  // أصلاً، وإظهار حقل يُتجاهَل إدخاله تضليل.
                                  if (PermissionsService()
                                      .visiblePricesFor('coding')
                                      .contains('wholesale_price')) ...[
                                    Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                      Expanded(
                                          child: _priceColumn(
                                              "سعر الجملة",
                                              _wholesalePriceController,
                                              Icons.money,
                                              readOnly: !canEditPrices,
                                              derived: false)),
                                      const SizedBox(width: 10),
                                      Expanded(
                                          child: _priceColumn(
                                              "سعر البيع",
                                              _sellingPriceController,
                                              Icons.sell,
                                              readOnly: !canEditPrices)),
                                    ]),
                                    if (_editingCostPending)
                                      Padding(
                                        padding: const EdgeInsets.only(top: 6),
                                        child: Text(
                                          "سعر الشراء غير محدد — حدده هنا ليُستخدم الصنف في الجرد والمشتريات",
                                          style: TextStyle(
                                            fontFamily: 'Cairo',
                                            fontSize: 12,
                                            color: AppTheme.warningFor(context),
                                          ),
                                        ),
                                      ),
                                  ] else
                                    _buildField("سعر البيع",
                                        _sellingPriceController, Icons.sell,
                                        readOnly: !canEditPrices),
                                  // أنواع التسعير الإضافية: صفّين في الصف
                                  // زي شكل نص الجملة/عرض خاص الحالي
                                  for (final pair
                                      in _priceTypeRows(_extraPriceTypes)) ...[
                                    const SizedBox(height: 10),
                                    Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        for (var i = 0;
                                            i < pair.length;
                                            i++) ...[
                                          if (i > 0) const SizedBox(width: 10),
                                          Expanded(
                                            child: _priceColumn(
                                                pair[i].name,
                                                _extraController(pair[i].key),
                                                Icons.local_offer,
                                                readOnly: !canEditPrices,
                                                clearField: pair[i].key),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ],
                                ],
                                const SizedBox(height: 20),
                                _buildActionButtons(),
                              ],
                            ),
                          ),
                        if (!canAdd)
                          Padding(
                            padding: EdgeInsets.all(20.0),
                            child: Text(
                              "ليس لديك صلاحية لإضافة أو تعديل التكويدات",
                              style: TextStyle(
                                  color: AppTheme.textSoftFor(context),
                                  fontFamily: 'Cairo',
                                  fontSize: 14),
                            ),
                          ),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  // يبني شريحة صغيرة لفئة الترميز
  Widget _buildTinyCategory(String cat, String title, IconData icon) {
    bool isSelected = _selectedCategory == cat;
    return InkWell(
      onTap: () {
        if (_selectedCategory == cat && _isEditMode) return;
        setState(() {
          _selectedCategory = cat;
          if (cat == 'stores' && _selectedStoreBranch == null)
            _selectedStoreBranch = _storeBranches.firstOrNull?['code'];
          _isEditMode = false;
          _clearControllers();
        });
        _loadNextCode();
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: isSelected
              ? AppTheme.warningFor(context)
              : GlassStyle.fill05For(context),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
              color: isSelected
                  ? AppTheme.warningFor(context)
                  : GlassStyle.line10For(context)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon,
                size: 14,
                color: isSelected
                    ? AppTheme.onAccentFor(context)
                    : AppTheme.textSoftFor(context)),
            const SizedBox(width: 4),
            Text(title,
                style: TextStyle(
                    color: isSelected
                        ? AppTheme.onAccentFor(context)
                        : AppTheme.textMainFor(context),
                    fontSize: 11,
                    fontFamily: 'Cairo')),
          ],
        ),
      ),
    );
  }

  // يبني قائمة وحدة القياس (قطعة / كيلو)
  Widget _buildUnitField() {
    return DropdownButtonFormField<String>(
      initialValue: _unitValue,
      dropdownColor: AppTheme.dropdownBackground(context),
      style: TextStyle(
        color: AppTheme.textMainFor(context),
        fontSize: 14,
        fontFamily: 'Cairo',
      ),
      decoration: InputDecoration(
        labelText: "الوحدة",
        labelStyle: TextStyle(color: AppTheme.textSoftFor(context), fontSize: 12),
        prefixIcon:
            Icon(Icons.straighten, color: AppTheme.warningFor(context), size: 18),
        filled: true,
        fillColor: GlassStyle.fill03For(context),
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: BorderSide.none),
        contentPadding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
      ),
      items: const [
        DropdownMenuItem(
            value: "قطعة",
            child: Text("قطعة", style: TextStyle(fontFamily: 'Cairo'))),
        DropdownMenuItem(
            value: "كيلو",
            child: Text("كيلو", style: TextStyle(fontFamily: 'Cairo'))),
      ],
      onChanged: (val) {
        setState(() {
          _unitValue = val ?? "قطعة";
        });
      },
    );
  }

  // يحوّل نص السعر إلى رقم أو null (الفارغ = غير محدد، لا صفر)
  double? _nullIfEmpty(String text) {
    final value = text.trim();
    if (value.isEmpty) return null;
    return double.tryParse(value);
  }

  /// قيم أسعار الأنواع من نفس المتحكمات اللي قدام المستخدم.
  Map<String, double> get _priceValues {
    final out = <String, double>{};
    for (final type in _extraPriceTypes) {
      final value = _nullIfEmpty(_extraController(type.key).text);
      if (value != null) out[type.key] = value;
    }
    return out;
  }

  // متحكم السعر حسب مفتاحه (لزرار المسح) — نفس مصدر العرض والحفظ
  TextEditingController? _controllerForPrice(String field) =>
      _extraController(field);

  // تقسيم أنواع التسعير الإضافية لصفوف من اتنين
  List<List<PriceTypeInfo>> _priceTypeRows(List<PriceTypeInfo> types) {
    final rows = <List<PriceTypeInfo>>[];
    for (var i = 0; i < types.length; i += 2) {
      rows.add(types.sublist(i, i + 2 > types.length ? types.length : i + 2));
    }
    return rows;
  }

  // متحكم سعر نوع إضافي (يُنشأ عند الحاجة)
  TextEditingController _extraController(String key) =>
      _extraPriceControllers.putIfAbsent(key, () => TextEditingController());

  // أنواع التسعير الإضافية اللي تظهر في التكويد: أنواع الشركة الفعّالة
  // × السعر المعروض لصفحة التكويد × مفتاح رؤية السعر في القسم.
  List<PriceTypeInfo> get _extraPriceTypes {
    final visible = PermissionsService().visiblePricesFor('coding');
    final display =
        PriceTypesService.instance.displayKeys(widget.companyCode, 'coding');
    // النوع الجديد مالهوش مفتاح رؤية خاص: يتبع مفتاح التكلفة في القسم
    // (نفس منطق «مين يشوف سعر الجملة»)، والأنواع القديمة بمفاتيحها.
    bool isVisible(PriceTypeInfo type) {
      if (visible.contains(type.key)) return true;
      final isLegacy =
          kDefaultPriceTypes.any((known) => known.key == type.key);
      if (isLegacy) return false;
      return visible.contains('wholesale_price');
    }

    return PriceTypesService.instance
        .types(widget.companyCode)
        .where((type) =>
            type.key != 'selling_price' &&
            type.key != 'wholesale_price' &&
            display.contains(type.key) &&
            isVisible(type))
        .toList();
  }

  // يبني حقل إدخال بعنوان وأيقونة
  Widget _buildField(String lbl, TextEditingController ctrl, IconData ico,
      {bool enabled = true, bool readOnly = false, Widget? suffix}) {
    return TextField(
      controller: ctrl,
      enabled: enabled,
      readOnly: readOnly,
      style: TextStyle(color: AppTheme.textMainFor(context), fontSize: 14),
      decoration: InputDecoration(
        labelText: lbl,
        labelStyle:
            TextStyle(color: AppTheme.textSoftFor(context), fontSize: 12),
        prefixIcon: Icon(ico, color: AppTheme.warningFor(context), size: 18),
        filled: true,
        fillColor: GlassStyle.fill03For(context),
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: BorderSide.none),
        contentPadding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
        suffixIcon: suffix,
      ),
    );
  }

  // نص الفرق والنسبة لسعر مقابل سعر الجملة (الأساس)، محسوب لحظيًا
  // من الحقول نفسها — مش معتمد على إن حد عدّل الحقل ده تحديدًا.
  Widget _derivedText(TextEditingController ctrl) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        ctrl,
        _wholesalePriceController,
        _sellingPriceController,
        ..._extraPriceControllers.values,
      ]),
      builder: (context, _) {
        final base = double.tryParse(_wholesalePriceController.text.trim());
        final value = double.tryParse(ctrl.text.trim());
        String text;
        if (base == null || value == null) {
          text = 'الفرق: — · النسبة: —';
        } else {
          final diff = value - base;
          final pct = value == 0 ? null : diff / value * 100.0;
          text = 'الفرق: ${diff.toStringAsFixed(2)} · '
              'النسبة: ${pct == null ? '—' : '${pct.toStringAsFixed(2)}%'}';
        }
        return Padding(
          padding: const EdgeInsetsDirectional.only(top: 2, start: 4),
          child: Text(
            text,
            style: TextStyle(
              fontFamily: 'Cairo',
              fontSize: 11,
              color: AppTheme.textSoftFor(context),
            ),
          ),
        );
      },
    );
  }

  // زرار مسح صريح لسعر: NULL لوحده معناه "مش مرسل" مش "امسح"
  Widget? _clearPriceButton(
      String field, TextEditingController ctrl) {
    if (!PermissionsService().canEditItemPrices) return null;
    return IconButton(
      tooltip: 'مسح السعر',
      icon: const Icon(Icons.backspace_outlined, size: 16),
      onPressed: () => setState(() {
        ctrl.clear();
        _clearedPrices.add(field);
      }),
    );
  }

  // حقل سعر + الفرق والنسبة تحته (سعر الجملة هو الأساس: بلا مشتقات)
  Widget _priceColumn(
    String label,
    TextEditingController ctrl,
    IconData icon, {
    required bool readOnly,
    String? clearField,
    bool derived = true,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildField(
          label,
          ctrl,
          icon,
          readOnly: readOnly,
          suffix: clearField == null
              ? null
              : _clearPriceButton(clearField, ctrl),
        ),
        if (derived) _derivedText(ctrl),
      ],
    );
  }

  // يبني أزرار الإجراءات
  Widget _buildActionButtons() {
    bool canAdd = PermissionsService().canAddCodingItem;
    bool canView = PermissionsService().canViewCoding;

    return Row(
      children: [
        if (canAdd)
          Expanded(
            child: ElevatedButton.icon(
              onPressed: _handleSave,
              icon: Icon(_isEditMode ? Icons.update : Icons.save, size: 18),
              label: Text(_isEditMode ? "تحديث" : "حفظ",
                  style: const TextStyle(fontFamily: 'Cairo')),
              style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.warningFor(context),
                  foregroundColor: AppTheme.onAccentFor(context)),
            ),
          ),
        if (canView)
          Expanded(
            child: ElevatedButton.icon(
              onPressed: _showItemsModal,
              icon: const Icon(Icons.visibility, size: 18),
              label:
                  const Text("معاينة", style: TextStyle(fontFamily: 'Cairo')),
              style: ElevatedButton.styleFrom(
                  backgroundColor: GlassStyle.fill10For(context),
                  foregroundColor: Theme.of(context).colorScheme.onPrimary),
            ),
          ),
        IconButton(
          onPressed: () {
            _clearControllers();
            _loadNextCode();
          },
          icon: Icon(Icons.refresh, color: AppTheme.textMutedFor(context)),
        ),
      ],
    );
  }

  // يتحقق من البيانات ويحفظها
  void _handleSave() async {
    return CachePartitions.run(() async {
      if (!_canAddSelectedCategory()) {
        _showSnackBar(
            "ليس لديك صلاحية للحفظ", AppTheme.warningOrangeFor(context));
        return;
      }

      if (_nameController.text.isEmpty) {
        _showSnackBar("الاسم مطلوب", AppTheme.warningOrangeFor(context));
        return;
      }
      if (_codeController.text.isEmpty) {
        _showSnackBar("الكود مطلوب", AppTheme.warningOrangeFor(context));
        return;
      }
      if (_selectedCategory == "types" && _selectedType == null) {
        _showSnackBar("يرجى اختيار نوع التصنيف (وارد/صادر)",
            AppTheme.warningOrangeFor(context));
        return;
      }
      if (_selectedCategory == "stores" && _selectedStoreBranch == null) {
        _showSnackBar("يرجى اختيار الفرع التابع له المخزن",
            AppTheme.warningOrangeFor(context));
        return;
      }

      setState(() { _isLoading = true; _saveInFlight = true; });
      try {
        // ✅ حفظ تكويد عادي
        // صنف "غير محدد": الصفر الصريح يتطلب تأكيداً واعياً،
        // والحقل الفارغ حفظٌ عادي يُبقي الصنف بلا سعر.
        bool confirmZero = false;
        final wholesaleText = _wholesalePriceController.text.trim();
        if (_selectedCategory == 'items' &&
            _editingCostPending &&
            PermissionsService().canViewCostPrices &&
            wholesaleText.isNotEmpty &&
            (double.tryParse(wholesaleText) ?? 0.0) == 0.0) {
          final confirmed = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text("تأكيد سعر صفري",
                  style: TextStyle(fontFamily: 'Cairo')),
              content: const Text(
                "هل سعر شراء هذا الصنف صفر عن قصد؟",
                style: TextStyle(fontFamily: 'Cairo'),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text("إلغاء",
                      style: TextStyle(fontFamily: 'Cairo')),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text("تأكيد الصفر",
                      style: TextStyle(fontFamily: 'Cairo')),
                ),
              ],
            ),
          );
          if (confirmed != true) {
            setState(() { _isLoading = false; _saveInFlight = false; });
            return;
          }
          confirmZero = true;
        }

        final newCodingItem = CodingModel(
          code: _codeController.text,
          name: _nameController.text,
          branchCode: _selectedCategory == 'stores' &&
                  (_selectedStoreBranch ?? '').isNotEmpty
              ? _selectedStoreBranch
              : null,
          type: _selectedType ?? "وارد",
          barcode: _barcodeController.text,
          wholesalePrice: double.tryParse(wholesaleText) ?? 0.0,
          sellingPrice: double.tryParse(_sellingPriceController.text) ?? 0.0,
          unit: _unitValue,
          halfWholesalePrice: _priceValues['half_wholesale_price'],
          offerPrice: _priceValues['offer_price'],
          prices: _priceValues,
          clearPriceFields: [
            for (final field in _clearedPrices)
              if (_controllerForPrice(field)?.text.trim().isEmpty ?? false)
                field,
          ],
          confirmZeroCost: confirmZero,
        );

        final result = await _codingService.saveCode(
          companyCode: widget.companyCode,
          category: _selectedCategory,
          model: newCodingItem,
          provisionalCode: _autoCodeCategory && !_isEditMode,
        );

        if (result['success'] == true) {
          _showSnackBar(
            _isEditMode ? "تم التحديث بنجاح" : "تم الحفظ بنجاح",
            AppTheme.successStrongFor(context),
          );
          _clearControllers();
          _loadNextCode();
        } else {
          _showSnackBar(
            "فشل عملية الحفظ: ${result['error']}",
            AppTheme.dangerStrongFor(context),
          );
        }
      } catch (e) {
        _showSnackBar("خطأ: $e", AppTheme.dangerStrongFor(context));
      } finally {
        setState(() { _isLoading = false; _saveInFlight = false; });
      }
    });
  }

  // يعرض نافذة الأصناف المحفوظة
  void _showItemsModal() async {
    return CachePartitions.run(() async {
      if (!PermissionsService().canViewCoding) {
        _showSnackBar(
            "ليس لديك صلاحية للمعاينة", AppTheme.warningOrangeFor(context));
        return;
      }

      setState(() => _isLoading = true);
      try {
        // ✅ معاينة التكويد
        List<CodingModel> items = await _codingService.getCodingList(
          companyCode: widget.companyCode,
          category: _selectedCategory,
        );
        setState(() { _isLoading = false; _saveInFlight = false; });
        if (!mounted) return;

        showModalBottomSheet(
          context: context,
          isScrollControlled: true,
          backgroundColor: AppTheme.sheetBgTransparent,
          builder: (ctx) => _buildModal(items),
        );
      } catch (e) {
        setState(() { _isLoading = false; _saveInFlight = false; });
        _showSnackBar(
            "حدث خطأ أثناء المعاينة", AppTheme.dangerStrongFor(context));
      }
    });
  }

  // يبني محتوى نافذة الأصناف
  Widget _buildModal(List<CodingModel> initialItems) {
    return StatefulBuilder(
      builder: (BuildContext context, StateSetter setModalState) {
        bool canAdd = PermissionsService().canAddCodingItem;

        return Container(
          height: MediaQuery.of(context).size.height * 0.7,
          decoration: BoxDecoration(
            color: AppTheme.modalPanelFor(context),
            borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
          ),
          child: initialItems.isEmpty
              ? Center(
                  child: Text(
                    "القسم فارغ حالياً",
                    style: TextStyle(
                      color: AppTheme.textSoftFor(context),
                      fontFamily: 'Cairo',
                    ),
                  ),
                )
              : ListView.builder(
                  itemCount: initialItems.length,
                  itemBuilder: (c, i) => Material(
                    color: Colors.transparent,
                    child: ListTile(
                      title: Text(
                        initialItems[i].name,
                        style: TextStyle(
                          color: AppTheme.textMainFor(context),
                          fontFamily: 'Cairo',
                          fontSize: 14,
                        ),
                      ),
                      subtitle: Row(
                        children: [
                          Text(
                            "كود: ${initialItems[i].code}",
                            style: TextStyle(
                              color: AppTheme.textMutedFor(context),
                              fontFamily: 'Cairo',
                              fontSize: 12,
                            ),
                          ),
                          if (_selectedCategory == "items") ...[
                            const SizedBox(width: 15),
                            Text(
                              "الوحدة: ${initialItems[i].unit}",
                              style: TextStyle(
                                color: AppTheme.textMutedFor(context),
                                fontFamily: 'Cairo',
                                fontSize: 12,
                              ),
                            ),
                          ],
                          if (_selectedCategory == "types") ...[
                            const SizedBox(width: 15),
                            Text(
                              "النوع: ${initialItems[i].type}",
                              style: TextStyle(
                                color: initialItems[i].type == "وارد"
                                    ? AppTheme.successFor(context)
                                    : AppTheme.dangerFor(context),
                                fontFamily: 'Cairo',
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ],
                      ),
                      trailing: canAdd
                          ? IconButton(
                              icon: Icon(
                                Icons.delete,
                                color: AppTheme.dangerStrongFor(context),
                              ),
                              onPressed: () async {
                                return CachePartitions.run(() async {
                                  setState(() => _isLoading = true);
                                  bool isDeleted =
                                      await _codingService.deleteCode(
                                    companyCode: widget.companyCode,
                                    category: _selectedCategory,
                                    code: initialItems[i].code,
                                  );
                                  setState(() { _isLoading = false; _saveInFlight = false; });
                                  if (isDeleted) {
                                    _showSnackBar(
                                      "تم الحذف بنجاح",
                                      AppTheme.successStrongFor(context),
                                    );
                                    setModalState(() {
                                      initialItems.removeAt(i);
                                    });
                                    _loadNextCode();
                                  } else {
                                    _showSnackBar(
                                      "فشل الحذف، تحقق من الاتصال",
                                      AppTheme.dangerStrongFor(context),
                                    );
                                  }
                                });
                              },
                            )
                          : null,
                      onTap: () {
                        if (!canAdd) return;
                        Navigator.pop(context);
                        setState(() {
                          _isEditMode = true;
                          _nameController.text = initialItems[i].name;
                          _codeController.text = initialItems[i].code;
                          if (_selectedCategory == "types") {
                            _selectedType = initialItems[i].type;
                          }
                          if (_selectedCategory == "stores") {
                            _selectedStoreBranch =
                                initialItems[i].branchCode ?? '';
                          }
                          if (_selectedCategory == "items") {
                            _barcodeController.text = initialItems[i].barcode;
                            _editingCostPending = initialItems[i].costPending;
                            // صنف "غير محدد": حقل التكلفة فارغ لا صفراً،
                            // حتى لا تُقرأ إعادة الإرسال كتأكيد صفر
                            _wholesalePriceController.text =
                                initialItems[i].costPending
                                    ? ''
                                    : initialItems[i].wholesalePrice.toString();
                            _sellingPriceController.text =
                                initialItems[i].sellingPrice.toString();
                            // «وزن» قيمة قديمة في الكاش: تُعرض «كيلو»
                            final _rawUnit = initialItems[i].unit;
                            _unitValue = _rawUnit.isEmpty
                                ? "قطعة"
                                : (_rawUnit == "وزن" ? "كيلو" : _rawUnit);
                            // القيمة من prices، ولو مش موجودة نقرأ العمود
                            // القديم (نص الجملة/عرض خاص) — نفس المصدر
                            final _savedPrices = mergedItemPrices(
                              prices: initialItems[i].prices,
                              halfWholesale:
                                  initialItems[i].halfWholesalePrice,
                              offer: initialItems[i].offerPrice,
                            );
                            for (final entry in _savedPrices.entries) {
                              _extraController(entry.key).text =
                                  entry.value.toString();
                            }
                          }
                        });
                      },
                    ),
                  ),
                ),
        );
      },
    );
  }

  // يمسح حقول الإدخال
  void _clearControllers() {
    // الصفحة اتفرغت بقصد: المسودة القديمة تُمسح
    _draft.clear();
    _nameController.clear();
    _codeController.clear();
    _barcodeController.clear();
    _wholesalePriceController.clear();
    _sellingPriceController.clear();
    for (final controller in _extraPriceControllers.values) {
      controller.clear();
    }
    _clearedPrices.clear();
    // وحدة الصنف الجديد: إعداد الشركة من الكاش ← افتراضي الصفحة ← «قطعة»
    _unitValue = CodeDefaultsService.instance.defaultUnit(widget.companyCode);
    _selectedType = null;
    _editingCostPending = false;
    if (_selectedCategory == 'stores')
      _selectedStoreBranch = _storeBranches.firstOrNull?['code'];
    _isEditMode = false;
  }

  // يحدد هل يحق للمستخدم إضافة الفئة المحددة
  bool _canAddSelectedCategory() {
    final permissions = PermissionsService();
    if (_selectedCategory == 'stores') return permissions.canAddStore;
    if (_selectedCategory == 'branches') return permissions.canAddBranch;
    if (_selectedCategory == 'safes') return permissions.canAddSafe;
    if (_selectedCategory == 'suppliers') return permissions.canAddSupplier;
    if (_selectedCategory == 'customers') return permissions.canAddCustomer;
    if (_selectedCategory == 'payment_methods')
      return permissions.canAddPaymentMethod;
    if (_selectedCategory == 'banks') return permissions.canAddBank;
    return permissions.canAddCodingItem;
  }

  // يعرض رسالة سريعة بالنص واللون المحددين
  void _showSnackBar(String m, Color c) =>
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(m, textAlign: TextAlign.center), backgroundColor: c),
      );

  // يحرّر الموارد المستخدمة عند إغلاق الشاشة
  @override
  void dispose() {
    _watchDebounce?.cancel();
    _codingSub?.cancel();
    _draft.flushNow();
    _draft.dispose();
    _nameController.dispose();
    _codeController.dispose();
    _barcodeController.dispose();
    _wholesalePriceController.dispose();
    _sellingPriceController.dispose();
    for (final controller in _extraPriceControllers.values) {
      controller.dispose();
    }

    super.dispose();
  }
}
