// frontend/test/auth_login_smoke_test.dart
//
// شبكة أمان (smoke) لشاشة الدخول: lib/views/auth/login_screen.dart
// الهدف مش تغطية كاملة: الشاشة تفتح، التحقق الأساسي يشتغل، الإرسال يتعطّل
// أثناء التحميل، ورسالة الخطأ تظهر. كل expect تحته تعليق بمكان القاعدة في
// الكود الأصلي. ملفات تست فقط — مفيش أي تعديل في lib.
//
// الملف ده كمان فيه الـfakes والمساعدات المشتركة اللي باقي ملفات
// auth_*_smoke_test.dart بتستوردها (نفس أسلوب المشروع في
// logout_home_regression_test.dart اللي بيستورد الـfakes من ملف تست تاني).

import 'dart:async';
import 'dart:convert';

import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:islam_app/services/local_session.dart';
import 'package:islam_app/services/passkey_platform_types.dart';
import 'package:islam_app/services/passkey_service.dart';
import 'package:islam_app/views/auth/local_session_guard.dart' show LoginNotice;
import 'package:islam_app/views/auth/login_screen.dart';

import 'commercial_queue_regression_test.dart' as identity;

// ============================================================
// مساعدات مشتركة (بتستوردها باقي ملفات auth_*_smoke_test.dart)
// ============================================================

