// frontend/lib/services/hr_service.dart
import 'sync_read_access.dart';
import 'staged_changes.dart';
import 'cache_partitions.dart';
import 'server_clock.dart';
import 'permissions_service.dart';
import 'read_authorization_snapshot.dart';

import 'dart:convert';
import 'package:hive_flutter/hive_flutter.dart';
import 'dart:async'; // عشان unawaited
import '../models/hr_models.dart';
import '../core/constants.dart';
import '../core/hr_constants.dart';
import 'auth_http.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'offline_write_queue.dart';

// خدمة الموارد البشرية الموحدة: الحضور والإجازات والتسويات والإعدادات
/// خدمة الموارد البشرية — موحدة
///
/// النمط:
/// - Hive أولاً للقراءة السريعة
/// - Delta sync عبر /changes (زي باقي النظام)
/// - Pending Queue في Hive (مش في الذاكرة)
///
/// الملف مقسم على 3 أجزاء (عشان سهولة الصيانة):
/// - Part 1: Setup + Attendance + Pending
/// - Part 2: Vacations + Adjustments
/// - Part 3: Employee Settings
class HRService {
  // آخر توقيت سيرفر من رد latest-cursor (لا نستخدم ساعة الجهاز)
  String? _lastServerTime;
  // ============================================================
  // Setup
  // ============================================================

  final String baseUrl = ApiConstants.baseUrl;

  // يعيد صندوق بيانات الموارد البشرية المحلي
  /// بيانات HR (attendance, vacations, adjustments, settings)
  /// بتستخدم نفس نمط باقي النظام — `coding_box` + مفاتيح prefixed
  Box get _codingBox => CachePartitions.box('coding_box');

  // صندوق معلقات الإجازات (طابور الكتابة)
  static const vacationsPendingBox = 'vacations_pending_box';
  late final VacationQueueAdapter _vacationsAdapter = VacationQueueAdapter(this);
  static const adjustmentsPendingBox = 'adjustments_pending_box';
  late final AdjustmentQueueAdapter _adjustmentsAdapter =
      AdjustmentQueueAdapter(this);
  static const employeeSettingsPendingBox = 'employee_settings_pending_box';
  late final EmployeeSettingsQueueAdapter _settingsAdapter =
      EmployeeSettingsQueueAdapter(this);

  // يعيد صندوق العمليات المعلقة
  /// طابور العمليات المعلقة (pending)
  /// بدل ما كانت في الذاكرة وبتضيع عند قفل التطبيق
  Box get _pendingBox => CachePartitions.box('hr_pending_box');

  /// ⭐ مفاتيح pending شغالة الرفع دلوقتي (in-memory فقط)
  /// الفايدة:
  ///   - الـ UI يعتبرها "محفوظة" فوراً (مفيش انتظار)
  ///   - الـ pending تفضل في Hive كضمان لو المستخدم قفل التطبيق
  ///   - لو الرفع فشل، تشيلها من الـ Set → ترجع pending تاني
  final Set<String> _uploadingKeys = {};

  // ============================================================
  // Hive keys
  // ============================================================

  // يبني مفتاح تخزين الحضور
  String _attendanceKey(String companyCode) => '${companyCode}_hr_attendance';

  // يبني مفتاح العملية المعلقة
  String _pendingKey(
    String companyCode,
    String employeeCode,
    String date,
  ) =>
      '${companyCode}_${employeeCode}_$date';

  // يبني مفتاح تغطية البيانات
  String _coverageKey(
          String kind, String company, String employee, String month) =>
      '${company}_hr_coverage_${kind}_${employee}_$month';

  // يحدد هل البيانات مغطاة محليًا
  bool _covered(String kind, String company, String employee, String month) {
    // قبل تحميل الصلاحيات مفيش بصمة موثوقة: نعتبره مش مغطى.
    if (!PermissionsService().isLoaded) return false;
    final scope = employee == '*'
        ? PermissionsService().hrCoverageScope
        : PermissionsService().hrEmployeeCoverageScope;
    return PermissionsService.scopeMatches(
            _codingBox.get(_coverageKey(kind, company, employee, month)),
            scope) ||
        PermissionsService.scopeMatches(
            _codingBox.get(_coverageKey(kind, company, '*', month)),
            PermissionsService().hrCoverageScope);
  }

  // يسجّل أن البيانات مغطاة محليًا
  Future<void> _markCovered(String kind, String company, String employee,
      String month) async {
    // مفيش كتابة بصمة قبل ما الصلاحيات تخلص تحميل، عشان العلامة ما تبقاش
    // بنطاق ناقص وتتلغي عند أول تحديث للصلاحيات.
    if (!PermissionsService().isLoaded) return;
    await _codingBox.put(
        _coverageKey(kind, company, employee, month),
        employee == '*'
            ? PermissionsService().hrCoverageScope
            : PermissionsService().hrEmployeeCoverageScope);
  }

  /// قراءة فقط: هل شهر حضور الموظف مغطى محليًا؟
  /// يستخدمه التحديث اللحظي في صفحة الحضور حتى لا يفتح أي طلب شبكة.
  bool isAttendanceMonthCovered({
    required String companyCode,
    required String employeeCode,
    required String month,
  }) =>
      _covered('attendance', companyCode, employeeCode, month);

  /// قراءة فقط: هل كل ما تحتاجه شاشات HR موجود محليًا (بدون أي طلب شبكة)؟
  /// إعدادات الموظف وإجازاته، ولو اتحدد شهر: تغطية تسوياته.
  bool isEmployeeDataLocal({
    required String companyCode,
    required String employeeCode,
    String? adjustmentsMonth,
  }) {
    if (!_codingBox.containsKey(_vacationKey(companyCode))) return false;
    final settings = _codingBox.get(_employeeSettingsKey(companyCode));
    if (settings is! List ||
        !settings.whereType<Map>().any(
            (m) => m['employee_code']?.toString() == employeeCode)) {
      return false;
    }
    if (adjustmentsMonth != null &&
        !_covered('adjustments', companyCode, '*', adjustmentsMonth) &&
        !_covered(
            'adjustments', companyCode, employeeCode, adjustmentsMonth)) {
      return false;
    }
    return true;
  }

  // ============================================================
  // Helpers
  // ============================================================

  // يحدد هل رمز حالة HTTP يدل على نجاح الطلب
  /// فحص ناجح للـ HTTP
  bool _ok(int status) => status >= 200 && status < 300;

  // يدمج عناصر جديدة في التخزين المحلي بإزالة التكرار
  /// دمج عناصر جديدة في Hive (مع إزالة التكرار حسب مفتاح فريد)
  Future<void> _mergeIntoHive(
    String localKey,
    List<Map<String, dynamic>> newItems, {
    required String Function(Map<String, dynamic>) uniqueKeyBuilder,
  }) async {
    return CachePartitions.run(() async {
      List<Map<String, dynamic>> currentList = [];

      if (_codingBox.containsKey(localKey)) {
        final raw = _codingBox.get(localKey);
        if (raw is List) {
          currentList = raw
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .where((e) => e['is_deleted'] != true)
              .toList();
        }
      }

      for (final newItem in newItems) {
        final newKey = uniqueKeyBuilder(newItem);
        currentList.removeWhere(
          (e) => uniqueKeyBuilder(e) == newKey,
        );
        currentList.add(newItem);
      }

      await _codingBox.put(localKey, currentList);
    });
  }

  // ============================================================
  // ================= 1. ATTENDANCE ============================
  // ============================================================

  // يجلب حضور يوم محدد
  /// جلب حضور يوم معين (كل الموظفين أو موظف واحد)
  Future<List<HRAttendanceModel>> getAttendanceForDate({
    required String companyCode,
    required String date,
    String? branchCode,
    String? employeeCode,
  }) async {
    return CachePartitions.run(() async {
      final readScope = await ReadAuthorizationSnapshot.capture();
      final localKey = _attendanceKey(companyCode);

      // ---------- 1) Hive ----------
      final coverageKind = 'attendance_day_${branchCode ?? '*'}';
      final covered =
          _covered(coverageKind, companyCode, employeeCode ?? '*', date) ||
              _covered('attendance', companyCode, employeeCode ?? '*',
                  date.substring(0, 7));
      if (covered && _codingBox.containsKey(localKey)) {
        final raw = _codingBox.get(localKey);
        if (raw is List) {
          final models = raw
              .whereType<Map>()
              .map((e) => HRAttendanceModel.fromMap(
                    Map<String, dynamic>.from(e),
                  ))
              .where((a) => !a.isDeleted)
              .where((a) => a.date == date)
              .where((a) => branchCode == null || a.branchCode == branchCode)
              .where(
                  (a) => employeeCode == null || a.employeeCode == employeeCode)
              .toList();

          // إزالة التكرار (employee_code + date)
          final unique = <String, HRAttendanceModel>{};
          for (final m in models) {
            unique['${m.employeeCode}_${m.date}'] = m;
          }
          return unique.values.toList();
        }
      }

      // ---------- 2) السيرفر ----------
      try {
        final url =
            Uri.parse("$baseUrl/hr/attendance/list/$companyCode").replace(
          queryParameters: {
            'date': date,
            if (branchCode != null) 'branch_code': branchCode,
            if (employeeCode != null) 'employee_code': employeeCode,
          },
        );

        readScope.check();
        final response = await AuthHttp.get(url);
        readScope.check();

        if (!_ok(response.statusCode)) {
          print("❌ [attendance day] HTTP ${response.statusCode}");
          throw StateError('تعذر تحميل تاريخ الحضور');
        }

        final List<dynamic> data = jsonDecode(response.body);
        final list = <Map<String, dynamic>>[];

        for (final item in data) {
          if (item is! Map) continue;
          final map = Map<String, dynamic>.from(item);
          if (map['is_deleted'] == true) continue;
          list.add(map);
        }

        readScope.check();
        await _mergeIntoHive(
          localKey,
          list,
          uniqueKeyBuilder: (m) => '${m['employee_code']}_${m['date']}',
        );
        readScope.check();

        await _markCovered(
            coverageKind, companyCode, employeeCode ?? '*', date);
        readScope.check();
        return list.map((e) => HRAttendanceModel.fromMap(e)).toList();
      } catch (e) {
        print("❌ [attendance day] $e");
        rethrow;
      }
    });
  }

  // ============================================================
  // فهارس الشهر — تُبنى مرة واحدة وتُستخدم لكل الموظفين
  //
  // نفس فلاتر القراءات الفردية بالحرف (نفس الشروط ونفس إزالة التكرار)،
  // الفرق إن التحويل من Map لـmodel بيحصل مرة واحدة بدل مرة لكل موظف.
  // مفيش أي تغيير في الحساب: نفس الـmodels بتدخل نفس HRSalaryCalculator.
  // ============================================================

  /// حضور الشهر مفهرس بالموظف ثم التاريخ.
  Map<String, Map<String, HRAttendanceModel>> attendanceIndexForMonth(
      String companyCode, String month) {
    final result = <String, Map<String, HRAttendanceModel>>{};
    final raw = _codingBox.get(_attendanceKey(companyCode));
    if (raw is! List) return result;
    for (final item in raw) {
      if (item is! Map) continue;
      try {
        final model =
            HRAttendanceModel.fromMap(Map<String, dynamic>.from(item));
        if (model.isDeleted) continue;
        if (!model.date.startsWith('$month-')) continue;
        (result[model.employeeCode] ??= <String, HRAttendanceModel>{})[
            model.date] = model;
      } catch (_) {}
    }
    return result;
  }

  /// تسويات الشهر مفهرسة بالموظف.
  Map<String, List<HRAdjustmentModel>> adjustmentsIndexForMonth(
      String companyCode, String month) {
    final parsed = <HRAdjustmentModel>[];
    final raw = _codingBox.get(_adjustmentsKey(companyCode));
    if (raw is List) {
      for (final item in raw) {
        if (item is! Map) continue;
        final model =
            HRAdjustmentModel.fromMap(Map<String, dynamic>.from(item));
        if (model.isDeleted) continue;
        if (model.month != month) continue;
        parsed.add(model);
      }
    }
    final result = <String, List<HRAdjustmentModel>>{};
    final seen = <String, Set<String>>{};
    for (final m in parsed) {
      final bucket = result[m.employeeCode] ??= <HRAdjustmentModel>[];
      final keys = seen[m.employeeCode] ??= <String>{};
      if (keys.add('${m.id}_${m.type}')) bucket.add(m);
    }
    return result;
  }

  /// إجازات الشهر (بدون تكرار)، مع فلتر التاريخ مثل getVacations.
  List<HRVacationModel> vacationsForMonth(
      String companyCode, String month) {
    final fromDate = '$month-01';
    final toDate = '$month-31';
    final unique = <String, HRVacationModel>{};
    final raw = _codingBox.get(_vacationKey(companyCode));
    if (raw is! List) return const [];
    for (final item in raw) {
      if (item is! Map) continue;
      final v = HRVacationModel.fromMap(Map<String, dynamic>.from(item));
      if (v.isDeleted) continue;
      if (v.date.compareTo(fromDate) < 0) continue;
      if (v.date.compareTo(toDate) > 0) continue;
      unique.putIfAbsent(
          '${v.id}_${v.date}_${v.branchCode}_${v.employeeCode}', () => v);
    }
    return unique.values.toList();
  }

  /// الموظفون مفهرسين بالكود (أول صف غير محذوف، مثل _getEmployeeData).
  Map<String, Map<String, dynamic>> employeesIndex(String companyCode) {
    final result = <String, Map<String, dynamic>>{};
    final raw = _codingBox.get('${companyCode}_employees');
    if (raw is! List) return result;
    for (final item in raw) {
      if (item is! Map) continue;
      final map = Map<String, dynamic>.from(item);
      if (map['is_deleted'] == true) continue;
      final code = map['code']?.toString();
      if (code == null) continue;
      result.putIfAbsent(code, () => map);
    }
    return result;
  }

  // يجلب حضور موظف خلال شهر
  Future<Map<String, HRAttendanceModel>> getEmployeeMonthAttendance({
    required String companyCode,
    required String employeeCode,
    required String month,
    String? branchCode,
  }) async {
    return CachePartitions.run(() async {
      final readScope = await ReadAuthorizationSnapshot.capture();
      final result = <String, HRAttendanceModel>{};
      final localKey = _attendanceKey(companyCode);

      // ---------- 1) Hive ----------
      if (_codingBox.containsKey(localKey)) {
        final raw = _codingBox.get(localKey);
        if (raw is List) {
          for (final item in raw) {
            if (item is! Map) continue;
            try {
              final model = HRAttendanceModel.fromMap(
                Map<String, dynamic>.from(item),
              );
              if (model.isDeleted) continue;
              if (model.employeeCode != employeeCode) continue;
              if (!model.date.startsWith('$month-')) continue;
              result[model.date] = model;
            } catch (_) {}
          }
        }
      }

      // ⭐ لو Hive فيه بيانات → رجّعها فوراً (سريع)
      if (_covered('attendance', companyCode, employeeCode, month))
        return result;

      // ---------- 2) Server fallback (للشهور القديمة) ----------
      try {
        final url = Uri.parse(
          "$baseUrl/hr/attendance/employee/$companyCode/$employeeCode",
        ).replace(queryParameters: {'month': month});

        readScope.check();
        final response = await AuthHttp.get(url);
        readScope.check();

        if (!_ok(response.statusCode))
          throw StateError('تعذر تحميل حضور الشهر');

        final List<dynamic> data = jsonDecode(response.body);
        final list = <Map<String, dynamic>>[];

        for (final item in data) {
          if (item is! Map) continue;
          final map = Map<String, dynamic>.from(item);
          if (map['is_deleted'] == true) continue;
          list.add(map);

          final model = HRAttendanceModel.fromMap(map);
          result[model.date] = model;
        }

        if (list.isNotEmpty) {
          readScope.check();
          await _mergeIntoHive(
            localKey,
            list,
            uniqueKeyBuilder: (m) => '${m['employee_code']}_${m['date']}',
          );
          readScope.check();
        }

        readScope.check();
        await _markCovered('attendance', companyCode, employeeCode, month);
        readScope.check();
        return result;
      } catch (e) {
        if (e is ReadAuthorizationChanged) rethrow;
        // أوفلاين أو السيرفر مش متاح: نعرض اللي عندنا محليًا بدل ما الشهر يبقى فاضي
        if (result.isNotEmpty) return result;
        rethrow;
      }
    });
  }

