// frontend/test/auth_forgot_password_smoke_test.dart
//
// شبكة أمان (smoke) لشاشة استعادة كلمة المرور:
// lib/views/auth/forgot_password_screen.dart
// كل expect تحته تعليق بمكان القاعدة في الكود. ملفات تست فقط.
//
// مسار النجاح (إرسال إيميل Firebase) مش متغطي: بيحتاج
// FirebaseAuth.sendPasswordResetEmail والـfake الموجود مش بينفّذه.

import 'dart:async';
import 'dart:convert';

import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:islam_app/views/auth/forgot_password_screen.dart';

import 'auth_login_smoke_test.dart';
import 'commercial_queue_regression_test.dart' as identity;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = identity.FakeCore();
  FirebaseAuthPlatform.instance = identity.FakeAuth();

  setUp(prepareAuthSmokeTest);
  tearDown(cleanupAuthSmokeTest);

  // ------------------------------------------------------------
  // 1) الشاشة بتفتح
  // ------------------------------------------------------------
  testWidgets('الشاشة بتفتح من غير أي استثناء', (tester) async {
    useTallScreen(tester);
    await tester.pumpWidget(MaterialApp(home: ForgotPasswordScreen()));
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text('استعادة كلمة المرور'), findsOneWidget);
    expect(find.text('البريد الإلكتروني'), findsOneWidget);
    expect(find.text('إرسال إيميل إعادة التعيين'), findsOneWidget);
    expect(find.text('رجوع لتسجيل الدخول'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  // ------------------------------------------------------------
  // 2) التحقق: فاضي
  // ------------------------------------------------------------
  testWidgets('بريد فاضي بيعرض رسالة ومش بيبعت طلب', (tester) async {
    useTallScreen(tester);
    final requests = <http.Request>[];
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(home: ForgotPasswordScreen()));
      await tester.pump();

      await tester.tap(find.text('إرسال إيميل إعادة التعيين'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // forgot_password_screen.dart:31-37
      expect(find.text('برجاء إدخال البريد الإلكتروني'), findsOneWidget);
      expect(requests, isEmpty);
      await tester.pumpWidget(const SizedBox());
    }, () => MockClient((request) async {
          requests.add(request);
          return jsonReply({'exists': false});
        }));
  });

  // ------------------------------------------------------------
  // 3) التحقق: صيغة البريد
  // ------------------------------------------------------------
  testWidgets('بريد بصيغة غلط بيعرض رسالة ومش بيبعت طلب', (tester) async {
    useTallScreen(tester);
    final requests = <http.Request>[];
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(home: ForgotPasswordScreen()));
      await tester.pump();

      await tester.enterText(find.byType(TextField), 'abc');
      await tester.tap(find.text('إرسال إيميل إعادة التعيين'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // forgot_password_screen.dart:39-45
      expect(find.text('صيغة البريد الإلكتروني غير صحيحة'), findsOneWidget);
      expect(requests, isEmpty);
      await tester.pumpWidget(const SizedBox());
    }, () => MockClient((request) async {
          requests.add(request);
          return jsonReply({'exists': false});
        }));
  });

  // ------------------------------------------------------------
  // 4) زر الإرسال بيتعطّل أثناء التحميل + البريد بيتبعت lowercase
  // ------------------------------------------------------------
  testWidgets('أثناء التحميل مفيش زرار، والبريد بيتبعت بحروف صغيرة',
      (tester) async {
    useTallScreen(tester);
    final gate = Completer<http.Response>();
    final requests = <http.Request>[];

    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(home: ForgotPasswordScreen()));
      await tester.pump();

      await tester.enterText(find.byType(TextField), 'User@Example.com');
      await tester.tap(find.text('إرسال إيميل إعادة التعيين'));
      await tester.pump();

      // forgot_password_screen.dart:47-50 + 226-229
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('إرسال إيميل إعادة التعيين'), findsNothing);

      await tester.pump(const Duration(milliseconds: 10));
      expect(requests, hasLength(1));
      expect(requests.single.url.path, '/auth/check-email');
      // forgot_password_screen.dart:29 — lowercase قبل أي استخدام
      expect(jsonDecode(requests.single.body)['email'], 'user@example.com');

      gate.complete(jsonReply({'exists': false}));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // forgot_password_screen.dart:68-75
      expect(find.text('لا يوجد حساب مسجل بهذا البريد الإلكتروني'),
          findsOneWidget);
      expect(find.text('إرسال إيميل إعادة التعيين'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    }, () => MockClient((request) {
          requests.add(request);
          return gate.future;
        }));
  });

  // ------------------------------------------------------------
  // 5) حساب لم يكمل التسجيل
  // ------------------------------------------------------------
  testWidgets('حساب لم يكمل التسجيل بياخد رسالة تواصل مع الإدارة',
      (tester) async {
    useTallScreen(tester);
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(home: ForgotPasswordScreen()));
      await tester.pump();

      await tester.enterText(find.byType(TextField), 'user@example.com');
      await tester.tap(find.text('إرسال إيميل إعادة التعيين'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // forgot_password_screen.dart:77-84
      expect(find.text('حسابك لم يكمل التسجيل بعد. يرجى التواصل مع الإدارة.'),
          findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    }, () => MockClient((request) async =>
        jsonReply({'exists': true, 'needs_completion': true})));
  });
}
