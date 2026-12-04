// frontend/lib/views/widgets/glass_dropdown.dart
import 'dart:ui';
import 'package:flutter/material.dart';
import '../../core/theme.dart';
import 'glass_card.dart';

/// صندوق القائمة المنسدلة الزجاجي: تدرج كحلي + تمويه + حد شفاف.
/// يستخدمه GlassDropdownField وقوائم الاقتراحات (Autocomplete) لنفس الشكل.
class GlassMenuBox extends StatelessWidget {
  final Widget child;
  final double? width;
  final double maxHeight;

  const GlassMenuBox({
    super.key,
    required this.child,
    this.width,
    this.maxHeight = 260,
  });

  @override
  Widget build(BuildContext context) {
    final colors = AppTheme.dashGradientIndigo(context)
        .map((c) => c.withValues(alpha: 0.94))
        .toList();
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
        child: Container(
          width: width,
          constraints: BoxConstraints(maxHeight: maxHeight),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: colors.length >= 2 ? colors : [colors.first, colors.first],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: GlassStyle.cardBorder(context)),
            boxShadow: const [
              BoxShadow(color: Color(0x66000000), blurRadius: 16),
            ],
          ),
          child: child,
        ),
      ),
    );
  }
}

/// بديل DropdownButtonFormField: نفس الحقل ونفس الوظيفة، والقائمة المفتوحة زجاج كحلي متدرج.
class GlassDropdownField<T> extends StatefulWidget {
  final T? initialValue;
  final T? value;
  final List<DropdownMenuItem<T>> items;
  final ValueChanged<T?>? onChanged;
  final InputDecoration? decoration;
  final TextStyle? style;
  final Widget? hint;
  final bool isExpanded;
  final bool isDense;
  final Widget? icon;
  final Color? dropdownColor; // يُتجاهل: القائمة دائمًا زجاجية
  final String? Function(T?)? validator;

  const GlassDropdownField({
    super.key,
    this.initialValue,
    this.value,
    required this.items,
    required this.onChanged,
    this.decoration,
    this.style,
    this.hint,
    this.isExpanded = true,
    this.isDense = true,
    this.icon,
    this.dropdownColor,
    this.validator,
  });

  @override
  State<GlassDropdownField<T>> createState() => _GlassDropdownFieldState<T>();
}

class _GlassDropdownFieldState<T> extends State<GlassDropdownField<T>> {
  T? _value;
  String? _error;

  @override
  void initState() {
    super.initState();
    _value = widget.value ?? widget.initialValue;
  }

  @override
  void didUpdateWidget(covariant GlassDropdownField<T> old) {
    super.didUpdateWidget(old);
    if (widget.value != old.value || widget.initialValue != old.initialValue) {
      _value = widget.value ?? widget.initialValue;
    }
  }

  DropdownMenuItem<T>? get _selected {
    for (final i in widget.items) {
      if (i.value == _value) return i;
    }
    return null;
  }

  Future<void> _open() async {
    if (widget.onChanged == null || widget.items.isEmpty) return;
    final box = context.findRenderObject() as RenderBox;
    final origin = box.localToGlobal(Offset.zero);
    final size = box.size;
    final screen = MediaQuery.sizeOf(context);
    final textDir = Directionality.of(context);
    final style = widget.style ??
        TextStyle(
            color: AppTheme.textMainFor(context),
            fontSize: 13,
            fontFamily: 'Cairo');
    final width = size.width < 160 ? 160.0 : size.width;
    final want = (widget.items.length * 44.0 + 8).clamp(44.0, 260.0);
    final below = screen.height - (origin.dy + size.height) - 12;
    final openUp = below < want && origin.dy > below;
    final maxH = (openUp ? origin.dy - 12 : below).clamp(80.0, 260.0);
    double left = textDir == TextDirection.rtl
        ? origin.dx + size.width - width
        : origin.dx;
    left = left.clamp(8.0, (screen.width - width - 8).clamp(8.0, screen.width));
    final picked = await showGeneralDialog<_Pick<T>>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'إغلاق',
      barrierColor: Colors.transparent,
      transitionDuration: const Duration(milliseconds: 120),
      pageBuilder: (ctx, _, __) {
        return Directionality(
          textDirection: textDir,
          child: Stack(children: [
            Positioned(
              left: left,
              top: openUp ? null : origin.dy + size.height + 4,
              bottom: openUp ? screen.height - origin.dy + 4 : null,
              child: Material(
                type: MaterialType.transparency,
                child: GlassMenuBox(
                  width: width,
                  maxHeight: maxH,
                  child: ListView(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    shrinkWrap: true,
                    children: [
                      for (final item in widget.items)
                        InkWell(
                          onTap: item.enabled
                              ? () => Navigator.of(ctx).pop(_Pick<T>(item.value))
                              : null,
                          child: Container(
                            constraints: const BoxConstraints(minHeight: 44),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 8),
                            color: item.value == _value
                                ? const Color(0x22FFFFFF)
                                : null,
                            alignment: AlignmentDirectional.centerStart,
                            child: DefaultTextStyle(
                                style: style, child: item.child),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ]),
        );
      },
      transitionBuilder: (_, a, __, child) =>
          FadeTransition(opacity: a, child: child),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _value = picked.value;
      _error = widget.validator?.call(_value);
    });
    widget.onChanged?.call(picked.value);
  }

  @override
  Widget build(BuildContext context) {
    final style = widget.style ??
        TextStyle(
            color: AppTheme.textMainFor(context),
            fontSize: 13,
            fontFamily: 'Cairo');
    final sel = _selected;
    final enabled = widget.onChanged != null;
    final deco = (widget.decoration ?? const InputDecoration()).copyWith(
      errorText: _error,
      enabled: enabled,
      isDense: widget.isDense,
    );
    return InkWell(
      onTap: enabled ? _open : null,
      borderRadius: BorderRadius.circular(10),
      child: InputDecorator(
        decoration: deco,
        isEmpty: sel == null && widget.hint == null,
        child: Row(children: [
          Expanded(
            child: DefaultTextStyle(
              style: style,
              overflow: TextOverflow.ellipsis,
              maxLines: 1,
              child: sel?.child ?? widget.hint ?? const SizedBox(height: 18),
            ),
          ),
          widget.icon ??
              Icon(Icons.arrow_drop_down, color: AppTheme.textSoftFor(context)),
        ]),
      ),
    );
  }
}

class _Pick<T> {
  final T? value;
  const _Pick(this.value);
}