  // يحفظ أو يحدّث سجل حضور
  /// حفظ / تحديث حضور
  ///
  /// ⚠️ ملاحظة: هيرجع id من السيرفر (مهم للتعديل لاحقًا)
  Future<Map<String, dynamic>> saveAttendance({
    required HRAttendanceModel model,
  }) async {
    return CachePartitions.run(() async {
      final cacheScope = await ReadAuthorizationSnapshot.capture();
      try {
        cacheScope.check();
        final response = await AuthHttp.post(
          Uri.parse("$baseUrl/hr/attendance/save"),
          headers: {"Content-Type": "application/json"},
          body: jsonEncode(model.toMap()),
        );

        if (!_ok(response.statusCode)) {
          return {
            'success': false,
            'error': 'HTTP ${response.statusCode}: ${response.body}',
          };
        }

        final Map<String, dynamic> result = jsonDecode(response.body);
        if (!cacheScope.isCurrent)
          return {
            'success': true,
            'id': result['id'],
            'action': result['action'],
            'scope_changed': true
          };
        final localKey = _attendanceKey(model.companyCode);

        // تحديث Hive
        List<Map<String, dynamic>> currentList = [];
        if (_codingBox.containsKey(localKey)) {
          final raw = _codingBox.get(localKey);
          if (raw is List) {
            currentList = raw
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .where((e) => e['is_deleted'] != true)
                .toList();
          }
        }

        final newItem = model.toMap();
        newItem['is_deleted'] = false;
        if (result['id'] != null) {
          newItem['id'] = result['id'];
        }

        // إزالة أي عنصر بنفس id
        if (result['id'] != null) {
          currentList.removeWhere(
            (e) => e['id']?.toString() == result['id'].toString(),
          );
        }

        // إزالة أي عنصر بنفس (employee_code + date) — defense in depth
        currentList.removeWhere(
          (e) =>
              e['employee_code']?.toString() == model.employeeCode &&
              e['date']?.toString() == model.date,
        );

        currentList.add(newItem);

        await _codingBox.put(localKey, currentList);

        return {
          'success': true,
          'id': result['id'],
          'action': result['action'],
        };
      } catch (e) {
        return {
          'success': false,
          'error': e.toString(),
        };
      }
    });
  }

  // يحذف سجل حضور (حذف ناعم)
  /// حذف حضور (Soft Delete)
  Future<bool> deleteAttendance({
    required String companyCode,
    required int attendanceId,
  }) async {
    return CachePartitions.run(() async {
      try {
        final response = await AuthHttp.delete(
          Uri.parse(
            "$baseUrl/hr/attendance/delete/$companyCode/$attendanceId",
          ),
        );

        if (!_ok(response.statusCode)) {
          print("❌ [attendance delete] HTTP ${response.statusCode}");
          return false;
        }

        // حذف محلي
        final localKey = _attendanceKey(companyCode);
        if (_codingBox.containsKey(localKey)) {
          final raw = _codingBox.get(localKey);
          if (raw is List) {
            final safeList = raw
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .where(
                  (e) =>
                      e['id']?.toString() != attendanceId.toString() &&
                      e['is_deleted'] != true,
                )
                .toList();

            if (safeList.isEmpty) {
              await _codingBox.delete(localKey);
            } else {
              await _codingBox.put(localKey, safeList);
            }
          }
        }

        return true;
      } catch (e) {
        print("❌ [attendance delete] $e");
        return false;
      }
    });
  }

  // يجلب كل سجلات الحضور (مزامنة كاملة)
  /// Full sync للحضور — آخر 6 شهور
  ///
  /// ⚠️ إصلاح جوهري:
  /// النسخة القديمة كانت بتحمّل "اليوم فقط" → بيانات ناقصة للأبد.
  /// النسخة الجديدة بتحمّل آخر 6 شهور في طلب واحد.
  Future<void> fetchAllAttendance(String companyCode) async {
    return CachePartitions.run(() async {
      final readScope = await ReadAuthorizationSnapshot.capture();
      print("📥 [attendance] FULL SYNC (آخر 6 شهور) — $companyCode");

      try {
        final now = DateTime.now();
        final fromDate = DateTime(now.year, now.month - 6, 1);
        final toDate = now;

        final fromStr = HRConstants.dateToStr(fromDate);
        final toStr = HRConstants.dateToStr(toDate);

        final url =
            Uri.parse("$baseUrl/hr/attendance/list/$companyCode").replace(
          queryParameters: {
            'from_date': fromStr,
            'to_date': toStr,
          },
        );

        readScope.check();
        final response = await AuthHttp.get(url);
        readScope.check();

        if (!_ok(response.statusCode)) {
          throw Exception(
            'فشل تحميل الحضور. HTTP ${response.statusCode}',
          );
        }

        final List<dynamic> data = jsonDecode(response.body);
        final list = <Map<String, dynamic>>[];

        for (final item in data) {
          if (item is! Map) continue;
          final map = Map<String, dynamic>.from(item);
          if (map['is_deleted'] == true) continue;
          list.add(map);
        }

        readScope.check();
        final previous = _codingBox.get(_attendanceKey(companyCode));
        final older = previous is List
            ? previous
                .whereType<Map>()
                .where((row) =>
                    (row['date']?.toString() ?? '').compareTo(fromStr) < 0)
                .toList()
            : <Map>[];
        await _codingBox.put(_attendanceKey(companyCode), [...older, ...list]);
        readScope.check();
        for (var i = 0; i <= 6; i++) {
          final m = DateTime(now.year, now.month - i, 1);
          await _markCovered(
              'attendance', companyCode, '*', HRConstants.monthToStr(m));
          readScope.check();
        }

        print(
          "✅ [attendance] FULL SYNC: ${list.length} سجل "
          "($fromStr → $toStr)",
        );
      } catch (e) {
        print("❌ [attendance] FULL SYNC فشل: $e");
        rethrow;
      }
    });
  }

  // ============================================================
  // تجهيز شهور نافذة المزامنة (من المزامنة، مش من الصفحات)
  //
  // المشكلة اللي بيحلها: التغطية كانت بتتعلّم في الـfull sync بس. أي جهاز
  // عنده last_sync_hr_attendance (يعني مزامنة تزايدية) ما بيدخلش الـfull sync
  // تاني، فالشهر الجديد اللي بيدخل النافذة (مثلاً ديسمبر) ما بيتعلّمش تغطية،
  // وكل قراءة لموظف بتفتح طلب شبكة. الحل: المزامنة بتجهّز الشهر الناقص مرة
  // واحدة على مستوى الشركة وتعلّمه تغطية ثابتة.
  // ============================================================

  /// يتأكد إن شهور نافذة المزامنة (آخر 7 شهور) معلّمة تغطية، ويجيب الشهر
  /// الناقص مرة واحدة لكل شركة. بيتنادى من [syncAll] فقط.
  Future<void> ensureWindowCoverage(String companyCode,
      {bool attendance = true, bool adjustments = true}) async {
    final now = DateTime.now();
    // الحضور: 7 شهور (نفس fetchAllAttendance). التسويات: 6 شهور (نفس
    // fetchAllAdjustments) عشان ما نفتحش شهر زيادة عن نطاق المزامنة.
    final attendanceMonths = [
      for (var i = 0; i <= 6; i++)
        HRConstants.monthToStr(DateTime(now.year, now.month - i, 1))
    ];
    final adjustmentsMonths = [
      for (var i = 0; i < 6; i++)
        HRConstants.monthToStr(DateTime(now.year, now.month - i, 1))
    ];
    if (attendance && SyncReadAccess.allows('attendance')) {
      for (final month in attendanceMonths) {
        if (_covered('attendance', companyCode, '*', month)) continue;
        try {
          await _fetchAttendanceMonth(companyCode, month);
        } catch (e) {
              break;
        }
      }
    }
    if (adjustments && SyncReadAccess.allows('adjustments')) {
      for (final month in adjustmentsMonths) {
        if (_covered('adjustments', companyCode, '*', month)) continue;
        try {
          await _fetchAdjustmentsMonth(companyCode, month);
        } catch (e) {
          break;
        }
      }
    }
  }

  // يجيب شهر حضور كامل (كل الموظفين) ويعلّمه تغطية
  Future<void> _fetchAttendanceMonth(String companyCode, String month) {
    return CachePartitions.run(() async {
      final readScope = await ReadAuthorizationSnapshot.capture();
      final y = int.parse(month.substring(0, 4));
      final m = int.parse(month.substring(5, 7));
      final start = '$month-01';
      final end = HRConstants.dateToStr(DateTime(y, m + 1, 0));
      final url =
          Uri.parse("$baseUrl/hr/attendance/list/$companyCode").replace(
        queryParameters: {'from_date': start, 'to_date': end},
      );
      readScope.check();
      final response = await AuthHttp.get(url);
      readScope.check();
      if (!_ok(response.statusCode))
        throw StateError('HTTP ${response.statusCode}');
      final List<dynamic> data = jsonDecode(response.body);
      final list = <Map<String, dynamic>>[];
      for (final item in data) {
        if (item is! Map) continue;
        final map = Map<String, dynamic>.from(item);
        if (map['is_deleted'] == true) continue;
        list.add(map);
      }
      readScope.check();
      final key = _attendanceKey(companyCode);
      final prev = _codingBox.get(key);
      final kept = prev is List
          ? prev.whereType<Map>().where((row) {
              final d = row['date']?.toString() ?? '';
              return d.compareTo(start) < 0 || d.compareTo(end) > 0;
            }).toList()
          : <Map>[];
      await _codingBox.put(key, [...kept, ...list]);
      readScope.check();
      await _markCovered('attendance', companyCode, '*', month);
    });
  }

  // يجيب شهر تسويات كامل (كل الموظفين) ويعلّمه تغطية
  Future<void> _fetchAdjustmentsMonth(String companyCode, String month) {
    return CachePartitions.run(() async {
      final readScope = await ReadAuthorizationSnapshot.capture();
      final url =
          Uri.parse("$baseUrl/hr/adjustments/list/$companyCode").replace(
        queryParameters: {'month': month},
      );
      readScope.check();
      final response = await AuthHttp.get(url);
      readScope.check();
      if (!_ok(response.statusCode))
        throw StateError('HTTP ${response.statusCode}');
      final List<dynamic> data = jsonDecode(response.body);
      final list = <Map<String, dynamic>>[];
      for (final item in data) {
        if (item is! Map) continue;
        final map = Map<String, dynamic>.from(item);
        if (map['is_deleted'] == true) continue;
        list.add(map);
      }
      readScope.check();
      final key = _adjustmentsKey(companyCode);
      final prev = _codingBox.get(key);
      final kept = prev is List
          ? prev
              .whereType<Map>()
              .where((row) => row['month'] != month)
              .toList()
          : <Map>[];
      await _codingBox.put(key, [...kept, ...list]);
      readScope.check();
      await _markCovered('adjustments', companyCode, '*', month);
    });
  }

  // يزامن تغييرات الحضور من الخادم
  /// Delta sync للحضور
  Future<void> syncChangesFromServer(
    String companyCode, [
    String? lastSync,
  ]) async {
    return CachePartitions.run(() async {
      final readScope = await ReadAuthorizationSnapshot.capture();
      final prefs = await CachePartitions.preferences();
      readScope.check();
      final lastSyncKey = 'last_sync_hr_attendance_$companyCode';
      final lastSyncValue = lastSync ?? prefs.getString(lastSyncKey);
      final v2Candidate = await _captureV2('hr-attendance', companyCode);
      readScope.check();
      if (await _v2Head(
          'hr-attendance', companyCode, prefs, lastSyncKey, v2Candidate)) {
        readScope.check();
        return;
      }

      // جهاز جديد → full sync
      if (lastSyncValue == null || lastSyncValue.isEmpty) {
        await fetchAllAttendance(companyCode);
        readScope.check();
        await _commitV2('hr-attendance', companyCode, v2Candidate);
        await ServerClock.store((k, v) => prefs.setString(k, v), lastSyncKey, _lastServerTime);
        readScope.check();
        return;
      }

      print("📡 [attendance] INCREMENTAL منذ $lastSyncValue");

      try {
        final sinceDt = DateTime.parse(lastSyncValue).toUtc();
        final effectiveSince = sinceDt.toIso8601String();

        final url = Uri.parse("$baseUrl/hr/attendance/changes/$companyCode")
            .replace(queryParameters: {'since': effectiveSince});

        readScope.check();
        final response = await AuthHttp.get(url);
        readScope.check();

        if (!_ok(response.statusCode)) {
          throw Exception(
            'فشل مزامنة الحضور. HTTP ${response.statusCode}',
          );
        }

        final List<dynamic> changes = jsonDecode(response.body);

        if (changes.isEmpty) {
          print("⏭️ [attendance] لا يوجد تغييرات");
          readScope.check();
          await ServerClock.store((k, v) => prefs.setString(k, v), lastSyncKey, _lastServerTime);
          readScope.check();
          await _commitV2('hr-attendance', companyCode, v2Candidate);
          return;
        }

        final localKey = _attendanceKey(companyCode);

        List<Map<String, dynamic>> currentList = [];
        if (_codingBox.containsKey(localKey)) {
          final raw = _codingBox.get(localKey);
          if (raw is List) {
            currentList = raw
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .where((e) => e['is_deleted'] != true)
                .toList();
          }
        }

        for (final item in changes) {
          if (item is! Map) continue;

          final map = Map<String, dynamic>.from(item);
          final action = map['action']?.toString() ??
              (map['is_deleted'] == true ? 'delete' : 'update');

          final empCode = map['employee_code']?.toString() ?? '';
          final date = map['date']?.toString() ?? '';
          if (empCode.isEmpty || date.isEmpty) continue;

          currentList.removeWhere(
            (e) =>
                e['employee_code']?.toString() == empCode &&
                e['date']?.toString() == date,
          );

          if (action == 'delete' || map['is_deleted'] == true) continue;

          map.remove('action');
          map['is_deleted'] = false;
          currentList.add(map);
        }

        if (currentList.isEmpty) {
          await _codingBox.delete(localKey);
          readScope.check();
        } else {
          readScope.check();
          await _codingBox.put(localKey, currentList);
          readScope.check();
        }

        readScope.check();
        await ServerClock.store((k, v) => prefs.setString(k, v), lastSyncKey, _lastServerTime);
        readScope.check();
        await _commitV2('hr-attendance', companyCode, v2Candidate);
        print("✅ [attendance] تم تحديث ${changes.length} تغيير");
      } catch (e) {
        print("❌ [attendance] INCREMENTAL فشل: $e");
        rethrow;
      }
    });
  }

  // ============================================================
  // EXPERIMENT: commit-safe staged HR feeds (migrations 009/010, /hr/<x>/changes-v2)
  // kinds: hr-attendance, hr-vacations, hr-adjustments, hr-settings
  // ============================================================
  static void Function(String kind, String company)? onCheckpointChanged;
  static const hrKinds = [
    'hr-attendance',
    'hr-vacations',
    'hr-adjustments',
    'hr-settings'
  ];

  // يعيد اسم النوع الداخلي
  static String _name(String kind) => const {
        'hr-attendance': 'attendance',
        'hr-vacations': 'vacations',
        'hr-adjustments': 'adjustments',
        'hr-settings': 'employee_settings',
      }[kind]!;

  // يعيد مفتاح صلاحية القراءة للنوع
  /// SyncReadAccess module and the changes-v2 route path for a kind.
  static String accessKeyFor(String kind) => _name(kind);

