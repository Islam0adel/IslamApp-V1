// frontend/lib/views/dashboard/code_defaults_page.dart
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/theme.dart';
import '../../services/code_defaults_service.dart';
import '../../services/page_defaults_service.dart';
import '../../services/permissions_service.dart';
import '../widgets/glass_card.dart';

// صفحة مستقلة لإعدادات الكود الافتراضي (تخص الشركة كلها)
class CodeDefaultsPage extends StatefulWidget {
  const CodeDefaultsPage({super.key, required this.companyCode});
  final String companyCode;

  @override
  State<CodeDefaultsPage> createState() => _CodeDefaultsPageState();
}

class _CodeDefaultsPageState extends State<CodeDefaultsPage> {
  bool _loading = true;
  bool _saving = false;
  CodeDefaults _code = const CodeDefaults();
  // الوحدة الافتراضية للأصناف الجديدة: قطعة / كيلو
  String _unit = 'قطعة';

  late final TextEditingController _prefix =
      TextEditingController(text: _code.prefix);
  late final TextEditingController _itemDigits =
      TextEditingController(text: '${_code.itemDigits}');
  late final TextEditingController _weightDigits =
      TextEditingController(text: '${_code.weightDigits}');
  late final TextEditingController _reserved =
      TextEditingController(text: '${_code.reservedDigits}');
  late final TextEditingController _decimals =
      TextEditingController(text: '${_code.decimals}');

  bool get _canEdit => PermissionsService().canEditCodeDefaults;

  @override
  void initState() {
    super.initState();
    // الجدول بيتحدث وانت بتكتب: كل خانة بتعيد بناء الشاشة
    for (final controller in _controllers) {
      controller.addListener(_onFieldChanged);
    }
    _load();
  }

  List<TextEditingController> get _controllers =>
      [_prefix, _itemDigits, _weightDigits, _reserved, _decimals];

