import 'dart:math' as math;
import 'dart:typed_data';

import 'document_type.dart';

/// Builds the 224x224 mosaic the model was trained on. Must stay identical to
/// `tools/preprocess.py`: a plain resize to 224 would hide most blur.
///
/// Top-left 168x168 is the whole image. The image is also scaled to 1280 px
/// long edge and split into a 4x3 grid; the most detailed 56x56 patch of each
/// cell is ranked by sharpness, and seven ranks fill the rest, blurriest first.
/// Invoices have smaller text: 112x112 overview and all twelve patches.
class DocumentQualityPreprocessor {
  static const int inputSize = 224;
  static const int _longEdge = 1280, _tile = 56, _step = 14;

  /// [rgba] is tightly packed RGBA8888. Returns packed RGB888, 224x224.
  static Uint8List mosaic(
    Uint8List rgba,
    int width,
    int height, [
    DocumentType type = DocumentType.identity,
  ]) {
    final (overview, picks) = switch (type) {
      DocumentType.identity => (168, const [0, 2, 4, 6, 8, 10, 11]),
      DocumentType.invoice => (112, List.generate(12, (i) => i)),
    };
    final scale = _longEdge / math.max(width, height);
    final w = math.max(_tile * 4, (width * scale + .5).toInt());
    final h = math.max(_tile * 4, (height * scale + .5).toInt());
    final img = _resize(_dropAlpha(rgba, width * height), width, height, w, h);
    final out = Uint8List(inputSize * inputSize * 3);
    final small = _resize(img, w, h, overview, overview);
    _blit(small, overview, 0, 0, out, 0, 0, overview);

    final gray = _gray(img, w * h);
    final detail = _detailIntegral(gray, w, h);
    final cols = w >= h ? 4 : 3, rows = w >= h ? 3 : 4;
    final tiles = <({int sharpness, int index, int x, int y})>[];
    for (var i = 0; i < 12; i++) {
      final r = i ~/ cols, c = i % cols;
      final (x, y) = _bestPatch(
        detail,
        w,
        h,
        c * w ~/ cols,
        (c + 1) * w ~/ cols,
        r * h ~/ rows,
        (r + 1) * h ~/ rows,
      );
      tiles.add((sharpness: _sharpness(gray, w, x, y), index: i, x: x, y: y));
    }
    tiles.sort(
      (a, b) => a.sharpness != b.sharpness
          ? a.sharpness.compareTo(b.sharpness)
          : a.index.compareTo(b.index),
    );
    var next = 0;
    for (var y = 0; y < inputSize; y += _tile) {
      for (var x = 0; x < inputSize; x += _tile) {
        if (x < overview && y < overview) continue;
        final t = tiles[picks[next++]];
        _blit(img, w, t.x, t.y, out, x, y, _tile);
      }
    }
    return out;
  }

  /// Teachable Machine float models expect RGB scaled to [-1, 1].
  static Float32List normalize(Uint8List rgb) {
    final out = Float32List(rgb.length);
    for (var i = 0; i < rgb.length; i++) {
      out[i] = rgb[i] / 127.5 - 1;
    }
    return out;
  }

  static Uint8List _dropAlpha(Uint8List rgba, int pixels) {
    final rgb = Uint8List(pixels * 3);
    for (var i = 0, s = 0, d = 0; i < pixels; i++, s += 4, d += 3) {
      rgb[d] = rgba[s];
      rgb[d + 1] = rgba[s + 1];
      rgb[d + 2] = rgba[s + 2];
    }
    return rgb;
  }

  static Uint8List _resize(Uint8List src, int sw, int sh, int dw, int dh) {
    final a = sw == dw ? src : _axis(src, sw, dw, sh, 3, sw * 3, 3, dw * 3);
    return sh == dh ? a : _axis(a, sh, dh, dw, dw * 3, 3, dw * 3, 3);
  }

