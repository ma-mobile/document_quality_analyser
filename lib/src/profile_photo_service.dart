import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:flutter_litert/flutter_litert.dart'
    show Interpreter, InterpreterOptions;

import 'face_analysis.dart';
import 'image_decoder.dart';

/// Reasons a photo is unsuitable, most important first.
enum ProfilePhotoIssue {
  noFace,
  multipleFaces,
  faceTooSmall,
  faceCutOff,
  faceOffCenter,
  faceTilted,
  faceTurned,
  tooDark,
  tooBright,
  blurred,
  lowResolution,
}

/// Limits for a casual profile picture. Tune them on your own users' photos.
class ProfilePhotoLimits {
  const ProfilePhotoLimits({
    this.minFaceScore = 0.6,
    this.otherFaceSize = 0.4,
    this.minFaceWidth = 0.15,
    this.maxCutOff = 0.03,
    this.maxOffCenterX = 0.25,
    this.maxOffCenterY = 0.3,
    this.maxTiltDegrees = 25,
    this.maxTurn = 0.8,
    this.minHighlights = 0.3,
    this.maxOverexposed = 0.25,
    this.maxBlur = 0.6,
    this.minFacePixels = 80,
  });

  /// Detector confidence needed to count something as a face.
  final double minFaceScore;

  /// Another face counts when it is at least this wide relative to the main
  /// one, so that small background faces are ignored.
  final double otherFaceSize;

  /// Face width relative to the shorter image side.
  final double minFaceWidth;

  /// Share of the face allowed outside the image, per side.
  final double maxCutOff;

  /// Distance of the face centre from the image centre, relative to the image.
  final double maxOffCenterX, maxOffCenterY;

  final double maxTiltDegrees;

  /// Sideways turn: 0 faces the camera; 0.8 is very roughly 30 degrees.
  final double maxTurn;

  /// Brightness of the lightest parts of the face, 0 to 1.
  final double minHighlights;

  /// Share of the face that is pure white.
  final double maxOverexposed;

  /// 0 is sharp, 1 is blurred.
  final double maxBlur;

  /// Face width in pixels.
  final int minFacePixels;
}

/// Raw values behind the issues, for tuning [ProfilePhotoLimits].
class ProfilePhotoMeasurements {
  const ProfilePhotoMeasurements({
    required this.faceScore,
    required this.faceBox,
    required this.faceWidth,
    required this.facePixels,
    required this.cutOff,
    required this.tiltDegrees,
    required this.turn,
    required this.highlights,
    required this.overexposed,
    required this.blur,
  });

  final double faceScore;

  /// Main face, relative to the image: 0 to 1 from the top left.
  final Rect faceBox;
  final double faceWidth, facePixels, cutOff, tiltDegrees, turn;
  final double highlights, overexposed, blur;
}

class ProfilePhotoResult {
  const ProfilePhotoResult({
    required this.issues,
    required this.faceCount,
    this.measurements,
  });

  /// Empty when suitable. Show the user the first one.
  final List<ProfilePhotoIssue> issues;

  /// Faces that count, ignoring small ones in the background.
  final int faceCount;

  /// Values for the largest face, or null without a face.
  final ProfilePhotoMeasurements? measurements;

  bool get isSuitable => issues.isEmpty;
}

class ProfilePhotoException implements Exception {
  const ProfilePhotoException(this.message, [this.cause]);
  final String message;
  final Object? cause;
  @override
  String toString() => 'ProfilePhotoException: $message';
}

/// Checks whether a photo works as a profile picture. Fully offline: it finds
/// faces but does not recognise people, and nothing is stored or sent.
class ProfilePhotoService {
  ProfilePhotoService({
    this.limits = const ProfilePhotoLimits(),
    this.modelAsset =
        'packages/document_quality_analyser/assets/face_detector.tflite',
    this.threads = 2,
  });

  static const int _maxDecodeEdge = 1600;

  final ProfilePhotoLimits limits;
  final String modelAsset;
  final int threads;

  Interpreter? _interpreter;
  late int _boxOutput;
  Future<void>? _initializing;
  bool _disposed = false;

  /// Optional: loads the model early. Otherwise the first check does it.
  Future<void> initialize() {
    if (_disposed) throw StateError('Service has been disposed');
    return _initializing ??= _load().catchError((Object e) {
      _initializing = null; // allow a retry
      throw e is ProfilePhotoException
          ? e
          : ProfilePhotoException('Could not load the model', e);
    });
  }

  Future<void> _load() async {
    final interpreter = await Interpreter.fromAsset(
      modelAsset,
      options: InterpreterOptions()..threads = threads,
    );
    final input = interpreter.getInputTensor(0).shape.join('x');
    final outputs = [
      for (final t in interpreter.getOutputTensors()) t.shape.join('x'),
    ];
    final boxes = outputs.indexOf('1x896x16');
    if (_disposed ||
        input != '1x128x128x3' ||
        outputs.length != 2 ||
        boxes < 0 ||
        outputs[1 - boxes] != '1x896x1') {
      interpreter.close();
      throw ProfilePhotoException(
        _disposed
            ? 'Service was disposed while loading'
            : 'Unexpected model: input $input, outputs $outputs',
      );
    }
    _boxOutput = boxes;
    _interpreter = interpreter;
  }

