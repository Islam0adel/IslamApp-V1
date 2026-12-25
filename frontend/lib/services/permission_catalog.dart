// frontend/lib/services/permission_catalog.dart
import 'page_visibility.dart';

// Explicit action catalog, no default grants.
// يعيد كتالوج صلاحيات فارغًا بكل الفئات والمفاتيح
Map<String, Map<String, bool>> emptyPermissionCatalog() {
  return {
    'إدارة المستخدمين': {
      'معاينة': false,
      'إضافة': false,
      'تعديل': false,
      'حذف': false,
      'تغيير حالة الحساب': false,
      'إعادة تهيئة حساب': false,
      'الموافقة على طلب': false,
      'رفض طلب': false,
    },
    'حركة الخزينة': {
      'شاشات الارصدة': false,
      'ادخال اذون': false,
      'المعاينة': false,
      'التعديل': false,
      'الحذف': false,
      'استيراد من اكسل': false,
      'تصدير': false,
      'فلترة': false,
    },
    'التكويد': {
      'معاينة': false,
      'اضافة صنف': false,
      // مفاتيح الأسعار لكل صفحة (سعر البيع ظاهر للجميع بدون مفتاح)
      'عرض سعر الجملة': false,
      'عرض نص الجملة': false,
      'عرض سعر خاص': false,
      // تعديل أسعار الأصناف: مستقلة عن إضافة/تعديل الصنف نفسه
      'تعديل الأسعار': false,
      'اضافة فرع': false,
      'اضافة خزينة': false,
      'اضافة مورد': false,
      'اضافة مخزن': false,
      'اضافة عملاء': false,
      'اضافة طرق دفع': false,
      'اضافة بنك': false,
      'اضافة موظف': false,
    },
    'المشتريات': {
      'اضافة': false,
      'تعديل': false,
      'حذف': false,
      'معاينة': false,
      'تصدير': false,
      // أسعار صفحة المشتريات (سعر البيع ظاهر للجميع)
      'عرض سعر الجملة': false,
      // مفتاح جديد: تعديل سعر الجملة يدويًا — يبدأ مفتوحًا
      'تعديل سعر الجملة': true,
    },
    'تسويات الموردين': {
      'إضافة': false,
      'تعديل': false,
      'حذف': false,
      'معاينة': false,
      'تصدير': false,
      // عرض المبالغ في شاشة التسويات (الرصيد والمدفوعات).
      // يبدأ مفتوحًا عشان محدش يفقد مبالغ كان شايفها، ويتقفل من الصلاحيات.
      'عرض المبالغ': true,
    },
    'حركة الجرد': {
      'اضافة': false,
      'تعديل': false,
      'حذف': false,
      'معاينة': false,
      'استيراد': false,
      'تصدير': false,
      // أسعار صفحة الجرد
      'عرض سعر الجملة': false,
      // مفتاح جديد: تعديل أسعار الجرد يدويًا — يبدأ مفتوحًا
      'تعديل الأسعار': true,
    },
    'المبيعات': {
      'إضافة': false,
      'تعديل': false,
      'حذف': false,
      'معاينة': false,
      'تغيير سعر البيع': false,
      // عرض الأسعار في المبيعات: كل سعر بمفتاحه (سعر البيع ظاهر للجميع)
      'عرض سعر الجملة': false,
      'عرض نص الجملة': false,
      'عرض سعر خاص': false,
      // تعديل أسعار الأصناف من صفحة المبيعات
      'طباعة': false,
      'مشاركة': false,
      'تصدير': false,
    },
    'المرتجعات': {
      'إضافة': false,
      'تعديل': false,
      'حذف': false,
      'معاينة': false,
      'طباعة': false,
      // مرتجع من غير فاتورة بيع: يحتاج صلاحية صريحة، والعميل مطلوب دائمًا
      'قبول المرتجع بدون فاتورة': false
    },
    'حسابات العملاء': {
      'معاينة': false,
      'إضافة تحصيل': false,
      'تعديل تحصيل': false,
      'حذف تحصيل': false,
      'عرض الأرصدة': false,
    },
    'التحويلات المخزنية': {
      'إضافة': false,
      'تعديل': false,
      'حذف': false,
      'معاينة': false,
      'تصدير': false
    },
    'تحويلات الخزائن': {
      'إضافة': false,
      'معاينة': false,
      'تعديل': false,
      'حذف': false
    },
    'أرصدة خزائن المبيعات': {'معاينة': false, 'تصدير': false},
    'التقارير': {
      // أرقام التكلفة في التقارير (بديل canViewCostPrices) — مقفول افتراضيًا
      'عرض أسعار التكلفة': false,
      'تقرير المبيعات': false,
      'تقرير فترة': false,
      'مشاركة': false,
      'تقرير التدفق النقدي': false,
      'تحليل المصروفات بالنسبة للمبيعات': false,
      'تحليل هيكل المصروفات': false,
      'تحليل حجم الفاتورة': false,
      'تحليل الخزائن النقدية': false,
      'الأصناف بطيئة الحركة': false,
      'تحليل دقة الجرد': false,
      'تقييم المخزون و ABC': false,
      'تحليل أداء الموردين': false,
      'تحليل العوائد والخصومات': false,
      'تحليل الاتجاهات الموسمية': false,
      'تحليل هامش الربح الفعلي': false,
      'تحليل تجميع المنتجات': false,
      'صافي ربح الفترة': false,
      'التقرير الموسع (صافي الجرد)': false,
    },
    'رصيد المخزون': {
      'معاينة': false,
      'عرض سعر الجملة': false,
      'تصدير': false,
    },
    // إعدادات الكود الافتراضي: تخص الشركة كلها
    'الكود الافتراضى': {
      'إظهار الكود الافتراضى': false,
      'تعديل الكود الافتراضى': false,
    },
    'تكويد التسعير': {
      'إظهار تكويد التسعير': false,
      'تعديل تكويد التسعير': false,
    },
    'صلاحيات عامة': {
      for (final key in PageVisibility.keys) key: false,
      'تغيير الفرع(صفحة الهوم)': false,
      // تغيير تاريخ الحركة في صفحات الإدخال — بدونه التاريخ يتقفل على اليوم
      'تغيير تاريخ الحركة': false,
      'صفحة الصلاحيات(الاعدادات)': false,
      // قراءة وكتابة بدون اتصال — يمنحها الأدمن فقط
      'العمل أوفلاين': false,
      'إظهار حركة الخزينة': false,
      'إظهار التكويد': false,
      'إظهار التقارير': false,
      'إظهار حركة الموردين': false,
      'إظهار حركة الجرد': false,
      'إظهار الإشعارات': false,
      'إظهار البحث عن المنتجات': false,
      'إظهار المستخدمين المتصلين': false,
      'إظهار الموارد البشرية': false,
    },
    'الموارد البشرية': {
      // ─── A. فتح الصفحات (3) ───
      'canOpenAttendancePage': false,
      'canOpenVacationsPage': false,
      'canOpenReportPage': false,

      // ─── B. عمليات الحضور (3) ───
      'canAddAttendance': false,
      'canEditAttendance': false,
      'canDeleteAttendance': false,

      // ─── C. عمليات الإجازات (3) ───
      'canAddVacation': false,
      'canEditVacation': false,
      'canDeleteVacation': false,

      // ─── D. التسويات (5) ───
      'canViewAdjustments': false,
      'canAddBonus': false,
      'canAddLoan': false,
      'canEditAdjustment': false,
      'canDeleteAdjustment': false,

      // ─── E. الإعدادات (3) ───
      'canEditWeeklyDay': false,
      'canEditWorkSchedule': false,
      'canEditDelayRules': false,

      // ─── F. الخصم والراتب (3) ───
      'canAddDirectDiscount': false,
      'canViewSalaryAmounts': false,
      'canExportReport': false,
      'canViewEmployees': false, 'canViewOwnHRData': false,
      'canManageEmployees': false, 'canViewBranchSalaryReport': false,
    },
  };
}

