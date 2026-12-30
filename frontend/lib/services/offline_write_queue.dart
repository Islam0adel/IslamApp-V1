// frontend/lib/services/offline_write_queue.dart
// نواة طابور الكتابة العامة — نمط صفحة الحضور معمّم:
// حفظ محلي فوري + رفع خلفية + ضمان عدم التكرار + تقارب عند عودة الاتصال.
// كل قسم له صندوق معلّقات مستقل ('<section>_pending_box').
//
// ضمانات النواة (منسوبة للأنماط المُثبتة في hr_service و commercial_service):
//  - الحذف يكتسح أي حفظ معلّق لنفس المفتاح (قاعدته: الحذف يكسب).
//  - رفع أحادي التسلسل لكل مفتاح (lanes) + أحادي لكل قسم — لا حفظ مزدوج.
//  - لا يُحذف المعلَّق إلا إن كان بمحتواه الذي رُفع (لقطة مطابقة).
//  - رفض الخادم (4xx/409) يعلّم العملية blocked_conflict + سبب نصي — تظهر في شاشة الرفض.
//  - أخطاء الشبكة تبقي العملية لإعادة المحاولة عند عودة الاتصال.

import 'dart:async';
import 'dart:convert';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:universal_html/html.dart' as html;
import 'cache_partitions.dart';
import 'connectivity_state.dart';
import 'permissions_service.dart';

/// نتيجة محاولة رفع عملية واحدة
class QueueUploadResult {
  final bool ok;
  final bool retryable; // true = خطأ شبكة/خادم مؤقت؛ false = رفض نهائي (4xx)
  final String? error;  // سبب نصي صالح للعرض
  /// true = الخادم رد بخطأ مؤقت (5xx/408/429): نُبطّئ المحاولات.
  /// false = مشكلة شبكة عند الجهاز: نعيد فورًا عند أول اتصال.
  final bool serverSide;
  const QueueUploadResult.ok()
      : ok = true,
        retryable = false,
        error = null,
        serverSide = false;
  const QueueUploadResult.retry(this.error, {this.serverSide = false})
      : ok = false,
        retryable = true;
  const QueueUploadResult.rejected(this.error)
      : ok = false,
        retryable = false,
        serverSide = false;
}

/// موائم القسم: كيف تُرفع عملية وتُطبَّق إجابتها محليًا
abstract class QueueSectionAdapter {
  String get section;
  String get boxName => '${section}_pending_box';

  /// يرفع العملية للخادم. عند النجاح يطبّق الإيصال (serial/doc_id/updated_at)
  /// على الكاش المحلي للقسم قبل العودة. لا يرمي — يعيد QueueUploadResult.
  Future<QueueUploadResult> upload(Map<String, dynamic> op);

  /// نداء اختياري بعد رفض نهائي (4xx): الأقسام اللي بتعمل حذفًا
  /// متفائلًا (بتخفي الصف محليًا قبل تأكيد الخادم) بترجّع صفها هنا
  /// عشان ما يفضلش مخفي وموجود على الخادم. الافتراضي: لا شيء.
  Future<void> onRejected(String key, Map<String, dynamic> op) async {}
}

class OfflineWriteQueue {
  OfflineWriteQueue._();
  static final OfflineWriteQueue instance = OfflineWriteQueue._();

  final Map<String, Future<void>> _keyLanes = {};
  final Set<String> _sectionFlights = {};

  /// زر «إعادة رفع» اليدوي يتجاوز تباعد المحاولات لدورة دفع واحدة.
  bool forceNextDrain = false;

  /// للاختبار فقط: يحقن هوية المستخدم بدل FirebaseAuth
  static String Function()? uidOverrideForTest;

  static String get _currentUid =>
      uidOverrideForTest?.call() ??
      FirebaseAuth.instance.currentUser?.uid ??
      '';

  // ---------------- إدراج ----------------