  // يعيد مسار الخادم للنوع
  static String routeFor(String kind) => const {
        'hr-attendance': '/hr/attendance',
        'hr-vacations': '/hr/vacations',
        'hr-adjustments': '/hr/adjustments',
        'hr-settings': '/hr/employee-settings',
      }[kind]!;

  // يبني مفتاح آخر مزامنة للنوع
  static String _lastKey(String kind, String c) =>
      'last_sync_hr_${_name(kind)}_$c';

  // يعيد مفتاح مؤشر النسخة الثانية للنوع
  static String v2CursorKeyFor(String kind, String c) =>
      '${_lastKey(kind, c)}_v2';

  // يعيد مفتاح نطاق النسخة الثانية للنوع
  static String v2ScopeKeyFor(String kind, String c) =>
      '${_lastKey(kind, c)}_v2scope';

  // يعيد مفتاح عهد النسخة الثانية للنوع
  static String v2EpochKeyFor(String kind, String c) =>
      '${_lastKey(kind, c)}_v2epoch';

  // يعيد مفتاح صلاحية النسخة الثانية للنوع
  static String v2AccessKeyFor(String kind, String c) =>
      '${_lastKey(kind, c)}_v2access';

  // يعيد مفتاح مؤشر النسخة الثانية للحضور
  static String v2CursorKey(String c) => v2CursorKeyFor('hr-attendance', c);

  // يعيد مفتاح نطاق النسخة الثانية للحضور
  static String v2ScopeKey(String c) => v2ScopeKeyFor('hr-attendance', c);

  // يعيد مفتاح عهد النسخة الثانية للحضور
  static String v2EpochKey(String c) => v2EpochKeyFor('hr-attendance', c);

  // يعيد مفتاح صلاحية النسخة الثانية للحضور
  static String v2AccessKey(String c) => v2AccessKeyFor('hr-attendance', c);

  // يعيد مفتاح القائمة المحلية للنوع
  String _listKeyFor(String kind, String c) => switch (kind) {
        'hr-attendance' => _attendanceKey(c),
        'hr-vacations' => _vacationKey(c),
        'hr-adjustments' => _adjustmentsKey(c),
        _ => _employeeSettingsKey(c),
      };

  // ينفذ المزامنة الكاملة للنوع
  Future<void> _fullSyncFor(String kind, String c) => switch (kind) {
        'hr-attendance' => fetchAllAttendance(c),
        'hr-vacations' => fetchAllVacations(c),
        'hr-adjustments' => fetchAllAdjustments(c),
        _ => fetchAllEmployeeSettings(c),
      };

  // يحدد هل النوع يعتمد على نافذة زمنية
  /// Lazy-window kinds keep older months that are not part of the full sync window.
  static bool _windowed(String kind) =>
      kind == 'hr-attendance' || kind == 'hr-adjustments';

  // يعيد بادئة مفاتيح التغطية للنوع
  String? _covPrefix(String kind, String c) => switch (kind) {
        'hr-attendance' => '${c}_hr_coverage_attendance_',
        'hr-adjustments' => '${c}_hr_coverage_adjustments',
        _ => null,
      };

  // يلتقط مؤشر المزامنة ونطاقه وعهده وصلاحيته قبل الجلب
  Future<({String cursor, String scope, String epoch, String access})?>
      _captureV2(String kind, String company) async {
    try {
      final r = await AuthHttp.get(Uri.parse(
              '$baseUrl${routeFor(kind)}/changes-v2/$company?cursor=latest'))
          .timeout(const Duration(seconds: 5));
      if (r.statusCode != 200) return null;
      final m = jsonDecode(r.body);
      _lastServerTime =
          m is Map ? ServerClock.fromPayload(Map<String, dynamic>.from(m)) : null;
      if (m is! Map ||
          m['invalid'] == true ||
          m['next_cursor'] is! String ||
          m['scope'] is! String ||
          (m['scope'] as String).isEmpty ||
          m['access'] is! String) return null;
      return (
        cursor: m['next_cursor'] as String,
        scope: m['scope'] as String,
        epoch: (m['epoch'] ?? '').toString(),
        access: m['access'] as String
      );
    } catch (_) {
      return null;
    }
  }

  // يثبّت المؤشر الملتقط بعد نجاح التطبيق
  Future<void> _commitV2(
      String kind,
      String company,
      ({
        String cursor,
        String scope,
        String epoch,
        String access
      })? cand) async {
    if (cand == null) return;
    try {
      final prefs = await CachePartitions.preferences();
      // A false return is a failed write. A mixed checkpoint (new cursor, old scope) must not be
      // trusted: drop the cursor so the next sync starts from a full sync instead.
      final okAll = await prefs.setString(
              v2ScopeKeyFor(kind, company), cand.scope) &&
          await prefs.setString(v2EpochKeyFor(kind, company), cand.epoch) &&
          await prefs.setString(v2AccessKeyFor(kind, company), cand.access) &&
          await prefs.setString(v2CursorKeyFor(kind, company), cand.cursor);
      if (!okAll) {
        try {
          await prefs.remove(v2CursorKeyFor(kind, company));
        } catch (_) {}
        return;
      }
      try {
        onCheckpointChanged?.call(kind, company);
      } catch (_) {}
    } catch (_) {}
  }

  // يعيد نقطة تحقق للعمل المرحلي للنوع
  Future<({String cursor, String scope})?> stagedCheckpoint(
      String kind, String company) async {
    try {
      if (!SyncReadAccess.allows(_name(kind))) return null;
      final prefs = await CachePartitions.preferences();
      final c = prefs.getString(v2CursorKeyFor(kind, company));
      final s = prefs.getString(v2ScopeKeyFor(kind, company));
      if (c == null || s == null || s.isEmpty) return null;
      return (cursor: c, scope: s);
    } catch (_) {
      return null;
    }
  }

  // يحسب بداية نافذة المزامنة
  static String _windowStart() {
    final now = DateTime.now();
    return HRConstants.dateToStr(DateTime(now.year, now.month - 6, 1));
  }

  // يمسح بيانات التغطية للنوع والشركة
  Future<void> _clearCoverage(String kind, String company,
      {String? olderThanMonth, Set<String>? keepEmployees}) async {
    final prefix = _covPrefix(kind, company);
    if (prefix == null) return;
    for (final k in _codingBox.keys.toList()) {
      final key = k.toString();
      if (!key.startsWith(prefix)) continue;
      if (olderThanMonth != null) {
        final month = key.substring(key.length - 7);
        if (month.compareTo(olderThanMonth) >= 0) continue;
      }
      if (keepEmployees != null) {
        // نحذف بس تغطية الموظف اللي خرج عن النطاق الجديد.
        // مفاتيح التغطية: <prefix><employee>_<yyyy-MM>
        final body = key.substring(prefix.length);
        final cut = body.lastIndexOf('_');
        final employee = cut <= 0 ? body : body.substring(0, cut);
        if (employee == '*' || keepEmployees.contains(employee)) continue;
      }
      await _codingBox.delete(key);
    }
  }

  // يحدد هل الشهر مغطى محليًا
  bool _monthCovered(String kind, String company, String emp, String month) {
    if (kind == 'hr-attendance')
      return _covered('attendance', company, emp, month);
    final prefix = _covPrefix(kind, company);
    if (prefix == null) return false;
    final scope = emp == '*'
        ? PermissionsService().hrCoverageScope
        : PermissionsService().hrEmployeeCoverageScope;
    for (final k in _codingBox.keys) {
      final key = k.toString();
      if (key.startsWith(prefix) && key.endsWith('_$month')) {
        final body = key.substring(prefix.length);
        final cut = body.lastIndexOf('_');
        final keyEmp = cut <= 0 ? body : body.substring(0, cut);
        if (keyEmp != emp && keyEmp != '*') continue;
        final stored = _codingBox.get(key);
        if (PermissionsService.scopeMatches(stored, scope)) return true;
        if (keyEmp == '*' &&
            PermissionsService.scopeMatches(
                stored, PermissionsService().hrCoverageScope)) return true;
      }
    }
    return false;
  }

  // يعيد مطابقة البيانات عند تغيّر ظهور الصفوف
  /// Visibility of rows changed (access fingerprint moved) or the feed was re-applied (epoch only).
  /// Access change: old-scope rows and coverage become unreadable BEFORE the fetch, and the checkpoint
  /// advances only after the replacement arrived. Epoch only: access is unchanged, so old rows stay
  /// readable until the replacement lands. Pending queue entries are never touched or merged.
  Future<bool> _reconcile(String kind, String company,
      ({String cursor, String scope, String epoch, String access}) cand,
      {required bool accessChanged}) async {
    final key = _listKeyFor(kind, company);
    if (accessChanged) {
      await _codingBox.delete(key);
      // تغيير الصلاحيات ما يمسحش تغطية كل الشهور: بنحذف تغطية
      // الموظفين اللي خرجوا عن النطاق الجديد بس (وكذلك '*' إذا اتغيّر نطاقه).
      final viewable = PermissionsService().hrViewableEmployees;
      await _clearCoverage(kind, company,
          keepEmployees: viewable == null || viewable.isEmpty
              ? null
              : viewable.toSet());
    } else if (kind == 'hr-adjustments') {
      await _clearCoverage(kind,
          company); // re-fetch the window months; rows stay until replaced
    }
    try {
      await _fullSyncFor(kind, company);
    } catch (_) {
      return false; // nothing blessed: cursor/scope/access stay as they were
    }
    if (!accessChanged && _windowed(kind)) {
      final start = _windowStart();
      final raw = _codingBox.get(key);
      if (raw is List) {
        final kept = raw.whereType<Map>().where((r) {
          final v = kind == 'hr-attendance'
              ? (r['date']?.toString() ?? '')
              : '${r['month'] ?? ''}-01';
          return v.compareTo(kind == 'hr-attendance'
                  ? start
                  : start.substring(0, 7) + '-01') >=
              0;
        }).toList();
        if (kept.length != raw.length) await _codingBox.put(key, kept);
      }
      await _clearCoverage(kind, company,
          olderThanMonth: start.substring(0, 7));
    }
    await _commitV2(kind, company, cand);
    return true;
  }

  // يطبق دفعة مرحلية واحدة من استجابة التغييرات
  /// Applies one changes-v2 response fetched by the service worker while the app was closed, only
  /// when it continues exactly from the stored cursor and scope, under the read right held NOW.
  /// Windowed kinds apply rows outside the stored window only when already stored (update/removal)
  /// or their month is covered; other older months stay with the lazy loader.
  Future<bool> applyStagedBatch(String kind, String company, dynamic decoded,
      {required String fromCursor, required String fromScope}) async {
    try {
      return await CachePartitions.run(() async {
        final epoch = ReadAuthorizationEpoch.value;
        if (!SyncReadAccess.allows(_name(kind))) return false;
        final prefs = await CachePartitions.preferences();
        if (prefs.getString(v2CursorKeyFor(kind, company)) != fromCursor ||
            prefs.getString(v2ScopeKeyFor(kind, company)) != fromScope)
          return false;
        if (decoded is! Map ||
            decoded['invalid'] == true ||
            decoded['scope'] != fromScope ||
            decoded['next_cursor'] is! String ||
            (decoded['next_cursor'] as String).isEmpty ||
            decoded['items'] is! List) return false;
        final localKey = _listKeyFor(kind, company);
        final raw = _codingBox.get(localKey);
        final list = raw is List
            ? raw
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList()
            : <Map<String, dynamic>>[];
        final start = _windowStart();
        final addedIds = <String>{};
        final scopeBefore = PermissionsService().effectiveScopeSignature();
        final isSettings = kind == 'hr-settings';
        for (final item in decoded['items'] as List) {
          if (item is! Map) return false;
          final m = Map<String, dynamic>.from(
              item.map((k, x) => MapEntry(k.toString(), x)));
          if (m['company_code']?.toString() != company) return false;
          final id = m['id']?.toString() ?? '';
          if (id.isEmpty) return false;
          if (m['tombstone'] == true) {
            list.removeWhere((e) => e['id']?.toString() == id);
            continue;
          }
          final emp = m['employee_code']?.toString() ?? '';
          final date = m['date']?.toString() ?? '';
          if (kind == 'hr-attendance' && (emp.isEmpty || date.isEmpty))
            return false;
          if (isSettings && emp.isEmpty) return false;
          bool same(Map e) =>
              e['id']?.toString() == id ||
              (kind == 'hr-attendance' &&
                  e['employee_code']?.toString() == emp &&
                  e['date']?.toString() == date) ||
              (isSettings && e['employee_code']?.toString() == emp);
          final sameKey = list.indexWhere(same);
          if (sameKey >= 0) {
            final l = StagedChanges.stamp(list[sameKey]['updated_at']);
            final i = StagedChanges.stamp(m['updated_at']);
            if (l != null && i != null && l.isAfter(i)) continue;
          }
          if (m['action'] == 'delete' || m['is_deleted'] == true) {
            list.removeWhere(same);
            continue;
          }
          if (_windowed(kind) && sameKey < 0) {
            final String month;
            final bool inWindow;
            if (kind == 'hr-attendance') {
              month = date.length >= 7 ? date.substring(0, 7) : '';
              inWindow = date.compareTo(start) >= 0;
            } else {
              month = m['month']?.toString() ?? '';
              inWindow = month.isNotEmpty &&
                  month.compareTo(start.substring(0, 7)) >= 0;
            }
            if (!inWindow &&
                !(month.isNotEmpty &&
                    _monthCovered(kind, company, emp, month))) {
              continue; // older month, not stored, not covered: left to the lazy loader
            }
          }
          m.remove('action');
          m.remove('tombstone');
          if (!isSettings) m['is_deleted'] = false;
          if (sameKey >= 0) list.removeAt(sameKey);
          list.add(m);
          addedIds.add(id);
        }
        if (!SyncReadAccess.allows(_name(kind)) ||
            epoch != ReadAuthorizationEpoch.value) return false;
        // One list write, then the cursor: a failed list write leaves the cursor so the batch retries.
        if (list.isEmpty) {
          await _codingBox.delete(localKey);
        } else {
          await _codingBox.put(localKey, list);
        }
        if (!SyncReadAccess.allows(_name(kind)) ||
            PermissionsService().effectiveScopeSignature() != scopeBefore) {
          // Scope moved while writing: take back the rows this batch added.
          final cur = _codingBox.get(localKey);
          if (cur is List) {
            final kept = cur
                .whereType<Map>()
                .where((e) => !addedIds.contains(e['id']?.toString()))
                .toList();
            if (kept.isEmpty) {
              await _codingBox.delete(localKey);
            } else {
              await _codingBox.put(localKey, kept);
            }
          }
          return false;
        }
        // The list is written and idempotent on replay; a failed checkpoint write keeps the old
        // cursor, so the same batch is fetched and merged again.
        if (!await prefs.setString(
            v2CursorKeyFor(kind, company), decoded['next_cursor'] as String))
          return false;
        try {
          onCheckpointChanged?.call(kind, company);
        } catch (_) {}
        return true;
      });
    } catch (_) {
      return false;
    }
  }

  // يفحص رأس النسخة الثانية للمزامنة
  /// Shared head of every incremental sync: capture the cursor, and run a replace-mode reconcile
  /// when the access fingerprint or the feed epoch moved. Returns true when the reconcile handled
  /// the whole sync (caller returns).
  Future<bool> _v2Head(
      String kind,
      String company,
      CachePreferences prefs,
      String lastSyncKey,
      ({
        String cursor,
        String scope,
        String epoch,
        String access
      })? cand) async {
    final storedScope = prefs.getString(v2ScopeKeyFor(kind, company));
    if (cand == null ||
        storedScope == null ||
        storedScope.isEmpty ||
        cand.scope == storedScope) return false;
    final accessChanged =
        prefs.getString(v2AccessKeyFor(kind, company)) != cand.access;
    print(
        '📥 [${_name(kind)}] ${accessChanged ? 'visibility changed' : 'feed epoch changed'} → replace FULL SYNC');
    final ok =
        await _reconcile(kind, company, cand, accessChanged: accessChanged);
    if (!ok) throw StateError('${_name(kind)} reconcile incomplete');
    await ServerClock.store((k, v) => prefs.setString(k, v), lastSyncKey, _lastServerTime);
    return true;
  }

