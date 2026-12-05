// frontend/lib/views/widgets/last_updated_label.dart
// علامة "آخر تحديث" للأرقام المجمعة (أرصدة/تقارير/سجلات).
// المصدر: مفاتيح last_sync_* التي يكتبها التطبيق أثناء المزامنة المركزية.
// لا تحسب أي رقم — تعرض فقط وقت آخر مزامنة ناجحة لهذا القسم.
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/theme.dart';

class LastUpdatedLabel extends StatefulWidget {
  final String lastSyncKey;
  final TextStyle? style;

  const LastUpdatedLabel({
    super.key,
    required this.lastSyncKey,
    this.style,
  });

  @override
  State<LastUpdatedLabel> createState() => _LastUpdatedLabelState();
}

class _LastUpdatedLabelState extends State<LastUpdatedLabel> {
  String _text = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    String text;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(widget.lastSyncKey);
      if (raw == null || raw.isEmpty) {
        text = 'آخر تحديث: لم تتم مزامنة بعد';
      } else {
        final at = DateTime.tryParse(raw)?.toLocal();
        if (at == null) {
          text = 'آخر تحديث: لم تتم مزامنة بعد';
        } else {
          String two(int v) => v.toString().padLeft(2, '0');
          text = 'آخر تحديث: ${at.year}-${two(at.month)}-${two(at.day)} '
              '${two(at.hour)}:${two(at.minute)}';
        }
      }
    } catch (_) {
      text = 'آخر تحديث: —';
    }
    if (mounted) setState(() => _text = text);
  }

  @override
  Widget build(BuildContext context) {
    if (_text.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsetsDirectional.only(top: 2, bottom: 2),
      child: Text(
        _text,
        textDirection: TextDirection.rtl,
        style: widget.style ??
            TextStyle(
              fontSize: 11,
              fontFamily: 'Cairo',
              color: AppTheme.textHintFor(context),
            ),
      ),
    );
  }
}