  /// يدرج/يحدّث عملية حفظ معلقة. آخر حفظ يكسب لنفس المفتاح.
  Future<void> enqueueSave(
    QueueSectionAdapter adapter, {
    required String key,
    required String companyCode,
    required Map<String, dynamic> data,
  }) async {
    return CachePartitions.run(() async {
      final box = CachePartitions.box(adapter.boxName);
      final existing = box.get(key);
      final revision = existing is Map
          ? ((existing['revision'] as num?)?.toInt() ?? 0) + 1
          : 1;
      await box.put(key, {
        'action': 'save',
        'data': data,
        'company_code': companyCode,
        'user_uid': _currentUid,
        'revision': revision,
        'enqueued_at': DateTime.now().toUtc().toIso8601String(),
        'blocked_conflict': false,
        'discarded': false,
      }..remove('last_error'));
    });
  }

  /// يدرج حذفًا معلقًا — يكتسح أي حفظ معلّق لنفس المفتاح (الحذف يكسب).
  /// [data] اختياري: حمولة السجل المطلوب حذفه (تحتاجها الأقسام التي تعكس
  /// أثرًا محليًا مثل الخزينة، أو التي ترسل نسخة السجل للخادم).
  Future<void> enqueueDelete(
    QueueSectionAdapter adapter, {
    required String key,
    required String companyCode,
    Map<String, dynamic>? data,
  }) async {
    return CachePartitions.run(() async {
      final box = CachePartitions.box(adapter.boxName);
      await box.put(key, {
        'action': 'delete',
        'data': {'doc_id': key, ...?data},
        'company_code': companyCode,
        'user_uid': _currentUid,
        'revision': 1,
        'enqueued_at': DateTime.now().toUtc().toIso8601String(),
        'blocked_conflict': false,
        'discarded': false,
      });
    });
  }

  /// هل يوجد رفع جارٍ الآن؟ (يستخدمه مؤشر الرفع في الواجهة)
  bool get isBusy => _sectionFlights.isNotEmpty || _keyLanes.isNotEmpty;

  // ---------------- استعلامات للواجهة ----------------

  int pendingCount(QueueSectionAdapter adapter, String companyCode) {
    final box = CachePartitions.box(adapter.boxName);
    int n = 0;
    for (final k in box.keys) {
      final raw = box.get(k);
      if (raw is Map &&
          raw['discarded'] != true &&
          raw['company_code']?.toString() == companyCode) {
        n++;
      }
    }
    return n;
  }

  /// يعيد محاولة عملية مرفوضة كما هي: يشيل علامة الرفض والسبب ويرفع دورتها.
  /// الرفض التالي (لو لسه) هيرجعها للشاشة بسبب جديد. الصلاحية بتتراجع قبل الرفع.
  Future<void> retryRejected(QueueSectionAdapter adapter, String key) async {
    return CachePartitions.run(() async {
      final box = CachePartitions.box(adapter.boxName);
      final raw = box.get(key);
      if (raw is! Map) return;
      if (raw['blocked_conflict'] != true) return;
      final next = Map<String, dynamic>.from(raw)
        ..['blocked_conflict'] = false
        ..['revision'] = ((raw['revision'] as num?)?.toInt() ?? 0) + 1
        ..remove('last_error')
        ..remove('attempts')
        ..remove('next_attempt_at');
      await box.put(key, next);
    });
  }

  /// العمليات المرفوضة (blocked_conflict) — تغذي شاشة الرفض
  List<Map<String, dynamic>> rejectedOps(
      QueueSectionAdapter adapter, String companyCode) {
    final box = CachePartitions.box(adapter.boxName);
    final out = <Map<String, dynamic>>[];
    for (final k in box.keys) {
      final raw = box.get(k);
      if (raw is Map &&
          raw['blocked_conflict'] == true &&
          raw['discarded'] != true &&
          raw['company_code']?.toString() == companyCode) {
        out.add({...Map<String, dynamic>.from(raw), '_key': k.toString()});
      }
    }
    return out;
  }