  // يعيد نموذج العملية المعلقة إن وجد
  /// جلب الـ pending model (لو موجود وaction=save)
  HRAttendanceModel? getPendingModel(
    String companyCode,
    String employeeCode,
    String date,
  ) {
    final raw = _pendingBox.get(
      _pendingKey(companyCode, employeeCode, date),
    );

    if (raw is! Map) return null;

    final map = Map<String, dynamic>.from(raw);
    if (map['action'] != 'save') return null;

    final data = map['data'];
    if (data is! Map) return null;

    return HRAttendanceModel.fromMap(
      Map<String, dynamic>.from(data),
    );
  }

  // يحدد هل العملية المعلقة حذف
  /// هل الـ pending من نوع delete؟
  bool isPendingDelete(
    String companyCode,
    String employeeCode,
    String date,
  ) {
    final raw = _pendingBox.get(
      _pendingKey(companyCode, employeeCode, date),
    );

    if (raw is! Map) return false;
    return raw['action'] == 'delete';
  }

  // يضيف عملية حفظ معلقة
  Future<void> addPendingSave(HRAttendanceModel model) async {
    return CachePartitions.run(() async {
      final key =
          _pendingKey(model.companyCode, model.employeeCode, model.date);
      // ⭐ لو كان بيترفع دلوقتي، نلغي علامة الرفع عشان الـ UI يشوف الـ pending الجديد
      _uploadingKeys.remove(key);
      await _pendingBox.put(key, {
        'action': 'save',
        'data': model.toMap(),
        // وسم الملكية: لا يرفعها ولا يرفع عنها التعليق إلا مالكها
        'company_code': model.companyCode,
        'user_uid': FirebaseAuth.instance.currentUser?.uid ?? '',
      });
    });
  }

  // يضيف عملية حذف معلقة
  Future<void> addPendingDelete({
    required String companyCode,
    required String employeeCode,
    required String date,
  }) async {
    return CachePartitions.run(() async {
      final key = _pendingKey(companyCode, employeeCode, date);
      _uploadingKeys.remove(key);
      await _pendingBox.put(key, {
        'action': 'delete',
        'data': null,
        'company_code': companyCode,
        'user_uid': FirebaseAuth.instance.currentUser?.uid ?? '',
      });
    });
  }

  // يزيل عملية معلقة بعد رفعها بنجاح
  /// إزالة pending (بعد ما اترفع بنجاح)
  Future<void> removePending(
    String companyCode,
    String employeeCode,
    String date,
  ) async {
    return CachePartitions.run(() async {
      await _pendingBox.delete(
        _pendingKey(companyCode, employeeCode, date),
      );
    });
  }

  // يحدد هل توجد عملية معلقة للموظف واليوم
  /// هل فيه pending لهذا الموظف/اليوم؟ (بيستثني اللي under upload)
  bool hasPending(
    String companyCode,
    String employeeCode,
    String date,
  ) {
    final key = _pendingKey(companyCode, employeeCode, date);
    if (_uploadingKeys.contains(key)) return false;
    return _pendingBox.containsKey(key);
  }

  // يعيد كل العمليات المعلقة للشركة
  /// كل الـ pending للشركة (بيستثني اللي under upload)
  List<Map<String, dynamic>> getAllPendingForCompany(String companyCode) {
    final prefix = '${companyCode}_';
    final result = <Map<String, dynamic>>[];

    for (final key in _pendingBox.keys) {
      final keyStr = key.toString();
      if (!keyStr.startsWith(prefix)) continue;
      if (_uploadingKeys.contains(keyStr)) continue; // ⭐

      final raw = _pendingBox.get(key);
      if (raw is! Map) continue;

      final map = Map<String, dynamic>.from(raw);
      map['_key'] = keyStr;
      result.add(map);
    }

    return result;
  }

  // يحدد هل يوجد رفع جارٍ للشركة
  /// ⭐ هل فيه رفع شغال دلوقتي للشركة؟
  bool hasUploadingForCompany(String companyCode) {
    return _uploadingKeys.any((k) => k.startsWith('${companyCode}_'));
  }

  // يمسح كل العمليات المعلقة للشركة
  /// حذف كل pending لشركة معينة (عند logout أو reset)
  Future<void> clearPending(String companyCode) async {
    return CachePartitions.run(() async {
      final prefix = '${companyCode}_';
      final toDelete = <dynamic>[];

      for (final key in _pendingBox.keys) {
        if (key.toString().startsWith(prefix)) {
          toDelete.add(key);
        }
      }

      for (final key in toDelete) {
        await _pendingBox.delete(key);
      }
    });
  }

  /// رفع كل pending لموظف معين (يُستخدم في زر "حفظ")
  ///
  /// رفع كل pending لموظف معين (يُستخدم في زر "حفظ")
  ///
  /// ⭐ تحسين: كل السجلات بترفع متوازية (batched 5 at a time)
  /// عشان 3 أيام ماتاخدش 3 ثواني — تاخد ~500ms
  ///
  /// ⭐ onProgress: عشان الـ UI يعرض "2 من 5"
  // The fast-save button and reconnect retry share one per-record upload
  // lane, across HRService instances. UI stays local-first; requests for the
  // same employee/day cannot reach the server out of order.
  static final Map<String, Future<void>> _attendanceUploadTails = {};

  // ينفذ رفع الحضور بالتتابع لكل مفتاح
  Future<T> _attendanceUpload<T>(String key, Future<T> Function() work) async {
    return CachePartitions.run(() async {
      final previous = _attendanceUploadTails[key] ?? Future<void>.value();
      final done = Completer<void>();
      _attendanceUploadTails[key] = done.future;
      await previous;
      try {
        return await work();
      } finally {
        done.complete();
        if (identical(_attendanceUploadTails[key], done.future)) {
          _attendanceUploadTails.remove(key);
        }
      }
    });
  }

  // يحدد هل يحق رفع العملية المعلقة
  bool _mayUploadPending(Map op) {
    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    return uid.isNotEmpty &&
        op['user_uid'] == uid &&
        op['discarded'] != true &&
        op['revoked_hold'] != true;
  }

  // يلتقط لقطة للعملية المعلقة
  Future<Map<String, dynamic>?> _pendingSnapshot(dynamic key) async {
    return CachePartitions.run(() async {
      final raw = _pendingBox.get(key);
      if (raw is! Map) return null;
      final op = Map<String, dynamic>.from(raw);
      if ((op['user_uid']?.toString() ?? '').isEmpty) {
        if (op['ownership_unverified'] != true) {
          op['ownership_unverified'] = true;
          await _pendingBox.put(key, op);
        }
        return null;
      }
      return _mayUploadPending(op) ? op : null;
    });
  }

  // يرفع عملية معلقة واحدة إلى الخادم
  Future<String?> _uploadPendingEntry(
          String companyCode, dynamic key, Map<String, dynamic> expected) =>
      _attendanceUpload(key.toString(), () async {
        final raw = _pendingBox.get(key);
        if (raw is! Map ||
            !_mayUploadPending(raw) ||
            jsonEncode(raw) != jsonEncode(expected)) return null;
        final prefix = '${companyCode}_';
        final suffix = key.toString().substring(prefix.length);
        final divider = suffix.lastIndexOf('_');
        if (divider <= 0) return 'invalid attendance queue key';
        final employee = suffix.substring(0, divider);
        final date = suffix.substring(divider + 1);
        if (expected['action'] == 'delete') {
          int? existingId;
          final rows = _codingBox.get(_attendanceKey(companyCode));
          if (rows is List) {
            for (final item in rows.whereType<Map>()) {
              if (item['employee_code']?.toString() == employee &&
                  item['date']?.toString() == date &&
                  item['is_deleted'] != true) {
                existingId = int.tryParse(item['id']?.toString() ?? '');
                break;
              }
            }
          }
          if (existingId == null) {
            // A prior save may have committed with its reply lost. Resolve the
            // exact employee/day from the server before acknowledging a delete.
            final response = await AuthHttp.get(
                Uri.parse('$baseUrl/hr/attendance/list/$companyCode').replace(
                    queryParameters: {
                  'date': date,
                  'employee_code': employee
                }));
            if (!_ok(response.statusCode)) return 'delete lookup $date failed';
            final items = jsonDecode(response.body);
            if (items is! List) return 'invalid attendance delete lookup';
            for (final item in items.whereType<Map>()) {
              if (item['employee_code']?.toString() == employee &&
                  item['date']?.toString() == date &&
                  item['is_deleted'] != true) {
                existingId = int.tryParse(item['id']?.toString() ?? '');
                if (existingId == null) return 'invalid attendance id';
                break;
              }
            }
          }
          if (existingId != null) {
            // Recheck authority after the lookup and before any mutation.
            final latest = _pendingBox.get(key);
            if (latest is! Map ||
                !_mayUploadPending(latest) ||
                jsonEncode(latest) != jsonEncode(expected)) return null;
            final ok = await deleteAttendance(
                companyCode: companyCode, attendanceId: existingId);
            if (!ok) return 'delete $date failed';
          }
        } else {
          final data = expected['data'];
          if (data is! Map) return 'invalid attendance save payload';
          final model =
              HRAttendanceModel.fromMap(Map<String, dynamic>.from(data));
          if (model.companyCode != companyCode ||
              model.employeeCode != employee ||
              model.date != date) {
            return 'attendance queue target mismatch';
          }
          final result = await saveAttendance(model: model);
          if (result['success'] != true)
            return 'save $date: ${result['error']}';
        }
        await _safeDeletePending(key, expected);
        return null;
      });

  // يرفع كل العمليات المعلقة
  Future<Map<String, dynamic>> commitPending({
    required String companyCode,
    required String employeeCode,
    void Function(int done, int total)? onProgress,
  }) async {
    return CachePartitions.run(() async {
      final prefix = '${companyCode}_${employeeCode}_';
      final snapshot = <dynamic, Map<String, dynamic>>{};
      for (final key in _pendingBox.keys.toList()) {
        if (!key.toString().startsWith(prefix)) continue;
        final op = await _pendingSnapshot(key);
        if (op != null) snapshot[key] = op;
      }
      return _uploadAttendanceSnapshot(companyCode, snapshot,
          onProgress: onProgress);
    });
  }

  // يرفع العمليات المعلقة بشكل سريع
  Future<Map<String, dynamic>> commitPendingFast({
    required String companyCode,
    required String employeeCode,
    void Function()? onCompleted,
  }) async {
    return CachePartitions.run(() async {
      final prefix = '${companyCode}_${employeeCode}_';
      final snapshot = <dynamic, Map<String, dynamic>>{};
      for (final key in _pendingBox.keys.toList()) {
        if (!key.toString().startsWith(prefix)) continue;
        final op = await _pendingSnapshot(key);
        if (op != null) {
          snapshot[key] = op;
          _uploadingKeys.add(key.toString());
        }
      }
      unawaited(() async {
        await _uploadAttendanceSnapshot(companyCode, snapshot);
        if (onCompleted != null) {
          try {
            onCompleted();
          } catch (_) {}
        }
      }());
      return {
        'success': true,
        'pending_count': snapshot.length,
        'saved_count': 0,
        'deleted_count': 0
      };
    });
  }

  // يرفع لقطة الحضور إلى الخادم
  Future<Map<String, dynamic>> _uploadAttendanceSnapshot(
      String companyCode, Map<dynamic, Map<String, dynamic>> snapshot,
      {void Function(int done, int total)? onProgress}) async {
    return CachePartitions.run(() async {
      int done = 0, saved = 0, deleted = 0;
      final errors = <String>[];
      final entries = snapshot.entries.toList();
      onProgress?.call(0, entries.length);
      // Retain existing five-at-a-time concurrency for different days/employees.
      for (int i = 0; i < entries.length; i += 5) {
        final end = (i + 5).clamp(0, entries.length);
        await Future.wait(entries.sublist(i, end).map((entry) async {
          try {
            final error =
                await _uploadPendingEntry(companyCode, entry.key, entry.value);
            if (error != null) {
              errors.add(error);
            } else if (entry.value['action'] == 'delete') {
              deleted++;
            } else {
              saved++;
            }
          } catch (e) {
            errors.add('${entry.key}: $e');
          } finally {
            _uploadingKeys.remove(entry.key.toString());
            done++;
            onProgress?.call(done, entries.length);
          }
        }));
      }
      return {
        'success': errors.isEmpty,
        'saved_count': saved,
        'deleted_count': deleted,
        'errors': errors
      };
    });
  }

  // يحذف العملية المعلقة بأمان
  Future<void> _safeDeletePending(
      dynamic key, Map<String, dynamic> uploadedMap) async {
    return CachePartitions.run(() async {
      final current = _pendingBox.get(key);
      // Include ownership and holds, not only action/data. A revocation applied
      // during the request must not be erased by its acknowledgement.
      if (current is Map &&
          _mayUploadPending(current) &&
          jsonEncode(current) == jsonEncode(uploadedMap)) {
        await _pendingBox.delete(key);
      }
    });
  }

  // يحدد هل المفتاح قيد الرفع
  /// ⭐ هل المفتاح ده تحت الرفع؟
  bool isUploadingKey(String companyCode, String employeeCode, String date) {
    return _uploadingKeys.contains(
      _pendingKey(companyCode, employeeCode, date),
    );
  }

  // يعيد رفع كل العمليات المعلقة
  /// ⭐ جديد: إعادة رفع كل pending للشركة (يُستخدم عند WebSocket reconnect)
  ///
  /// لو المستخدم قفل التطبيق أثناء الحفظ، الـ pending بيفضل في Hive.
  /// الدالة دي بتحاول ترفعه في المرة الجاية.
  Future<void> retryAllPending(String companyCode) async {
    return CachePartitions.run(() async {
      final prefix = '${companyCode}_';
      final byEmployee = <String, Set<String>>{};

      for (final key in _pendingBox.keys) {
        final keyStr = key.toString();
        if (!keyStr.startsWith(prefix)) continue;

        // key = "{company}_{employee}_{date}"
        final withoutCompany = keyStr.substring(prefix.length);
        final lastUnderscore = withoutCompany.lastIndexOf('_');
        if (lastUnderscore <= 0) continue;
        final employee = withoutCompany.substring(0, lastUnderscore);
        if (employee.isEmpty) continue;

        byEmployee.putIfAbsent(employee, () => {}).add(keyStr);
      }

      for (final emp in byEmployee.keys) {
        try {
          await commitPending(companyCode: companyCode, employeeCode: emp);
          print('✅ [retry] pending saved for employee $emp');
        } catch (e) {
          print('❌ [retry] failed for employee $emp: $e');
        }
      }
    });
  }

  // ============================================================
  // ================= 3. VACATIONS ============================
  // ============================================================

  // يبني مفتاح تخزين الإجازات
  String _vacationKey(String companyCode) => '${companyCode}_hr_vacations';

