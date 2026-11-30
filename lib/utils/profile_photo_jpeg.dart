import 'dart:convert';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// JPEG encoding for profile photos. It is a separate library, loaded only when
/// someone picks a photo, so the large image package is not part of the app's first load.
/// Returns the data URL at the first quality that fits [maxChars], or null.
String? encodeSquareJpeg(ByteData rgba, int side, {required String prefix, required int maxChars}) {
  final pixels = img.Image.fromBytes(
    width: side,
    height: side,
    bytes: rgba.buffer,
    bytesOffset: rgba.offsetInBytes,
    numChannels: 4,
    order: img.ChannelOrder.rgba,
  );
  for (final quality in [85, 70, 55]) {
    final encoded = '$prefix${base64Encode(img.encodeJpg(pixels, quality: quality))}';
    if (encoded.length <= maxChars) return encoded;
  }
  return null;
}
