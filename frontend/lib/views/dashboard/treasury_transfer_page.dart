// frontend/lib/views/dashboard/treasury_transfer_page.dart
import '../widgets/page_refresh_button.dart';
import '../../services/cache_partitions.dart';
import '../../services/page_defaults_service.dart';
import '../widgets/glass_dropdown.dart';
import 'package:flutter/material.dart';
import '../../core/theme.dart';
import 'package:intl/intl.dart';
import '../../views/widgets/glass_card.dart';
import '../../services/treasury_transfer_service.dart';
import '../../services/permissions_service.dart';
import '../../services/form_draft_store.dart';
import 'treasury_transfers_page.dart';
// import '../../models/coding_model.dart';

// صيغة التاريخ المخزنة في حركة التحويل (yyyy-MM-dd)
String transferDateValue(DateTime date) =>
    DateFormat('yyyy-MM-dd').format(date);

// صفحة تحويل بين الخزائن
class TreasuryTransferPage extends StatefulWidget {
  final String companyCode;
  final String? userName;
  final String? selectedBranchCode;
  final Map<String, dynamic>? editItem;

  const TreasuryTransferPage({
    super.key,
    required this.companyCode,
    this.userName,
    this.selectedBranchCode,
    this.editItem,
  });

  // ينشئ كائن الحالة المرتبط بهذا العنصر
  @override
  State<TreasuryTransferPage> createState() => _TreasuryTransferPageState();
}

// حالة الويدجت TreasuryTransferPage: تدير بيانات الشاشة وتفاعلاتها
class _TreasuryTransferPageState extends State<TreasuryTransferPage> {
  final TreasuryTransferService _transferService = TreasuryTransferService();

  // رقم الإذن المعروض فوق (عرض فقط، السيرفر يخصص الرقم الفعلي)
  int? _serialMemo;
  String? _serialLabel() {
    if (widget.editItem != null) return 'إذن رقم: ${widget.editItem!['serial']}';
    final branch = widget.selectedBranchCode;
    if (branch == null || {'', 'all', 'الكل', 'كل الفروع'}.contains(branch)) {
      return null;
    }
    _serialMemo ??=
        _transferService.nextSerialPreview(widget.companyCode, branch);
    return 'إذن رقم: $_serialMemo';
  }
  late String _recordId;
  Map<String, dynamic>? _submittedPayload;

  // مسودة الكتابة المحلية لهذه الصفحة
  late final FormDraft _draft = FormDraft(
    pageId: DraftPages.treasuryTransfer,
    recordId: widget.editItem?['id']?.toString(),
    snapshot: _draftSnapshot,
    restore: _draftRestore,
  );
  final TextEditingController _amountController = TextEditingController();
  final TextEditingController _statementController = TextEditingController();

  List<String> _treasuriesList = ["الرئيسية"];
  String _fromTreasury = "الرئيسية";
  String _toTreasury = "الرئيسية";
  bool _isLoading = false;
  // الخزينتان الافتراضيتان بعد تطبيق الافتراضيات المحفوظة
  String? _defaultFrom;
  String? _defaultTo;
  // تاريخ الحركة (كالندر) — افتراضيًا تاريخ اليوم
  DateTime _transferDate = DateTime.now();

  // يهيّئ حالة الشاشة عند إنشائها
  @override
  void initState() {
    super.initState();
    _recordId = widget.editItem?['id']?.toString() ?? _transferService.newId();
    _loadTreasuriesLocally();
    final edit = widget.editItem;
    if (edit != null) {
      _fromTreasury = edit['from_treasury'].toString();
      _toTreasury = edit['to_treasury'].toString();
      _treasuriesList =
          {..._treasuriesList, _fromTreasury, _toTreasury}.toList();
      _amountController.text = edit['amount'].toString();
      _statementController.text = edit['statement']?.toString() ?? '';
      // في التعديل يبقى تاريخ الحركة الأصلية كما هو (قابل للتعديل)
      final editDate = DateTime.tryParse(edit['date']?.toString() ?? '');
      if (editDate != null) _transferDate = editDate;
    }
    _applyPageDefaults();
    _draft.bind([_amountController, _statementController]);
    _draft.load().then((_) {
      if (mounted) setState(() {});
    });
  }