  // يجلب الإجازات
  /// جلب الإجازات (لفترة أو لكل التاريخ)
  Future<List<HRVacationModel>> getVacations({
    required String companyCode,
    String? fromDate,
    String? toDate,
    String? branchCode,
    String? employeeCode,
  }) async {
    return CachePartitions.run(() async {
      final readScope = await ReadAuthorizationSnapshot.capture();
      final localKey = _vacationKey(companyCode);

      // ---------- 1) Hive ----------
      if (_codingBox.containsKey(localKey)) {
        final raw = _codingBox.get(localKey);
        if (raw is List) {
          final models = raw
              .whereType<Map>()
              .map((e) => HRVacationModel.fromMap(
                    Map<String, dynamic>.from(e),
                  ))
              .where((v) => !v.isDeleted)
              .where((v) => fromDate == null || v.date.compareTo(fromDate) >= 0)
              .where((v) => toDate == null || v.date.compareTo(toDate) <= 0)
              .where((v) => v.appliesTo(
                    targetBranch: branchCode,
                    targetEmployee: employeeCode,
                  ))
              .toList();

          // إزالة التكرار
          final unique = <String, HRVacationModel>{};
          for (final m in models) {
            unique['${m.id}_${m.date}_${m.branchCode}_${m.employeeCode}'] = m;
          }
          return unique.values.toList();
        }
      }

      // ---------- 2) السيرفر ----------
      try {
        final url =
            Uri.parse("$baseUrl/hr/vacations/list/$companyCode").replace(
          queryParameters: {
            if (fromDate != null) 'from_date': fromDate,
            if (toDate != null) 'to_date': toDate,
            if (branchCode != null) 'branch_code': branchCode,
            if (employeeCode != null) 'employee_code': employeeCode,
          },
        );

        readScope.check();
        final response = await AuthHttp.get(url);
        readScope.check();

        if (!_ok(response.statusCode)) {
          print("❌ [vacations list] HTTP ${response.statusCode}");
          return [];
        }

        final List<dynamic> data = jsonDecode(response.body);
        final list = <Map<String, dynamic>>[];

        for (final item in data) {
          if (item is! Map) continue;
          final map = Map<String, dynamic>.from(item);
          if (map['is_deleted'] == true) continue;
          list.add(map);
        }

        // نستخدم put مباشر (مش merge) عشان ده fetch كامل
        // بنستبدل القائمة المحلية بالكامل
        readScope.check();
        await _codingBox.put(localKey, list);
        readScope.check();
        // المزامنة الكاملة بتمسح الصفوف المعلقة محليًا — أعد دمجها
        await _restorePendingVacations(companyCode);

        return list.map((e) => HRVacationModel.fromMap(e)).toList();
      } catch (e) {
        print("❌ [vacations list] $e");
        return [];
      }
    });
  }

  // يحفظ أو يحدّث إجازة (متفائل: فوري محليًا + رفع في الخلفية)
  /// حفظ / تحديث إجازة — نمط الحضور: الصف يظهر فورًا برقم محلي سالب،
  /// والخادم يخصص الرقم الرسمي ويُثبَّت عند الإجابة. رفض الخادم يظهر في
  /// شاشة الرفض بسبب نصي.
  Future<Map<String, dynamic>> saveVacation({
    required HRVacationModel model,
  }) async {
    await requireOfflineWritePermission();
    return CachePartitions.run(() async {
      final localKey = _vacationKey(model.companyCode);
      final int rowId = model.id ?? -DateTime.now().millisecondsSinceEpoch;
      final row = <String, dynamic>{
        ...model.toMap(),
        'id': rowId,
        'is_deleted': false,
        'sync_status': 'pending',
        if (rowId < 0) 'local_id': true,
      };

      List<Map<String, dynamic>> current = [];
      if (_codingBox.containsKey(localKey)) {
        final raw = _codingBox.get(localKey);
        if (raw is List) {
          current = raw
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .where((e) => e['is_deleted'] != true)
              .toList();
        }
      }
      current.removeWhere((e) =>
          e['id']?.toString() == rowId.toString() ||
          (e['date']?.toString() == model.date &&
              (e['branch_code']?.toString() ?? '') ==
                  (model.branchCode ?? '') &&
              (e['employee_code']?.toString() ?? '') ==
                  (model.employeeCode ?? '')));
      current.add(row);
      await _codingBox.put(localKey, current);

      await OfflineWriteQueue.instance.enqueueSave(
        _vacationsAdapter,
        key: 'v$rowId',
        companyCode: model.companyCode,
        data: row,
      );
      unawaited(OfflineWriteQueue.instance
          .syncPending(_vacationsAdapter, model.companyCode));
      return {'success': true, 'id': rowId, 'action': 'pending'};
    });
  }

  // يحذف إجازة (متفائل: تختفي فورًا + الحذف يكسب)
  /// حذف إجازة — صف لم يصل الخادم بعد (رقم سالب) يُسقط من الطابور فقط.
  Future<bool> deleteVacation({
    required String companyCode,
    required int vacationId,
  }) async {
    await requireOfflineWritePermission();
    return CachePartitions.run(() async {
      final localKey = _vacationKey(companyCode);
      if (_codingBox.containsKey(localKey)) {
        final raw = _codingBox.get(localKey);
        if (raw is List) {
          final safeList = raw
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .where((e) =>
                  e['id']?.toString() != vacationId.toString() &&
                  e['is_deleted'] != true)
              .toList();
          if (safeList.isEmpty) {
            await _codingBox.delete(localKey);
          } else {
            await _codingBox.put(localKey, safeList);
          }
        }
      }
      final key = 'v$vacationId';
      if (vacationId < 0) {
        if (CachePartitions.isBoxOpen(vacationsPendingBox)) {
          await CachePartitions.box(vacationsPendingBox).delete(key);
        }
        return true;
      }
      await OfflineWriteQueue.instance.enqueueDelete(
        _vacationsAdapter,
        key: key,
        companyCode: companyCode,
        data: {'id': vacationId},
      );
      unawaited(OfflineWriteQueue.instance
          .syncPending(_vacationsAdapter, companyCode));
      return true;
    });
  }

  // ============================================================
  // طابور الإجازات: إجابة الخادم، إعادة دمج المعلّقات، واجهة الطابور
  // ============================================================

  // يثبّت الرقم الرسمي على الصف المحلي بعد قبول الخادم
  Future<void> _applyVacationAck(
      String company, int localId, Map result) async {
    return CachePartitions.run(() async {
      final localKey = _vacationKey(company);
      final raw = _codingBox.get(localKey);
      if (raw is! List) return;
      final serverId = (result['id'] as num?)?.toInt();
      final updated = <Map<String, dynamic>>[];
      for (final item in raw) {
        if (item is! Map) continue;
        final map = Map<String, dynamic>.from(item);
        if (map['id']?.toString() == localId.toString()) {
          if (serverId != null) map['id'] = serverId;
          map['sync_status'] = 'synced';
          map.remove('local_id');
        }
        if (map['is_deleted'] == true) continue;
        updated.add(map);
      }
      if (updated.isEmpty) {
        await _codingBox.delete(localKey);
      } else {
        await _codingBox.put(localKey, updated);
      }
    });
  }

  // يعيد دمج الصفوف المعلقة بعد مزامنة كاملة (استبدال للقائمة)
  Future<void> _restorePendingVacations(String company) async {
    return CachePartitions.run(() async {
      if (!CachePartitions.isBoxOpen(vacationsPendingBox)) return;
      final box = CachePartitions.box(vacationsPendingBox);
      final localKey = _vacationKey(company);
      final raw = _codingBox.get(localKey);
      final rows = raw is List
          ? raw
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .where((e) => e['is_deleted'] != true)
              .toList()
          : <Map<String, dynamic>>[];
      var changed = false;
      for (final key in box.keys.toList()) {
        final op = box.get(key);
        if (op is! Map ||
            op['action'] != 'save' ||
            op['discarded'] == true ||
            op['company_code']?.toString() != company) continue;
        final data = op['data'];
        if (data is! Map) continue;
        final map = Map<String, dynamic>.from(data);
        final id = map['id']?.toString() ?? '';
        if (id.isEmpty) continue;
        if (rows.any((e) => e['id']?.toString() == id)) continue;
        map['sync_status'] =
            op['blocked_conflict'] == true ? 'rejected' : 'pending';
        rows.add(map);
        changed = true;
      }
      if (changed) await _codingBox.put(localKey, rows);
    });
  }

  // يدفع معلقات الإجازات (التزامن المركزي)
  Future<void> syncPendingVacations(String companyCode) =>
      OfflineWriteQueue.instance.syncPending(_vacationsAdapter, companyCode);

  // يعيد عدد الإجازات المعلقة
  int pendingVacationsCount(String companyCode) =>
      OfflineWriteQueue.instance.pendingCount(_vacationsAdapter, companyCode);

  // يعيد الإجازات المرفوضة (شاشة الرفض)
  List<Map<String, dynamic>> rejectedVacations(String companyCode) =>
      OfflineWriteQueue.instance.rejectedOps(_vacationsAdapter, companyCode);

  // يسقط إجازة مرفوضة بقرار المستخدم
  /// يعيد محاولة عملية مرفوضة كما هي (بدون تعديل)
  Future<void> retryRejectedVacation(String key) =>
      OfflineWriteQueue.instance.retryRejected(_vacationsAdapter, key);

  Future<void> discardRejectedVacation(String companyCode, String key) async {
    final box = CachePartitions.isBoxOpen(vacationsPendingBox)
        ? CachePartitions.box(vacationsPendingBox)
        : null;
    final raw = box?.get(key);
    final data = raw is Map && raw['data'] is Map
        ? Map<String, dynamic>.from(raw['data'] as Map)
        : <String, dynamic>{};
    await OfflineWriteQueue.instance.discard(_vacationsAdapter, key);
    final id = data['id']?.toString() ?? '';
    if (id.isEmpty) return;
    await CachePartitions.run(() async {
      final localKey = _vacationKey(companyCode);
      final current = _codingBox.get(localKey);
      if (current is! List) return;
      final kept = current
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .where((e) => e['id']?.toString() != id && e['is_deleted'] != true)
          .toList();
      if (kept.isEmpty) {
        await _codingBox.delete(localKey);
      } else {
        await _codingBox.put(localKey, kept);
      }
    });
  }

  // يجلب كل الإجازات (مزامنة كاملة)
  /// Full sync للإجازات
  ///
  /// الإجازات عادةً قليلة (10-30 سجل/سنة) → ناخد كل التاريخ
  /// في طلب واحد (مش محتاجين from_date/to_date).
  Future<void> fetchAllVacations(String companyCode) async {
    return CachePartitions.run(() async {
      final readScope = await ReadAuthorizationSnapshot.capture();
      print("📥 [vacations] FULL SYNC — $companyCode");

      try {
        final url = Uri.parse("$baseUrl/hr/vacations/list/$companyCode");

        readScope.check();
        final response = await AuthHttp.get(url);
        readScope.check();

        if (!_ok(response.statusCode)) {
          throw Exception('فشل تحميل الإجازات. HTTP ${response.statusCode}');
        }

        final List<dynamic> data = jsonDecode(response.body);
        final list = <Map<String, dynamic>>[];

        for (final item in data) {
          if (item is! Map) continue;
          final map = Map<String, dynamic>.from(item);
          if (map['is_deleted'] == true) continue;
          list.add(map);
        }

        readScope.check();
        await _codingBox.put(_vacationKey(companyCode), list);
        readScope.check();

        print("✅ [vacations] FULL SYNC: ${list.length} سجل");
      } catch (e) {
        print("❌ [vacations] FULL SYNC فشل: $e");
        rethrow;
      }
    });
  }

  // يزامن تغييرات الإجازات من الخادم
  /// Delta sync للإجازات
  Future<void> syncVacationsChangesFromServer(
    String companyCode, [
    String? lastSync,
  ]) async {
    return CachePartitions.run(() async {
      final readScope = await ReadAuthorizationSnapshot.capture();
      final prefs = await CachePartitions.preferences();
      readScope.check();
      final lastSyncKey = 'last_sync_hr_vacations_$companyCode';
      final lastSyncValue = lastSync ?? prefs.getString(lastSyncKey);
      final v2Candidate = await _captureV2('hr-vacations', companyCode);
      readScope.check();
      if (await _v2Head(
          'hr-vacations', companyCode, prefs, lastSyncKey, v2Candidate)) {
        readScope.check();
        return;
      }

      if (lastSyncValue == null || lastSyncValue.isEmpty) {
        await fetchAllVacations(companyCode);
        readScope.check();
        await _commitV2('hr-vacations', companyCode, v2Candidate);
        await ServerClock.store((k, v) => prefs.setString(k, v), lastSyncKey, _lastServerTime);
        readScope.check();
        return;
      }

      print("📡 [vacations] INCREMENTAL منذ $lastSyncValue");

      try {
        final sinceDt = DateTime.parse(lastSyncValue).toUtc();
        final effectiveSince = sinceDt.toIso8601String();

        final url = Uri.parse("$baseUrl/hr/vacations/changes/$companyCode")
            .replace(queryParameters: {'since': effectiveSince});

        readScope.check();
        final response = await AuthHttp.get(url);
        readScope.check();

        if (!_ok(response.statusCode)) {
          throw Exception('فشل مزامنة الإجازات. HTTP ${response.statusCode}');
        }

        final List<dynamic> changes = jsonDecode(response.body);

        if (changes.isEmpty) {
          print("⏭️ [vacations] لا يوجد تغييرات");
          readScope.check();
          await ServerClock.store((k, v) => prefs.setString(k, v), lastSyncKey, _lastServerTime);
          readScope.check();
          await _commitV2('hr-vacations', companyCode, v2Candidate);
          return;
        }

        final localKey = _vacationKey(companyCode);

        List<Map<String, dynamic>> currentList = [];
        if (_codingBox.containsKey(localKey)) {
          final raw = _codingBox.get(localKey);
          if (raw is List) {
            currentList = raw
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .where((e) => e['is_deleted'] != true)
                .toList();
          }
        }

        for (final item in changes) {
          if (item is! Map) continue;

          final map = Map<String, dynamic>.from(item);
          final action = map['action']?.toString() ??
              (map['is_deleted'] == true ? 'delete' : 'update');

          final id = map['id']?.toString() ?? '';
          if (id.isEmpty) continue;

          currentList.removeWhere(
            (e) => e['id']?.toString() == id,
          );

          if (action == 'delete' || map['is_deleted'] == true) continue;

          map.remove('action');
          map['is_deleted'] = false;
          currentList.add(map);
        }

        if (currentList.isEmpty) {
          await _codingBox.delete(localKey);
          readScope.check();
        } else {
          readScope.check();
          await _codingBox.put(localKey, currentList);
          readScope.check();
        }

        readScope.check();
        await ServerClock.store((k, v) => prefs.setString(k, v), lastSyncKey, _lastServerTime);
        readScope.check();
        await _commitV2('hr-vacations', companyCode, v2Candidate);
        print("✅ [vacations] تم تحديث ${changes.length} تغيير");
      } catch (e) {
        print("❌ [vacations] INCREMENTAL فشل: $e");
        rethrow;
      }
    });
  }

  // ============================================================
  // ================= 4. ADJUSTMENTS ==========================
  // ============================================================

  // يبني مفتاح تخزين التسويات
  String _adjustmentsKey(String companyCode) => '${companyCode}_hr_adjustments';