// مفاتيح اتلغت من النموذج: تتشال من الحالة ومن المستند.
// أي مفتاح تاني مش في الكتالوج ومش هنا = «غير معروف»: يتخفي عن العرض
// ويتحفظ زي ما هو (ممكن يكون السيرفر ضافه قبل ما الفرونت يتحدّث).
const Map<String, List<String>> retiredPermissionKeys = {
  'المبيعات': ['تعديل الأسعار'],
  'المشتريات': ['عرض نص الجملة', 'عرض سعر خاص'],
  'حركة الجرد': ['عرض سعر البيع', 'عرض نص الجملة', 'عرض سعر خاص'],
  'التكويد': ['سعر الشراء'],
};

/// يطبّع صلاحيات مستخدم مخزّنة: يشيل المفاتيح الملغاة، ويسيب كل مفتاح
/// تاني (كتالوج أو غير معروف) زي ما هو عشان ما يتضيّعش عند الحفظ.
Map<String, Map<String, bool>> normalizeStoredPermissions(Map? stored) {
  final result = <String, Map<String, bool>>{};
  if (stored is! Map) return result;
  stored.forEach((section, value) {
    if (value is! Map) return;
    final name = section.toString();
    final retired =
        (retiredPermissionKeys[name] ?? const <String>[]).toSet();
    final out = <String, bool>{};
    value.forEach((key, flag) {
      final keyName = key.toString();
      if (retired.contains(keyName)) return;
      out[keyName] = flag == true;
    });
    result[name] = out;
  });
  return result;
}

