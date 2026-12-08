// frontend/lib/services/local_session.dart
import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'passkey_platform_types.dart';

// ============================================================
// الجلسة المحلية: فتح التطبيق أوفلاين بالبصمة بعد تسجيل الخروج
// ============================================================
// بعد تسجيل الخروج مفيش جلسة Firebase، فالتطبيق محتاج هوية محلية عشان يفتح
// الكاش: مفتاح مسجّل على الجهاز + سجل آخر جلسة ناجحة (uid/شركة/وقت آخر تحقق
// سيرفر). البصمة المحلية هي اللي تفتح الجلسة دي، والتحقق بيتم على الجهاز.
// أول ما النت يرجع لازم تأكيد سيرفر كامل، وإلا الجلسة المحلية تتقفل.

// سلوك التأكيد مع السيرفر بعد رجوع الاتصال (نقطة القرار الوحيدة)
enum LocalSessionConfirmMode {
  firstUseOrFiveMinutes, // ⭐ قرار المستخدم: أول عملية سيرفر أو 5 دقايق، أيهما أسبق
  immediate, // قفل فوري أول ما الاتصال يرجع
  firstServerUse, // التأكيد عند أول عملية على السيرفر فقط
  afterFiveMinutes, // التأكيد بعد مهلة من رجوع الاتصال فقط
}

// سبب السماح أو المنع
enum OfflineOpenStatus {
  allowed, // الفتح الأوفلاين متاح
  noKey, // مفيش مفتاح مسجّل على الجهاز
  noSession, // مفيش سجل جلسة محفوظ أو مش مطابق للمفتاح
  expired, // أكتر من 30 يوم من آخر تحقق سيرفر ناجح
  noCache, // مفيش كاش محفوظ للجهاز ده
  noOfflinePermission, // صلاحية "العمل أوفلاين" مش مفعّلة للحساب
}

// سجل آخر جلسة ناجحة على الجهاز
class LocalSessionRecord {
  final String uid;
  final String email;
  final String companyCode;
  final String userName;
  final String companyName;
  final String credentialId;
  final DateTime? verifiedAt;

  const LocalSessionRecord({
    required this.uid,
    required this.email,
    required this.companyCode,
    required this.userName,
    required this.companyName,
    this.credentialId = '',
    this.verifiedAt,
  });

  // يحوّل السجل إلى JSON للتخزين
  Map<String, Object?> toJson() => {
        'uid': uid,
        'email': email,
        'company_code': companyCode,
        'user_name': userName,
        'company_name': companyName,
        'credential_id': credentialId,
        'verified_at': verifiedAt?.toIso8601String(),
      };

  // يبني السجل من JSON — يرجع null لو البيانات الأساسية ناقصة
  static LocalSessionRecord? fromJson(Map<String, Object?> json) {
    final uid = json['uid']?.toString() ?? '';
    final company = json['company_code']?.toString() ?? '';
    if (uid.isEmpty || company.isEmpty) return null;
    final at = DateTime.tryParse(json['verified_at']?.toString() ?? '');
    return LocalSessionRecord(
      uid: uid,
      email: json['email']?.toString() ?? '',
      companyCode: company,
      userName: json['user_name']?.toString() ?? '',
      companyName: json['company_name']?.toString() ?? '',
      credentialId: json['credential_id']?.toString() ?? '',
      verifiedAt: at,
    );
  }

  // ينسخ السجل بقيم محدثة
  LocalSessionRecord copyWith({DateTime? verifiedAt, String? credentialId}) =>
      LocalSessionRecord(
        uid: uid,
        email: email,
        companyCode: companyCode,
        userName: userName,
        companyName: companyName,
        credentialId: credentialId ?? this.credentialId,
        verifiedAt: verifiedAt ?? this.verifiedAt,
      );
}

// نتيجة فحص إمكانية الفتح الأوفلاين
class OfflineOpenCheck {
  final OfflineOpenStatus status;
  final LocalSessionRecord? record;
  final LocalPasskeyKey? key;

  const OfflineOpenCheck(this.status, {this.record, this.key});

  // هل الفتح الأوفلاين مسموح
  bool get allowed => status == OfflineOpenStatus.allowed;

  // رسالة عربية للمستخدم حسب سبب المنع
  String get message {
    switch (status) {
      case OfflineOpenStatus.allowed:
        return '';
      case OfflineOpenStatus.noKey:
        return 'الفتح الأوفلاين محتاج تسجيل بصمة على الجهاز ده أول مرة وأنت متصل بالإنترنت.';
      case OfflineOpenStatus.noSession:
        return 'مفيش جلسة محفوظة على الجهاز ده. سجّل الدخول مرة وأنت متصل بالإنترنت.';
      case OfflineOpenStatus.expired:
        return 'مر أكتر من 30 يوم على آخر تحقق مع السيرفر. الفتح الأوفلاين متوقف لحد ما تسجل الدخول وأنت متصل.';
      case OfflineOpenStatus.noCache:
        return 'مفيش بيانات محفوظة على الجهاز ده. محتاج اتصال بالإنترنت أول مرة.';
      case OfflineOpenStatus.noOfflinePermission:
        return 'حسابك مش مفعّل عليه صلاحية "العمل أوفلاين".';
    }
  }
}

