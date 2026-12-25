// frontend/lib/services/price_types_service.dart
import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

import '../core/constants.dart';
import 'auth_http.dart';
import 'cache_partitions.dart';
import 'permissions_service.dart';
import 'price_types_local_ops.dart';

/// نوع تسعير واحد من تكويد التسعير.
class PriceTypeInfo {
  final int id;
  final String key;
  final String name;
  final int sortOrder;
  final bool isActive;
  final bool isLocked;

  const PriceTypeInfo({
    required this.id,
    required this.key,
    required this.name,
    this.sortOrder = 0,
    this.isActive = true,
    this.isLocked = false,
  });

  Map<String, dynamic> toMap() => {
        'id': id,
        'key': key,
        'name': name,
        'sort_order': sortOrder,
        'is_active': isActive,
        'is_locked': isLocked,
      };

  static PriceTypeInfo fromMap(Map<String, dynamic> map) => PriceTypeInfo(
        id: (map['id'] as num?)?.toInt() ?? 0,
        key: map['key']?.toString() ?? '',
        name: map['name']?.toString() ?? '',
        sortOrder: (map['sort_order'] as num?)?.toInt() ?? 0,
        isActive: map['is_active'] != false,
        isLocked: map['is_locked'] == true,
      );
}

/// الأنواع الافتراضية لو الشركة لسه ما اترحّلتش (نفس أسماء النظام الحالي).
const List<PriceTypeInfo> kDefaultPriceTypes = [
  PriceTypeInfo(
      id: 0, key: 'selling_price', name: 'سعر البيع', sortOrder: 0, isLocked: true),
  PriceTypeInfo(
      id: 0, key: 'wholesale_price', name: 'سعر الجملة', sortOrder: 1, isLocked: true),
  PriceTypeInfo(
      id: 0, key: 'half_wholesale_price', name: 'نص الجملة', sortOrder: 2),
  PriceTypeInfo(id: 0, key: 'offer_price', name: 'عرض خاص', sortOrder: 3),
];

/// الصفحات اللي ليها سعر معروض افتراضي، والافتراضي بتاع كل واحدة.
/// الافتراضي = نفس اللي كل صفحة كانت بتوريه قبل التغيير بالحرف،
/// عشان مفيش صفحة تخسر عمود كانت بتوريه. إسلام يقدر يقلّل من الإعداد.
const List<String> _allFourPrices = [
  'selling_price',
  'wholesale_price',
  'half_wholesale_price',
  'offer_price',
];

const Map<String, List<String>> kDefaultPriceDisplay = {
  // المبيعات والمرتجعات: كانت بتوري كل سعر مسموح برؤيته
  'sales': _allFourPrices,
  'returns': _allFourPrices,
  // المشتريات: سعر الجملة بس
  'purchases': ['wholesale_price'],
  // الجرد: سعر البيع والجملة
  'inventory': ['selling_price', 'wholesale_price'],
  // التكويد: الأربعة زي ما كانت
  'coding': _allFourPrices,
  // رصيد المخزون: بيع + جملة بمفتاحه
  'stock': ['selling_price', 'wholesale_price'],
  // التقارير: بيع + تكلفة
  'reports': ['selling_price', 'wholesale_price'],
};

/// أنواع التسعير للشركة + «السعر المعروض» لكل مستخدم.
///
/// الأنواع: الكاش المحلي (يُحدَّث من البث ومن تحميل واحد في مسار المزامنة).
/// «السعر المعروض»: بقى جزءًا من بروفايل صلاحيات المستخدم
/// (`price_display`) — نفس مصدر ومزامنة وكاش الصلاحيات، والقراءة من
/// `PermissionsService` مع سقوط على الافتراضي لو مش محدد.
/// مفيش أي صفحة بتعمل طلب سيرفر من هنا.
class PriceTypesService extends ChangeNotifier {
  PriceTypesService._();
  static final PriceTypesService instance = PriceTypesService._();

  static const String _boxName = 'companies_box';
  static String _key(String company) => 'price_types_$company';

  final Map<String, List<PriceTypeInfo>> _types = {};
  final Set<String> _loaded = <String>{};
  final Set<String> _refreshing = <String>{};