// ترتيب عرض أقسام الصلاحيات — **المصدر الوحيد** للتبويبات ومحتواها وعددها.
// أي قسم جديد في الكتالوج بيتضاف في الآخر تلقائيًا، فمستحيل يحصل عدم تطابق.
const List<String> permissionSectionOrder = [
  'حركة الخزينة',
  'التكويد',
  'المشتريات',
  'تسويات الموردين',
  'حركة الجرد',
  'المبيعات',
  'المرتجعات',
  'حسابات العملاء',
  'التحويلات المخزنية',
  'تحويلات الخزائن',
  'أرصدة خزائن المبيعات',
  'التقارير',
  'رصيد المخزون',
  'صلاحيات عامة',
  'الكود الافتراضى',
  'تكويد التسعير',
  'الموارد البشرية',
  'إدارة المستخدمين',
];

/// أقسام الصلاحيات بترتيب العرض: الترتيب المعرّف فوق، وأي قسم في الكتالوج
/// مش موجود فيه بيتضاف في الآخر — النتيجة دايمًا = أقسام الكتالوج.
List<String> permissionSectionsForDisplay() {
  final catalog = emptyPermissionCatalog();
  final ordered = permissionSectionOrder.where(catalog.containsKey).toList();
  final extra = catalog.keys.where((key) => !ordered.contains(key)).toList();
  return [...ordered, ...extra];
}

// مفاتيح القسم بالترتيب من الكتالوج — المصدر الوحيد للي بيتعرض.
List<String> catalogKeysFor(String section) =>
    (emptyPermissionCatalog()[section] ?? const <String, bool>{}).keys.toList();

/// خريطة عرض القسم: مفاتيح الكتالوج بس، والقيم من المستند المخزّن.
/// أي مفتاح ملغى أو غريب في المستند بيتشال من العرض تمامًا، والمفتاح
/// اللي مش موجود في المستند بياخد افتراضي الكتالوج.
Map<String, bool> catalogPermissionView(String section, Map? stored) {
  final catalog = emptyPermissionCatalog()[section] ?? const <String, bool>{};
  final source = stored is Map ? stored : const <String, dynamic>{};
  return <String, bool>{
    for (final entry in catalog.entries)
      entry.key: source.containsKey(entry.key)
          ? source[entry.key] == true
          : entry.value,
  };
}

// يعيد الاسم المعروض للصلاحية حسب الفئة والمفتاح
String permissionDisplayLabel(String category, String key) {
  if (category != 'الموارد البشرية') return key;
  const labels = {
    // A
    'canOpenAttendancePage': 'فتح صفحة الحضور',
    'canOpenVacationsPage': 'فتح صفحة الإجازات',
    'canOpenReportPage': 'فتح صفحة التقارير',
    // B
    'canAddAttendance': 'تسجيل حضور',
    'canEditAttendance': 'تعديل حضور',
    'canDeleteAttendance': 'حذف حضور',
    // C
    'canAddVacation': 'إضافة إجازة',
    'canEditVacation': 'تعديل إجازة',
    'canDeleteVacation': 'حذف إجازة',
    // D
    'canViewAdjustments': 'عرض التسويات',
    'canAddBonus': 'إضافة مكافأة',
    'canAddLoan': 'إضافة سلفة',
    'canEditAdjustment': 'تعديل تسوية',
    'canDeleteAdjustment': 'حذف تسوية',
    // E
    'canEditWeeklyDay': 'تعديل يوم الإجازة الأسبوعي',
    'canEditWorkSchedule': 'تعديل مواعيد العمل',
    'canEditDelayRules': 'تعديل إعدادات التأخير',
    // F
    'canAddDirectDiscount': 'إضافة خصم مباشر',
    'canViewSalaryAmounts': 'إظهار المبالغ المالية',
    'canExportReport': 'تصدير تقرير الراتب',
    // G
    'canViewEmployees': 'عرض الموظفين',
    'canManageEmployees': 'إدارة الموظفين (إضافة/تعديل/حذف)',
    // H
    'canViewOwnHRData': 'إظهار بيانات الموظف لنفسه (بروفايله + راتبه)',
    // I
    'canViewBranchSalaryReport': 'عرض تقرير إجمالي الرواتب لكل فرع',
  };
  return labels[key] ?? key;
}