  // يطبّق افتراضيات تحويل الخزائن المحفوظة على الاختيارين
  Future<void> _applyPageDefaults() async {
    if (widget.editItem != null) return;
    final company = widget.companyCode;
    await PageDefaultsService().ensureLoaded(company);
    if (!mounted || _treasuriesList.isEmpty) return;
    final defaults = PageDefaultsService();
    final options = [
      for (final name in _treasuriesList) {'name': name},
    ];
    final from = defaults.pick(
        company, 'treasury_transfer', 'from_safe', options, 'name');
    final to = defaults.pick(
        company, 'treasury_transfer', 'to_safe', options, 'name');
    if (from == null && to == null) return;
    final originalFirst = _treasuriesList.first;
    final originalSecond =
        _treasuriesList.length > 1 ? _treasuriesList[1] : originalFirst;
    setState(() {
      if (from != null && _fromTreasury == originalFirst) _fromTreasury = from;
      if (to != null && _toTreasury == originalSecond && to != _fromTreasury) {
        _toTreasury = to;
      }
      _defaultFrom = _fromTreasury;
      _defaultTo = _toTreasury;
    });
  }

  // يلتقط ما كُتب في الصفحة للمسودة
  Map<String, dynamic> _draftSnapshot() {
    final amount = _amountController.text.trim();
    final statement = _statementController.text.trim();
    final defaults = _treasuriesList;
    final first = defaults.isNotEmpty ? defaults.first : '';
    final second = defaults.length > 1 ? defaults[1] : first;
    final untouched = _fromTreasury == (_defaultFrom ?? first) &&
        _toTreasury == (_defaultTo ?? second);
    final dateValue = transferDateValue(_transferDate);
    final dateUntouched = dateValue == transferDateValue(DateTime.now());
    if (amount.isEmpty && statement.isEmpty && untouched && dateUntouched)
      return const {};
    return {
      'amount': amount,
      'statement': statement,
      'from': _fromTreasury,
      'to': _toTreasury,
      'date': dateValue,
    };
  }

  // يعيد ما كُتب من المسودة إلى الحقول
  Future<void> _draftRestore(Map<String, dynamic> data) async {
    if (!mounted) return;
    setState(() {
      final from = data['from']?.toString();
      final to = data['to']?.toString();
      if (from != null && from.isNotEmpty) {
        if (!_treasuriesList.contains(from)) {
          _treasuriesList = [..._treasuriesList, from];
        }
        _fromTreasury = from;
      }
      if (to != null && to.isNotEmpty) {
        if (!_treasuriesList.contains(to)) {
          _treasuriesList = [..._treasuriesList, to];
        }
        _toTreasury = to;
      }
      _amountController.text = data['amount']?.toString() ?? '';
      _statementController.text = data['statement']?.toString() ?? '';
      final draftDate = DateTime.tryParse(data['date']?.toString() ?? '');
      if (draftDate != null) _transferDate = draftDate;
    });
  }

  // يحرّر الموارد المستخدمة عند إغلاق الشاشة
  @override
  void dispose() {
    _draft.flushNow();
    _draft.dispose();
    _amountController.dispose();
    _statementController.dispose();
    super.dispose();
  }

  // 🌟 قراءة الخزائن من الـ Hive محلياً بمرونة عالية تناسب أي هيكل بيانات
  // 🌟 قراءة الخزائن من الـ Hive محلياً بنفس الطريقة المطابقة لصفحة اليومية
  // يحمّل الخزائن محليًا
  void _loadTreasuriesLocally() {
    try {
      final box = CachePartitions.box('coding_box');
      List<String> activeTreasuries = [];

      // 1. استخدام المفتاح الدقيق الذي تستخدمه صفحة اليومية لجلب الخزائن
      String safesKey = "${widget.companyCode}_safes";

      if (box.containsKey(safesKey)) {
        var localSafes = box.get(safesKey);

        if (localSafes is List) {
          for (var safe in localSafes) {
            // استخراج اسم الخزينة من الماب
            if (safe is Map &&
                safe.containsKey('name') &&
                safe['name'] != null) {
              String safeName = safe['name'].toString().trim();
              if (safeName.isNotEmpty) {
                activeTreasuries.add(safeName);
              }
            }
          }
        }
      }

      if (activeTreasuries.isNotEmpty) {
        setState(() {
          _treasuriesList =
              activeTreasuries.toSet().toList(); // إزالة التكرار إن وجد
          _fromTreasury = _treasuriesList.first;

          // اختيار الخزينة الثانية كقيمة افتراضية لـ (إلى) لو كان فيه أكتر من خزينة
          _toTreasury = _treasuriesList.length > 1
              ? _treasuriesList[1]
              : _treasuriesList.first;
        });
      } else {
        // في حالة عدم العثور عليها نهائياً
        setState(() {
          _treasuriesList = ["لا توجد خزائن متكودة"];
          _fromTreasury = "لا توجد خزائن متكودة";
          _toTreasury = "لا توجد خزائن متكودة";
        });
      }
    } catch (e) {
      debugPrint("خطأ في قراءة الخزائن محلياً: $e");
    }
  }

