# backend/tests/test_registration_request_managers.py

"""مدير الشركة يستلم ويقرأ إشعار طلب الانضمام لو عنده صلاحية المراجعة.

Firestore وPush اصطناعيان، والـSQL على ملف SQLite. مفيش أي حساب أو شركة حقيقية.
"""

import asyncio
import copy

from sqlalchemy import select
from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine

from app.core import models, notification_events as events
from app.core.company_policy_store import effective_policy_profile
from app.core.permissions import can_review_registration_requests
from app.routes import auth

APPROVE = 'الموافقة على طلب'
REJECT = 'رفض طلب'
USERS = 'إدارة المستخدمين'
SUPER_EMAIL = 'owner@example.invalid'


# ============================================================
# أدوات: سياسة شركة وبروفايلات
# ============================================================


# يبني سياسة مفعّلة بتمنح مدير واحد إجراءات محددة
def policy(manager_uid, actions, *, ceiling=None):
    rights = {USERS: {action: True for action in (ceiling or actions)}}
    operating = {USERS: {action: True for action in actions}}
    return {
        'company_permissions': rights,
        'admin_profiles': {
            manager_uid: {'operating_permissions': copy.deepcopy(operating),
                          'delegable_permissions': {}},
        },
    }


# يبني بروفايل حساب إداري/موظف
def account(uid, email, company='C1', role='admin', permissions=None, **extra):
    value = {
        'uid': uid, 'email': email, 'role': role, 'company_code': company,
        'status': 'active', 'is_active': True, 'allowed_branches': ['all'],
        'permissions': permissions or {},
    }
    value.update(extra)
    return value


# يطبّق سياسة الشركة على البروفايل زي ما الـmiddleware بيعمل
def projected(profile, configuration, role=None):
    role = role or str(profile.get('role') or 'employee')
    value = effective_policy_profile(profile, configuration, 1, role=role)
    value['role'] = role
    return value


# ============================================================
# أدوات: Firestore اصطناعي
# ============================================================


# مستند مستخدم واحد
class _Document:
    def __init__(self, email, state):
        self.id = email
        self._state = state
        self.exists = state is not None

    # نفس واجهة Firestore
    def get(self):
        return self

    # نفس واجهة Firestore
    def to_dict(self):
        return copy.deepcopy(self._state) if self._state is not None else None


# استعلام where بسيط على مستخدمي شركة
class _Query:
    def __init__(self, source, field, value):
        self._source = source
        self._field = field
        self._value = value

    # بيرجع مستخدمي الشركة المطلوبة
    def stream(self):
        return [
            _Document(email, state)
            for email, state in self._source.records.items()
            if str(state.get(self._field, '')) == str(self._value)
        ]

    # متوافق مع استعلامات limit
    def limit(self, _count):
        return self


# مجموعة users
class _Collection:
    def __init__(self, source):
        self._source = source

    # مستند بإيميل
    def document(self, email):
        return _Document(email, self._source.records.get(str(email).strip().lower()))

    # فلترة بشرط واحد
    def where(self, field, op, value):
        assert op == '=='
        return _Query(self._source, field, value)


# قاعدة Firestore اصطناعية فيها حسابات فقط
class Source:
    def __init__(self, records):
        self.records = {email.lower(): state for email, state in records.items()}

    # بيرجع مجموعة users
    def collection(self, name):
        assert name == 'users'
        return _Collection(self)


# ============================================================
# أدوات: قاعدة SQL
# ============================================================