// رد JSON بنفس ترميز الباك (UTF-8) — من غيره العربي بيرجع مشوّش
http.Response jsonReply(Object body, [int status = 200]) => http.Response(
      body is String ? body : jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

// شاشة عالية عشان كل الحقول والأزرار تبقى ظاهرة والضغط يشتغل.
// العرض 600 مش 420: خط التست الافتراضي بيرسم كل حرف مربع بعرض حجم الخط، فالنص
// العربي بيطلع أعرض من الخط الحقيقي (Cairo) وسطور زي "ليس لديك حساب؟ / إنشاء
// حساب جديد" بتطلع overflow وهمي مش موجود على الجهاز.
void useTallScreen(WidgetTester tester) {
  tester.view.physicalSize = const Size(600, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

// يجهّز حالة نظيفة قبل كل تست: مفيش تفضيلات، مفيش مفاتيح، مفيش مستخدم Firebase
void prepareAuthSmokeTest(
    {String uid = '', Map<String, Object> prefs = const {}}) {
  identity.currentUid = uid;
  SharedPreferences.setMockInitialValues(prefs);
  LoginNotice.pending = null;
  PasskeyService.debugSupported = false;
  PasskeyService.debugCreate = null;
  PasskeyService.debugGet = null;
  PasskeyService.debugGetConditional = null;
  PasskeyService.debugAuthenticatorAvailable = null;
  PasskeyService.debugConditionalAvailable = null;
  PasskeyService.debugSignIn = null;
  PasskeyService.debugUnlockLocal = null;
}

// ينضّف أي جلسة محلية فتحتها التستات
Future<void> cleanupAuthSmokeTest() async {
  await LocalSession.end();
  prepareAuthSmokeTest();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // نفس أسلوب المشروع: fake Firebase بدل أي اتصال حقيقي
  FirebasePlatform.instance = identity.FakeCore();
  FirebaseAuthPlatform.instance = identity.FakeAuth();

  setUp(prepareAuthSmokeTest);
  tearDown(cleanupAuthSmokeTest);

  // ------------------------------------------------------------
  // 1) الشاشة بتفتح
  // ------------------------------------------------------------
  testWidgets('الشاشة بتفتح في وضع كلمة المرور من غير أي استثناء',
      (tester) async {
    useTallScreen(tester);
    await tester.pumpWidget(MaterialApp(home: LoginScreen()));
    await tester.pump(const Duration(milliseconds: 1200));

    expect(tester.takeException(), isNull);
    expect(find.text('تسجيل الدخول'), findsOneWidget);
    expect(find.text('البريد / الموبايل / اسم المستخدم'), findsOneWidget);
    expect(find.text('كلمة المرور'), findsOneWidget);
    expect(find.text('دخول'), findsOneWidget);
    expect(find.text('نسيت كلمة السر؟'), findsOneWidget);
    expect(find.text('إنشاء حساب جديد'), findsOneWidget);
    // login_screen.dart:687 — زرار المفتاح بيظهر بس لو المتصفح يدعم المفاتيح
    expect(find.text('دخول بمفتاح المرور'), findsNothing);

    await tester.pumpWidget(const SizedBox());
  });

  // ------------------------------------------------------------
  // 2) التحقق الأساسي: حقول فاضية
  // ------------------------------------------------------------
  testWidgets('ضغط دخول وحقول فاضية بيعرض رسالة ومش بيبعت أي طلب',
      (tester) async {
    useTallScreen(tester);
    final requests = <http.Request>[];
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(home: LoginScreen()));
      await tester.pump(const Duration(milliseconds: 1200));

      await tester.tap(find.text('دخول'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // login_screen.dart:300-303
      expect(find.text('برجاء ملء البيانات'), findsOneWidget);
      expect(requests, isEmpty);
      await tester.pumpWidget(const SizedBox());
    }, () => MockClient((request) async {
          requests.add(request);
          return jsonReply({'detail': 'غير متوقع'}, 400);
        }));
  });

  // ------------------------------------------------------------
  // 3) زر الإرسال بيتعطّل أثناء التحميل + رسالة رفض السيرفر
  // ------------------------------------------------------------
  testWidgets('أثناء التحميل مفيش زرار دخول، وبعد رفض السيرفر تظهر رسالته',
      (tester) async {
    useTallScreen(tester);
    final gate = Completer<http.Response>();
    final requests = <http.Request>[];

    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(home: LoginScreen()));
      await tester.pump(const Duration(milliseconds: 1200));

      await tester.enterText(
          find.byType(TextField).at(0), ' user@example.com ');
      await tester.enterText(find.byType(TextField).at(1), 'secret123');

      await tester.tap(find.text('دخول'));
      await tester.pump();

      // login_screen.dart:305 + 662-666 — أثناء التحميل المؤشر بدل الزرار
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('دخول'), findsNothing);

      await tester.pump(const Duration(milliseconds: 10));
      // api_service.dart:109-114 — أول خطوة في الدخول تحويل المعرّف
      expect(requests, hasLength(1));
      expect(requests.single.url.path, '/auth/resolve-identifier');
      // login_screen.dart:307-310 — المعرّف بيتبعت مقطوع المسافات
      expect(jsonDecode(requests.single.body)['identifier'], 'user@example.com');

      gate.complete(jsonReply({'detail': 'بيانات الدخول غير صحيحة'}, 400));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // login_screen.dart:313-314 — رسالة السيرفر بتظهر للمستخدم
      expect(find.text('بيانات الدخول غير صحيحة'), findsOneWidget);
      // وبعد ما التحميل خلص الزرار بيرجع
      expect(find.text('دخول'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    }, () => MockClient((request) {
          requests.add(request);
          return gate.future;
        }));
  });

  // ------------------------------------------------------------
  // 4) ملاحظة الفتح الأوفلاين (سبب المنع) بتظهر فوق الكارت
  // ------------------------------------------------------------
  testWidgets('ملاحظة الفتح الأوفلاين بتظهر', (tester) async {
    useTallScreen(tester);
    await tester.pumpWidget(const MaterialApp(
        home: LoginScreen(offlineNotice: 'محتاج نت أول مرة عشان تسجل بصمة')));
    await tester.pump(const Duration(milliseconds: 1200));

    // login_screen.dart:79 + 513-526
    expect(find.text('محتاج نت أول مرة عشان تسجل بصمة'), findsOneWidget);
    // ووضع كلمة المرور لسه موجود
    expect(find.text('دخول'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  // ------------------------------------------------------------
  // 5) متصفح بيدعم المفاتيح ومن غير مفتاح مسجل
  // ------------------------------------------------------------
  testWidgets('زرار الدخول بمفتاح المرور بيظهر لما المتصفح يدعم المفاتيح',
      (tester) async {
    useTallScreen(tester);
    PasskeyService.debugSupported = true;
    // login_screen.dart:166-188 — conditional UI صامت لما مش مدعوم
    PasskeyService.debugConditionalAvailable = () async => false;

    await tester.pumpWidget(MaterialApp(home: LoginScreen()));
    await tester.pump(const Duration(milliseconds: 1200));

    expect(find.text('دخول بمفتاح المرور'), findsOneWidget);
    expect(find.text('البريد / الموبايل / اسم المستخدم'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  // ------------------------------------------------------------
  // 6) جهاز عليه مفتاح مسجل، والمتصفح رفض المفتاح
  // ------------------------------------------------------------
  testWidgets('جهاز عليه مفتاح بيدخل وضع البصمة، ورفض المتصفح بيرجّع كلمة المرور',
      (tester) async {
    useTallScreen(tester);
    SharedPreferences.setMockInitialValues({'passkey_available': true});
    PasskeyService.debugSupported = true;
    PasskeyService.debugConditionalAvailable = () async => false;
    PasskeyService.debugGet = (Map<String, Object?> options) async {
      throw const PasskeyPlatformException('NotSupportedError');
    };

    final gate = Completer<http.Response>();
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(home: LoginScreen()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 10));

      // login_screen.dart:149-155 — مفتاح مسجل يعني وضع البصمة
      expect(find.text('الدخول بالبصمة'), findsOneWidget);
      expect(find.text('دخول بطريقة تانية'), findsOneWidget);

      gate.complete(jsonReply({}));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // login_screen.dart:201-206 — NotSupportedError → رجوع هادئ لكلمة المرور
      expect(find.text('البصمة غير متاحة على هذا المتصفح، ادخل بكلمة المرور'),
          findsOneWidget);
      expect(find.text('البريد / الموبايل / اسم المستخدم'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    }, () => MockClient((request) => gate.future));
  });

  // ------------------------------------------------------------
  // 7) الرجوع لكلمة المرور بالزرار
  // ------------------------------------------------------------
  testWidgets('زرار دخول بطريقة تانية بيرجّع خانات كلمة المرور',
      (tester) async {
    useTallScreen(tester);
    SharedPreferences.setMockInitialValues({'passkey_available': true});
    PasskeyService.debugSupported = true;
    PasskeyService.debugConditionalAvailable = () async => false;

    final gate = Completer<http.Response>();
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(home: LoginScreen()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 10));
      expect(find.text('الدخول بالبصمة'), findsOneWidget);

      await tester.tap(find.text('دخول بطريقة تانية'));
      await tester.pump();

      // login_screen.dart:782-791
      expect(find.text('البريد / الموبايل / اسم المستخدم'), findsOneWidget);
      expect(find.text('كلمة المرور'), findsOneWidget);

      gate.complete(jsonReply({}));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpWidget(const SizedBox());
    }, () => MockClient((request) => gate.future));
  });
}
