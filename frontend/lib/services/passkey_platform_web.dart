// frontend/lib/services/passkey_platform_web.dart
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'passkey_platform_types.dart';

// ============================================================
// طبقة WebAuthn على الويب عبر navigator.credentials (JS interop)
// ============================================================

JSObject get _window => globalContext;

// يقرأ خاصية كائنية بأمان (null عند غيابها)
T? _prop<T extends JSAny?>(JSObject obj, String name) {
  try {
    final value = obj.getProperty<JSAny?>(name.toJS);
    if (value == null || value.isUndefined || value.isNull) return null;
    return value as T?;
  } catch (_) {
    return null;
  }
}

// حاوية الاعتمادات في المتصفح
JSObject get _credentials =>
    _prop<JSObject>(_prop<JSObject>(_window, 'navigator')!, 'credentials')!;

// متحكم إلغاء طلب conditional UI الحالي (إن وُجد)
JSObject? _conditionalController;

// هل المنصة تدعم مفاتيح الدخول
bool passkeyPlatformSupported() {
  try {
    if (!_window.has('PublicKeyCredential')) return false;
    final nav = _prop<JSObject>(_window, 'navigator');
    if (nav == null) return false;
    return _prop<JSObject>(nav, 'credentials') != null;
  } catch (_) {
    return false;
  }
}

// يستدعي فحص توفر static على PublicKeyCredential
Future<bool> _pkcAvailabilityCheck(String method) async {
  try {
    if (!passkeyPlatformSupported()) return false;
    final pkc = _prop<JSObject>(_window, 'PublicKeyCredential');
    if (pkc == null || !pkc.has(method)) return false;
    final promise = pkc.callMethod<JSPromise<JSBoolean>>(method.toJS);
    final result = await promise.toDart;
    return result.toDart;
  } catch (_) {
    return false;
  }
}

// هل يوجد مستوثق منصة (بصمة/وجه/قفل شاشة) على الجهاز
Future<bool> passkeyPlatformAuthenticatorAvailable() =>
    _pkcAvailabilityCheck('isUserVerifyingPlatformAuthenticatorAvailable');

// هل المنصة تدعم conditional UI (إكمال تلقائي للمفاتيح على الخانات)
Future<bool> passkeyConditionalMediationAvailable() =>
    _pkcAvailabilityCheck('isConditionalMediationAvailable');

// يحوّل خطأ JS إلى استثناء منصة باسمه الأصلي
PasskeyPlatformException _mapError(Object error) {
  if (error is JSObject) {
    final name = _prop<JSString>(error, 'name')?.toDart ?? 'UnknownError';
    final message = _prop<JSString>(error, 'message')?.toDart ?? '';
    return PasskeyPlatformException(name, message);
  }
  return PasskeyPlatformException('UnknownError', error.toString());
}

// يقرأ وسائل النقل من استجابة المتصفح إن وُجدت
List<String> _readTransports(JSObject response) {
  try {
    if (!response.has('getTransports')) return const [];
    final arr = response.callMethod<JSArray>('getTransports'.toJS);
    return [
      for (final item in arr.toDart)
        if (item is JSString) item.toDart,
    ];
  } catch (_) {
    return const [];
  }
}

// يحوّل قائمة مفاتيح (ids بنص base64url) إلى مصفوفة بالبايتات
List<Map<String, Object?>> _convertCredentialList(Object? list) {
  if (list is! List) return const [];
  return [
    for (final entry in list)
      if (entry is Map)
        {
          'type': entry['type'] ?? 'public-key',
          'id': passkeyB64urlDecode(entry['id']?.toString() ?? '').toJS,
          if (entry['transports'] is List) 'transports': entry['transports'],
        },
  ];
}

