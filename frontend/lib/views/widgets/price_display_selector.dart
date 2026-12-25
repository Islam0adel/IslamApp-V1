// frontend/lib/views/widgets/price_display_selector.dart
import 'package:flutter/material.dart';

import '../../core/theme.dart';
import '../../services/price_types_service.dart';
import 'glass_card.dart';

/// أقسام «الأسعار المعروضة» بأسمائها العربية — نفس مفاتيح السيرفر
/// (`price_types.DISPLAY_SECTIONS`) ونفس ترتيبها.
const Map<String, String> kPriceDisplaySections = {
  'sales': 'المبيعات',
  'returns': 'المرتجعات',
  'purchases': 'المشتريات',
  'inventory': 'الجرد',
  'coding': 'التكويد',
  'stock': 'رصيد المخزون',
  'reports': 'التقارير',
};

/// قسم صلاحيات ← قسم «أسعار معروضة». التبويبات اللي مش هنا مالهاش أسعار.
const Map<String, String> kPermissionSectionToDisplay = {
  'المبيعات': 'sales',
  'المرتجعات': 'returns',
  'المشتريات': 'purchases',
  'حركة الجرد': 'inventory',
  'التكويد': 'coding',
  'رصيد المخزون': 'stock',
  'التقارير': 'reports',
};

/// اختيار متعدد للأسعار المعروضة في قسم واحد.
///
/// العرض بس: الاختيار بيتقاطع مع مفاتيح رؤية المستخدم في القسم، فمستحيل
/// يفتح سعرًا مش مسموح له — بيقلّل العرض فقط.
class PriceDisplaySelector extends StatelessWidget {
  const PriceDisplaySelector({
    super.key,
    required this.section,
    required this.selected,
    required this.types,
    required this.enabled,
    required this.onChanged,
  });

  /// مفتاح القسم (`sales`…).
  final String section;

  /// المفاتيح المختارة حاليًا.
  final List<String> selected;

  /// الأنواع الفعّالة للشركة.
  final List<PriceTypeInfo> types;

  /// هل المستخدم يقدر يعدّل (بوابة صفحة الصلاحيات).
  final bool enabled;

  /// يُنادى بقائمة المفاتيح الجديدة.
  final ValueChanged<List<String>> onChanged;

  /// هل كل الأنواع الفعّالة مختارة؟
  bool get allSelected =>
      types.isNotEmpty && types.every((type) => selected.contains(type.key));

  /// زر إجراء سريع (تحديد الكل / إلغاء الكل) — نفس نمط أزرار الصفحات.
  Widget _bulkAction(
      BuildContext context, String label, VoidCallback? onPressed) {
    return TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        minimumSize: const Size(0, 30),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
      ),
      child: Text(
        label,
        style: TextStyle(
            fontFamily: 'Cairo',
            fontSize: 11,
            fontWeight: FontWeight.bold,
            color: onPressed == null
                ? AppTheme.textHintFor(context)
                : AppTheme.accentFor(context)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final label = kPriceDisplaySections[section] ?? section;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: GlassStyle.fill05For(context),
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: GlassStyle.line10For(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(Icons.visibility_outlined,
                size: 16, color: AppTheme.accentFor(context)),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                'الأسعار المعروضة في $label',
                style: TextStyle(
                    color: AppTheme.textMainFor(context),
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    fontFamily: 'Cairo'),
              ),
            ),
          ]),
          const SizedBox(height: 4),
          Text(
            'الأنواع المختارة تظهر في قائمة السعر داخل الصفحة. '
            'أي نوع غير مختار لا يظهر، حتى لو المستخدم يملك رؤيته. '
            'الاختيار لا يمنح صلاحية أبدًا.',
            style: TextStyle(
                color: AppTheme.textHintFor(context),
                fontSize: 11,
                fontFamily: 'Cairo'),
          ),
          if (enabled && types.isNotEmpty) ...[
            const SizedBox(height: 4),
            Row(children: [
              _bulkAction(
                context,
                'تحديد كل الأسعار',
                allSelected
                    ? null
                    : () => onChanged(
                        types.map((type) => type.key).toList()),
              ),
              const SizedBox(width: 2),
              _bulkAction(
                context,
                'إلغاء كل الأسعار',
                selected.isEmpty ? null : () => onChanged(const <String>[]),
              ),
            ]),
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final type in types)
                Builder(builder: (context) {
                  final isSelected = selected.contains(type.key);
                  final accent = AppTheme.accentFor(context);
                  final onColor = AppTheme.isDark(context)
                      ? const Color(0xFF0B144E)
                      : Colors.white;
                  return FilterChip(
                    label: Text(type.name,
                        style: TextStyle(
                            fontSize: 11,
                            fontFamily: 'Cairo',
                            fontWeight: isSelected
                                ? FontWeight.bold
                                : FontWeight.normal,
                            color: isSelected
                                ? onColor
                                : AppTheme.textMainFor(context))),
                    selected: isSelected,
                    showCheckmark: true,
                    checkmarkColor: onColor,
                    selectedColor: accent,
                    backgroundColor: GlassStyle.fill05For(context),
                    side: BorderSide(
                        color: isSelected
                            ? accent
                            : GlassStyle.line10For(context)),
                    onSelected: !enabled
                        ? null
                        : (value) {
                            final next = List<String>.from(selected);
                            if (value) {
                              if (!next.contains(type.key)) next.add(type.key);
                            } else {
                              next.remove(type.key);
                            }
                            onChanged(next);
                          },
                  );
                }),
            ],
          ),
        ],
      ),
    );
  }
}
