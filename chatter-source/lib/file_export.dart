import 'file_export_stub.dart'
    if (dart.library.html) 'file_export_web.dart' as platform;

Future<void> exportBytes({required String name, required String mimeType, required List<int> bytes}) =>
    platform.exportBytes(name: name, mimeType: mimeType, bytes: bytes);

Future<void> exportWebRecording({
  required String name,
  required String mimeType,
  required List<dynamic> chunks,
}) => platform.exportWebRecording(name: name, mimeType: mimeType, chunks: chunks);

String? get preferredWebAudioRecordingMimeType => platform.preferredWebAudioRecordingMimeType;
