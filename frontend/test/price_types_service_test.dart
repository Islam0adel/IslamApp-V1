// test/price_types_service_test.dart
// أنواع التسعير من الكاش: الافتراضي والبث.
// «السعر المعروض» بقى لكل مستخدم في بروفايل الصلاحيات (price_display)،
// فالاختبارات بتاعته في price_display_permissions_test.dart.
import 'dart:io';

import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:islam_app/services/cache_partitions.dart';
import 'package:islam_app/services/price_types_service.dart';

import 'commercial_queue_regression_test.dart' as f;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;

  setUpAll(() async {
    FirebasePlatform.instance = f.FakeCore();
    FirebaseAuthPlatform.instance = f.FakeAuth();
    f.currentUid = 'uid-A';
    dir = Directory.systemTemp.createTempSync('price_types_');
    Hive.init(dir.path);
    SharedPreferences.setMockInitialValues(
        {'user_email': 'u@example.invalid', 'company_code': 'C1'});
    CachePartitions.enable();
    CachePartitions.uidOverrideForTest = () => 'uid-A';
    await CachePartitions.activate('uid-A', 'C1');
  });

  tearDownAll(() async {
    CachePartitions.suspend();
    CachePartitions.uidOverrideForTest = null;
    await Hive.close();
    dir.deleteSync(recursive: true);
  });

  setUp(() {
    PriceTypesService.instance.clearMemoryForTest();
  });

  test('بدون كاش: الأنواع والإعداد الافتراضيين', () {
    final types = PriceTypesService.instance.types('C1');
    expect(types.map((t) => t.key).toList(), [
      'selling_price', 'wholesale_price',
      'half_wholesale_price', 'offer_price',
    ]);
    // الافتراضي = نفس اللي المبيعات كانت بتوريه قبل التغيير (كل الأسعار)
    // — لأنه مفيش price_display محفوظ للمستخدم.
    expect(PriceTypesService.instance.displayKeys('C1', 'sales'), [
      'selling_price', 'wholesale_price', 'half_wholesale_price', 'offer_price',
    ]);
    expect(PriceTypesService.instance.displayKeys('C1', 'purchases'),
        ['wholesale_price']);
    expect(PriceTypesService.instance.displayKeys('C1', 'inventory'),
        ['selling_price', 'wholesale_price']);
  });

  test('البث بيحدّث الأنواع والإعداد والقراءة بعد تصفير الذاكرة', () {
    PriceTypesService.instance.applyBroadcast({
      'company_code': 'C1',
      'types': [
        {'id': 1, 'key': 'selling_price', 'name': 'سعر البيع',
         'sort_order': 0, 'is_active': true, 'is_locked': true},
        {'id': 2, 'key': 'wholesale_price', 'name': 'سعر الجملة',
         'sort_order': 1, 'is_active': true, 'is_locked': true},
        {'id': 3, 'key': 'export_price', 'name': 'سعر التصدير',
         'sort_order': 2, 'is_active': true, 'is_locked': false},
        {'id': 4, 'key': 'stopped_price', 'name': 'نوع موقوف',
         'sort_order': 3, 'is_active': false, 'is_locked': false},
      ],
    });

    expect(PriceTypesService.instance.types('C1').map((t) => t.key).toList(),
        ['selling_price', 'wholesale_price', 'export_price']);
    expect(PriceTypesService.instance.allTypes('C1').length, 4);
    expect(PriceTypesService.instance.nameOf('C1', 'export_price'),
        'سعر التصدير');
    // القراءة من الكاش بعد تصفير الذاكرة
    PriceTypesService.instance.clearMemoryForTest();
    expect(PriceTypesService.instance.types('C1').map((t) => t.key).toList(),
        ['selling_price', 'wholesale_price', 'export_price']);
  });

  test('حمولة من غير أنواع ما تمسحش المحفوظ', () {
    PriceTypesService.instance.applyBroadcast({
      'company_code': 'C1',
      'types': [
        {'id': 1, 'key': 'selling_price', 'name': 'سعر البيع',
         'sort_order': 0, 'is_active': true, 'is_locked': true},
      ],
    });
    PriceTypesService.instance.applyBroadcast({'company_code': 'C1'});
    expect(PriceTypesService.instance.types('C1').length, 1);
  });
}
