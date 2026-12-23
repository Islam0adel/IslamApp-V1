// frontend/lib/views/widgets/transaction_date_field.dart

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/theme.dart';
import '../../services/permissions_service.dart';
import 'glass_card.dart';

/// حقل تاريخ الحركة: كالندر تفاعلي، وبيتقفل على تاريخ اليوم
/// لو المستخدم مش عنده صلاحية تغيير التاريخ.
class TransactionDateField extends StatelessWidget {
  final DateTime value;
  final ValueChanged<DateTime> onChanged;
  final String label;

  const TransactionDateField({
    super.key,
    required this.value,
    required this.onChanged,
    this.label = 'التاريخ',
  });

  // يفتح الكالندر ويحدّث التاريخ
  Future<void> _pick(BuildContext context) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: value,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
      helpText: 'تاريخ الحركة',
    );
    if (picked == null) return;
    onChanged(picked);
  }

  @override
  Widget build(BuildContext context) {
    final canChange = PermissionsService().canChangeTransactionDate;
    final text = DateFormat('yyyy-MM-dd').format(value);
    return InkWell(
      onTap: canChange ? () => _pick(context) : null,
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
            canChange ? Icons.calendar_month_rounded : Icons.lock_rounded,
            size: 18,
            color: canChange
                ? AppTheme.accentFor(context)
                : AppTheme.textHintFor(context),
          ),
        ),
        child: Text(
          text,
          style: TextStyle(
            color: canChange
                ? AppTheme.textMainFor(context)
                : AppTheme.textHintFor(context),
            fontSize: 13,
            fontFamily: 'Cairo',
          ),
        ),
      ),
    );
  }
}
