// test/price_display_rule_test.dart
// القاعدة النهائية (قرار إسلام): الظاهر = الصلاحية ∩ مفتاح العرض،
// ومفتاح العرض هو الحاكم الأخير. دالة واحدة لكل الصفحات:
// `priceColumnVisible` / `visiblePriceKeysFor` في services/item_price.dart.
import 'package:flutter_test/flutter_test.dart';

import 'package:islam_app/services/item_price.dart';
import 'package:islam_app/services/permissions_service.dart';
import 'package:islam_app/services/price_types_service.dart';

/// صلاحيات قسم: كل مفاتيح الأسعار مفتوحة (زي حالة إسلام).
void _allPricesOpen(String section) {
  if (section == 'stock') {
    // رصيد المخزون: عرضه من صف «رصيد المخزون»، ومفاتيح صلاحيته زي ما كانت
    // في الصفحة (حركة الجرد) — عشان محدش يفقد عمود شايفه اليوم.
    PermissionsService().debugSetPermissionsForTest({
      'حركة الجرد': {'معاينة': true, 'عرض سعر الجملة': true},
      'رصيد المخزون': {'معاينة': true, 'عرض سعر الجملة': true},
    }, role: 'admin', branches: ['all']);
    return;
  }
  final category = PermissionsService.priceSections[section] ?? section;
  PermissionsService().debugSetPermissionsForTest({
    category: {
      'معاينة': true,
      'عرض سعر الجملة': true,
      'عرض نص الجملة': true,
      'عرض سعر خاص': true,
    },
    if (section == 'stock') 'رصيد المخزون': {'عرض سعر الجملة': true},
    if (section == 'reports') 'التقارير': {'عرض أسعار التكلفة': true},
    if (section == 'returns') 'المبيعات': {
      'معاينة': true,
      'عرض سعر الجملة': true,
      'عرض نص الجملة': true,
      'عرض سعر خاص': true,
    },
  }, role: 'admin', branches: ['all']);
}

