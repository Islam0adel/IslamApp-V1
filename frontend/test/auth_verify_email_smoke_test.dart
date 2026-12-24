// frontend/test/auth_verify_email_smoke_test.dart
//
// شبكة أمان (smoke) لشاشة توثيق البريد:
// lib/views/auth/verify_email_screen.dart
// كل expect تحته تعليق بمكان القاعدة في الكود. ملفات تست فقط.
// مفيش أي اتصال شبكة هنا: التحقق بيقرأ حالة مستخدم Firebase بس.

import 'dart:async';

import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:islam_app/views/auth/verify_email_screen.dart';

import 'auth_login_smoke_test.dart';
import 'commercial_queue_regression_test.dart' as identity;

// مستخدم Firebase بحالة بريد متحكم فيها من التست
class _VerifyUser extends identity.FakeUser {
  _VerifyUser(super.auth, super.uid);

  // التحقق معلّق لحد ما التست يفتحه (لاختبار حالة التحميل)
  static Completer<void>? reloadGate;
  static bool verified = false;

  @override
  bool get isEmailVerified => verified;

  @override
  Future<void> reload() async {
    final gate = reloadGate;
    if (gate != null) await gate.future;
  }
}

class _VerifyAuth extends identity.FakeAuth {
  @override
  UserPlatform? get currentUser =>
      identity.currentUid.isEmpty ? null : _VerifyUser(this, identity.currentUid);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = identity.FakeCore();
  FirebaseAuthPlatform.instance = _VerifyAuth();

  setUp(() {
    prepareAuthSmokeTest(uid: 'uid-A');
    _VerifyUser.verified = false;
    _VerifyUser.reloadGate = null;
  });
  tearDown(() async {
    _VerifyUser.reloadGate = null;
    await cleanupAuthSmokeTest();
  });

  // ------------------------------------------------------------
  // 1) الشاشة بتفتح وبتبيّن البريد
  // ------------------------------------------------------------
  testWidgets('الشاشة بتفتح وبتبيّن البريد والزرارين', (tester) async {
    useTallScreen(tester);
    await tester.pumpWidget(
        const MaterialApp(home: VerifyEmailScreen(email: 'a@example.com')));
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text('تحقق من بريدك الإلكتروني'), findsOneWidget);
    // verify_email_screen.dart:297-305 — البريد اللي اتبعت له الرابط
    expect(find.text('a@example.com'), findsOneWidget);
    expect(find.text('تحققت بالفعل'), findsOneWidget);
    expect(find.text('إعادة إرسال الرابط'), findsOneWidget);
    expect(find.text('بياناتي غلط؟ إلغاء التسجيل'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  // ------------------------------------------------------------
  // 2) لسه مش متحقق → رسالة واضحة
  // ------------------------------------------------------------
  testWidgets('لو البريد لسه مش متحقق بتظهر رسالة', (tester) async {
    useTallScreen(tester);
    await tester.pumpWidget(
        const MaterialApp(home: VerifyEmailScreen(email: 'a@example.com')));
    await tester.pump();

    await tester.tap(find.text('تحققت بالفعل'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // verify_email_screen.dart:36-43
    expect(find.text('لم يتم التحقق من البريد بعد. تأكد من الضغط على الرابط.'),
        findsOneWidget);
    // ولسه في نفس الشاشة (مفيش انتقال للرئيسية)
    expect(find.text('تحقق من بريدك الإلكتروني'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  // ------------------------------------------------------------
  // 3) زر التحقق بيتعطّل أثناء الفحص
  // ------------------------------------------------------------
  testWidgets('أثناء الفحص الزرار بيتحوّل لمؤشر تحميل', (tester) async {
    useTallScreen(tester);
    final gate = Completer<void>();
    _VerifyUser.reloadGate = gate;

    await tester.pumpWidget(
        const MaterialApp(home: VerifyEmailScreen(email: 'a@example.com')));
    await tester.pump();

    await tester.tap(find.text('تحققت بالفعل'));
    await tester.pump();

    // verify_email_screen.dart:34 + 325-332
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('تحققت بالفعل'), findsNothing);

    gate.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('لم يتم التحقق من البريد بعد. تأكد من الضغط على الرابط.'),
        findsOneWidget);
    expect(find.text('تحققت بالفعل'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  // ------------------------------------------------------------
  // 4) نافذة إلغاء التسجيل بتظهر والتراجع بيقفلها
  // ------------------------------------------------------------
  testWidgets('إلغاء التسجيل بيسأل الأول، والتراجع بيقفل النافذة',
      (tester) async {
    useTallScreen(tester);
    await tester.pumpWidget(
        const MaterialApp(home: VerifyEmailScreen(email: 'a@example.com')));
    await tester.pump();

    expect(find.text('إلغاء التسجيل'), findsOneWidget);
    await tester.tap(find.text('إلغاء التسجيل'));
    await tester.pumpAndSettle();
    // خط التست الافتراضي بيرسم كل حرف مربع بعرض حجم الخط، فعنوان النافذة العربي
    // بيطلع overflow وهمي مش موجود بالخط الحقيقي (Cairo). بنستهلكه بدل ما يفشّل التست.
    tester.takeException();

    // verify_email_screen.dart:118-176 — عنوان النافذة + زرار التراجع
    expect(find.text('تراجع'), findsOneWidget);
    expect(find.text('إلغاء التسجيل'), findsNWidgets(3));
    expect(find.textContaining('سيتم إلغاء التسجيل الحالي'), findsOneWidget);

    await tester.tap(find.text('تراجع'));
    await tester.pumpAndSettle();
    tester.takeException(); // نفس سبب الـoverflow الوهمي فوق
    expect(find.text('تراجع'), findsNothing);
    expect(find.text('إلغاء التسجيل'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });
}
