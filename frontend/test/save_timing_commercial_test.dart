// TIMING (service-level, real ms): commercial pages. Test-only, never packaged.
import 'dart:async';
import 'dart:io';
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:islam_app/services/commercial_service.dart';
import 'package:islam_app/services/permissions_service.dart';
import 'commercial_queue_regression_test.dart' as b show FakeCore, FakeAuth, currentUid;

String mode = 'ok';
int posts = 0;
final Completer<void> never = Completer<void>();
Future<http.Response> handle(http.Request r) async {
  if (mode == 'offline') throw const SocketException('offline');
  posts++;
  if (mode == 'hung') await never.future;
  return http.Response('{"status":"success","serial":7,"updated_at":"2026-11-22T00:00:01Z"}', 200);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = b.FakeCore();
  FirebaseAuthPlatform.instance = b.FakeAuth();
  for (final sec in ['returns', 'customer-payments', 'transfers']) {
    for (final m in ['healthy', 'hung', 'offline']) {
      test('TIMING $sec $m', () async {
        PermissionsService().debugSetPermissionsForTest({'صلاحيات عامة': {'العمل أوفلاين': true}},
            role: 'employee', loaded: true, companyPolicyActive: true);
        await Hive.close();
        final d = Directory.systemTemp.createTempSync('t_');
        Hive.init(d.path);
        for (final n in ['commercial_pending_box','sales_box','sales_returns_box','customer_payments_box','stock_transfers_box','commercial_stock_events_box']) {
          await Hive.openBox(n);
        }
        b.currentUid = 'uid-A';
        mode = m == 'healthy' ? 'ok' : m;
        posts = 0;
        await http.runWithClient(() async {
          final s = CommercialService();
          final sw = Stopwatch()..start();
          await s.save(sec, {'id': 'x1', 'company_code': 'C1', 'branch_code': 'B1', 'serial': 0, 'qty': 1, 'total': 100.0});
          final ms = sw.elapsedMilliseconds;
          final q0 = Hive.box('commercial_pending_box').length;
          if (m == 'healthy') await Future<void>.delayed(const Duration(milliseconds: 300));
          final qAfter = Hive.box('commercial_pending_box').length;
          var upl = '-';
          if (m != 'healthy') {
            if (m == 'hung') await Future<void>.delayed(const Duration(seconds: 17));
            mode = 'ok';
            posts = 0;
            await s.syncPending('C1');
            await Future<void>.delayed(const Duration(milliseconds: 300));
            upl = 'posts_after_reconnect=$posts queue_after_reconnect=${Hive.box('commercial_pending_box').length}';
          }
          // ignore: avoid_print
          print('TIMING $sec/$m: ${ms}ms tap->saved; queue_after_save=$qAfter (q0=$q0) posts=$posts $upl');
        }, () => MockClient(handle));
      }, timeout: const Timeout(Duration(seconds: 60)));
    }
  }
}
