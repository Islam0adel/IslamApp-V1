// test/daily_balance_write_test.dart
// كتابة الأرصدة في بوكس اليومية: مرة واحدة لما القيمة تتغير بس،
// ومفاتيح الأرصدة معروفة للمستمع عشان يتجاهلها.
import 'dart:io';

import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:islam_app/services/cache_partitions.dart';
import 'package:islam_app/services/daily_service.dart';

import 'commercial_queue_regression_test.dart' as f;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = f.FakeCore();
  FirebaseAuthPlatform.instance = f.FakeAuth();
  f.currentUid = 'uid-A';
  late Directory dir;

  setUpAll(() async {
    dir = Directory.systemTemp.createTempSync('daily_write_');
    Hive.init(dir.path);
    await Hive.openBox('coding_box');
    await Hive.openBox('daily_transactions_box');
    await Hive.box('coding_box').put('C1_safes', [
      {'code': '1', 'name': 'A'},
      {'code': '2', 'name': 'B'},
    ]);
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({'company_code': 'C1'});
  });

  test('مفاتيح الأرصدة معروفة ومفاتيح الصفوف لأ', () {
    expect(DailyService.isBalanceKey('C1_balances_all'), isTrue);
    expect(DailyService.isBalanceKey('C1_balances_B1'), isTrue);
    expect(DailyService.isBalanceKey('C1_1'), isFalse);
    expect(DailyService.isBalanceKey(7), isFalse);
  });

  test('كتابة الأرصدة بتحصل مرة واحدة لما القيمة تتغير', () async {
    final box = CachePartitions.box('daily_transactions_box');
    // حالة نضيفة: أي كتابة أرصدة سابقة (من تست تاني) تتشال
    await box.delete('C1_balances_B1');
    final events = <dynamic>[];
    final sub = box.watch().listen((event) => events.add(event.key));
    addTearDown(sub.cancel);

    final service = DailyService();
    await service.getDailySummaryLocal('C1', branchCode: 'B1');
    await service.getDailySummaryLocal('C1', branchCode: 'B1');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final balanceEvents =
        events.where((key) => DailyService.isBalanceKey(key)).length;
    expect(balanceEvents, 1, reason: 'الكتابة اتكررت بنفس القيمة: $events');

    // تغيير حقيقي في الأرصدة بيكتب تاني
    await box.put('C1_9', {
      'company_code': 'C1',
      'branch_code': 'B1',
      'serial': 9,
      'amount': 25.0,
      'type': 'وارد',
      'treasury': 'A',
      'category': 'Income',
      'date': '2026-12-25',
    });
    await service.getDailySummaryLocal('C1', branchCode: 'B1');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(events.where((key) => DailyService.isBalanceKey(key)).length, 2);
  });
}
