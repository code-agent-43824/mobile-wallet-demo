import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:zxing2/qrcode.dart';

Uint8List monochromeQrPng(String text) => qrPng(
  text,
  (size) => img.Image(width: size, height: size, numChannels: 1),
  (image, dark) => image.getColor(dark ? 0 : 255, 0, 0),
);

/// Draws a QR code of [text] into [image] ([scale] px modules, 4-module quiet
/// zone) and returns it as PNG bytes, the way an image tool would save it.
Uint8List qrPng(
  String text,
  img.Image Function(int size) blank,
  img.Color Function(img.Image image, bool dark) colour, {
  ErrorCorrectionLevel? level,
  int scale = 8,
}) {
  final matrix = Encoder.encode(text, level ?? ErrorCorrectionLevel.m).matrix!;
  const quiet = 4;
  final size = (matrix.width + quiet * 2) * scale;
  final image = blank(size);
  for (var y = 0; y < size; y++) {
    for (var x = 0; x < size; x++) {
      final mx = x ~/ scale - quiet;
      final my = y ~/ scale - quiet;
      final dark =
          mx >= 0 &&
          my >= 0 &&
          mx < matrix.width &&
          my < matrix.height &&
          matrix.get(mx, my) == 1;
      image.setPixel(x, y, colour(image, dark));
    }
  }
  return img.encodePng(image);
}
