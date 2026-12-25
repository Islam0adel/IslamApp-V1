// frontend/lib/services/page_defaults_service.dart

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// أطوال أجزاء الكود الداخلي.
///
/// كود الصنف في التكويد = البادئة + أرقام الصنف.
/// الملصق الكامل = كود الصنف + أرقام الوزن + الأرقام المحجوزة.
class CodeDefaults {
  /// بادئة الشركة، وهي أول أرقام الملصق التي تدل على أنه كود داخلي.
  final String prefix;

  /// عدد أرقام الصنف بعد البادئة.
  final int itemDigits;

  /// عدد أرقام الوزن بعد كود الصنف.
  final int weightDigits;

  /// أرقام محجوزة في آخر الملصق لا تُقرأ.
  final int reservedDigits;

  /// عدد الخانات العشرية للوزن، والوحدة كيلوجرام.
  final int decimals;

  /// الوحدة الافتراضية للصنف الجديد: «قطعة» أو «كيلو»، وnull لو مش محددة.
  final String? unit;

  const CodeDefaults({
    this.prefix = '2001',
    this.itemDigits = 5,
    this.weightDigits = 5,
    this.reservedDigits = 1,
    this.decimals = 3,
    this.unit,
  });

  /// يرجّع الوحدة المسموح بها، أو null لو القيمة غايبة أو غير صالحة.
  static String? normalizeUnitValue(dynamic raw) {
    final value = (raw ?? '').toString().trim();
    // «وزن» قيمة قديمة محفوظة معناها كيلو
    if (value == 'كيلو' || value == 'وزن') return 'كيلو';
    if (value == 'قطعة') return 'قطعة';
    return null;
  }

  /// الوحدة الفعلية: «قطعة» لو مفيش قيمة صالحة.
  String get unitOrDefault => unit ?? 'قطعة';

  /// طول كود الصنف الذي يُكتب في التكويد.
  int get itemCodeLength => prefix.length + itemDigits;

  /// طول الملصق الكامل المقروء عند الإدخال.
  int get labelLength => itemCodeLength + weightDigits + reservedDigits;

  /// أقصى وزن يمكن تمثيله بالكيلوجرام.
  double get maxWeight => (pow10(weightDigits) - 1) / pow10(decimals);

  /// عشرة مرفوعة لأس.
  static int pow10(int power) {
    var value = 1;
    for (var i = 0; i < power; i++) {
      value *= 10;
    }
    return value;
  }

  /// يقرأ الإعدادات المحفوظة، ويرجع الافتراضي عند غياب أي جزء.
  factory CodeDefaults.fromMap(Map<String, dynamic>? map) {
    if (map == null) return const CodeDefaults();

    int readInt(String key, int fallback, int low, int high) {
      final raw = map[key];
      final parsed = raw is int ? raw : int.tryParse('${raw ?? ''}');
      final value = parsed ?? fallback;
      if (value < low) return low;
      if (value > high) return high;
      return value;
    }

    final rawPrefix = (map['prefix']?.toString() ?? '').trim();
    final prefix = RegExp(r'^\d+$').hasMatch(rawPrefix) ? rawPrefix : '2001';

    return CodeDefaults(
      prefix: prefix,
      // نفس حدود السيرفر (routes/settings.py) عشان مفيش قيمة
      // تتقبل في الشاشة ويترفضها الخادم
      itemDigits: readInt('itemDigits', 5, 1, 8),
      weightDigits: readInt('weightDigits', 5, 1, 8),
      reservedDigits: readInt('reservedDigits', 1, 1, 8),
      decimals: readInt('decimals', 3, 0, 6),
      unit: normalizeUnitValue(map['unit'] ?? map['default_unit']),
    );
  }

  /// يحوّل الإعدادات إلى خريطة للتخزين.
  Map<String, dynamic> toMap() => {
        'prefix': prefix,
        'itemDigits': itemDigits,
        'weightDigits': weightDigits,
        'reservedDigits': reservedDigits,
        'decimals': decimals,
        if (unit != null) 'unit': unit,
      };

  /// نموذج توضيحي لكود الصنف كما يُكتب في التكويد.
  String get sampleItemCode => '$prefix${'1'.padLeft(itemDigits, '0')}';

  /// نموذج توضيحي لملصق كامل، الوزن فيه 10 كيلوجرام.
  String get sampleLabel {
    final weight = (10 * pow10(decimals)).toString().padLeft(weightDigits, '0');
    final reserved = List.filled(reservedDigits, '0').join();
    return '$sampleItemCode$weight$reserved';
  }
}

