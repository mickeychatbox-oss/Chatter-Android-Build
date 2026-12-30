import 'dart:typed_data';

Future<Uint8List> compressVideoPath(String path, int maxBytes) async =>
    throw UnsupportedError('Video compression is not available on this platform.');

Future<Uint8List> compressVideoBytes(
  Uint8List bytes,
  String fileName,
  int maxBytes,
) async =>
    throw UnsupportedError('Video compression is not available on this platform.');