  // ينفّذ التحويل
  Future<void> _executeTransfer() async {
    return CachePartitions.run(() async {
      final permission = PermissionsService();
      if (widget.editItem == null
          ? !permission.canAddTreasuryTransfer
          : !permission.canEditTreasuryTransfer) {
        _showSnackBar(
            'ليس لديك صلاحية لهذه العملية', AppTheme.warningOrangeFor(context));
        return;
      }
      final amount = double.tryParse(_amountController.text) ?? 0;
      if (!amount.isFinite || amount <= 0) {
        _showSnackBar('الرجاء إدخال مبلغ صحيح أكبر من الصفر',
            AppTheme.warningOrangeFor(context));
        return;
      }
      if (_fromTreasury == _toTreasury) {
        _showSnackBar(
            'لا يمكن التحويل لنفس الخزينة', AppTheme.warningOrangeFor(context));
        return;
      }
      final branch = widget.editItem?['branch_code']?.toString() ??
          widget.selectedBranchCode;
      if (branch == null || {'', 'all', 'الكل', 'كل الفروع'}.contains(branch)) {
        _showSnackBar('اختر فرعاً محدداً من الصفحة الرئيسية أولاً',
            AppTheme.warningOrangeFor(context));
        return;
      }
      // An uncertain response retries the identical foreground intent and ID.
      _submittedPayload ??= {
        'id': _recordId,
        'company_code': widget.companyCode,
        'branch_code': branch,
        'serial': widget.editItem?['serial'] ?? 0,
        'from_treasury': _fromTreasury,
        'to_treasury': _toTreasury,
        'amount': amount,
        'statement': _statementController.text.trim().isEmpty
            ? 'تحويل مالي بين الخزائن'
            : _statementController.text.trim(),
        'employee':
            widget.editItem?['employee'] ?? widget.userName ?? 'غير معروف',
        'date': transferDateValue(_transferDate),
        if (widget.editItem != null)
          'base_updated_at': widget.editItem!['updated_at'],
      };
      setState(() => _isLoading = true);
      try {
        final result = await _transferService.save(_submittedPayload!);
        if (!mounted) return;
        setState(() => _isLoading = false);
        // دخل الطابور أو حُفظ على الخادم: المسودة انتهت مهمتها
        await _draft.clear();
        _showSnackBar(
            result['refresh_pending'] == true
                ? 'تم حفظ التحويل، لكن تحديث الأرصدة لم يكتمل. اضغط تحديث في السجل.'
                : 'تم حفظ التحويل بنجاح',
            AppTheme.successStrongFor(context));
        await Future<void>.delayed(const Duration(seconds: 1));
        if (mounted) Navigator.pop(context, true);
      } catch (error) {
        if (!mounted) return;
        if (error is TreasuryTransferFailure && !error.uncertain)
          _submittedPayload = null;
        setState(() => _isLoading = false);
        _showSnackBar(
            error is TreasuryTransferFailure && !error.uncertain
                ? error.toString()
                : 'لم يتم تأكيد الحفظ. أعد المحاولة من نفس الصفحة بنفس البيانات، أو حدّث السجل للتحقق قبل إنشاء تحويل آخر.',
            AppTheme.dangerStrongFor(context));
      }
    });
  }

