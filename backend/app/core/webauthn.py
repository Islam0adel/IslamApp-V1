# backend/app/core/webauthn.py
"""بدائيات التحقق من WebAuthn (مفاتيح المرور) — بدون مكتبات خارجية غير cryptography."""
import base64
import hashlib
import struct
from typing import Any, Dict, Iterable, List, Optional, Set, Tuple

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import ec, ed25519, padding, rsa


# خطأ في أي مرحلة من مراحل التحقق
class WebAuthnError(Exception):
    pass


# ============================================================
# Base64URL
# ============================================================
# يحول نص base64url إلى بايتات (مع تصحيح الحشو)
def b64url_decode(value: str) -> bytes:
    if not value:
        raise WebAuthnError("قيمة ناقصة")
    text = str(value).strip()
    padding = "=" * (-len(text) % 4)
    try:
        return base64.urlsafe_b64decode(text + padding)
    except Exception:
        raise WebAuthnError("ترميز base64url غير صالح")


# يحول بايتات إلى نص base64url بدون حشو
def b64url_encode(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).decode("ascii").rstrip("=")


# ============================================================
# فاك ترميز CBOR مختصر (الأطوال المحددة فقط — ما يستخدمه WebAuthn)
# ============================================================
# يقرأ عنصر CBOR واحد ويرجع القيمة وموضع النهاية
def _cbor_decode(data: bytes, offset: int = 0) -> Tuple[Any, int]:
    if offset >= len(data):
        raise WebAuthnError("CBOR مبتور")
    initial = data[offset]
    major = initial >> 5
    additional = initial & 0x1F
    offset += 1

    # قراءة الطول حسب الحالة الإضافية
    if additional < 24:
        length = additional
    elif additional == 24:
        length = data[offset]
        offset += 1
    elif additional == 25:
        length = struct.unpack_from(">H", data, offset)[0]
        offset += 2
    elif additional == 26:
        length = struct.unpack_from(">I", data, offset)[0]
        offset += 4
    elif additional == 27:
        length = struct.unpack_from(">Q", data, offset)[0]
        offset += 8
    else:
        raise WebAuthnError("طول CBOR غير مدعوم")

    # الأنواع: عدد صحيح، بايتات، نص، مصفوفة، خريطة، بسيط
    if major == 0:
        return length, offset
    if major == 1:
        return -1 - length, offset
    if major == 2:
        end = offset + length
        if end > len(data):
            raise WebAuthnError("CBOR مبتور")
        return bytes(data[offset:end]), end
    if major == 3:
        end = offset + length
        if end > len(data):
            raise WebAuthnError("CBOR مبتور")
        return data[offset:end].decode("utf-8"), end
    if major == 4:
        items: List[Any] = []
        for _ in range(length):
            item, offset = _cbor_decode(data, offset)
            items.append(item)
        return items, offset
    if major == 5:
        mapping: Dict[Any, Any] = {}
        for _ in range(length):
            key, offset = _cbor_decode(data, offset)
            value, offset = _cbor_decode(data, offset)
            mapping[key] = value
        return mapping, offset
    if major == 6:
        # وسم: نتجاهله ونقرأ ما بعده
        return _cbor_decode(data, offset)
    if major == 7:
        if additional == 20:
            return False, offset
        if additional == 21:
            return True, offset
        if additional == 22:
            return None, offset
        raise WebAuthnError("قيمة CBOR بسيطة غير مدعومة")
    raise WebAuthnError("نوع CBOR غير معروف")


# ============================================================
# تحليل بيانات المصادقة (authData)
# ============================================================
# يفك authData: بصمة النطاق والأعلام والعداد وبيانات المفتاح
def parse_auth_data(auth_data: bytes) -> Dict[str, Any]:
    if len(auth_data) < 37:
        raise WebAuthnError("authData أقصر من اللازم")
    rp_id_hash = auth_data[0:32]
    flags = auth_data[32]
    sign_count = struct.unpack_from(">I", auth_data, 33)[0]
    result: Dict[str, Any] = {
        "rp_id_hash": rp_id_hash,
        "flags": flags,
        "user_present": bool(flags & 0x01),
        "user_verified": bool(flags & 0x04),
        "has_attested_credential": bool(flags & 0x40),
        "has_extension_data": bool(flags & 0x80),
        "sign_count": sign_count,
    }
    offset = 37
    # بيانات المفتاح الجديد موجودة في التسجيل فقط
    if result["has_attested_credential"]:
        if len(auth_data) < offset + 18:
            raise WebAuthnError("بيانات المفتاح ناقصة")
        result["aaguid"] = auth_data[offset:offset + 16]
        cred_len = struct.unpack_from(">H", auth_data, offset + 16)[0]
        offset += 18
        if len(auth_data) < offset + cred_len:
            raise WebAuthnError("معرف المفتاح ناقص")
        result["credential_id"] = auth_data[offset:offset + cred_len]
        offset += cred_len
        cose_start = offset
        cose_key, offset = _cbor_decode(auth_data, offset)
        result["cose_key"] = cose_key
        result["cose_key_bytes"] = auth_data[cose_start:offset]
    return result


