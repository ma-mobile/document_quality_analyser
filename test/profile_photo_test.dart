import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:document_quality_analyser/document_quality_analyser.dart';
import 'package:document_quality_analyser/src/face_analysis.dart';
import 'package:flutter_test/flutter_test.dart';

ProfilePhotoMeasurements measured({
  Rect box = const Rect.fromLTRB(.3, .3, .7, .7),
  double width = .4,
  double pixels = 300,
  double cutOff = 0,
  double tilt = 0,
  double turn = 0,
  double highlights = .8,
  double overexposed = 0,
  double blur = .4,
}) => ProfilePhotoMeasurements(
  faceScore: .9,
  faceBox: box,
  faceWidth: width,
  facePixels: pixels,
  cutOff: cutOff,
  tiltDegrees: tilt,
  turn: turn,
  highlights: highlights,
  overexposed: overexposed,
  blur: blur,
);

/// Grey stripes: hard edges are sharp, ramps are blurred.
Uint8List stripes(int size, int Function(int x) level) {
  final out = Uint8List(size * size * 4);
  for (var i = 0; i < size * size; i++) {
    out.fillRange(i * 4, i * 4 + 3, level(i % size));
    out[i * 4 + 3] = 255;
  }
  return out;
}

void main() {
  List<ProfilePhotoIssue> issues(ProfilePhotoMeasurements m, [int faces = 1]) =>
      ProfilePhotoService.evaluate(m, faces);

  test('a good photo has no issues', () => expect(issues(measured()), isEmpty));

  test('each limit reports its own issue', () {
    final cases = {
      ProfilePhotoIssue.faceTooSmall: measured(width: .1),
      ProfilePhotoIssue.faceCutOff: measured(cutOff: .2),
      ProfilePhotoIssue.faceOffCenter: measured(
        box: const Rect.fromLTRB(0, .3, .3, .7),
      ),
      ProfilePhotoIssue.faceTilted: measured(tilt: 40),
      ProfilePhotoIssue.faceTurned: measured(turn: 1.2),
      ProfilePhotoIssue.tooDark: measured(highlights: .1),
      ProfilePhotoIssue.tooBright: measured(overexposed: .6),
      ProfilePhotoIssue.blurred: measured(blur: .8),
      ProfilePhotoIssue.lowResolution: measured(pixels: 40),
    };
    cases.forEach((issue, m) => expect(issues(m), [issue]));
    expect(issues(measured(blur: .8), 2), [ProfilePhotoIssue.multipleFaces]);
  });

  test('several problems are listed together', () {
    expect(issues(measured(highlights: .1, blur: .8)), [
      ProfilePhotoIssue.tooDark,
      ProfilePhotoIssue.blurred,
    ]);
  });

  test('tilt and turn follow the face points', () {
    List<Point> face(double nose) => [
      (x: 30, y: 40),
      (x: 70, y: 40),
      (x: nose, y: 60),
      (x: 50, y: 80),
      (x: 10, y: 45),
      (x: 90, y: 45),
    ];
    expect(ProfilePhotoService.tiltDegrees(face(50)), 0);
    expect(ProfilePhotoService.turn(face(50)), 0);
    expect(ProfilePhotoService.turn(face(90)), 1);
    // Rotating the image by 90 degrees tilts the face without turning it.
    final rotated = [for (final p in face(50)) (x: -p.y, y: p.x)];
    expect(ProfilePhotoService.tiltDegrees(rotated), closeTo(90, 1e-9));
    expect(ProfilePhotoService.turn(rotated), closeTo(0, 1e-9));
  });

  test('model output is mapped to image pixels', () {
    final boxes = List.generate(896, (_) => List.filled(16, 0.0));
    final logits = List.generate(896, (_) => [-10.0]);
    // First anchor of the 8x8 grid: centre (1/16, 1/16).
    boxes[512] = [32, 32, 64, 64, ...List.filled(12, 0.0)];
    logits[512] = [5];
    // Same face again from the next anchor; it must be merged.
    boxes[513] = [33, 32, 64, 64, ...List.filled(12, 0.0)];
    logits[513] = [4];
    const window = (x: -100.0, y: 0.0, size: 800.0);
    final faces = FaceModel.merge(FaceModel.decode(boxes, logits, window, .6));
    expect(faces, hasLength(1));
    expect(faces.single.left, closeTo(-50, 1e-6)); // (1/16+.25-.25)*800-100
    expect(faces.single.top, closeTo(50, 1e-6));
    expect(faces.single.width, closeTo(400, 1e-6));
    expect(faces.single.points.first.x, closeTo(-50, 1e-6));
  });

  test('zoom windows cover the whole image', () {
    for (final (w, h) in [
      (1600, 1200),
      (900, 1600),
      (1000, 1000),
      (1600, 300),
    ]) {
      final z = FaceModel.zoomWindows(w, h);
      expect(z.length, lessThanOrEqualTo(9));
      for (final (x, y) in [(0, 0), (w - 1, h - 1), (w ~/ 2, h ~/ 2)]) {
        expect(
          z.any(
            (v) => x >= v.x && x < v.x + v.size && y >= v.y && y < v.y + v.size,
          ),
          isTrue,
          reason: '$w x $h at $x,$y',
        );
      }
    }
  });

  test('sharpness ignores contrast; light uses the brightest parts', () {
    const face = Face(1, 0, 0, 160, 160, []);
    final sharp = stripes(160, (x) => x ~/ 10 % 2 * 200);
    final faint = stripes(160, (x) => 100 + x ~/ 10 % 2 * 20);
    final soft = stripes(160, (x) => (x % 80 - 40).abs() * 5);
    double blur(Uint8List p) => measureFace(p, 160, 160, face).blur;
    expect(blur(sharp), closeTo(blur(faint), .02));
    expect(blur(sharp), lessThan(blur(soft)));
    expect(
      measureFace(sharp, 160, 160, face).highlights,
      closeTo(200 / 255, .01),
    );
    final white = stripes(160, (_) => 255);
    expect(measureFace(white, 160, 160, face).overexposed, 1);
  });

  test('the model is bundled', () {
    final path = ProfilePhotoService().modelAsset.split('analyser/').last;
    expect(File(path).existsSync(), isTrue);
    expect(File('pubspec.yaml').readAsStringSync(), contains(path));
  });
}
