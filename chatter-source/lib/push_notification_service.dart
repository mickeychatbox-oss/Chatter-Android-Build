import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_callkit_incoming/entities/entities.dart';
import 'package:flutter_callkit_incoming/flutter_callkit_incoming.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'mickey_notification_sound.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'offline_delivery_service.dart';

GlobalKey<ScaffoldMessengerState>? chatterScaffoldMessengerKey;
final GlobalKey<NavigatorState> chatterNavigatorKey = GlobalKey<NavigatorState>();
Future<void> Function()? chatterOnMessageNotification;
bool Function(String?)? chatterIsConversationVisible;

final Set<String> _shownIncomingCallRooms = {};
final Set<String> _showingIncomingCallRooms = {};

Future<void> showChatterIncomingCall(Map<String, dynamic> data) => _showIncomingCall(data);

Future<void> _showIncomingCall(Map<String, dynamic> data) async {
  if (kIsWeb) return;
  final roomId = data['room_id']?.toString() ?? '';
  if (roomId.isEmpty || _shownIncomingCallRooms.contains(roomId) || !_showingIncomingCallRooms.add(roomId)) return;
  final mediaType = data['media_type']?.toString() == 'video' ? 'video' : 'audio';
  final callerName = data['caller_name']?.toString().trim();
  final params = CallKitParams(
    id: roomId,
    nameCaller: callerName == null || callerName.isEmpty ? 'Mickey Chatbox contact' : callerName,
    appName: 'Mickey Chatbox',
    handle: 'Mickey Chatbox',
    type: mediaType == 'video' ? 1 : 0,
    duration: 45000,
    extra: <String, dynamic>{
      'room_id': roomId,
      'caller_id': data['caller_id']?.toString() ?? '',
      'media_type': mediaType,
    },
    missedCallNotification: const NotificationParams(
      showNotification: true,
      isShowCallback: false,
      subtitle: 'Missed call',
    ),
    android: const AndroidParams(
      isCustomNotification: true,
      isShowLogo: false,
      ringtonePath: 'mickey',
      backgroundColor: '#171923',
      actionColor: '#4F46E5',
      textColor: '#FFFFFF',
      incomingCallNotificationChannelName: 'Incoming calls',
      missedCallNotificationChannelName: 'Missed calls',
      isShowCallID: false,
      isShowFullLockedScreen: true,
      isFullScreen: true,
      textAccept: 'Answer',
      textDecline: 'Decline',
    ),
    ios: const IOSParams(
      handleType: 'generic',
      supportsVideo: true,
      maximumCallGroups: 1,
      maximumCallsPerCallGroup: 1,
      audioSessionMode: 'voiceChat',
      audioSessionActive: true,
      supportsDTMF: false,
      supportsHolding: false,
      supportsGrouping: false,
      supportsUngrouping: false,
    ),
  );
  try {
    await FlutterCallkitIncoming.showCallkitIncoming(params);
    _shownIncomingCallRooms.add(roomId);
  } catch (error, stack) {
    debugPrint('Could not display incoming call notification: $error\\n$stack');
    rethrow;
  } finally {
    _showingIncomingCallRooms.remove(roomId);
  }
}

@pragma('vm:entry-point')
Future<void> chatterFirebaseBackgroundHandler(RemoteMessage message) async {
  WidgetsFlutterBinding.ensureInitialized();
  if (Firebase.apps.isEmpty) await Firebase.initializeApp();
  if (message.data['type'] == 'incoming_call') {
    await _showIncomingCall(Map<String, dynamic>.from(message.data));
  }
}

/// Android push lifecycle. The server sends generic notification text only;
/// this client never places message bodies or contact names in push payloads.
class PushNotificationService {
  PushNotificationService._();

  static final PushNotificationService instance = PushNotificationService._();

  StreamSubscription<RemoteMessage>? _foregroundSubscription;
  StreamSubscription<RemoteMessage>? _openedSubscription;
  StreamSubscription<String>? _tokenSubscription;
  StreamSubscription<AuthState>? _authSubscription;
  final FlutterLocalNotificationsPlugin _localNotifications = FlutterLocalNotificationsPlugin();
  bool _initialized = false;
  bool _registrationInProgress = false;

  bool get isAvailable => _initialized && Firebase.apps.isNotEmpty;