  // يجلب تسويات شهر محدد
  /// جلب تسويات شهر معين (كل الموظفين)
  Future<List<HRAdjustmentModel>> getAdjustmentsForMonth({
    required String companyCode,
    required String month,
    String? branchCode,
  }) async {
    return CachePartitions.run(() async {
      final readScope = await ReadAuthorizationSnapshot.capture();
      final localKey = _adjustmentsKey(companyCode);

      // ---------- 1) Hive ----------
      final coverageKind = 'adjustments_branch_${branchCode ?? '*'}';
      final covered = _covered(coverageKind, companyCode, '*', month) ||
          _covered('adjustments', companyCode, '*', month);
      if (covered && _codingBox.containsKey(localKey)) {
        final raw = _codingBox.get(localKey);
        if (raw is List) {
          final models = raw
              .whereType<Map>()
              .map((e) => HRAdjustmentModel.fromMap(
                    Map<String, dynamic>.from(e),
                  ))
              .where((a) => !a.isDeleted)
              .where((a) => a.month == month)
              .where((a) => branchCode == null || a.branchCode == branchCode)
              .toList();

          // إزالة التكرار
          final unique = <String, HRAdjustmentModel>{};
          for (final m in models) {
            unique['${m.id}_${m.employeeCode}_${m.type}_${m.amount}'] = m;
          }
          return unique.values.toList();
        }
      }

      // ---------- 2) السيرفر ----------
      try {
        final url =
            Uri.parse("$baseUrl/hr/adjustments/list/$companyCode").replace(
          queryParameters: {
            'month': month,
            if (branchCode != null) 'branch_code': branchCode,
          },
        );

        readScope.check();
        final response = await AuthHttp.get(url);
        readScope.check();

        if (!_ok(response.statusCode)) {
          print("❌ [adjustments list] HTTP ${response.statusCode}");
          throw StateError('تعذر تحميل شهر التسويات');
        }

        final List<dynamic> data = jsonDecode(response.body);
        final list = <Map<String, dynamic>>[];

        for (final item in data) {
          if (item is! Map) continue;
          final map = Map<String, dynamic>.from(item);
          if (map['is_deleted'] == true) continue;
          list.add(map);
        }

        readScope.check();
        await _mergeIntoHive(
          localKey,
          list,
          uniqueKeyBuilder: (m) =>
              m['id']?.toString() ??
              '${m['employee_code']}_${m['month']}_${m['type']}',
        );
        readScope.check();

        await _markCovered(coverageKind, companyCode, '*', month);
        readScope.check();
        return list.map((e) => HRAdjustmentModel.fromMap(e)).toList();
      } catch (e) {
        print("❌ [adjustments list] $e");
        if (e is ReadAuthorizationChanged) rethrow;
        // أوفلاين: نفس بيانات الشهر من الكاش
        final cached = _localAdjustments(companyCode, month, branchCode);
        if (cached.isNotEmpty) return cached;
        rethrow;
      }
    });
  }

  // يجلب تسويات موظف في شهر محدد
  /// جلب تسويات موظف في شهر معين
  Future<List<HRAdjustmentModel>> getEmployeeAdjustments({
    required String companyCode,
    required String employeeCode,
    required String month,
  }) async {
    return CachePartitions.run(() async {
      final readScope = await ReadAuthorizationSnapshot.capture();
      final localKey = _adjustmentsKey(companyCode);

      // ---------- 1) Hive ----------
      if (_covered('adjustments', companyCode, employeeCode, month) &&
          _codingBox.containsKey(localKey)) {
        final raw = _codingBox.get(localKey);
        if (raw is List) {
          final models = raw
              .whereType<Map>()
              .map((e) => HRAdjustmentModel.fromMap(
                    Map<String, dynamic>.from(e),
                  ))
              .where((a) =>
                  !a.isDeleted &&
                  a.employeeCode == employeeCode &&
                  a.month == month)
              .toList();

          // إزالة التكرار
          final unique = <String, HRAdjustmentModel>{};
          for (final m in models) {
            unique['${m.id}_${m.type}'] = m;
          }
          return unique.values.toList();
        }
      }

      // ---------- 2) السيرفر ----------
      try {
        final url = Uri.parse(
          "$baseUrl/hr/adjustments/employee/$companyCode/$employeeCode",
        ).replace(
          queryParameters: {'month': month},
        );

        readScope.check();
        final response = await AuthHttp.get(url);
        readScope.check();

        if (!_ok(response.statusCode)) {
          print("❌ [employee adjustments] HTTP ${response.statusCode}");
          throw StateError('تعذر تحميل تسويات الشهر');
        }

        final List<dynamic> data = jsonDecode(response.body);
        final list = <Map<String, dynamic>>[];

        for (final item in data) {
          if (item is! Map) continue;
          final map = Map<String, dynamic>.from(item);
          if (map['is_deleted'] == true) continue;
          list.add(map);
        }

        readScope.check();
        final prior = _codingBox.get(localKey);
        final kept = prior is List
            ? prior
                .whereType<Map>()
                .where((row) =>
                    row['employee_code'] != employeeCode ||
                    row['month'] != month)
                .toList()
            : <Map>[];
        await _codingBox.put(localKey, [...kept, ...list]);
        readScope.check();

        readScope.check();
        await _markCovered('adjustments', companyCode, employeeCode, month);
        readScope.check();
        return list.map((e) => HRAdjustmentModel.fromMap(e)).toList();
      } catch (e) {
        print("❌ [employee adjustments] $e");
        if (e is ReadAuthorizationChanged) rethrow;
        // أوفلاين: نفس بيانات الموظف من الكاش
        final cached = _localAdjustments(companyCode, month, null)
            .where((a) => a.employeeCode == employeeCode)
            .toList();
        if (cached.isNotEmpty) return cached;
        rethrow;
      }
    });
  }

  // تسويات شهر من الكاش فقط (بدون شبكة) — للعرض أوفلاين
  List<HRAdjustmentModel> _localAdjustments(
      String companyCode, String month, String? branchCode) {
    final raw = _codingBox.get(_adjustmentsKey(companyCode));
    if (raw is! List) return const [];
    final models = raw
        .whereType<Map>()
        .map((e) => HRAdjustmentModel.fromMap(Map<String, dynamic>.from(e)))
        .where((a) => !a.isDeleted)
        .where((a) => a.month == month)
        .where((a) => branchCode == null || a.branchCode == branchCode)
        .toList();
    final unique = <String, HRAdjustmentModel>{};
    for (final m in models) {
      unique['${m.id}_${m.employeeCode}_${m.type}_${m.amount}'] = m;
    }
    return unique.values.toList();
  }

  // يحفظ تسوية (خصم أو مكافأة أو سلفة)
  /// حفظ تسوية (خصم/مكافأة/سلفة): محلي فوري + رفع خلفية (نمط الحضور).
  /// الصف الجديد يأخذ رقمًا محليًا سالبًا لحين رد الخادم.
  Future<Map<String, dynamic>> saveAdjustment({
    required HRAdjustmentModel model,
  }) async {
    await requireOfflineWritePermission();
    return CachePartitions.run(() async {
      try {
        final localKey = _adjustmentsKey(model.companyCode);
        final int rowId = model.id ?? -DateTime.now().microsecondsSinceEpoch;
        final row = <String, dynamic>{
          ...model.toMap(),
          'id': rowId,
          'is_deleted': false,
          'sync_status': 'pending',
          if (rowId < 0) 'local_id': true,
          // مرجع ثابت للعملية: لو ضاع رد الحفظ وأُعيد الرفع،
          // الخادم يطابق نفس التسوية بدل ما يسجّل خصم أو مكافأة مرتين.
          if (rowId < 0) 'client_ref': 'adj-$rowId',
        };

        List<Map<String, dynamic>> current = [];
        if (_codingBox.containsKey(localKey)) {
          final raw = _codingBox.get(localKey);
          if (raw is List) {
            current = raw
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .where((e) => e['is_deleted'] != true)
                .toList();
          }
        }
        current.removeWhere((e) => e['id']?.toString() == rowId.toString());
        current.add(row);
        await _codingBox.put(localKey, current);

        await OfflineWriteQueue.instance.enqueueSave(
          _adjustmentsAdapter,
          key: 'a$rowId',
          companyCode: model.companyCode,
          data: row,
        );
        unawaited(OfflineWriteQueue.instance
            .syncPending(_adjustmentsAdapter, model.companyCode));
        return {'success': true, 'id': rowId, 'action': 'pending'};
      } catch (e) {
        return {
          'success': false,
          'error': friendlyConnectivityError(e),
        };
      }
    });
  }

  // يحذف تسوية
  /// حذف تسوية (متفائل: تختفي فورًا + الحذف يكسب). صف لم يصل الخادم بعد
  /// (رقم سالب) يُسقط من الطابور فقط.
  Future<bool> deleteAdjustment({
    required String companyCode,
    required int adjustmentId,
  }) async {
    await requireOfflineWritePermission();
    return CachePartitions.run(() async {
      try {
        final localKey = _adjustmentsKey(companyCode);
        if (_codingBox.containsKey(localKey)) {
          final raw = _codingBox.get(localKey);
          if (raw is List) {
            final safeList = raw
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .where(
                  (e) =>
                      e['id']?.toString() != adjustmentId.toString() &&
                      e['is_deleted'] != true,
                )
                .toList();
            if (safeList.isEmpty) {
              await _codingBox.delete(localKey);
            } else {
              await _codingBox.put(localKey, safeList);
            }
          }
        }
        final key = 'a$adjustmentId';
        if (adjustmentId < 0) {
          if (CachePartitions.isBoxOpen(adjustmentsPendingBox)) {
            await CachePartitions.box(adjustmentsPendingBox).delete(key);
          }
          return true;
        }
        await OfflineWriteQueue.instance.enqueueDelete(
          _adjustmentsAdapter,
          key: key,
          companyCode: companyCode,
          data: {'id': adjustmentId},
        );
        unawaited(OfflineWriteQueue.instance
            .syncPending(_adjustmentsAdapter, companyCode));
        return true;
      } catch (e) {
        print("❌ [adjustment delete] $e");
        return false;
      }
    });
  }

  // ============================================================
  // طابور التسويات: إجابة الخادم، إعادة دمج المعلّقات، واجهة الطابور
  // ============================================================

  // يثبّت الرقم الرسمي على الصف المحلي بعد قبول الخادم
  Future<void> _applyAdjustmentAck(
      String company, int localId, Map result) async {
    return CachePartitions.run(() async {
      final localKey = _adjustmentsKey(company);
      final raw = _codingBox.get(localKey);
      if (raw is! List) return;
      final serverId = (result['id'] as num?)?.toInt();
      final updated = <Map<String, dynamic>>[];
      for (final item in raw) {
        if (item is! Map) continue;
        final map = Map<String, dynamic>.from(item);
        if (map['id']?.toString() == localId.toString()) {
          if (serverId != null) map['id'] = serverId;
          map['sync_status'] = 'synced';
          map.remove('local_id');
        }
        if (map['is_deleted'] == true) continue;
        updated.add(map);
      }
      if (updated.isEmpty) {
        await _codingBox.delete(localKey);
      } else {
        await _codingBox.put(localKey, updated);
      }
    });
  }

  // يعيد دمج الصفوف المعلقة بعد مزامنة كاملة (استبدال للقائمة)
  Future<void> _restorePendingAdjustments(String company) async {
    return CachePartitions.run(() async {
      if (!CachePartitions.isBoxOpen(adjustmentsPendingBox)) return;
      final box = CachePartitions.box(adjustmentsPendingBox);
      final localKey = _adjustmentsKey(company);
      final raw = _codingBox.get(localKey);
      final rows = raw is List
          ? raw
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .where((e) => e['is_deleted'] != true)
              .toList()
          : <Map<String, dynamic>>[];
      var changed = false;
      for (final key in box.keys.toList()) {
        final op = box.get(key);
        if (op is! Map ||
            op['action'] != 'save' ||
            op['discarded'] == true ||
            op['company_code']?.toString() != company) continue;
        final data = op['data'];
        if (data is! Map) continue;
        final map = Map<String, dynamic>.from(data);
        final id = map['id']?.toString() ?? '';
        if (id.isEmpty) continue;
        if (rows.any((e) => e['id']?.toString() == id)) continue;
        map['sync_status'] =
            op['blocked_conflict'] == true ? 'rejected' : 'pending';
        rows.add(map);
        changed = true;
      }
      if (changed) await _codingBox.put(localKey, rows);
    });
  }

  Future<void> syncPendingAdjustments(String companyCode) =>
      OfflineWriteQueue.instance.syncPending(_adjustmentsAdapter, companyCode);

  int pendingAdjustmentsCount(String companyCode) => OfflineWriteQueue.instance
      .pendingCount(_adjustmentsAdapter, companyCode);

  List<Map<String, dynamic>> rejectedAdjustments(String companyCode) =>
      OfflineWriteQueue.instance.rejectedOps(_adjustmentsAdapter, companyCode);

  Future<void> retryRejectedAdjustment(String key) =>
      OfflineWriteQueue.instance.retryRejected(_adjustmentsAdapter, key);

  Future<void> discardRejectedAdjustment(String companyCode, String key) async {
    final box = CachePartitions.isBoxOpen(adjustmentsPendingBox)
        ? CachePartitions.box(adjustmentsPendingBox)
        : null;
    final raw = box?.get(key);
    final data = raw is Map && raw['data'] is Map
        ? Map<String, dynamic>.from(raw['data'] as Map)
        : <String, dynamic>{};
    final wasSave = raw is Map && raw['action'] == 'save';
    await OfflineWriteQueue.instance.discard(_adjustmentsAdapter, key);
    final id = data['id']?.toString() ?? '';
    if (id.isEmpty || !wasSave) return;
    await CachePartitions.run(() async {
      final localKey = _adjustmentsKey(companyCode);
      final current = _codingBox.get(localKey);
      if (current is! List) return;
      final kept = current
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .where((e) => e['id']?.toString() != id && e['is_deleted'] != true)
          .toList();
      if (kept.isEmpty) {
        await _codingBox.delete(localKey);
      } else {
        await _codingBox.put(localKey, kept);
      }
    });
  }

  // يجلب كل التسويات (مزامنة كاملة)
  /// Full sync للتسويات — آخر 6 شهور
  ///
  /// ملاحظة: الباك بيحتاج month إجباري، فبنلف على 6 شهور.
  /// 6 طلبات بس (مش كثيرة) — تتم مرة واحدة لكل جهاز.
  Future<void> fetchAllAdjustments(String companyCode) async {
    return CachePartitions.run(() async {
      final readScope = await ReadAuthorizationSnapshot.capture();
      print("📥 [adjustments] FULL SYNC (آخر 6 شهور) — $companyCode");

      try {
        final now = DateTime.now();
        var failed = false;
        final completed = <String, List<Map<String, dynamic>>>{};

        // نلف على 6 شهور (الحالي + 5 قبله)
        for (int i = 0; i < 6; i++) {
          final monthDate = DateTime(now.year, now.month - i, 1);
          final monthStr = HRConstants.monthToStr(monthDate);

          if (_covered('adjustments', companyCode, '*', monthStr)) continue;
          try {
            final allItems = <Map<String, dynamic>>[];
            final url = Uri.parse(
              "$baseUrl/hr/adjustments/list/$companyCode",
            ).replace(
              queryParameters: {'month': monthStr},
            );

            readScope.check();
            final response = await AuthHttp.get(url);
            readScope.check();

            if (!_ok(response.statusCode)) {
              print("⚠️ [adjustments] $monthStr: HTTP ${response.statusCode}");
              failed = true;
              continue;
            }

            final List<dynamic> data = jsonDecode(response.body);
            for (final item in data) {
              if (item is! Map) continue;
              final map = Map<String, dynamic>.from(item);
              if (map['is_deleted'] == true) continue;
              allItems.add(map);
            }
            completed[monthStr] = allItems;
          } catch (e) {
            if (e is ReadAuthorizationChanged) rethrow;
            print("⚠️ [adjustments] $monthStr: $e");
            failed = true;
          }
        }

        readScope.check();
        for (final entry in completed.entries) {
          readScope.check();
          final old = _codingBox.get(_adjustmentsKey(companyCode));
          final kept = old is List
              ? old
                  .whereType<Map>()
                  .where((row) => row['month'] != entry.key)
                  .toList()
              : <Map>[];
          await _codingBox
              .put(_adjustmentsKey(companyCode), [...kept, ...entry.value]);
          readScope.check();
          await _markCovered('adjustments', companyCode, '*', entry.key);
          readScope.check();
        }
        await _restorePendingAdjustments(companyCode);
        if (failed)
          throw StateError('لم يكتمل تحميل شهور التسويات. ستتم إعادة المحاولة');
      } catch (e) {
        print("❌ [adjustments] FULL SYNC فشل: $e");
        rethrow;
      }
    });
  }