// يجهّز خيارات إنشاء المفتاح كما يتوقعها المتصفح (challenge/user.id بالبايتات)
Map<String, Object?> _convertCreateOptions(Map<String, Object?> src) {
  final user = Map<String, Object?>.from(src['user'] as Map? ?? const {});
  user['id'] = passkeyB64urlDecode(user['id']?.toString() ?? '').toJS;
  return {
    'challenge': passkeyB64urlDecode(src['challenge']?.toString() ?? '').toJS,
    if (src['rp'] != null) 'rp': src['rp'],
    'user': user,
    if (src['pubKeyCredParams'] != null)
      'pubKeyCredParams': src['pubKeyCredParams'],
    if (src['timeout'] != null) 'timeout': src['timeout'],
    if (src['attestation'] != null) 'attestation': src['attestation'],
    if (src['authenticatorSelection'] != null)
      'authenticatorSelection': src['authenticatorSelection'],
    'excludeCredentials': _convertCredentialList(src['excludeCredentials']),
  };
}

// يجهّز خيارات طلب الدخول (challenge بالبايتات، مفتاح قابل للاكتشاف)
Map<String, Object?> _convertGetOptions(Map<String, Object?> src) {
  return {
    'challenge': passkeyB64urlDecode(src['challenge']?.toString() ?? '').toJS,
    if (src['rpId'] != null) 'rpId': src['rpId'],
    if (src['timeout'] != null) 'timeout': src['timeout'],
    'userVerification': src['userVerification'] ?? 'required',
    // فارغة عمدًا: discoverable login — المتصفح يعرض أي مفتاح resident
    // (بما فيه مفتاح جهاز آخر عبر الـQR)
    'allowCredentials': _convertCredentialList(src['allowCredentials']),
  };
}

// ينشئ مفتاحًا جديدًا عبر المتصفح (navigator.credentials.create)
Future<PasskeyAttestation> platformCreatePasskey(
    Map<String, Object?> publicKeyOptions) async {
  try {
    final options =
        <String, Object?>{'publicKey': _convertCreateOptions(publicKeyOptions)}
            .jsify();
    final promise =
        _credentials.callMethod<JSPromise<JSObject?>>('create'.toJS, options);
    final cred = await promise.toDart;
    if (cred == null) throw const PasskeyPlatformException('NotAllowedError');

    final rawIdBuf = _prop<JSArrayBuffer>(cred, 'rawId');
    final response = _prop<JSObject>(cred, 'response');
    final clientBuf = response == null
        ? null
        : _prop<JSArrayBuffer>(response, 'clientDataJSON');
    final attBuf = response == null
        ? null
        : _prop<JSArrayBuffer>(response, 'attestationObject');
    if (rawIdBuf == null || clientBuf == null || attBuf == null) {
      throw const PasskeyPlatformException(
          'UnknownError', 'استجابة ناقصة من المتصفح');
    }
    return PasskeyAttestation(
      credentialIdB64: passkeyB64urlEncode(rawIdBuf.toDart.asUint8List()),
      clientDataJsonB64: passkeyB64urlEncode(clientBuf.toDart.asUint8List()),
      attestationObjectB64: passkeyB64urlEncode(attBuf.toDart.asUint8List()),
      transports: response == null ? const [] : _readTransports(response),
    );
  } on PasskeyPlatformException {
    rethrow;
  } catch (e) {
    throw _mapError(e);
  }
}

// يقرأ assertion من كائن الاعتماد
PasskeyAssertion _readAssertion(JSObject cred) {
  final rawIdBuf = _prop<JSArrayBuffer>(cred, 'rawId');
  final response = _prop<JSObject>(cred, 'response');
  final authBuf = response == null
      ? null
      : _prop<JSArrayBuffer>(response, 'authenticatorData');
  final clientBuf =
      response == null ? null : _prop<JSArrayBuffer>(response, 'clientDataJSON');
  final sigBuf =
      response == null ? null : _prop<JSArrayBuffer>(response, 'signature');
  if (rawIdBuf == null || authBuf == null || clientBuf == null || sigBuf == null) {
    throw const PasskeyPlatformException(
        'UnknownError', 'استجابة ناقصة من المتصفح');
  }

  String? userHandle;
  if (response != null) {
    final handleProp = response.getProperty<JSAny?>('userHandle'.toJS);
    if (handleProp != null &&
        !handleProp.isUndefined &&
        !handleProp.isNull &&
        handleProp is JSArrayBuffer) {
      userHandle = passkeyB64urlEncode(handleProp.toDart.asUint8List());
    }
  }
  return PasskeyAssertion(
    credentialIdB64: passkeyB64urlEncode(rawIdBuf.toDart.asUint8List()),
    clientDataJsonB64: passkeyB64urlEncode(clientBuf.toDart.asUint8List()),
    authenticatorDataB64: passkeyB64urlEncode(authBuf.toDart.asUint8List()),
    signatureB64: passkeyB64urlEncode(sigBuf.toDart.asUint8List()),
    userHandleB64: userHandle,
  );
}

