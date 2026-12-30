import 'web_notification_stub.dart'
    if (dart.library.html) 'web_notification_web.dart' as platform;

Future<bool> requestWebNotificationPermission() =>
    platform.requestWebNotificationPermission();

bool get webNotificationsGranted => platform.webNotificationsGranted;

void showWebNotification(String title, String body, {String? tag}) =>
    platform.showWebNotification(title, body, tag: tag);
