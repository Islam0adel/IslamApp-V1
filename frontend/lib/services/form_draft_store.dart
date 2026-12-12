// frontend/lib/services/form_draft_store.dart
import 'dart:async';
import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/theme.dart';
import 'cache_partitions.dart';

// معرّفات صفحات الإدخال التي تحتفظ بمسودة كتابة
class DraftPages {
  static const sales = 'sales';
  static const saleReturn = 'sale_return';
  static const purchase = 'purchase';
  static const inventory = 'inventory';
  static const journal = 'journal';
  static const supplierSettlement = 'supplier_settlement';
  static const customerPayment = 'customer_payment';
  static const treasuryTransfer = 'treasury_transfer';
  static const stockTransfer = 'stock_transfer';
  static const coding = 'coding';
  static const employee = 'employee';
  static const attendance = 'attendance';
  static const vacation = 'vacation';
  static const companyUser = 'company_user';
  static const company = 'company';
}

// مخزن مسودات الكتابة المحلية: مفتاح واحد لكل صفحة وسجل داخل حساب المستخدم
/// Local only. One key per page and record inside the account's own partition.
/// The box is per user and company, so two accounts never share a draft.
class FormDraftStore {
  static const boxName = 'form_drafts_box';

  /// للاختبار في المعزول فقط.
  static String? ownerOverrideForTest;
  static String? companyOverrideForTest;

  // يعيد صندوق المسودات
  static Future<Box> _box() async => CachePartitions.isBoxOpen(boxName)
      ? CachePartitions.box(boxName)
      : await CachePartitions.openBox(boxName);

  // يعيد معرّف المالك الحالي
  static String? _owner() {
    if (ownerOverrideForTest != null) return ownerOverrideForTest;
    final active = CachePartitions.ownerUid;
    if (active != null && active.isNotEmpty) return active;
    try {
      return FirebaseAuth.instance.currentUser?.uid;
    } catch (_) {
      return null;
    }
  }

  // يعيد رمز الشركة الحالية
  static Future<String?> _company() async {
    if (companyOverrideForTest != null) return companyOverrideForTest;
    final active = CachePartitions.companyCode;
    if (active != null && active.isNotEmpty) return active;
    try {
      return (await SharedPreferences.getInstance()).getString('company_code');
    } catch (_) {
      return null;
    }
  }

  // يبني مفتاح المسودة
  static String keyFor({
    required String owner,
    required String company,
    required String page,
    String? record,
  }) =>
      jsonEncode([owner, company, page, record ?? '']);

  // يحفظ مسودة صفحة
  static Future<void> save({
    required String page,
    String? record,
    required Map<String, dynamic> data,
  }) async {
    if (data.isEmpty) return;
    final owner = _owner();
    final company = await _company();
    if (owner == null || owner.isEmpty || company == null || company.isEmpty) {
      return;
    }
    // مسودة لا تُفشل الصفحة أبدًا: أي خطأ تخزين يُتجاهل بهدوء
    try {
      return await CachePartitions.run(() async {
        final box = await _box();
        await box.put(
            keyFor(owner: owner, company: company, page: page, record: record),
            {
              'owner': owner,
              'company': company,
              'page': page,
              'record': record ?? '',
              'saved_at': DateTime.now().toIso8601String(),
              'data': data,
            });
      });
    } catch (_) {
      return;
    }
  }

  // يحمّل مسودة صفحة
  static Future<Map<String, dynamic>?> load({
    required String page,
    String? record,
  }) async {
    final owner = _owner();
    final company = await _company();
    if (owner == null || owner.isEmpty || company == null || company.isEmpty) {
      return null;
    }
    try {
      return await CachePartitions.run(() async {
        final box = await _box();
        final raw = box.get(keyFor(
            owner: owner, company: company, page: page, record: record));
        if (raw is! Map) return null;
        if (raw['owner'] != owner || raw['company'] != company) return null;
        final data = raw['data'];
        if (data is! Map) return null;
        return Map<String, dynamic>.from(data);
      });
    } catch (_) {
      return null;
    }
  }

  // يمسح مسودة صفحة
  static Future<void> clear({required String page, String? record}) async {
    final owner = _owner();
    final company = await _company();
    if (owner == null || owner.isEmpty || company == null || company.isEmpty) {
      return;
    }
    try {
      return await CachePartitions.run(() async {
        final box = await _box();
        await box.delete(
            keyFor(owner: owner, company: company, page: page, record: record));
      });
    } catch (_) {
      return;
    }
  }