// يوقف أي طلب conditional شغال
void platformAbortConditional() {
  try {
    _conditionalController?.callMethod('abort'.toJS);
  } catch (_) {}
  _conditionalController = null;
}

// يطلب الدخول بمفتاح مسجل عبر المتصفح (نافذة منبثقة)
Future<PasskeyAssertion> platformGetPasskey(
    Map<String, Object?> publicKeyOptions) async {
  // طلب modal يلغي أي conditional شغال
  platformAbortConditional();
  try {
    final options =
        <String, Object?>{'publicKey': _convertGetOptions(publicKeyOptions)}
            .jsify();
    final promise =
        _credentials.callMethod<JSPromise<JSObject?>>('get'.toJS, options);
    final cred = await promise.toDart;
    if (cred == null) throw const PasskeyPlatformException('NotAllowedError');
    return _readAssertion(cred);
  } on PasskeyPlatformException {
    rethrow;
  } catch (e) {
    throw _mapError(e);
  }
}

// يطلب الدخول بمفتاح عبر conditional UI (mediation: conditional)
// الوعد يظل معلقًا حتى يختار المستخدم مفتاحًا من قائمة الإكمال التلقائي
Future<PasskeyAssertion> platformGetPasskeyConditional(
    Map<String, Object?> publicKeyOptions) async {
  platformAbortConditional();
  try {
    final publicKey = _convertGetOptions(publicKeyOptions);

    // mediation وsignal خيارات على مستوى الطلب وليس داخل publicKey
    final requestOptions = <String, Object?>{
      'publicKey': publicKey,
      'mediation': 'conditional',
    };

    // إشارة إلغاء حتى لا يظل الطلب معلقًا بعد ترك الشاشة
    final controller = _prop<JSFunction>(_window, 'AbortController')
        ?.callAsConstructor<JSObject>();
    final signal =
        controller == null ? null : _prop<JSObject>(controller, 'signal');
    if (signal != null) {
      requestOptions['signal'] = signal;
      _conditionalController = controller;
    }

    final options = requestOptions.jsify();
    final promise =
        _credentials.callMethod<JSPromise<JSObject?>>('get'.toJS, options);
    final cred = await promise.toDart;
    _conditionalController = null;
    if (cred == null) throw const PasskeyPlatformException('NotAllowedError');
    return _readAssertion(cred);
  } on PasskeyPlatformException {
    _conditionalController = null;
    rethrow;
  } catch (e) {
    _conditionalController = null;
    throw _mapError(e);
  }
}


// ============================================================
// البوابة المحلية: تحقق من البصمة على الجهاز بدون أي شبكة
// ============================================================

// تحدي عشوائي محلي (32 بايت) بـbase64url — يُولَّد على الجهاز
String passkeyPlatformRandomChallenge() {
  final crypto = _prop<JSObject>(_window, 'crypto');
  if (crypto == null) {
    throw const PasskeyPlatformException('NotSupportedError', 'crypto غير متاح');
  }
  final bytes = crypto.callMethod<JSUint8Array>(
      'getRandomValues'.toJS, Uint8List(32).toJS);
  return passkeyB64urlEncode(bytes.toDart);
}

// أصل الصفحة الحالي (مثل https://app.example.com)
String passkeyPlatformOrigin() {
  final location = _prop<JSObject>(_window, 'location');
  if (location == null) return '';
  return _prop<JSString>(location, 'origin')?.toDart ?? '';
}

