// frontend/lib/services/server_clock.dart
/// ساعة السيرفر لنقاط الاستكمال.
///
/// قاعدة ثابتة: ساعة الجهاز لا تُكتب كنقطة استكمال أبدًا. لو الرد مفيهوش أي
/// توقيت سيرفر، النقطة تفضل زي ما هي من غير تقدّم — التقدّم بساعة غلط بيخلي
/// صفوف تتخطى، وده أسوأ من إننا مانتقدّمش.
///
/// ترتيب الأولوية:
/// 1. `server_time` من رد الفيد v2.
/// 2. أكبر `updated_at` في الصفوف الراجعة (توقيت السيرفر بطبيعته).
/// 3. لا شيء → null، فلا كتابة.
class ServerClock {
  const ServerClock._();

  // يقرأ server_time من رد فيد v2
  static String? fromPayload(Map<String, dynamic>? body) {
    final value = body?['server_time'];
    if (value is! String) return null;
    final parsed = DateTime.tryParse(value);
    return parsed == null ? null : parsed.toUtc().toIso8601String();
  }

  // يعيد أحدث توقيت سيرفر موجود في الصفوف
  static String? latestRowTimestamp(Iterable<dynamic>? rows) {
    if (rows == null) return null;
    DateTime? newest;
    for (final row in rows) {
      if (row is! Map) continue;
      for (final key in const ['updated_at', 'server_updated_at']) {
        final raw = row[key];
        if (raw is! String) continue;
        final parsed = DateTime.tryParse(raw);
        if (parsed == null) continue;
        final utc = parsed.toUtc();
        if (newest == null || utc.isAfter(newest)) newest = utc;
      }
    }
    return newest?.toIso8601String();
  }

  // يحسم نقطة الاستكمال من الرد: payload أولًا ثم الصفوف
  static String? resolve(
      {Map<String, dynamic>? payload, Iterable<dynamic>? rows}) {
    return fromPayload(payload) ?? latestRowTimestamp(rows);
  }

  // يكتب النقطة فقط لو فيه توقيت سيرفر؛ ويرجّع هل اتكتبت
  /// [write] هو كاتب التفضيلات (CachePreferences أو SharedPreferences).
  static Future<bool> store(
      Future<void> Function(String key, String value) write,
      String key,
      String? serverTime) async {
    if (serverTime == null || serverTime.isEmpty) return false;
    await write(key, serverTime);
    return true;
  }
}