  // يمسح مسودات صفحة بكل سجلاتها
  static Future<void> clearPage(String page) async {
    final owner = _owner();
    final company = await _company();
    if (owner == null || owner.isEmpty || company == null || company.isEmpty) {
      return;
    }
    try {
      return await CachePartitions.run(() async {
        final box = await _box();
        final target = <dynamic>[];
        for (final key in box.keys.toList()) {
          final raw = box.get(key);
          if (raw is Map &&
              raw['owner'] == owner &&
              raw['company'] == company &&
              raw['page'] == page) {
            target.add(key);
          }
        }
        if (target.isNotEmpty) await box.deleteAll(target);
      });
    } catch (_) {
      return;
    }
  }

  // يمسح كل مسودات الشركة الحالية
  static Future<void> clearCompany(String company) async {
    final owner = _owner();
    if (owner == null || owner.isEmpty) return;
    try {
      return await CachePartitions.run(() async {
        final box = await _box();
        final target = <dynamic>[];
        for (final key in box.keys.toList()) {
          final raw = box.get(key);
          if (raw is Map &&
              raw['owner'] == owner &&
              raw['company']?.toString() == company) {
            target.add(key);
          }
        }
        if (target.isNotEmpty) await box.deleteAll(target);
      });
    } catch (_) {
      return;
    }
  }

  // يمسح مسودات الحساب الحالي عند تسجيل الخروج
  static Future<void> clearForSession() async {
    final owner = _owner();
    if (owner == null || owner.isEmpty) return;
    try {
      return await CachePartitions.run(() async {
        if (!CachePartitions.isBoxOpen(boxName)) return;
        final box = CachePartitions.box(boxName);
        final target = <dynamic>[];
        for (final key in box.keys.toList()) {
          final raw = box.get(key);
          if (raw is Map && raw['owner'] == owner) target.add(key);
        }
        if (target.isNotEmpty) await box.deleteAll(target);
      });
    } catch (_) {
      return;
    }
  }
}

// جلسة مسودة لصفحة واحدة: تجمع الكتابة وتسترجع المسودة عند الطلب
class FormDraft {
  FormDraft({
    required this.pageId,
    this.recordId,
    required this.snapshot,
    required this.restore,
    this.debounce = const Duration(seconds: 1),
    this.silent = false,
    this.isMeaningful = _nonEmpty,
  });

  static bool _nonEmpty(Map<String, dynamic> d) => d.isNotEmpty;

  /// هل المسودة المحفوظة فيها كتابة حقيقية؟ غير كده تتمسح بصمت عند الفتح.
  final bool Function(Map<String, dynamic> data) isMeaningful;

  final String pageId;
  final String? recordId;
  final Map<String, dynamic> Function() snapshot;
  final Future<void> Function(Map<String, dynamic> data) restore;
  final Duration debounce;

  /// للنوافذ المنبثقة: استرجاع صامت عند الفتح، بلا شريط وبلا أي تغيير بصري.
  final bool silent;

  /// هل توجد مسودة سابقة تنتظر قرار المستخدم؟
  final ValueNotifier<bool> hasDraft = ValueNotifier(false);

  Map<String, dynamic>? _pending;
  Timer? _timer;
  final List<TextEditingController> _bound = [];
  bool _disposed = false;
  bool _applying = false;

  // يحمّل المسودة المحفوظة
  Future<void> load() async {
    Map<String, dynamic>? data;
    try {
      data = await FormDraftStore.load(page: pageId, record: recordId);
    } catch (_) {
      data = null;
    }
    if (_disposed) return;
    if (data != null) {
      bool meaningful;
      try {
        meaningful = isMeaningful(data);
      } catch (_) {
        meaningful = true;
      }
      if (!meaningful) {
        data = null;
        await FormDraftStore.clear(page: pageId, record: recordId);
        if (_disposed) return;
      }
    }
    _pending = data;
    hasDraft.value = data != null && data.isNotEmpty && !silent;
    if (silent && hasDraft.value == false && _pending != null) {
      // استرجاع فوري بلا سؤال: النافذة تُفتح على ما كُتب آخر مرة
      await applyPending();
    }
  }

  // يربط حقول النص الحالية
  void bind(List<TextEditingController> controllers) {
    for (final controller in _bound) {
      controller.removeListener(_onChanged);
    }
    _bound
      ..clear()
      ..addAll(controllers);
    for (final controller in _bound) {
      controller.addListener(_onChanged);
    }
  }

  // يستجيب لتغيّر أي حقل مربوط
  void _onChanged() {
    if (_applying) return;
    touch();
  }

  // يجدول الحفظ بعد توقف الكتابة
  void touch() {
    if (_disposed || _applying) return;
    // مسودة سابقة تنتظر قرارًا: لا تُستبدل بكتابة جديدة.
    if (hasDraft.value) return;
    _timer?.cancel();
    _timer = Timer(debounce, () => flush());
  }