// يحوّل توقيع ECDSA من صيغة DER (اللي WebAuthn بيرجعها) لصيغة raw r||s (اللي WebCrypto بيقبلها)
Uint8List _derSignatureToRaw(Uint8List der) {
  var i = 0;
  if (der.isEmpty || der[i++] != 0x30) {
    throw const FormatException('توقيع DER غير صالح');
  }
  var len = der[i++];
  if ((len & 0x80) != 0) {
    final n = len & 0x7f;
    len = 0;
    for (var k = 0; k < n; k++) {
      len = (len << 8) | der[i++];
    }
  }
  Uint8List readInt() {
    if (der[i++] != 0x02) throw const FormatException('توقيع DER غير صالح');
    var l = der[i++];
    if ((l & 0x80) != 0) {
      final n = l & 0x7f;
      l = 0;
      for (var k = 0; k < n; k++) {
        l = (l << 8) | der[i++];
      }
    }
    var v = der.sublist(i, i + l);
    i += l;
    while (v.length > 32 && v[0] == 0) {
      v = v.sublist(1);
    }
    final out = Uint8List(32);
    out.setRange(32 - v.length, 32, v);
    return out;
  }

  final r = readInt();
  final s = readInt();
  final raw = Uint8List(64);
  raw.setRange(0, 32, r);
  raw.setRange(32, 64, s);
  return raw;
}

// تحقق محلي كامل: التحدي والأصل وrpIdHash والأعلام والتوقيع — بدون أي نداء شبكة
Future<bool> passkeyPlatformVerifyLocal({
  required String challengeB64,
  required String rpId,
  required String origin,
  required String credentialIdB64,
  required String xB64,
  required String yB64,
  required PasskeyAssertion assertion,
}) async {
  try {
    if (assertion.credentialIdB64 != credentialIdB64) return false;

    // 1) clientDataJSON: النوع والتحدي والأصل
    final clientDataBytes = passkeyB64urlDecode(assertion.clientDataJsonB64);
    final clientData = jsonDecode(utf8.decode(clientDataBytes));
    if (clientData is! Map) return false;
    if (clientData['type']?.toString() != 'webauthn.get') return false;
    if (clientData['challenge']?.toString() != challengeB64) return false;
    if (clientData['origin']?.toString() != origin) return false;

    // 2) authenticatorData: بصمة النطاق + أعلام المستخدم (UP/UV)
    final authData = passkeyB64urlDecode(assertion.authenticatorDataB64);
    if (authData.length < 37) return false;
    final rpHash = sha256.convert(utf8.encode(rpId)).bytes;
    for (var i = 0; i < 32; i++) {
      if (authData[i] != rpHash[i]) return false;
    }
    final flags = authData[32];
    if ((flags & 0x01) == 0) return false; // UP: وجود المستخدم
    if ((flags & 0x04) == 0) return false; // UV: تحقق المستخدم (بصمة)

    // 3) التوقيع عبر WebCrypto بالمفتاح العام المخزّن محليًا
    final crypto = _prop<JSObject>(_window, 'crypto');
    final subtle = crypto == null ? null : _prop<JSObject>(crypto, 'subtle');
    if (subtle == null) return false;

    final jwk = <String, Object?>{
      'kty': 'EC',
      'crv': 'P-256',
      'x': xB64,
      'y': yB64,
      'ext': true,
    }.jsify();
    final importAlgo = <String, Object?>{
      'name': 'ECDSA',
      'namedCurve': 'P-256',
    }.jsify();
    final key = await subtle.callMethodVarArgs<JSPromise<JSObject>>(
      'importKey'.toJS,
      <JSAny?>[
        'jwk'.toJS,
        jwk,
        importAlgo,
        false.toJS,
        <String>['verify'].jsify(),
      ],
    ).toDart;

    // البيانات الموقعة = authenticatorData + SHA-256(clientDataJSON)
    final clientDataHash = sha256.convert(clientDataBytes).bytes;
    final signed = Uint8List(authData.length + 32);
    signed.setRange(0, authData.length, authData);
    signed.setRange(authData.length, authData.length + 32, clientDataHash);

    final signature = _derSignatureToRaw(passkeyB64urlDecode(assertion.signatureB64));
    final verifyAlgo = <String, Object?>{'name': 'ECDSA', 'hash': 'SHA-256'}.jsify();
    final result = await subtle.callMethod<JSPromise<JSBoolean>>(
      'verify'.toJS,
      verifyAlgo,
      key,
      signature.toJS,
      signed.toJS,
    ).toDart;
    return result.toDart;
  } catch (_) {
    return false;
  }
}