// خطأ: جلسة محلية غير مؤكدة حاولت تكلم السيرفر
class LocalSessionUnconfirmed implements Exception {
  const LocalSessionUnconfirmed();

  @override
  String toString() => 'الجلسة المحلية محتاجة تأكيد مع السيرفر أولاً';
}

class LocalSession {
  // مفتاح تخزين سجل الجلسة
  static const String kRecordPref = 'local_session_v1';

  // ⭐ نقطة القرار الوحيدة لسلوك التأكيد بعد رجوع الاتصال.
  // الافتراضي: قرار المستخدم (7 ديسمبر 2026) — مفيش قفل فوري؛ التأكيد يتطلب
  // عند أول عملية على السيرفر أو بعد 5 دقايق من رجوع الاتصال، أيهما أسبق.
  static LocalSessionConfirmMode confirmMode =
      LocalSessionConfirmMode.firstUseOrFiveMinutes;

  // مهلة التأكيد المؤجل (قابلة للتغيير من الاختبارات فقط)
  static Duration deferredConfirmDelay = const Duration(minutes: 5);

  // مسارات التأكيد نفسها: مسموحة قبل تأكيد الجلسة (بدونها مفيش تأكيد أصلًا)
  static const Set<String> confirmPaths = {
    '/auth/passkeys/login/options',
    '/auth/passkeys/login/verify',
    '/auth/verify-user',
    '/auth/passkeys',
  };

  // أقصى مدة مسموح بها أوفلاين من آخر تحقق سيرفر ناجح
  static const Duration maxOfflineAge = Duration(days: 30);

  // الجلسة المحلية الحالية (في الذاكرة فقط — مش بتستمر بعد إعادة التحميل)
  static String? _activeUid;
  static String? _activeEmail;
  static String? _activeCompany;
  static bool _freshUnlock = false;
  static bool _confirmed = false;

  // ينادى لما تتحاول عملية سيرفر بجلسة غير مؤكدة (يرفع شاشة التأكيد)
  static void Function()? onServerAccessBlocked;

  // خطاف اختبار فقط — لا يُضبط في الإنتاج
  static DateTime Function()? debugNow;

  static DateTime _now() => (debugNow ?? DateTime.now)();

  static String? get activeUid => _activeUid;
  static String? get activeEmail => _activeEmail;
  // شركة الجلسة المحلية: مصدر الحقيقة للكاش بعد الخروج (الخروج بيمسح التفضيلات)
  static String? get activeCompanyCode => _activeCompany;
  static bool get isActive => _activeUid != null;

  // هل الجلسة مؤكدة مع السيرفر؟ (جلسة Firebase عادية = مؤكدة دائمًا)
  static bool get confirmed => !isActive || _confirmed;

  // يعتبر الجلسة مؤكدة بعد نجاح التأكيد مع السيرفر
  static void markConfirmed() {
    _confirmed = true;
  }

  // قرار التأكيد عند فحص الاتصال (أول عملية سيرفر بتتقفل في AuthHttp وترفع الشاشة)
  static bool shouldConfirmOnProbe({
    required bool reachable,
    required DateTime? onlineSince,
    required DateTime now,
    Duration? delay,
  }) {
    if (!reachable) return false;
    switch (confirmMode) {
      case LocalSessionConfirmMode.immediate:
        return true;
      case LocalSessionConfirmMode.firstServerUse:
        return false;
      case LocalSessionConfirmMode.afterFiveMinutes:
      case LocalSessionConfirmMode.firstUseOrFiveMinutes:
        if (onlineSince == null) return false;
        return now.difference(onlineSince) >= (delay ?? deferredConfirmDelay);
    }
  }

  // هل الطلب ده محجوب لأن الجلسة المحلية مش مؤكدة
  static bool blocksServerAccess(Uri url) {
    if (!isActive || _confirmed) return false;
    return !confirmPaths.contains(url.path);
  }

  // بوابة كل طلب سيرفر: مفيش أي طلب بجلسة محلية غير مؤكدة
  static void requireServerAccess(Uri url) {
    if (!blocksServerAccess(url)) return;
    final notify = onServerAccessBlocked;
    if (notify != null) {
      try {
        notify();
      } catch (_) {}
    }
    throw const LocalSessionUnconfirmed();
  }

  // معرّف المستخدم الفعلي: Firebase أولاً، وإلا الجلسة المحلية.
  // أونلاين النتيجة زي FirebaseAuth.currentUser?.uid بالحرف.
  static String? sessionUidSync() {
    try {
      final uid = FirebaseAuth.instance.currentUser?.uid;
      if (uid != null && uid.isNotEmpty) return uid;
    } catch (_) {}
    return _activeUid;
  }

