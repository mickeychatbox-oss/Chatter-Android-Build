import 'dart:html' as html;

Future<bool> requestWebNotificationPermission() async {
  try {
    if (html.Notification.permission == 'granted') return true;
    return await html.Notification.requestPermission() == 'granted';
  } catch (_) {
    return false;
  }
}

bool get webNotificationsGranted {
  try {
    return html.Notification.permission == 'granted';
  } catch (_) {
    return false;
  }
}

void showWebNotification(String title, String body, {String? tag}) {
  try {
    if (!webNotificationsGranted || html.document.visibilityState == 'visible') return;
    html.Notification(title, body: body, tag: tag);
  } catch (_) {
    // Browser notifications are optional and must not interrupt message delivery.
  }
}
