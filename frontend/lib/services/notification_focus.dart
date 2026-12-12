// frontend/lib/services/notification_focus.dart
//
// هدف الإشعار: العنصر الذي يجب أن تظهره الصفحة وتومض عليه بعد فتحها من إشعار.
// يُبنى من بيانات الإشعار (رقم العنصر والفرع والتاريخ والإجراء) ويُمرَّر للصفحة اختيارياً،
// فالفتح العادي بدون هدف لا يتغيّر.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import '../core/theme.dart';
import 'cache_partitions.dart';

// هدف التركيز القادم من إشعار
class NotificationFocus {
  final String section;
  final String entityId;
  final String branchCode;
  final String date;
  final String action;

  const NotificationFocus({
    required this.section,
    required this.entityId,
    this.branchCode = '',
    this.date = '',
    this.action = '',
  });

  // يبني الهدف من بيانات الإشعار؛ يعيد null لو لا يوجد رقم عنصر
  static NotificationFocus? fromMap(Map<dynamic, dynamic> n) {
    final id = (n['entity_id'] ?? '').toString().trim();
    // القسم بيتقص زي رقم العنصر والفرع، وإلا " sales " ما يطابقش أي صفحة
    final section = (n['section'] ?? '').toString().trim();
    if (id.isEmpty || section.isEmpty) return null;
    return NotificationFocus(
      section: section,
      entityId: id,
      branchCode: (n['branch_code'] ?? '').toString().trim(),
      date: (n['date'] ?? '').toString().trim(),
      action: (n['action'] ?? '').toString().toLowerCase(),
    );
  }

  // نفس ترتيب الباك اند لاختيار رقم العنصر: id ثم doc_id ثم serial ثم code
  static String recordId(Map<dynamic, dynamic> r) {
    for (final k in const ['id', 'doc_id', 'serial', 'code']) {
      final v = r[k];
      if (v != null && v.toString().isNotEmpty) return v.toString();
    }
    return '';
  }

  // هل هذا السجل هو الهدف؟
  bool matches(Map<dynamic, dynamic> r) => recordId(r) == entityId;

  // يعيد نسخة بتاريخ/فرع محدّثين من السجل المحلي
  NotificationFocus withRecord(Map<dynamic, dynamic> r) {
    final recBranch = (r['branch_code'] ?? '').toString().trim();
    return NotificationFocus(
      section: section,
      entityId: entityId,
      // الفرع الفاضي في السجل مش فرع: نرجع لفرع الإشعار بدل ما نمسحه
      branchCode: recBranch.isEmpty ? branchCode : recBranch,
      date: (r['date'] ?? date).toString(),
      action: action,
    );
  }

  // الصندوق المحلي لكل قسم يدعم التركيز
  static String? boxNameFor(String section) {
    switch (section) {
      case 'daily':
        return 'daily_transactions_box';
      case 'purchases':
        return 'supplier_box';
      case 'settlements':
        return 'supplier_settlement_box';
      case 'inventory':
        return 'inventory_box';
    }
    return null;
  }

  static bool supports(String section) => boxNameFor(section) != null;

  // يبحث عن السجل في Hive (قراءة محلية فقط). المحذوف لا يُعد موجوداً.
  static Map<String, dynamic>? findRecord(
      String section, String entityId, String companyCode) {
    final name = boxNameFor(section);
    if (name == null) return null;
    final box = CachePartitions.box(name);
    Map<String, dynamic>? hit;
    void check(dynamic v) {
      if (hit != null || v is! Map) return;
      if (v['is_deleted'] == true) return;
      if (v['company_code']?.toString() != companyCode) return;
      if (recordId(v) == entityId) hit = Map<String, dynamic>.from(v);
    }

    for (final key in box.keys) {
      final raw = box.get(key);
      if (raw is List) {
        for (final v in raw) {
          check(v);
          if (hit != null) break;
        }
      } else {
        check(raw);
      }
      if (hit != null) break;
    }
    return hit;
  }
}

// يتحكم في التمرير للعنصر الهدف ثم الوميض عليه
class FocusController {
  FocusController(this.focus);

  final NotificationFocus? focus;
  final ScrollController scroll = ScrollController();
  final GlobalKey key = GlobalKey();
  final ValueNotifier<int> flash = ValueNotifier<int>(0);
  bool _done = false;
  bool _running = false;
  bool _disposed = false;

  bool get active => focus != null && !_done;

  // هل هذا السجل هو الهدف؟
  bool isTarget(Map<dynamic, dynamic> r) => focus != null && focus!.matches(r);

  // بعد بناء القائمة: لو الهدف فيها، مرّر له ثم أومض (مرة واحدة)
  void maybeRun(int index, {double estimatedRowHeight = 90}) {
    if (!active || index < 0 || _running) return;
    _running = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_scrollTo(index, estimatedRowHeight));
    });
  }

  Future<void> _frame() => WidgetsBinding.instance.endOfFrame;

  Future<void> _scrollTo(int index, double est) async {
    for (var i = 0; i < 4 && !scroll.hasClients; i++) {
      await _frame();
    }
    if (_disposed) return;
    if (!scroll.hasClients) {
      // القائمة لم تُبنَ بعد (مثلاً مؤشر تحميل): نعيد المحاولة عند البناء التالي
      _running = false;
      return;
    }
    final pos = scroll.position;
    var offset = (index * est - pos.viewportDimension).clamp(0.0, pos.maxScrollExtent);
    for (var attempt = 0; attempt < 60; attempt++) {
      if (_disposed || !scroll.hasClients) return;
      final ctx = key.currentContext;
      if (ctx != null && ctx.mounted) {
        await Scrollable.ensureVisible(ctx,
            alignment: 0.35,
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeOut);
        _done = true;
        if (!_disposed) flash.value++;
        return;
      }
      final p = scroll.position;
      if (offset > p.maxScrollExtent) {
        _done = true;
        return;
      }
      scroll.jumpTo(offset);
      await _frame();
      offset += p.viewportDimension * 0.8;
    }
  }

  void dispose() {
    _disposed = true;
    scroll.dispose();
    flash.dispose();
  }
}

// ينفّذ وميضاً ناعماً (3 نبضات خلال 1.5 ثانية) فوق العنصر الهدف
class FlashHighlight extends StatefulWidget {
  const FlashHighlight({
    super.key,
    required this.trigger,
    required this.child,
    this.radius = 10,
  });

  final ValueListenable<int> trigger;
  final Widget child;
  final double radius;

  @override
  State<FlashHighlight> createState() => _FlashHighlightState();
}

class _FlashHighlightState extends State<FlashHighlight>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1500),
  );

  @override
  void initState() {
    super.initState();
    widget.trigger.addListener(_go);
    if (widget.trigger.value > 0) _go();
  }

  void _go() {
    if (mounted) _c.forward(from: 0);
  }

  @override
  void dispose() {
    widget.trigger.removeListener(_go);
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final accent = AppTheme.accentFor(context);
    return AnimatedBuilder(
      animation: _c,
      child: widget.child,
      builder: (context, child) {
        // ثلاث نبضات: sin^2 على 3 دورات
        final t = _c.value;
        final pulse = t >= 1 || t <= 0
            ? 0.0
            : (0.5 - 0.5 * math.cos(t * 3 * 2 * math.pi));
        final a = (pulse * 0.32).clamp(0.0, 0.32);
        return DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            color: accent.withValues(alpha: a),
            borderRadius: BorderRadius.circular(widget.radius),
          ),
          child: child,
        );
      },
    );
  }
}