# ينشئ قاعدة فيها الشركات وسياساتها ورموز الأجهزة
async def _database(tmp_path, monkeypatch, companies, tokens=()):
    engine = create_async_engine('sqlite+aiosqlite:///' + str(tmp_path / 'registration.db'))
    factory = async_sessionmaker(engine, expire_on_commit=False)
    monkeypatch.setattr(auth, 'AsyncSessionLocal', factory)
    monkeypatch.setattr(events, 'AsyncSessionLocal', factory)
    monkeypatch.setattr(events, '_RECIPIENT_CACHE', {})
    monkeypatch.setattr(events, '_RECIPIENT_EPOCH', {})
    async with engine.begin() as connection:
        await connection.run_sync(models.Base.metadata.create_all)
    async with factory() as db:
        for code, configuration in companies.items():
            db.add(models.Company(code=code, name=code, is_active=True))
            if configuration is not None:
                db.add(models.CompanyPermissionPolicy(
                    company_code=code, revision=1, active=configuration, active_revision=1))
        for uid, code, token in tokens:
            db.add(models.UserFcmToken(user_uid=uid, company_code=code, fcm_token=token))
        await db.commit()
    return engine, factory


# ============================================================
# 1) نفس الشرط في الأماكن التلاتة (قراءة/دفع)
# ============================================================


# السوبر أدمن زي ما هو
def test_super_admin_can_review_registration_requests():
    profile = account('root', SUPER_EMAIL, company='01', role='super_admin')
    assert can_review_registration_requests(profile) is True
    assert events._can_view_section(profile, 'registration_requests') is True


# مدير عنده "الموافقة على طلب" يقدر يراجع ويشوف
def test_manager_with_approve_right_can_review():
    configuration = policy('mgr', [APPROVE])
    profile = projected(account('mgr', 'mgr@example.invalid'), configuration)
    assert can_review_registration_requests(profile) is True
    assert events._can_view_section(profile, 'registration_requests') is True


# مدير عنده "رفض طلب" بس كفاية
def test_manager_with_reject_right_can_review():
    configuration = policy('mgr', [REJECT])
    profile = projected(account('mgr', 'mgr@example.invalid'), configuration)
    assert can_review_registration_requests(profile) is True
    assert events._can_view_section(profile, 'registration_requests') is True


# مدير مفعّل له إجراء تاني في إدارة المستخدمين ما يقدرش يراجع
def test_manager_without_review_right_cannot_review():
    configuration = policy('mgr', ['تعديل'])
    profile = projected(account('mgr', 'mgr@example.invalid'), configuration)
    assert can_review_registration_requests(profile) is False
    assert events._can_view_section(profile, 'registration_requests') is False


# الموظف حتى لو عنده المفتاح مش مدير
def test_employee_with_review_right_cannot_review():
    configuration = policy('emp', [APPROVE])
    profile = projected(account('emp', 'emp@example.invalid', role='employee'), configuration)
    assert can_review_registration_requests(profile) is False
    assert events._can_view_section(profile, 'registration_requests') is False


# شركة بدون سياسة مفعّلة: المدير لسه على السلوك القديم (تخطي كامل) زي الواجهة
def test_legacy_admin_without_active_policy_can_review():
    profile = projected(account('mgr', 'mgr@example.invalid'), None)
    assert profile['company_policy_active'] is False
    assert can_review_registration_requests(profile) is True
    assert events._can_view_section(profile, 'registration_requests') is True


# ============================================================
# 2) بوابة الـpush (current_push_allowed)
# ============================================================


# المدير اللي عنده الصلاحية بيعدي بوابة الـpush
def test_push_allowed_for_manager_with_right(tmp_path, monkeypatch):
    async def run():
        engine, _ = await _database(
            tmp_path, monkeypatch, {'C1': policy('mgr', [APPROVE])},
            tokens=[('mgr', 'C1', 'tok-mgr')])
        try:
            source = Source({'mgr@example.invalid': account('mgr', 'mgr@example.invalid')})
            monkeypatch.setattr(events, 'firebase_db', source)
            allowed = await events.current_push_allowed(
                ['tok-mgr'], user_uid='mgr', company_code='C1',
                recipient_email='mgr@example.invalid',
                section='registration_requests', action='add')
            assert allowed is True
        finally:
            await engine.dispose()
    asyncio.run(run())


