import 'dart:io';
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:islam_app/models/employee_model.dart';
import 'package:islam_app/services/connectivity_state.dart';
import 'package:islam_app/services/employee_service.dart';
import 'package:islam_app/services/permissions_service.dart';
import 'package:islam_app/views/dashboard/sync_page.dart';
import 'commercial_queue_regression_test.dart' as f;

const boxes = [
  'purchases_pending_box','inventory_pending_box','supplier_settlement_pending_box','treasury_pending_box',
  'coding_pending_box','vacations_pending_box','employees_pending_box','adjustments_pending_box',
  'journal_pending_box','employee_settings_pending_box','commercial_pending_box','hr_pending_box','coding_box',
];
bool offlineNet = true;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = f.FakeCore();
  FirebaseAuthPlatform.instance = f.FakeAuth();
  Directory? dir;

  Future<void> setup({bool offlinePerm = true}) async {
    PermissionsService().debugSetPermissionsForTest(
      offlinePerm ? {'صلاحيات عامة': {'العمل أوفلاين': true}} : {},
      role: 'employee', loaded: true, companyPolicyActive: true);
    SharedPreferences.setMockInitialValues({'company_code': 'C1'});
    await Hive.close();
    dir?.deleteSync(recursive: true);
    dir = Directory.systemTemp.createTempSync('sync_');
    Hive.init(dir!.path);
    for (final b in boxes) { await Hive.openBox(b); }
    f.currentUid = 'uid-A';
  }

  Future<http.Response> ok(http.Request r) async {
    if (offlineNet) throw const SocketException('offline');
    return http.Response('{"status":"success","success":true}', 200);
  }

  Future<void> seed() async {
    await http.runWithClient(() async {
      await EmployeeService().saveEmployee(
          companyCode: 'C1', model: EmployeeModel(code: '5', name: 'موظف أ', branchCode: 'B1'));
    }, () => MockClient(ok));
    await Future<void>.delayed(const Duration(milliseconds: 150));
    // عملية مستخدم تاني + مرفوضة لي + مرفوضة لغيري
    await Hive.box('employees_pending_box').put('other', {
      'action': 'save', 'data': {'code': '9', 'name': 'موظف ب'},
      'company_code': 'C1', 'user_uid': 'uid-B', 'revision': 1, 'blocked_conflict': false});
    await Hive.box('journal_pending_box').put('rej-mine', {
      'action': 'save', 'data': {'serial': 3, 'amount': 70, 'statement': 'بيان لي'},
      'company_code': 'C1', 'user_uid': 'uid-A', 'revision': 1, 'blocked_conflict': true, 'last_error': 'مرفوض'});
    await Hive.box('journal_pending_box').put('rej-other', {
      'action': 'save', 'data': {'serial': 4, 'amount': 80, 'statement': 'بيان غيري'},
      'company_code': 'C1', 'user_uid': 'uid-B', 'revision': 1, 'blocked_conflict': true, 'last_error': 'مرفوض'});
  }

  tearDown(() async => Hive.close());

  testWidgets('S1 own ops only: pending tab and rejected tab', (tester) async {
    await tester.runAsync(() async { await setup(); offlineNet = true; await seed(); });
    expect(SyncPage.collectPending('C1').length, 1);
    expect(SyncPage.totalCount('C1'), 2);
    await tester.pumpWidget(const MaterialApp(home: SyncPage(companyCode: 'C1')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('في الانتظار (1)'), findsOneWidget);
    expect(find.textContaining('مرفوضة (1)'), findsOneWidget);
    expect(find.textContaining('موظف أ'), findsOneWidget);
    expect(find.textContaining('موظف ب'), findsNothing);
    await tester.tap(find.textContaining('مرفوضة (1)'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('بيان لي'), findsOneWidget);
    expect(find.textContaining('بيان غيري'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('S2 row re-upload uploads the op once and empties the list', (tester) async {
    await tester.runAsync(() async { await setup(); offlineNet = true; await seed(); });
    await tester.pumpWidget(const MaterialApp(home: SyncPage(companyCode: 'C1')));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(() async { offlineNet = false; });
    var posts = 0;
    await tester.runAsync(() async {
      await http.runWithClient(() async {
        await tester.tap(find.byIcon(Icons.refresh));
        await Future<void>.delayed(const Duration(milliseconds: 600));
      }, () => MockClient((r) { posts++; return ok(r); }));
    });
    await tester.pump(const Duration(seconds: 2));
    expect(posts, 1);
    expect(SyncPage.collectPending('C1'), isEmpty);
    expect(Hive.box('employees_pending_box').containsKey('other'), true,
        reason: 'other user op is untouched');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('S3 no offline permission + offline: re-upload all is refused, op stays', (tester) async {
    await tester.runAsync(() async { await setup(); offlineNet = true; await seed(); });
    await tester.runAsync(() async {
      PermissionsService().debugSetPermissionsForTest({}, role: 'employee', loaded: true, companyPolicyActive: true);
      ConnectivityState.markOffline();
    });
    await tester.pumpWidget(const MaterialApp(home: SyncPage(companyCode: 'C1')));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(() async {
      await tester.tap(find.text('إعادة رفع الكل'));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump(const Duration(milliseconds: 300));
    expect(SyncPage.collectPending('C1').length, 1);
    expect(find.byType(SnackBar), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
  });
}
