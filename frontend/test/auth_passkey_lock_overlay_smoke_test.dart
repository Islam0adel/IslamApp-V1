// frontend/test/auth_passkey_lock_overlay_smoke_test.dart
//
// شبكة أمان (smoke) لبوابة البصمة: lib/views/auth/passkey_lock_overlay.dart
// كل expect تحته تعليق بمكان القاعدة في الكود. ملفات تست فقط.
// الفتح المحلي متحكم فيه من خطاف التست PasskeyService.debugUnlockLocal،
// وتأكيد السيرفر على MockClient — مفيش أي اتصال حقيقي.

import 'dart:async';
import 'dart:convert';

import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:islam_app/services/local_session.dart';
import 'package:islam_app/services/passkey_platform_types.dart';
import 'package:islam_app/services/passkey_service.dart';
import 'package:islam_app/views/auth/passkey_lock_overlay.dart';

import 'auth_login_smoke_test.dart';
import 'commercial_queue_regression_test.dart' as identity;

// مفتاح محلي محفوظ على الجهاز
const _key = LocalPasskeyKey(
  credentialIdB64: 'cred-1',
  rpId: 'localhost',
  uid: 'u1',
  xB64: 'x',
  yB64: 'y',
);

// تفضيلات جهاز عليه مفتاح محفوظ
Map<String, Object> _prefsWithKey({LocalPasskeyKey key = _key}) => {
      PasskeyService.kLocalKeyPref: jsonEncode(key.toJson()),
      PasskeyService.kAvailabilityFlag: true,
    };