  // يزامن تغييرات التسويات من الخادم
  /// Delta sync للتسويات
  Future<void> syncAdjustmentsChangesFromServer(
    String companyCode, [
    String? lastSync,
  ]) async {
    return CachePartitions.run(() async {
      final readScope = await ReadAuthorizationSnapshot.capture();
      final prefs = await CachePartitions.preferences();
      readScope.check();
      final lastSyncKey = 'last_sync_hr_adjustments_$companyCode';
      final lastSyncValue = lastSync ?? prefs.getString(lastSyncKey);
      final v2Candidate = await _captureV2('hr-adjustments', companyCode);
      readScope.check();
      if (await _v2Head(
          'hr-adjustments', companyCode, prefs, lastSyncKey, v2Candidate)) {
        readScope.check();
        return;
      }

      if (lastSyncValue == null || lastSyncValue.isEmpty) {
        await fetchAllAdjustments(companyCode);
        readScope.check();
        await _commitV2('hr-adjustments', companyCode, v2Candidate);
        await ServerClock.store((k, v) => prefs.setString(k, v), lastSyncKey, _lastServerTime);
        readScope.check();
        return;
      }

      print("📡 [adjustments] INCREMENTAL منذ $lastSyncValue");

      try {
        final sinceDt = DateTime.parse(lastSyncValue).toUtc();
        final effectiveSince = sinceDt.toIso8601String();

        final url = Uri.parse("$baseUrl/hr/adjustments/changes/$companyCode")
            .replace(queryParameters: {'since': effectiveSince});

        readScope.check();
        final response = await AuthHttp.get(url);
        readScope.check();

        if (!_ok(response.statusCode)) {
          throw Exception('فشل مزامنة التسويات. HTTP ${response.statusCode}');
        }

        final List<dynamic> changes = jsonDecode(response.body);

        if (changes.isEmpty) {
          print("⏭️ [adjustments] لا يوجد تغييرات");
          readScope.check();
          await ServerClock.store((k, v) => prefs.setString(k, v), lastSyncKey, _lastServerTime);
          readScope.check();
          await _commitV2('hr-adjustments', companyCode, v2Candidate);
          return;
        }

        final localKey = _adjustmentsKey(companyCode);

        List<Map<String, dynamic>> currentList = [];
        if (_codingBox.containsKey(localKey)) {
          final raw = _codingBox.get(localKey);
          if (raw is List) {
            currentList = raw
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .where((e) => e['is_deleted'] != true)
                .toList();
          }
        }

        for (final item in changes) {
          if (item is! Map) continue;

          final map = Map<String, dynamic>.from(item);
          final action = map['action']?.toString() ??
              (map['is_deleted'] == true ? 'delete' : 'update');

          final id = map['id']?.toString() ?? '';
          if (id.isEmpty) continue;

          currentList.removeWhere(
            (e) => e['id']?.toString() == id,
          );

          if (action == 'delete' || map['is_deleted'] == true) continue;

          map.remove('action');
          map['is_deleted'] = false;
          currentList.add(map);
        }

        if (currentList.isEmpty) {
          await _codingBox.delete(localKey);
          readScope.check();
        } else {
          readScope.check();
          await _codingBox.put(localKey, currentList);
          readScope.check();
        }

        readScope.check();
        await ServerClock.store((k, v) => prefs.setString(k, v), lastSyncKey, _lastServerTime);
        readScope.check();
        await _commitV2('hr-adjustments', companyCode, v2Candidate);
        print("✅ [adjustments] تم تحديث ${changes.length} تغيير");
      } catch (e) {
        print("❌ [adjustments] INCREMENTAL فشل: $e");
        rethrow;
      }
    });
  }

  // ============================================================
  // ============ 5. EMPLOYEE SETTINGS =========================
  // ============================================================
  //
  // إعدادات الموظف (مواعيد العمل + قواعد التأخير + يوم الراحة)
  //
  // ⚠️ مهم:
  // - الـ defaults بتجي من HRConstants.defaultDelayRules (3.0/1.0)
  // - Delta sync زي باقي الوحدات (كان ناقص في النسخة القديمة)
  // - WebSocket يبث hr_employee_settings لما تتغير

  // يبني مفتاح تخزين إعدادات الموظف
  String _employeeSettingsKey(String companyCode) =>
      '${companyCode}_hr_employee_settings';

  // يجلب إعدادات الموظف
  Future<HREmployeeSettingsModel> getEmployeeSettings({
    required String companyCode,
    required String employeeCode,
  }) async {
    return CachePartitions.run(() async {
      final readScope = await ReadAuthorizationSnapshot.capture();
      final localKey = _employeeSettingsKey(companyCode);

      // ---------- 1) Hive ----------
      if (_codingBox.containsKey(localKey)) {
        final raw = _codingBox.get(localKey);
        if (raw is List) {
          for (final item in raw) {
            if (item is! Map) continue;
            final map = Map<String, dynamic>.from(item);
            if (map['employee_code']?.toString() == employeeCode) {
              return HREmployeeSettingsModel.fromMap(map);
            }
          }
        }
      }

      // صف الإعدادات غير موجود في صندوق اتعمل له full sync (المستخدم عنده مزامنة
      // الإعدادات): السيرفر أصلًا بيرجع القيم الافتراضية، والسوكت بيضيف أي صف
      // جديد. فمفيش طلب شبكة من الصفحة، بنرجّع الافتراضي من الكاش.
      // مستخدم بدون مزامنة الإعدادات (مثلاً تقرير الرواتب فقط) صندوقه مش كامل،
      // فيفضل الفولباك اللي بيخزّن الصف مرة واحدة.
      if (_codingBox.containsKey(localKey) &&
          SyncReadAccess.allows('employee_settings')) {
        return HREmployeeSettingsModel(
          companyCode: companyCode,
          employeeCode: employeeCode,
        );
      }

      // ---------- 2) Server fallback (قبل أول مزامنة فقط) ----------
      try {
        readScope.check();
        final response = await AuthHttp.get(
          Uri.parse(
            "$baseUrl/hr/employee-settings/$companyCode/$employeeCode",
          ),
        );
        readScope.check();

        if (_ok(response.statusCode)) {
          final data = jsonDecode(response.body);
          final model = HREmployeeSettingsModel.fromMap(
            Map<String, dynamic>.from(data),
          );
          await _saveToSettingsHive(localKey, model);
          readScope.check();
          return model;
        }
      } catch (e) {
        print("❌ [employee-settings get] $e");
      }

      return HREmployeeSettingsModel(
        companyCode: companyCode,
        employeeCode: employeeCode,
      );
    });
  }

  // يحفظ إعدادات الموظف (متفائل: فوري محليًا + رفع في الخلفية)
  /// إعدادات الموظف صف واحد لكل موظف (المفتاح employee_code)، فالكتابة المحلية
  /// استبدال مباشر والرفع في الخلفية. الرقم الرسمي (id) يأتي من الخادم.
  Future<Map<String, dynamic>> saveEmployeeSettings({
    required HREmployeeSettingsModel model,
  }) async {
    await requireOfflineWritePermission();
    return CachePartitions.run(() async {
      final localKey = _employeeSettingsKey(model.companyCode);
      final int rowId = model.id ?? -DateTime.now().millisecondsSinceEpoch;
      final row = <String, dynamic>{
        ...model.toMap(),
        'id': rowId,
        'sync_status': 'pending',
        if (rowId < 0) 'local_id': true,
      };

      List<Map<String, dynamic>> current = [];
      if (_codingBox.containsKey(localKey)) {
        final raw = _codingBox.get(localKey);
        if (raw is List) {
          current = raw
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        }
      }
      current.removeWhere(
        (e) => e['employee_code']?.toString() == model.employeeCode,
      );
      current.add(row);
      await _codingBox.put(localKey, current);

      await OfflineWriteQueue.instance.enqueueSave(
        _settingsAdapter,
        key: 's${model.companyCode}_${model.employeeCode}',
        companyCode: model.companyCode,
        data: row,
      );
      unawaited(OfflineWriteQueue.instance
          .syncPending(_settingsAdapter, model.companyCode));
      return {'success': true, 'id': rowId, 'action': 'pending'};
    });
  }

  // يثبّت رقم الخادم على صف الإعدادات المحلي
  Future<void> _applySettingsAck(
      String company, String employeeCode, Map result) async {
    return CachePartitions.run(() async {
      final localKey = _employeeSettingsKey(company);
      final raw = _codingBox.get(localKey);
      if (raw is! List) return;
      final serverId = (result['id'] as num?)?.toInt();
      final updated = <Map<String, dynamic>>[];
      for (final item in raw) {
        if (item is! Map) continue;
        final map = Map<String, dynamic>.from(item);
        if (map['employee_code']?.toString() == employeeCode) {
          if (serverId != null) map['id'] = serverId;
          map['sync_status'] = 'synced';
          map.remove('local_id');
        }
        updated.add(map);
      }
      await _codingBox.put(localKey, updated);
    });
  }

  // يعيد دمج إعدادات معلقة بعد مزامنة كاملة (استبدال للقائمة)
  Future<void> _restorePendingSettings(String company) async {
    return CachePartitions.run(() async {
      if (!CachePartitions.isBoxOpen(employeeSettingsPendingBox)) return;
      final box = CachePartitions.box(employeeSettingsPendingBox);
      final localKey = _employeeSettingsKey(company);
      final raw = _codingBox.get(localKey);
      final rows = raw is List
          ? raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
          : <Map<String, dynamic>>[];
      var changed = false;
      for (final key in box.keys.toList()) {
        final op = box.get(key);
        if (op is! Map ||
            op['action'] != 'save' ||
            op['discarded'] == true ||
            op['company_code']?.toString() != company) continue;
        final data = op['data'];
        if (data is! Map) continue;
        final map = Map<String, dynamic>.from(data);
        final employee = map['employee_code']?.toString() ?? '';
        if (employee.isEmpty) continue;
        final index = rows.indexWhere(
            (e) => e['employee_code']?.toString() == employee);
        if (index >= 0) {
          rows[index] = map;
        } else {
          rows.add(map);
        }
        changed = true;
      }
      if (changed) await _codingBox.put(localKey, rows);
    });
  }

  // يدفع معلقات إعدادات الموظفين
  Future<void> syncPendingEmployeeSettings(String companyCode) =>
      OfflineWriteQueue.instance.syncPending(_settingsAdapter, companyCode);

  // عدد إعدادات الموظفين المعلقة
  int pendingEmployeeSettingsCount(String companyCode) =>
      OfflineWriteQueue.instance.pendingCount(_settingsAdapter, companyCode);

  // الإعدادات المرفوضة (شاشة الرفض)
  List<Map<String, dynamic>> rejectedEmployeeSettings(String companyCode) =>
      OfflineWriteQueue.instance.rejectedOps(_settingsAdapter, companyCode);

  // يسقط إعدادات مرفوضة بقرار المستخدم
  /// يعيد محاولة عملية مرفوضة كما هي (بدون تعديل)
  Future<void> retryRejectedEmployeeSettings(String key) =>
      OfflineWriteQueue.instance.retryRejected(_settingsAdapter, key);

  Future<void> discardRejectedEmployeeSettings(
      String companyCode, String key) async {
    final box = CachePartitions.isBoxOpen(employeeSettingsPendingBox)
        ? CachePartitions.box(employeeSettingsPendingBox)
        : null;
    final raw = box?.get(key);
    final data = raw is Map && raw['data'] is Map
        ? Map<String, dynamic>.from(raw['data'] as Map)
        : <String, dynamic>{};
    await OfflineWriteQueue.instance.discard(_settingsAdapter, key);
    final employee = data['employee_code']?.toString() ?? '';
    if (employee.isEmpty) return;
    await CachePartitions.run(() async {
      final localKey = _employeeSettingsKey(companyCode);
      final current = _codingBox.get(localKey);
      if (current is! List) return;
      final kept = current
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .where((e) => e['employee_code']?.toString() != employee)
          .toList();
      await _codingBox.put(localKey, kept);
    });
  }

  // يجلب كل إعدادات الموظفين (مزامنة كاملة)
  /// Full sync لإعدادات كل الموظفين
  ///
  /// ⚠️ ملاحظة:
  /// الباك مفيهوش endpoint لجلب "كل الإعدادات" مرة واحدة.
  /// فبنستخدم delta sync من الصفر:
  ///   GET /hr/employee-settings/changes?since=1970-01-01
  ///
  /// ده بيرجع كل السجلات اللي اتعدلت من 1970 (يعني كلهم).
  Future<void> fetchAllEmployeeSettings(String companyCode) async {
    return CachePartitions.run(() async {
      final readScope = await ReadAuthorizationSnapshot.capture();
      print("📥 [employee-settings] FULL SYNC — $companyCode");

      try {
        // since = 1970 → يجيب كل التغييرات (يعني كل السجلات)
        final url = Uri.parse(
          "$baseUrl/hr/employee-settings/changes/$companyCode",
        ).replace(
          queryParameters: {'since': '1970-01-01T00:00:00Z'},
        );

        readScope.check();
        final response = await AuthHttp.get(url);
        readScope.check();

        if (!_ok(response.statusCode)) {
          throw Exception(
            'فشل تحميل إعدادات الموظفين. HTTP ${response.statusCode}',
          );
        }

        final List<dynamic> data = jsonDecode(response.body);
        final list = <Map<String, dynamic>>[];

        for (final item in data) {
          if (item is! Map) continue;
          final map = Map<String, dynamic>.from(item);
          list.add(map);
        }

        readScope.check();
        await _codingBox.put(_employeeSettingsKey(companyCode), list);
        readScope.check();
        // الصفوف المعلقة ليست عند الخادم — أعد دمجها بعد الاستبدال
        await _restorePendingSettings(companyCode);

        print("✅ [employee-settings] FULL SYNC: ${list.length} سجل");
      } catch (e) {
        print("❌ [employee-settings] FULL SYNC فشل: $e");
        rethrow;
      }
    });
  }

  // يزامن تغييرات إعدادات الموظفين من الخادم
  /// Delta sync لإعدادات الموظفين
  ///
  /// ⚠️ جديد: كان ناقص في النسخة القديمة.
  /// دلوقتي لما HR Admin يعدل delay_rules على جهاز A،
  /// جهاز B بياخد التحديث تلقائيًا.
  Future<void> syncEmployeeSettingsChangesFromServer(
    String companyCode, [
    String? lastSync,
  ]) async {
    return CachePartitions.run(() async {
      final readScope = await ReadAuthorizationSnapshot.capture();
      final prefs = await CachePartitions.preferences();
      readScope.check();
      final lastSyncKey = 'last_sync_hr_employee_settings_$companyCode';
      final lastSyncValue = lastSync ?? prefs.getString(lastSyncKey);
      final v2Candidate = await _captureV2('hr-settings', companyCode);
      readScope.check();
      if (await _v2Head(
          'hr-settings', companyCode, prefs, lastSyncKey, v2Candidate)) {
        readScope.check();
        return;
      }

      // جهاز جديد → full sync
      if (lastSyncValue == null || lastSyncValue.isEmpty) {
        await fetchAllEmployeeSettings(companyCode);
        readScope.check();
        await _commitV2('hr-settings', companyCode, v2Candidate);
        await ServerClock.store((k, v) => prefs.setString(k, v), lastSyncKey, _lastServerTime);
        readScope.check();
        return;
      }

      print("📡 [employee-settings] INCREMENTAL منذ $lastSyncValue");

      try {
        final sinceDt = DateTime.parse(lastSyncValue).toUtc();
        final effectiveSince = sinceDt.toIso8601String();

        final url = Uri.parse(
          "$baseUrl/hr/employee-settings/changes/$companyCode",
        ).replace(
          queryParameters: {'since': effectiveSince},
        );

        readScope.check();
        final response = await AuthHttp.get(url);
        readScope.check();

        if (!_ok(response.statusCode)) {
          throw Exception(
            'فشل مزامنة الإعدادات. HTTP ${response.statusCode}',
          );
        }

        final List<dynamic> changes = jsonDecode(response.body);

        if (changes.isEmpty) {
          print("⏭️ [employee-settings] لا يوجد تغييرات");
          readScope.check();
          await ServerClock.store((k, v) => prefs.setString(k, v), lastSyncKey, _lastServerTime);
          readScope.check();
          await _commitV2('hr-settings', companyCode, v2Candidate);
          return;
        }

        final localKey = _employeeSettingsKey(companyCode);

        List<Map<String, dynamic>> currentList = [];
        if (_codingBox.containsKey(localKey)) {
          final raw = _codingBox.get(localKey);
          if (raw is List) {
            currentList = raw
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList();
          }
        }

        for (final item in changes) {
          if (item is! Map) continue;

          final map = Map<String, dynamic>.from(item);
          final empCode = map['employee_code']?.toString() ?? '';
          if (empCode.isEmpty) continue;

          // HREmployeeSettings مفيش is_deleted — كلها updates/inserts
          currentList.removeWhere(
            (e) => e['employee_code']?.toString() == empCode,
          );

          map.remove('action');
          currentList.add(map);
        }

        if (currentList.isEmpty) {
          await _codingBox.delete(localKey);
          readScope.check();
        } else {
          readScope.check();
          await _codingBox.put(localKey, currentList);
          readScope.check();
        }

        readScope.check();
        await ServerClock.store((k, v) => prefs.setString(k, v), lastSyncKey, _lastServerTime);
        readScope.check();
        await _commitV2('hr-settings', companyCode, v2Candidate);
        print("✅ [employee-settings] تم تحديث ${changes.length} تغيير");
      } catch (e) {
        print("❌ [employee-settings] INCREMENTAL فشل: $e");
        rethrow;
      }
    });
  }