  // يحفظ الآن
  Future<void> flush() async {
    _timer?.cancel();
    _timer = null;
    if (_disposed || hasDraft.value) return;
    Map<String, dynamic> data;
    try {
      data = snapshot();
    } catch (_) {
      return;
    }
    if (data.isEmpty) {
      // الصفحة فضيت: مسودة قديمة ما ينفعش تفضل معلقة
      await FormDraftStore.clear(page: pageId, record: recordId);
      return;
    }
    await FormDraftStore.save(page: pageId, record: recordId, data: data);
  }

  // كتابات المسودة اللي اتطلقت عند قفل الصفحة ولسه ماخلصتش
  static final Set<Future<void>> _inFlight = <Future<void>>{};

  /// يستنى كل كتابات المسودة المعلقة من flushNow (للتأكد إنها اتكتبت)
  static Future<void> settled() async {
    while (_inFlight.isNotEmpty) {
      await Future.wait(_inFlight.toList());
    }
  }

  void _track(Future<void> write) {
    late final Future<void> tracked;
    tracked = write.catchError((Object _) {}).whenComplete(() {
      _inFlight.remove(tracked);
    });
    _inFlight.add(tracked);
  }

  // يحفظ فورًا دون انتظار (قبل إغلاق الصفحة). الكتابة بتتتبع عشان settled()
  // يقدر يضمن إنها خلصت من غير ما نغيّر سلوك الواجهة.
  void flushNow() {
    if (_disposed || hasDraft.value) return;
    if (_timer == null) return;
    _timer!.cancel();
    _timer = null;
    Map<String, dynamic> data;
    try {
      data = snapshot();
    } catch (_) {
      return;
    }
    if (data.isEmpty) {
      _track(FormDraftStore.clear(page: pageId, record: recordId));
      return;
    }
    _track(FormDraftStore.save(page: pageId, record: recordId, data: data));
  }

  // يسترجع المسودة المعلقة
  Future<void> applyPending() async {
    final data = _pending;
    if (data == null) return;
    _applying = true;
    try {
      await restore(data);
    } catch (_) {
      // استرجاع فاشل لا يكسر الصفحة ولا يمسح المسودة
      _applying = false;
      return;
    } finally {
      _applying = false;
    }
    _pending = null;
    hasDraft.value = false;
    await FormDraftStore.clear(page: pageId, record: recordId);
  }

  // يتجاهل المسودة المعلقة
  Future<void> discard() async {
    _timer?.cancel();
    _timer = null;
    _pending = null;
    hasDraft.value = false;
    await FormDraftStore.clear(page: pageId, record: recordId);
  }

  // يمسح المسودة بعد حفظ ناجح
  Future<void> clear() async {
    _timer?.cancel();
    _timer = null;
    _pending = null;
    hasDraft.value = false;
    await FormDraftStore.clear(page: pageId, record: recordId);
  }

  // يحرّر الموارد
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    for (final controller in _bound) {
      controller.removeListener(_onChanged);
    }
    _bound.clear();
    hasDraft.dispose();
  }
}

// شريط استرجاع المسودة أعلى الصفحة
class FormDraftBar extends StatelessWidget {
  final FormDraft draft;
  final VoidCallback onResolved;

  const FormDraftBar(
      {super.key, required this.draft, required this.onResolved});

  // يبني الشريط عند وجود مسودة معلقة
  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: draft.hasDraft,
      builder: (context, visible, _) {
        if (!visible) return const SizedBox.shrink();
        final accent = AppTheme.accentFor(context);
        return Container(
          margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: accent.withValues(alpha: 0.35)),
          ),
          child: Row(
            children: [
              Icon(Icons.history, size: 18, color: accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'عندك مسودة غير محفوظة لهذه الصفحة',
                  style: TextStyle(
                    fontFamily: 'Cairo',
                    fontSize: 12,
                    color: AppTheme.textMainFor(context),
                  ),
                ),
              ),
              TextButton(
                onPressed: () async {
                  await draft.applyPending();
                  onResolved();
                },
                child: Text('استرجاع',
                    style: TextStyle(
                        fontFamily: 'Cairo',
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: accent)),
              ),
              TextButton(
                onPressed: () async {
                  await draft.discard();
                  onResolved();
                },
                child: Text('تجاهل',
                    style: TextStyle(
                        fontFamily: 'Cairo',
                        fontSize: 12,
                        color: AppTheme.textMutedFor(context))),
              ),
            ],
          ),
        );
      },
    );
  }
}
