// frontend/lib/views/dashboard/price_types_page.dart
import 'package:flutter/material.dart';

import '../../core/theme.dart';
import '../../services/permissions_service.dart';
import '../../services/price_types_service.dart';
import '../widgets/glass_card.dart';

// تبويبة «تكويد التسعير»: أنواع الأسعار للشركة.
// «الأسعار المعروضة» لكل موظف بقت في صفحة الصلاحيات (كل قسم في تبويبه).
class PriceTypesPage extends StatefulWidget {
  const PriceTypesPage({super.key, required this.companyCode});
  final String companyCode;

  @override
  State<PriceTypesPage> createState() => _PriceTypesPageState();
}

class _PriceTypesPageState extends State<PriceTypesPage> {
  final TextEditingController _name = TextEditingController();
  bool _busy = false;

  bool get _canView => PermissionsService().canShowPriceTypes;
  bool get _canEdit => PermissionsService().canEditPriceTypes;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(text)));
  }

  // ينفّذ عملية على السيرفر ويعرض رسالة الخطأ بنصها
  Future<void> _run(Future<String?> Function() action,
      {String success = 'تم الحفظ'}) async {
    if (_busy) return;
    setState(() => _busy = true);
    final error = await action();
    if (!mounted) return;
    setState(() => _busy = false);
    _message(error ?? success);
  }

  @override
  Widget build(BuildContext context) {
    if (!_canView) {
      return Scaffold(
        appBar: AppBar(title: const Text('تكويد التسعير')),
        body: const Center(child: Text('غير متاح لصلاحيتك')),
      );
    }
    final types = PriceTypesService.instance.allTypes(widget.companyCode);

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: AppTheme.appBarBgGlass,
        elevation: 0,
        centerTitle: true,
        iconTheme: IconThemeData(color: AppTheme.textMainFor(context)),
        title: Text('تكويد التسعير',
            style: TextStyle(
                color: AppTheme.textMainFor(context),
                fontFamily: 'Cairo',
                fontWeight: FontWeight.bold)),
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
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
            children: [
              Text(
                'أنواع التسعير للشركة كلها. سعر البيع والجملة أساسيان ولا '
                'يتحذفان. أي نوع تضيفه يظهر في الأصناف مع الفرق والنسبة.',
                style: TextStyle(
                    color: AppTheme.textHintFor(context),
                    fontSize: 12,
                    fontFamily: 'Cairo'),
              ),
              const SizedBox(height: 14),
              GlassCard(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('الأنواع (${types.length}/6)',
                        style: TextStyle(
                            color: AppTheme.textMainFor(context),
                            fontWeight: FontWeight.bold,
                            fontFamily: 'Cairo')),
                    const SizedBox(height: 8),
                    for (final type in types) _typeRow(type),
                    const SizedBox(height: 10),
                    if (_canEdit)
                      Row(children: [
                        Expanded(
                          child: TextField(
                            cursorWidth: 3,
                            controller: _name,
                            style: TextStyle(
                                color: AppTheme.textMainFor(context),
                                fontSize: 16,
                                fontFamily: 'Cairo'),
                            decoration: InputDecoration(
                              labelText: 'نوع تسعير جديد',
                              labelStyle: TextStyle(
                                  color: AppTheme.textSoftFor(context),
                                  fontSize: 12),
                              filled: true,
                              fillColor: GlassStyle.fill03For(context),
                              border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                  borderSide: BorderSide.none),
                              contentPadding: const EdgeInsets.symmetric(
                                  vertical: 8, horizontal: 12),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton(
                          onPressed: _busy || types.length >= 6
                              ? null
                              : () {
                                  final name = _name.text.trim();
                                  if (name.isEmpty) {
                                    _message('اكتب اسم النوع الأول');
                                    return;
                                  }
                                  _run(() async {
                                    final error = await PriceTypesService
                                        .instance
                                        .addType(widget.companyCode, name);
                                    if (error == null) _name.clear();
                                    return error;
                                  }, success: 'تمت إضافة النوع');
                                },
                          child: const Text('إضافة'),
                        ),
                      ]),
                  ],
                ),
              ),
            ],
          ),
        ),
      ]),
    );
  }

  // صف نوع تسعير: الاسم + شارة أساسي + تفعيل + حذف
  Widget _typeRow(PriceTypeInfo type) {
    final textMain = AppTheme.textMainFor(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(children: [
        Expanded(
          child: Row(children: [
            Flexible(
              child: Text(type.name,
                  style: TextStyle(
                      color: textMain, fontFamily: 'Cairo', fontSize: 13)),
            ),
            if (type.isLocked) ...[
              const SizedBox(width: 6),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: AppTheme.accentFor(context).withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text('أساسي',
                    style: TextStyle(
                        color: AppTheme.accentFor(context),
                        fontSize: 10,
                        fontFamily: 'Cairo')),
              ),
            ],
          ]),
        ),
        // الأساسيان: «أساسي» جنب الاسم كفاية، مفيش حالة تتحط جنبهم
        if (!type.isLocked && _canEdit)
          Switch(
            value: type.isActive,
            activeThumbColor: AppTheme.accentFor(context),
            onChanged: (value) => _run(
                  () => PriceTypesService.instance
                      .updateType(widget.companyCode, type.id, isActive: value),
                  success: value ? 'تم تفعيل النوع' : 'تم إيقاف النوع',
                ),
          ),
        if (_canEdit)
          IconButton(
            tooltip: type.isLocked ? 'أساسي — لا يُحذف' : 'حذف النوع',
            onPressed: type.isLocked
                ? null
                : () => _run(
                      () => PriceTypesService.instance
                          .deleteType(widget.companyCode, type.id),
                      success: 'تم حذف النوع',
                    ),
            icon: Icon(Icons.delete_outline,
                size: 18,
                color: type.isLocked
                    ? AppTheme.textHintFor(context)
                    : AppTheme.dangerFor(context)),
          ),
      ]),
    );
  }
}
