import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

typedef RgbaImage = ({Uint8List rgba, int width, int height});

/// Decodes with the platform codec (EXIF rotation applied), shrinking images
/// whose long edge exceeds [maxEdge].
Future<RgbaImage> decodeRgba(Uint8List encoded, int maxEdge) async {
  ui.Codec? codec;
  ui.Image? image;
  try {
    final buffer = await ui.ImmutableBuffer.fromUint8List(encoded);
    codec = await ui.instantiateImageCodecWithSize(
      buffer,
      getTargetSize: (w, h) {
        final s = maxEdge / math.max(w, h);
        return s >= 1
            ? const ui.TargetImageSize()
            : ui.TargetImageSize(
                width: math.max(1, (w * s).round()),
                height: math.max(1, (h * s).round()),
              );
      },
    );
    image = (await codec.getNextFrame()).image;
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) throw StateError('No pixel data');
    return (
      rgba: data.buffer.asUint8List(),
      width: image.width,
      height: image.height,
    );
  } finally {
    image?.dispose();
    codec?.dispose();
  }
}
