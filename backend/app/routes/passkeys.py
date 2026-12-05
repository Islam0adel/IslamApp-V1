# backend/app/routes/passkeys.py
"""مفاتيح الدخول (passkeys): تسجيل مفتاح، دخول به، وعرضه وحذفه — كل العمليات عبر الباك إند."""
import hashlib
import os
import secrets
import time
import uuid
from datetime import datetime, timedelta
from typing import Any, Dict, List, Optional
from urllib.parse import urlparse

from fastapi import APIRouter, Depends, HTTPException, Request
from pydantic import BaseModel, Field
from sqlalchemy import delete, select
from sqlalchemy.ext.asyncio import AsyncSession

from firebase_admin import auth as admin_auth

from app.core import webauthn as wa
from app.core.database import get_db
from app.core.models import PasskeyChallenge, PasskeyCredential

# موجه مسارات مفاتيح الدخول (كلها تحت /auth/passkeys)
router = APIRouter(prefix="/auth/passkeys", tags=["passkeys"])

# اسم الجهة الظاهر في نافذة البصمة على الجهاز
RP_NAME = os.getenv("PASSKEY_RP_NAME", "IslamApp")

# مدة صلاحية التحدي (ثوانٍ) قبل ما ينتهي
CHALLENGE_TTL_SECONDS = 300

# النطاقات المسموحة افتراضيًا (إنتاج + تطوير محلي)
_DEFAULT_ORIGINS = {
    "https://islamapp-t5x.pages.dev",
    "https://islam-app-v1.vercel.app",
    "http://localhost:8080",
}

# حدود محاولات الدخول لكل عنوان (نافذة 5 دقائق)
_LOGIN_WINDOW_SECONDS = 300
_LOGIN_MAX_ATTEMPTS = 40
_login_attempts: Dict[str, List[float]] = {}


# ============================================================
# أدوات مساعدة: الأصل والنطاق
# ============================================================
# يقرأ قائمة الأصول المسموحة من البيئة أو الافتراضي
def _allowed_origins() -> set:
    raw = os.getenv("PASSKEY_ORIGINS", "")
    origins = {item.strip().lower().rstrip("/") for item in raw.split(",") if item.strip()}
    return origins or set(_DEFAULT_ORIGINS)


# يستخرج أصل الطلب من الترويسات
def _origin_from_request(request: Request) -> str:
    origin = (request.headers.get("origin") or "").strip()
    if not origin:
        referer = (request.headers.get("referer") or "").strip()
        if referer:
            parsed = urlparse(referer)
            if parsed.scheme and parsed.netloc:
                origin = f"{parsed.scheme}://{parsed.netloc}"
    origin = origin.lower().rstrip("/")
    if not origin:
        raise HTTPException(status_code=400, detail="أصل الطلب غير معروف")
    return origin


# يتحقق أن الأصل مسموح (مع السماح بالتطوير المحلي)
def _origin_allowed(origin: str) -> bool:
    if origin in _allowed_origins():
        return True
    parsed = urlparse(origin)
    if parsed.scheme == "http" and parsed.hostname in {"localhost", "127.0.0.1", "::1"}:
        return True
    return False


# يشتق معرّف النطاق (rpId) من الأصل
def _rp_id(origin: str) -> str:
    host = urlparse(origin).hostname or ""
    if not host:
        raise HTTPException(status_code=400, detail="أصل الطلب غير صالح")
    # خطاف مستقبلي: تثبيت rpId واحد من الإعدادات يفعّل Related Origin Requests
    # لاحقًا (مع ملف /.well-known/webauthn على الدومين الرئيسي) من غير تغيير منطق الدخول
    override = os.getenv("PASSKEY_RP_ID", "").strip().lower()
    return override or host


# يتأكد من الأصل ويرجع (الأصل، النطاق)
def _resolve_scope(request: Request) -> tuple:
    origin = _origin_from_request(request)
    if not _origin_allowed(origin):
        raise HTTPException(status_code=403, detail="هذا النطاق غير مسموح لمفاتيح الدخول")
    return origin, _rp_id(origin)


# ============================================================
# أدوات مساعدة: المستخدم والتحدي
# ============================================================
# يقرأ المستخدم الموثّق من الطلب (يضعه الـmiddleware)
def _auth_user(request: Request) -> Dict[str, Any]:
    user = getattr(request.state, "auth_user", None)
    if not isinstance(user, dict) or not user.get("uid"):
        raise HTTPException(status_code=401, detail="يجب تسجيل الدخول")
    return user


