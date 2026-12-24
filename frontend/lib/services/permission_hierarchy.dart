// frontend/lib/services/permission_hierarchy.dart
// تسلسل الصلاحيات: التعديل يتضمن الإضافة والعرض
/// The owner's permission rule: editing includes adding, not the reverse.
/// Only declared, unambiguous action pairs are listed here.
class PermissionHierarchy {
  // اسم القسم القديم «حسابات الموردين» بقى «المشتريات»: الفحص بيقبل
  // الاسمين مع بعض، فبيانات مخزّنة قديمة أو كود قديم ما يفقدش الحق.
  static const sectionAliases = <String, String>{
    'حسابات الموردين': 'المشتريات',
  };

  static const addToEdit = <String, Map<String, String>>{
    'إدارة المستخدمين': {'إضافة': 'تعديل'},
    'حركة الخزينة': {'ادخال اذون': 'التعديل'},
    'حركة الجرد': {'اضافة': 'تعديل'},
    'المشتريات': {'اضافة': 'تعديل'},
    'حسابات الموردين': {'اضافة': 'تعديل'},
    'تسويات الموردين': {'إضافة': 'تعديل'},
    'المبيعات': {'إضافة': 'تعديل'},
    'المرتجعات': {'إضافة': 'تعديل'},
    'حسابات العملاء': {'إضافة تحصيل': 'تعديل تحصيل'},
    'التحويلات المخزنية': {'إضافة': 'تعديل'},
    'تحويلات الخزائن': {'إضافة': 'تعديل'},
    'الموارد البشرية': {
      'canAddAttendance': 'canEditAttendance',
      'canAddVacation': 'canEditVacation'
    },
  };

  // الاسم القانوني للقسم: القديم يتحوّل للجديد (عشان أي تقاطع/مقارنة
  // ما يضيّعش الحق لو مستند متخزّن بالاسم القديم)
  static String canonicalSection(String category) =>
      sectionAliases[category] ?? category;

  // أسماء القسم اللي تتفحص مع بعض (الاسم الجديد والقديم)
  static List<String> sectionNames(String category) {
    final alias = sectionAliases[category];
    if (alias != null) return <String>[category, alias];
    for (final entry in sectionAliases.entries) {
      if (entry.value == category) return <String>[category, entry.key];
    }
    return <String>[category];
  }

  // يحدد هل تسمح الصلاحيات بالإجراء المطلوب
  static bool allows(
      Map<String, dynamic>? permissions, String category, String key) {
    if (permissions == null) return false;
    for (final name in sectionNames(category)) {
      final section = permissions[name];
      if (section is! Map) continue;
      if (section[key] == true) return true;
      final higher = addToEdit[name]?[key] ?? addToEdit[category]?[key];
      if (higher != null && section[higher] == true) return true;
    }
    return false;
  }
}
