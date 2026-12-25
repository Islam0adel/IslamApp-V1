// اختبار إعدادات الكود الافتراضي وحفظ افتراضيات الصفحات
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:islam_app/services/page_defaults_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('CodeDefaults', () {
    test('القيم الافتراضية: بادئة 2001 وصنف 5 ووزن 5 ومحجوز 1', () {
      const code = CodeDefaults();
      expect(code.prefix, '2001');
      expect(code.itemCodeLength, 9);
      expect(code.labelLength, 15);
      expect(code.maxWeight, 99.999);
    });

    test('نموذج كود الصنف والملصق بالشكل المتوقع', () {
      const code = CodeDefaults();
      expect(code.sampleItemCode, '200100001');
      // الوزن 10 كيلو = 10000 مع 3 خانات عشرية
      expect(code.sampleLabel, '200100001100000');
    });

    test('البادئة برقمين والصنف بخمسة', () {
      const code = CodeDefaults(prefix: '20', itemDigits: 5);
      expect(code.itemCodeLength, 7);
      expect(code.labelLength, 13);
      expect(code.sampleItemCode, '2000001');
    });

    test('الخانات العشرية بتغير أقصى وزن', () {
      const code = CodeDefaults(decimals: 2);
      expect(code.maxWeight, 999.99);
    });

    test('قيم بره المدى بتتقص للنطاق', () {
      final code = CodeDefaults.fromMap({
        'prefix': '2001',
        'itemDigits': 0,
        'weightDigits': 99,
        'reservedDigits': 9,
        'decimals': 9,
      });
      // نفس حدود السيرفر (routes/settings.py): الأرقام 1..8 والعشرية 0..6
      expect(code.itemDigits, 1);
      expect(code.weightDigits, 8);
      expect(code.reservedDigits, 8);
      expect(code.decimals, 6);
    });

    test('بادئة مش أرقام بترجع للافتراضي', () {
      final code = CodeDefaults.fromMap({'prefix': 'AB12'});
      expect(code.prefix, '2001');
    });

    test('خريطة فاضية بترجع القيم الافتراضية', () {
      final code = CodeDefaults.fromMap(null);
      expect(code.toMap()['prefix'], '2001');
      expect(code.toMap()['decimals'], 3);
    });
  });

  group('PageDefaultsService', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('الحفظ والقراءة والمسح', () async {
      final service = PageDefaultsService();
      await service.clear(companyCode: 'C9', userKey: 'u9');
      await service.save(
        companyCode: 'C9',
        userKey: 'u9',
        data: {
          'sales': {'store': '3', 'customer': '7'},
        },
      );

      final loaded = await service.load(companyCode: 'C9', userKey: 'u9');
      expect((loaded['sales'] as Map)['store'], '3');
      expect(service.valueOf('C9', 'sales', 'store'), '3');
      expect(service.valueOf('C9', 'sales', 'seller'), isNull);

      await service.clear(companyCode: 'C9', userKey: 'u9');
      final afterClear = await service.load(companyCode: 'C9', userKey: 'u9');
      expect(afterClear.isEmpty, true);
      expect(service.valueOf('C9', 'sales', 'store'), isNull);
    });

    test('إعدادات الكود بترجع الافتراضي لو مش محفوظة', () async {
      final service = PageDefaultsService();
      await service.clear(companyCode: 'C8', userKey: 'u8');
      expect(service.codeDefaults('C8').prefix, '2001');
    });

    test('إعدادات الكود المحفوظة بتتقرا', () async {
      final service = PageDefaultsService();
      await service.save(
        companyCode: 'C7',
        userKey: 'u7',
        data: {
          'code': {
            'prefix': '30',
            'itemDigits': 4,
            'weightDigits': 6,
            'reservedDigits': 0,
            'decimals': 2,
          },
        },
      );
      final code = service.codeDefaults('C7');
      expect(code.prefix, '30');
      expect(code.itemDigits, 4);
      expect(code.weightDigits, 6);
      // reservedDigits المحفوظ 0 مرفوض عند السيرفر فيتقص لـ1: 6 + 6 + 1 = 13
      expect(code.reservedDigits, 1);
      expect(code.labelLength, 13);
    });
  });
}
