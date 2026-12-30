Future<void> exportBytes({required String name, required String mimeType, required List<int> bytes}) async {
  throw UnsupportedError('File export is available only in a browser.');
}

String? get preferredWebAudioRecordingMimeType => null;

Future<void> exportWebRecording({
  required String name,
  required String mimeType,
  required List<dynamic> chunks,
}) async {
  throw UnsupportedError('Browser recording export is available only in a browser.');
}