  // يقرأ من الذاكرة ثم الكاش، ويسقط على الافتراضي
  void _ensure(String companyCode) {
    if (_types.containsKey(companyCode)) return;
    final raw = _readCache(companyCode);
    if (raw == null) {
      _types[companyCode] = kDefaultPriceTypes;
      return;
    }
    _types[companyCode] = _parseTypes(raw['types']);
  }

  Map<String, dynamic>? _readCache(String companyCode) {
    if (!CachePartitions.enabled) return null;
    try {
      final raw = CachePartitions.box(_boxName).get(_key(companyCode));
      if (raw is Map) return Map<String, dynamic>.from(raw);
    } catch (_) {}
    return null;
  }

  List<PriceTypeInfo> _parseTypes(dynamic raw) {
    if (raw is! List) return kDefaultPriceTypes;
    final list = raw
        .whereType<Map>()
        .map((item) => PriceTypeInfo.fromMap(Map<String, dynamic>.from(item)))
        .where((type) => type.key.isNotEmpty)
        .toList();
    if (list.isEmpty) return kDefaultPriceTypes;
    list.sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
    return list;
  }

  /// كل الأنواع (الفعّالة) بترتيبها.
  List<PriceTypeInfo> types(String companyCode) {
    _ensure(companyCode);
    return (_types[companyCode] ?? kDefaultPriceTypes)
        .where((type) => type.isActive)
        .toList();
  }

  /// كل الأنواع شاملة الموقوفة (لصفحة الإعداد).
  List<PriceTypeInfo> allTypes(String companyCode) {
    _ensure(companyCode);
    return List<PriceTypeInfo>.from(_types[companyCode] ?? kDefaultPriceTypes);
  }

  /// اسم النوع من مفتاحه.
  String nameOf(String companyCode, String key) {
    for (final type in allTypes(companyCode)) {
      if (type.key == key) return type.name;
    }
    return key;
  }

  /// الأسعار المعروضة في صفحة معيّنة **للمستخدم الحالي**، بعد تقاطعها
  /// مع المسموح. المصدر `price_display` في بروفايل الصلاحيات، ولو مش
  /// محدد (أو شكله بايظ) نرجع للافتراضي — نفس اللي كل صفحة كانت بتوريه.
  List<String> displayKeys(String companyCode, String section) {
    final user = PermissionsService().priceDisplayFor(section);
    if (user != null) return user;
    return List<String>.from(
        kDefaultPriceDisplay[section] ?? const <String>[]);
  }

  // يخزّن الأنواع (من السيرفر أو البث) في الذاكرة والكاش
  void _store(String companyCode, Map<String, dynamic> raw) {
    final types = _parseTypes(raw['types']);
    _types[companyCode] = types;
    if (CachePartitions.enabled) {
      try {
        CachePartitions.box(_boxName).put(_key(companyCode), {
          'types': types.map((type) => type.toMap()).toList(),
        });
      } catch (_) {}
    }
    notifyListeners();
  }

  /// رسالة السوكت: أي جهاز يعدّل الأنواع، الباقي ياخد نفس القيمة.
  /// (السعر المعروض مش هنا — بيوصل مع بروفايل الصلاحيات.)
  void applyBroadcast(Map<String, dynamic> data) {
    final company = data['company_code']?.toString() ?? '';
    if (company.isEmpty) return;
    if (data['types'] is! List) return;
    _store(company, Map<String, dynamic>.from(data));
  }