  Future<void> initialize() async {
    if (_initialized || Firebase.apps.isEmpty) return;
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      try {
        await _localNotifications.initialize(
          const InitializationSettings(
            android: AndroidInitializationSettings('@mipmap/ic_launcher'),
          ),
        );
        final androidNotifications = _localNotifications
            .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
        await androidNotifications?.createNotificationChannel(
          const AndroidNotificationChannel(
            'mickey_messages_v1',
            'Messages',
            description: 'New Mickey Chatbox messages',
            importance: Importance.high,
            playSound: true,
            sound: RawResourceAndroidNotificationSound('mickey'),
            enableVibration: true,
          ),
        );
        await androidNotifications?.createNotificationChannel(
          const AndroidNotificationChannel(
            'mickey_calls_v1',
            'Incoming calls',
            description: 'Incoming Mickey Chatbox calls',
            importance: Importance.max,
            playSound: true,
            sound: RawResourceAndroidNotificationSound('mickey'),
            enableVibration: true,
          ),
        );
      } catch (error) {
        debugPrint('Could not create Mickey message notification channel: $error');
      }
    }
    FirebaseMessaging.onBackgroundMessage(chatterFirebaseBackgroundHandler);
    _foregroundSubscription ??= FirebaseMessaging.onMessage.listen((message) {
      if (message.data['type'] == 'incoming_call') {
        unawaited(MickeyNotificationSound.play());
        unawaited(_showIncomingCall(Map<String, dynamic>.from(message.data)));
        return;
      }
      if (message.data['type'] == 'new_message') {
        unawaited(MickeyNotificationSound.play());
        unawaited(chatterOnMessageNotification?.call() ?? Future<void>.value());
        final senderId = message.data['sender_id'];
        if (!(chatterIsConversationVisible?.call(senderId) ?? false)) {
          chatterScaffoldMessengerKey?.currentState?.showSnackBar(
            const SnackBar(content: Text('You have a new message.')),
          );
        }
        return;
      }
      chatterScaffoldMessengerKey?.currentState?.showSnackBar(
        const SnackBar(content: Text('You have a new message.')),
      );
    });
    _openedSubscription ??= FirebaseMessaging.onMessageOpenedApp.listen((message) {
      if (message.data['type'] == 'incoming_call') {
        unawaited(_showIncomingCall(Map<String, dynamic>.from(message.data)));
      } else if (message.data['type'] == 'new_message') {
        unawaited(chatterOnMessageNotification?.call() ?? Future<void>.value());
      }
    });
    unawaited(FirebaseMessaging.instance.getInitialMessage().then((message) {
      if (message?.data['type'] == 'incoming_call') {
        return _showIncomingCall(Map<String, dynamic>.from(message!.data));
      }
      if (message?.data['type'] == 'new_message') {
        return chatterOnMessageNotification?.call() ?? Future<void>.value();
      }
    }));
    _tokenSubscription ??= FirebaseMessaging.instance.onTokenRefresh.listen(
      (token) async {
        if (Supabase.instance.client.auth.currentUser == null) return;
        try {
          await _registerToken(token);
        } catch (error) {
          debugPrint('FCM token refresh registration failed: $error');
        }
      },
    );
    _authSubscription ??= Supabase.instance.client.auth.onAuthStateChange.listen((state) {
      if (state.event == AuthChangeEvent.signedIn ||
          state.event == AuthChangeEvent.tokenRefreshed ||
          state.event == AuthChangeEvent.userUpdated) {
        unawaited(registerForCurrentUser());
      }
    });
    _initialized = true;
    // Covers a session restored from secure storage before the auth screen mounts.
    unawaited(registerForCurrentUser());
  }

  Future<void> registerForCurrentUser() async {
    if (!isAvailable || Supabase.instance.client.auth.currentUser == null || _registrationInProgress) {
      return;
    }
    _registrationInProgress = true;
    try {
      final settings = await FirebaseMessaging.instance.requestPermission(
        alert: true,
        badge: true,
        sound: true,
        provisional: false,
      );
      if (settings.authorizationStatus == AuthorizationStatus.denied) {
        // Remove a previously registered token if the user later disables
        // notifications; otherwise the server treats this device as callable.
        try {
          final existingToken = await FirebaseMessaging.instance.getToken();
          if (existingToken != null && existingToken.isNotEmpty) {
            await OfflineDeliveryService().unregisterPushToken(existingToken);
          }
        } catch (error) {
          debugPrint('Could not revoke push registration after permission denial: $error');
        }
        debugPrint('Push registration skipped: notification permission is denied.');
        return;
      }
      if (settings.authorizationStatus == AuthorizationStatus.notDetermined) {
        debugPrint('Push registration skipped: notification permission was not granted.');
        return;
      }
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        try {
          if (!await FlutterCallkitIncoming.canUseFullScreenIntent()) {
            await FlutterCallkitIncoming.requestFullIntentPermission();
          }
        } catch (_) {
          // Android still receives the standard call notification without full-screen access.
        }
      }
      final token = await FirebaseMessaging.instance.getToken();
      if (token == null || token.isEmpty) return;
      await _registerToken(token);
      debugPrint('FCM push device registration completed.');
    } catch (error, stack) {
      debugPrint('FCM push device registration failed: $error\\n$stack');
    } finally {
      _registrationInProgress = false;
    }
  }

  Future<void> _registerToken(String token) async {
    await OfflineDeliveryService().registerPushToken(
      token: token,
      platform: defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android',
      deviceLabel: defaultTargetPlatform == TargetPlatform.iOS
          ? 'Mickey Chatbox iOS'
          : 'Mickey Chatbox Android',
    );
  }

  Future<void> unregisterForSignOut() async {
    if (!isAvailable || Supabase.instance.client.auth.currentUser == null) {
      return;
    }
    try {
      final token = await FirebaseMessaging.instance.getToken();
      if (token != null && token.isNotEmpty) {
        await OfflineDeliveryService().unregisterPushToken(token);
      }
    } catch (_) {
      // Sign-out must remain possible if token cleanup is offline.
    }
  }
}
