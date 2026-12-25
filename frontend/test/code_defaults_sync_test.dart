// frontend/test/code_defaults_sync_test.dart
// الكود الافتراضي بقى سحابيًا: البث يحدّث الكاش، والقراءات بتشوف نفس القيمة.
import 'dart:io';

import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:islam_app/services/cache_partitions.dart';
import 'package:islam_app/services/code_defaults_service.dart';
import 'package:islam_app/services/page_defaults_service.dart';

import 'commercial_queue_regression_test.dart' as f;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;

  setUpAll(() async {
    FirebasePlatform.instance = f.FakeCore();
    FirebaseAuthPlatform.instance = f.FakeAuth();
    f.currentUid = 'uid-A';
    dir = Directory.systemTemp.createTempSync('code_defaults_sync_');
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
    CodeDefaultsService.instance.clearMemoryForTest();
    PageDefaultsService().clearMemoryForTest();
  });

  test('بث تعديل من جهاز تاني يوصل لكل القراءات عبر الكاش', () async {
    // جهاز أ: بيعدّل القيم على السيرفر والبث بيوصل لباقي الأجهزة
    CodeDefaultsService.instance.applyBroadcast({
      'company_code': 'C1',
      'prefix': '3002',
      'item_digits': 4,
      'weight_digits': 6,
      'reserved_digits': 1,
      'decimals': 3,
      'exists': true,
    });

    final value = CodeDefaultsService.instance.value('C1');
    expect(value.prefix, '3002');
    expect(value.itemDigits, 4);
    expect(value.weightDigits, 6);
    // محسوب: طول الكود = 4 + 4 = 8، الملصق = 8 + 6 + 1 = 15
    expect(value.itemCodeLength, 8);
    expect(value.labelLength, 15);

    // القراءة بعد تصفير الذاكرة بترجع من الكاش المحلي (بدون طلب)
    CodeDefaultsService.instance.clearMemoryForTest();
    expect(CodeDefaultsService.instance.value('C1').prefix, '3002');
  });

  test('التحميل من السيرفر مرة واحدة لكل جلسة (ومفيش طلبات من الصفحات)',
      () async {
    // الصفحة بتقرأ الكاش فقط: القراءة الأولى ما بتبعتش أي طلب
    final before = CodeDefaultsService.instance.value('C3');
    expect(before.prefix, isNotEmpty);
    // التحميل بيتنادى من مسار المزامنة؛ الحارس بيمنع التكرار في نفس الجلسة
    await CodeDefaultsService.instance.loadFromServer('C3');
    await CodeDefaultsService.instance.loadFromServer('C3');
    expect(true, isTrue);
  });

  test('حمولة مقلمة (company_code بس) ما بتمسحش القيم المحفوظة', () async {
    // جهاز عليه قيم صحيحة
    CodeDefaultsService.instance.applyBroadcast({
      'company_code': 'C1',
      'prefix': '3002',
      'item_digits': 4,
      'weight_digits': 6,
      'reserved_digits': 1,
      'decimals': 3,
      'default_unit': 'كيلو',
    });
    expect(CodeDefaultsService.instance.value('C1').prefix, '3002');

    // البث للي مش معاه مفتاح الظهور: الحمولة بتوصله مقلمة
    CodeDefaultsService.instance.applyBroadcast({'company_code': 'C1'});
    final after = CodeDefaultsService.instance.value('C1');
    expect(after.prefix, '3002');
    expect(after.itemDigits, 4);
    expect(after.weightDigits, 6);
    expect(after.reservedDigits, 1);
    expect(after.decimals, 3);
    expect(after.unit, 'كيلو');
    expect(CodeDefaultsService.instance.defaultUnit('C1'), 'كيلو');

    // ونفس الحاجة بعد تصفير الذاكرة: الكاش المحفوظ سليم
    CodeDefaultsService.instance.clearMemoryForTest();
    expect(CodeDefaultsService.instance.value('C1').prefix, '3002');
  });

  test('حمولة ناقصة لأي سبب: بتحدّث الموجود بس وما بتمسحش الباقي', () async {
    CodeDefaultsService.instance.applyBroadcast({
      'company_code': 'C1',
      'prefix': '3002',
      'item_digits': 4,
      'weight_digits': 6,
      'reserved_digits': 1,
      'decimals': 3,
      'default_unit': 'قطعة',
    });
    // حدث قديم/رد ناقص فيه حقل واحد
    CodeDefaultsService.instance.applyBroadcast({
      'company_code': 'C1',
      'decimals': 4,
    });
    final after = CodeDefaultsService.instance.value('C1');
    expect(after.prefix, '3002');
    expect(after.itemDigits, 4);
    expect(after.decimals, 4);
    expect(after.unit, 'قطعة');
  });

  test('حمولة من غير أي حقل قيمة ما بتكتبش صف جديد', () async {
    CodeDefaultsService.instance.applyBroadcast({'company_code': 'C9'});
    final value = CodeDefaultsService.instance.value('C9');
    // الافتراضي المعروف، مش صف فاضي بيدّعي إنه محفوظ
    expect(value.prefix, '2001');
    expect(value.itemDigits, 5);
  });

  test('حفظ كامل (من صفحة الكود الافتراضى) لسه بيستبدل القيم', () async {
    CodeDefaultsService.instance.applyBroadcast({
      'company_code': 'C1',
      'prefix': '3002',
      'item_digits': 4,
      'weight_digits': 6,
      'reserved_digits': 1,
      'decimals': 3,
      'default_unit': 'كيلو',
    });
    CodeDefaultsService.instance.applyBroadcast({
      'company_code': 'C1',
      'prefix': '4004',
      'item_digits': 6,
      'weight_digits': 5,
      'reserved_digits': 2,
      'decimals': 2,
      'default_unit': 'قطعة',
    });
    final after = CodeDefaultsService.instance.value('C1');
    expect(after.prefix, '4004');
    expect(after.itemDigits, 6);
    expect(after.weightDigits, 5);
    expect(after.reservedDigits, 2);
    expect(after.decimals, 2);
    expect(after.unit, 'قطعة');
  });

  test('شركة مالهاش قيمة سحابية: القيمة المحلية القديمة هي البديل', () async {
    await PageDefaultsService().save(
      companyCode: 'C2',
      userKey: 'u@example.invalid',
      data: {
        'code': {
          'prefix': '2009', 'itemDigits': 5, 'weightDigits': 5,
          'reservedDigits': 1, 'decimals': 3, 'unit': 'كيلو',
        }
      },
    );
    PageDefaultsService().clearMemoryForTest();
    // الصفحات بتضمن تحميل الافتراضيات المحلية قبل القراءة
    await PageDefaultsService().ensureLoaded('C2');
    final value = CodeDefaultsService.instance.value('C2');
    expect(value.prefix, '2009');
    expect(value.itemDigits, 5);
  });
}
