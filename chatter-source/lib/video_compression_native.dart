import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';
import 'package:video_compress_next/video_compress_next.dart';
import 'package:video_player/video_player.dart';

Future<Uint8List> compressVideoPath(String path, int maxBytes) async {
  final source = File(path);
  if (!await source.exists()) throw StateError('Compression failed.');
  final sourceSize = await source.length();
  if (sourceSize <= maxBytes) return source.readAsBytes();

  final controller = VideoPlayerController.file(source);
  Duration duration;
  try {
    await controller.initialize();
    duration = controller.value.duration;
  } finally {
    await controller.dispose();
  }
  if (duration.inMilliseconds <= 0) throw StateError('Compression failed.');

  // Reserve bandwidth for AAC audio and container overhead. Re-encode with
  // audio enabled on every pass; never modify or delete the source file.
  final seconds = duration.inMilliseconds / 1000.0;
  final totalTarget = (maxBytes * 8 / seconds * 0.82).floor();
  var videoBitrate = (totalTarget - 128000).clamp(48000, 4000000).toInt();
  const shortSides = <int>[720, 540, 480, 360];

  for (var attempt = 0; attempt < shortSides.length; attempt++) {
    final task = VideoCompressor.compress(
      path,
      options: CompressOptions(
        maxShortSide: shortSides[attempt],
        maxFrameRate: 24,
        videoBitrate: videoBitrate,
        includeAudio: true,
        codec: VideoCodec.h264,
        deleteOrigin: false,
      ),
    );
    final result = await task.result;
    final output = File(result.path);
    if (!await output.exists()) throw StateError('Compression failed.');
    final actualSize = await output.length();
    if (actualSize > 0 && actualSize < maxBytes) {
      return output.readAsBytes();
    }
    if (await output.exists() && output.path != source.path) {
      await output.delete();
    }
    videoBitrate = (videoBitrate * 0.58).round().clamp(32000, 4000000).toInt();
  }
  throw StateError('Compression failed.');
}

Future<Uint8List> compressVideoBytes(
  Uint8List bytes,
  String fileName,
  int maxBytes,
) async {
  final directory = await getTemporaryDirectory();
  final safeName = fileName.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
  final source = File('${directory.path}/mickey-original-${DateTime.now().microsecondsSinceEpoch}-$safeName');
  try {
    await source.writeAsBytes(bytes, flush: true);
    return await compressVideoPath(source.path, maxBytes);
  } finally {
    if (await source.exists()) await source.delete();
  }
}
