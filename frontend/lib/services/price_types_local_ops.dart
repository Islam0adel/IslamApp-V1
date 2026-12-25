// frontend/lib/services/price_types_local_ops.dart
// عمليات أنواع التسعير محليًا (قبل/بدون السيرفر) + نفس قواعد التحقق
// اللي على السيرفر، عشان التعديل أوفلاين ما يتقبلش بحاجة هتُرفض بعدين.
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'price_types_service.dart';

/// أقصى عدد أنواع لكل شركة (مطابق للباك: MAX_TYPES = 6).
const int kMaxPriceTypes = 6;

/// المفتاحان الأساسيان: مقفولان (لا حذف ولا تعطيل ولا تغيير اسم).
const List<String> kLockedPriceKeys = ['selling_price', 'wholesale_price'];

/// مفتاح ثابت من الاسم — **نفس خوارزمية السيرفر بالحرف**
/// (`price_types.py:normalize_key`): لاتيني يبدأ بحرف → نفسه (حتى ٤٠)،
/// وإلا md5 للاسم الأصلي أول ١٠ حروف ببادئة `price_`.
String localPriceKey(String name) {
  final source = name.trim();
  final text = source
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9_]+'), '_')
      .replaceAll(RegExp(r'^_+|_+$'), '');
  if (text.isNotEmpty && RegExp(r'^[a-z]').hasMatch(text)) {
    return text.length > 40 ? text.substring(0, 40) : text;
  }
  final digest = md5.convert(utf8.encode(source)).toString();
  return 'price_${digest.substring(0, 10)}';
}

/// تحقق محلي قبل أي عملية (نفس رسائل الباك تقريبًا).
/// يرجّع نص الخطأ أو null لو العملية مسموحة.
String? validateAddType(List<PriceTypeInfo> types, String name) {
  final text = name.trim();
  if (text.isEmpty) return 'اسم نوع التسعير مطلوب';
  if (types.length >= kMaxPriceTypes) {
    return 'أقصى عدد أنواع تسعير $kMaxPriceTypes';
  }
  final key = localPriceKey(text);
  if (types.any((t) => t.key == key || t.name.trim() == text)) {
    return 'النوع ده موجود بالفعل';
  }
  return null;
}

String? validateUpdateType(PriceTypeInfo type,
    {String? name, bool? isActive}) {
  if (kLockedPriceKeys.contains(type.key) || type.isLocked) {
    if (name != null && name.trim() != type.name) {
      return 'سعر البيع والجملة أساسيان: الاسم ما يتغيّرش';
    }
    if (isActive == false) {
      return 'سعر البيع والجملة أساسيان: ما يتوقفوش';
    }
  }
  if (name != null && name.trim().isEmpty) {
    return 'اسم نوع التسعير مطلوب';
  }
  return null;
}

String? validateDeleteType(PriceTypeInfo type, {int usedByItems = 0}) {
  if (kLockedPriceKeys.contains(type.key) || type.isLocked) {
    return 'سعر البيع والجملة أساسيان: ما يتشالش';
  }
  if (usedByItems > 0) {
    return 'النوع مستخدم في $usedByItems صنف — امسح أسعاره من الأصناف الأول';
  }
  return null;
}

/// إضافة نوع محليًا (بمعرّف سالب مؤقت لحد ما السيرفر يرجّع الحقيقي).
List<PriceTypeInfo> applyAddType(List<PriceTypeInfo> types, String name) {
  final key = localPriceKey(name);
  final order = types.isEmpty
      ? 0
      : types.map((t) => t.sortOrder).reduce((a, b) => a > b ? a : b) + 1;
  // معرّف مؤقت سالب (السيرفر بيدّي الموجب): ننزل تحت أصغر معرّف موجود
  final minId = types.isEmpty
      ? 0
      : types.map((t) => t.id).reduce((a, b) => a < b ? a : b);
  final nextId = minId <= 0 ? minId - 1 : -1;
  return [
    ...types,
    PriceTypeInfo(
      id: nextId,
      key: key,
      name: name.trim(),
      sortOrder: order,
      isActive: true,
      isLocked: false,
    ),
  ];
}

/// تعديل نوع محليًا.
List<PriceTypeInfo> applyUpdateType(
  List<PriceTypeInfo> types,
  int id, {
  String? name,
  bool? isActive,
  int? sortOrder,
}) {
  return [
    for (final type in types)
      if (type.id == id)
        PriceTypeInfo(
          id: type.id,
          key: type.key,
          name: name?.trim() ?? type.name,
          sortOrder: sortOrder ?? type.sortOrder,
          isActive: isActive ?? type.isActive,
          isLocked: type.isLocked,
        )
      else
        type
  ];
}

/// حذف نوع محليًا.
List<PriceTypeInfo> applyDeleteType(List<PriceTypeInfo> types, int id) =>
    types.where((t) => t.id != id).toList();
