// frontend/test/permission_section_alias_lockout_test.dart
// يثبت أن اختلاف اسم القسم بين سقف الشركة وصلاحيات المستخدم
// («حسابات الموردين» / «المشتريات») ما يقفلش المستخدم.
import 'package:flutter_test/flutter_test.dart';
import 'package:islam_app/services/company_permission_policy.dart';
import 'package:islam_app/services/effective_profile_snapshot.dart';
import 'package:islam_app/services/permission_hierarchy.dart';

const _old = 'حسابات الموردين';
const _new = 'المشتريات';

Map<String, dynamic> _profile({
  required Map<String, dynamic> ceiling,
  required Map<String, dynamic> assigned,
  required Map<String, dynamic> permissions,
}) =>
    <String, dynamic>{
      'uid': 'u',
      'email': 'fixture@example.invalid',
      'company_code': 'C1',
      'role': 'employee',
      'company_policy_active': true,
      'company_policy_revision': 1,
      'allowed_branches': ['all'],
      'permissions': permissions,
      'company_permissions': ceiling,
      'assigned_permissions': assigned,
      'delegable_permissions': <String, dynamic>{},
    };

EffectiveProfileSnapshot _parse(Map<String, dynamic> data) =>
    EffectiveProfileSnapshot.parse(data,
        uid: 'u', email: 'fixture@example.invalid', company: 'C1');

void main() {
  test('الاسم القديم يتحوّل للقانوني في grants', () {
    expect(
      CompanyPermissionPolicy.grants({
        _old: {'معاينة': true, 'عرض سعر الجملة': true}
      }),
      {
        (category: _new, key: 'معاينة'),
        (category: _new, key: 'عرض سعر الجملة'),
      },
    );
    // التعديل يتضمن الإضافة زي الأول
    expect(
      CompanyPermissionPolicy.grants({
        _old: {'تعديل': true}
      }),
      {(category: _new, key: 'تعديل'), (category: _new, key: 'اضافة')},
    );
    expect(PermissionHierarchy.canonicalSection(_new), _new);
  });

  for (final pair in [
    ('سقف قديم + مستخدم جديد', _old, _new),
    ('سقف جديد + مستخدم قديم', _new, _old),
    ('الاتنين بالقديم', _old, _old),
  ]) {
    test('${pair.$1}: التقاطع صح واللقطة ما بترميش', () {
      final snapshot = _parse(_profile(
        ceiling: {
          pair.$2: {'معاينة': true, 'تعديل': true}
        },
        assigned: {
          pair.$3: {'معاينة': true}
        },
        permissions: {
          _new: {'معاينة': true}
        },
      ));

      final rights = CompanyPermissionPolicy.grants(snapshot.permissions);
      expect(rights.contains((category: _new, key: 'معاينة')), isTrue);
      expect(rights.any((r) => r.category == _old), isFalse);

      final effective = CompanyPermissionPolicy.effectivePermissions(
        {pair.$2: {'معاينة': true, 'تعديل': true}},
        {
          pair.$3: {'معاينة': true}
        },
      );
      expect(effective[_new], {'معاينة': true});
    });
  }

  test('لقطة بروفايل حقيقية كانت بترمي قبل الإصلاح', () {
    // قبل الإصلاح: التقاطع كان فاضي (اسمين مختلفين) واللقطة كانت بترمي
    // FormatException: Effective rights do not match company bounds.
    final snapshot = _parse(_profile(
      ceiling: {
        _old: {'معاينة': true, 'عرض سعر الجملة': true, 'تعديل سعر الجملة': true}
      },
      assigned: {
        _new: {'معاينة': true, 'عرض سعر الجملة': true, 'تعديل سعر الجملة': true}
      },
      permissions: {
        _new: {'معاينة': true, 'عرض سعر الجملة': true, 'تعديل سعر الجملة': true}
      },
    ));
    expect(snapshot.permissions[_new], isNotNull);
    expect(snapshot.permissions[_new]['عرض سعر الجملة'], isTrue);
  });
}