  /// يسقط عملية مرفوضة (قرار المستخدم: تجاهل) — لا تُرفع أبدًا بعدها
  Future<void> discard(QueueSectionAdapter adapter, String key) async {
    return CachePartitions.run(() async {
      final box = CachePartitions.box(adapter.boxName);
      final raw = box.get(key);
      if (raw is Map) {
        await box.put(key, {...Map<String, dynamic>.from(raw), 'discarded': true});
      }
    });
  }

  // ---------------- الدفع ----------------

  bool _mayUpload(Map op) {
    final uid = _currentUid;
    return uid.isNotEmpty &&
        op['user_uid'] == uid &&
        op['discarded'] != true &&
        op['blocked_conflict'] != true;
  }

  /// تباعد المحاولات بعد فشل مؤقت: ١،٢،٣،٤ ثم ٥ دقائق كحد أقصى.
  static int _backoffMinutes(int attempts) {
    if (attempts <= 0) return 0;
    return attempts < 5 ? attempts : 5;
  }

  /// هل العملية في فترة تباعد بعد فشل مؤقت؟ (لا تُحذف أبدًا — تتأجل فقط)
  bool _inBackoff(Map op) {
    final raw = op['next_attempt_at']?.toString();
    if (raw == null || raw.isEmpty) return false;
    final at = DateTime.tryParse(raw);
    if (at == null) return false;
    return at.toUtc().isAfter(DateTime.now().toUtc());
  }

  /// يدفع كل معلّقات قسم (أو شركة واحدة داخله). أحادي التسلسل لكل قسم.
  Future<void> syncPending(QueueSectionAdapter adapter,
      [String? companyCode]) async {
    if (_sectionFlights.contains(adapter.section)) return;
    final force = forceNextDrain;
    forceNextDrain = false;
    _sectionFlights.add(adapter.section);
    try {
      await CachePartitions.run(() async {
        if (!CachePartitions.isBoxOpen(adapter.boxName)) return;
        final box = CachePartitions.box(adapter.boxName);
        final keys = box.keys
            .map((k) => k.toString())
            .where((k) {
              if (companyCode == null) return true;
              final raw = box.get(k);
              return raw is Map &&
                  raw['company_code']?.toString() == companyCode;
            })
            .toList()
          ..sort(); // ترتيب ثابت = FIFO تقريبي
        for (final key in keys) {
          final raw = box.get(key);
          if (raw is! Map) continue;
          final op = Map<String, dynamic>.from(raw);
          if ((op['user_uid']?.toString() ?? '').isEmpty) {
            if (op['ownership_unverified'] != true) {
              op['ownership_unverified'] = true;
              await box.put(key, op);
            }
            continue;
          }
          if (!_mayUpload(op)) continue;
          if (!force && _inBackoff(op)) continue;
          await _lane(adapter.section, key, () => _pushOne(adapter, key, op));
        }
      });
    } finally {
      _sectionFlights.remove(adapter.section);
    }
  }

  Future<T> _lane<T>(String section, String key, Future<T> Function() work) {
    final laneKey = '$section|$key';
    final previous = _keyLanes[laneKey] ?? Future<void>.value();
    final done = Completer<void>();
    _keyLanes[laneKey] = done.future;
    return previous.then((_) => work()).whenComplete(() {
      done.complete();
      if (identical(_keyLanes[laneKey], done.future)) {
        _keyLanes.remove(laneKey);
      }
    });
  }

