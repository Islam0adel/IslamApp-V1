// frontend/lib/services/passkey_platform_stub.dart
import 'passkey_platform_types.dart';

// نسخة المنصات غير الداعمة (غير الويب): لا مفاتيح دخول

// هل المنصة تدعم مفاتيح الدخول
bool passkeyPlatformSupported() => false;

// هل يوجد مستوثق منصة (بصمة/وجه/قفل شاشة) على الجهاز
Future<bool> passkeyPlatformAuthenticatorAvailable() async => false;

// هل المنصة تدعم conditional UI (إكمال تلقائي للمفاتيح على الخانات)
Future<bool> passkeyConditionalMediationAvailable() async => false;

// ينشئ مفتاحًا جديدًا عبر المتصفح
Future<PasskeyAttestation> platformCreatePasskey(
        Map<String, Object?> publicKeyOptions) =>
    Future.error(const PasskeyPlatformException('NotSupportedError'));

// يطلب الدخول بمفتاح مسجل عبر المتصفح (نافذة منبثقة)
Future<PasskeyAssertion> platformGetPasskey(
        Map<String, Object?> publicKeyOptions) =>
    Future.error(const PasskeyPlatformException('NotSupportedError'));

// يطلب الدخول بمفتاح عبر conditional UI (قائمة الإكمال التلقائي)
Future<PasskeyAssertion> platformGetPasskeyConditional(
        Map<String, Object?> publicKeyOptions) =>
    Future.error(const PasskeyPlatformException('NotSupportedError'));

// يوقف أي طلب conditional شغال
void platformAbortConditional() {}


// ============================================================
// البوابة المحلية (غير مدعومة خارج الويب)
// ============================================================

// تحدي عشوائي محلي
String passkeyPlatformRandomChallenge() =>
    throw const PasskeyPlatformException('NotSupportedError');

// أصل الصفحة الحالي
String passkeyPlatformOrigin() => '';

// تحقق محلي من assertion بمفتاح عام مخزّن (غير مدعوم خارج الويب)
Future<bool> passkeyPlatformVerifyLocal({
  required String challengeB64,
  required String rpId,
  required String origin,
  required String credentialIdB64,
  required String xB64,
  required String yB64,
  required PasskeyAssertion assertion,
}) async =>
    false;