  /// تحميل واحد في مسار المزامنة (ما بيتناداش من أي صفحة).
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
        Uri.parse(
            '${ApiConstants.baseUrl}/settings/price-types/$companyCode'),
        headers: {
          if (token != null) 'Authorization': 'Bearer $token',
        },
      ).timeout(const Duration(seconds: 6));
      if (response.statusCode != 200) return;
      final body = jsonDecode(response.body);
      if (body is! Map) return;
      _store(companyCode, Map<String, dynamic>.from(body));
      _loaded.add(guard);
    } catch (_) {
      // فشل الشبكة: الكاش هو المصدر
    } finally {
      _refreshing.remove(companyCode);
    }
  }

  // ============================================================
  // طابور التعديلات الأوفلاين (إضافة/تعديل/حذف/إعداد العرض)
  // ============================================================

  static String _pendingKey(String company) => 'price_types_pending_$company';
  static String _rejectedKey(String company) =>
      'price_types_rejected_$company';

  /// العمليات المعلّقة (لم تُرفع للسيرفر بعد).
  List<Map<String, dynamic>> pendingOps(String company) {
    if (!CachePartitions.enabled) return const [];
    final raw = CachePartitions.box(_boxName).get(_pendingKey(company));
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  /// عدد العمليات المعلّقة (لشاشة المزامنة).
  int pendingCount(String company) => pendingOps(company).length;

  /// العمليات المرفوضة من السيرفر (برسالتها).
  List<Map<String, dynamic>> rejectedOps(String company) {
    if (!CachePartitions.enabled) return const [];
    final raw = CachePartitions.box(_boxName).get(_rejectedKey(company));
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  Future<void> _savePending(
      String company, List<Map<String, dynamic>> ops) async {
    if (!CachePartitions.enabled) return;
    final box = CachePartitions.box(_boxName);
    if (ops.isEmpty) {
      await box.delete(_pendingKey(company));
    } else {
      await box.put(_pendingKey(company), ops);
    }
  }

  Future<void> _addRejected(String company, Map<String, dynamic> op,
      String error) async {
    if (!CachePartitions.enabled) return;
    final box = CachePartitions.box(_boxName);
    final list = rejectedOps(company)..add({...op, 'error': error});
    await box.put(_rejectedKey(company), list);
    notifyListeners();
  }

  Future<void> _queueOp(String company, Map<String, dynamic> op) async {
    await _savePending(company, [...pendingOps(company), op]);
    notifyListeners();
  }

  /// نوع مستخدم في أصناف؟ يرجّع عدد الأصناف، أو -1 لو الكتالوج مش محمّل
  /// محليًا (ساعتها مينفعش نحكم إنه غير مستخدم).
  int itemsUsingKey(String company, String key) {
    if (!CachePartitions.enabled) return -1;
    final box = CachePartitions.box('coding_box');
    final keys = box.keys
        .map((k) => k.toString())
        .where((k) => k.startsWith('${company}_'))
        .toList();
    if (keys.isEmpty) return -1; // الكتالوج مش محمّل: مش بنحكم
    var used = 0;
    for (final boxKey in keys) {
      final raw = box.get(boxKey);
      if (raw is! List) continue;
      for (final item in raw) {
        if (item is! Map) continue;
        if (item['is_deleted'] == true) continue;
        final prices = item['prices'];
        var has = item[key] != null;
        if (!has && prices is Map) {
          // prices متخزنة مقسّمة بالأقسام: {coding: {...}, sales: {...}}
          for (final sectionRow in prices.values) {
            if (sectionRow is Map && sectionRow[key] != null) {
              has = true;
              break;
            }
          }
        }
        if (has) used++;
      }
    }
    return used;
  }

  /// يرفع العمليات المعلّقة بالترتيب. يرجع عدد اللي اترفع.
  Future<int> flushPending(String company) async {
    final ops = pendingOps(company);
    if (ops.isEmpty) return 0;
    final remaining = <Map<String, dynamic>>[];
    var done = 0;
    for (final op in ops) {
      final kind = op['op']?.toString() ?? '';
      String? error;
      if (kind == 'add') {
        error = await _serverAdd(company, op['name']?.toString() ?? '');
      } else if (kind == 'update') {
        error = await _serverUpdate(
          company,
          (op['id'] as num?)?.toInt() ?? 0,
          name: op['name']?.toString(),
          isActive: op['is_active'] as bool?,
        );
      } else if (kind == 'delete') {
        error = await _serverDelete(
            company, (op['id'] as num?)?.toInt() ?? 0);
      } else {
        error = null;
      }
      if (error == null) {
        done++;
        continue;
      }
      if (error.startsWith('تعذر الوصول')) {
        remaining.add(op); // لسه أوفلاين: يفضل في الطابور
      } else {
        await _addRejected(company, op, error); // رفض حقيقي من السيرفر
      }
    }
    await _savePending(company, remaining);
    if (done > 0) await loadFromServer(company);
    return done;
  }

  /// حفظ إعداد السعر المعروض (يرجّع null لو نجح أو نص الخطأ).
  // ============================================================
  // الواجهة العامة: تحقق محلي → سيرفر، ولو مفيش نت → طابور محلي
  // ============================================================

  /// إضافة نوع (null = نجاح أو دخل الطابور، ونص = خطأ).
  Future<String?> addType(String companyCode, String name) async {
    final error = validateAddType(types(companyCode), name);
    if (error != null) return error;
    final serverError = await _serverAdd(companyCode, name);
    if (serverError == null) return null;
    if (!serverError.startsWith('تعذر الوصول')) return serverError;
    // أوفلاين: نطبّق محليًا فورًا وندخله الطابور (بمعرّفه المؤقت)
    final localTypes = applyAddType(types(companyCode), name);
    final localId = localTypes.last.id;
    _storeLocalTypes(companyCode, localTypes);
    await _queueOp(
        companyCode, {'op': 'add', 'name': name.trim(), 'local_id': localId});
    return null;
  }

  /// تعديل نوع.
  Future<String?> updateType(String companyCode, int id,
      {String? name, bool? isActive, int? sortOrder}) async {
    final current = types(companyCode).where((t) => t.id == id).toList();
    if (current.isEmpty) return 'نوع التسعير غير موجود';
    final error = validateUpdateType(current.first,
        name: name, isActive: isActive);
    if (error != null) return error;
    // نوع لسه ما اترفعش (معرّف سالب): التعديل بيتطبّق على العملية
    // المعلّقة نفسها — مش بنبعت id سالب للسيرفر.
    if (id < 0) {
      final ops = pendingOps(companyCode);
      final updated = <Map<String, dynamic>>[];
      for (final op in ops) {
        if (op['op'] == 'add' &&
            (op['local_id'] as num?)?.toInt() == id &&
            name != null) {
          updated.add({...op, 'name': name.trim()});
        } else {
          updated.add(op);
        }
      }
      if (isActive == false) {
        // إيقاف نوع لسه ما اترفعش = إلغاء الإضافة
        updated.removeWhere((op) =>
            op['op'] == 'add' && (op['local_id'] as num?)?.toInt() == id);
        _storeLocalTypes(companyCode, applyDeleteType(types(companyCode), id));
      } else {
        _storeLocalTypes(
          companyCode,
          applyUpdateType(types(companyCode), id, name: name),
        );
      }
      await _savePending(companyCode, updated);
      notifyListeners();
      return null;
    }
    final serverError = await _serverUpdate(companyCode, id,
        name: name, isActive: isActive, sortOrder: sortOrder);
    if (serverError == null) return null;
    if (!serverError.startsWith('تعذر الوصول')) return serverError;
    _storeLocalTypes(
      companyCode,
      applyUpdateType(types(companyCode), id,
          name: name, isActive: isActive, sortOrder: sortOrder),
    );
    await _queueOp(companyCode, {
      'op': 'update',
      'id': id,
      if (name != null) 'name': name.trim(),
      if (isActive != null) 'is_active': isActive,
    });
    return null;
  }

  /// حذف نوع.
  Future<String?> deleteType(String companyCode, int id) async {
    final current = types(companyCode).where((t) => t.id == id).toList();
    if (current.isEmpty) return 'نوع التسعير غير موجود';
    final type = current.first;
    // نوع لسه ما اترفعش: نحذف عملية الإضافة من الطابور (مفيش سيرفر)
    if (id < 0) {
      final ops = pendingOps(companyCode)
          .where((op) =>
              !(op['op'] == 'add' &&
                  (op['local_id'] as num?)?.toInt() == id))
          .toList();
      _storeLocalTypes(companyCode, applyDeleteType(types(companyCode), id));
      await _savePending(companyCode, ops);
      notifyListeners();
      return null;
    }
    final used = itemsUsingKey(companyCode, type.key);
    if (used < 0) {
      return 'محتاج اتصال بالإنترنت للتأكد إن النوع مش مستخدم في أصناف قبل الحذف';
    }
    final error = validateDeleteType(type, usedByItems: used);
    if (error != null) return error;
    final serverError = await _serverDelete(companyCode, id);
    if (serverError == null) return null;
    if (!serverError.startsWith('تعذر الوصول')) return serverError;
    _storeLocalTypes(companyCode, applyDeleteType(types(companyCode), id));
    await _queueOp(companyCode, {'op': 'delete', 'id': id, 'key': type.key});
    return null;
  }

  // يحفظ الأنواع محليًا (بدون سيرفر) ويحدّث الكاش
  void _storeLocalTypes(String companyCode, List<PriceTypeInfo> types) {
    _types[companyCode] = types;
    _persist(companyCode);
    notifyListeners();
  }

  void _persist(String companyCode) {
    if (!CachePartitions.enabled) return;
    try {
      CachePartitions.box(_boxName).put(_key(companyCode), {
        'types': (_types[companyCode] ?? kDefaultPriceTypes)
            .map((type) => type.toMap())
            .toList(),
      });
    } catch (_) {}
  }

  /// إضافة نوع تسعير (null = نجاح).
  Future<String?> _serverAdd(String companyCode, String name) async {
    return _write('POST', companyCode, {'name': name});
  }

  /// تعديل نوع (اسم/تفعيل/ترتيب).
  Future<String?> _serverUpdate(String companyCode, int id,
      {String? name, bool? isActive, int? sortOrder}) {
    return _write('PUT', companyCode, {
      if (name != null) 'name': name,
      if (isActive != null) 'is_active': isActive,
      if (sortOrder != null) 'sort_order': sortOrder,
    }, id: id);
  }

  /// حذف نوع (يرفض المقفول أو المستخدم في أصناف — الرسالة من السيرفر).
  Future<String?> _serverDelete(String companyCode, int id) async {
    try {
      final user = FirebaseAuth.instance.currentUser;
      final token = await user?.getIdToken();
      final response = await AuthHttp.delete(
        Uri.parse(
            '${ApiConstants.baseUrl}/settings/price-types/$companyCode/$id'),
        headers: {
          if (token != null) 'Authorization': 'Bearer $token',
        },
      ).timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) return _errorText(response);
      final body = jsonDecode(response.body);
      if (body is Map) _store(companyCode, Map<String, dynamic>.from(body));
      return null;
    } catch (_) {
      return 'تعذر الوصول للسيرفر — جرّب تاني';
    }
  }

  /// مسح كاش أنواع التسعير لشركة واحدة (تسجيل خروج / تغيير شركة / reset).
  Future<void> clearCompany(String companyCode) async {
    _types.remove(companyCode);
    _loaded.remove(companyCode);
    if (!CachePartitions.enabled) return;
    try {
      final box = CachePartitions.box(_boxName);
      await box.deleteAll([
        _key(companyCode),
        _pendingKey(companyCode),
        _rejectedKey(companyCode),
      ]);
    } catch (_) {
      // الكاش مش حرج: أسوأ حالة إعادة تحميل من السيرفر
    }
  }

  /// مسح كل الكاش (خروج كامل).
  Future<void> clearAll() async {
    _types.clear();
    _loaded.clear();
    if (!CachePartitions.enabled) return;
    try {
      final box = CachePartitions.box(_boxName);
      // كل مفاتيح التسعير (أنواع/معلّق/مرفوض) لأي شركة في الصندوق
      final stale = box.keys
          .map((k) => k.toString())
          .where((k) => k.startsWith('price_types_'))
          .toList();
      if (stale.isNotEmpty) await box.deleteAll(stale);
    } catch (_) {}
  }

  Future<String?> _write(String method, String companyCode,
      Map<String, dynamic> body,
      {int? id}) async {
    try {
      final user = FirebaseAuth.instance.currentUser;
      final token = await user?.getIdToken();
      final url = id == null
          ? '${ApiConstants.baseUrl}/settings/price-types/$companyCode'
          : '${ApiConstants.baseUrl}/settings/price-types/$companyCode/$id';
      final uri = Uri.parse(url);
      final headers = {
        'Content-Type': 'application/json',
        if (token != null) 'Authorization': 'Bearer $token',
      };
      final response = method == 'POST'
          ? await AuthHttp.post(uri, headers: headers, body: jsonEncode(body))
              .timeout(const Duration(seconds: 8))
          : await AuthHttp.put(uri, headers: headers, body: jsonEncode(body))
              .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) return _errorText(response);
      final decoded = jsonDecode(response.body);
      if (decoded is Map) {
        _store(companyCode, Map<String, dynamic>.from(decoded));
      }
      return null;
    } catch (_) {
      return 'تعذر الوصول للسيرفر — جرّب تاني';
    }
  }

  // نص الخطأ من السيرفر (detail) بدل رسالة عامة
  String _errorText(dynamic response) {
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

  /// للاختبار: تصفير الذاكرة
  @visibleForTesting
  void clearMemoryForTest() {
    _types.clear();
    _loaded.clear();
  }
}
