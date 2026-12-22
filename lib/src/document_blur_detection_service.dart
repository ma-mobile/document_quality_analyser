import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_litert/flutter_litert.dart';

import 'document_quality_preprocessor.dart';
import 'document_type.dart';

// Names match the model labels.
// ignore_for_file: constant_identifier_names
enum DocumentQuality {
  CLEAR,
  BLURRED,
  PARTIALLY_BLURRED,
  UNREADABLE,
  NOT_DOCUMENT,
}

class DocumentQualityThresholds {
  const DocumentQualityThresholds({this.clear = 0.95, this.minimum = 0.50})
    : assert(clear >= 0 && clear <= 1),
      assert(minimum >= 0 && minimum <= 1);

  /// CLEAR is only returned at or above this confidence. Raise it to accept
  /// fewer blurred documents, at the cost of more retakes.
  final double clear;

  /// Below this, [DocumentQualityResult.isConfident] is false.
  final double minimum;
}

class DocumentQualityResult {
  const DocumentQualityResult({
    required this.quality,
    required this.confidence,
    required this.scores,
    required this.isConfident,
  });

  /// Applies the thresholds to raw model scores.
  factory DocumentQualityResult.fromScores(
    Map<DocumentQuality, double> scores, [
    DocumentQualityThresholds thresholds = const DocumentQualityThresholds(),
  ]) {
    final ranked = scores.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    var pick = ranked.first;
    if (pick.key == DocumentQuality.CLEAR && pick.value < thresholds.clear) {
      // Not sure enough to accept: report the most likely problem instead.
      pick = ranked[1];
    }
    return DocumentQualityResult(
      quality: pick.key,
      confidence: pick.value,
      scores: Map.unmodifiable(scores),
      isConfident: pick.value >= thresholds.minimum,
    );
  }

  final DocumentQuality quality;

  /// Model score of [quality], 0 to 1. Low when an unsure CLEAR was rejected.
  final double confidence;
  final Map<DocumentQuality, double> scores;
  final bool isConfident;

  bool get isAcceptable => quality == DocumentQuality.CLEAR;
}

class DocumentQualityException implements Exception {
  const DocumentQualityException(this.message, [this.cause]);
  final String message;
  final Object? cause;
  @override
  String toString() => 'DocumentQualityException: $message';
}

/// Fully offline. Images are only held in memory; nothing is stored, logged or
/// sent, and no text is read from the document.
class DocumentBlurDetectionService {
  /// [documentType] is used when a call doesn't pass its own. [thresholds], if
  /// given, applies to every type; otherwise each type uses its tuned values.
  /// [modelAsset] replaces the model of [documentType] only.
  DocumentBlurDetectionService({
    this.documentType = DocumentType.identity,
    DocumentQualityThresholds? thresholds,
    String? modelAsset,
    this.labelsAsset = 'packages/document_quality_analyser/assets/labels.txt',
    this.threads = 2,
  }) : _customThresholds = thresholds,
       thresholds = thresholds ?? defaultThresholds(documentType),
       modelAsset =
           modelAsset ??
           switch (documentType) {
             DocumentType.identity => 'packages/document_quality_analyser/assets/document_quality.tflite',
             DocumentType.invoice => 'packages/document_quality_analyser/assets/invoice_quality.tflite',
           };

  static DocumentQualityThresholds defaultThresholds(DocumentType type) =>
      switch (type) {
        DocumentType.identity => const DocumentQualityThresholds(),
        DocumentType.invoice => const DocumentQualityThresholds(clear: 0.90),
      };

  static const int _maxDecodeEdge = 4096;

  final DocumentType documentType;
  final DocumentQualityThresholds thresholds;
  final String modelAsset;
  final String labelsAsset;
  final int threads;

  final DocumentQualityThresholds? _customThresholds;

  /// Services for the other document types, created on first use.
  final _others = <DocumentType, DocumentBlurDetectionService>{};

  Interpreter? _interpreter;
  List<DocumentQuality> _labels = const [];
  Future<void>? _initializing;
  bool _disposed = false;

  /// Optional: loads the model early. Otherwise the first detection does it.
  Future<void> initialize({DocumentType? documentType}) {
    if (_disposed) throw StateError('Service has been disposed');
    if (documentType != null && documentType != this.documentType) {
      return _serviceFor(documentType).initialize();
    }
    return _initializing ??= _load().catchError((Object e) {
      _initializing = null; // allow a retry
      throw e is DocumentQualityException
          ? e
          : DocumentQualityException('Could not load the model', e);
    });
  }