  Future<ProfilePhotoResult> check(File imageFile) async {
    await initialize();
    final RgbaImage image;
    try {
      image = await decodeRgba(await imageFile.readAsBytes(), _maxDecodeEdge);
    } on FileSystemException catch (e) {
      throw ProfilePhotoException('Could not read the image file', e);
    } catch (e) {
      throw ProfilePhotoException('Unsupported or corrupt image', e);
    }
    final (:rgba, :width, :height) = image;

    var faces = await _detect(image, [FaceModel.fullWindow(width, height)]);
    if (faces.isEmpty) {
      faces = await _detect(image, FaceModel.zoomWindows(width, height));
    }
    if (faces.isEmpty) {
      return const ProfilePhotoResult(
        issues: [ProfilePhotoIssue.noFace],
        faceCount: 0,
      );
    }
    final face = faces.first;
    final light = await _measureInIsolate(
      TransferableTypedData.fromList([rgba]),
      width,
      height,
      face,
    );
    final measurements = ProfilePhotoMeasurements(
      faceScore: face.score,
      faceBox: Rect.fromLTRB(
        face.left / width,
        face.top / height,
        face.right / width,
        face.bottom / height,
      ),
      faceWidth: face.width / math.min(width, height),
      facePixels: face.width,
      cutOff: [
        -face.left / face.width,
        -face.top / face.height,
        (face.right - width) / face.width,
        (face.bottom - height) / face.height,
        0.0,
      ].reduce(math.max),
      tiltDegrees: tiltDegrees(face.points),
      turn: turn(face.points),
      highlights: light.highlights,
      overexposed: light.overexposed,
      blur: light.blur,
    );
    final count = faces
        .where((f) => f.width >= face.width * limits.otherFaceSize)
        .length;
    return ProfilePhotoResult(
      issues: evaluate(measurements, count, limits),
      faceCount: count,
      measurements: measurements,
    );
  }

  Future<List<Face>> _detect(RgbaImage image, List<Window> windows) async {
    final inputs = await _inputsInIsolate(
      TransferableTypedData.fromList([image.rgba]),
      image.width,
      image.height,
      windows,
    );
    final interpreter = _interpreter;
    if (_disposed || interpreter == null) {
      throw const ProfilePhotoException('Service has been disposed');
    }
    try {
      final faces = <Face>[];
      for (var i = 0; i < windows.length; i++) {
        List<List<List<double>>> tensor(int n) => [
          List.generate(FaceModel.anchorCount, (_) => List.filled(n, 0.0)),
        ];
        final boxes = tensor(FaceModel.valuesPerAnchor), logits = tensor(1);
        interpreter.runForMultipleInputs(
          [inputs[i].buffer.asUint8List()],
          {_boxOutput: boxes, 1 - _boxOutput: logits},
        );
        faces.addAll(
          FaceModel.decode(
            boxes[0],
            logits[0],
            windows[i],
            limits.minFaceScore,
          ),
        );
      }
      return FaceModel.merge(faces);
    } catch (e) {
      throw ProfilePhotoException('Inference failed', e);
    }
  }

  static Future<List<Float32List>> _inputsInIsolate(
    TransferableTypedData pixels,
    int w,
    int h,
    List<Window> windows,
  ) => Isolate.run(() {
    final rgba = pixels.materialize().asUint8List();
    return [for (final win in windows) FaceModel.input(rgba, w, h, win)];
  });

  static Future<({double highlights, double overexposed, double blur})>
  _measureInIsolate(TransferableTypedData pixels, int w, int h, Face face) =>
      Isolate.run(
        () => measureFace(pixels.materialize().asUint8List(), w, h, face),
      );

  /// Angle of the line through the eyes: 0 is level.
  static double tiltDegrees(List<Point> p) =>
      math.atan2(p[1].y - p[0].y, p[1].x - p[0].x).abs() * 180 / math.pi;

  /// How far the nose is from midway between the ears, along the eye line,
  /// relative to half the ear distance.
  static double turn(List<Point> p) {
    final dx = p[1].x - p[0].x, dy = p[1].y - p[0].y;
    double along(Point q) => q.x * dx + q.y * dy;
    final a = along(p[4]), b = along(p[5]);
    final half = (b - a).abs() / 2;
    return half == 0
        ? double.infinity
        : (along(p[2]) - (a + b) / 2).abs() / half;
  }

  /// Turns measurements into issues. A more basic problem hides those that only
  /// follow from it, so the user gets one clear instruction.
  static List<ProfilePhotoIssue> evaluate(
    ProfilePhotoMeasurements m,
    int faceCount, [
    ProfilePhotoLimits limits = const ProfilePhotoLimits(),
  ]) {
    if (faceCount > 1) return const [ProfilePhotoIssue.multipleFaces];
    if (m.faceWidth < limits.minFaceWidth) {
      return const [ProfilePhotoIssue.faceTooSmall];
    }
    final c = m.faceBox.center;
    return [
      if (m.cutOff > limits.maxCutOff)
        ProfilePhotoIssue.faceCutOff
      else if ((c.dx - .5).abs() > limits.maxOffCenterX ||
          (c.dy - .5).abs() > limits.maxOffCenterY)
        ProfilePhotoIssue.faceOffCenter,
      if (m.tiltDegrees > limits.maxTiltDegrees) ProfilePhotoIssue.faceTilted,
      if (m.turn > limits.maxTurn) ProfilePhotoIssue.faceTurned,
      if (m.highlights < limits.minHighlights) ProfilePhotoIssue.tooDark,
      if (m.overexposed > limits.maxOverexposed) ProfilePhotoIssue.tooBright,
      if (m.facePixels < limits.minFacePixels)
        ProfilePhotoIssue.lowResolution
      else if (m.blur > limits.maxBlur)
        ProfilePhotoIssue.blurred,
    ];
  }

  void dispose() {
    _disposed = true;
    _interpreter?.close();
    _interpreter = null;
  }
}
