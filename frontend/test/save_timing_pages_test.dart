// TIMING (service-level, real ms) for the remaining save pages. Test-only, never packaged.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:islam_app/models/employee_model.dart';
import 'package:islam_app/models/hr_models.dart';
import 'package:islam_app/models/coding_model.dart';
import 'package:islam_app/models/inventory_model.dart';
import 'package:islam_app/models/supplier_transaction_model.dart';
import 'package:islam_app/models/supplier_settlement_model.dart';
import 'package:islam_app/services/employee_service.dart';
import 'package:islam_app/services/hr_service.dart';
import 'package:islam_app/services/coding_service.dart';
import 'package:islam_app/services/inventory_service.dart';
import 'package:islam_app/services/supplier_service.dart';
import 'package:islam_app/services/supplier_settlement_service.dart';
import 'package:islam_app/services/treasury_transfer_service.dart';
import 'package:islam_app/services/permissions_service.dart';
import 'commercial_queue_regression_test.dart' as f;

String mode = 'ok';
int posts = 0;
final Completer<void> never = Completer<void>();
Future<http.Response> handle(http.Request r) async {
  if (mode == 'offline') throw const SocketException('offline');
  posts++;
  if (mode == 'hung') await never.future;
  Map<String, dynamic> b = {};
  try { b = jsonDecode(r.body) as Map<String, dynamic>; } catch (_) {}
  final rec = {...b, 'serial': 7, 'updated_at': '2026-11-22T00:00:01Z', 'is_deleted': false};
  return http.Response(jsonEncode({'status': 'success', 'success': true, 'id': 5, 'serial': 7, 'updated_at': '2026-11-22T00:00:01Z', 'record': rec}), 200, headers: {'content-type': 'application/json; charset=utf-8'});
}

const pendingBoxes = [
  'employees_pending_box','adjustments_pending_box','hr_pending_box','coding_pending_box',
  'inventory_pending_box','purchases_pending_box','supplier_settlement_pending_box',
  'treasury_pending_box','vacations_pending_box','employee_settings_pending_box',
];
const dataBoxes = ['coding_box','inventory_box','supplier_box','supplier_settlement_box','treasury_effects_box',
  'treasury_transfers_box','daily_transactions_box'];

int qlen() => pendingBoxes.fold(0, (a, n) => a + Hive.box(n).length);

