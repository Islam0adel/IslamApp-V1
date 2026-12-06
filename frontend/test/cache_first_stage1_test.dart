// المرحلة 1: كاش أولًا — إثبات إن فتح الصفحات مش بيبعت طلبات إجبارية
// خدمات حقيقية + Hive مؤقت على القرص + مصادقة و HTTP وهميين فقط.
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:islam_app/services/notifications_service.dart';
import 'package:islam_app/services/permissions_service.dart';
import 'package:islam_app/services/company_service.dart';
import 'package:islam_app/services/user_service.dart';
import 'package:islam_app/services/read_authorization_snapshot.dart';
import 'commercial_queue_regression_test.dart' as identity;

http.Response reply(Object value) => http.Response(jsonEncode(value), 200,
    headers: {'content-type': 'application/json; charset=utf-8'});

List<Map<String, dynamic>> userRows(String name) => [
      {
        'email': 'target@example.invalid',
        'uid': 'target',
        'name': name,
        'company_code': 'C1',
        'status': 'active'
      }
    ];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = identity.FakeCore();
  FirebaseAuthPlatform.instance = identity.FakeAuth();
  late Directory dir;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('cache_first_stage1_');
    Hive.init(dir.path);
    await Hive.openBox('users_box');
    await Hive.openBox('companies_box');
    await Hive.openBox('notification_settings_box');
    SharedPreferences.setMockInitialValues(
        {'company_code': 'C1', 'user_email': 'owner@example.invalid'});
    identity.currentUid = 'uid-A';
    PermissionsService().debugSetPermissionsForTest({},
        role: 'super_admin', loaded: true, branches: ['all']);
  });

  tearDown(() async {
    await Hive.close();
    dir.deleteSync(recursive: true);
  });

  test('a warm directory serves the page open with zero requests', () async {
    final calls = <String>[];
    await http.runWithClient(() async {
      final companies = CompanyService();
      final users = UserService();
      // التحميل الأول (مرة واحدة) ثم فتح الصفحة عدة مرات.
      await companies.fetchAllCompanies();
      await users.fetchAllUsers(companyCode: 'C1');
      await users.fetchPendingRequests();
      expect(calls.length, 3);

      for (var open = 0; open < 3; open++) {
        await companies.ensureCached();
        await users.ensureUsers(companyCode: 'C1');
        await users.ensureRequests();
        // العرض من الكاش فورًا في كل فتحة.
        expect(companies.getCompaniesFromHive().single['code'], 'C1');
        expect(users.getUsersFromHive(companyCode: 'C1').single['name'],
            'fresh');
      }
      // مفيش أي طلب جديد من فتح الصفحات.
      expect(calls.length, 3);
    }, () => MockClient((request) async {
          calls.add(request.url.path);
          if (request.url.path.endsWith('/companies/all')) {
            return reply([
              {'code': 'C1', 'name': 'One'}
            ]);
          }
          if (request.url.path.endsWith('/company-users'))
            return reply(userRows('fresh'));
          return reply(userRows('request'));
        }));
  });

  test('a stale directory re-reads once in the background and keeps showing',
      () async {
    final calls = <String>[];
    await http.runWithClient(() async {
      final users = UserService();
      await users.fetchAllUsers(companyCode: 'C1');
      expect(calls.length, 1);
      ReadAuthorizationEpoch.invalidate();
      // العرض مستمر بعد تغيّر العهد، واللقطة بقت قديمة.
      expect(users.getUsersFromHive(companyCode: 'C1').single['name'], 'fresh');
      expect(users.hasUsersSnapshot(companyCode: 'C1'), false);
      await users.ensureUsers(companyCode: 'C1');
      expect(calls.length, 2);
      await users.ensureUsers(companyCode: 'C1');
      expect(calls.length, 2);
    }, () => MockClient((request) async {
          calls.add(request.url.path);
          return reply(userRows('fresh'));
        }));
  });

  test('notification settings open reads the device copy without a request',
      () async {
    final box = Hive.box('notification_settings_box');
    await box.put('enabled_daily', true);
    await box.put('retention_days', 90);
    var calls = 0;
    await http.runWithClient(() async {
      await NotificationsService.instance.ensureSettings();
      expect(calls, 0);
    }, () => MockClient((request) async {
          calls++;
          return reply({'sections': {}, 'actions': {}, 'retention_days': 90});
        }));
    expect(NotificationsService.instance.sectionEnabled('daily'), true);
  });
}
