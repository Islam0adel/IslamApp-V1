// frontend/lib/services/passkey_service.dart
import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../core/constants.dart';
import 'auth_http.dart';
import 'local_session.dart';
import 'passkey_platform.dart';
import 'passkey_platform_types.dart';

// خطأ دخول بمفتاح: الرسالة للمستخدم + هل السيرفر رفض المفتاح (مش مشكلة شبكة)
class PasskeyAuthException implements Exception {
  final String message;
  final bool rejected;

  const PasskeyAuthException(this.message, {this.rejected = false});

  @override
  String toString() => message;
}

// مفتاح دخول مسجل كما يرجعه الباك إند
class PasskeyInfo {
  final String id;
  final String credentialIdB64;
  final String deviceLabel;
  final String rpId;
  final String? publicKeyX;
  final String? publicKeyY;
  final DateTime? createdAt;
  final DateTime? lastUsedAt;

  const PasskeyInfo({
    required this.id,
    required this.deviceLabel,
    required this.rpId,
    this.credentialIdB64 = '',
    this.publicKeyX,
    this.publicKeyY,
    this.createdAt,
    this.lastUsedAt,
  });

  // يبني الكائن من استجابة الباك إند
  factory PasskeyInfo.fromJson(Map<String, dynamic> json) {
    DateTime? parse(dynamic value) => value is String && value.isNotEmpty
        ? DateTime.tryParse(value)?.toLocal()
        : null;
    final pub = json['public_key'];
    return PasskeyInfo(
      id: json['id']?.toString() ?? '',
      credentialIdB64: json['credential_id']?.toString() ?? '',
      deviceLabel: json['device_label']?.toString() ?? 'جهاز',
      rpId: json['rp_id']?.toString() ?? '',
      publicKeyX: pub is Map ? pub['x']?.toString() : null,
      publicKeyY: pub is Map ? pub['y']?.toString() : null,
      createdAt: parse(json['created_at']),
      lastUsedAt: parse(json['last_used_at']),
    );
  }
}

// خدمة مفاتيح الدخول (البصمة): التسجيل والدخول والإدارة — كل العمليات عبر الباك إند
class PasskeyService {
  // علم محلي: الجهاز ده عليه مفتاح مسجل (يحل محل "تذكرني")
  static const String kAvailabilityFlag = 'passkey_available';

  // علم تنظيف بيانات "تذكرني" القديمة (مرة واحدة)
  static const String kLegacyCleanupFlag = 'legacy_creds_cleanup_v1';

  // ⭐ البوابة المحلية: مفتاح عام محفوظ على الجهاز + عدّاد المحاولات الفاشلة
  static const String kLocalKeyPref = 'passkey_local_key';
  static const String kLocalFailPref = 'passkey_local_fail_count';
  static const int kMaxLocalFailures = 5;

  final String baseUrl = ApiConstants.baseUrl;

  // خطافات للاختبارات فقط — لا تُضبط في الإنتاج
  static bool? debugSupported;
  static Future<PasskeyAttestation> Function(Map<String, Object?> options)?
      debugCreate;
  static Future<PasskeyAssertion> Function(Map<String, Object?> options)?
      debugGet;
  static Future<PasskeyAssertion> Function(Map<String, Object?> options)?
      debugGetConditional;
  static Future<bool> Function()? debugAuthenticatorAvailable;
  static Future<bool> Function()? debugConditionalAvailable;
  static Future<UserCredential> Function(String token)? debugSignIn;
  // خطاف اختبار فقط: نتيجة الفتح المحلي بدون متصفح
  static Future<LocalUnlockResult> Function()? debugUnlockLocal;

  // هل المتصفح يدعم مفاتيح الدخول
  bool get isSupported => debugSupported ?? passkeyPlatformSupported();

  // هل يوجد مستوثق منصة على الجهاز (بصمة/وجه/قفل شاشة)
  Future<bool> platformAuthenticatorAvailable() {
    final hook = debugAuthenticatorAvailable;
    if (hook != null) return hook();
    return passkeyPlatformAuthenticatorAvailable();
  }

