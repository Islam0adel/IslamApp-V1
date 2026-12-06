// frontend/lib/views/dashboard/conflict_diff_dialog.dart
//
// شاشة الفروق للتعارض اللي الدمج التلقائي فيه مش ممكن: قيمة السيرفر وقيمة
// المستخدم جنب بعض، والمستخدم يختار لكل حقل. مفيش طلب شبكة هنا، ومفيش حاجة
// بتتحفظ غير لما المستخدم يضغط تأكيد.
import 'package:flutter/material.dart';

import '../../services/conflict_rebase.dart';

// زرار «تحديث وإعادة المحاولة» (مفصول عشان يتختبر لوحده)
class ConflictRetryButton extends StatelessWidget {
  final bool busy;
  final VoidCallback onPressed;
  const ConflictRetryButton(
      {super.key, required this.busy, required this.onPressed});

  @override
  Widget build(BuildContext context) => TextButton.icon(
        onPressed: busy ? null : onPressed,
        icon: const Icon(Icons.sync),
        label: const Text('تحديث وإعادة المحاولة'),
      );
}

// يعرض الحقول المختلفة ويرجّع اختيار المستخدم (null = إلغاء، الشغل يفضل زي ما هو)
Future<Map<String, String>?> showConflictDiffDialog(
    BuildContext context, List<FieldDiff> fields) {
  return showDialog<Map<String, String>>(
    context: context,
    builder: (ctx) => ConflictDiffDialog(fields: fields),
  );
}

class ConflictDiffDialog extends StatefulWidget {
  final List<FieldDiff> fields;
  const ConflictDiffDialog({super.key, required this.fields});

  @override
  State<ConflictDiffDialog> createState() => _ConflictDiffDialogState();
}

class _ConflictDiffDialogState extends State<ConflictDiffDialog> {
  // الافتراضي: شغل المستخدم (زي قاعدة الدمج المعتمدة)
  late final Map<String, String> _choices = {
    for (final f in widget.fields) f.key: 'mine'
  };

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('السجل اتغيّر على السيرفر'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('اختار القيمة اللي تفضل لكل حقل. شغلك محفوظ لحد ما تأكد.'),
              for (final f in widget.fields) ...[
                const Divider(),
                Text(f.key, style: const TextStyle(fontWeight: FontWeight.bold)),
                RadioListTile<String>(
                  key: ValueKey('mine_${f.key}'),
                  dense: true,
                  value: 'mine',
                  groupValue: _choices[f.key],
                  onChanged: (v) => setState(() => _choices[f.key] = v!),
                  title: Text('عندك: ${f.mine}'),
                ),
                RadioListTile<String>(
                  key: ValueKey('server_${f.key}'),
                  dense: true,
                  value: 'server',
                  groupValue: _choices[f.key],
                  onChanged: (v) => setState(() => _choices[f.key] = v!),
                  title: Text('السيرفر: ${f.server.isEmpty ? '(فاضي)' : f.server}'),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('سيب الشغل زي ما هو')),
        TextButton(
            onPressed: () => Navigator.pop(context, Map<String, String>.of(_choices)),
            child: const Text('تأكيد وإعادة المحاولة')),
      ],
    );
  }
}

// السجل اتحذف على السيرفر: نعرض شغل المستخدم والاختيار (سيبه / تجاهله)
// يرجّع true لو المستخدم اختار تجاهل الشغل، false أو null لو سابه محفوظ.
Future<bool?> showServerMissingDialog(
    BuildContext context, List<FieldDiff> mine) {
  return showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('السجل اتحذف على السيرفر'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('السجل ده اتحذف عند مستخدم تاني. ده الشغل اللي كان عندك:'),
              for (final f in mine) Text('• ${f.key}: ${f.mine}'),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('سيب الشغل محفوظ')),
        TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('تجاهل شغلي')),
      ],
    ),
  );
}
