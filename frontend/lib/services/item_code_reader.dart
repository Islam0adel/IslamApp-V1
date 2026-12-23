// frontend/lib/services/item_code_reader.dart

import 'page_defaults_service.dart';

/// نتيجة قراءة كود صنف.
///
/// [itemCode] هو الكود الذي يُبحث به في التكويد.
/// [quantity] الكمية المقروءة من الملصق، ووحدتها كيلوجرام للأصناف بالوزن.
class ParsedItemCode {
  /// الكود الذي يُطابق الصنف في التكويد.
  final String itemCode;

  /// الكمية المقروءة. 1 لو الكود مش ملصق وزن.
  final double quantity;

  /// هل الكود ملصق داخلي (بادئة الشركة + كود الصنف)؟
  final bool isInternalLabel;

  /// هل أرقام الوزن موجودة فعلاً في الكود؟ قد يكتب المستخدم الكود تدريجيًا.
  final bool hasWeight;

  const ParsedItemCode({
    required this.itemCode,
    this.quantity = 1,
    this.isInternalLabel = false,
    this.hasWeight = false,
  });
}

/// قارئ الكود الداخلي والدولي.
///
/// الكود الداخلي ملصق: كود الصنف + الوزن + أرقام محجوزة.
/// أي كود تاني (كود صنف عادي أو باركود دولي) بيتقري بالقطعة.
class ItemCodeReader {
  final CodeDefaults code;

  const ItemCodeReader(this.code);

  /// يقرأ الكود ويرجع كود الصنف والكمية.
  ///
  /// القاعدة: لو الكود طوله طول الملصق وبدأ ببادئة الشركة، يبقى داخلي:
  /// أول أرقام كود الصنف، واللي بعدهم الوزن، واللي بعدهم محجوز يُتجاهل.
  ParsedItemCode parse(String raw) {
    final value = raw.trim();
    if (value.isEmpty) return const ParsedItemCode(itemCode: '');
    if (!RegExp(r'^\d+$').hasMatch(value)) {
      return ParsedItemCode(itemCode: value);
    }
    if (code.prefix.isNotEmpty && !value.startsWith(code.prefix)) {
      return ParsedItemCode(itemCode: value);
    }
    if (value.length < code.itemCodeLength) {
      return ParsedItemCode(itemCode: value);
    }

    // الأرقام المحجوزة في الآخر اختيارية: الكود يُقرأ بوجودها أو بدونها.
    final itemCode = value.substring(0, code.itemCodeLength);
    final weightEnd = code.itemCodeLength + code.weightDigits;
    if (value.length < weightEnd) {
      // لسه بيكتب: الصنف اتحدد والوزن لسه ما وصلش
      return ParsedItemCode(itemCode: itemCode, isInternalLabel: true);
    }

    final weightDigits = value.substring(code.itemCodeLength, weightEnd);
    final weight =
        (int.tryParse(weightDigits) ?? 0) / CodeDefaults.pow10(code.decimals);

    return ParsedItemCode(
      itemCode: itemCode,
      quantity: weight > 0 ? weight : 1,
      isInternalLabel: true,
      hasWeight: true,
    );
  }
}

/// صنف مقروء من كود، مع الكمية التي يجب إضافتها.
class ResolvedItemCode<T> {
  final T? item;
  final double quantity;
  final bool fromLabel;

  const ResolvedItemCode({
    this.item,
    this.quantity = 1,
    this.fromLabel = false,
  });
}

/// يقرأ الكود ويطابق الصنف.
///
/// الترتيب: الكود كما هو أولًا (كود صنف أو باركود مسجَّل)، ولو ملقاش وكان
/// الشكل ملصق داخلي، يطابق جزء الصنف ويأخذ الكمية من الوزن.
ResolvedItemCode<T> resolveItemCode<T>(
  String raw,
  CodeDefaults code,
  T? Function(String code) lookup,
) {
  final direct = lookup(raw);
  if (direct != null) return ResolvedItemCode(item: direct);

  final parsed = ItemCodeReader(code).parse(raw);
  if (!parsed.isInternalLabel) return const ResolvedItemCode();

  final item = lookup(parsed.itemCode);
  if (item == null) return const ResolvedItemCode();
  return ResolvedItemCode(
    item: item,
    quantity: parsed.quantity,
    fromLabel: true,
  );
}
