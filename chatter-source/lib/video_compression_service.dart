import 'dart:typed_data';

import 'video_compression_stub.dart'
    if (dart.library.io) 'video_compression_native.dart'
    if (dart.library.html) 'video_compression_web.dart' as platform;

const int videoUploadLimitBytes = 25 * 1024 * 1024;

Future<Uint8List> compressVideoPath(String path) =>
    platform.compressVideoPath(path, videoUploadLimitBytes);

Future<Uint8List> compressVideoBytes(Uint8List bytes, String fileName) =>
    platform.compressVideoBytes(bytes, fileName, videoUploadLimitBytes);