  DocumentBlurDetectionService _serviceFor(DocumentType type) =>
      _others[type] ??= DocumentBlurDetectionService(
        documentType: type,
        thresholds: _customThresholds,
        labelsAsset: labelsAsset,
        threads: threads,
      );

  Future<void> _load() async {
    final labels = parseLabels(await rootBundle.loadString(labelsAsset));
    final interpreter = await Interpreter.fromAsset(
      modelAsset,
      options: InterpreterOptions()..threads = threads,
    );
    final input = interpreter.getInputTensor(0);
    final output = interpreter.getOutputTensor(0);
    if (_disposed ||
        input.type != TensorType.float32 ||
        input.shape.join('x') != '1x224x224x3' ||
        output.shape.last != labels.length) {
      interpreter.close();
      throw DocumentQualityException(
        _disposed
            ? 'Service was disposed while loading'
            : 'Unexpected model: input ${input.shape} ${input.type}, '
                  'output ${output.shape}',
      );
    }
    _labels = labels;
    _interpreter = interpreter;
  }

  /// Parses Teachable Machine's `0 CLEAR` lines; order defines output indices.
  static List<DocumentQuality> parseLabels(String text) {
    final labels = [
      for (final line in text.split('\n'))
        if (line.trim().isNotEmpty)
          DocumentQuality.values.byName(
            line.trim().replaceFirst(RegExp(r'^\d+\s+'), ''),
          ),
    ];
    if (labels.toSet().length != DocumentQuality.values.length) {
      throw const DocumentQualityException('Labels file is incomplete');
    }
    return labels;
  }

  /// Checks [imageFile] with the model for [documentType], or with the
  /// service's own type if omitted. Each model loads on first use.
  Future<DocumentQualityResult> detectDocumentQuality(
    File imageFile, {
    DocumentType? documentType,
  }) async {
    if (documentType != null && documentType != this.documentType) {
      if (_disposed) throw StateError('Service has been disposed');
      return _serviceFor(documentType).detectDocumentQuality(imageFile);
    }
    await initialize();
    final Uint8List bytes;
    try {
      bytes = await imageFile.readAsBytes();
    } on FileSystemException catch (e) {
      throw DocumentQualityException('Could not read the image file', e);
    }
    final mosaic = await preprocess(bytes, this.documentType);
    final interpreter = _interpreter;
    if (_disposed || interpreter == null) {
      throw const DocumentQualityException('Service has been disposed');
    }
    try {
      final input = DocumentQualityPreprocessor.normalize(mosaic);
      final output = [List<double>.filled(_labels.length, 0)];
      interpreter.run(input.buffer.asUint8List(), output);
      return DocumentQualityResult.fromScores({
        for (var i = 0; i < _labels.length; i++) _labels[i]: output[0][i],
      }, thresholds);
    } catch (e) {
      throw DocumentQualityException('Inference failed', e);
    }
  }

  /// Decodes with the platform codec (EXIF rotation applied), then builds the
  /// model input off the UI thread.
  static Future<Uint8List> preprocess(
    Uint8List encoded, [
    DocumentType type = DocumentType.identity,
  ]) async {
    ui.Codec? codec;
    ui.Image? image;
    try {
      final buffer = await ui.ImmutableBuffer.fromUint8List(encoded);
      codec = await ui.instantiateImageCodecWithSize(
        buffer,
        getTargetSize: (w, h) {
          final s = _maxDecodeEdge / math.max(w, h);
          return s >= 1
              ? const ui.TargetImageSize()
              : ui.TargetImageSize(
                  width: math.max(1, (w * s).round()),
                  height: math.max(1, (h * s).round()),
                );
        },
      );
      image = (await codec.getNextFrame()).image;
      final w = image.width, h = image.height;
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (data == null) {
        throw const DocumentQualityException('Could not decode the image');
      }
      final pixels = TransferableTypedData.fromList([
        data.buffer.asUint8List(),
      ]);
      return await _mosaicInIsolate(pixels, w, h, type);
    } on DocumentQualityException {
      rethrow;
    } catch (e) {
      throw DocumentQualityException('Unsupported or corrupt image', e);
    } finally {
      image?.dispose();
      codec?.dispose();
    }
  }

  static Future<Uint8List> _mosaicInIsolate(
    TransferableTypedData pixels,
    int w,
    int h,
    DocumentType type,
  ) => Isolate.run(
    () => DocumentQualityPreprocessor.mosaic(
      pixels.materialize().asUint8List(),
      w,
      h,
      type,
    ),
  );

  void dispose() {
    _disposed = true;
    _interpreter?.close();
    _interpreter = null;
    for (final service in _others.values) {
      service.dispose();
    }
    _others.clear();
  }
}