Widget _app() => MaterialApp(
      home: PasskeyLockOverlay(child: const Text('التطبيق')),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = identity.FakeCore();
  FirebaseAuthPlatform.instance = identity.FakeAuth();

  setUp(() => prepareAuthSmokeTest(uid: 'u1'));
  tearDown(cleanupAuthSmokeTest);

  // ------------------------------------------------------------
  // 1) مفيش مفتاح محفوظ → مفيش قفل
  // ------------------------------------------------------------
  testWidgets('من غير مفتاح محفوظ مفيش بوابة والتطبيق بيفتح', (tester) async {
    useTallScreen(tester);
    await tester.pumpWidget(_app());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // passkey_lock_overlay.dart:74-94 — مفيش مفتاح → مفيش قفل
    expect(find.text('التطبيق'), findsOneWidget);
    expect(find.text('الدخول بالبصمة'), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
  });

  // ------------------------------------------------------------
  // 2) مفتاح + جلسة نفس صاحب المفتاح → قفل، وبعد الفتح بيرجع
  // ------------------------------------------------------------
  testWidgets('مفتاح محفوظ بيفتح بوابة، والفتح المحلي بيشيلها', (tester) async {
    useTallScreen(tester);
    prepareAuthSmokeTest(uid: 'u1', prefs: _prefsWithKey());

    final gate = Completer<LocalUnlockResult>();
    PasskeyService.debugSupported = true;
    PasskeyService.debugUnlockLocal = () => gate.future;

    final requests = <http.Request>[];
    await http.runWithClient(() async {
      await tester.pumpWidget(_app());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 10));

      // passkey_lock_overlay.dart:84-94 — قفل + محاولة تلقائية
      expect(find.text('الدخول بالبصمة'), findsOneWidget);
      expect(find.text('ادخل بالبصمة'), findsNothing); // busy: المؤشر مكان الزرار
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      // passkey_lock_overlay.dart:225-230 — المحتوى تحت القفل لسه موجود
      expect(find.text('التطبيق'), findsOneWidget);

      gate.complete(const LocalUnlockResult(LocalUnlockStatus.unlocked));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // passkey_lock_overlay.dart:146-154 — القفل اتشال
      expect(find.text('الدخول بالبصمة'), findsNothing);
      expect(find.text('التطبيق'), findsOneWidget);
      // passkey_lock_overlay.dart:193-196 — تأكيد السيرفر بعد الفتح
      expect(requests, hasLength(1));
      expect(requests.single.url.path, '/auth/passkeys');

      await tester.pumpWidget(const SizedBox());
    }, () => MockClient((request) async {
          requests.add(request);
          return jsonReply({
            'passkeys': [
              {'credential_id': 'cred-1'}
            ]
          });
        }));
  });

  // ------------------------------------------------------------
  // 3) المستخدم قفل نافذة البصمة
  // ------------------------------------------------------------
  testWidgets('إلغاء نافذة البصمة بيسيب القفل ويوري تلميح', (tester) async {
    useTallScreen(tester);
    prepareAuthSmokeTest(uid: 'u1', prefs: _prefsWithKey());
    PasskeyService.debugSupported = true;
    PasskeyService.debugUnlockLocal =
        () async => const LocalUnlockResult(LocalUnlockStatus.cancelled);

    await tester.pumpWidget(_app());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // passkey_lock_overlay.dart:155-161
    expect(find.text('اضغط "ادخل بالبصمة" للمحاولة تاني'), findsOneWidget);
    expect(find.text('ادخل بالبصمة'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  // ------------------------------------------------------------
  // 4) استنفاد المحاولات → الزرار يتقفل
  // ------------------------------------------------------------
  testWidgets('استنفاد المحاولات بيقفل زرار البصمة', (tester) async {
    useTallScreen(tester);
    prepareAuthSmokeTest(uid: 'u1', prefs: _prefsWithKey());
    PasskeyService.debugSupported = true;
    PasskeyService.debugUnlockLocal =
        () async => const LocalUnlockResult(LocalUnlockStatus.tooManyFailures);

    await tester.pumpWidget(_app());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // passkey_lock_overlay.dart:162-168
    expect(find.text('تم استنفاد المحاولات. ادخل بكلمة المرور من الإنترنت.'),
        findsOneWidget);
    // passkey_lock_overlay.dart:288 — onPressed بيتحول null
    expect(tester.widget<ElevatedButton>(find.byType(ElevatedButton)).onPressed,
        isNull);
    // وبديل الدخول بكلمة المرور لسه متاح
    expect(find.text('دخول بكلمة المرور'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  // ------------------------------------------------------------
  // 5) الجهاز مش داعم للمفاتيح → مفيش بوابة
  // ------------------------------------------------------------
  testWidgets('جهاز مش داعم للمفاتيح بيكمّل من غير بوابة', (tester) async {
    useTallScreen(tester);
    prepareAuthSmokeTest(uid: 'u1', prefs: _prefsWithKey());
    PasskeyService.debugSupported = false;

    await tester.pumpWidget(_app());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // passkey_lock_overlay.dart:169-176 — unsupported → القفل بيتشال
    expect(find.text('الدخول بالبصمة'), findsNothing);
    expect(find.text('التطبيق'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  // ------------------------------------------------------------
  // 6) المفتاح مش بتاع الجلسة الحالية → مفيش بوابة
  // ------------------------------------------------------------
  testWidgets('مفتاح مستخدم تاني مش بيفتح بوابة على الجلسة الحالية',
      (tester) async {
    useTallScreen(tester);
    prepareAuthSmokeTest(
        uid: 'u1',
        prefs: _prefsWithKey(
            key: const LocalPasskeyKey(
          credentialIdB64: 'cred-1',
          rpId: 'localhost',
          uid: 'u2',
          xB64: 'x',
          yB64: 'y',
        )));
    PasskeyService.debugSupported = true;

    await tester.pumpWidget(_app());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // passkey_lock_overlay.dart:74-81 — uid المفتاح لازم يطابق الجلسة
    expect(find.text('الدخول بالبصمة'), findsNothing);
    expect(find.text('التطبيق'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  // ------------------------------------------------------------
  // 7) فتحنا البصمة للتو في نفس الفتحة → مش نسأل مرتين
  // ------------------------------------------------------------
  testWidgets('بعد فتح أوفلاين بالبصمة مش بيطلب البصمة تاني', (tester) async {
    useTallScreen(tester);
    prepareAuthSmokeTest(uid: 'u1', prefs: _prefsWithKey());
    PasskeyService.debugSupported = true;

    await LocalSession.start(const LocalSessionRecord(
      uid: 'u1',
      email: 'a@b.c',
      companyCode: 'C1',
      userName: 'إسلام',
      companyName: 'شركة',
      credentialId: 'cred-1',
    ));

    await tester.pumpWidget(_app());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // passkey_lock_overlay.dart:85-86
    expect(find.text('الدخول بالبصمة'), findsNothing);
    expect(find.text('التطبيق'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });
}