  // بريد المستخدم الفعلي بنفس المنطق
  static String? sessionEmailSync() {
    try {
      final email = FirebaseAuth.instance.currentUser?.email;
      if (email != null && email.isNotEmpty) return email;
    } catch (_) {}
    return _activeEmail;
  }

  // يقرأ سجل آخر جلسة من الجهاز
  static Future<LocalSessionRecord?> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(kRecordPref);
    if (raw == null || raw.isEmpty) return null;
    try {
      final json = jsonDecode(raw);
      if (json is! Map) return null;
      return LocalSessionRecord.fromJson(Map<String, Object?>.from(json));
    } catch (_) {
      return null;
    }
  }

  // يحفظ السجل
  static Future<void> save(LocalSessionRecord record) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(kRecordPref, jsonEncode(record.toJson()));
  }

  // يمسح السجل من الجهاز
  static Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(kRecordPref);
  }

  // يسجّل جلسة ناجحة (بعد دخول أونلاين): الهوية + وقت آخر تحقق سيرفر
  static Future<void> captureFromCurrentLogin({
    required String uid,
    String? credentialId,
  }) async {
    if (uid.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final company = prefs.getString('company_code') ?? '';
      if (company.isEmpty) return;
      final previous = await load();
      await save(LocalSessionRecord(
        uid: uid,
        email: prefs.getString('user_email') ?? '',
        companyCode: company,
        userName: prefs.getString('user_name') ?? '',
        companyName: prefs.getString('company_name') ?? '',
        credentialId: credentialId ?? previous?.credentialId ?? '',
        verifiedAt: _now(),
      ));
    } catch (_) {}
  }

  // يحدّث وقت آخر تحقق سيرفر ناجح
  static Future<void> markServerVerifiedNow() async {
    try {
      final rec = await load();
      if (rec == null) return;
      await save(rec.copyWith(verifiedAt: _now()));
    } catch (_) {}
  }

  // يفحص إمكانية الفتح الأوفلاين (بدون أي نداء شبكة)
  static OfflineOpenCheck evaluate({
    required LocalPasskeyKey? key,
    required LocalSessionRecord? record,
    required bool boxesExist,
    required bool offlineAllowed,
  }) {
    if (key == null || key.credentialIdB64.isEmpty) {
      return const OfflineOpenCheck(OfflineOpenStatus.noKey);
    }
    if (record == null || record.uid.isEmpty || record.companyCode.isEmpty) {
      return OfflineOpenCheck(OfflineOpenStatus.noSession, key: key);
    }
    if (key.uid.isNotEmpty && record.uid != key.uid) {
      return OfflineOpenCheck(OfflineOpenStatus.noSession,
          record: record, key: key);
    }
    final at = record.verifiedAt;
    if (at == null || _now().difference(at) > maxOfflineAge) {
      return OfflineOpenCheck(OfflineOpenStatus.expired,
          record: record, key: key);
    }
    if (!boxesExist) {
      return OfflineOpenCheck(OfflineOpenStatus.noCache,
          record: record, key: key);
    }
    if (!offlineAllowed) {
      return OfflineOpenCheck(OfflineOpenStatus.noOfflinePermission,
          record: record, key: key);
    }
    return OfflineOpenCheck(OfflineOpenStatus.allowed,
        record: record, key: key);
  }

  // يبدأ الجلسة المحلية (بعد نجاح التحقق المحلي بالبصمة)
  static Future<void> start(LocalSessionRecord record) async {
    _activeUid = record.uid;
    _activeEmail = record.email;
    _activeCompany = record.companyCode;
    _freshUnlock = true;
    _confirmed = false;
    await _restoreIdentityPrefs(record);
  }

  // يرجّع هوية الجلسة المحلية للتفضيلات
  // الخروج بيمسح company_code/user_name/company_name/user_email، والسجل هو
  // المصدر اللي بترجع منه، عشان باقي الشاشات تلاقي شركتها واسمها.
  static Future<void> _restoreIdentityPrefs(LocalSessionRecord record) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (record.companyCode.isNotEmpty) {
        await prefs.setString('company_code', record.companyCode);
      }
      if (record.userName.isNotEmpty) {
        await prefs.setString('user_name', record.userName);
      }
      if (record.companyName.isNotEmpty) {
        await prefs.setString('company_name', record.companyName);
      }
      if (record.email.isNotEmpty) {
        await prefs.setString('user_email', record.email);
      }
    } catch (_) {}
  }

  // ينهي الجلسة المحلية
  static Future<void> end({bool clearRecord = true}) async {
    _activeUid = null;
    _activeEmail = null;
    _activeCompany = null;
    _freshUnlock = false;
    _confirmed = false;
    onServerAccessBlocked = null;
    if (clearRecord) await clear();
  }

  // يستهلك علم "فتحنا البصمة للتو" عشان البوابة ما تسألش مرتين في نفس الفتحة
  static bool consumeFreshUnlock() {
    if (!_freshUnlock) return false;
    _freshUnlock = false;
    return true;
  }
}
