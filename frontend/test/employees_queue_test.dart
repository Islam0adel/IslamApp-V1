import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:islam_app/models/employee_model.dart';
import 'package:islam_app/services/employee_service.dart';
import 'package:islam_app/services/permissions_service.dart';
import 'commercial_queue_regression_test.dart' as f;

EmployeeModel emp(String code, {String name = 'موظف'}) =>
    EmployeeModel(code: code, name: name, branchCode: 'B1');

Future<void> settle([int ms = 120]) =>
    Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = f.FakeCore();
  FirebaseAuthPlatform.instance = f.FakeAuth();
  Directory? dir;
  setUp(() async {
    PermissionsService().debugSetPermissionsForTest(
      {
        'صلاحيات عامة': {'العمل أوفلاين': true},
      },
      role: 'employee',
      loaded: true,
      companyPolicyActive: true,
    );
    SharedPreferences.setMockInitialValues({'company_code': 'C1'});
    await Hive.close();
    dir?.deleteSync(recursive: true);
    dir = Directory.systemTemp.createTempSync('emp_q_');
    Hive.init(dir!.path);
    await Hive.openBox('coding_box');
    await Hive.openBox('employees_pending_box');
    f.currentUid = 'uid-A';
  });
  tearDown(() async => Hive.close());

  List rows() => (Hive.box('coding_box').get('C1_employees') ?? []) as List;
  Box q() => Hive.box('employees_pending_box');

  test('E1 offline: save returns at once, local row pending, op queued',
      () async {
    final calls = <http.Request>[];
    await http.runWithClient(() async {
      final r = await EmployeeService()
          .saveEmployee(companyCode: 'C1', model: emp('5'));
      expect(r['success'], true);
      expect(r['action'], 'pending');
      expect(rows().single['sync_status'], 'pending');
      await settle();
      expect(q().length, 1, reason: 'network failure keeps the op');
    }, () => MockClient((req) async {
          calls.add(req);
          throw const SocketException('offline');
        }));
  });

  test('E2 hung network: save does not wait for the server', () async {
    final never = Completer<http.Response>();
    final sw = Stopwatch()..start();
    await http.runWithClient(() async {
      final r = await EmployeeService()
          .saveEmployee(companyCode: 'C1', model: emp('6'));
      sw.stop();
      expect(r['success'], true);
      expect(sw.elapsedMilliseconds, lessThan(1000));
      expect(q().length, 1);
      never.complete(http.Response('x', 503));
      await settle(200);
    }, () => MockClient((req) => never.future));
  });

  test('E3 reconnect: uploads once, clears queue, marks synced', () async {
    var posts = 0;
    await http.runWithClient(() async {
      await EmployeeService()
          .saveEmployee(companyCode: 'C1', model: emp('7'));
      await settle(300);
      expect(posts, 1);
      expect(q().isEmpty, true);
      expect(rows().single['sync_status'], 'synced');
    }, () => MockClient((req) async {
          posts++;
          return http.Response(jsonEncode({'code': '7', 'action': 'insert'}), 200);
        }));
  });

  test('E4 server rejects duplicate code: op lands in rejected list', () async {
    await http.runWithClient(() async {
      final s = EmployeeService();
      await s.saveEmployee(
          companyCode: 'C1', model: emp('8'), provisionalCode: true);
      await settle(300);
      final rej = s.rejectedEmployees('C1');
      expect(rej.length, 1);
      expect(rej.single['last_error'], 'الكود مستخدم');
      // discard hides the local row
      await s.discardRejectedEmployee('C1', rej.single['_key']);
      expect(rows().where((r) => r['code'] == '8'), isEmpty);
    }, () => MockClient((req) async => http.Response.bytes(
        utf8.encode(jsonEncode({'detail': 'الكود مستخدم'})), 409,
        headers: {'content-type': 'application/json; charset=utf-8'})));
  });

  test('E5 delete wins over pending save and uploads a delete', () async {
    final methods = <String>[];
    var online = false;
    await http.runWithClient(() async {
      final s = EmployeeService();
      await s.saveEmployee(companyCode: 'C1', model: emp('9'));
      await settle();
      expect(q().length, 1);
      final ok = await s.deleteEmployee(companyCode: 'C1', code: '9');
      expect(ok, true);
      expect(rows().where((r) => r['code'] == '9'), isEmpty);
      expect(Map.from(q().values.single)['action'], 'delete');
      await settle();
      online = true;
      await s.syncPendingEmployees('C1');
      await settle();
      expect(methods.last, 'DELETE');
      expect(q().isEmpty, true);
    }, () => MockClient((req) async {
          if (!online) throw const SocketException('offline');
          methods.add(req.method);
          return http.Response('{}', req.method == 'DELETE' ? 404 : 200);
        }));
  });

  test('E6 delete of existing employee uploads in background', () async {
    await Hive.box('coding_box').put('C1_employees', [
      {...emp('3').toMap(), 'company_code': 'C1', 'is_deleted': false}
    ]);
    final paths = <String>[];
    await http.runWithClient(() async {
      final ok = await EmployeeService()
          .deleteEmployee(companyCode: 'C1', code: '3');
      expect(ok, true);
      expect(rows(), isEmpty);
      await settle(300);
      expect(paths.single.endsWith('/employees/delete/C1/3'), true);
      expect(q().isEmpty, true);
    }, () => MockClient((req) async {
          paths.add(req.url.path);
          return http.Response('{}', 200);
        }));
  });
}