  // يعرض رسالة سريعة بالنص واللون المحددين
  void _showSnackBar(String msg, Color color) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg,
            textAlign: TextAlign.center,
            style: const TextStyle(fontFamily: 'Cairo')),
        backgroundColor: color,
        duration: const Duration(seconds: 3),
      ),
    );
  }

  // يبني واجهة العنصر ويعيد شجرة العناصر
  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
        animation: PermissionsService(),
        builder: (context, _) {
          final permissions = PermissionsService();
          final allowed = widget.editItem == null
              ? permissions.canAddTreasuryTransfer
              : permissions.canEditTreasuryTransfer &&
                  permissions.canViewTreasuryTransfers;
          if (!allowed)
            return Scaffold(
                appBar: AppBar(title: const Text('تحويلات الخزائن')),
                body: const Center(
                    child: Text('لم تعد لديك صلاحية عرض هذه العملية.')));
          return PopScope(
              canPop: !_isLoading,
              child: Scaffold(
                appBar: AppBar(
                  actions: [
                    IconButton(
                        tooltip: 'معاينة التحويلات',
                        onPressed: _isLoading ? null : _openPreview,
                        icon: const Icon(Icons.preview_rounded)),
                    PageRefreshButton(
                      companyCode: widget.companyCode,
                      section: 'treasury',
                    ),
                  ],
                  title: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Text("تحويل بين الخزائن",
                        style: TextStyle(
                            fontFamily: 'Cairo', fontWeight: FontWeight.bold)),
                    if (_serialLabel() != null)
                      Text(_serialLabel()!,
                          style: TextStyle(
                              fontFamily: 'Cairo',
                              fontSize: 13,
                              color: AppTheme.accentFor(context),
                              fontWeight: FontWeight.bold)),
                  ]),
                  centerTitle: true,
                  backgroundColor: AppTheme.appBarBgTint,
                  elevation: 0,
                ),
                extendBodyBehindAppBar: true,
                body: Container(
                  width: double.infinity,
                  height: double.infinity,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: AppTheme.dashGradientBlue(context),
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                    ),
                  ),
                  child: SafeArea(
                    child: Center(
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            FormDraftBar(
                                draft: _draft,
                                onResolved: () => setState(() {})),
                            Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 20),
                          child: GlassCard(
                            child: Padding(
                              padding: const EdgeInsets.all(20.0),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.sync_alt,
                                      color: AppTheme.accentFor(context),
                                      size: 50),
                                  const SizedBox(height: 15),
                                  Text(
                                    "تحويل مالي داخلي",
                                    style: TextStyle(
                                        color: AppTheme.textMainFor(context),
                                        fontSize: 18,
                                        fontWeight: FontWeight.bold,
                                        fontFamily: 'Cairo'),
                                  ),
                                  const SizedBox(height: 25),

                                  // من خزينة
                                  _buildDropdownField(
                                      context, "تحويل مـن", _fromTreasury,
                                      (val) {
                                    setState(() => _fromTreasury = val!);
                                  }),
                                  const SizedBox(height: 15),

                                  // إلى خزينة
                                  _buildDropdownField(
                                      context, "تحويل إلـى", _toTreasury,
                                      (val) {
                                    setState(() => _toTreasury = val!);
                                  }),
                                  const SizedBox(height: 15),

                                  // المبلغ
                                  _buildTextField(
                                    context: context,
                                    controller: _amountController,
                                    label: "المبلغ المحول",
                                    icon: Icons.monetization_on_outlined,
                                    isNumber: true,
                                  ),
                                  const SizedBox(height: 15),

                                  // التاريخ (كالندر)
                                  _buildDateField(context),
                                  const SizedBox(height: 15),

                                  // البيان
                                  _buildTextField(
                                    context: context,
                                    controller: _statementController,
                                    label: "البيان / ملاحظات",
                                    icon: Icons.edit_note,
                                  ),
                                  const SizedBox(height: 30),

                                  // زر التنفيذ
                                  SizedBox(
                                    width: double.infinity,
                                    height: 50,
                                    child: ElevatedButton(
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor:
                                            AppTheme.successDeepFor(context),
                                        shape: RoundedRectangleBorder(
                                            borderRadius:
                                                BorderRadius.circular(15)),
                                      ),
                                      onPressed:
                                          _isLoading ? null : _executeTransfer,
                                      child: _isLoading
                                          ? CircularProgressIndicator(
                                              color: Theme.of(context)
                                                  .colorScheme
                                                  .onPrimary)
                                          : Text(
                                              _submittedPayload != null
                                                  ? 'إعادة تأكيد الحفظ'
                                                  : widget.editItem != null
                                                      ? 'حفظ التعديل'
                                                      : 'تنفيذ التحويل',
                                              style: TextStyle(
                                                  color: Theme.of(context)
                                                      .colorScheme
                                                      .onPrimary,
                                                  fontSize: 16,
                                                  fontWeight: FontWeight.bold,
                                                  fontFamily: 'Cairo'),
                                            ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ));
        });
  }

  // يفتح صفحة معاينة التحويلات
  Future<void> _openPreview() async {
    return CachePartitions.run(() async {
      await Navigator.push(
          context,
          MaterialPageRoute(
              builder: (_) => TreasuryTransfersPage(
                  companyCode: widget.companyCode,
                  branchCode: widget.selectedBranchCode,
                  userName: widget.userName)));
    });
  }

  // ==================== دوال بناء الحقول ====================
  // يفتح الكالندر ويحدّث تاريخ الحركة
  Future<void> _pickTransferDate() async {
    return CachePartitions.run(() async {
      final picked = await showDatePicker(
        context: context,
        initialDate: _transferDate,
        firstDate: DateTime(2020),
        lastDate: DateTime(2100),
        helpText: 'تاريخ التحويل',
      );
      if (picked == null || !mounted) return;
      setState(() => _transferDate = picked);
    });
  }

  // يبني حقل التاريخ (كالندر لا إدخال نصي)
  Widget _buildDateField(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('التاريخ',
            style: TextStyle(
                color: AppTheme.accentFor(context),
                fontSize: 12,
                fontFamily: 'Cairo')),
        const SizedBox(height: 5),
        InkWell(
          onTap: _isLoading ? null : _pickTransferDate,
          borderRadius: BorderRadius.circular(10),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
            decoration: BoxDecoration(
              color: GlassStyle.fill05For(context),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: GlassStyle.line20For(context)),
            ),
            child: Row(
              children: [
                Icon(Icons.calendar_month_rounded,
                    size: 20, color: AppTheme.accentFor(context)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(transferDateValue(_transferDate),
                      style: TextStyle(
                          color: AppTheme.textMainFor(context),
                          fontFamily: 'Cairo',
                          fontSize: 14)),
                ),
                Icon(Icons.expand_more_rounded,
                    size: 20, color: AppTheme.textSoftFor(context)),
              ],
            ),
          ),
        ),
      ],
    );
  }

  // يبني قائمة منسدلة
  Widget _buildDropdownField(BuildContext context, String label, String value,
      void Function(String?) onChanged) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: TextStyle(
                color: AppTheme.accentFor(context),
                fontSize: 12,
                fontFamily: 'Cairo')),
        const SizedBox(height: 5),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: GlassStyle.fill05For(context),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: GlassStyle.line20For(context)),
          ),
          child: GlassDropdownField<String>(
            value: _treasuriesList.contains(value) ? value : null,
            isExpanded: true,
            decoration: const InputDecoration(
                filled: false,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                disabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                contentPadding: EdgeInsets.symmetric(vertical: 12)),
            style: TextStyle(
                color: AppTheme.textMainFor(context),
                fontFamily: 'Cairo',
                fontSize: 14),
            items: _treasuriesList.map((String t) {
              return DropdownMenuItem(value: t, child: Text(t));
            }).toList(),
            onChanged:
                _isLoading || _submittedPayload != null ? null : onChanged,
          ),
        ),
      ],
    );
  }

  // يبني حقل إدخال نصي
  Widget _buildTextField(
      {required BuildContext context,
      required TextEditingController controller,
      required String label,
      required IconData icon,
      bool isNumber = false}) {
    return TextField(
      enabled: !_isLoading && _submittedPayload == null,
      controller: controller,
      keyboardType: isNumber
          ? const TextInputType.numberWithOptions(decimal: true)
          : TextInputType.text,
      style:
          TextStyle(color: AppTheme.textMainFor(context), fontFamily: 'Cairo'),
      decoration: InputDecoration(
        labelText: label,
        labelStyle: TextStyle(
            color: AppTheme.textHintFor(context),
            fontFamily: 'Cairo',
            fontSize: 12),
        prefixIcon: Icon(icon, color: AppTheme.accentFor(context), size: 20),
        filled: true,
        fillColor: GlassStyle.fill05For(context),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: GlassStyle.line20For(context)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: AppTheme.accentFor(context)),
        ),
      ),
    );
  }
}
