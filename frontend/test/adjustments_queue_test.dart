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
import 'package:islam_app/models/hr_models.dart';
import 'package:islam_app/services/hr_service.dart';
import 'package:islam_app/services/permissions_service.dart';
import 'commercial_queue_regression_test.dart' as f;

HRAdjustmentModel adj({int? id}) => HRAdjustmentModel(
    id: id,
    companyCode: 'C1',
    branchCode: 'B1',
    employeeCode: 'E1',
    month: '2026-12',
    type: 'خصم مباشر',
    amount: 50);

Future<void> settle([int ms = 120]) =>
    Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = f.FakeCore();
  FirebaseAuthPlatform.instance = f.FakeAuth();
  Directory? dir;
  setUp(() async {
    PermissionsService().debugSetPermissionsForTest(
      {'صلاحيات عامة': {'العمل أوفلاين': true}},
      role: 'employee',
      loaded: true,
      companyPolicyActive: true,
    );
    SharedPreferences.setMockInitialValues({'company_code': 'C1'});
    await Hive.close();
    dir?.deleteSync(recursive: true);
    dir = Directory.systemTemp.createTempSync('adj_q_');
    Hive.init(dir!.path);
    await Hive.openBox('coding_box');
    await Hive.openBox('adjustments_pending_box');
    f.currentUid = 'uid-A';
  });
  tearDown(() async => Hive.close());

  List rows() => (Hive.box('coding_box').get('C1_hr_adjustments') ?? []) as List;
  Box q() => Hive.box('adjustments_pending_box');

  test('A1 offline: instant local row + queued', () async {
    await http.runWithClient(() async {
      final r = await HRService().saveAdjustment(model: adj());
      expect(r['success'], true);
      expect(rows().single['sync_status'], 'pending');
      expect(rows().single['id'] < 0, true);
      await settle();
      expect(q().length, 1);
    }, () => MockClient((req) async => throw const SocketException('x')));
  });

  test('A2 hung network: no wait', () async {
    final never = Completer<http.Response>();
    final sw = Stopwatch()..start();
    await http.runWithClient(() async {
      await HRService().saveAdjustment(model: adj());
      sw.stop();
      expect(sw.elapsedMilliseconds, lessThan(1000));
      expect(q().length, 1);
      never.complete(http.Response('x', 503));
      await settle(200);
    }, () => MockClient((req) => never.future));
  });

  test('A3 upload once, ack renumbers local row', () async {
    var posts = 0;
    await http.runWithClient(() async {
      await HRService().saveAdjustment(model: adj());
      await settle(300);
      expect(posts, 1);
      expect(q().isEmpty, true);
      expect(rows().single['id'], 77);
      expect(rows().single['sync_status'], 'synced');
    }, () => MockClient((req) async {
          posts++;
          return http.Response(jsonEncode({'id': 77, 'action': 'insert'}), 200);
        }));
  });

  test('A4 server rejects: rejected list, discard removes local row', () async {
    await http.runWithClient(() async {
      final s = HRService();
      await s.saveAdjustment(model: adj());
      await settle(300);
      final rej = s.rejectedAdjustments('C1');
      expect(rej.length, 1);
      expect(rej.single['last_error'], 'الشهر مقفل');
      await s.discardRejectedAdjustment('C1', rej.single['_key']);
      expect(rows(), isEmpty);
    }, () => MockClient((req) async => http.Response.bytes(
        utf8.encode(jsonEncode({'detail': 'الشهر مقفل'})), 400,
        headers: {'content-type': 'application/json; charset=utf-8'})));
  });

  test('A5 delete of unsent row just drops the queued save', () async {
    await http.runWithClient(() async {
      final s = HRService();
      await s.saveAdjustment(model: adj());
      await settle();
      final id = rows().single['id'] as int;
      expect(await s.deleteAdjustment(companyCode: 'C1', adjustmentId: id), true);
      expect(rows(), isEmpty);
      expect(q().isEmpty, true);
    }, () => MockClient((req) async => throw const SocketException('x')));
  });

  test('A6 delete of server row queues delete, uploads after reconnect',
      () async {
    final methods = <String>[];
    var online = false;
    await Hive.box('coding_box').put('C1_hr_adjustments', [
      {...adj(id: 5).toMap()}
    ]);
    await http.runWithClient(() async {
      final s = HRService();
      expect(await s.deleteAdjustment(companyCode: 'C1', adjustmentId: 5), true);
      expect(rows(), isEmpty);
      await settle();
      expect(Map.from(q().values.single)['action'], 'delete');
      online = true;
      await s.syncPendingAdjustments('C1');
      await settle();
      expect(methods, ['DELETE']);
      expect(q().isEmpty, true);
    }, () => MockClient((req) async {
          if (!online) throw const SocketException('x');
          methods.add(req.method);
          return http.Response('{}', 200);
        }));
  });
}