  Future<void> _pushOne(
      QueueSectionAdapter adapter, String key, Map<String, dynamic> expected) async {
    final box = CachePartitions.box(adapter.boxName);
    // تحقق أن المحتوى ما زال كما التقطناه (تعديل أثناء الطيران يلغي هذي المحاولة)
    final raw = box.get(key);
    if (raw is! Map || jsonEncode(raw) != jsonEncode(expected)) return;
    final op = Map<String, dynamic>.from(raw);
    if (!_mayUpload(op)) return;

    final result = await adapter.upload(op);

    // دليل اتصال فعلي من نتيجة الرفع (مش من المتصفح)
    if (result.ok || !result.retryable) {
      ConnectivityState.markOnline();
    } else {
      ConnectivityState.markOffline();
    }

    // أعد القراءة: رفض/تعديل/سحب حدث أثناء الرفع يبقى هو المرجع
    final latest = box.get(key);
    if (latest is! Map) return;
    if (jsonEncode(latest) != jsonEncode(expected)) return;

    if (result.ok) {
      await box.delete(key);
    } else if (!result.retryable) {
      await box.put(key, {
        ...Map<String, dynamic>.from(latest),
        'blocked_conflict': true,
        'last_error': result.error ?? 'رفض الخادم العملية',
        'attempts': ((latest['attempts'] as num?)?.toInt() ?? 0) + 1,
      }..remove('next_attempt_at'));
      // رفض نهائي: القسم بيرجّع صفه المحلي لو كان عمل حذفًا متفائلًا
      try {
        await adapter.onRejected(key, op);
      } catch (_) {}
    } else {
      // خطأ مؤقت: العملية تفضل للدفعة القادمة (ما بتتحذفش أبدًا)،
      // بس بنسجّل سبب آخر فشل وعدد المحاولات ونباعد المحاولات.
      final attempts = ((latest['attempts'] as num?)?.toInt() ?? 0) + 1;
      final next = <String, dynamic>{
        ...Map<String, dynamic>.from(latest),
        'attempts': attempts,
        'last_error': result.error ?? 'تعذر رفع العملية',
        'last_attempt_at': DateTime.now().toUtc().toIso8601String(),
      };
      if (result.serverSide) {
        // خطأ من الخادم: نباعد المحاولات. مشكلة شبكة عند الجهاز ما
        // بتتباعدش — أول ما الاتصال يرجع بنرفع فورًا.
        next['next_attempt_at'] = DateTime.now()
            .toUtc()
            .add(Duration(minutes: _backoffMinutes(attempts)))
            .toIso8601String();
      } else {
        next.remove('next_attempt_at');
      }
      await box.put(key, next);
    }
  }
}

/// رسالة موحّدة لرفض الكتابة أوفلاين بدون صلاحية
const offlineWriteDeniedMessage =
    'الكتابة بدون اتصال غير مسموحة لحسابك. اتصل بالإنترنت، أو اطلب من الأدمن تفعيل صلاحية "العمل أوفلاين".';

/// بوابة الكتابة أوفلاين: بدون صلاحية "العمل أوفلاين" لا يُسجَّل أي شيء محليًا.
/// الحكم على الاتصال من محاولة فعلية (ConnectivityState)، مش من navigator.onLine:
/// مستخدم عنده الصلاحية يمر فورًا بدون أي فحص شبكة.
Future<void> requireOfflineWritePermission() async {
  if (PermissionsService().canWorkOffline) return;
  if (await ConnectivityState.reachable()) return; // متصل فعلاً: السلوك القديم
  throw offlineWriteDeniedMessage;
}

/// فحص الاتصال المسبق للعمليات المنتظِرة (قراره: تبقى تنتظر الخادم):
/// true = يوجد شبكة. ملاحظة: يكشف "لا شبكة" ولا يكشف "شبكة بلا إنترنت فعلي".
bool connectivityLooksOnline() {
  if (!kIsWeb) return true;
  try {
    return html.window.navigator.onLine ?? true;
  } catch (_) {
    return true;
  }
}

/// رسالة عربية موحّدة لفشل/انقطاع الاتصال — لا استثناءات خام أمام المستخدم
String friendlyConnectivityError(Object e) {
  final s = e.toString();
  if (s.contains('SocketException') ||
      s.contains('Failed host lookup') ||
      s.contains('NetworkError') ||
      s.contains('ClientException') ||
      s.contains('TimeoutException')) {
    return 'تعذّر الوصول للخادم. تحقق من الاتصال بالإنترنت ثم أعد المحاولة.';
  }
  return 'حدث خطأ غير متوقع. أعد المحاولة.';
}