# ============================================================
# تحليل كائن التصديق (attestationObject)
# ============================================================
# يفك كائن التصديق ويرجع الصيغة وبيانات المصادقة
def parse_attestation_object(attestation_object: bytes) -> Dict[str, Any]:
    decoded, _ = _cbor_decode(attestation_object, 0)
    if not isinstance(decoded, dict):
        raise WebAuthnError("كائن التصديق غير صالح")
    fmt = decoded.get("fmt")
    auth_data = decoded.get("authData")
    if not isinstance(auth_data, (bytes, bytearray)):
        raise WebAuthnError("authData غير موجود")
    return {"fmt": str(fmt or "none"), "auth_data": bytes(auth_data)}


# ============================================================
# تحويل مفتاح COSE إلى مفتاح عام
# ============================================================
# يستخرج إحداثيات المفتاح العام (x, y) من مفتاح COSE مخزّن كنص base64url
# يُستخدم لإعطاء الجهاز مفتاحًا محليًا يتحقق به بدون سيرفر (البوابة المحلية)
def cose_public_key_coords(public_key_b64: str) -> Optional[Dict[str, Any]]:
    try:
        cose, _ = _cbor_decode(b64url_decode(public_key_b64), 0)
    except Exception:
        return None
    if not isinstance(cose, dict):
        return None
    # ES256 فقط: kty=EC2 (1) و alg=-7
    if cose.get(3) != -7 or cose.get(-1) != 1:
        return None
    x = cose.get(-2)
    y = cose.get(-3)
    if not isinstance(x, (bytes, bytearray)) or not isinstance(y, (bytes, bytearray)):
        return None
    return {"alg": -7, "x": b64url_encode(bytes(x)), "y": b64url_encode(bytes(y))}


# يحول مفتاح COSE إلى كائن مفتاح عام ومعرّف الخوارزمية
def cose_to_public_key(cose: Dict[Any, Any]) -> Tuple[Any, int]:
    if not isinstance(cose, dict):
        raise WebAuthnError("مفتاح COSE غير صالح")
    kty = cose.get(1)
    alg = cose.get(3)
    # EC2 (P-256 / ES256)
    if kty == 2:
        if cose.get(-1) != 1 or cose.get(3) != -7:
            raise WebAuthnError("منحنى EC غير مدعوم")
        x = cose.get(-2)
        y = cose.get(-3)
        if not isinstance(x, (bytes, bytearray)) or not isinstance(y, (bytes, bytearray)):
            raise WebAuthnError("إحداثيات EC ناقصة")
        key = ec.EllipticCurvePublicNumbers(
            int.from_bytes(bytes(x), "big"), int.from_bytes(bytes(y), "big"),
            ec.SECP256R1(),
        ).public_key()
        return key, -7
    # RSA (RS256)
    if kty == 3:
        n = cose.get(-1)
        e = cose.get(-2)
        if not isinstance(n, (bytes, bytearray)) or not isinstance(e, (bytes, bytearray)):
            raise WebAuthnError("معاملات RSA ناقصة")
        key = rsa.RSAPublicNumbers(
            int.from_bytes(bytes(e), "big"), int.from_bytes(bytes(n), "big")
        ).public_key()
        return key, -257
    # OKP (EdDSA)
    if kty == 1:
        crv = cose.get(-1)
        x = cose.get(-2)
        if crv != 6 or not isinstance(x, (bytes, bytearray)):
            raise WebAuthnError("مفتاح OKP غير مدعوم")
        return ed25519.Ed25519PublicKey.from_public_bytes(bytes(x)), -8
    raise WebAuthnError("نوع مفتاح COSE غير مدعوم")


# ============================================================
# التحقق من clientDataJSON
# ============================================================
# يتحقق من نوع العملية والتحدي والأصل في clientDataJSON
def verify_client_data(
    client_data_json: bytes,
    expected_type: str,
    expected_challenge: str,
    allowed_origins: Iterable[str],
) -> Dict[str, Any]:
    import json

    try:
        client = json.loads(client_data_json.decode("utf-8"))
    except Exception:
        raise WebAuthnError("clientDataJSON غير صالح")
    if not isinstance(client, dict):
        raise WebAuthnError("clientDataJSON غير صالح")
    if str(client.get("type", "")) != expected_type:
        raise WebAuthnError("نوع العملية غير مطابق")
    challenge = str(client.get("challenge", ""))
    if not challenge or challenge != expected_challenge:
        raise WebAuthnError("التحدي غير مطابق")
    origin = str(client.get("origin", "")).strip().lower().rstrip("/")
    allowed = {str(item).strip().lower().rstrip("/") for item in allowed_origins if item}
    if origin not in allowed:
        raise WebAuthnError("أصل الطلب غير مسموح")
    return client


