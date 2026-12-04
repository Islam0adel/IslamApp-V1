// frontend/lib/services/queue_drain_order.dart
// ترتيب إفراغ طوابير الكتابة عند عودة الاتصال.
//
// القاعدة: التكويد قبل المبيعات. أي عميل/مخزن/خزنة اتضاف أوفلاين لازم يوصل
// السيرفر قبل أي مستند بيشاور على كوده، وإلا المستند بيتحسب على سجل تاني
// (نفس الكود عند موظف مختلف) أو الكود بيتغيّر بعد ما المستند اترفع خلاص.
import 'commercial_service.dart';
import 'coding_service.dart';

// خطوة إفراغ طابور لقسم واحد
typedef DrainStep = Future<void> Function(String companyCode);

/// يفرّغ طابور التكويد الأول ثم طابور المبيعات/المرتجعات/التحصيلات.
/// الدالتان قابلتين للحقن عشان الترتيب نفسه يبقى قابل للاختبار.
Future<void> drainCodingBeforeCommercial({
  required String companyCode,
  DrainStep? coding,
  DrainStep? commercial,
}) async {
  final drainCoding = coding ?? (c) => CodingService().syncPendingCoding(c);
  final drainCommercial = commercial ?? (c) => CommercialService().syncPending(c);
  // فشل التكويد ما يمنعش رفع المبيعات؛ الخطأ بيتبلّغ بعد ما الاتنين يخلصوا
  Object? codingError;
  try {
    await drainCoding(companyCode);
  } catch (error) {
    codingError = error;
  }
  await drainCommercial(companyCode);
  if (codingError != null) throw codingError;
}
