import 'package:audioplayers/audioplayers.dart';

/// One compact three-note Mickey chime shared by foreground notifications.
class MickeyNotificationSound {
  MickeyNotificationSound._();

  static final AudioPlayer _player = AudioPlayer();

  static Future<void> play() async {
    try {
      await _player.stop();
      await _player.play(
        AssetSource('sounds/mickey.wav'),
        volume: 0.72,
      );
    } catch (_) {
      // Sound playback is optional and must never interrupt message delivery.
    }
  }
}
