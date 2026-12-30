import 'dart:html' as html;
import 'dart:typed_data';

Future<void> exportBytes({required String name, required String mimeType, required List<int> bytes}) async {
  if (bytes.isEmpty) throw ArgumentError('There is no file data to export.');
  final blob = html.Blob([Uint8List.fromList(bytes)], mimeType);
  final url = html.Url.createObjectUrlFromBlob(blob);
  try {
    final anchor = html.AnchorElement(href: url)
      ..download = name.replaceAll(RegExp(r'[\\/\\\\]'), '_')
      ..style.display = 'none';
    html.document.body?.append(anchor);
    anchor.click();
    anchor.remove();
  } finally {
    html.Url.revokeObjectUrl(url);
  }
}

String? get preferredWebAudioRecordingMimeType {
  for (final mime in [
    'audio/webm;codecs=opus',
    'audio/mp4',
    'audio/webm',
  ]) {
    try {
      if (html.MediaRecorder.isTypeSupported(mime)) return mime;
    } catch (_) {}
  }
  return null;
}

Future<void> exportWebRecording({
  required String name,
  required String mimeType,
  required List<dynamic> chunks,
}) async {
  if (chunks.isEmpty) throw ArgumentError('There is no recording data to export.');
  final blob = html.Blob(chunks, mimeType);
  final url = html.Url.createObjectUrlFromBlob(blob);
  try {
    final anchor = html.AnchorElement(href: url)
      ..download = name.replaceAll(RegExp(r'[\\/\\\\]'), '_')
      ..style.display = 'none';
    html.document.body?.append(anchor);
    anchor.click();
    anchor.remove();
  } finally {
    html.Url.revokeObjectUrl(url);
  }
}
