// بوابات أسعار الخدمات: مفاتيح القسم مش الاتحاد (canViewCostPrices).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:islam_app/services/permission_hierarchy.dart';

void main() {
  test('خدمات المشتريات والجرد ما تستخدمش canViewCostPrices كبوابة', () {
    for (final path in const [
      'lib/services/supplier_service.dart',
      'lib/services/inventory_service.dart',
    ]) {
      final source = File(path).readAsStringSync();
      expect(source.contains('canViewCostPrices'), isFalse,
          reason: '$path لسه بيستخدم اتحاد الأقسام');
    }
    expect(
        File('lib/services/supplier_service.dart')
            .readAsStringSync()
            .contains("visiblePricesFor('purchases')"),
        isTrue);
    expect(
        File('lib/services/inventory_service.dart')
            .readAsStringSync()
            .contains("visiblePricesFor('inventory')"),
        isTrue);
  });

  test('حق التكلفة في التكويد ما يفتحش المشتريات ولا الجرد', () {
    final perms = <String, dynamic>{
      'التكويد': {'عرض سعر الجملة': true},
    };
    // المفتاح القديم «سعر الشراء» اتشال من الكتالوج، فما بقاش بيمنح حاجة
    expect(PermissionHierarchy.allows(perms, 'التكويد', 'سعر الشراء'), isFalse);
    expect(PermissionHierarchy.allows(perms, 'التكويد', 'عرض سعر الجملة'),
        isTrue);
    expect(PermissionHierarchy.allows(perms, 'المشتريات', 'عرض سعر الجملة'),
        isFalse);
    expect(PermissionHierarchy.allows(perms, 'حركة الجرد', 'عرض سعر الجملة'),
        isFalse);
  });

  test('الاسم القديم للمشتريات يفضل مقبول في الفحص', () {
    final perms = <String, dynamic>{
      'حسابات الموردين': {'عرض سعر الجملة': true},
    };
    expect(PermissionHierarchy.allows(perms, 'المشتريات', 'عرض سعر الجملة'),
        isTrue);
    expect(
        PermissionHierarchy.allows(perms, 'حسابات الموردين', 'عرض سعر الجملة'),
        isTrue);
  });
}
