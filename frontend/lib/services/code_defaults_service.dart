// frontend/lib/services/code_defaults_service.dart
import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

import '../core/constants.dart';
import 'auth_http.dart';
import 'cache_partitions.dart';
import 'page_defaults_service.dart';

/// إعدادات الكود الافتراضي للشركة: المصدر السحابي (كل الأجهزة) مع كاش محلي.
/// القراءة من الكاش أولًا، وتحديث في الخلفية مرة واحدة، والبث يحدّث الكاش.
class CodeDefaultsService extends ChangeNotifier {
  CodeDefaultsService._();
  static final CodeDefaultsService instance = CodeDefaultsService._();

  static const String _boxName = 'companies_box';
  static String _key(String company) => 'code_defaults_$company';

  final Map<String, CodeDefaults> _memory = <String, CodeDefaults>{};
  final Set<String> _refreshing = <String>{};
  // شركات/جلسات اتحمّلت من السيرفر (طلب واحد لكل جلسة)
  final Set<String> _loaded = <String>{};

  // يعيد القيمة المخزّنة محليًا (أو الافتراضي لو مفيش)
  CodeDefaults value(String companyCode) {
    final cached = _memory[companyCode];
    if (cached != null) return cached;
    final raw = _readCache(companyCode);
    final parsed = raw == null ? null : CodeDefaults.fromMap(raw);
    final result = parsed ?? _localFallback(companyCode);
    _memory[companyCode] = result;
    return result;
  }

  // يقرأ من الصندوق المحلي
  Map<String, dynamic>? _readCache(String companyCode) {
    if (!CachePartitions.enabled) return null;
    try {
      final raw = CachePartitions.box(_boxName).get(_key(companyCode));
      if (raw is Map) return Map<String, dynamic>.from(raw);
    } catch (_) {}
    return null;
  }

  // القيمة المحلية القديمة (للرجوع مرة واحدة لو السيرفر مالوش صف)
  CodeDefaults _localFallback(String companyCode) {
    try {
      return PageDefaultsService().codeDefaults(companyCode);
    } catch (_) {
      return const CodeDefaults();
    }
  }

  // يحوّل حمولة السيرفر (snake_case) لشكل fromMap (camelCase)
  static Map<String, dynamic> _normalize(Map<String, dynamic> raw) {
    final map = Map<String, dynamic>.from(raw);
    void move(String snake, String camel) {
      if (map.containsKey(snake)) map[camel] = map.remove(snake);
    }
    move('item_digits', 'itemDigits');
    move('weight_digits', 'weightDigits');
    move('reserved_digits', 'reservedDigits');
    move('default_unit', 'unit');
    return map;
  }

  // حقول القيم اللي بتيجي في الحمولة (حمولة مقلمة من غيرها مالهاش قيمة)
  static const List<String> _valueFields = [
    'prefix',
    'itemDigits',
    'weightDigits',
    'reservedDigits',
    'decimals',
    'unit',
  ];

  // يكتب في الكاش والذاكرة ويبلّغ الصفحات.
  // الباك بيبعت للي مش معاه مفتاح «إظهار الكود الافتراضى» حمولة مقلمة
  // (company_code بس)، فأي حمولة ناقصة بتتدمج مع المحفوظ بدل ما تمسحه،
  // وحمولة من غير أي حقل قيمة ما بتكتبش صف جديد خالص.
  void _store(String companyCode, Map<String, dynamic> raw) {
    final incoming = _normalize(raw);
    if (!_valueFields.any(incoming.containsKey)) return;
    final base = _readCache(companyCode) ?? _memory[companyCode]?.toMap();
    final merged = <String, dynamic>{
      if (base != null) ...base,
      ...incoming,
    }..remove('exists');
    _memory[companyCode] = CodeDefaults.fromMap(merged);
    if (CachePartitions.enabled) {
      try {
        CachePartitions.box(_boxName).put(_key(companyCode), merged);
      } catch (_) {}
    }
    notifyListeners();
  }

