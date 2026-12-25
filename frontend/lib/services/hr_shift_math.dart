// frontend/lib/services/hr_shift_math.dart
// حساب الوردية محليًا (مفيش أي حساب على السيرفر).
//
// القاعدة (قرار إسلام ٢٥ ديسمبر — النسخة النهائية):
//   النهاية المتوقعة = نهاية الوردية، وأي وقت بعد منتصف الليل يُقرأ +1440
//   قبل أي مقارنة. الانصراف المبكر = النهاية المتوقعة − الخروج، والإضافي =
//   الخروج − النهاية المتوقعة، والتأخير = الحضور مقابل بداية الوردية.
//   اللي نسي يبصم خروج (وردية نهارية وخروج بعد منتصف الليل) → مراجعة.
class ShiftCalcResult {
  final int lateMinutes;

  /// الإضافي المعتمد: صفر لو السجل محتاج مراجعة (قرار إسلام: مفيش دفع
  /// قبل اعتماد المدير).
  final int overtimeMinutes;
  final int earlyLeaveMinutes;

  /// السجل محتاج مراجعة بشرية (نسيان بصمة خروج أو إضافي فوق السقف).
  final bool needsReview;

  /// الرقم المحسوب قبل قرار المراجعة — للعرض بس، مش بيدخل المرتب.
  final int proposedOvertimeMinutes;

  const ShiftCalcResult({
    this.lateMinutes = 0,
    this.overtimeMinutes = 0,
    this.earlyLeaveMinutes = 0,
    this.needsReview = false,
    this.proposedOvertimeMinutes = 0,
  });
}

/// السقف الاحتياطي الافتراضي للإضافي في الوردية (٨ ساعات).
/// اقتراح شبكة أمان: القيمة الأكبر من كده تُعلَّم للمراجعة ولا تُحسب بصمت.
const int kDefaultOvertimeCapMinutes = 8 * 60;

/// يحوّل "HH:MM" لدقائق من بداية اليوم، و0 لو النص غير صالح.
int shiftTimeToMinutes(String time) {
  final parts = time.trim().split(':');
  if (parts.length != 2) return 0;
  final hour = int.tryParse(parts[0]);
  final minute = int.tryParse(parts[1]);
  if (hour == null || minute == null) return 0;
  return hour * 60 + minute;
}

/// يحسب الوردية بالقاعدة النهائية (قرار إسلام ٢٥ ديسمبر، تليجرام 255873625):
///
///   • أي وقت بعد منتصف الليل بيتحوّل +1440 قبل أي مقارنة (نهاية الوردية
///     والخروج الاتنين، في الصفحة وديالوج التعديل).
///   • النهاية المتوقعة = نهاية الوردية.
///   • الإضافي = الخروج − النهاية المتوقعة، والانصراف المبكر = العكس.
///   • التأخير = الحضور مقابل بداية الوردية + سماحية (زي ما هو).
///   • مرونة المواعيد: زي سلوكها الحالي بالحرف (تلغي التأخير والإضافي
///     والانصراف المبكر) — ما اتلمستش.
///   • وردية نهارية وخروج بعد منتصف الليل (نسي يبصم خروج): السجل يحتاج
///     مراجعة، ومفيش إضافي.
ShiftCalcResult computeShift({
  required String checkIn,
  required String checkOut,
  required String shiftStart,
  String shiftEnd = '',
  bool flexible = false,
  int workMinutes = 9 * 60,
  int graceMinutes = 15,
}) {
  final inText = checkIn.trim();
  if (inText.isEmpty) return const ShiftCalcResult();

  // مرونة المواعيد: زي سلوكها الحالي في صفحة الحضور (مفيش تأخير ولا
  // إضافي ولا انصراف مبكر هنا) — حسابها في flexibleOvertimeMinutes.
  if (flexible) return const ShiftCalcResult();

  final startMinutes = shiftTimeToMinutes(shiftStart);
  final endText = shiftEnd.trim().isEmpty ? shiftStart : shiftEnd;
  final rawEnd = shiftTimeToMinutes(endText);
  // وردية ليلية = نهايتها أصغر من بدايتها
  final nightShift = rawEnd <= startMinutes;

  // أي وقت أصغر من بداية الوردية في وردية ليلية = بعد منتصف الليل
  var inMinutes = shiftTimeToMinutes(inText);
  if (nightShift && inMinutes < startMinutes) inMinutes += 24 * 60;

  final late = inMinutes > startMinutes + graceMinutes
      ? inMinutes - startMinutes
      : 0;

  final outText = checkOut.trim();
  if (outText.isEmpty) {
    // نسي يبصم خروج: مفيش انصراف ولا إضافي
    return ShiftCalcResult(lateMinutes: late);
  }

  final rawOut = shiftTimeToMinutes(outText);
  var outMinutes = rawOut;
  var crossedMidnight = false;
  if (nightShift) {
    if (outMinutes < startMinutes) outMinutes += 24 * 60;
  } else if (outMinutes <= shiftTimeToMinutes(inText)) {
    outMinutes += 24 * 60;
    crossedMidnight = true;
  }

  var endMinutes = rawEnd;
  if (nightShift) endMinutes += 24 * 60;

  // وردية نهارية + خروج بعد منتصف الليل = نسي يبصم خروج → مراجعة
  if (crossedMidnight) {
    return ShiftCalcResult(lateMinutes: late, needsReview: true);
  }

  var overtime = outMinutes - endMinutes;
  var early = endMinutes - outMinutes;
  if (overtime < 0) overtime = 0;
  if (early < 0) early = 0;

  // سقف احتياطي: الإضافي فوق ساعات العمل اليومية → مراجعة
  final cap = workMinutes > 0 ? workMinutes : null;
  final overCap = cap != null && overtime > cap;
  if (overCap) overtime = cap;

  return ShiftCalcResult(
    lateMinutes: late,
    // قرار إسلام: المحتاج مراجعة ما يتدفعش قبل الاعتماد
    overtimeMinutes: overCap ? 0 : overtime,
    earlyLeaveMinutes: early,
    needsReview: overCap,
    proposedOvertimeMinutes: overtime,
  );
}

/// إضافي الدوام المرن: النهاية المتوقعة = الحضور + ساعات العمل.
/// (+١٤٤٠ لأي خروج بعد منتصف الليل — نفس قاعدة الوردية الليلية.)
int flexibleOvertimeMinutes({
  required String checkIn,
  required String checkOut,
  int workMinutes = 9 * 60,
}) {
  final inText = checkIn.trim();
  final outText = checkOut.trim();
  if (inText.isEmpty || outText.isEmpty) return 0;
  final inMinutes = shiftTimeToMinutes(inText);
  var outMinutes = shiftTimeToMinutes(outText);
  if (outMinutes <= inMinutes) outMinutes += 24 * 60;
  final expected = inMinutes + workMinutes;
  return outMinutes > expected ? outMinutes - expected : 0;
}
