// frontend/lib/services/hr_grace_cache.dart
//
// كاش محلي لفترة السماح (بالدقائق) اللي الخادم حسب بيها آخر تقرير مرتب.
//
// المصدر الوحيد: حقل `grace_minutes` اللي بيرجع في رد تقرير المرتب من
// السيرفر (من hr_settings — الشركة/الفرع). بنخزنه محليًا مرة واحدة،
// والحساب المحلي بيقراه من هنا — فمفيش أي طلب سيرفر إضافي، والشغل
// أوفلاين بيستخدم نفس رقم الباك.
import 'package:shared_preferences/shared_preferences.dart';

class HRGraceCache {
  HRGraceCache._();

  /// الافتراضي المطابق للباك لما مفيش قيمة متخزنة بعد
  /// (`DEFAULT_LATE_GRACE_MINUTES = 15`).
  static const int fallbackMinutes = 15;

  // مفتاح التخزين: شركة + فرع (الفرع الفاضي = إعدادات الشركة)
  static String key(String companyCode, String branchCode) =>
      'hr_grace_${companyCode}_'
      '${branchCode.trim().isEmpty ? 'default' : branchCode.trim()}';

  // يخزّن القيمة اللي رجعت من السيرفر
  static Future<void> write(
    String companyCode,
    String branchCode,
    int minutes,
  ) async {
    if (companyCode.isEmpty || minutes <= 0) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(key(companyCode, branchCode), minutes);
  }

  // يقرأ القيمة المتخزنة، أو الافتراضي لو لسه مفيش
  static Future<int> read(String companyCode, String branchCode) async {
    if (companyCode.isEmpty) return fallbackMinutes;
    final prefs = await SharedPreferences.getInstance();
    final value = prefs.getInt(key(companyCode, branchCode));
    if (value != null && value > 0) return value;
    return fallbackMinutes;
  }
}
