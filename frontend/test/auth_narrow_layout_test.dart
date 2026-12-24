// test/auth_narrow_layout_test.dart
//
// فحص تخطيط الشاشات الضيقة (320 و360 نقطة) بخط التطبيق الحقيقي.
//
// ليه ملف منفصل: خط التست الافتراضي في فلاتر بيرسم كل حرف مربع بعرض حجم الخط،
// فالنص العربي بيطلع أعرض بكتير من الحقيقة وبيولّد overflow وهمي. هنا بنحمّل
// خط التطبيق (Cairo) من assets، فالمقاسات اللي بنفحصها هي اللي المستخدم بيشوفها.
//
// اللي بنفحصه: شاشة الدخول ونافذة "إلغاء التسجيل" — السطور اللي فيها نص عربي
// جنب نص تاني (Row) على أضيق عرضين مستخدمين.
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle, FontLoader;
import 'package:flutter_test/flutter_test.dart';

import 'package:islam_app/core/theme.dart';
import 'package:islam_app/views/auth/login_screen.dart';
import 'package:islam_app/views/auth/verify_email_screen.dart';

import 'auth_login_smoke_test.dart' as smoke;
import 'commercial_queue_regression_test.dart' as identity;

// يحمّل خط التطبيق الحقيقي في بيئة التست
Future<void> loadAppFont() async {
  final loader = FontLoader('Cairo')
    ..addFont(rootBundle.load('assets/fonts/Cairo-Regular.ttf'))
    ..addFont(rootBundle.load('assets/fonts/Cairo-Bold.ttf'));
  await loader.load();
}

// يضبط عرض الشاشة بالنقاط (مع نسبة بكسل 1 عشان العرض = النقاط)
void useWidth(WidgetTester tester, double width) {
  tester.view.physicalSize = Size(width, 1200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = identity.FakeCore();
  FirebaseAuthPlatform.instance = identity.FakeAuth();

  // الخط بيحمّل مرة واحدة قبل أي شجرة ويدجت: تحميله جوه تست بيجدول فريم
  // إضافي بعد تفكيك الشجرة، وده بيفشّل التست لما يشتغل مع ملفات تانية.
  setUpAll(loadAppFont);
  setUp(smoke.prepareAuthSmokeTest);
  tearDown(smoke.cleanupAuthSmokeTest);

  for (final width in const [320.0, 360.0]) {
    testWidgets('شاشة الدخول على عرض ${width.toInt()} من غير overflow',
        (tester) async {
      useWidth(tester, width);
      // بثيم التطبيق الحقيقي عشان الخط يبقى Cairo زي الجهاز
      await tester.pumpWidget(
          MaterialApp(theme: AppTheme.lightTheme, home: LoginScreen()));
      await tester.pump(const Duration(milliseconds: 1200));

      // login_screen.dart:569 — سطر "ليس لديك حساب؟ / إنشاء حساب جديد"
      expect(find.text('ليس لديك حساب؟'), findsOneWidget);
      expect(find.text('إنشاء حساب جديد'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('نافذة إلغاء التسجيل على عرض ${width.toInt()} من غير overflow',
        (tester) async {
      useWidth(tester, width);
      await tester.pumpWidget(MaterialApp(
          theme: AppTheme.lightTheme,
          home: const VerifyEmailScreen(email: 'a@example.com')));
      await tester.pump();

      await tester.tap(find.text('إلغاء التسجيل'));
      await tester.pumpAndSettle();

      // verify_email_screen.dart:125-142 — عنوان النافذة (أيقونة + نص)
      expect(find.text('تراجع'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox());
    });
  }
}
