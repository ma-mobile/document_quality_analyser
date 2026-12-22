import 'dart:io';
import 'dart:typed_data';

import 'package:document_quality_analyser/document_quality_analyser.dart';
import 'package:document_quality_analyser/src/document_quality_preprocessor.dart';
import 'package:flutter_test/flutter_test.dart';

Map<DocumentQuality, double> scores(
  double c,
  double b,
  double p,
  double u,
  double n,
) => Map.fromIterables(DocumentQuality.values, [c, b, p, u, n]);

void main() {
  test('bundled labels cover every class, in model output order', () {
    expect(
      DocumentBlurDetectionService.parseLabels(
        File('assets/labels.txt').readAsStringSync(),
      ),
      DocumentQuality.values,
    );
  });

  test('incomplete labels are rejected', () {
    expect(
      () => DocumentBlurDetectionService.parseLabels('0 CLEAR\n'),
      throwsA(isA<DocumentQualityException>()),
    );
  });

  test('confident CLEAR is accepted', () {
    final r = DocumentQualityResult.fromScores(scores(.97, .01, .02, 0, 0));
    expect(r.quality, DocumentQuality.CLEAR);
    expect(r.isAcceptable, isTrue);
  });

  test('unsure CLEAR becomes the likeliest problem', () {
    final r = DocumentQualityResult.fromScores(scores(.6, .05, .35, 0, 0));
    expect(r.quality, DocumentQuality.PARTIALLY_BLURRED);
    expect(r.confidence, .35);
    expect(r.isAcceptable, isFalse);
    expect(r.isConfident, isFalse);
  });

  test('CLEAR threshold is configurable', () {
    final r = DocumentQualityResult.fromScores(
      scores(.6, .05, .35, 0, 0),
      const DocumentQualityThresholds(clear: .55),
    );
    expect(r.quality, DocumentQuality.CLEAR);
  });

  test('normalization maps 0..255 to -1..1', () {
    expect(
      DocumentQualityPreprocessor.normalize(Uint8List.fromList([0, 255])),
      [-1.0, 1.0],
    );
  });

  test('mosaic handles tiny, wide and tall images', () {
    for (final (w, h) in [(1, 1), (30, 20), (3000, 10), (10, 3000)]) {
      final out = DocumentQualityPreprocessor.mosaic(
        Uint8List(w * h * 4)..fillRange(0, w * h * 4, 200),
        w,
        h,
      );
      expect(out.length, 224 * 224 * 3);
      expect(out.every((v) => v == 200), isTrue, reason: '${w}x$h');
    }
  });

  test('each document type has its own model and threshold', () {
    final id = DocumentBlurDetectionService();
    final invoice = DocumentBlurDetectionService(
      documentType: DocumentType.invoice,
    );
    expect(id.documentType, DocumentType.identity);
    expect(id.modelAsset, isNot(invoice.modelAsset));
    for (final s in [id, invoice]) {
      expect(File(s.modelAsset.split('analyser/').last).existsSync(), isTrue);
    }
    const custom = DocumentQualityThresholds(clear: .7);
    expect(
      DocumentBlurDetectionService(
        documentType: DocumentType.invoice,
        thresholds: custom,
      ).thresholds,
      custom,
    );
  });

  testWidgets('matches the Python training preprocessing', (tester) async {
    await tester.runAsync(() async {
      for (final (name, type) in [
        ('landscape', DocumentType.identity),
        ('portrait', DocumentType.identity),
        ('invoice', DocumentType.invoice),
      ]) {
        final actual = await DocumentBlurDetectionService.preprocess(
          File('test/fixtures/$name.png').readAsBytesSync(),
          type,
        );
        final expected = File('test/fixtures/$name.mosaic.rgb')
            .readAsBytesSync();
        var total = 0;
        for (var i = 0; i < expected.length; i++) {
          total += (actual[i] - expected[i]).abs();
        }
        expect(total / expected.length, lessThan(1), reason: name);
      }
    });
  });

  testWidgets('corrupt bytes give a typed error', (tester) async {
    await tester.runAsync(() async {
      await expectLater(
        DocumentBlurDetectionService.preprocess(Uint8List.fromList([1, 2, 3])),
        throwsA(isA<DocumentQualityException>()),
      );
    });
  });
}