# المدير اللي من غير الصلاحية مرفوض
def test_push_denied_for_manager_without_right(tmp_path, monkeypatch):
    async def run():
        engine, _ = await _database(
            tmp_path, monkeypatch, {'C1': policy('mgr', ['تعديل'])},
            tokens=[('mgr', 'C1', 'tok-mgr')])
        try:
            source = Source({'mgr@example.invalid': account('mgr', 'mgr@example.invalid')})
            monkeypatch.setattr(events, 'firebase_db', source)
            allowed = await events.current_push_allowed(
                ['tok-mgr'], user_uid='mgr', company_code='C1',
                recipient_email='mgr@example.invalid',
                section='registration_requests', action='add')
            assert allowed is False
        finally:
            await engine.dispose()
    asyncio.run(run())


# مدير من شركة تانية مرفوض حتى لو عنده الصلاحية
def test_push_denied_for_other_company_manager(tmp_path, monkeypatch):
    async def run():
        engine, _ = await _database(
            tmp_path, monkeypatch,
            {'C1': policy('mgr', [APPROVE]), 'C2': policy('mgr2', [APPROVE])},
            tokens=[('mgr2', 'C1', 'tok-mgr2')])
        try:
            source = Source({'mgr2@example.invalid': account('mgr2', 'mgr2@example.invalid', company='C2')})
            monkeypatch.setattr(events, 'firebase_db', source)
            allowed = await events.current_push_allowed(
                ['tok-mgr2'], user_uid='mgr2', company_code='C1',
                recipient_email='mgr2@example.invalid',
                section='registration_requests', action='add')
            assert allowed is False
        finally:
            await engine.dispose()
    asyncio.run(run())


# ============================================================
# 3) بوابة الكتابة (notify_super_admins_of_registration_request)
# ============================================================


# يشغّل دالة الإشعار ويرجع صفوف Neon
async def _notify(factory, request_company):
    await auth.notify_super_admins_of_registration_request(
        request_doc_id='req-1',
        request_data={'name': 'متقدم', 'phone_number': '01000000000', 'email': '',
                      'note': '', 'company_code': request_company},
    )
    async with factory() as db:
        result = await db.execute(select(models.Notification).order_by(models.Notification.id))
        rows = result.scalars().all()
    return rows


# يجهّز المصادر المشتركة لاختبارات الكتابة
def _wire(monkeypatch, records, super_emails=(SUPER_EMAIL,)):
    source = Source(records)
    monkeypatch.setattr(auth, 'db', source)
    monkeypatch.setattr(auth, 'SUPER_ADMIN_EMAILS', set(super_emails))
    pushes = []
    monkeypatch.setattr(auth, 'send_push_to_user_bg', lambda **values: pushes.append(values))
    return source, pushes


# المدير اللي عنده الصلاحية بياخد صف بكود شركته هو
def test_manager_with_right_gets_own_company_row(tmp_path, monkeypatch):
    async def run():
        engine, factory = await _database(tmp_path, monkeypatch, {'C1': policy('mgr', [APPROVE])})
        try:
            source, pushes = _wire(monkeypatch, {
                SUPER_EMAIL: account('root', SUPER_EMAIL, company='01', role='super_admin'),
                'mgr@example.invalid': account('mgr', 'mgr@example.invalid'),
            })
            rows = await _notify(factory, 'C1')
            by_email = {row.recipient_email: row for row in rows}
            assert set(by_email) == {SUPER_EMAIL, 'mgr@example.invalid'}
            assert by_email['mgr@example.invalid'].company_code == 'C1'
            assert by_email[SUPER_EMAIL].company_code == '01'
            assert all(row.section == 'registration_requests' for row in rows)
            assert all(row.entity_id == 'req-1' for row in rows)
            assert [target['user_uid'] for target in pushes] == ['root', 'mgr']
            assert pushes[1]['company_code'] == 'C1'
        finally:
            await engine.dispose()
    asyncio.run(run())


