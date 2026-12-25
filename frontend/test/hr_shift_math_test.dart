import 'package:flutter_test/flutter_test.dart';
import 'package:islam_app/services/hr_shift_math.dart';

void main() {
  group('الوردية الليلية ١٦:٠٠ → ٠١:٠٠', () {
    test('حضور ١٦:٠٠ وخروج ٢١:٠٠ = انصراف بدري ٢٤٠ دقيقة وإضافي صفر', () {
      final r = computeShift(
        checkIn: '16:00',
        checkOut: '21:00',
        shiftStart: '16:00',
        shiftEnd: '01:00',
      );
      expect(r.earlyLeaveMinutes, 240);
      expect(r.overtimeMinutes, 0);
      expect(r.lateMinutes, 0);
      expect(r.needsReview, isFalse);
    });

    test('خروج ٠١:٠٠ بالظبط = صفر إضافي وصفر بدري', () {
      final r = computeShift(
        checkIn: '16:00',
        checkOut: '01:00',
        shiftStart: '16:00',
        shiftEnd: '01:00',
      );
      expect(r.overtimeMinutes, 0);
      expect(r.earlyLeaveMinutes, 0);
      expect(r.needsReview, isFalse);
    });

    test('خروج ٠١:٣٠ = إضافي ٣٠ دقيقة', () {
      final r = computeShift(
        checkIn: '16:00',
        checkOut: '01:30',
        shiftStart: '16:00',
        shiftEnd: '01:00',
      );
      expect(r.overtimeMinutes, 30);
      expect(r.earlyLeaveMinutes, 0);
    });
  });

  group('مرونة المواعيد', () {
    test('مفتوحة: مفيش تأخير ولا إضافي ولا انصراف مبكر', () {
      final r = computeShift(
        checkIn: '18:00',
        checkOut: '23:00',
        shiftStart: '16:00',
        shiftEnd: '01:00',
        flexible: true,
      );
      expect(r.lateMinutes, 0);
      expect(r.overtimeMinutes, 0);
      expect(r.earlyLeaveMinutes, 0);
      expect(r.needsReview, isFalse);
    });

    test('مقفولة: الحساب يشتغل عادي', () {
      final r = computeShift(
        checkIn: '18:00',
        checkOut: '23:00',
        shiftStart: '16:00',
        shiftEnd: '01:00',
        flexible: false,
      );
      expect(r.lateMinutes, 120);
      expect(r.earlyLeaveMinutes, 120);
      expect(r.overtimeMinutes, 0);
    });
  });

  group('نسي يبصم خروج', () {
    test('وردية نهارية وخروج بعد منتصف الليل = مراجعة وإضافي صفر', () {
      final r = computeShift(
        checkIn: '09:00',
        checkOut: '00:30',
        shiftStart: '09:00',
        shiftEnd: '17:00',
      );
      expect(r.needsReview, isTrue);
      expect(r.overtimeMinutes, 0);
      expect(r.earlyLeaveMinutes, 0);
    });

    test('خروج ناقص (فاضي) = مفيش إضافي ولا انصراف مبكر', () {
      final r = computeShift(
        checkIn: '09:00',
        checkOut: '',
        shiftStart: '09:00',
        shiftEnd: '17:00',
      );
      expect(r.overtimeMinutes, 0);
      expect(r.earlyLeaveMinutes, 0);
      expect(r.needsReview, isFalse);
    });
  });

  group('القيم على الحدود', () {
    test('حضور ٠٩:١٥ = تأخير صفر (سماحية ١٥)', () {
      final r = computeShift(
        checkIn: '09:15',
        checkOut: '17:00',
        shiftStart: '09:00',
        shiftEnd: '17:00',
      );
      expect(r.lateMinutes, 0);
      expect(r.overtimeMinutes, 0);
      expect(r.earlyLeaveMinutes, 0);
    });

    test('حضور ٠٩:١٦ = تأخير ١٦ دقيقة (زي الحساب الحالي بالحرف)', () {
      final r = computeShift(
        checkIn: '09:16',
        checkOut: '17:00',
        shiftStart: '09:00',
        shiftEnd: '17:00',
      );
      expect(r.lateMinutes, 16);
    });

    test('إضافي ٥٤٠ بالظبط = مش مراجعة', () {
      final r = computeShift(
        checkIn: '16:00',
        checkOut: '10:00',
        shiftStart: '16:00',
        shiftEnd: '01:00',
        workMinutes: 540,
      );
      expect(r.overtimeMinutes, 540);
      expect(r.proposedOvertimeMinutes, 540);
      expect(r.needsReview, isFalse);
    });

    test('إضافي ٥٤١ = مراجعة وسقف ٥٤٠', () {
      final r = computeShift(
        checkIn: '16:00',
        checkOut: '10:01',
        shiftStart: '16:00',
        shiftEnd: '01:00',
        workMinutes: 540,
      );
      // المحتاج مراجعة ما يتدفعش قبل الاعتماد: المعتمد صفر والمقترح ٥٤٠
      expect(r.overtimeMinutes, 0);
      expect(r.proposedOvertimeMinutes, 540);
      expect(r.needsReview, isTrue);
    });

    test('ساعات العمل ٨: السقف يبقى ٤٨٠', () {
      final r = computeShift(
        checkIn: '16:00',
        checkOut: '10:00',
        shiftStart: '16:00',
        shiftEnd: '01:00',
        workMinutes: 480,
      );
      expect(r.overtimeMinutes, 0);
      expect(r.proposedOvertimeMinutes, 480);
      expect(r.needsReview, isTrue);
    });
  });

  group('وردية ليلية والحضور بعد منتصف الليل', () {
    test('وردية ٢٢:٠٠→٠٦:٠٠، بصم ٠٠:٣٠ ومشي ٠٦:٠٠ = تأخير ١٥٠ وصفر بدري', () {
      final r = computeShift(
        checkIn: '00:30',
        checkOut: '06:00',
        shiftStart: '22:00',
        shiftEnd: '06:00',
      );
      expect(r.lateMinutes, 150);
      expect(r.earlyLeaveMinutes, 0);
      expect(r.overtimeMinutes, 0);
      expect(r.needsReview, isFalse);
    });

    test('نفس الوردية، بصم ٢٢:٠٠ ومشي ٠٣:٠٠ = بدري ١٨٠', () {
      final r = computeShift(
        checkIn: '22:00',
        checkOut: '03:00',
        shiftStart: '22:00',
        shiftEnd: '06:00',
      );
      expect(r.earlyLeaveMinutes, 180);
      expect(r.overtimeMinutes, 0);
    });

    test('وردية ١٦:٠٠→٠١:٠٠، بصم ١٦:٠٠ ومشي ٢١:٠٠ = بدري ٢٤٠ وإضافي صفر', () {
      final r = computeShift(
        checkIn: '16:00',
        checkOut: '21:00',
        shiftStart: '16:00',
        shiftEnd: '01:00',
      );
      expect(r.earlyLeaveMinutes, 240);
      expect(r.overtimeMinutes, 0);
    });
  });

  group('الدوام المرن (إضافي المعاينة)', () {
    test('الخروج بعد منتصف الليل بيتقرأ +١٤٤٠', () {
      expect(
        flexibleOvertimeMinutes(
          checkIn: '16:00',
          checkOut: '01:00',
          workMinutes: 540,
        ),
        0,
      );
      expect(
        flexibleOvertimeMinutes(
          checkIn: '16:00',
          checkOut: '01:30',
          workMinutes: 540,
        ),
        30,
      );
    });

    test('المدة من الإعداد (٨ ساعات) بتغيّر النتيجة', () {
      expect(
        flexibleOvertimeMinutes(
          checkIn: '09:00',
          checkOut: '17:00',
          workMinutes: 540,
        ),
        0,
      );
      // ٨ ساعات من ٩ = ٥ العصر بالظبط، فـ١٧:٣٠ = ٣٠ دقيقة إضافي
      expect(
        flexibleOvertimeMinutes(
          checkIn: '09:00',
          checkOut: '17:30',
          workMinutes: 480,
        ),
        30,
      );
    });

    test('بدون بصمة خروج = صفر', () {
      expect(
        flexibleOvertimeMinutes(checkIn: '09:00', checkOut: ''),
        0,
      );
    });
  });
}