/// خدمة افتراضيات صفحات الإدخال.
///
/// تحفظ الاختيارات الافتراضية لكل مستخدم على جهازه، بمفتاح منفصل لكل شركة،
/// حتى لا تحتاج قراءة الافتراضي أي طلب من السيرفر.
class PageDefaultsService {
  PageDefaultsService._();

  static final PageDefaultsService _instance = PageDefaultsService._();

  factory PageDefaultsService() => _instance;

  /// آخر ما تم تحميله، لتكون القراءة فورية بعد أول تحميل.
  final Map<String, Map<String, dynamic>> _memory = {};

  /// مفتاح التخزين: الشركة ثم المستخدم.
  String _storageKey(String companyCode, String userKey) =>
      'page_defaults_${companyCode}_$userKey';

  /// يحمّل افتراضيات المستخدم لهذه الشركة.
  Future<Map<String, dynamic>> load({
    required String companyCode,
    required String userKey,
  }) async {
    final cached = _memory[companyCode];
    if (cached != null) return cached;

    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_storageKey(companyCode, userKey));
    var data = <String, dynamic>{};
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) data = Map<String, dynamic>.from(decoded);
      } catch (_) {
        data = <String, dynamic>{};
      }
    }
    _memory[companyCode] = data;
    return data;
  }

  /// يحفظ كل الافتراضيات مرة واحدة.
  Future<void> save({
    required String companyCode,
    required String userKey,
    required Map<String, dynamic> data,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_storageKey(companyCode, userKey), jsonEncode(data));
    _memory[companyCode] = Map<String, dynamic>.from(data);
  }

  /// يمسح افتراضيات المستخدم لهذه الشركة.
  Future<void> clear({
    required String companyCode,
    required String userKey,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_storageKey(companyCode, userKey));
    _memory[companyCode] = <String, dynamic>{};
  }

  /// للاختبار: يصفّر الذاكرة المؤقتة فقط (بدون لمس المحفوظ).
  void clearMemoryForTest() => _memory.clear();

  /// مفتاح المستخدم الحالي (نفس اللي التحميل بيستخدمه).
  Future<String> userKey() async {
    final prefs = await SharedPreferences.getInstance();
    final email = prefs.getString('user_email') ?? '';
    final name = prefs.getString('user_name') ?? '';
    return email.isNotEmpty ? email : (name.isNotEmpty ? name : 'default');
  }

  /// يضمن تحميل افتراضيات المستخدم الحالي لهذه الشركة.
  ///
  /// تقرأ الصفحات الافتراضي قبل بناء قوائمها، فتحتاج هذه الدالة لتكون
  /// القيمة جاهزة في الذاكرة.
  Future<void> ensureLoaded(String companyCode) async {
    if (_memory.containsKey(companyCode)) return;
    final prefs = await SharedPreferences.getInstance();
    final email = prefs.getString('user_email') ?? '';
    final name = prefs.getString('user_name') ?? '';
    final userKey =
        email.isNotEmpty ? email : (name.isNotEmpty ? name : 'default');
    await load(companyCode: companyCode, userKey: userKey);
  }

  /// يعيد القيمة الافتراضية فقط إذا كانت موجودة فعلاً في الخيارات المتاحة.
  ///
  /// الحفظ يقع على الجهاز، فقد يُحذف المخزن أو تُسحب الصلاحية بعد الحفظ،
  /// وفي هذه الحالة نرجع لسلوك الصفحة القديم بدل قيمة غير صالحة.
  String? pick(
    String companyCode,
    String pageKey,
    String fieldKey,
    Iterable<dynamic> options,
    String valueKey,
  ) {
    final saved = valueOf(companyCode, pageKey, fieldKey);
    if (saved == null) return null;
    for (final option in options) {
      if (option is Map && '${option[valueKey]}' == saved) return saved;
    }
    return null;
  }

  /// يعيد قيمة افتراضية واحدة، أو null إذا لم تُحفظ.
  String? valueOf(String companyCode, String pageKey, String fieldKey) {
    final page = _memory[companyCode]?[pageKey];
    if (page is! Map) return null;
    final value = page[fieldKey]?.toString();
    if (value == null || value.isEmpty) return null;
    return value;
  }

  /// إعدادات الكود الافتراضي المحفوظة لهذه الشركة.
  CodeDefaults codeDefaults(String companyCode) {
    final raw = _memory[companyCode]?['code'];
    return CodeDefaults.fromMap(
      raw is Map ? Map<String, dynamic>.from(raw) : null,
    );
  }
}