  // هل المتصفح يدعم conditional UI (إكمال تلقائي للمفاتيح على خانة المعرّف)
  Future<bool> conditionalMediationAvailable() {
    final hook = debugConditionalAvailable;
    if (hook != null) return hook();
    return passkeyConditionalMediationAvailable();
  }

  // يوقف أي طلب conditional UI شغال
  void abortConditional() => platformAbortConditional();

  // هل سُجّل مفتاح على الجهاز ده من قبل
  Future<bool> hasLocalPasskey() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(kAvailabilityFlag) ?? false;
  }

  // يحدّث العلم المحلي لوجود مفتاح على الجهاز
  Future<void> setLocalPasskey(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    if (value) {
      await prefs.setBool(kAvailabilityFlag, true);
    } else {
      await prefs.remove(kAvailabilityFlag);
    }
  }

  // تنظيف لمرة واحدة: يزيل بيانات "تذكرني" القديمة بعد استبدالها بمفاتيح الدخول
  static Future<void> oneTimeLegacyCleanup() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(kLegacyCleanupFlag) ?? false) return;
    await prefs.remove('saved_password');
    await prefs.remove('saved_email');
    await prefs.remove('remember_me');
    await prefs.setBool(kLegacyCleanupFlag, true);
  }

  Map<String, String> get _jsonHeaders =>
      const {'Content-Type': 'application/json'};

  // يستخرج رسالة الخطأ من استجابة الباك إند
  String _detail(http.Response response, String fallback) {
    try {
      final body = jsonDecode(response.body);
      if (body is Map && body['detail'] != null) {
        return body['detail'].toString();
      }
    } catch (_) {}
    return fallback;
  }

  // ============ تسجيل مفتاح جديد (يتطلب دخولًا) ============
  Future<PasskeyInfo> register({String? deviceLabel}) async {
    final optionsResp = await AuthHttp.post(
      Uri.parse('$baseUrl/auth/passkeys/register/options'),
      headers: _jsonHeaders,
    );
    if (optionsResp.statusCode != 200) {
      throw _detail(optionsResp, 'تعذر بدء تسجيل المفتاح');
    }
    final options = jsonDecode(optionsResp.body) as Map<String, dynamic>;

    final create = debugCreate ?? platformCreatePasskey;
    final attestation = await create(options);

    final verifyResp = await AuthHttp.post(
      Uri.parse('$baseUrl/auth/passkeys/register/verify'),
      headers: _jsonHeaders,
      body: jsonEncode({
        'client_data_json': attestation.clientDataJsonB64,
        'attestation_object': attestation.attestationObjectB64,
        if (deviceLabel != null && deviceLabel.trim().isNotEmpty)
          'device_label': deviceLabel.trim(),
        'transports': attestation.transports,
      }),
    );
    if (verifyResp.statusCode == 200) {
      await setLocalPasskey(true);
      final body = jsonDecode(verifyResp.body) as Map<String, dynamic>;
      final info = PasskeyInfo.fromJson(
          Map<String, dynamic>.from(body['passkey'] as Map? ?? const {}));
      // ⭐ يخزّن المفتاح العام محليًا عشان البوابة تشتغل أوفلاين
      if (info.publicKeyX != null && info.publicKeyY != null) {
        await saveLocalKey(LocalPasskeyKey(
          credentialIdB64: attestation.credentialIdB64,
          rpId: info.rpId,
          uid: FirebaseAuth.instance.currentUser?.uid ?? '',
          xB64: info.publicKeyX!,
          yB64: info.publicKeyY!,
          deviceLabel: info.deviceLabel,
        ));
      }
      // ⭐ يسجّل وقت آخر تحقق سيرفر مع المفتاح الجديد (مدة الفتح الأوفلاين)
      await LocalSession.captureFromCurrentLogin(
        uid: FirebaseAuth.instance.currentUser?.uid ?? '',
        credentialId: attestation.credentialIdB64,
      );
      return info;
    }
    if (verifyResp.statusCode == 409) {
      throw 'هذا المفتاح مسجل بالفعل على هذا الجهاز';
    }
    throw _detail(verifyResp, 'تعذر تسجيل المفتاح');
  }
  // ============ الدخول بمفتاح مسجل ============

  // يبدأ جلسة دخول بمفتاح: يجلب التحدي من الباك إند (بدون تسجيل دخول)
  Future<Map<String, Object?>> beginLogin() async {
    final optionsResp = await AuthHttp.post(
      Uri.parse('$baseUrl/auth/passkeys/login/options'),
      headers: _jsonHeaders,
    );
    if (optionsResp.statusCode == 429) {
      throw const PasskeyAuthException('محاولات كثيرة، حاول بعد دقائق');
    }
    if (optionsResp.statusCode != 200) {
      throw PasskeyAuthException(_detail(optionsResp, 'تعذر بدء الدخول بالمفتاح'),
          rejected: optionsResp.statusCode == 400 ||
              optionsResp.statusCode == 401 ||
              optionsResp.statusCode == 403);
    }
    return jsonDecode(optionsResp.body) as Map<String, dynamic>;
  }

  // يطلب المفتاح من المتصفح بنافذة منبثقة (زر)
  Future<PasskeyAssertion> getModal(Map<String, Object?> options) {
    final get = debugGet ?? platformGetPasskey;
    return get(options);
  }

  // يطلب المفتاح عبر conditional UI (قائمة إكمال تلقائي على خانة المعرّف)
  Future<PasskeyAssertion> getConditional(Map<String, Object?> options) {
    final get = debugGetConditional ?? platformGetPasskeyConditional;
    return get(options);
  }

  // يكمل الدخول بعد حصول المتصفح على المفتاح بأي طريقة
  // يرجع نتيجة verify-user (نفس نتيجة الدخول بكلمة المرور)
  Future<Map<String, dynamic>> finishLogin(PasskeyAssertion assertion) async {
    final verifyResp = await AuthHttp.post(
      Uri.parse('$baseUrl/auth/passkeys/login/verify'),
      headers: _jsonHeaders,
      body: jsonEncode({
        'credential_id': assertion.credentialIdB64,
        'client_data_json': assertion.clientDataJsonB64,
        'authenticator_data': assertion.authenticatorDataB64,
        'signature': assertion.signatureB64,
      }),
    );
    if (verifyResp.statusCode == 429) {
      throw const PasskeyAuthException('محاولات كثيرة، حاول بعد دقائق');
    }
    if (verifyResp.statusCode != 200) {
      throw PasskeyAuthException(_detail(verifyResp, 'تعذر الدخول بالمفتاح'),
          rejected: verifyResp.statusCode == 400 ||
              verifyResp.statusCode == 401 ||
              verifyResp.statusCode == 403);
    }
    final body = jsonDecode(verifyResp.body) as Map<String, dynamic>;
    final token = body['custom_token']?.toString() ?? '';
    if (token.isEmpty) throw 'تعذر إصدار جلسة الدخول، حاول مرة أخرى';

    // جلسة Firebase للحساب صاحب المفتاح (uid لا يتغير)
    final signIn = debugSignIn ??
        (token) => FirebaseAuth.instance.signInWithCustomToken(token);
    await signIn(token);
    await setLocalPasskey(true);
    // ⭐ يربط المفتاح المستخدم في الدخول محليًا (يفتح البوابة أوفلاين بعد كده)
    await bindLocalKeyFromServer(credentialIdB64: assertion.credentialIdB64);
    await resetLocalFailures();
    // ⭐ يسجّل آخر جلسة ناجحة (وقت آخر تحقق سيرفر) للفتح الأوفلاين بعد خروج
    await LocalSession.captureFromCurrentLogin(
      uid: FirebaseAuth.instance.currentUser?.uid ?? '',
      credentialId: assertion.credentialIdB64,
    );

    // نفس جلب الملف المستخدم في الدخول بكلمة المرور
    final profileResp = await AuthHttp.post(
      Uri.parse('$baseUrl/auth/verify-user'),
      headers: _jsonHeaders,
    );
    if (profileResp.statusCode == 200) {
      return Map<String, dynamic>.from(jsonDecode(profileResp.body) as Map);
    }
    throw _detail(profileResp, 'فشل جلب بيانات المستخدم');
  }

  // الدخول بالمفتاح في خطوة واحدة (للزر): تحدي + نافذة المتصفح + تحقق
  Future<Map<String, dynamic>> login() async {
    final options = await beginLogin();
    final assertion = await getModal(options);
    return finishLogin(assertion);
  }

  // ============ البوابة المحلية (بدون سيرفر) ============

  // يقرأ المفتاح المحفوظ على الجهاز
  Future<LocalPasskeyKey?> loadLocalKey() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(kLocalKeyPref);
    if (raw == null || raw.isEmpty) return null;
    try {
      final json = jsonDecode(raw);
      if (json is! Map) return null;
      return LocalPasskeyKey.fromJson(Map<String, Object?>.from(json));
    } catch (_) {
      return null;
    }
  }

  // يحفظ المفتاح العام محليًا (منفصل عن كاش البيانات)
  Future<void> saveLocalKey(LocalPasskeyKey key) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(kLocalKeyPref, jsonEncode(key.toJson()));
    await prefs.setInt(kLocalFailPref, 0);
  }

  // يمسح المفتاح المحلي (خروج/إلغاء مفتاح)
  Future<void> clearLocalKey() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(kLocalKeyPref);
    await prefs.remove(kLocalFailPref);
  }

  // عدد محاولات التحقق المحلي الفاشلة
  Future<int> localFailureCount() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(kLocalFailPref) ?? 0;
  }

  // يصفّر عدّاد المحاولات (بعد نجاح أو دخول كامل)
  Future<void> resetLocalFailures() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(kLocalFailPref, 0);
  }

  // هل استنفد المستخدم محاولات البوابة المحلية
  Future<bool> localLockedOut() async =>
      (await localFailureCount()) >= kMaxLocalFailures;

  // يفتح البوابة محليًا: تحدي على الجهاز + بصمة + تحقق بالمفتاح العام المخزّن
  // نفس الكود أونلاين وأوفلاين — مفيش أي نداء شبكة
  Future<LocalUnlockResult> unlockLocally() async {
    final hook = debugUnlockLocal;
    if (hook != null) return hook();
    if (!isSupported) {
      return const LocalUnlockResult(LocalUnlockStatus.unsupported);
    }
    final rec = await loadLocalKey();
    if (rec == null) return const LocalUnlockResult(LocalUnlockStatus.noKey);
    final failures = await localFailureCount();
    if (failures >= kMaxLocalFailures) {
      return LocalUnlockResult(LocalUnlockStatus.tooManyFailures,
          failures: failures);
    }
    try {
      final challenge = passkeyPlatformRandomChallenge();
      final assertion = await platformGetPasskey({
        'challenge': challenge,
        'rpId': rec.rpId,
        'userVerification': 'required',
        'allowCredentials': [
          {'type': 'public-key', 'id': rec.credentialIdB64}
        ],
      });
      final ok = await passkeyPlatformVerifyLocal(
        challengeB64: challenge,
        rpId: rec.rpId,
        origin: passkeyPlatformOrigin(),
        credentialIdB64: rec.credentialIdB64,
        xB64: rec.xB64,
        yB64: rec.yB64,
        assertion: assertion,
      );
      if (ok) {
        await resetLocalFailures();
        return const LocalUnlockResult(LocalUnlockStatus.unlocked);
      }
      return await _registerLocalFailure();
    } on PasskeyPlatformException catch (e) {
      if (e.isCancelOrGesture) {
        // المستخدم قفل النافذة — مش محاولة فاشلة
        return LocalUnlockResult(LocalUnlockStatus.cancelled,
            failures: failures, message: e.name);
      }
      return _registerLocalFailure(message: e.name);
    } catch (e) {
      return _registerLocalFailure(message: e.toString());
    }
  }

  // يسجّل محاولة فاشلة ويرجع الحالة المناسبة
  Future<LocalUnlockResult> _registerLocalFailure({String? message}) async {
    final prefs = await SharedPreferences.getInstance();
    final count = (prefs.getInt(kLocalFailPref) ?? 0) + 1;
    await prefs.setInt(kLocalFailPref, count);
    if (count >= kMaxLocalFailures) {
      return LocalUnlockResult(LocalUnlockStatus.tooManyFailures,
          failures: count, message: message);
    }
    return LocalUnlockResult(LocalUnlockStatus.wrongKey,
        failures: count, message: message);
  }

  // تأكيد السيرفر بعد فتح البوابة: هل المفتاح لسه مسجل والجلسة سليمة؟
  // true = نكمل، false = السيرفر رفض → قفل ودخول كامل
  Future<bool> confirmWithServer(LocalPasskeyKey rec) async {
    if (FirebaseAuth.instance.currentUser == null) return true;
    try {
      final resp = await AuthHttp.get(Uri.parse('$baseUrl/auth/passkeys'));
      if (resp.statusCode == 401 || resp.statusCode == 403) return false;
      if (resp.statusCode != 200) return true; // خطأ سيرفر مؤقت — لا نقفل المستخدم
      final body = jsonDecode(resp.body);
      final items = body is Map ? body['passkeys'] : null;
      if (items is! List) return true;
      final ids = {
        for (final item in items)
          if (item is Map) item['credential_id']?.toString() ?? ''
      };
      final stillThere = ids.contains(rec.credentialIdB64);
      if (stillThere) {
        // ⭐ تحقق سيرفر ناجح: يجدد مدة الفتح الأوفلاين (30 يوم)
        await LocalSession.markServerVerifiedNow();
      }
      return stillThere;
    } catch (_) {
      // أوفلاين أو تعذر الوصول → نكمل بالتحقق المحلي
      return true;
    }
  }

  // يربط المفتاح المحلي من السيرفر (بعد تسجيل جديد أو دخول بالمفتاح)
  Future<LocalPasskeyKey?> bindLocalKeyFromServer({String? credentialIdB64}) async {
    try {
      final items = await list();
      if (items.isEmpty) return null;
      PasskeyInfo? match;
      if (credentialIdB64 != null && credentialIdB64.isNotEmpty) {
        for (final item in items) {
          if (item.credentialIdB64 == credentialIdB64) {
            match = item;
            break;
          }
        }
      }
      if (match == null) {
        for (final item in items) {
          if (item.publicKeyX != null && item.publicKeyY != null) {
            match = item;
            break;
          }
        }
      }
      if (match == null ||
          match.publicKeyX == null ||
          match.publicKeyY == null ||
          match.credentialIdB64.isEmpty) {
        return null;
      }
      final key = LocalPasskeyKey(
        credentialIdB64: match.credentialIdB64,
        rpId: match.rpId,
        uid: FirebaseAuth.instance.currentUser?.uid ?? '',
        xB64: match.publicKeyX!,
        yB64: match.publicKeyY!,
        deviceLabel: match.deviceLabel,
      );
      await saveLocalKey(key);
      return key;
    } catch (_) {
      return null;
    }
  }

  // يزامن الربط المحلي بعد حذف مفتاح: لو المفتاح المحلي اتشال، نمسحه محليًا
  Future<void> refreshLocalBinding() async {
    final rec = await loadLocalKey();
    if (rec == null) return;
    try {
      final items = await list();
      final stillThere = items.any((e) => e.credentialIdB64 == rec.credentialIdB64);
      if (!stillThere) await clearLocalKey();
    } catch (_) {}
  }

  // ============ عرض مفاتيح المستخدم الحالي ============
  Future<List<PasskeyInfo>> list() async {
    final resp = await AuthHttp.get(Uri.parse('$baseUrl/auth/passkeys'));
    if (resp.statusCode != 200) {
      throw _detail(resp, 'تعذر جلب المفاتيح');
    }
    final body = jsonDecode(resp.body) as Map<String, dynamic>;
    final items = body['passkeys'];
    if (items is! List) return const [];
    return [
      for (final item in items)
        if (item is Map) PasskeyInfo.fromJson(Map<String, dynamic>.from(item)),
    ];
  }

  // ============ حذف مفتاح (الباك إند يتحقق من الملكية وآخر مفتاح) ============
  Future<void> delete(String passkeyId) async {
    final resp = await AuthHttp.delete(
        Uri.parse('$baseUrl/auth/passkeys/${Uri.encodeComponent(passkeyId)}'));
    if (resp.statusCode == 200) return;
    if (resp.statusCode == 409) {
      throw _detail(resp, 'لا يمكن حذف آخر مفتاح. أضف مفتاحًا آخر أولًا');
    }
    if (resp.statusCode == 404) throw 'المفتاح غير موجود';
    throw _detail(resp, 'تعذر حذف المفتاح');
  }
}