List<String> _keys(String section) =>
    visiblePriceKeysFor(section, companyCode: 'C1')
        .map((p) => p.field)
        .toList();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    PriceTypesService.instance.clearMemoryForTest();
    PermissionsService().debugSetPriceDisplayForTest(null);
  });

  tearDown(() {
    PriceTypesService.instance.clearMemoryForTest();
    PermissionsService().debugSetPriceDisplayForTest(null);
  });

  test('مثال إسلام بالحرف: صلاحية بيع + عرض خاص، ومفتاح العرض «عرض خاص» بس',
      () {
    PermissionsService().debugSetPermissionsForTest({
      'المبيعات': {'معاينة': true, 'عرض سعر خاص': true},
    }, role: 'admin', branches: ['all']);
    PermissionsService().debugSetPriceDisplayForTest({
      'sales': ['offer_price'],
    });

    // يشوف عرض خاص بس — ومفيش سعر بيع ولا جملة ولا نص جملة
    expect(_keys('sales'), ['offer_price']);
    expect(priceColumnVisible('sales', 'selling_price', companyCode: 'C1'),
        isFalse);
    expect(priceColumnVisible('sales', 'offer_price', companyCode: 'C1'),
        isTrue);
    expect(priceColumnVisible('sales', 'wholesale_price', companyCode: 'C1'),
        isFalse);
    // خيار واحد → الصفحة بتخفي القائمة المنسدلة (sales_page يفحص < 2)
    expect(allowedItemPricesFor('sales', companyCode: 'C1').length, 1);
  });

  test('الافتراضي لكل قسم = نفس شكل اليوم بالحرف', () {
    // من غير أي إعداد عرض محفوظ (الافتراضي)
    for (final section in ['coding', 'sales', 'returns']) {
      _allPricesOpen(section);
      expect(_keys(section),
          ['selling_price', 'wholesale_price',
           'half_wholesale_price', 'offer_price'],
          reason: section);
    }
    _allPricesOpen('purchases');
    expect(_keys('purchases'), ['wholesale_price'], reason: 'purchases');
    _allPricesOpen('inventory');
    expect(_keys('inventory'), ['selling_price', 'wholesale_price'], reason: 'inventory');
    _allPricesOpen('stock');
    expect(_keys('stock'), ['selling_price', 'wholesale_price'], reason: 'stock');
    _allPricesOpen('reports');
    expect(_keys('reports'), ['selling_price', 'wholesale_price'], reason: 'reports');
  });

  test('التكويد: سعر البيع والجملة بيخضعوا لمفتاح العرض (جديد)', () {
    _allPricesOpen('coding');
    PermissionsService().debugSetPriceDisplayForTest({
      'coding': ['selling_price'],
    });
    expect(_keys('coding'), ['selling_price']);
    expect(priceColumnVisible('coding', 'wholesale_price', companyCode: 'C1'),
        isFalse);

    // ومفتاح العرض لوحده ما بيمنحش صلاحية
    PermissionsService().debugSetPermissionsForTest({
      'التكويد': {'معاينة': true},
    }, role: 'admin', branches: ['all']);
    PermissionsService().debugSetPriceDisplayForTest({
      'coding': ['wholesale_price'],
    });
    expect(priceColumnVisible('coding', 'wholesale_price', companyCode: 'C1'),
        isFalse);
  });

  test('المرتجعات: العرض من صف «المرتجعات» ومفاتيح الصلاحية من المبيعات', () {
    // صلاحية المبيعات مفتوحة، وعرض المرتجعات = عرض خاص بس
    PermissionsService().debugSetPermissionsForTest({
      'المبيعات': {'معاينة': true, 'عرض سعر خاص': true},
    }, role: 'admin', branches: ['all']);
    PermissionsService().debugSetPriceDisplayForTest({
      'returns': ['offer_price'],
    });
    // صف المرتجعات بقى له أثر (قبل كده كان بيتجاهل)
    expect(_keys('returns'), ['offer_price']);
    // والمبيعات ليها إعدادها المستقل (افتراضي = كل المسموح)
    expect(_keys('sales'), ['selling_price', 'offer_price']);
    expect(permissionSectionFor('returns'), 'sales');
  });

  test('المشتريات والجرد ورصيد المخزون والتقارير: عرض ∩ صلاحية', () {
    _allPricesOpen('purchases');
    PermissionsService().debugSetPriceDisplayForTest({
      'purchases': <String>[],
    });
    // مفتاح عرض فاضي = سعر البيع (شبكة الأمان الجديدة)
    expect(_keys('purchases'), ['selling_price']);

    _allPricesOpen('inventory');
    PermissionsService().debugSetPriceDisplayForTest({
      'inventory': ['selling_price'],
    });
    expect(_keys('inventory'), ['selling_price']);

    _allPricesOpen('stock');
    PermissionsService().debugSetPriceDisplayForTest({
      'stock': ['selling_price'],
    });
    expect(_keys('stock'), ['selling_price']);

    _allPricesOpen('reports');
    PermissionsService().debugSetPriceDisplayForTest({
      'reports': <String>[],
    });
    expect(_keys('reports'), ['selling_price']);
  });

  test('حالة سعر واحد: خيار واحد بس (الصفحة تخفي المنسدلة)', () {
    _allPricesOpen('sales');
    PermissionsService().debugSetPriceDisplayForTest({
      'sales': ['selling_price'],
    });
    final options = allowedItemPricesFor('sales', companyCode: 'C1');
    expect(options.length, 1);
    expect(options.first.field, 'selling_price');
  });

  test('حالة مفيش سعر مختار: سعر البيع شبكة أمان في كل قسم', () {
    for (final section in ['sales', 'returns', 'coding', 'purchases',
                           'inventory', 'stock', 'reports']) {
      _allPricesOpen(section);
      PermissionsService().debugSetPriceDisplayForTest({
        section: <String>[],
      });
      expect(_keys(section), ['selling_price'], reason: section);
      expect(allowedItemPricesFor(section, companyCode: 'C1').single.field,
          'selling_price', reason: section);
    }
  });

  group('قاعدة سعر البيع (قرار إسلام ٢٦ ديسمبر)', () {
    test('مفتاح العرض فاضي → سعر البيع بس', () {
      _allPricesOpen('sales');
      PermissionsService().debugSetPriceDisplayForTest({'sales': <String>[]});
      expect(_keys('sales'), ['selling_price']);
    });

    test('مفتاح العرض [عرض خاص] → سعر البيع مخفي وعرض خاص ظاهر وخيار واحد',
        () {
      PermissionsService().debugSetPermissionsForTest({
        'المبيعات': {'معاينة': true, 'عرض سعر خاص': true},
      }, role: 'admin', branches: ['all']);
      PermissionsService().debugSetPriceDisplayForTest({
        'sales': ['offer_price'],
      });
      expect(_keys('sales'), ['offer_price']);
      expect(priceColumnVisible('sales', 'selling_price', companyCode: 'C1'),
          isFalse);
      // خيار واحد → مفيش سهم منسدلة (الصفحة تفحص < 2)
      expect(allowedItemPricesFor('sales', companyCode: 'C1').length, 1);
    });

    test('مفتاح العرض [بيع + جملة] → الاتنين ظاهرين', () {
      _allPricesOpen('sales');
      PermissionsService().debugSetPriceDisplayForTest({
        'sales': ['selling_price', 'wholesale_price'],
      });
      expect(_keys('sales'), ['selling_price', 'wholesale_price']);
    });

    test('مفتاح العرض [عرض خاص] والصلاحية مقفولة → شبكة أمان: سعر البيع', () {
      PermissionsService().debugSetPermissionsForTest({
        'المبيعات': {'معاينة': true},
      }, role: 'admin', branches: ['all']);
      PermissionsService().debugSetPriceDisplayForTest({
        'sales': ['offer_price'],
      });
      expect(_keys('sales'), ['selling_price']);
    });

    test('سعر البيع داخل المفتاح → يظهر', () {
      _allPricesOpen('sales');
      PermissionsService().debugSetPriceDisplayForTest({
        'sales': ['selling_price'],
      });
      expect(priceColumnVisible('sales', 'selling_price', companyCode: 'C1'),
          isTrue);
    });

    test('نفس القاعدة في المرتجعات (قسمها)', () {
      _allPricesOpen('returns');
      PermissionsService().debugSetPriceDisplayForTest({
        'returns': ['offer_price'],
      });
      expect(_keys('returns'), ['offer_price']);
      PermissionsService().debugSetPriceDisplayForTest({
        'returns': <String>[],
      });
      expect(_keys('returns'), ['selling_price']);
    });

    test('التكويد: مفتاح العرض فاضي → سعر البيع بس', () {
      _allPricesOpen('coding');
      PermissionsService().debugSetPriceDisplayForTest({'coding': <String>[]});
      expect(_keys('coding'), ['selling_price']);
    });
  });

  test('حقول الإدخال: الإعداد يخفي العرض ومش بيعطّل الإدخال', () {
    // صلاحية التكلفة مفتوحة، وإعداد العرض مش مخلي «سعر الجملة»
    _allPricesOpen('purchases');
    PermissionsService().debugSetPriceDisplayForTest({
      'purchases': <String>[],
    });
    // العرض اتخفي…
    expect(priceColumnVisible('purchases', 'wholesale_price',
            companyCode: 'C1'),
        isFalse);
    // …وخانة الإدخال لسه شغالة (سطر الشراء لازم يفضل فيه سعره)
    expect(priceInputEnabled('purchases', 'wholesale_price'), isTrue);

    // ونفس الشيء في الجرد
    _allPricesOpen('inventory');
    PermissionsService().debugSetPriceDisplayForTest({
      'inventory': ['selling_price'],
    });
    expect(priceColumnVisible('inventory', 'wholesale_price',
            companyCode: 'C1'),
        isFalse);
    expect(priceInputEnabled('inventory', 'wholesale_price'), isTrue);

    // من غير الصلاحية: الإدخال نفسه مقفول (الخادم بيحسب السعر)
    PermissionsService().debugSetPermissionsForTest({
      'المشتريات': {'معاينة': true},
    }, role: 'admin', branches: ['all']);
    expect(priceInputEnabled('purchases', 'wholesale_price'), isFalse);
  });

  test('مفتاح العرض ما بيمنحش صلاحية في أي قسم', () {
    // مفيش أي مفاتيح أسعار في الصلاحيات، ومفتاح العرض مفتوح للكل
    PermissionsService().debugSetPermissionsForTest({
      'المبيعات': {'معاينة': true},
      'التكويد': {'معاينة': true},
      'المشتريات': {'معاينة': true},
      'حركة الجرد': {'معاينة': true},
      'التقارير': {'معاينة': true},
      'رصيد المخزون': {'معاينة': true},
    }, role: 'admin', branches: ['all']);
    for (final section in ['coding', 'sales', 'purchases', 'inventory',
                           'stock', 'reports']) {
      // سعر البيع علني زي PUBLIC_PRICES، وأي سعر تكلفة مقفول
      expect(priceColumnVisible(section, 'wholesale_price',
              companyCode: 'C1'),
          isFalse, reason: section);
      expect(priceColumnVisible(section, 'offer_price', companyCode: 'C1'),
          isFalse, reason: section);
    }
  });
}