# ============================================================
# التحقق من التوقيع
# ============================================================
# يتحقق من توقيع الرسالة بالمفتاح العام والخوارزمية المخزنة
def verify_signature(public_key: Any, alg: int, signature: bytes, message: bytes) -> None:
    try:
        if alg == -7:
            public_key.verify(signature, message, ec.ECDSA(hashes.SHA256()))
        elif alg == -257:
            public_key.verify(signature, message, padding.PKCS1v15(), hashes.SHA256())
        elif alg == -8:
            public_key.verify(signature, message)
        else:
            raise WebAuthnError("خوارزمية غير مدعومة")
    except InvalidSignature:
        raise WebAuthnError("توقيع غير صالح")


# ============================================================
# التحقق الكامل للتسجيل
# ============================================================
# يتحقق من تسجيل مفتاح جديد ويرجع بيانات المفتاح للتخزين
def verify_registration(
    *,
    client_data_json_b64: str,
    attestation_object_b64: str,
    expected_challenge: str,
    rp_id: str,
    allowed_origins: Iterable[str],
) -> Dict[str, Any]:
    client_data_json = b64url_decode(client_data_json_b64)
    attestation_object = b64url_decode(attestation_object_b64)
    verify_client_data(client_data_json, "webauthn.create", expected_challenge, allowed_origins)
    parsed = parse_attestation_object(attestation_object)
    auth_data = parse_auth_data(parsed["auth_data"])
    if hashlib.sha256(rp_id.encode("utf-8")).digest() != auth_data["rp_id_hash"]:
        raise WebAuthnError("بصمة النطاق غير مطابقة")
    if not auth_data["user_present"]:
        raise WebAuthnError("لم يتأكد وجود المستخدم")
    if not auth_data["user_verified"]:
        raise WebAuthnError("لم يتأكد التحقق من المستخدم")
    if not auth_data.get("credential_id") or not auth_data.get("cose_key"):
        raise WebAuthnError("بيانات المفتاح غير مكتملة")
    public_key, alg = cose_to_public_key(auth_data["cose_key"])
    return {
        "credential_id": b64url_encode(auth_data["credential_id"]),
        "public_key": b64url_encode(auth_data["cose_key_bytes"]),
        "cose_public_key": public_key,
        "alg": alg,
        "sign_count": int(auth_data["sign_count"]),
        "aaguid": auth_data.get("aaguid", b"").hex(),
        "fmt": parsed["fmt"],
        "transports": None,
    }


# ============================================================
# التحقق الكامل للدخول
# ============================================================
# يتحقق من تأكيد الدخول ويرجع العدّاد الجديد
def verify_assertion(
    *,
    client_data_json_b64: str,
    authenticator_data_b64: str,
    signature_b64: str,
    expected_challenge: str,
    rp_id: str,
    allowed_origins: Iterable[str],
    public_key: Any,
    alg: int,
    stored_sign_count: int,
) -> Dict[str, Any]:
    client_data_json = b64url_decode(client_data_json_b64)
    authenticator_data = b64url_decode(authenticator_data_b64)
    signature = b64url_decode(signature_b64)
    verify_client_data(client_data_json, "webauthn.get", expected_challenge, allowed_origins)
    parsed = parse_auth_data(authenticator_data)
    if hashlib.sha256(rp_id.encode("utf-8")).digest() != parsed["rp_id_hash"]:
        raise WebAuthnError("بصمة النطاق غير مطابقة")
    if not parsed["user_present"]:
        raise WebAuthnError("لم يتأكد وجود المستخدم")
    if not parsed["user_verified"]:
        raise WebAuthnError("لم يتأكد التحقق من المستخدم")
    message = authenticator_data + hashlib.sha256(client_data_json).digest()
    verify_signature(public_key, alg, signature, message)
    new_count = int(parsed["sign_count"])
    # العدّاد: كثير من منصات المفاتيح ترجعه صفر دائمًا، فالفحص يعمل فقط عند وجود رقمين
    if stored_sign_count and new_count and new_count <= stored_sign_count:
        raise WebAuthnError("عدّاد التوقيع غير متزايد")
    return {"sign_count": new_count}
