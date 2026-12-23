// frontend/lib/views/widgets/date_range_field.dart

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/theme.dart';
import 'glass_card.dart';

/// فلتر «من / إلى» بكالندر تفاعلي، الافتراضي آخر سبعة أيام.
class DateRangeField extends StatelessWidget {
  final DateTime from;
  final DateTime to;
  final ValueChanged<DateTime> onFromChanged;
  final ValueChanged<DateTime> onToChanged;

  const DateRangeField({
    super.key,
    required this.from,
    required this.to,
    required this.onFromChanged,
    required this.onToChanged,
  });

  /// أول يوم في النطاق الافتراضي (آخر سبعة أيام شاملة اليوم).
  static DateTime defaultFrom() {
    final today = DateTime.now();
    return DateTime(today.year, today.month, today.day)
        .subtract(const Duration(days: 6));
  }

  /// آخر يوم في النطاق الافتراضي.
  static DateTime defaultTo() {
    final today = DateTime.now();
    return DateTime(today.year, today.month, today.day);
  }

  // يفتح الكالندر لاختيار أحد الطرفين
  Future<void> _pick(BuildContext context, bool isFrom) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: isFrom ? from : to,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
      helpText: isFrom ? 'من تاريخ' : 'إلى تاريخ',
    );
    if (picked == null) return;
    if (isFrom) {
      onFromChanged(picked);
    } else {
      onToChanged(picked);
    }
  }

  // يبني خانة تاريخ واحدة
  Widget _box(BuildContext context, String label, DateTime value, bool isFrom) {
    return InkWell(
      onTap: () => _pick(context, isFrom),
      borderRadius: BorderRadius.circular(10),
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          isDense: true,
          filled: true,
          fillColor: GlassStyle.fill03For(context),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: BorderSide.none,
          ),
          suffixIcon: Icon(
            Icons.calendar_month_rounded,
            size: 18,
            color: AppTheme.accentFor(context),
          ),
        ),
        child: Text(
          DateFormat('yyyy-MM-dd').format(value),
          style: TextStyle(
            color: AppTheme.textMainFor(context),
            fontSize: 13,
            fontFamily: 'Cairo',
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(child: _box(context, 'من', from, true)),
        const SizedBox(width: 8),
        Expanded(child: _box(context, 'إلى', to, false)),
      ],
    );
  }
}