  /// الوحدة الافتراضية للأصناف الجديدة بالترتيب:
  /// إعداد الشركة من الكاش ← افتراضي الصفحة المحلي ← «قطعة».
  String defaultUnit(String companyCode) {
    final companyUnit = value(companyCode).unit;
    if (companyUnit != null) return companyUnit;
    try {
      final localUnit = PageDefaultsService().codeDefaults(companyCode).unit;
      if (localUnit != null) return localUnit;
    } catch (_) {}
    return 'قطعة';
  }

  // رسالة السوكت: أي جهاز يعدّل، الباقي ياخد نفس القيمة
  void applyBroadcast(Map<String, dynamic> data) {
    final company = data['company_code']?.toString() ?? '';
    if (company.isEmpty) return;
    _store(company, Map<String, dynamic>.from(data));
  }

  // تحميل القيمة من السيرفر مرة واحدة في مسار المزامنة القياسي
  /// ما بيتناداش من أي صفحة: الصفحات بتقرأ الكاش بس.
  Future<void> loadFromServer(String companyCode) async {
    if (!CachePartitions.enabled) return;
    final guard = '$companyCode@${CachePartitions.generation}';
    if (_loaded.contains(guard) || _refreshing.contains(companyCode)) return;
    _refreshing.add(companyCode);
    try {
      final user = FirebaseAuth.instance.currentUser;
      if (user == null) return;
      final token = await user.getIdToken();
      final response = await AuthHttp.get(
        Uri.parse('${ApiConstants.baseUrl}/settings/code-defaults/$companyCode'),
        headers: {
          if (token != null) 'Authorization': 'Bearer $token',
        },
      ).timeout(const Duration(seconds: 6));
      if (response.statusCode != 200) return;
      final body = jsonDecode(response.body);
      if (body is! Map) return;
      final data = Map<String, dynamic>.from(body);
      if (data['exists'] == false) {
        // الشركة مالهاش صف: القيمة المحلية هي المعروضة، والصف بيتعمل عند الحفظ
        _loaded.add(guard);
        return;
      }
      _store(companyCode, data);
      _loaded.add(guard);
    } catch (_) {
      // فشل الشبكة: الكاش هو المصدر
    } finally {
      _refreshing.remove(companyCode);
    }
  }

  // حفظ على السيرفر ثم تحديث الكاش.
  // يرجّع null لو نجح، أو نص الخطأ (رسالة السيرفر لو موجودة).
  Future<String?> save(String companyCode, CodeDefaults code) async {
    try {
      final user = FirebaseAuth.instance.currentUser;
      final token = await user?.getIdToken();
      final response = await AuthHttp.put(
        Uri.parse('${ApiConstants.baseUrl}/settings/code-defaults/$companyCode'),
        headers: {
          'Content-Type': 'application/json',
          if (token != null) 'Authorization': 'Bearer $token',
        },
        body: jsonEncode({
          'prefix': code.prefix,
          'item_digits': code.itemDigits,
          'weight_digits': code.weightDigits,
          'reserved_digits': code.reservedDigits,
          'decimals': code.decimals,
          'default_unit': code.unitOrDefault,
        }),
      ).timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) {
        // سبب الرفض من السيرفر (400 مدى غير مسموح، 403 بدون صلاحية…)
        try {
          final body = jsonDecode(response.body);
          if (body is Map && body['detail'] != null) {
            final detail = body['detail'];
            final text = detail is List
                ? detail
                    .map((item) =>
                        item is Map ? '${item['msg'] ?? item}' : '$item')
                    .join('، ')
                : '$detail';
            if (text.trim().isNotEmpty) return text.trim();
          }
        } catch (_) {}
        return 'رفض السيرفر الحفظ (${response.statusCode})';
      }
      final body = jsonDecode(response.body);
      if (body is Map) _store(companyCode, Map<String, dynamic>.from(body));
      return null;
    } catch (_) {
      return 'تعذر الوصول للسيرفر — جرّب تاني';
    }
  }

  // للاختبار: تصفير الذاكرة
  @visibleForTesting
  void clearMemoryForTest() {
    _memory.clear();
    _loaded.clear();
  }
}