  // يحفظ إعدادات موظف في التخزين المحلي
  /// Helper: حفظ إعدادات موظف في Hive (يستبدل السجل بنفس employee_code)
  Future<void> _saveToSettingsHive(
    String localKey,
    HREmployeeSettingsModel model,
  ) async {
    return CachePartitions.run(() async {
      List<Map<String, dynamic>> currentList = [];

      if (_codingBox.containsKey(localKey)) {
        final raw = _codingBox.get(localKey);
        if (raw is List) {
          currentList = raw
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        }
      }

      currentList.removeWhere(
        (e) => e['employee_code']?.toString() == model.employeeCode,
      );

      currentList.add(model.toMap());

      await _codingBox.put(localKey, currentList);
    });
  }

  // ============================================================
  // ============ 6. SYNC ALL — 4 submodules parallel ===========
  // ============================================================
  //
  // ⚡ 4 submodules parallel (بدل 8s sequential → 2-3s)
  //
  // كل submodule:
  //   - بيمسك أخطاءه بنفسه (try/catch)
  //   - بيكتب مفاتيح مختلفة في Hive → مفيش race

  // يزامن كل بيانات الموارد البشرية للشركة
  Future<Map<String, dynamic>> syncAll(String companyCode) async {
    return CachePartitions.run(() async {
      final readScope = await ReadAuthorizationSnapshot.capture();
      final results = <String, dynamic>{};

      final prefs = await CachePartitions.preferences();
      readScope.check();
      final syncStartedAt = DateTime.now().toUtc().toIso8601String();

      Future<void> syncAttendance() async {
        return CachePartitions.run(() async {
          if (!SyncReadAccess.allows('attendance')) {
            results['attendance'] = 'skipped';
            return;
          }
          try {
            final key = 'last_sync_hr_attendance_$companyCode';
            final lastSync = prefs.getString(key);

            if (lastSync == null) {
              final v2c = await _captureV2('hr-attendance', companyCode);
              readScope.check();
              await fetchAllAttendance(companyCode);
              readScope.check();
              await _commitV2('hr-attendance', companyCode, v2c);
              await prefs.setString(key, syncStartedAt);
              readScope.check();
            } else {
              await syncChangesFromServer(companyCode, lastSync);
              readScope.check();
            }
            results['attendance'] = 'ok';
            print('  ✅ [HR] attendance');
          } catch (e) {
            results['attendance'] = 'error: $e';
            print('  ❌ [HR] attendance: $e');
          }
        });
      }

      Future<void> syncVacations() async {
        return CachePartitions.run(() async {
          if (!SyncReadAccess.allows('vacations')) {
            results['vacations'] = 'skipped';
            return;
          }
          try {
            final key = 'last_sync_hr_vacations_$companyCode';
            final lastSync = prefs.getString(key);

            if (lastSync == null) {
              final v2c = await _captureV2('hr-vacations', companyCode);
              readScope.check();
              await fetchAllVacations(companyCode);
              readScope.check();
              await _commitV2('hr-vacations', companyCode, v2c);
              await prefs.setString(key, syncStartedAt);
              readScope.check();
            } else {
              await syncVacationsChangesFromServer(companyCode, lastSync);
              readScope.check();
            }
            results['vacations'] = 'ok';
            print('  ✅ [HR] vacations');
          } catch (e) {
            results['vacations'] = 'error: $e';
            print('  ❌ [HR] vacations: $e');
          }
        });
      }

      Future<void> syncAdjustments() async {
        return CachePartitions.run(() async {
          if (!SyncReadAccess.allows('adjustments')) {
            results['adjustments'] = 'skipped';
            return;
          }
          try {
            final key = 'last_sync_hr_adjustments_$companyCode';
            final lastSync = prefs.getString(key);

            if (lastSync == null) {
              final v2c = await _captureV2('hr-adjustments', companyCode);
              readScope.check();
              await fetchAllAdjustments(companyCode);
              readScope.check();
              await _commitV2('hr-adjustments', companyCode, v2c);
              await prefs.setString(key, syncStartedAt);
              readScope.check();
            } else {
              await syncAdjustmentsChangesFromServer(companyCode, lastSync);
              readScope.check();
            }
            results['adjustments'] = 'ok';
            print('  ✅ [HR] adjustments');
          } catch (e) {
            results['adjustments'] = 'error: $e';
            print('  ❌ [HR] adjustments: $e');
          }
        });
      }

      Future<void> syncSettings() async {
        return CachePartitions.run(() async {
          if (!SyncReadAccess.allows('employee_settings')) {
            results['employee_settings'] = 'skipped';
            return;
          }
          try {
            final key = 'last_sync_hr_employee_settings_$companyCode';
            final lastSync = prefs.getString(key);

            if (lastSync == null) {
              final v2c = await _captureV2('hr-settings', companyCode);
              readScope.check();
              await fetchAllEmployeeSettings(companyCode);
              readScope.check();
              await _commitV2('hr-settings', companyCode, v2c);
              await prefs.setString(key, syncStartedAt);
              readScope.check();
            } else {
              await syncEmployeeSettingsChangesFromServer(
                  companyCode, lastSync);
              readScope.check();
            }
            results['employee_settings'] = 'ok';
            print('  ✅ [HR] settings');
          } catch (e) {
            results['employee_settings'] = 'error: $e';
            print('  ❌ [HR] settings: $e');
          }
        });
      }

      // ⚡ الأربعة في نفس الوقت
      await Future.wait([
        syncAttendance(),
        syncVacations(),
        syncAdjustments(),
        syncSettings(),
      ]);
      readScope.check();

      // شهور النافذة الناقصة: طلب واحد لكل شهر، مرة واحدة، مش لكل موظف.
      // بس للأنواع اللي مزامنتها نجحت، عشان ما نكررش محاولة نوع فشل.
      try {
        await ensureWindowCoverage(companyCode,
            attendance: results['attendance'] == 'ok',
            adjustments: results['adjustments'] == 'ok');
      } catch (_) {}
      readScope.check();

      return results;
    });
  }
}

// ============================================================
// نهاية ملف hr_service.dart
//
// الأقسام:
// 1. Setup + Helpers
// 2. Attendance (6 methods) + Pending Queue (9 methods)
// 3. Vacations (6 methods)
// 4. Adjustments (6 methods)
// 5. Employee Settings (4 methods)
// 6. syncAll (convenience للـ main.dart)
//
// الملف بيستخدم:
// - Hive: _codingBox (data) + _pendingBox (pending operations)
// - SharedPreferences: last_sync keys
// - AuthHttp: HTTP client مع Firebase token
// - HRConstants: delay rules defaults + date helpers
//
// ⚠️ قبل الاستخدام:
// - لازم CachePartitions.openBox('hr_pending_box') في main.dart
// - لازم CachePartitions.openBox('coding_box') في main.dart
// ============================================================


/// موائم قسم الإجازات لطابور الكتابة
class VacationQueueAdapter extends QueueSectionAdapter {
  final HRService _svc;
  VacationQueueAdapter(this._svc);

  @override
  String get section => 'vacations';

  @override
  Future<QueueUploadResult> upload(Map<String, dynamic> op) async {
    final rawData = op['data'];
    if (rawData is! Map) {
      return const QueueUploadResult.rejected('عملية بلا بيانات');
    }
    final data = Map<String, dynamic>.from(rawData);
    final company = op['company_code']?.toString() ?? '';
    final int id = (data['id'] as num?)?.toInt() ?? 0;
    if (company.isEmpty || id == 0) {
      return const QueueUploadResult.rejected('عملية إجازة غير صالحة');
    }

    try {
      if (op['action'] == 'delete') {
        final r = await AuthHttp.delete(Uri.parse(
                '${ApiConstants.baseUrl}/hr/vacations/delete/$company/$id'))
            .timeout(const Duration(seconds: 15));
        // 404 = السجل غير موجود أصلًا: تقارب، لا رفض
        if (r.statusCode == 200 || r.statusCode == 404) {
          return const QueueUploadResult.ok();
        }
        if (r.statusCode >= 500) {
          return QueueUploadResult.retry('خطأ خادم مؤقت (HTTP ${r.statusCode})');
        }
        return QueueUploadResult.rejected(_serverDetailHr(r.body));
      }

      final payload = Map<String, dynamic>.from(data)
        ..remove('sync_status')
        ..remove('local_id');
      if (id < 0) payload.remove('id');
      final ackScope = await ReadAuthorizationSnapshot.capture();
      final r = await AuthHttp.post(
        Uri.parse('${ApiConstants.baseUrl}/hr/vacations/save'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode(payload),
      ).timeout(const Duration(seconds: 15));
      if (r.statusCode == 200) {
        final decoded = jsonDecode(r.body);
        if (decoded is! Map) {
          return const QueueUploadResult.retry('لم تصل نتيجة حفظ صالحة');
        }
        if (!ackScope.isCurrent) {
          return const QueueUploadResult.retry('تغيّر النطاق أثناء الرفع؛ العملية باقية للمحاولة التالية');
        }
        await _svc._applyVacationAck(company, id, decoded);
        return const QueueUploadResult.ok();
      }
      if (r.statusCode >= 500) {
        return QueueUploadResult.retry('خطأ خادم مؤقت (HTTP ${r.statusCode})');
      }
      return QueueUploadResult.rejected(_serverDetailHr(r.body));
    } catch (e) {
      return QueueUploadResult.retry(friendlyConnectivityError(e));
    }
  }
}

/// موائم قسم التسويات (الخصم المباشر وغيره) لطابور الكتابة
class AdjustmentQueueAdapter extends QueueSectionAdapter {
  final HRService _svc;
  AdjustmentQueueAdapter(this._svc);

  @override
  String get section => 'adjustments';

  @override
  Future<QueueUploadResult> upload(Map<String, dynamic> op) async {
    final rawData = op['data'];
    if (rawData is! Map) {
      return const QueueUploadResult.rejected('عملية بلا بيانات');
    }
    final data = Map<String, dynamic>.from(rawData);
    final company = op['company_code']?.toString() ?? '';
    final int id = (data['id'] as num?)?.toInt() ?? 0;
    if (company.isEmpty || id == 0) {
      return const QueueUploadResult.rejected('عملية تسوية غير صالحة');
    }
    try {
      if (op['action'] == 'delete') {
        final r = await AuthHttp.delete(Uri.parse(
                '${ApiConstants.baseUrl}/hr/adjustments/delete/$company/$id'))
            .timeout(const Duration(seconds: 15));
        if (r.statusCode == 200 || r.statusCode == 404) {
          return const QueueUploadResult.ok();
        }
        if (r.statusCode >= 500) {
          return QueueUploadResult.retry('خطأ خادم مؤقت (HTTP ${r.statusCode})');
        }
        return QueueUploadResult.rejected(_serverDetailHr(r.body));
      }
      final payload = Map<String, dynamic>.from(data)
        ..remove('sync_status')
        ..remove('local_id');
      if (id < 0) payload.remove('id');
      final ackScope = await ReadAuthorizationSnapshot.capture();
      final r = await AuthHttp.post(
        Uri.parse('${ApiConstants.baseUrl}/hr/adjustments/save'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode(payload),
      ).timeout(const Duration(seconds: 15));
      if (r.statusCode == 200) {
        final decoded = jsonDecode(r.body);
        if (decoded is! Map) {
          return const QueueUploadResult.retry('لم تصل نتيجة حفظ صالحة');
        }
        if (!ackScope.isCurrent) {
          return const QueueUploadResult.retry('تغيّر النطاق أثناء الرفع؛ العملية باقية للمحاولة التالية');
        }
        await _svc._applyAdjustmentAck(company, id, decoded);
        return const QueueUploadResult.ok();
      }
      if (r.statusCode >= 500) {
        return QueueUploadResult.retry('خطأ خادم مؤقت (HTTP ${r.statusCode})');
      }
      return QueueUploadResult.rejected(_serverDetailHr(r.body));
    } catch (e) {
      return QueueUploadResult.retry(friendlyConnectivityError(e));
    }
  }
}

// يستخرج رسالة الخادم العربية من جسم الرد
String _serverDetailHr(String body) {
  try {
    final j = jsonDecode(body);
    final d = j is Map ? j['detail'] : null;
    if (d is String && d.trim().isNotEmpty) return d.trim();
    if (d is List && d.isNotEmpty) return d.first.toString();
  } catch (_) {}
  return 'رفض الخادم العملية';
}


/// موائم قسم إعدادات الموظفين لطابور الكتابة
class EmployeeSettingsQueueAdapter extends QueueSectionAdapter {
  final HRService _svc;
  EmployeeSettingsQueueAdapter(this._svc);

  @override
  String get section => 'employee_settings';

  @override
  Future<QueueUploadResult> upload(Map<String, dynamic> op) async {
    final rawData = op['data'];
    if (rawData is! Map) {
      return const QueueUploadResult.rejected('عملية بلا بيانات');
    }
    final data = Map<String, dynamic>.from(rawData);
    final company = op['company_code']?.toString() ?? '';
    final employee = data['employee_code']?.toString() ?? '';
    if (company.isEmpty || employee.isEmpty) {
      return const QueueUploadResult.rejected('إعدادات موظف غير صالحة');
    }
    if (op['action'] == 'delete') {
      return const QueueUploadResult.rejected('إعدادات الموظف لا تُحذف من هنا');
    }

    final payload = Map<String, dynamic>.from(data)
      ..remove('sync_status')
      ..remove('local_id');
    final id = (payload['id'] as num?)?.toInt() ?? 0;
    if (id < 0) payload.remove('id');

    try {
      final ackScope = await ReadAuthorizationSnapshot.capture();
      final r = await AuthHttp.post(
        Uri.parse('${ApiConstants.baseUrl}/hr/employee-settings/save'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode(payload),
      ).timeout(const Duration(seconds: 15));
      if (r.statusCode == 200) {
        final decoded = jsonDecode(r.body);
        if (decoded is! Map) {
          return const QueueUploadResult.retry('لم تصل نتيجة حفظ صالحة');
        }
        if (!ackScope.isCurrent) {
          return const QueueUploadResult.retry('تغيّر النطاق أثناء الرفع؛ العملية باقية للمحاولة التالية');
        }
        await _svc._applySettingsAck(company, employee, decoded);
        return const QueueUploadResult.ok();
      }
      if (r.statusCode >= 500) {
        return QueueUploadResult.retry('خطأ خادم مؤقت (HTTP ${r.statusCode})');
      }
      return QueueUploadResult.rejected(_serverDetailHr(r.body));
    } catch (e) {
      return QueueUploadResult.retry(friendlyConnectivityError(e));
    }
  }
}