# يحفظ تحديًا جديدًا صالحًا مرة واحدة
async def _store_challenge(session: AsyncSession, challenge: str, purpose: str,
                           user_uid: Optional[str], rp_id: str) -> None:
    session.add(PasskeyChallenge(
        id=uuid.uuid4().hex,
        challenge=challenge,
        purpose=purpose,
        user_uid=user_uid,
        rp_id=rp_id,
        expires_at=datetime.utcnow() + timedelta(seconds=CHALLENGE_TTL_SECONDS),
    ))
    await session.commit()


# يستهلك التحدي (يحذفه) ويرجعه لو صالح
async def _consume_challenge(session: AsyncSession, challenge: str, purpose: str,
                             user_uid: Optional[str]) -> PasskeyChallenge:
    row = (await session.execute(
        select(PasskeyChallenge).where(PasskeyChallenge.challenge == challenge)
    )).scalar_one_or_none()
    if row is None or row.purpose != purpose:
        raise HTTPException(status_code=400, detail="التحدي غير صالح، أعد المحاولة")
    if user_uid is not None and row.user_uid != user_uid:
        raise HTTPException(status_code=400, detail="التحدي غير صالح، أعد المحاولة")
    if row.expires_at is not None and row.expires_at < datetime.utcnow():
        await session.execute(delete(PasskeyChallenge).where(PasskeyChallenge.id == row.id))
        await session.commit()
        raise HTTPException(status_code=400, detail="انتهت صلاحية التحدي، أعد المحاولة")
    await session.execute(delete(PasskeyChallenge).where(PasskeyChallenge.id == row.id))
    await session.commit()
    return row


# ============================================================
# أدوات مساعدة: حد المحاولات
# ============================================================
# يتحقق من حد محاولات الدخول لكل عنوان
def _rate_limit_login(request: Request) -> None:
    key = (request.client.host if request.client else "") or "unknown"
    now = time.monotonic()
    bucket = [stamp for stamp in _login_attempts.get(key, []) if now - stamp < _LOGIN_WINDOW_SECONDS]
    if len(bucket) >= _LOGIN_MAX_ATTEMPTS:
        raise HTTPException(status_code=429, detail="محاولات كثيرة، حاول بعد دقائق")
    bucket.append(now)
    _login_attempts[key] = bucket


# ============================================================
# موديلات الطلب
# ============================================================
# جسم طلب التحقق من تسجيل مفتاح جديد
class RegisterVerifyModel(BaseModel):
    client_data_json: str = Field(..., min_length=1)
    attestation_object: str = Field(..., min_length=1)
    device_label: Optional[str] = Field(None, max_length=60)
    transports: Optional[List[str]] = None


# جسم طلب التحقق من الدخول بمفتاح
class LoginVerifyModel(BaseModel):
    credential_id: str = Field(..., min_length=1)
    client_data_json: str = Field(..., min_length=1)
    authenticator_data: str = Field(..., min_length=1)
    signature: str = Field(..., min_length=1)
    device_label: Optional[str] = Field(None, max_length=60)


# ============================================================
# 1. خيارات تسجيل مفتاح جديد (يتطلب تسجيل دخول)
# ============================================================
@router.post("/register/options")
async def register_options(request: Request, session: AsyncSession = Depends(get_db)):
    user = _auth_user(request)
    origin, rp_id = _resolve_scope(request)
    uid = str(user["uid"])
    email = str(user.get("email") or "").strip().lower()

    # التحدي والمفاتيح الموجودة على نفس النطاق (لا يتكرر تسجيل نفس الجهاز)
    challenge = wa.b64url_encode(secrets.token_bytes(32))
    await _store_challenge(session, challenge, "register", uid, rp_id)
    existing = (await session.execute(
        select(PasskeyCredential).where(
            PasskeyCredential.user_uid == uid,
            PasskeyCredential.rp_id == rp_id,
        )
    )).scalars().all()

    return {
        "challenge": challenge,
        "rp": {"id": rp_id, "name": RP_NAME},
        "user": {
            "id": wa.b64url_encode(hashlib.sha256(uid.encode("utf-8")).digest()),
            "name": email or uid,
            "displayName": str(user.get("name") or email or uid),
        },
        "pubKeyCredParams": [
            {"type": "public-key", "alg": -7},
            {"type": "public-key", "alg": -257},
        ],
        "timeout": 120000,
        "attestation": "none",
        "authenticatorSelection": {
            "residentKey": "required",
            "requireResidentKey": True,
            "userVerification": "required",
        },
        "excludeCredentials": [
            {"type": "public-key", "id": row.credential_id,
             "transports": [t for t in (row.transports or "").split(",") if t]}
            for row in existing
        ],
    }


