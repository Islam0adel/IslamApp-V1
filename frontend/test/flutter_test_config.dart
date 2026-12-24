// إعداد عام لكل التستات في المجلد ده.
//
// الجولدنات (لقطات الشاشة) بتتولد على بيئة لينكس، والإسلام بيشغّل التستات
// على ويندوز: ريندر الخطوط بيختلف بين النظامين بكسلات قليلة، والتطابق
// التام بيفشّل التست من غير عيب حقيقي في التطبيق. السماحية هنا في مكان
// واحد بس، فأي لقطة بتقبل فرق بكسلات لحد النسبة دي.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

/// نسبة البكسلات المسموح باختلافها في لقطة الجولدن (٢٪).
///
/// 0 = تطابق تام، 1 = صور مختلفة تماماً. الرقم ده بيغطي فرق ريندر الخطوط
/// بين لينكس وويندوز، وأي فرق حقيقي في التخطيط أو المحتوى بيعدّاه بسهولة.
const double kGoldenPixelTolerance = 0.02;

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  goldenFileComparator = TolerantGoldenComparator(
    Uri.file('${Directory.current.path}/test/flutter_test_config.dart'),
  );
  await testMain();
}

/// مقارن لقطات يسمح بفرق بكسلات صغير بدل التطابق التام.
class TolerantGoldenComparator extends LocalFileComparator {
  TolerantGoldenComparator(super.testFile);

  @override
  Future<bool> compare(Uint8List imageBytes, Uri golden) async {
    final ComparisonResult result = await GoldenFileComparator.compareLists(
      imageBytes,
      await getGoldenBytes(golden),
    );
    final bool passed =
        result.passed || result.diffPercent <= kGoldenPixelTolerance;
    result.dispose();
    if (passed) return true;
    // الفشل بيتكتب بتقرير Flutter المعتاد (صور الاختلاف) من المقارن الأصلي.
    return super.compare(imageBytes, golden);
  }
}
