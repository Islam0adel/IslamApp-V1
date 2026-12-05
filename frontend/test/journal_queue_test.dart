import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:islam_app/services/daily_service.dart';
import 'package:islam_app/services/journal_cache.dart';
import 'package:islam_app/services/journal_save_intent.dart';
import 'package:islam_app/services/permissions_service.dart';
import 'commercial_queue_regression_test.dart' as f;
import 'journal_save_recovery_test.dart' as r;

Future<void> settle([int ms = 150]) =>
    Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = f.FakeCore();
  FirebaseAuthPlatform.instance = f.FakeAuth();
  late Directory dir;
  late r.JournalServer server;
  final svc = DailyService();

  Future<Map<String, dynamic>> save({int serial = 0, double amount = 10}) {
    final intent = JournalSaveIntent(
        ownerUid: 'uid-A', companyCode: 'C1', branchCode: 'B1', serial: serial);
    return svc.saveTransaction(
        companyCode: 'C1',
        serial: serial,
        treasury: 'A',
        amount: amount,
        statement: 'test',
        category: 'Income',
        date: '2026-11-22',
        type: 'وارد',
        branchCode: 'B1',
        intent: intent);
  }

  Box tx() => Hive.box('daily_transactions_box');
  Box q() => Hive.box('journal_pending_box');
  List<Map> rows() => tx()
      .values
      .whereType<Map>()
      .where((e) => e['company_code'] == 'C1')
      .map((e) => Map.from(e))
      .toList();
  Future<void> run(Future<void> Function() body, [Future<http.Response> Function(http.Request)? h]) =>
      http.runWithClient(body, () => MockClient(h ?? server.handle));

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('journal_q_');
    Hive.init(dir.path);
    await Hive.openBox('daily_transactions_box');
    await Hive.openBox('supplier_settlement_box');
    await Hive.openBox('journal_pending_box');
    f.currentUid = 'uid-A';
    PermissionsService().debugSetPermissionsForTest(
        {
          'حركة الخزينة': {'ادخال اذون': true, 'التعديل': true, 'المعاينة': true},
          'صلاحيات عامة': {'العمل أوفلاين': true},
        },
        role: 'employee',
        branches: ['B1'],
        loaded: true,
        companyPolicyActive: true);
    server = r.JournalServer();
  });
  tearDown(() async {
    await Hive.close();
    dir.deleteSync(recursive: true);
  });

  test('J1 offline: instant local row with temp serial, queued, no loss', () => run(() async {
        final sw = Stopwatch()..start();
        final res = await save();
        sw.stop();
        expect(res['success'], true);
        expect(sw.elapsedMilliseconds, lessThan(1000));
        await settle();
        expect(rows().single['sync_status'], 'pending');
        expect(rows().single['provisional_serial'], true);
        expect(q().length, 1);
      }, (_) async => throw const SocketException('x')));

  test('J2 hung network: save returns without waiting', () async {
    final never = Completer<http.Response>();
    final sw = Stopwatch()..start();
    await run(() async {
      await save();
      sw.stop();
      expect(sw.elapsedMilliseconds, lessThan(1000));
      expect(q().length, 1);
      never.complete(http.Response('x', 503));
      await settle(200);
    }, (_) => never.future);
  });

  test('J3 upload once, temp serial replaced by server serial', () => run(() async {
        await save();
        await settle(400);
        expect(server.posts.length, 1);
        expect(q().isEmpty, true);
        final rs = rows();
        expect(rs.length, 1);
        expect(rs.single['serial'], 1);
        expect(rs.single['provisional_serial'], isNull);
        expect(rs.single['sync_status'], isNull);
      }));

  test('J4 reconnect after offline: exactly one POST, no duplicate row', () async {
    server.mode = 'offline';
    await run(() async {
      await save();
      await settle();
      expect(q().length, 1);
      server.mode = 'ok';
      await svc.syncPendingJournal('C1');
      await settle(300);
      expect(server.posts.length, 1);
      expect(q().isEmpty, true);
      expect(rows().length, 1);
    });
  });

  test('J5 server rejects: rejected list; discard removes the temp row', () async {
    server.mode = '422';
    await run(() async {
      await save();
      await settle(400);
      final rej = svc.rejectedJournal('C1');
      expect(rej.length, 1);
      await svc.discardRejectedJournal('C1', rej.single['_key']);
      expect(rows(), isEmpty);
    });
  });

  test('J6 delete of unsent row: no server row is left behind', () => run(() async {
        server.mode = 'offline';
        await save();
        await settle();
        final serial = rows().single['serial'] as int;
        await svc.deleteTransaction('C1', serial, 'B1');
        expect(rows(), isEmpty);
        server.mode = 'ok';
        await svc.syncPendingJournal('C1');
        await settle(300);
        expect(q().isEmpty, true);
        expect(server.rows, isEmpty);
      }));

  test('J7 delete of server row: local first, DELETE uploaded later', () async {
    final methods = <String>[];
    var online = false;
    await tx().put(JournalCache.key('C1', 'B1', '5'), {
      'company_code': 'C1', 'branch_code': 'B1', 'serial': 5, 'amount': 3, 'treasury': 'A',
      'category': 'Income', 'type': 'وارد', 'is_deleted': false,
    });
    await run(() async {
      await svc.deleteTransaction('C1', 5, 'B1');
      expect(rows(), isEmpty);
      await settle();
      expect(q().length, 1);
      online = true;
      await svc.syncPendingJournal('C1');
      await settle(300);
      expect(methods, ['DELETE']);
      expect(q().isEmpty, true);
    }, (req) async {
      if (!online) throw const SocketException('x');
      methods.add(req.method);
      return http.Response('{}', 200);
    });
  });

  Future<http.Response> editAware(http.Request req) async {
    if (req.method == 'POST') {
      final b = jsonDecode(req.body) as Map<String, dynamic>;
      final s = (b['serial'] as num?)?.toInt() ?? 0;
      if (s > 0 && server.rows.containsKey(s)) {
        server.posts.add(b);
        server.rows[s] = {...server.rows[s]!, ...b, 'updated_at': '2026-11-22T11:00:00'};
        server.receipts[b['operation_id'] as String] = {'serial': s};
        return r.respond(jsonEncode(server.snapshot(b['operation_id'] as String)), 200);
      }
    }
    return server.handle(req);
  }

  test('J8 edit while upload in flight: edit is not lost', () async {
    server.mode = 'hold';
    server.gate = Completer<void>();
    server.started = Completer<void>();
    await run(() async {
      await save(amount: 10);
      await server.started!.future;
      final serial = rows().single['serial'] as int;
      await save(serial: serial, amount: 77);
      server.mode = 'ok';
      server.gate!.complete();
      await settle(600);
      await svc.syncPendingJournal('C1');
      await settle(600);
      expect(q().isEmpty, true, reason: 'both uploaded');
      expect(rows().length, 1);
      expect(rows().single['amount'], 77);
      // الطلب الثاني تعديل على القيد المعتمد (رقم رسمي + نسخة أساس)، مش إنشاء جديد
      expect(server.posts.length, 2);
      expect(server.rows.length, 1);
      expect(server.posts[0]['serial'], 0);
      expect(server.posts[1]['serial'], 1);
      expect(server.posts[1]['amount'], 77);
      expect(server.posts[1]['base_updated_at'], isNotNull);
      expect(server.posts[1]['operation_id'] != server.posts[0]['operation_id'], true);
    }, editAware);
  });
}