# ============================================================
# 2. التحقق من تسجيل المفتاح وتخزين المفتاح العام
# ============================================================
@router.post("/register/verify")
async def register_verify(data: RegisterVerifyModel, request: Request,
                          session: AsyncSession = Depends(get_db)):
    user = _auth_user(request)
    origin, rp_id = _resolve_scope(request)
    uid = str(user["uid"])
    email = str(user.get("email") or "").strip().lower()

    # فك التحدي والتحقق من التصديق
    client_json = wa.b64url_decode(data.client_data_json)
    try:
        import json as _json
        challenge = str(_json.loads(client_json.decode("utf-8")).get("challenge", ""))
    except Exception:
        raise HTTPException(status_code=400, detail="بيانات المتصفح غير صالحة")
    await _consume_challenge(session, challenge, "register", uid)

    try:
        verified = wa.verify_registration(
            client_data_json_b64=data.client_data_json,
            attestation_object_b64=data.attestation_object,
            expected_challenge=challenge,
            rp_id=rp_id,
            allowed_origins={origin},
        )
    except wa.WebAuthnError as exc:
        raise HTTPException(status_code=400, detail=f"تعذر التحقق من المفتاح: {exc}")

    # نفس المفتاح ما يتسجلش مرتين
    exists = (await session.execute(
        select(PasskeyCredential).where(PasskeyCredential.credential_id == verified["credential_id"])
    )).scalar_one_or_none()
    if exists is not None:
        raise HTTPException(status_code=409, detail="هذا المفتاح مسجل بالفعل")

    label = (data.device_label or "").strip() or _label_from_request(request)
    transports = ",".join([t for t in (data.transports or []) if t])[:120] or None

    row = PasskeyCredential(
        id=uuid.uuid4().hex,
        credential_id=verified["credential_id"],
        user_uid=uid,
        email=email,
        public_key=verified["public_key"],
        alg=int(verified["alg"]),
        sign_count=int(verified["sign_count"]),
        rp_id=rp_id,
        device_label=label[:120],
        transports=transports,
        aaguid=verified.get("aaguid"),
        last_used_at=datetime.utcnow(),
    )
    session.add(row)
    await session.commit()

    return {
        "status": "success",
        "passkey": {
            "id": row.id,
            "credential_id": row.credential_id,
            "device_label": row.device_label,
            "created_at": row.created_at.isoformat() if row.created_at else None,
            "last_used_at": row.last_used_at.isoformat() if row.last_used_at else None,
            "rp_id": row.rp_id,
            # إحداثيات المفتاح العام: يخزّنها الجهاز ليتحقق محليًا بدون سيرفر
            "public_key": wa.cose_public_key_coords(row.public_key),
        },
    }


# ============================================================
# 3. خيارات الدخول بالمفتاح (بدون تسجيل دخول)
# ============================================================
@router.post("/login/options")
async def login_options(request: Request, session: AsyncSession = Depends(get_db)):
    _rate_limit_login(request)
    origin, rp_id = _resolve_scope(request)

    # مفتاح قابل للاكتشاف: المتصفح يعرض مفاتيح هذا النطاق (وخيار جهاز آخر بالـQR)
    challenge = wa.b64url_encode(secrets.token_bytes(32))
    await _store_challenge(session, challenge, "login", None, rp_id)
    return {
        "challenge": challenge,
        "rpId": rp_id,
        "timeout": 120000,
        "userVerification": "required",
        "allowCredentials": [],
    }


