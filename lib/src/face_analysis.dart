import 'dart:math' as math;
import 'dart:typed_data';

typedef Point = ({double x, double y});

/// A square part of the image, in pixels. It may reach past the image edges.
typedef Window = ({double x, double y, double size});

/// A detected face, in image pixels.
class Face {
  const Face(
    this.score,
    this.left,
    this.top,
    this.right,
    this.bottom,
    this.points,
  );
  final double score, left, top, right, bottom;

  /// Two eyes, nose, mouth, two ears.
  final List<Point> points;

  double get width => right - left;
  double get height => bottom - top;

  double overlap(Face o) {
    final w = math.min(right, o.right) - math.max(left, o.left);
    final h = math.min(bottom, o.bottom) - math.max(top, o.top);
    if (w <= 0 || h <= 0) return 0;
    return w * h / (width * height + o.width * o.height - w * h);
  }
}

/// Input and output handling for the MediaPipe BlazeFace short-range model.
abstract final class FaceModel {
  static const inputSize = 128;
  static const anchorCount = 896;
  static const valuesPerAnchor = 16;

  static Window fullWindow(int w, int h) {
    final size = math.max(w, h).toDouble();
    return (x: (w - size) / 2, y: (h - size) / 2, size: size);
  }

  /// Overlapping half-size windows, for faces too small to see in the full one.
  static List<Window> zoomWindows(int w, int h) {
    final size = math.max(w, h) / 2;
    List<double> starts(int n) => n <= size
        ? [(n - size) / 2]
        : [
            for (var i = 0, k = ((n - size) / (size / 2)).ceil(); i <= k; i++)
              (n - size) * i / k,
          ];
    return [
      for (final y in starts(h))
        for (final x in starts(w)) (x: x, y: y, size: size),
    ];
  }

  /// Samples [window] to 128x128 RGB in -1..1. Outside the image is black.
  static Float32List input(Uint8List rgba, int w, int h, Window window) {
    final out = Float32List(inputSize * inputSize * 3);
    final step = window.size / inputSize;
    final n = step.ceil().clamp(1, 8);
    var o = 0;
    for (var j = 0; j < inputSize; j++) {
      for (var i = 0; i < inputSize; i++) {
        var r = 0, g = 0, b = 0;
        for (var v = 0; v < n; v++) {
          final y = (window.y + (j + (v + .5) / n) * step).floor();
          if (y < 0 || y >= h) continue;
          for (var u = 0; u < n; u++) {
            final x = (window.x + (i + (u + .5) / n) * step).floor();
            if (x < 0 || x >= w) continue;
            final p = (y * w + x) * 4;
            r += rgba[p];
            g += rgba[p + 1];
            b += rgba[p + 2];
          }
        }
        final k = 127.5 * n * n;
        out[o++] = r / k - 1;
        out[o++] = g / k - 1;
        out[o++] = b / k - 1;
      }
    }
    return out;
  }

  /// Anchor centres: 2 per cell on a 16x16 grid, then 6 per cell on 8x8.
  static final List<Point> _anchors = [
    for (final (grid, perCell) in const [(16, 2), (8, 6)])
      for (var y = 0; y < grid; y++)
        for (var x = 0; x < grid; x++)
          for (var k = 0; k < perCell; k++)
            (x: (x + .5) / grid, y: (y + .5) / grid),
  ];

  static List<Face> decode(
    List<List<double>> boxes,
    List<List<double>> logits,
    Window window,
    double minScore,
  ) {
    final faces = <Face>[];
    for (var i = 0; i < anchorCount; i++) {
      final score = 1 / (1 + math.exp(-logits[i][0].clamp(-100.0, 100.0)));
      if (score < minScore) continue;
      final b = boxes[i], a = _anchors[i];
      double px(double v) => window.x + (v / inputSize + a.x) * window.size;
      double py(double v) => window.y + (v / inputSize + a.y) * window.size;
      faces.add(
        Face(
          score,
          px(b[0] - b[2] / 2),
          py(b[1] - b[3] / 2),
          px(b[0] + b[2] / 2),
          py(b[1] + b[3] / 2),
          [
            for (var k = 4; k < valuesPerAnchor; k += 2)
              (x: px(b[k]), y: py(b[k + 1])),
          ],
        ),
      );
    }
    return faces;
  }

