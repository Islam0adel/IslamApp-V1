// test/ui_pages_screenshots_test.dart
// صور مرجعية لصفحتي «الكود الافتراضى» و«مراجعة صلاحيات الشركة» فاتح/داكن
// على 390 و1440. تُولَّد بـ:
// flutter test --update-goldens test/ui_pages_screenshots_test.dart
import 'dart:convert';

import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:islam_app/core/theme.dart';
import 'package:islam_app/services/code_defaults_service.dart';
import 'package:islam_app/services/page_defaults_service.dart';
import 'package:islam_app/services/permissions_service.dart';
import 'package:islam_app/views/dashboard/code_defaults_page.dart';
import 'package:islam_app/views/dashboard/company_policy_review_page.dart';

import 'commercial_queue_regression_test.dart' as identity;

Map<String, dynamic> _review() => {
      'company_code': 'C1',
      'revision': 1,
      'status': 'legacy_review_required',
      'requires_permission_review': false,
      'active': null,
      'draft': {
        'company_permissions': {
          'المبيعات': {'إضافة': true, 'تعديل': true}
        },
        'admin_profiles': {
          'admin-uid': {
            'operating_permissions': {
              'المبيعات': {'إضافة': true}
            },
            'delegable_permissions': {
              'المبيعات': {'تعديل': true}
            },
            'delegable_branches': ['B2'],
          }
        },
      },
      'source_review_token': 'source-1',
      'branches': [
        {'code': 'B1', 'name': 'فرع العمل'},
        {'code': 'B2', 'name': 'فرع الاستخدام'},
      ],
      'accounts': [
        {
          'document_id': 'admin@example.com',
          'email': 'admin@example.com',
          'name': 'مدير الشركة',
          'role': 'admin',
          'uid': 'admin-uid',
          'status': 'active',
          'is_active': true,
          'lifecycle_pending': false,
          'allowed_branches': ['B2'],
          'permissions': {},
        }
      ],
    };

http.Response _reply(Object value, [int status = 200]) => http.Response(
    jsonEncode(value), status,
    headers: {'content-type': 'application/json; charset=utf-8'});

Future<void> _fonts() async {
  await (FontLoader('Cairo')
        ..addFont(rootBundle.load('assets/fonts/Cairo-Regular.ttf'))
        ..addFont(rootBundle.load('assets/fonts/Cairo-Bold.ttf')))
      .load();
  await (FontLoader('MaterialIcons')
        ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
      .load();
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = identity.FakeCore();
  FirebaseAuthPlatform.instance = identity.FakeAuth();
  setUpAll(_fonts);

  for (final dark in [false, true]) {
    for (final size in [const Size(390, 780), const Size(1440, 900)]) {
      final label = '${dark ? 'dark' : 'light'}_${size.width.toInt()}';

      testWidgets('code defaults page $label', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        SharedPreferences.setMockInitialValues({
          'user_email': 'u@example.invalid',
          'company_code': 'C1',
        });
        PageDefaultsService().clearMemoryForTest();
        CodeDefaultsService.instance.clearMemoryForTest();
        PermissionsService().debugSetPermissionsForTest(
          {
            'الكود الافتراضى': {
              'إظهار الكود الافتراضى': true,
              'تعديل الكود الافتراضى': true,
            },
          },
          role: 'employee',
          branches: ['all'],
        );
        CodeDefaultsService.instance.applyBroadcast({
          'company_code': 'C1',
          'prefix': '2001',
          'item_digits': 5,
          'weight_digits': 5,
          'reserved_digits': 1,
          'decimals': 3,
          'default_unit': 'كيلو',
        });

        await tester.pumpWidget(MaterialApp(
          theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme,
          debugShowCheckedModeBanner: false,
          home: const CodeDefaultsPage(companyCode: 'C1'),
        ));
        await _settle(tester);
        await expectLater(find.byType(MaterialApp),
            matchesGoldenFile('goldens/ui_code_defaults_$label.png'));
      });

      testWidgets('policy review page $label', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        SharedPreferences.setMockInitialValues({'company_code': 'ROOT'});
        identity.currentUid = 'uid-A';
        PermissionsService().debugSetPermissionsForTest({},
            role: 'super_admin', loaded: true, branches: ['all']);

        await http.runWithClient(() async {
          await tester.pumpWidget(MaterialApp(
            theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme,
            debugShowCheckedModeBanner: false,
            builder: (context, child) =>
                Directionality(textDirection: TextDirection.rtl, child: child!),
            home: const CompanyPolicyReviewPage(
                companyCode: 'C1', companyName: 'شركة التجربة'),
          ));
          await tester.pumpAndSettle();
          // نفتح محرر الأقسام عشان كارت الجلاس يبان
          await tester.tap(find.text('سقف صلاحيات الشركة'));
          await tester.pumpAndSettle();
          await expectLater(find.byType(Scaffold),
              matchesGoldenFile('goldens/ui_policy_$label.png'));
          await tester.pumpWidget(const SizedBox.shrink());
        }, () => MockClient((request) async => _reply(_review())));
      });
    }
  }
}