# المدير اللي من غير الصلاحية ماياخدش صف
def test_manager_without_right_gets_no_row(tmp_path, monkeypatch):
    async def run():
        engine, factory = await _database(tmp_path, monkeypatch, {'C1': policy('mgr', ['تعديل'])})
        try:
            source, pushes = _wire(monkeypatch, {
                SUPER_EMAIL: account('root', SUPER_EMAIL, company='01', role='super_admin'),
                'mgr@example.invalid': account('mgr', 'mgr@example.invalid'),
            })
            rows = await _notify(factory, 'C1')
            assert [row.recipient_email for row in rows] == [SUPER_EMAIL]
            assert [target['user_uid'] for target in pushes] == ['root']
        finally:
            await engine.dispose()
    asyncio.run(run())


# مدير شركة تانية ماياخدش صف لطلب مش شركته
def test_other_company_manager_gets_no_row(tmp_path, monkeypatch):
    async def run():
        engine, factory = await _database(tmp_path, monkeypatch, {
            'C1': policy('mgr', [APPROVE]), 'C2': policy('mgr2', [APPROVE])})
        try:
            source, pushes = _wire(monkeypatch, {
                SUPER_EMAIL: account('root', SUPER_EMAIL, company='01', role='super_admin'),
                'mgr2@example.invalid': account('mgr2', 'mgr2@example.invalid', company='C2'),
            })
            rows = await _notify(factory, 'C1')
            assert [row.recipient_email for row in rows] == [SUPER_EMAIL]
        finally:
            await engine.dispose()
    asyncio.run(run())


# طلب بدون شركة: السوبر أدمن بس زي دلوقتي
def test_request_without_company_notifies_super_admin_only(tmp_path, monkeypatch):
    async def run():
        engine, factory = await _database(tmp_path, monkeypatch, {'C1': policy('mgr', [APPROVE])})
        try:
            source, pushes = _wire(monkeypatch, {
                SUPER_EMAIL: account('root', SUPER_EMAIL, company='01', role='super_admin'),
                'mgr@example.invalid': account('mgr', 'mgr@example.invalid'),
            })
            rows = await _notify(factory, '')
            assert [row.recipient_email for row in rows] == [SUPER_EMAIL]
            assert [target['user_uid'] for target in pushes] == ['root']
        finally:
            await engine.dispose()
    asyncio.run(run())


# اللي بيتكتب هو اللي بيتقرأ: كل مستلم يقدر يشوف الصف اللي اتكتب له
def test_every_written_row_is_readable_by_its_recipient(tmp_path, monkeypatch):
    async def run():
        engine, factory = await _database(tmp_path, monkeypatch, {'C1': policy('mgr', [REJECT])})
        try:
            source, pushes = _wire(monkeypatch, {
                SUPER_EMAIL: account('root', SUPER_EMAIL, company='01', role='super_admin'),
                'mgr@example.invalid': account('mgr', 'mgr@example.invalid'),
            })
            rows = await _notify(factory, 'C1')
            assert len(rows) == 2
            configuration = policy('mgr', [REJECT])
            for row in rows:
                profile = source.records[row.recipient_email]
                role = 'super_admin' if profile['role'] == 'super_admin' else 'admin'
                profile = projected(profile, configuration if row.company_code == 'C1' else None, role=role)
                assert events._can_view_section(profile, row.section) is True
                assert profile['company_code'] == row.company_code
        finally:
            await engine.dispose()
    asyncio.run(run())


# شركة لسه بدون سياسة مفعّلة: المدير بياخد صف زي السلوك القديم
def test_legacy_company_manager_gets_row(tmp_path, monkeypatch):
    async def run():
        engine, factory = await _database(tmp_path, monkeypatch, {'C1': None})
        try:
            source, pushes = _wire(monkeypatch, {
                SUPER_EMAIL: account('root', SUPER_EMAIL, company='01', role='super_admin'),
                'mgr@example.invalid': account('mgr', 'mgr@example.invalid'),
            })
            rows = await _notify(factory, 'C1')
            assert [row.recipient_email for row in rows] == [SUPER_EMAIL, 'mgr@example.invalid']
        finally:
            await engine.dispose()
    asyncio.run(run())