  /// Resamples one axis: area average when shrinking, bilinear when enlarging.
  static Uint8List _axis(
    Uint8List src,
    int sn,
    int dn,
    int lines,
    int sStep,
    int sLine,
    int dStep,
    int dLine,
  ) {
    final dst = Uint8List(dn * lines * 3);
    final ratio = sn / dn;
    for (var d = 0; d < dn; d++) {
      final int first;
      final List<double> weights;
      if (dn < sn) {
        final lo = d * ratio, hi = math.min((d + 1) * ratio, sn.toDouble());
        first = lo.floor();
        final last = math.min(hi.ceil(), sn);
        weights = [
          for (var s = first; s < last; s++)
            (math.min(hi, s + 1.0) - math.max(lo, s.toDouble())) / (hi - lo),
        ];
      } else {
        final p = ((d + .5) * ratio - .5).clamp(0.0, sn - 1.0);
        first = math.min(p.floor(), math.max(0, sn - 2));
        weights = sn == 1 ? [1.0] : [1 - (p - first), p - first];
      }
      final n = weights.length;
      for (var l = 0; l < lines; l++) {
        final s0 = l * sLine + first * sStep, d0 = l * dLine + d * dStep;
        var r = .5, g = .5, b = .5;
        for (var k = 0, s = s0; k < n; k++, s += sStep) {
          final f = weights[k];
          r += src[s] * f;
          g += src[s + 1] * f;
          b += src[s + 2] * f;
        }
        dst[d0] = r.toInt();
        dst[d0 + 1] = g.toInt();
        dst[d0 + 2] = b.toInt();
      }
    }
    return dst;
  }

  static Uint8List _gray(Uint8List img, int pixels) {
    final gray = Uint8List(pixels);
    for (var i = 0, p = 0; i < gray.length; i++, p += 3) {
      gray[i] = (img[p] * 299 + img[p + 1] * 587 + img[p + 2] * 114) ~/ 1000;
    }
    return gray;
  }

  /// Laplacian variance (scaled by n^2, so it stays an integer).
  static int _sharpness(Uint8List gray, int w, int x0, int y0) {
    var n = 0, sum = 0, squares = 0;
    for (var y = y0 + 1; y < y0 + _tile - 1; y++) {
      for (var x = x0 + 1; x < x0 + _tile - 1; x++) {
        final i = y * w + x;
        final v =
            gray[i - w] + gray[i + w] + gray[i - 1] + gray[i + 1] - 4 * gray[i];
        n++;
        sum += v;
        squares += v * v;
      }
    }
    return n * squares - sum * sum;
  }

  static Int32List _detailIntegral(Uint8List gray, int w, int h) {
    final ii = Int32List((w + 1) * (h + 1));
    for (var y = 0; y < h; y++) {
      var row = 0;
      for (var x = 0; x < w; x++) {
        final i = y * w + x;
        if (x + 1 < w) row += (gray[i + 1] - gray[i]).abs();
        if (y + 1 < h) row += (gray[i + w] - gray[i]).abs();
        ii[(y + 1) * (w + 1) + x + 1] = ii[y * (w + 1) + x + 1] + row;
      }
    }
    return ii;
  }

  static (int, int) _bestPatch(
    Int32List ii,
    int w,
    int h,
    int x0,
    int x1,
    int y0,
    int y1,
  ) {
    var best = -1, bx = 0, by = 0;
    final s = w + 1;
    for (var yy = y0; yy <= math.max(y0, y1 - _tile); yy += _step) {
      final y = math.min(yy, h - _tile);
      for (var xx = x0; xx <= math.max(x0, x1 - _tile); xx += _step) {
        final x = math.min(xx, w - _tile);
        final e =
            ii[(y + _tile) * s + x + _tile] -
            ii[y * s + x + _tile] -
            ii[(y + _tile) * s + x] +
            ii[y * s + x];
        if (e > best) {
          best = e;
          bx = x;
          by = y;
        }
      }
    }
    return (bx, by);
  }

  static void _blit(
    Uint8List src,
    int sw,
    int sx,
    int sy,
    Uint8List dst,
    int dx,
    int dy,
    int size,
  ) {
    for (var y = 0; y < size; y++) {
      final s = ((sy + y) * sw + sx) * 3;
      dst.setRange(
        ((dy + y) * inputSize + dx) * 3,
        ((dy + y) * inputSize + dx + size) * 3,
        src,
        s,
      );
    }
  }
}
