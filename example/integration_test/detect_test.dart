// Runs the real TFLite model on a device: flutter test integration_test -d <device id>
import 'dart:io';

import 'package:document_quality_analyser/document_quality_analyser.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  for (final type in DocumentType.values) {
    testWidgets('classifies one ${type.name} sample per class', (tester) async {
      final service = DocumentBlurDetectionService(documentType: type);
      final dir = await Directory.systemTemp.createTemp('docq');
      try {
        await service.initialize();
        for (final q in DocumentQuality.values) {
          final data = await rootBundle.load(
            'assets/samples/${type.name}/${q.name}.jpg',
          );
          final file = File('${dir.path}/${q.name}.jpg');
          await file.writeAsBytes(data.buffer.asUint8List());
          final clock = Stopwatch()..start();
          final r = await service.detectDocumentQuality(file);
          debugPrint(
            '${q.name}: ${r.quality.name} '
            '${r.confidence.toStringAsFixed(3)} ${clock.elapsedMilliseconds} ms',
          );
          expect(r.quality, q);
        }
        await expectLater(
          service.detectDocumentQuality(File('missing.jpg')),
          throwsA(isA<DocumentQualityException>()),
        );
      } finally {
        service.dispose();
        await dir.delete(recursive: true);
      }
    });
  }

  testWidgets('one service switches model per call', (tester) async {
    final service = DocumentBlurDetectionService();
    final dir = await Directory.systemTemp.createTemp('docq');
    try {
      Future<DocumentQuality> check(
        DocumentType sample,
        DocumentType type,
      ) async {
        final data = await rootBundle.load(
          'assets/samples/${sample.name}/CLEAR.jpg',
        );
        final file = File('${dir.path}/${sample.name}.jpg');
        await file.writeAsBytes(data.buffer.asUint8List());
        final r = await service.detectDocumentQuality(file, documentType: type);
        debugPrint(
          '${sample.name} sample, ${type.name} model: ${r.quality.name}',
        );
        return r.quality;
      }

      for (final t in DocumentType.values) {
        expect(await check(t, t), DocumentQuality.CLEAR);
      }
      // Only the invoice model treats an identity document as the wrong type.
      expect(
        await check(DocumentType.identity, DocumentType.invoice),
        DocumentQuality.NOT_DOCUMENT,
      );
      expect(
        await check(DocumentType.identity, DocumentType.identity),
        DocumentQuality.CLEAR,
      );
      service.dispose();
      await expectLater(
        check(DocumentType.invoice, DocumentType.invoice),
        throwsStateError,
      );
    } finally {
      service.dispose();
      await dir.delete(recursive: true);
    }
  });

  // No photo of a person is shipped, so this covers the model and the
  // no-face path. Try real profile photos in the example app.
  testWidgets('profile check finds no face on an invoice', (tester) async {
    final service = ProfilePhotoService();
    final dir = await Directory.systemTemp.createTemp('docq');
    try {
      final data = await rootBundle.load('assets/samples/invoice/CLEAR.jpg');
      final file = File('${dir.path}/a.jpg');
      await file.writeAsBytes(data.buffer.asUint8List());
      expect((await service.check(file)).issues, [ProfilePhotoIssue.noFace]);
      await file.writeAsString('not an image');
      await expectLater(
        service.check(file),
        throwsA(isA<ProfilePhotoException>()),
      );
    } finally {
      service.dispose();
      await dir.delete(recursive: true);
    }
  });
}
