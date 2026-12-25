// test/permission_catalog_keys_test.dart
// شاشة الصلاحيات وشاشة مراجعة الشركة لازم يعرضوا مفاتيح الكتالوج بالظبط:
// لا مفتاح ملغى ظاهر، ولا مفتاح جديد غايب.
import 'package:flutter_test/flutter_test.dart';
import 'package:islam_app/services/permission_catalog.dart';

// مفاتيح اتلغت في نموذج الـ17 مفتاحًا (لسه ممكن تكون في مستندات قديمة)
const Map<String, List<String>> retiredKeys = {
  'المبيعات': ['تعديل الأسعار'],
  'المشتريات': ['عرض نص الجملة', 'عرض سعر خاص'],
  'حركة الجرد': ['عرض سعر البيع', 'عرض نص الجملة', 'عرض سعر خاص'],
  'التكويد': ['سعر الشراء'],
};

void main() {
  test('كل قسم: المفاتيح المعروضة = مفاتيح الكتالوج بالترتيب', () {
    final catalog = emptyPermissionCatalog();
    for (final section in catalog.keys) {
      final shown = catalogPermissionView(section, const {});
      expect(shown.keys.toList(), catalog[section]!.keys.toList(),
          reason: 'قسم $section');
    }
  });

  test('المفاتيح الملغاة في مستند قديم لا تظهر في أي قسم', () {
    final catalog = emptyPermissionCatalog();
    for (final section in catalog.keys) {
      final stored = <String, dynamic>{
        for (final key in catalog[section]!.keys) key: true,
        ...?retiredKeys[section]?.asMap().map((_, k) => MapEntry(k, true)),
        'مفتاح غريب': true,
      };
      final shown = catalogPermissionView(section, stored);
      expect(shown.keys.toSet(), catalog[section]!.keys.toSet(),
          reason: 'قسم $section');
      for (final retired in retiredKeys[section] ?? const <String>[]) {
        expect(shown.containsKey(retired), isFalse,
            reason: 'المفتاح الملغى $retired ظهر في $section');
      }
      expect(shown.containsKey('مفتاح غريب'), isFalse);
    }
  });

  test('المفاتيح الملغاة مش موجودة في الكتالوج أصلًا', () {
    final catalog = emptyPermissionCatalog();
    retiredKeys.forEach((section, keys) {
      for (final key in keys) {
        expect(catalog[section]!.containsKey(key), isFalse,
            reason: '$section/$key');
      }
    });
  });

  test('«عرض سعر البيع» مش موجود في أي قسم (سعر البيع عام)', () {
    final catalog = emptyPermissionCatalog();
    for (final section in catalog.keys) {
      expect(catalog[section]!.containsKey('عرض سعر البيع'), isFalse,
          reason: section);
    }
    // سعر البيع ظاهر دايمًا في كل الأقسام
    expect(catalog['المبيعات']!.containsKey('تغيير سعر البيع'), isTrue);
  });

  test('«عرض المبالغ» في تسويات الموردين: مفتوح افتراضيًا ولا يضيع', () {
    expect(emptyPermissionCatalog()['تسويات الموردين']!['عرض المبالغ'], isTrue);
    final shown = catalogPermissionView('تسويات الموردين', const {});
    expect(shown['عرض المبالغ'], isTrue);
    final closed =
        catalogPermissionView('تسويات الموردين', const {'عرض المبالغ': false});
    expect(closed['عرض المبالغ'], isFalse);
  });

  test('مفتاح غير معروف: مخفي عن العرض لكن محفوظ عند الحفظ', () {
    final stored = {
      'المشتريات': {
        'معاينة': true,
        'مفتاح جديد من السيرفر': true, // مش في الكتالوج
        'عرض نص الجملة': true, // ملغى
      },
      'قسم جديد من السيرفر': {'أي مفتاح': true},
    };
    final normalized = normalizeStoredPermissions(stored);
    // الملغى اتشال
    expect(normalized['المشتريات']!.containsKey('عرض نص الجملة'), isFalse);
    // غير المعروف اتحفظ
    expect(normalized['المشتريات']!['مفتاح جديد من السيرفر'], isTrue);
    expect(normalized['قسم جديد من السيرفر']!['أي مفتاح'], isTrue);
    // ومع ذلك مش بيتعرض
    final shown = catalogPermissionView('المشتريات', normalized['المشتريات']);
    expect(shown.keys, emptyPermissionCatalog()['المشتريات']!.keys);
    expect(shown.containsKey('مفتاح جديد من السيرفر'), isFalse);
  });

  test('قيم المستند بتتحترم للمفاتيح الموجودة', () {
    final shown = catalogPermissionView('المشتريات', const {
      'عرض سعر الجملة': true,
      'تعديل سعر الجملة': false,
    });
    expect(shown['عرض سعر الجملة'], isTrue);
    expect(shown['تعديل سعر الجملة'], isFalse);
    // مفتاح مش في المستند: افتراضي الكتالوج
    expect(shown['معاينة'], isFalse);
  });
}