  /// Keeps the best of each group of overlapping detections, largest first.
  static List<Face> merge(List<Face> faces) {
    final sorted = [...faces]..sort((a, b) => b.score.compareTo(a.score));
    final kept = <Face>[];
    for (final f in sorted) {
      if (kept.every((k) => k.overlap(f) < .3)) kept.add(f);
    }
    return kept..sort((a, b) => b.width.compareTo(a.width));
  }
}

/// Lighting and sharpness, measured on the face only.
({double highlights, double overexposed, double blur}) measureFace(
  Uint8List rgba,
  int w,
  int h,
  Face face,
) {
  final left = face.left.floor().clamp(0, w - 1);
  final top = face.top.floor().clamp(0, h - 1);
  final cw = face.right.ceil().clamp(left + 1, w) - left;
  final ch = face.bottom.ceil().clamp(top + 1, h) - top;

  // A fixed working size makes sharpness comparable between cameras.
  final scale = math.max(1.0, math.max(cw, ch) / 160);
  final n = math.max(1, (cw / scale).round());
  final m = math.max(1, (ch / scale).round());
  final luma = Float64List(n * m);
  for (var j = 0; j < m; j++) {
    final y0 = top + j * ch ~/ m,
        y1 = math.max(y0 + 1, top + (j + 1) * ch ~/ m);
    for (var i = 0; i < n; i++) {
      final x0 = left + i * cw ~/ n;
      final x1 = math.max(x0 + 1, left + (i + 1) * cw ~/ n);
      var sum = 0.0;
      for (var y = y0; y < y1; y++) {
        for (var x = x0; x < x1; x++) {
          final p = (y * w + x) * 4;
          sum += .299 * rgba[p] + .587 * rgba[p + 1] + .114 * rgba[p + 2];
        }
      }
      luma[j * n + i] = sum / ((y1 - y0) * (x1 - x0));
    }
  }

  // Only the central ellipse, to leave out background and hair.
  final inside = <double>[];
  for (var j = 0; j < m; j++) {
    for (var i = 0; i < n; i++) {
      final dx = (i + .5) / n * 2 - 1, dy = (j + .5) / m * 2 - 1;
      if (dx * dx + dy * dy <= .8) inside.add(luma[j * n + i]);
    }
  }
  inside.sort();
  return (
    // Bright spots, not the average: an average would call well-lit dark skin
    // underexposed.
    highlights: inside.isEmpty
        ? 0
        : inside[(inside.length * .95).floor()] / 255,
    overexposed: inside.isEmpty
        ? 0
        : inside.where((v) => v >= 250).length / inside.length,
    blur: math.max(
      _blur(luma, n, m, 1, n) ?? _blur(luma, n, m, n, 1) ?? 1,
      _blur(luma, n, m, n, 1) ?? 0,
    ),
  );
}

/// How little detail is lost by blurring again (Crete et al., 2007): near 0 is
/// sharp, near 1 is blurred. A ratio, so it does not depend on contrast.
/// Null when there is no detail along this direction.
double? _blur(Float64List v, int n, int m, int step, int other) {
  final length = step == 1 ? n : m, lines = step == 1 ? m : n;
  var total = 0.0, lost = 0.0;
  for (var line = 0; line < lines; line++) {
    double at(int i) => v[line * other + i * step];
    double smooth(int i) {
      var s = 0.0;
      for (var k = -4; k <= 4; k++) {
        s += at((i + k).clamp(0, length - 1));
      }
      return s / 9;
    }

    for (var i = 1; i < length; i++) {
      final d = (at(i) - at(i - 1)).abs();
      total += d;
      lost += math.max(0, d - (smooth(i) - smooth(i - 1)).abs());
    }
  }
  return total < 1e-6 ? null : 1 - lost / total;
}