# ============================================================
# 4. التحقق من الدخول وإصدار جلسة Firebase
# ============================================================
@router.post("/login/verify")
async def login_verify(data: LoginVerifyModel, request: Request,
                       session: AsyncSession = Depends(get_db)):
    _rate_limit_login(request)
    origin, rp_id = _resolve_scope(request)

    row = (await session.execute(
        select(PasskeyCredential).where(PasskeyCredential.credential_id == data.credential_id)
    )).scalar_one_or_none()
    if row is None:
        raise HTTPException(status_code=401, detail="المفتاح غير معروف على هذا الحساب")
    if row.rp_id != rp_id:
        raise HTTPException(status_code=403, detail="هذا المفتاح مسجل على نطاق آخر")

    # فك التحدي ثم التحقق من التوقيع
    try:
        import json as _json
        challenge = str(_json.loads(
            wa.b64url_decode(data.client_data_json).decode("utf-8")
        ).get("challenge", ""))
    except Exception:
        raise HTTPException(status_code=400, detail="بيانات المتصفح غير صالحة")
    await _consume_challenge(session, challenge, "login", None)

    try:
        stored_cose, _ = wa._cbor_decode(wa.b64url_decode(row.public_key), 0)
        public_key, alg = wa.cose_to_public_key(stored_cose)
        result = wa.verify_assertion(
            client_data_json_b64=data.client_data_json,
            authenticator_data_b64=data.authenticator_data,
            signature_b64=data.signature,
            expected_challenge=challenge,
            rp_id=rp_id,
            allowed_origins={origin},
            public_key=public_key,
            alg=int(row.alg) if row.alg else alg,
            stored_sign_count=int(row.sign_count or 0),
        )
    except wa.WebAuthnError as exc:
        raise HTTPException(status_code=401, detail=f"تعذر التحقق من المفتاح: {exc}")

    # تحديث العدّاد وآخر استخدام
    row.sign_count = int(result["sign_count"] or 0)
    row.last_used_at = datetime.utcnow()
    if data.device_label:
        row.device_label = data.device_label.strip()[:120]
    await session.commit()

    # إصدار توكن Firebase للحساب صاحب المفتاح (uid لا يتغير)
    try:
        custom_token = admin_auth.create_custom_token(
            str(row.user_uid),
            {"app_email": row.email},
        )
    except Exception as exc:
        print(f"⚠️ تعذر إصدار توكن الدخول بالمفتاح: {exc}")
        raise HTTPException(status_code=503, detail="تعذر إصدار جلسة الدخول، حاول مرة أخرى")
    if isinstance(custom_token, bytes):
        custom_token = custom_token.decode("utf-8")

    return {
        "status": "success",
        "custom_token": custom_token,
        "uid": row.user_uid,
        "email": row.email,
        # المفتاح المستخدم في الدخول: يربطه الجهاز محليًا للبوابة الأوفلاين
        "passkey": {
            "id": row.id,
            "credential_id": row.credential_id,
            "rp_id": row.rp_id,
            "device_label": row.device_label,
            "public_key": wa.cose_public_key_coords(row.public_key),
        },
    }


# ============================================================
# 5. عرض مفاتيح المستخدم الحالي
# ============================================================
@router.get("")
async def list_passkeys(request: Request, session: AsyncSession = Depends(get_db)):
    user = _auth_user(request)
    rows = (await session.execute(
        select(PasskeyCredential)
        .where(PasskeyCredential.user_uid == str(user["uid"]))
        .order_by(PasskeyCredential.created_at.desc())
    )).scalars().all()
    return {
        "status": "success",
        "passkeys": [
            {
                "id": row.id,
                "credential_id": row.credential_id,
                "device_label": row.device_label or "جهاز",
                "rp_id": row.rp_id,
                "public_key": wa.cose_public_key_coords(row.public_key),
                "created_at": row.created_at.isoformat() if row.created_at else None,
                "last_used_at": row.last_used_at.isoformat() if row.last_used_at else None,
            }
            for row in rows
        ],
    }


# ============================================================
# 6. حذف مفتاح (ملك صاحبه فقط، وممنوع حذف آخر مفتاح)
# ============================================================
@router.delete("/{passkey_id}")
async def delete_passkey(passkey_id: str, request: Request,
                         session: AsyncSession = Depends(get_db)):
    user = _auth_user(request)
    uid = str(user["uid"])

    # المفتاح لازم يكون بتاع نفس المستخدم اللي داخل
    row = (await session.execute(
        select(PasskeyCredential).where(PasskeyCredential.id == passkey_id)
    )).scalar_one_or_none()
    if row is None or row.user_uid != uid:
        raise HTTPException(status_code=404, detail="المفتاح غير موجود")

    # منع حذف آخر مفتاح (الفحص هنا في الباك إند وليس في الفرونت)
    total = len((await session.execute(
        select(PasskeyCredential.id).where(PasskeyCredential.user_uid == uid)
    )).scalars().all())
    if total <= 1:
        raise HTTPException(status_code=409, detail="لا يمكن حذف آخر مفتاح. أضف مفتاحًا آخر أولًا")

    await session.execute(delete(PasskeyCredential).where(PasskeyCredential.id == passkey_id))
    await session.commit()
    return {"status": "success", "deleted": passkey_id}


# ============================================================
# أدوات مساعدة: اسم الجهاز من المتصفح
# ============================================================
# يشتق اسمًا مقروءًا للجهاز من ترويسة المتصفح
def _label_from_request(request: Request) -> str:
    agent = (request.headers.get("user-agent") or "").lower()
    if "iphone" in agent:
        return "iPhone"
    if "ipad" in agent:
        return "iPad"
    if "android" in agent:
        return "Android"
    if "macintosh" in agent or "mac os" in agent:
        return "Mac"
    if "windows" in agent:
        return "Windows"
    if "linux" in agent:
        return "Linux"
    return "جهاز"
