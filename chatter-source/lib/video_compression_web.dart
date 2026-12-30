import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';
import 'dart:html' as html;

import 'package:flutter/services.dart';

@JS('mickeyVideoCompression.compress')
external JSPromise<JSUint8Array> _compressVideo(
  JSUint8Array bytes,
  int maxBytes,
  String fileName,
);

Future<void>? _engineLoaded;

Future<void> _ensureEngineLoaded() {
  return _engineLoaded ??= _loadEngine().catchError((Object error) {
    _engineLoaded = null;
    throw error;
  });
}

Future<void> _loadEngine() async {
  final source = await rootBundle.loadString('assets/mickey_video_compression.js');
  final blob = html.Blob(<Object>[source], 'text/javascript');
  final url = html.Url.createObjectUrlFromBlob(blob);
  final script = html.ScriptElement()
    ..type = 'text/javascript'
    ..src = url;
  try {
    final loaded = script.onLoad.first.then<void>((_) {});
    final failed = script.onError.first.then<void>((_) {
      throw StateError('Video compression engine could not be loaded.');
    });
    html.document.head!.append(script);
    await Future.any<void>(<Future<void>>[loaded, failed]);
  } finally {
    html.Url.revokeObjectUrl(url);
  }
}

Future<Uint8List> compressVideoPath(String path, int maxBytes) async =>
    throw UnsupportedError('Video compression requires browser file bytes.');

Future<Uint8List> compressVideoBytes(
  Uint8List bytes,
  String fileName,
  int maxBytes,
) async {
  await _ensureEngineLoaded();
  final compressed = await _compressVideo(bytes.toJS, maxBytes, fileName).toDart;
  return compressed.toDart;
}