class Page {
  final String name;
  final Future<void> Function() save;
  final Future<void> Function() sync;
  Page(this.name, this.save, this.sync);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = f.FakeCore();
  FirebaseAuthPlatform.instance = f.FakeAuth();
  final pages = <Page>[
    Page('employees', () async { await EmployeeService().saveEmployee(companyCode: 'C1', model: EmployeeModel(code: '5', name: 'موظف', branchCode: 'B1')); },
        () => EmployeeService().syncPendingEmployees('C1')),
    Page('direct_deduction', () async { await HRService().saveAdjustment(model: HRAdjustmentModel(companyCode: 'C1', branchCode: 'B1', employeeCode: 'E1', month: '2026-12', type: 'خصم مباشر', amount: 50)); },
        () => HRService().syncPendingAdjustments('C1')),
    Page('attendance', () async { await HRService().addPendingSave(HRAttendanceModel(companyCode: 'C1', branchCode: 'B1', employeeCode: 'E1', date: '2026-11-22', status: 'present', notes: 'x')); },
        () async { await HRService().commitPending(companyCode: 'C1', employeeCode: 'E1'); }),
    Page('vacations', () async { await HRService().saveVacation(model: HRVacationModel(companyCode: 'C1', branchCode: 'B1', date: '2026-12-10', name: 'إجازة')); },
        () => HRService().syncPendingVacations('C1')),
    Page('employee_settings', () async { await HRService().saveEmployeeSettings(model: HREmployeeSettingsModel(companyCode: 'C1', employeeCode: 'E1')); },
        () => HRService().syncPendingEmployeeSettings('C1')),
    Page('coding', () async { await CodingService().saveCode(companyCode: 'C1', category: 'products', model: CodingModel(code: 'P1', name: 'صنف', branchCode: 'B1')); },
        () => CodingService().syncPendingCoding('C1')),
    Page('inventory', () async { await InventoryService().saveInventory(InventoryModel(companyCode: 'C1', branchCode: 'B1', storeCode: 'S1', date: '2026-11-22', items: [InventoryItem(code: 'P1', name: 'صنف', quantity: 2)])); },
        () => InventoryService().syncPendingInventory('C1')),
    Page('purchases', () async { await SupplierService().saveSupplierTransaction(SupplierTransactionModel(companyCode: 'C1', branchCode: 'B1', storeCode: 'S1', serial: 0, date: '2026-11-22', supplierName: 'مورد', paymentMethod: 'نقدي', treasury: 'الرئيسية', items: [SupplierItem(code: 'P1', name: 'صنف', quantity: 2, price: 10)])); },
        () => SupplierService().syncPendingPurchases('C1')),
    Page('settlements', () async { await SupplierSettlementService().saveSettlement(SupplierSettlementModel(companyCode: 'C1', branchCode: 'B1', supplierName: 'مورد', date: '2026-11-22', serial: 0, amount: 100, paymentMethod: 'نقدي', treasury: 'الرئيسية', statement: 'تسوية', employee: 'أحمد')); },
        () => SupplierSettlementService().syncPendingSettlements('C1')),
    Page('treasury', () async { final s = TreasuryTransferService(); await s.save({'id': s.newId(), 'company_code': 'C1', 'branch_code': 'B1', 'serial': 0, 'from_treasury': 'الرئيسية', 'to_treasury': 'الفرعية', 'amount': 100.0, 'date': '2026-11-22', 'statement': 'نقل', 'employee': 'أحمد'}); },
        () => TreasuryTransferService().syncPendingTransfers('C1')),
  ];
  for (final p in pages) {
    for (final m in ['healthy', 'hung', 'offline']) {
      test('TIMING ${p.name} $m', () async {
        PermissionsService().debugSetPermissionsForTest({'صلاحيات عامة': {'العمل أوفلاين': true}},
            role: 'employee', loaded: true, companyPolicyActive: true);
        SharedPreferences.setMockInitialValues({'company_code': 'C1'});
        await Hive.close();
        final d = Directory.systemTemp.createTempSync('t_');
        Hive.init(d.path);
        for (final n in [...pendingBoxes, ...dataBoxes]) { await Hive.openBox(n); }
        if (!(Platform.environment['NO_CATALOG'] == '1')) { await Hive.box('coding_box').put('C1_items', [{'code': 'P1', 'name': 'صنف'}]); }
        f.currentUid = 'uid-A';
        mode = m == 'healthy' ? 'ok' : m;
        posts = 0;
        await http.runWithClient(() async {
          final sw = Stopwatch()..start();
          Object? err;
          try { await p.save(); } catch (e) { err = e; }
          final ms = sw.elapsedMilliseconds;
          if (m == 'healthy') await Future<void>.delayed(const Duration(milliseconds: 400));
          final qAfter = qlen();
          final postsBefore = posts;
          var upl = '-';
          if (m != 'healthy') {
            if (m == 'hung') await Future<void>.delayed(const Duration(seconds: 22));
            mode = 'ok';
            posts = 0;
            try { await p.sync().timeout(const Duration(seconds: 10)); } catch (_) {}
            await Future<void>.delayed(const Duration(milliseconds: 400));
            upl = 'reconnect: posts=$posts queue_after=${qlen()}';
          }
          // ignore: avoid_print
          print('TIMING ${p.name}/$m: ${ms}ms; queue_after_save=$qAfter posts_before_reconnect=$postsBefore err=${err == null ? 'none' : err.toString().split('\n').first} $upl');
        }, () => MockClient(handle));
      }, timeout: const Timeout(Duration(seconds: 60)));
    }
  }
}