  void _onFieldChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    for (final controller in _controllers) {
      controller.removeListener(_onFieldChanged);
    }
    _prefix.dispose();
    _itemDigits.dispose();
    _weightDigits.dispose();
    _reserved.dispose();
    _decimals.dispose();
    super.dispose();
  }

  // يحمّل القيم: الكاش أولًا ثم تحديث في الخلفية من السيرفر (شركة كاملة)
  Future<void> _load() async {
    await PageDefaultsService().ensureLoaded(widget.companyCode);
    final saved = CodeDefaultsService.instance.value(widget.companyCode);
    if (!mounted) return;
    setState(() {
      _code = saved;
      _prefix.text = saved.prefix;
      _itemDigits.text = '${saved.itemDigits}';
      _weightDigits.text = '${saved.weightDigits}';
      _reserved.text = '${saved.reservedDigits}';
      _decimals.text = '${saved.decimals}';
      _unit = saved.unitOrDefault;
      _loading = false;
    });
  }

  int _read(TextEditingController controller, int fallback) =>
      int.tryParse(controller.text.trim()) ?? fallback;

  // حدود الحقول: نفس حدود الخادم بالظبط (routes/settings.py)
  static const int _digitMin = 1;
  static const int _digitMax = 8;
  static const int _decimalsMin = 0;
  static const int _decimalsMax = 6;
  static const int _prefixMax = 20;

  // نص الخطأ تحت الخانة لو القيمة خارج المدى
  String? _rangeError(TextEditingController controller, int min, int max) {
    final text = controller.text.trim();
    if (text.isEmpty) return 'مطلوب';
    final value = int.tryParse(text);
    if (value == null) return 'أرقام بس';
    if (value < min || value > max) return 'من $min إلى $max';
    return null;
  }

  String? _prefixError() {
    final text = _prefix.text.trim();
    if (text.isEmpty) return 'مطلوب';
    if (!RegExp(r'^\d+$').hasMatch(text)) return 'أرقام بس';
    if (text.length > _prefixMax) return 'حتى $_prefixMax رقم';
    return null;
  }

  // هل كل الحقول داخل المدى؟
  bool get _valid =>
      _prefixError() == null &&
      _rangeError(_itemDigits, _digitMin, _digitMax) == null &&
      _rangeError(_weightDigits, _digitMin, _digitMax) == null &&
      _rangeError(_reserved, _digitMin, _digitMax) == null &&
      _rangeError(_decimals, _decimalsMin, _decimalsMax) == null;

  // يبني الإعدادات من الحقول الحالية
  CodeDefaults _fromFields() => CodeDefaults.fromMap({
        'prefix': _prefix.text.trim(),
        'itemDigits': _read(_itemDigits, 5),
        'weightDigits': _read(_weightDigits, 5),
        'reservedDigits': _read(_reserved, 1),
        'decimals': _read(_decimals, 3),
        'unit': _unit,
      });

  // يحفظ القيم مع الوحدة الافتراضية للشركة
  Future<void> _save() async {
    if (!_canEdit) return;
    setState(() {}); // نظهر رسائل المدى تحت الخانات
    if (!_valid) {
      _message('راجع الحقول الخارجة عن المدى قبل الحفظ');
      return;
    }
    setState(() => _saving = true);
    final error = await CodeDefaultsService.instance
        .save(widget.companyCode, _fromFields());
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (error == null) _code = _fromFields();
    });
    _message(error ?? 'تم حفظ الكود الافتراضي لكل الأجهزة');
  }

  void _message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(text)));
  }

  Widget _field(String label, TextEditingController controller,
          {int min = _digitMin,
          int max = _digitMax,
          int maxLength = 2,
          String? Function()? errorOf}) =>
      TextField(
        cursorWidth: 3,
        controller: controller,
        enabled: _canEdit,
        keyboardType: TextInputType.number,
        inputFormatters: [
          FilteringTextInputFormatter.digitsOnly,
          LengthLimitingTextInputFormatter(maxLength),
        ],
        style: TextStyle(color: AppTheme.textMainFor(context), fontSize: 16),
        decoration: InputDecoration(
          labelText: label,
          errorText: _canEdit
              ? (errorOf ?? () => _rangeError(controller, min, max))()
              : null,
          labelStyle:
              TextStyle(color: AppTheme.textSoftFor(context), fontSize: 12),
          filled: true,
          fillColor: GlassStyle.fill03For(context),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: BorderSide.none,
          ),
          contentPadding:
              const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
        ),
      );

  // خانة الوحدة الافتراضية بنفس شكل باقي الخانات (قطعة / كيلو)
  Widget _unitField() => DropdownButtonFormField<String>(
        initialValue: _unit,
        dropdownColor: AppTheme.dropdownBackground(context),
        style: TextStyle(
          color: AppTheme.textMainFor(context),
          fontSize: 14,
          fontFamily: 'Cairo',
        ),
        decoration: InputDecoration(
          labelText: 'الوحدة الافتراضية',
          labelStyle:
              TextStyle(color: AppTheme.textSoftFor(context), fontSize: 12),
          filled: true,
          fillColor: GlassStyle.fill03For(context),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: BorderSide.none,
          ),
          contentPadding:
              const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
        ),
        items: const [
          DropdownMenuItem(
              value: 'قطعة',
              child: Text('قطعة', style: TextStyle(fontFamily: 'Cairo'))),
          DropdownMenuItem(
              value: 'كيلو',
              child: Text('كيلو', style: TextStyle(fontFamily: 'Cairo'))),
        ],
        onChanged: _canEdit
            ? (value) => setState(() => _unit = value ?? 'قطعة')
            : null,
      );

  @override
  Widget build(BuildContext context) {
    if (!PermissionsService().canShowCodeDefaults) {
      return Scaffold(
        appBar: AppBar(title: const Text('الكود الافتراضى')),
        body: const Center(child: Text('غير متاح لصلاحيتك')),
      );
    }
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: AppTheme.appBarBgGlass,
        elevation: 0,
        centerTitle: true,
        iconTheme: IconThemeData(color: AppTheme.textMainFor(context)),
        title: Text('الكود الافتراضى',
            style: TextStyle(
                color: AppTheme.textMainFor(context),
                fontFamily: 'Cairo',
                fontWeight: FontWeight.bold)),
        actions: [
          if (_canEdit)
            TextButton(
              onPressed: _saving ? null : _save,
              child: Text(_saving ? 'جارٍ الحفظ…' : 'حفظ',
                  style: TextStyle(color: AppTheme.accentFor(context))),
            ),
        ],
      ),
      body: Stack(children: [
        Positioned.fill(
          child: Container(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: AppTheme.settingsGradient(context),
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
            ),
          ),
        ),
        SafeArea(
            child: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
              children: [
                Text(
                  'إعدادات الشركة كلها: الكود الداخلي الملصق — كود الصنف في '
                  'التكويد، والوزن يقرأ وقت الإدخال.',
                  style: TextStyle(
                    color: AppTheme.textHintFor(context),
                    fontSize: 12,
                    fontFamily: 'Cairo',
                  ),
                ),
                const SizedBox(height: 14),
                GlassCard(
                  padding: const EdgeInsets.all(14),
                  child: Column(children: [
                    _field('بادئة الشركة', _prefix,
                        maxLength: _prefixMax, errorOf: _prefixError),
                    const SizedBox(height: 10),
                    _field('عدد أرقام الصنف', _itemDigits),
                    const SizedBox(height: 10),
                    _field('عدد أرقام الوزن', _weightDigits),
                    const SizedBox(height: 10),
                    _field('أرقام محجوزة في آخر الملصق', _reserved),
                    const SizedBox(height: 10),
                    _field('عدد الخانات العشرية للوزن', _decimals,
                        min: _decimalsMin, max: _decimalsMax),
                    const SizedBox(height: 10),
                    _unitField(),
                  ]),
                ),
                const SizedBox(height: 18),
                GlassCard(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text('الجدول',
                          style: TextStyle(
                              color: AppTheme.textMainFor(context),
                              fontWeight: FontWeight.bold,
                              fontFamily: 'Cairo')),
                      const SizedBox(height: 8),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: DataTable(
                          columns: const [
                            DataColumn(label: Text('الإعداد')),
                            DataColumn(label: Text('القيمة')),
                          ],
                          rows: [
                            for (final row in _rows()) _dataRow(row.$1, row.$2),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            )),
      ]),
    );
  }

  DataRow _dataRow(String label, String value) => DataRow(cells: [
        DataCell(Text(label, style: const TextStyle(fontFamily: 'Cairo'))),
        DataCell(Text(value, style: const TextStyle(fontFamily: 'Cairo'))),
      ]);

  // صفوف الجدول: الحقول الخمسة + القيم المحسوبة
  List<(String, String)> _rows() {
    final code = _canEdit ? _fromFields() : _code;
    return [
      ('بادئة الشركة', code.prefix),
      ('عدد أرقام الصنف', '${code.itemDigits}'),
      ('عدد أرقام الوزن', '${code.weightDigits}'),
      ('أرقام محجوزة في آخر الملصق', '${code.reservedDigits}'),
      ('عدد الخانات العشرية للوزن', '${code.decimals}'),
      ('الوحدة الافتراضية', _canEdit ? _unit : code.unitOrDefault),
      ('طول كود الصنف', '${code.itemCodeLength}'),
      ('طول الملصق الكامل', '${code.labelLength}'),
      ('أقصى وزن بالكيلو', code.maxWeight.toStringAsFixed(code.decimals)),
      ('كود صنف نموذجي', code.sampleItemCode),
      ('ملصق نموذجي', code.sampleLabel),
    ];
  }
}
