// frontend/lib/views/widgets/page_refresh_button.dart
// زر تحديث موحّد يُوضع في أعلى الصفحة.
// - يدور أثناء التحديث ويمنع الضغط المزدوج.
// - بعد التحديث ينادي onRefreshed لتقرأ الصفحة من التخزين المحلي من جديد.
// - لا يمسح أي عملية معلّقة (انظر PageRefreshService).
import 'package:flutter/material.dart';

import '../../services/page_refresh_service.dart';

class PageRefreshButton extends StatefulWidget {
  final String companyCode;
  final String section;
  final Future<void> Function()? onRefreshed;
  final Color? color;
  /// true = تحديث محلي فقط (إعادة قراءة من التخزين) بدون اتصال بالسيرفر
  final bool localOnly;

  const PageRefreshButton({
    super.key,
    required this.companyCode,
    this.section = 'local',
    this.onRefreshed,
    this.color,
    this.localOnly = false,
  });

  @override
  State<PageRefreshButton> createState() => _PageRefreshButtonState();
}

class _PageRefreshButtonState extends State<PageRefreshButton> {
  bool _busy = false;

  Future<void> _refresh() async {
    if (_busy) return;
    setState(() => _busy = true);
    if (widget.localOnly) {
      try {
        await widget.onRefreshed?.call();
      } finally {
        if (mounted) setState(() => _busy = false);
      }
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(
          content: Text('تم التحديث'),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }
    RefreshResult result;
    try {
      result = await PageRefreshService.refresh(
        companyCode: widget.companyCode,
        section: widget.section,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    // إعادة الرسم من التخزين المحلي (بما فيه الصفوف المعلّقة)
    await widget.onRefreshed?.call();
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(result.message),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: 'تحديث',
      onPressed: _busy ? null : _refresh,
      icon: _busy
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Icon(Icons.refresh,
              color: widget.color ?? Theme.of(context).colorScheme.onPrimary),
    );
  }
}
