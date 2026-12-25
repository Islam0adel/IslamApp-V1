// frontend/lib/models/coding_model.dart

// نموذج بيانات الترميز (كود الصنف أو الحساب)
class CodingModel {
  final String code;
  final String name;
  final String? branchCode;

  // لـ types: وارد / صادر
  final String type;

  final String barcode;

  final double wholesalePrice;
  final double sellingPrice;

  // الأصناف فقط: وحدة القياس (قطعة/كيلو) وسعران إضافيان.
  // NULL = غير محدد، ويُعرض الحقل فارغًا لا صفرًا.
  final String unit;
  final double? halfWholesalePrice;
  final double? offerPrice;

  // أسعار أنواع التسعير الإضافية: {مفتاح النوع: القيمة}
  final Map<String, double>? prices;

  final double profitMargin;
  final double profitPercent;

  // سعر الشراء "غير محدد": سجّله كاتب بلا حق تكلفة،
  // ولا يُستخدم في الجرد/المشتريات حتى يحدده صاحب الحق.
  final bool costPending;

  // تأكيد صريح أن صفر التكلفة مقصود — يُرسل فقط عند
  // تأكيد المستخدم، والخادم يشترط حق سعر الشراء له.
  final bool confirmZeroCost;

  // حقول أسعار طلب المستخدم مسحها صراحةً (نص الجملة/العرض الخاص).
  // NULL في الحقل = "مش مرسل"، فالمسح محتاج إشارة صريحة زي دي.
  final List<String> clearPriceFields;

  // Soft Delete
  //
  // false = السجل نشط
  // true  = السجل محذوف من السيرفر
  final bool isDeleted;

  CodingModel({
    required this.code,
    required this.name,
    this.branchCode,
    this.type = "وارد",
    this.barcode = "",
    this.wholesalePrice = 0.0,
    this.sellingPrice = 0.0,
    this.unit = 'قطعة',
    this.halfWholesalePrice,
    this.offerPrice,
    this.prices,
    this.profitMargin = 0.0,
    this.profitPercent = 0.0,
    this.costPending = false,
    this.confirmZeroCost = false,
    this.clearPriceFields = const <String>[],
    this.isDeleted = false,
  });

  // ============================================================
  // From Map
  // ============================================================

  // ينشئ كائنًا من خريطة بيانات قادمة من الخادم أو التخزين المحلي
  factory CodingModel.fromMap(
    Map<String, dynamic> map,
  ) {
    // الحمولة المقسمة بالقسم: أسعار التكويد من خريطتها لو موجودة
    final prices = map['prices'];
    final codingPrices =
        (prices is Map && prices['coding'] is Map)
            ? Map<String, dynamic>.from(prices['coding'] as Map)
            : const <String, dynamic>{};
    dynamic price(String flat, String camel) =>
        codingPrices.containsKey(flat)
            ? codingPrices[flat]
            : (map[flat] ?? map[camel]);
    return CodingModel(
      code: map['code']?.toString() ?? '',
      name: map['name']?.toString() ?? '',
      branchCode: map['branch_code']?.toString(),
      type: map['type']?.toString() ?? 'وارد',
      barcode: map['barcode']?.toString() ?? '',
      wholesalePrice: _toDouble(
        price('wholesale_price', 'wholesalePrice'),
      ),
      sellingPrice: _toDouble(
        price('selling_price', 'sellingPrice'),
      ),
      unit: (map['unit']?.toString() == 'وزن')
          ? 'كيلو'
          : (map['unit']?.toString() ?? 'قطعة'),
      halfWholesalePrice: _toNullableDouble(
        price('half_wholesale_price', 'halfWholesalePrice'),
      ),
      offerPrice: _toNullableDouble(
        price('offer_price', 'offerPrice'),
      ),
      profitMargin: _toDouble(
        price('profit_margin', 'profitMargin'),
      ),
      profitPercent: _toDouble(
        price('profit_percent', 'profitPercent'),
      ),
      costPending: _toBool(
        map['cost_pending'] ?? map['costPending'],
      ),
      isDeleted: _toBool(
        map['is_deleted'],
      ),
    );
  }

  // ============================================================
  // To Map
  // ============================================================

  // يحوّل الكائن إلى خريطة (Map) جاهزة للتخزين أو الإرسال
  Map<String, dynamic> toMap() {
    return {
      'code': code,
      'name': name,
      if (branchCode != null) 'branch_code': branchCode,
      'type': type,
      'barcode': barcode,
      'wholesale_price': wholesalePrice,
      'selling_price': sellingPrice,
      'unit': unit,
      'half_wholesale_price': halfWholesalePrice,
      'offer_price': offerPrice,
      if (prices != null && prices!.isNotEmpty) 'prices': prices,
      if (confirmZeroCost) 'confirm_zero_cost': true,
      if (clearPriceFields.isNotEmpty)
        'clear_price_fields': clearPriceFields,
      'is_deleted': isDeleted,
    };
  }
}

// ============================================================
// Helpers
// ============================================================

// يحوّل قيمة ديناميكية إلى عدد عشري بأمان
double _toDouble(
  dynamic value,
) {
  if (value is num) {
    return value.toDouble();
  }

  return double.tryParse(
        value?.toString() ?? '',
      ) ??
      0.0;
}

// يحوّل قيمة ديناميكية إلى عدد عشري أو null (للسعر غير المحدد)
double? _toNullableDouble(
  dynamic value,
) {
  if (value == null) {
    return null;
  }

  if (value is num) {
    return value.toDouble();
  }

  return double.tryParse(
    value.toString(),
  );
}

// يحوّل قيمة ديناميكية إلى قيمة منطقية بأمان
bool _toBool(
  dynamic value,
) {
  if (value is bool) {
    return value;
  }

  if (value is String) {
    return value.toLowerCase() == 'true' || value == '1';
  }

  if (value is num) {
    return value != 0;
  }

  return false;
}
