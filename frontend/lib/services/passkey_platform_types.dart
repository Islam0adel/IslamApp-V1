// frontend/lib/services/passkey_platform_types.dart
import 'dart:convert';
import 'dart:typed_data';

// ============================================================
// أنواع مشتركة لطبقة مفاتيح الدخول (تعمل على كل المنصات)
// ============================================================

// نتيجة إنشاء مفتاح جديد من المتصفح (attestation)
class PasskeyAttestation {
  final String credentialIdB64;
  final String clientDataJsonB64;
  final String attestationObjectB64;
  final List<String> transports;

  const PasskeyAttestation({
    required this.credentialIdB64,
    required this.clientDataJsonB64,
    required this.attestationObjectB64,
    this.transports = const [],
  });
}

// نتيجة طلب الدخول بمفتاح من المتصفح (assertion)
class PasskeyAssertion {
  final String credentialIdB64;
  final String clientDataJsonB64;
  final String authenticatorDataB64;
  final String signatureB64;
  final String? userHandleB64;

  const PasskeyAssertion({
    required this.credentialIdB64,
    required this.clientDataJsonB64,
    required this.authenticatorDataB64,
    required this.signatureB64,
    this.userHandleB64,
  });
}

// خطأ آتٍ من المتصفح أثناء عملية مفتاح (DOMException)
class PasskeyPlatformException implements Exception {
  // اسم الاستثناء في المتصفح (مثل NotAllowedError أو SecurityError)
  final String name;
  final String message;

  const PasskeyPlatformException(this.name, [this.message = '']);

  // المستخدم ألغى النافذة أو المتصفح رفض التشغيل بدون إيماءة مستخدم
  bool get isCancelOrGesture =>
      name == 'NotAllowedError' || name == 'AbortError';

  // المتصفح أو النطاق لا يدعم العملية (يشمل رفض النطاق في المتصفحات القديمة)
  bool get isUnsupported =>
      name == 'NotSupportedError' || name == 'SecurityError';

  @override
  String toString() => message.isEmpty
      ? 'PasskeyPlatformException($name)'
      : 'PasskeyPlatformException($name): $message';
}

// يفك ترميز base64url (بمساواة أو بدونها)
Uint8List passkeyB64urlDecode(String value) {
  var normalized = value.replaceAll('-', '+').replaceAll('_', '/');
  while (normalized.length % 4 != 0) {
    normalized += '=';
  }
  return base64Decode(normalized);
}

// يرمّز بايتات إلى base64url بدون مساواة
String passkeyB64urlEncode(List<int> bytes) =>
    base64UrlEncode(bytes).replaceAll('=', '');

// ============================================================
// مفتاح محلي للبوابة الأوفلاين
// ============================================================

// مفتاح عام محفوظ على الجهاز للتحقق من البصمة بدون سيرفر
class LocalPasskeyKey {
  final String credentialIdB64; // معرّف الاعتماد على الجهاز
  final String rpId; // النطاق المسجّل عليه المفتاح
  final String uid; // صاحب المفتاح (uid)
  final String xB64; // إحداثي المفتاح العام (EC P-256)
  final String yB64;
  final int alg; // -7 = ES256
  final String? deviceLabel;

  const LocalPasskeyKey({
    required this.credentialIdB64,
    required this.rpId,
    required this.uid,
    required this.xB64,
    required this.yB64,
    this.alg = -7,
    this.deviceLabel,
  });

  Map<String, Object?> toJson() => {
        'credential_id': credentialIdB64,
        'rp_id': rpId,
        'uid': uid,
        'x': xB64,
        'y': yB64,
        'alg': alg,
        if (deviceLabel != null) 'device_label': deviceLabel,
      };

  // يبني المفتاح من JSON — يرجع null لو البيانات ناقصة
  static LocalPasskeyKey? fromJson(Map<String, Object?> json) {
    final id = json['credential_id']?.toString() ?? '';
    final rp = json['rp_id']?.toString() ?? '';
    final uid = json['uid']?.toString() ?? '';
    final x = json['x']?.toString() ?? '';
    final y = json['y']?.toString() ?? '';
    if (id.isEmpty || rp.isEmpty || x.isEmpty || y.isEmpty) return null;
    return LocalPasskeyKey(
      credentialIdB64: id,
      rpId: rp,
      uid: uid,
      xB64: x,
      yB64: y,
      alg: int.tryParse(json['alg']?.toString() ?? '-7') ?? -7,
      deviceLabel: json['device_label']?.toString(),
    );
  }
}

// نتيجة فتح البوابة المحلية
enum LocalUnlockStatus {
  unlocked, // نجح التحقق المحلي
  noKey, // مفيش مفتاح محفوظ على الجهاز
  wrongKey, // مفتاح تاني اتقدّم أو تحقق فشل
  cancelled, // المستخدم قفل النافذة
  tooManyFailures, // تعدّى عدد المحاولات → دخول كامل
  unsupported, // المتصفح مش داعم
  error, // خطأ غير متوقع
}

class LocalUnlockResult {
  final LocalUnlockStatus status;
  final int failures;
  final String? message;

  const LocalUnlockResult(this.status, {this.failures = 0, this.message});
}
