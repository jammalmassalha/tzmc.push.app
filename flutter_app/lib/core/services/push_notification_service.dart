/// Push notification service for FCM/APNs.
///
/// Handles device token registration, notification display,
/// and push recovery pull logic to handle truncated payloads.
/// On web, push notifications are handled via the existing web-push system.
///
/// **PHASE 5: Multi-Trigger Sync Integration**
///
/// This service implements one of four message sync triggers in the reliability architecture:
/// 1. **FCM Notification** (this file) — triggers applyIncomingFromPushPayload()
/// 2. **App Lifecycle** (chat_shell_screen.dart) — triggers recoverMissedMessages(force: true)
/// 3. **WebSocket Reconnection** (realtime_transport_service.dart) — triggers drainQueue()
/// 4. **Network Restoration** (realtime_transport_service.dart) — triggers drainQueue()
///
/// See FLUTTER_IMPLEMENTATION_GUIDE.md and RELIABILITY_ARCHITECTURE.md for architecture details.
library;

import 'dart:async';
import 'dart:convert';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

// Conditional shims isolate the positional-arg initialize/show calls from
// dart2js type-checking.  flutter_local_notifications 19.x has no web
// platform entry; Flutter 3.38+ generates a zero-arg web stub that conflicts
// at compile time with the real API.  The stubs are no-ops because the
// service-worker handles web push.
import '_notif_shim_stub.dart' if (dart.library.io) '_notif_shim_native.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../features/auth/presentation/auth_state.dart';
import '../../features/chat/presentation/message_screen.dart';
import '../../firebase_options.dart';
import '../api/chat_api_service.dart';
import '../database/chat_database.dart';
import '../models/chat_models.dart'
    show ChatMessage, Contact, DeliveryStatus, MessageDirection, isSameUser;
import '../navigation/root_navigator.dart';
import '../services/chat_store_service.dart';
import 'client_event_telemetry.dart';

// SharedPreferences key used to remember that we've already nagged the user
// to re-enable notifications from the system Settings screen, so we don't
// show the "go to settings" dialog every time the app starts.
const String _kPushSettingsNagShownKey = 'push_settings_nag_shown_v1';

// Group key used to cluster all chat/helpdesk notifications into a single
// collapsed group on Android and as the iOS thread identifier.
const String _kNotificationGroupKey = 'com.tzmc.chat_group';

// Fixed notification ID for the Android group summary. Must not collide with
// the IDs used for individual messages (message.hashCode, which is non-zero
// in practice). Using 0 keeps it well separated.
const int _kGroupSummaryNotificationId = 0;

// APNs can take a short time to hand firebase_messaging its native token
// immediately after the user grants notification permission on iOS. Wait up
// to 20 seconds because production devices have reported five seconds was not
// enough on first launch after granting permission.
const int _kAPNSTokenMaxAttempts = 20;
const Duration _kAPNSTokenRetryDelay = Duration(seconds: 1);
const int _kTokenRegistrationMaxAttempts = 12;
const Duration _kTokenRegistrationRetryDelay = Duration(seconds: 5);
// Must match AppDelegate.swift's FlutterMethodChannel name.
const String _kPushRegistrationChannelName = 'flutter_push_registration';
const Duration _kNativeRegistrationTimeout = Duration(seconds: 10);

// Platform detection helper
bool get _isNativePlatform {
  if (kIsWeb) return false;
  // On native platforms, check if we're on mobile
  return true;
}

bool _isPermissionBlockedError(FirebaseException error) {
  final plugin = error.plugin.toLowerCase();
  final code = error.code.toLowerCase();
  return plugin == 'firebase_messaging' && code == 'permission-blocked';
}

// Platform-specific helpers (only used on native)
String _getPlatformName() {
  if (kIsWeb) return 'web';
  // Use defaultTargetPlatform which works cross-platform
  switch (defaultTargetPlatform) {
    case TargetPlatform.iOS:
      return 'ios';
    case TargetPlatform.android:
      return 'android';
    case TargetPlatform.macOS:
      return 'macos';
    case TargetPlatform.windows:
      return 'windows';
    case TargetPlatform.linux:
      return 'linux';
    default:
      return 'unknown';
  }
}

bool _isIOSPlatform() {
  if (kIsWeb) return false;
  return defaultTargetPlatform == TargetPlatform.iOS;
}

bool _isAndroidPlatform() {
  if (kIsWeb) return false;
  return defaultTargetPlatform == TargetPlatform.android;
}

// ---------------------------------------------------------------------------
// Push Notification Service
// ---------------------------------------------------------------------------

class PushNotificationService {
  final ChatApiService _api;
  final Ref _ref;
  late final MethodChannel _pushRegistrationChannel = const MethodChannel(
    _kPushRegistrationChannelName,
  );

  FirebaseMessaging? _messaging;
  FlutterLocalNotificationsPlugin? _localNotifications;
  String? _deviceToken;
  String? _registeredForUser;
  // Token fetched from FCM but deferred because [currentUserProvider] was
  // null at the time. Replayed by [registerPendingTokenForUser] once auth
  // completes, so Android devices that init push before auth still get
  // their token registered with the backend.
  String? _pendingToken;
  Timer? _tokenRegistrationRetryTimer;
  int _tokenRegistrationRetryAttempt = 0;
  // Single-flight guard: prevents two concurrent _getAndRegisterToken() calls
  // from spawning interleaved APNs polling loops.
  bool _getAndRegisterTokenInProgress = false;
  // Set once [initialize] has run so repeated calls don't re-subscribe the
  // FCM listeners.
  bool _initialized = false;

  /// Chat route captured before authentication and the root navigator are
  /// ready. Kept at class level because a cold-start notification can arrive
  /// before the service has finished initializing.
  static String? _pendingRouteChatId;
  bool _launchRoutingInFlight = false;
  StreamSubscription? _tokenRefreshSubscription;
  StreamSubscription? _messageSubscription;

  PushNotificationService(this._api, this._ref);

  /// Initialize push notifications.
  ///
  /// Sets up Firebase, the local notifications plugin, FCM listeners, and
  /// the background-launch handler. **Does not** trigger the OS permission
  /// prompt — call [ensurePermissionAndRegister] from the UI layer once a
  /// [BuildContext] is available so we can show a Hebrew rationale dialog
  /// before the system dialog appears (and a "open settings" fallback if
  /// the user has previously denied the permission).
  Future<void> initialize() async {
    // Idempotency guard: initialize() may be invoked both by the AI
    // initialization screen (right after OTP login) and by ChatShellScreen on
    // mount. Re-running it would duplicate the FCM listeners.
    if (_initialized) return;
    _initialized = true;
    try {
      // Firebase is initialized in main() with platform-specific
      // [DefaultFirebaseOptions]. Re-calling initializeApp here is safe
      // (it returns the existing app) but isn't required.
      _messaging = FirebaseMessaging.instance;

      // Initialize local notifications for foreground display on native
      // platforms only. The plugin has no web implementation; on web, the
      // browser's own notification API handles foreground display via the
      // `firebase-messaging-sw.js` service worker.
      if (!kIsWeb) {
        if (_isAndroidPlatform()) {
          // Local notification setup is only the foreground presentation
          // layer. Never let a plugin/channel/icon failure abort Firebase
          // Messaging listeners or token registration.
          try {
            _localNotifications = FlutterLocalNotificationsPlugin();
            await _initializeLocalNotifications();
          } catch (e, st) {
            _localNotifications = null;
            debugPrint(
              '[PushNotificationService] Android local notifications setup '
              'failed; continuing with FCM: $e\n$st',
            );
          }
        }

        // Let Firebase/APNs present iOS foreground notifications. The local
        // notifications plugin is used for Android foreground display only;
        // presenting through both paths can cause iOS to dismiss the entry.
        if (_isIOSPlatform()) {
          await _messaging!.setForegroundNotificationPresentationOptions(
            alert: true,
            badge: true,
            sound: true,
          );
        }
      }

      // Subscribe to token refresh BEFORE starting the initial registration
      // flow. The APNs-to-FCM handshake can complete at any point during the
      // polling window; if the listener isn't set up yet, the onTokenRefresh
      // event is silently dropped and no token ever gets registered.
      _tokenRefreshSubscription = _messaging!.onTokenRefresh.listen(
        _onTokenRefresh,
        onError: (Object err) {
          debugPrint('[PushNotificationService] onTokenRefresh error: $err');
          _logIOSRegistrationStep(
            'ios_fcm_token_refresh_error',
            'error',
            message: err.toString(),
          );
        },
      );

      // Install listeners before token lookup. Token/APNs setup can be slow or
      // fail transiently; foreground and tap events must not be missed while
      // that work is in progress.
      _messageSubscription = FirebaseMessaging.onMessage.listen(_onMessage);
      FirebaseMessaging.onMessageOpenedApp.listen(_onMessageOpenedApp);

      // If the user has already granted (or provisionally granted)
      // notification permission in a previous session, register the device
      // token now without showing any dialog. The OS prompt is handled
      // separately by [ensurePermissionAndRegister].
      final settings = await _messaging!.getNotificationSettings();
      var androidPermissionGranted = false;
      if (_isAndroidPlatform()) {
        try {
          final permissionStatus = await Permission.notification.status;
          androidPermissionGranted =
              permissionStatus.isGranted || permissionStatus.isLimited;
        } catch (e) {
          debugPrint(
            '[PushNotificationService] Android notification permission '
            'status check failed: $e',
          );
        }
      }
      if (_isAuthorized(settings.authorizationStatus) || androidPermissionGranted) {
        await _getAndRegisterToken();
      }

      // Check if app was opened from a terminated state notification
      final initialMessage = await _messaging!.getInitialMessage();
      if (initialMessage != null) {
        debugPrint(
          '[PUSH-ROUTING] getInitialMessage caught payload: ${initialMessage.data}',
        );
        // Process it exactly like a background notification so it uses the pending route system
        _onMessageOpenedApp(initialMessage);
      }

      // Check if app was opened from an Android local notification while
      // completely terminated. FCM getInitialMessage() does not cover these.
      if (!kIsWeb && _isAndroidPlatform() && _localNotifications != null) {
        final launchDetails =
            await _localNotifications!.getNotificationAppLaunchDetails();
        if (launchDetails?.didNotificationLaunchApp == true) {
          final payload = launchDetails?.notificationResponse?.payload;
          if (payload != null && !payload.startsWith('helpdesk:')) {
            final chatId = _chatIdFromNotificationPayload(payload);
            if (chatId.isNotEmpty) _pendingRouteChatId = chatId;
          }
        }
      }

      // Initialization may finish after the first authenticated frame. Retry
      // from a frame callback so a terminated-state tap is not lost when the
      // initial route was read before the navigator was mounted.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(completeLaunchRouting());
      });

      debugPrint('[PushNotificationService] Initialized successfully');
    } catch (e) {
      // Allow a later call to retry a failed initialization.
      _initialized = false;
      debugPrint('[PushNotificationService] Initialization error: $e');
    }
  }

  /// Ask the user — with a Hebrew rationale dialog — to allow push
  /// notifications, then register the FCM device token on success.
  ///
  /// Behavior by current authorization status:
  ///   * `authorized` / `provisional` → just (re)register the token.
  ///   * `notDetermined` → show an in-app rationale dialog and, if the user
  ///     accepts, trigger the OS permission prompt.
  ///   * `denied` → show a one-time "open Settings" dialog (gated by a
  ///     [SharedPreferences] flag so we don't nag on every launch).
  ///
  /// Safe to call multiple times; safe to call on web (no-op). The
  /// [context] is used only to host dialogs and is captured before any
  /// `await`, so callers should pass a context that belongs to a mounted
  /// widget.
  Future<void> ensurePermissionAndRegister(BuildContext context) async {
    try {
      // iOS must trigger Apple's UNUserNotificationCenter authorization prompt.
      // Once that prompt has been requested, iOS adds the Notifications entry to
      // the app's Settings page. Keep Android on permission_handler below
      // because firebase_messaging's `getNotificationSettings()` is unreliable
      // there (it reports denied before the runtime permission is requested).
      if (_isIOSPlatform()) {
        await _ensureIOSPermissionViaFirebaseMessaging(context);
        return;
      }

      if (_isAndroidPlatform()) {
        await _ensurePermissionViaPermissionHandler(context);
        return;
      }

      // Web path — Firebase Messaging is required for browser push.
      if (_messaging == null) {
        debugPrint(
          '[PushNotificationService] FirebaseMessaging not available on web — '
          'check Firebase JS SDK config / firebase_options.',
        );
        return;
      }

      NotificationSettings settings;
      try {
        settings = await _messaging!.getNotificationSettings();
      } catch (e) {
        debugPrint(
          '[PushNotificationService] getNotificationSettings error: $e',
        );
        return;
      }

      final status = settings.authorizationStatus;
      if (_isAuthorized(status)) {
        // User previously granted permission — clear any stale "open
        // settings" nag flag so we'll prompt again if they later revoke
        // and re-deny on a future install.
        await _clearSettingsNagFlag();
        await _getAndRegisterToken();
        return;
      }

      if (status == AuthorizationStatus.notDetermined) {
        if (!context.mounted) return;
        final accepted = await _showRationaleDialog(context);
        if (accepted != true) return;
        await _requestPermissionAndRegister();
        return;
      }

      // status == denied
      await _maybeShowOpenSettingsDialog(context);
    } catch (e) {
      debugPrint(
        '[PushNotificationService] Suppressed permission/token init error: $e',
      );
    }
  }

  /// iOS permission flow.
  ///
  /// Uses Firebase Messaging directly so the native iOS notification
  /// authorization prompt is shown. The app-level Notifications Settings row
  /// only appears after this authorization request has been made.
  Future<void> _ensureIOSPermissionViaFirebaseMessaging(
    BuildContext context,
  ) async {
    if (_messaging == null) {
      debugPrint(
        '[PushNotificationService] FirebaseMessaging not available on iOS — '
        'check Firebase initialization / firebase_options.',
      );
      return;
    }

    NotificationSettings settings;
    try {
      settings = await _messaging!.getNotificationSettings();
    } catch (e) {
      debugPrint('[PushNotificationService] getNotificationSettings error: $e');
      return;
    }

    final status = settings.authorizationStatus;
    if (_isAuthorized(status)) {
      await _clearSettingsNagFlag();
      await _getAndRegisterToken();
      return;
    }

    if (status == AuthorizationStatus.notDetermined) {
      if (!context.mounted) return;
      final accepted = await _showRationaleDialog(context);
      if (accepted != true) return;
      await _requestPermissionAndRegister();
      return;
    }

    if (!context.mounted) return;
    await _maybeShowOpenSettingsDialog(context);
  }

  /// Android permission flow.
  ///
  /// `permission_handler` correctly distinguishes `denied` (never asked, or
  /// asked once and dismissed) from `permanentlyDenied` (the user picked
  /// "Don't allow" twice on Android 13+), which
  /// `firebase_messaging.getNotificationSettings()` does not.
  /// We use it to gate when we show the OS dialog vs. the "open Settings"
  /// rationale.
  ///
  /// On grant, we still call `FirebaseMessaging.requestPermission()` so the
  /// FCM authorization status is in sync, and then fetch & register the
  /// device token with the backend.
  Future<void> _ensurePermissionViaPermissionHandler(
    BuildContext context,
  ) async {
    PermissionStatus status;
    try {
      status = await Permission.notification.status;
    } catch (e) {
      debugPrint(
        '[PushNotificationService] permission_handler status error: $e',
      );
      return;
    }

    if (status.isGranted || status.isLimited) {
      await _clearSettingsNagFlag();
      // Already granted in a previous session — make sure the FCM token
      // is registered with the backend.
      if (_messaging != null) {
        await _getAndRegisterToken();
      }
      return;
    }

    if (status.isPermanentlyDenied) {
      if (!context.mounted) return;
      await _maybeShowOpenSettingsDialog(context);
      return;
    }

    // denied or restricted → show in-app rationale, then trigger OS prompt.
    if (!context.mounted) return;
    final accepted = await _showRationaleDialog(context);
    if (accepted != true) return;

    PermissionStatus result;
    try {
      result = await Permission.notification.request();
      debugPrint(
        '[PushNotificationService] permission_handler result: $result',
      );
    } catch (e) {
      debugPrint(
        '[PushNotificationService] permission_handler request error: $e',
      );
      return;
    }

    if (result.isGranted || result.isLimited) {
      await _clearSettingsNagFlag();
      // Android's Firebase authorization status can remain stale/denied even
      // after POST_NOTIFICATIONS is granted. The OS permission is authoritative
      // on Android, so fetch/register the token directly instead of gating it
      // on Firebase's status response.
      if (_messaging != null) {
        await _getAndRegisterToken();
      }
      return;
    }

    if (result.isPermanentlyDenied && context.mounted) {
      await _maybeShowOpenSettingsDialog(context);
    }
  }

  /// Whether the given [AuthorizationStatus] means notifications are
  /// effectively allowed (full grant or iOS provisional grant).
  bool _isAuthorized(AuthorizationStatus status) {
    return status == AuthorizationStatus.authorized ||
        status == AuthorizationStatus.provisional;
  }

  /// Show the Hebrew RTL rationale dialog. Returns true if the user
  /// accepted (and we should trigger the OS prompt), false otherwise.
  Future<bool?> _showRationaleDialog(BuildContext context) {
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('הפעלת התראות'),
          content: const Text(
            'כדי לקבל הודעות צ\'אט, עדכוני קריאות שירות והסעות בזמן אמת, '
            'יש לאפשר לאפליקציה לשלוח לך התראות.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('לא עכשיו'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('אפשר התראות'),
            ),
          ],
        ),
      ),
    );
  }

  /// Show — at most once per install — a dialog inviting the user to
  /// re-enable notifications from the system Settings screen.
  Future<void> _maybeShowOpenSettingsDialog(BuildContext context) async {
    SharedPreferences prefs;
    try {
      prefs = await SharedPreferences.getInstance();
    } catch (e) {
      debugPrint('[PushNotificationService] SharedPreferences error: $e');
      return;
    }
    if (prefs.getBool(_kPushSettingsNagShownKey) == true) return;
    if (!context.mounted) return;

    final openSettings = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('ההתראות מושבתות'),
          content: const Text(
            'התראות חסומות עבור האפליקציה, ולכן לא תקבל הודעות חדשות. '
            'ניתן להפעיל אותן מחדש דרך הגדרות המערכת.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('לא עכשיו'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('פתח הגדרות'),
            ),
          ],
        ),
      ),
    );

    // Persist regardless of the choice — we don't want to nag on every
    // launch even if the user dismissed without opening Settings.
    await prefs.setBool(_kPushSettingsNagShownKey, true);

    if (openSettings == true) {
      try {
        await openAppSettings();
      } catch (e) {
        debugPrint('[PushNotificationService] openAppSettings error: $e');
      }
    }
  }

  /// Trigger the OS permission prompt and, on success, register the FCM
  /// device token with the backend.
  Future<void> _requestPermissionAndRegister() async {
    _logIOSRegistrationStep(
      'ios_permission_request_start',
      'start',
      message: 'Requesting iOS notification permission',
    );
    try {
      final settings = await _messaging!.requestPermission(
        alert: true,
        badge: true,
        sound: true,
        provisional: false,
      );
      final authorizationStatus = settings.authorizationStatus;
      debugPrint(
        '[PushNotificationService] Permission status: $authorizationStatus',
      );
      _logIOSRegistrationStep(
        'ios_permission_request_result',
        _isAuthorized(authorizationStatus) ? 'success' : 'denied',
        message: 'Permission status: $authorizationStatus',
        fullResponse: jsonEncode({
          'authorizationStatus': authorizationStatus.name,
          'alert': settings.alert.name,
          'badge': settings.badge.name,
          'sound': settings.sound.name,
        }),
      );
      if (_isAuthorized(authorizationStatus)) {
        await _getAndRegisterToken();
      }
    } on FirebaseException catch (e) {
      final detail =
          'Firebase error ${e.plugin}/${e.code}: ${e.message ?? e.toString()}';
      debugPrint(
        '[PushNotificationService] requestPermission FirebaseException: $detail',
      );
      _logIOSRegistrationStep(
        'ios_permission_firebase_error',
        'error',
        message: detail,
        fullResponse: jsonEncode({
          'plugin': e.plugin,
          'code': e.code,
          'message': e.message ?? e.toString(),
        }),
      );
    } catch (e) {
      debugPrint('[PushNotificationService] requestPermission error: $e');
      _logIOSRegistrationStep(
        'ios_permission_request_error',
        'error',
        message: e.toString(),
      );
    }
  }

  Future<void> _initializeLocalNotifications() async {
    const androidSettings = AndroidInitializationSettings(
      '@drawable/ic_notification',
    );
    const iosSettings = DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
    );

    const initSettings = InitializationSettings(
      android: androidSettings,
      iOS: iosSettings,
    );

    await callInitialize(
      _localNotifications!,
      initSettings,
      onTapped: _onNotificationTapped,
    );

    // Pre-create the notification channel with IMPORTANCE_HIGH on Android 8+
    // (API 26+). FCM background notifications reference this channel ID
    // ('chat_messages') from the manifest meta-data. If the channel doesn't
    // exist yet when the first FCM notification arrives, Android creates it
    // with default importance, which can delay or suppress heads-up banners.
    // Creating it explicitly here — before any notification arrives — ensures
    // that all FCM push notifications are delivered immediately with sound and
    // vibration, even on a fresh install.
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      const channel = AndroidNotificationChannel(
        'chat_messages',
        'Chat Messages',
        description: 'Notifications for new chat messages',
        importance: Importance.high,
        playSound: true,
        enableVibration: true,
      );
      await _localNotifications!
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >()
          ?.createNotificationChannel(channel);
    }
  }

  void _logIOSRegistrationStep(
    String action,
    String status, {
    String? message,
    String? token,
    int? tokenLength,
    String? fullResponse,
  }) {
    if (!_isIOSPlatform()) return;
    unawaited(
      _api.logFlutterPushRegistrationStep(
        action: action,
        status: status,
        username: _getCurrentNormalizedUsername(),
        platform: _getPlatformName(),
        message: message,
        tokenLength: tokenLength ?? token?.length,
        fullResponse: fullResponse,
      ),
    );
  }

  Future<void> _getAndRegisterToken() async {
    // Single-flight guard: if a registration is already in progress, skip.
    // This prevents parallel APNs polling loops when multiple callers
    // (initialize, ensurePermissionAndRegister, registerPendingTokenForUser)
    // race on first launch.
    if (_getAndRegisterTokenInProgress) {
      debugPrint(
        '[PushNotificationService] _getAndRegisterToken already in progress, skipping',
      );
      _logIOSRegistrationStep(
        'ios_registration_skipped',
        'info',
        message: 'Registration already in progress; duplicate call skipped',
      );
      return;
    }
    _getAndRegisterTokenInProgress = true;
    try {
      _logIOSRegistrationStep(
        'ios_registration_start',
        'start',
        message: 'Starting iOS push registration flow',
      );

      String? token;

      if (_isIOSPlatform()) {
        // Get APNs token first on iOS. It is often unavailable for a moment
        // right after permission is granted; retry so first-run registration
        // doesn't silently fail until the next app launch.
        await _requestIOSRemoteNotificationRegistration();
        _logIOSRegistrationStep(
          'ios_apns_token_wait_start',
          'start',
          message: 'Waiting for APNs token',
        );
        final apnsToken = await _waitForAPNSToken();
        if (apnsToken == null) {
          // APNs token is not yet available after all polling attempts.
          // Calling getToken() at this point would throw
          // `firebase_messaging/apns-token-not-set`, which is both noisy and
          // misleading — it doesn't mean registration will never succeed.
          //
          // The `onTokenRefresh` stream (subscribed before this call in
          // `initialize()`) will fire the moment Firebase completes the
          // APNs-to-FCM handshake; `_onTokenRefresh` → `_registerDeviceToken`
          // will then register the token automatically. We just need to stop
          // here and let iOS/Firebase finish the handshake in its own time.
          debugPrint(
            '[PushNotificationService] APNs token not yet available after '
            '$_kAPNSTokenMaxAttempts attempts — waiting for onTokenRefresh stream.',
          );
          _logIOSRegistrationStep(
            'ios_apns_token_unavailable',
            'waiting',
            message:
                'APNs token not available after $_kAPNSTokenMaxAttempts attempts; '
                'awaiting onTokenRefresh stream delivery',
          );
          // Schedule a retry so we don't rely solely on onTokenRefresh.
          // If APNs is just slow (e.g. transient network issue), the retry
          // will pick up the token once it arrives without requiring a new
          // foreground lifecycle event.
          _scheduleTokenRegistrationRetry();
          return;
        } else {
          _logIOSRegistrationStep(
            'ios_apns_token_available',
            'success',
            message: 'APNs token is available',
            tokenLength: apnsToken.length,
          );
        }
      }

      if (kIsWeb) {
        // The web FCM SDK requires the project's Web Push certificate
        // (a.k.a. VAPID key). Without it `getToken` typically fails with
        // `messaging/token-subscribe-failed`. The key is configured in
        // [DefaultFirebaseOptions.webVapidKey] — log a clear hint when
        // it's still empty so misconfiguration is easy to diagnose.
        const vapidKey = DefaultFirebaseOptions.webVapidKey;
        if (vapidKey.isEmpty) {
          debugPrint(
            '[PushNotificationService] No web VAPID key configured — '
            'set DefaultFirebaseOptions.webVapidKey from Firebase '
            'Console → Cloud Messaging → Web Push certificates.',
          );
          token = await _messaging!.getToken();
        } else {
          token = await _messaging!.getToken(vapidKey: vapidKey);
        }
      } else {
        _logIOSRegistrationStep(
          'ios_fcm_token_request_start',
          'start',
          message: 'Requesting Firebase Messaging token',
        );
        try {
          token = await _messaging!.getToken();
        } on FirebaseException catch (e) {
          // Surface the Firebase error code so misconfiguration (wrong APNs
          // key, wrong bundle-ID, sandbox/production mismatch, etc.) is
          // visible in the backend debug log.
          final detail =
              'Firebase error ${e.plugin}/${e.code}: ${e.message ?? e.toString()}';
          debugPrint(
            '[PushNotificationService] getToken FirebaseException: $detail',
          );
          _logIOSRegistrationStep(
            'ios_fcm_token_firebase_error',
            'error',
            message: detail,
            fullResponse: jsonEncode({
              'plugin': e.plugin,
              'code': e.code,
              'message': e.message ?? e.toString(),
            }),
          );
          _scheduleTokenRegistrationRetry();
          return;
        }
      }

      if (token != null) {
        _logIOSRegistrationStep(
          'ios_fcm_token_created',
          'success',
          message: 'Firebase Messaging token created',
          tokenLength: token.length,
          fullResponse: jsonEncode({
            'status': 'success',
            'tokenLength': token.length,
          }),
        );
        await _registerDeviceToken(token);
      } else {
        _logIOSRegistrationStep(
          'ios_fcm_token_missing',
          'retry',
          message: 'Firebase Messaging returned no token',
          fullResponse: jsonEncode({'status': 'null_token'}),
        );
        _scheduleTokenRegistrationRetry();
      }
    } on FirebaseException catch (e) {
      if (_isPermissionBlockedError(e)) {
        debugPrint(
          '[PushNotificationService] Notification permission blocked - '
          'skipping token registration.',
        );
        _logIOSRegistrationStep(
          'ios_fcm_token_permission_blocked',
          'denied',
          message: e.message ?? e.toString(),
        );
        return;
      }
      debugPrint('[PushNotificationService] Error getting token: $e');
      _logIOSRegistrationStep(
        'ios_fcm_token_error',
        'error',
        message: e.toString(),
      );
      _scheduleTokenRegistrationRetry();
    } catch (e) {
      debugPrint('[PushNotificationService] Error getting token: $e');
      _logIOSRegistrationStep(
        'ios_fcm_token_error',
        'error',
        message: e.toString(),
      );
      _scheduleTokenRegistrationRetry();
    } finally {
      _getAndRegisterTokenInProgress = false;
    }
  }

  void _scheduleTokenRegistrationRetry() {
    if (!_isIOSPlatform() ||
        _messaging == null ||
        !_hasCurrentUser() ||
        _isRegisteredForCurrentUser()) {
      return;
    }
    if (_tokenRegistrationRetryTimer?.isActive ?? false) return;
    if (_tokenRegistrationRetryAttempt >= _kTokenRegistrationMaxAttempts) {
      debugPrint(
        '[PushNotificationService] Token registration retry limit reached',
      );
      return;
    }

    _tokenRegistrationRetryAttempt += 1;
    final attempt = _tokenRegistrationRetryAttempt;
    _tokenRegistrationRetryTimer = Timer(_kTokenRegistrationRetryDelay, () {
      _runScheduledTokenRegistrationRetry(attempt);
    });
  }

  Future<void> _runScheduledTokenRegistrationRetry(int attempt) async {
    try {
      debugPrint(
        '[PushNotificationService] Retrying iOS token registration '
        '($attempt/$_kTokenRegistrationMaxAttempts)',
      );
      await _getAndRegisterToken();
    } catch (e, st) {
      debugPrint(
        '[PushNotificationService] Token registration retry crashed: $e\n$st',
      );
    }
  }

  String? _getCurrentNormalizedUsername() {
    final normalized = _ref.read(currentUserProvider)?.trim().toLowerCase();
    return normalized?.isNotEmpty == true ? normalized : null;
  }

  void _reportPushEvent(ClientTelemetryEvent event) {
    try {
      if (_getCurrentNormalizedUsername() == null) {
        debugPrint('[ANALYTICS] Push event not recorded: no authenticated user');
        return;
      }
      unawaited(_ref.read(clientEventTelemetryProvider).record(event));
    } catch (error) {
      debugPrint('[ANALYTICS] Push event not recorded: $error');
    }
  }

  bool _hasCurrentUser() {
    return _getCurrentNormalizedUsername() != null;
  }

  bool _isRegisteredForCurrentUser() {
    final token = _deviceToken;
    if (token == null) return false;
    return _getCurrentNormalizedUsername() == _registeredForUser;
  }

  Future<String?> _waitForAPNSToken() async {
    for (
      var attemptNumber = 1;
      attemptNumber <= _kAPNSTokenMaxAttempts;
      attemptNumber += 1
    ) {
      String? apnsToken;
      try {
        apnsToken = await _messaging!.getAPNSToken();
      } on FirebaseException catch (e) {
        // `apns-token-not-set` means the OS hasn't provided an APNs token yet;
        // this is a normal transient condition early in the polling loop and
        // should be treated the same as a null return (keep retrying silently).
        // Any other Firebase error is unexpected and logged as an error.
        if (e.code == 'apns-token-not-set') {
          debugPrint(
            '[PushNotificationService] getAPNSToken: APNs token not yet available '
            '(attempt $attemptNumber/$_kAPNSTokenMaxAttempts) — will retry.',
          );
          _logIOSRegistrationStep(
            'ios_apns_gettoken_not_set',
            'retry',
            message: 'APNs token not yet available on attempt $attemptNumber',
            fullResponse: jsonEncode({
              'code': e.code,
              'attempt': attemptNumber,
            }),
          );
        } else {
          final detail =
              'Firebase error ${e.plugin}/${e.code}: ${e.message ?? e.toString()}';
          debugPrint(
            '[PushNotificationService] getAPNSToken FirebaseException: $detail',
          );
          _logIOSRegistrationStep(
            'ios_apns_gettoken_firebase_error',
            'error',
            message: 'getAPNSToken() on attempt $attemptNumber: $detail',
            fullResponse: jsonEncode({
              'plugin': e.plugin,
              'code': e.code,
              'message': e.message ?? e.toString(),
              'attempt': attemptNumber,
            }),
          );
        }
        // In both cases treat as null — keep retrying in case it is transient.
      } catch (e) {
        debugPrint(
          '[PushNotificationService] getAPNSToken error on attempt $attemptNumber: $e',
        );
        _logIOSRegistrationStep(
          'ios_apns_gettoken_error',
          'error',
          message: 'getAPNSToken() on attempt $attemptNumber: $e',
        );
      }
      if (apnsToken != null) {
        _logIOSRegistrationStep(
          'ios_apns_token_attempt',
          'success',
          message: 'APNs token found on attempt $attemptNumber',
          tokenLength: apnsToken.length,
          fullResponse: jsonEncode({
            'status': 'success',
            'attempt': attemptNumber,
            'tokenLength': apnsToken.length,
          }),
        );
        return apnsToken;
      }

      _logIOSRegistrationStep(
        'ios_apns_token_attempt',
        'retry',
        message: 'APNs token missing on attempt $attemptNumber',
      );
      if (attemptNumber < _kAPNSTokenMaxAttempts) {
        await Future.delayed(_kAPNSTokenRetryDelay);
      }
    }
    return null;
  }

  Future<void> _requestIOSRemoteNotificationRegistration() async {
    if (!_isIOSPlatform()) return;

    _logIOSRegistrationStep(
      'ios_remote_notifications_register_start',
      'start',
      message: 'Requesting native APNs registration',
    );
    try {
      await _pushRegistrationChannel
          .invokeMethod<void>('registerForRemoteNotifications')
          .timeout(_kNativeRegistrationTimeout);
      _logIOSRegistrationStep(
        'ios_remote_notifications_register_requested',
        'success',
        message: 'Native APNs registration requested',
      );
    } on MissingPluginException catch (e) {
      debugPrint(
        '[PushNotificationService] APNs registration bridge missing: $e',
      );
      _logIOSRegistrationStep(
        'ios_remote_notifications_register_missing_plugin',
        'error',
        message: e.toString(),
      );
    } catch (e) {
      debugPrint(
        '[PushNotificationService] APNs registration request error: $e',
      );
      _logIOSRegistrationStep(
        'ios_remote_notifications_register_error',
        'error',
        message: e.toString(),
      );
    }
  }

  void _onTokenRefresh(String token) {
    _logIOSRegistrationStep(
      'ios_fcm_token_refresh',
      'start',
      message: 'Firebase Messaging token refresh received',
      tokenLength: token.length,
    );
    _registerDeviceToken(token);
  }

  Future<void> _registerDeviceToken(String token) async {
    final normalizedUser = _getCurrentNormalizedUsername();
    if (normalizedUser == null) {
      debugPrint(
        '[PushNotificationService] No current user — deferring token registration',
      );
      _logIOSRegistrationStep(
        'ios_backend_registration_deferred',
        'deferred',
        message: 'No current user; token registration deferred',
        tokenLength: token.length,
      );
      // Remember the token so we can replay registration once auth
      // completes — without this an Android device whose push init
      // raced ahead of auth would never register its FCM token, and the
      // backend would never deliver pushes to it.
      _pendingToken = token;
      return;
    }

    // Skip only if the same token is already registered for the same user.
    // Re-register on user switch (logout → re-login as a different
    // account) so the backend routes pushes to the right user.
    if (token == _deviceToken && normalizedUser == _registeredForUser) {
      _logIOSRegistrationStep(
        'ios_backend_registration_skipped',
        'success',
        message: 'Token already registered for current user',
        tokenLength: token.length,
      );
      return;
    }

    try {
      final platform = _getPlatformName();
      _logIOSRegistrationStep(
        'ios_backend_registration_start',
        'start',
        message: 'Posting FCM token to backend',
        tokenLength: token.length,
      );
      await _api.registerDeviceToken(
        username: normalizedUser,
        token: token,
        platform: platform,
      );
      _deviceToken = token;
      _registeredForUser = normalizedUser;
      _pendingToken = null;
      _tokenRegistrationRetryAttempt = 0;
      _tokenRegistrationRetryTimer?.cancel();
      _tokenRegistrationRetryTimer = null;
      debugPrint(
        '[PushNotificationService] Device token registered for '
        '$normalizedUser: ${token.substring(0, 20)}...',
      );
      _logIOSRegistrationStep(
        'ios_backend_registration_success',
        'success',
        message: 'Backend accepted FCM token registration',
        tokenLength: token.length,
      );
    } catch (e) {
      debugPrint('[PushNotificationService] Error registering token: $e');
      _logIOSRegistrationStep(
        'ios_backend_registration_error',
        'error',
        message: e.toString(),
        tokenLength: token.length,
      );
      _scheduleTokenRegistrationRetry();
    }
  }

  /// Replay a deferred token registration once the current user is known.
  ///
  /// Called from the chat shell after authentication succeeds so that any
  /// FCM token fetched before the user provider was populated is still
  /// posted to the backend. Safe to call multiple times — does nothing
  /// when there is no pending token or when it's already been registered
  /// for this user.
  Future<void> registerPendingTokenForUser() async {
    final pending = _pendingToken;
    if (pending == null) {
      // No deferred token: try fetching a fresh one in case FCM was ready
      // but we never got around to calling getToken (e.g. permission
      // granted in a previous session).
      if (_messaging != null && !_isRegisteredForCurrentUser()) {
        final existingToken = _deviceToken;
        if (existingToken != null) {
          await _registerDeviceToken(existingToken);
        } else {
          await _getAndRegisterToken();
        }
      }
      return;
    }
    await _registerDeviceToken(pending);
  }

  /// Handle foreground message (PHASE 5: Sync Trigger #1 - FCM)
  ///
  /// This is the first sync trigger in the multi-trigger architecture.
  /// When a notification arrives in the foreground, we immediately apply the payload
  /// to sync missed messages.
  void _onMessage(RemoteMessage message) {
    _reportPushEvent(ClientTelemetryEvent.pushForegroundReceived);
    debugPrint(
      '[PushNotificationService] Foreground message: ${message.messageId}',
    );

    // PHASE 8.2: Detect and handle silent push notifications
    final isSilent = _isSilentPushData(Map<String, dynamic>.from(message.data));
    final hasNotification = message.notification != null;
    
    if (!hasNotification && isSilent) {
      debugPrint(
        '[PushNotificationService] PHASE 8.2: Silent data-only push detected, triggering background sync',
      );
      // Trigger background sync without showing any visual notification
      _triggerBackgroundSync();
    }

    // Show local notification (if not silent)
    _showLocalNotification(message);

    // PHASE 5: Apply push payload (which triggers sync recovery in ChatStoreService)
    _applyPushPayload(message);
  }

  /// PHASE 8.2: Trigger background sync when a silent notification arrives.
  ///
  /// Silent push notifications (data-only, no visible alert) are used to
  /// wake the app and trigger a background sync without disturbing the user.
  /// This is more reliable than relying on FCM visible notifications alone,
  /// especially on iOS where background push is throttled.
  void _triggerBackgroundSync() {
    try {
      debugPrint('[PushNotificationService] PHASE 8.2: Triggering background sync from silent push');
      
      // Trigger message recovery in the chat store
      final chatStore = _ref?.read(chatStoreProvider.notifier);
      if (chatStore != null) {
        // Force a full recovery pull to sync all missed messages
        unawaited(chatStore.recoverMissedMessages(force: true));
        debugPrint('[PushNotificationService] PHASE 8.2: Background sync initiated');
      } else {
        debugPrint('[PushNotificationService] PHASE 8.2: Chat store not available for sync');
      }
    } catch (e, st) {
      debugPrint('[PushNotificationService] PHASE 8.2: Background sync failed: $e\n$st');
    }
  }

  /// Handle message when app opened from notification (PHASE 5: Sync Trigger #1 - FCM)
  ///
  /// This is also part of the first sync trigger. When the app is opened
  /// from a notification, we apply the payload to sync and then navigate
  /// to the relevant chat screen.
  void _onMessageOpenedApp(RemoteMessage message) {
    _reportPushEvent(ClientTelemetryEvent.pushOpen);
    debugPrint('[PUSH-ROUTING] 📱 onMessageOpenedApp called with messageId: ${message.messageId}');
    debugPrint('[PUSH-ROUTING] 📦 Payload: ${message.data}');

    // PHASE 5: Apply push payload (which triggers sync recovery in ChatStoreService)
    _applyPushPayload(message);

    // Navigate to the relevant screen based on notification type
    final type = (message.data['type'] ?? '').toString().trim().toLowerCase();
    debugPrint('[PUSH-ROUTING] 🔍 Notification type: $type');
    
    if (type == 'helpdesk_assigned' || type == 'helpdesk') {
      debugPrint('[PUSH-ROUTING] 🎫 Opening helpdesk screen');
      _openHelpdeskScreen();
    } else if (type == 'helpdesk_ticket') {
      // helpdesk_ticket messages are delivered under 'מוקד איחוד' chat.
      // Navigate directly to that chat so the user sees the new message.
      debugPrint('[PUSH-ROUTING] 🎫 Opening helpdesk ticket chat');
      _navigateToChat(message);
    } else {
      debugPrint('[PUSH-ROUTING] 💬 Opening regular chat');
      _navigateToChat(message);
    }
  }

  /// Extracts the chat id from a local-notification payload of the form
  /// "chatId:messageId". Group ids such as "group:grp_x" contain colons, so the
  /// message id is whatever follows the LAST colon rather than splitting on the
  /// first one.
  static String _chatIdFromNotificationPayload(String payload) {
    final trimmed = payload.trim();
    final idx = trimmed.lastIndexOf(':');
    final chat = idx >= 0 ? trimmed.substring(0, idx) : trimmed;
    return chat.trim().toLowerCase();
  }

  /// Handle local notification tap (foreground notifications)
  void _onNotificationTapped(NotificationResponse response) {
    _reportPushEvent(ClientTelemetryEvent.pushOpen);
    final payload = response.payload;
    if (payload == null) return;

    // Helpdesk notifications are encoded as "helpdesk:{ticketId}"
    if (payload.startsWith('helpdesk:')) {
      debugPrint('[PushNotificationService] Helpdesk notification tapped');
      _openHelpdeskScreen();
      return;
    }

    // Format: "chatId:messageId" (chatId may itself contain colons).
    final chatId = _chatIdFromNotificationPayload(payload);
    if (chatId.isEmpty) return;

    debugPrint('[PushNotificationService] Local notification tapped: $chatId');
    _openChatScreen(chatId);
  }

  /// Returns true for FCM data payloads that should never produce a visible
  /// notification — read-receipts, delete/edit actions, group-update events,
  /// typing indicators, and self-echo messages (skipNotification: true).
  ///
  /// On Android the Firebase SDK coerces every value in `RemoteMessage.data`
  /// to a [String], so booleans like `skipNotification: true` arrive as the
  /// string `'true'`.  We check both to be safe.
  static bool _isSilentPushData(Map<String, dynamic> data) {
    final skip = data['skipNotification'];
    if (skip == true || skip == 'true') return true;

    const silentTypes = {
      'read-receipt',
      'read',
      'delivery-receipt',
      'delivered',
      'delete-action',
      'delete',
      'edit-action',
      'edit',
      'group-update',
      'typing',
      'reaction',
    };
    final type = (data['type'] ?? '').toString().trim().toLowerCase();
    final title = (data['title'] ?? '')
        .toString()
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
        .trim();
    return silentTypes.contains(type) ||
        title == 'worker alert' ||
        title == 'work alert' ||
        {'sent', 'receive', 'received'}.contains(type);
  }

  static bool _looksGenericNotificationText(String text) {
    // Keep Unicode letters/digits so Hebrew (and other non-Latin) text is not
    // mistaken for an empty/generic string.
    final normalized = text
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
        .trim();
    if (normalized.isEmpty) return true;
    const generic = {
      'new notification',
      'new message',
      'new alert',
      'work alert',
      'worker alert',
      'alert',
      'message',
      'הודעה חדשה',
      'התראה חדשה',
      'הודעה',
      'התראה',
    };
    if (generic.contains(normalized)) return true;
    // Placeholders such as "New message: <sender>" / "הודעה חדשה מאת <sender>".
    return normalized.startsWith('new message ') ||
        normalized.startsWith('new notification ') ||
        normalized.startsWith('הודעה חדשה ');
  }

  static String _firstMeaningfulText(Iterable<Object?> values) {
    for (final value in values) {
      final text = value?.toString().trim() ?? '';
      if (text.isEmpty || _looksGenericNotificationText(text)) continue;
      return text;
    }
    return '';
  }

  static String _resolveNotificationTitle(Map<String, dynamic> data, RemoteNotification? notification) {
    final title = _firstMeaningfulText([
          notification?.title,
          data['title'],
          data['groupName'],
          data['groupSenderName'],
          data['sender'],
          data['chatName'],
          data['chatId'],
          data['user'],
        ]);
    return title.isNotEmpty ? title : 'Work Alert';
  }

  /// Strips role/department metadata: "name (dept)" -> "name".
  static String _stripParenMetadata(String value) {
    final idx = value.indexOf('(');
    return (idx >= 0 ? value.substring(0, idx) : value).trim();
  }

  /// Resolves the title from the local Drift store: the group name for group
  /// chats, otherwise the cleaned contact name for the sender. Keeps [fallback]
  /// (e.g. the raw phone number) when nothing is found locally.
  Future<String> _resolveLocalTitle(
    Map<String, dynamic> data,
    String fallback,
  ) async {
    try {
      final groupId = (data['groupId'] ?? '').toString().trim();
      final isGroup = data['isGroup'] == true ||
          data['isGroup']?.toString() == 'true' ||
          groupId.isNotEmpty;
      final database = ChatDatabase();
      if (isGroup) {
        if (groupId.isEmpty) return fallback;
        final group = await database.getGroup(groupId);
        final name = group?.name.trim() ?? '';
        return name.isNotEmpty ? name : fallback;
      }
      final sender = (data['sender'] ?? data['user'] ?? data['chatId'] ?? '')
          .toString()
          .trim();
      if (sender.isEmpty) return fallback;
      final digits = (String v) => v.replaceAll(RegExp(r'[\s+\-()]'), '');
      final titleIsSender = fallback.isEmpty ||
          _looksGenericNotificationText(fallback) ||
          digits(fallback) == digits(sender);
      if (!titleIsSender) return fallback;
      final senderDigits = digits(sender);
      String nameOf(Contact? c) => _stripParenMetadata(c?.displayName ?? '');
      Contact? matchIn(Iterable<Contact> list) {
        for (final c in list) {
          if (c.username.trim().toLowerCase() == sender.toLowerCase() ||
              (senderDigits.isNotEmpty && digits(c.username) == senderDigits)) {
            return c;
          }
        }
        return null;
      }

      var name = nameOf(await database.getContact(sender));
      if (name.isEmpty) name = nameOf(matchIn(await database.getAllContacts()));
      if (name.isNotEmpty) return name;

      // Not cached locally: fetch contacts from the server and cache them.
      try {
        final remote = await _api
            .getContacts()
            .timeout(const Duration(seconds: 6));
        final match = matchIn(remote);
        name = nameOf(match);
        if (match != null && name.isNotEmpty) {
          unawaited(database.upsertContact(match).catchError((_) {}));
          return name;
        }
      } catch (_) {}
      return fallback;
    } catch (_) {
      return fallback;
    }
  }

  static String _resolveNotificationBody(Map<String, dynamic> data, RemoteNotification? notification) {
    final body = _firstMeaningfulText([
      data['body'],
      data['messageText'],
      data['shortText'],
      data['longText'],
      data['groupMessageText'],
      data['text'],
      notification?.body,
      data['locationText'],
      data['locationName'],
      data['address'],
      data['placeName'],
      data['caption'],
    ]);
    if (body.isNotEmpty) return body;

    bool present(Object? v) {
      final s = v?.toString().trim() ?? '';
      return s.isNotEmpty && s.toLowerCase() != 'null';
    }

    if (present(data['image']) ||
        present(data['imageUrl']) ||
        present(data['imageURL'])) {
      return 'תמונה חדשה';
    }
    if (present(data['fileUrl']) || present(data['file'])) {
      return 'קובץ חדש';
    }

    final hasLocation = data['location'] != null ||
        data['locationText'] != null ||
        data['locationName'] != null ||
        data['address'] != null ||
        data['placeName'] != null ||
        data['lat'] != null ||
        data['lng'] != null ||
        data['latitude'] != null ||
        data['longitude'] != null;
    if (hasLocation) return 'Location shared';

    return 'הודעה חדשה';
  }

  /// Show local notification for foreground messages
  Future<void> _showLocalNotification(RemoteMessage message) async {
    final notification = message.notification;
    if (notification == null) return;

    // Suppress visual notifications for action / housekeeping payloads
    // (read-receipts, delete/edit actions, self-echo, etc.) even if the
    // server accidentally included a notification field.
    if (_isSilentPushData(Map<String, dynamic>.from(message.data))) return;

    // The flutter_local_notifications plugin has no web implementation.
    // On web the browser already shows a system notification when the
    // service worker (`firebase-messaging-sw.js`) handles the push, so
    // we don't need to do anything here.
    if (kIsWeb || _localNotifications == null || _isIOSPlatform()) return;

    // All individual notifications share the same group key so the OS
    // collapses them into a single group entry in the notification shade.
    const androidDetails = AndroidNotificationDetails(
      'chat_messages',
      'Chat Messages',
      channelDescription: 'Notifications for new chat messages',
      importance: Importance.high,
      priority: Priority.high,
      showWhen: true,
      icon: '@drawable/ic_notification',
      groupKey: _kNotificationGroupKey,
      // Children handle their own sound/vibration; the summary is silent.
      groupAlertBehavior: GroupAlertBehavior.children,
    );

    // Use the server-computed badge count from the FCM data payload so the
    // iOS app-icon badge is updated whenever a foreground notification arrives.
    // The background case is handled automatically by the APNs `badge` field
    // the server sets in the native APNs envelope.  Without an explicit
    // badgeNumber here, `presentBadge: true` alone has no effect on the count.
    // null is intentional when badgeCount is absent: iOS preserves the current
    // badge rather than resetting it to 0.
    final badgeNumber = int.tryParse(
      message.data['badgeCount']?.toString() ?? '',
    );

    final iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
      // Groups related notifications in iOS Notification Center.
      threadIdentifier: _kNotificationGroupKey,
      badgeNumber: badgeNumber,
    );

    final details = NotificationDetails(
      android: androidDetails,
      iOS: iosDetails,
    );

    // Extract chat/helpdesk ID from data for the local notification payload.
    // For helpdesk notifications the payload is encoded as "helpdesk:{ticketId}"
    // so the tap handler can distinguish them from regular chat notifications.
    final data = message.data;
    final type = (data['type'] ?? '').toString().trim().toLowerCase();
    final displayTitle = await _resolveLocalTitle(
      data,
      _resolveNotificationTitle(data, notification),
    );
    final displayBody = _resolveNotificationBody(data, notification);
    final String notificationPayload;
    if (type == 'helpdesk_assigned' || type == 'helpdesk') {
      final ticketId = (data['ticketId'] ?? '').toString().trim();
      notificationPayload = 'helpdesk:$ticketId';
    } else {
      // Fall back to sender when chatId/groupId are absent (e.g. helpdesk_ticket messages
      // sent under 'מוקד איחוד' use the senderuser as the chatId).
      final chatId = _chatIdFromMessage(message) ??
          data['chatId'] ??
          data['groupId'] ??
          data['sender'] ??
          '';
      final messageId = data['messageId'] ?? '';
      notificationPayload = '$chatId:$messageId';
    }

    await callShow(
      _localNotifications!,
      message.hashCode,
      displayTitle,
      (() {
        // For group chats, prefer the notification.body which includes sender name (from shortText)
        // For direct messages, use messageText
        final isGroup = message.data['isGroup'] == 'true' || 
                       message.data['isGroup'] == true ||
                       (message.data['groupId']?.toString().trim().isNotEmpty == true);
        
        if (isGroup) {
          // For groups, prefer the server-provided body, then rebuild from the
          // available data fields if the payload fell back to a generic label.
          if (displayBody.isNotEmpty && !_looksGenericNotificationText(displayBody)) {
            final senderName = data['groupSenderName']?.toString().trim() ?? '';
            if (senderName.isNotEmpty && !displayBody.toLowerCase().startsWith('${senderName.toLowerCase()}:')) {
              return '$senderName: $displayBody';
            }
            return displayBody;
          }
          
          // Fallback: reconstruct from group sender name and message text if the body is missing.
          final senderName = message.data['groupSenderName']?.toString().trim() ?? '';
          final messageText = message.data['messageText']?.toString().trim() ?? 
                             message.data['groupMessageText']?.toString().trim() ??
                             message.data['locationText']?.toString().trim() ??
                             message.data['locationName']?.toString().trim() ??
                             message.data['address']?.toString().trim() ??
                             message.data['body']?.toString().trim() ?? 
                             notification.body ?? '';
          if (senderName.isNotEmpty && messageText.isNotEmpty) {
            return '$senderName: $messageText';
          }
          return messageText;
        } else {
          // For direct messages, use the resolved content first.
          return displayBody;
        }
      })(),
      details,
      payload: notificationPayload,
    );

    // Show (or refresh) the Android group summary notification so the OS
    // presents all pending notifications collapsed under one group header.
    // This is a no-op on iOS (grouping is handled via threadIdentifier).
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      const summaryAndroid = AndroidNotificationDetails(
        'chat_messages',
        'Chat Messages',
        channelDescription: 'Notifications for new chat messages',
        importance: Importance.high,
        priority: Priority.high,
        icon: '@drawable/ic_notification',
        groupKey: _kNotificationGroupKey,
        setAsGroupSummary: true,
        // The summary itself should be silent — individual child
        // notifications play their own sound/vibration.
        groupAlertBehavior: GroupAlertBehavior.children,
      );
      await callShow(
        _localNotifications!,
        _kGroupSummaryNotificationId,
        'הודעות חדשות',
        '',
        const NotificationDetails(android: summaryAndroid),
      );
    }
  }

  /// Apply push payload to chat store
  void _applyPushPayload(RemoteMessage message) {
    final data = message.data;
    if (data.isEmpty) return;

    debugPrint('[PushNotificationService] Push data: $data');

    try {
      // Cast to Map<String, dynamic> — RemoteMessage.data is Map<String, String>
      // on Android but typed as Map<String, dynamic> in firebase_messaging.
      final dataMap = Map<String, dynamic>.from(data);
      _ref
          .read(chatStoreProvider.notifier)
          .applyIncomingFromPushPayload(dataMap);
    } catch (e) {
      debugPrint('[PushNotificationService] Error applying push payload: $e');
    }
  }

  /// Navigate to the chat from a notification
  void _navigateToChat(RemoteMessage message) {
    final chatId = _chatIdFromMessage(message);
    if (chatId == null || chatId.isEmpty) {
      debugPrint('[PUSH-ROUTING] ❌ No valid chatId found in notification payload');
      return;
    }
    debugPrint('[PUSH-ROUTING] 🎯 Extracted chatId: $chatId');
    _openChatScreen(chatId);
  }

  /// Resolves the chat to open for a notification payload. Groups use the
  /// group id; direct chats resolve to the OTHER participant, because the
  /// server's `chatId` for a direct message is the recipient (this device's
  /// user), which would otherwise open a self-chat.
  String? _chatIdFromMessage(RemoteMessage message) {
    final data = message.data;
    String pick(List<String> keys) {
      for (final k in keys) {
        final v = data[k]?.toString().trim() ?? '';
        if (v.isNotEmpty && v.toLowerCase() != 'null') return v;
      }
      return '';
    }

    final groupId = pick(['groupId', 'group_id']);
    if (groupId.isNotEmpty) return groupId.toLowerCase();

    final me = _ref.read(currentUserProvider)?.toString() ?? '';
    final candidates = <String>[
      pick(['chatId', 'chat_id']),
      pick(['sender', 'user', 'from', 'fromUser']),
    ];
    for (final c in candidates) {
      if (c.isEmpty) continue;
      if (me.isNotEmpty && isSameUser(c, me)) continue;
      return c.toLowerCase();
    }
    // Everything resolved to the current user (or nothing): last resort so
    // the tap is not silently dropped.
    final fallback = candidates.firstWhere((c) => c.isNotEmpty, orElse: () => '');
    if (fallback.isEmpty) {
      debugPrint(
        '[PUSH-ROUTING] ❌ No chat/group/sender ID in payload. Keys: ${data.keys.toList()}',
      );
      return null;
    }
    return fallback.toLowerCase();
  }

  int _routeRetryAttempts = 0;

  /// Retries a deferred route (navigator / auth / chat store not ready yet)
  /// a bounded number of times so a tap is never silently dropped.
  void _scheduleRouteRetry() {
    if (_pendingRouteChatId == null || _routeRetryAttempts >= 40) return;
    _routeRetryAttempts++;
    Timer(const Duration(milliseconds: 500), () {
      if (_pendingRouteChatId != null) unawaited(completeLaunchRouting());
    });
  }

  /// Replays a terminated-state route after authentication and the initial
  /// chat synchronization have completed.
  Future<void> completeLaunchRouting() async {
    if (_launchRoutingInFlight) return;
    final chatId = _pendingRouteChatId;
    if (chatId == null) return;
    _launchRoutingInFlight = true;
    try {
      if (_ref.read(currentUserProvider) == null) {
        debugPrint(
          '[PUSH-ROUTING] Launch route deferred: user is not authenticated',
        );
        _scheduleRouteRetry();
        return;
      }
      // The push service and chat shell initialize independently. Do not invoke
      // syncOnLaunch before the store has established its current user.
      if (!_ref.read(chatStoreProvider).isInitialized) {
        debugPrint(
          '[PUSH-ROUTING] Launch route deferred: chat store is not ready',
        );
        _scheduleRouteRetry();
        return;
      }
      await WidgetsBinding.instance.endOfFrame;
      debugPrint('[PUSH-ROUTING] Waiting for ChatStoreService.syncOnLaunch()');
      await _ref.read(chatStoreProvider.notifier).syncOnLaunch();
      if (_pendingRouteChatId != chatId) return;
      debugPrint('[PUSH-ROUTING] Replaying pending chat route: $chatId');
      if (_openChatScreen(chatId)) {
        _pendingRouteChatId = null;
        _routeRetryAttempts = 0;
      } else {
        // The navigator can still be mounting while authentication and store
        // hydration complete. Try once more on the next frame.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          unawaited(completeLaunchRouting());
        });
      }
    } finally {
      _launchRoutingInFlight = false;
    }
  }

  /// Set current chat in the store and push the [MessageScreen] route via the
  /// global [rootNavigatorKey]. This works from background-tap callbacks
  /// where there is no [BuildContext] in scope.
  ///
  bool _openChatScreen(String chatId) {
    final normalizedChatId = chatId.trim().toLowerCase();
    if (normalizedChatId.isEmpty) {
      debugPrint('[PUSH-ROUTING] ❌ Empty chat ID');
      return false;
    }

    final currentUser = _ref.read(currentUserProvider);
    final navigator = rootNavigatorKey.currentState;
    final isStoreReady = _ref.read(chatStoreProvider).isInitialized;
    
    debugPrint(
      '[PUSH-ROUTING] 📱 Opening chat: $normalizedChatId (user=$currentUser, navReady=${navigator != null}, storeReady=$isStoreReady)',
    );

    // Defer routing if the app, navigator, or chat store is not fully ready
    if (currentUser == null || navigator == null || !isStoreReady) {
      debugPrint(
        '[PUSH-ROUTING] ⏱️ App not fully ready, deferring route to $normalizedChatId',
      );
      _pendingRouteChatId = normalizedChatId;
      _scheduleRouteRetry();
      return false;
    }

    if (_pendingRouteChatId == normalizedChatId) {
      _pendingRouteChatId = null;
    }

    final unreadCount =
        _ref.read(chatStoreProvider).unreadByChat[normalizedChatId] ?? 0;
    
    debugPrint(
      '[PUSH-ROUTING] 📬 Chat state: unreadCount=$unreadCount',
    );

    try {
      _ref.read(chatStoreProvider.notifier).setCurrentChat(normalizedChatId);
      debugPrint('[PUSH-ROUTING] ✅ Set current chat to $normalizedChatId');
    } catch (e) {
      debugPrint('[PUSH-ROUTING] ❌ setCurrentChat error: $e');
    }

    navigator.push(
      MaterialPageRoute(
        builder: (_) =>
            MessageScreen(
              chatId: normalizedChatId,
              initialUnreadCount: unreadCount,
            ),
      ),
    );
    
    debugPrint('[PUSH-ROUTING] ✅ Pushed MessageScreen for $normalizedChatId');
    return true;
  }

  /// Navigate to the shell-managed helpdesk route via the global
  /// [rootNavigatorKey] so the sidebar shell stays mounted.
  void _openHelpdeskScreen() {
    final navigator = rootNavigatorKey.currentState;
    if (navigator == null) {
      debugPrint(
        '[PushNotificationService] Navigator not ready, skipping helpdesk deep link',
      );
      return;
    }
    final currentPath = AppRoutes.normalizePath(
      rootNavigatorKey.currentContext != null
          ? ModalRoute.of(rootNavigatorKey.currentContext!)?.settings.name
          : null,
    );
    if (currentPath == AppRoutes.helpdesk) return;
    navigator.pushReplacementNamed(AppRoutes.helpdesk);
  }

  /// Reset the app-icon badge to zero and dismiss all pending notifications
  /// from the device notification shade.
  ///
  /// On iOS this calls the native [UIApplication.applicationIconBadgeNumber]
  /// setter via the push registration channel, which clears the badge number.
  /// On Android, dismissing all notifications via [cancelAll] implicitly
  /// removes the badge on launchers that support notification-based badges
  /// (behavior varies by device/launcher).
  /// On both platforms all displayed notifications are removed from the
  /// notification shade via [FlutterLocalNotificationsPlugin.cancelAll].
  /// In both cases the server badge counter is reset so subsequent push
  /// notifications resume from 1.
  Future<void> resetBadge() async {
    if (kIsWeb) return;

    // Dismiss all displayed notifications from the system notification shade
    // on both Android and iOS so the user sees a clean tray after opening the
    // app.
    if (_localNotifications != null) {
      try {
        await _localNotifications!.cancelAll();
      } catch (e) {
        debugPrint(
          '[PushNotificationService] cancelAll notifications error: $e',
        );
      }
    }

    // iOS: clear the app-icon badge via native channel.
    if (_isIOSPlatform()) {
      try {
        await _pushRegistrationChannel.invokeMethod<void>('resetBadge');
      } catch (e) {
        debugPrint('[PushNotificationService] resetBadge native error: $e');
      }
    }

    // Reset the server-side badge count so the next push notification
    // arrives with badge number 1 instead of continuing from the old count.
    try {
      final username = _ref.read(currentUserProvider);
      if (username != null && username.trim().isNotEmpty) {
        await _api.resetServerBadge(username);
      }
    } catch (e) {
      debugPrint('[PushNotificationService] resetBadge server error: $e');
    }
  }

  /// Unregister device token (on logout)
  Future<void> unregisterToken() async {
    final token = _deviceToken;
    if (token == null) return;
    final username = _ref.read(currentUserProvider);
    if (username == null || username.trim().isEmpty) {
      _deviceToken = null;
      return;
    }
    try {
      await _api.unregisterDeviceToken(
        username: username,
        token: token,
        platform: _getPlatformName(),
      );
      _deviceToken = null;
    } catch (e) {
      debugPrint('[PushNotificationService] Error unregistering token: $e');
    }
  }

  /// Clear the "open settings" nag flag so users who later grant
  /// permission can be re-prompted in a future session if they revoke
  /// and re-deny.
  Future<void> _clearSettingsNagFlag() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(_kPushSettingsNagShownKey) == true) {
        await prefs.remove(_kPushSettingsNagShownKey);
      }
    } catch (_) {
      // best-effort
    }
  }

  /// Clean up
  void dispose() {
    _tokenRegistrationRetryTimer?.cancel();
    _tokenRefreshSubscription?.cancel();
    _messageSubscription?.cancel();
    _initialized = false;
  }
}

// ---------------------------------------------------------------------------
// Provider
// ---------------------------------------------------------------------------

final pushNotificationServiceProvider = Provider<PushNotificationService>((
  ref,
) {
  final api = ref.watch(chatApiServiceProvider);
  final service = PushNotificationService(api, ref);

  ref.onDispose(service.dispose);

  return service;
});

// ---------------------------------------------------------------------------
// Background Message Handler
// ---------------------------------------------------------------------------

/// Handle background messages when app is terminated or in background.
/// This must be a top-level function.
///
/// PHASE 8.2: Handles silent push notifications that wake the app in the
/// background, allowing it to sync messages without showing a visual alert.
/// This is more reliable than foreground-only push notifications, especially
/// on iOS where background delivery is throttled.
///
/// Background messages are stored in the pending notification tray so that
/// when the app next opens (either immediately or later), the messages are
/// already in the local database and can be displayed instantly.
@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  debugPrint = (String? message, {int? wrapWidth}) {};
  WidgetsFlutterBinding.ensureInitialized();
  try {
    // Initialize Firebase before touching any other plugin in this isolate.
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
    debugPrint(
      '[PushNotificationService] Background message: ${message.messageId}',
    );

    final data = message.data;

    // Skip silent / action-only payloads — only real chat messages should
    // contribute to the pending unread tray.
    final type = (data['type'] ?? '').toString().trim().toLowerCase();
    // These payload types carry server-side actions (edits, deletes, reactions,
    // read receipts) rather than new user messages, so they must not increment
    // the unread tray counter.
    const actionOnlyTypes = {
      'read-receipt',
      'read',
      'delivery-receipt',
      'delivered',
      'delete-action',
      'delete',
      'edit-action',
      'edit',
      'group-update',
      'typing',
      'reaction',
    };
    final skipNotification =
        data['skipNotification'] == true || data['skipNotification'] == 'true';
    if (skipNotification || actionOnlyTypes.contains(type)) return;

    // Resolve the chatId using the same priority as PushNotificationService
    // does when routing a foreground message: groupId first, then sender.
    final groupId = (data['groupId'] ?? '').toString().trim();
    final sender = (data['sender'] ?? data['fromUser'] ?? '')
        .toString()
        .trim()
        .toLowerCase();
    final chatId = groupId.isNotEmpty ? groupId : sender;
    if (chatId.isEmpty) return;
    final messageId = (data['messageId'] ?? message.messageId ?? '')
        .toString()
        .trim();

    final timestamp =
        ChatMessage.parseFlexibleDateTime(
          data['sentDateTime'] ?? data['timestamp'],
        )?.millisecondsSinceEpoch ??
        DateTime.now().millisecondsSinceEpoch;
    if (messageId.isNotEmpty) {
      final database = ChatDatabase();
      await database.upsertMessage(
        ChatMessage(
          id: messageId,
          messageId: messageId,
          clientMsgId: messageId,
          chatId: chatId,
          sender: sender,
          body: (data['body'] ?? data['messageText'] ?? '').toString(),
          imageUrl: data['imageUrl']?.toString(),
          direction: MessageDirection.incoming,
          timestamp: timestamp,
          deliveryStatus: DeliveryStatus.delivered,
          groupId: groupId.isNotEmpty ? groupId : null,
          sentDateTime: DateTime.fromMillisecondsSinceEpoch(
            timestamp,
            isUtc: true,
          ),
        ),
      );
      await database.close();
    }
    // Persist the pending unread count to SharedPreferences so that
    // ChatStoreNotifier.initialize() can display accurate badges immediately
    // on the next foreground launch — before the network recovery pull has
    // had a chance to complete.
    final prefs = await SharedPreferences.getInstance();
    final existing = prefs.getString(kPendingChatUpdatesKey) ?? '{}';
    final Map<String, dynamic> pending =
        jsonDecode(existing) as Map<String, dynamic>;

    final prev = pending[chatId] as Map<String, dynamic>?;
    // Prefer the sender dispatch time so delta-fetch cursors reflect the true
    // chronological position of the message, not its delivery time.
    final ts =
        ChatMessage.parseFlexibleDateTime(data['sentDateTime'])
            ?.millisecondsSinceEpoch ??
        int.tryParse(data['timestamp']?.toString() ?? '') ??
        DateTime.now().millisecondsSinceEpoch;
    final prevPendingSince = prev?['pendingSince'];
    final prevPendingSinceMs = prevPendingSince is int
        ? prevPendingSince
        : int.tryParse(prevPendingSince?.toString() ?? '');
    final prevLastTimestamp = prev?['lastTimestamp'];
    final prevLastTimestampMs = prevLastTimestamp is int
        ? prevLastTimestamp
        : int.tryParse(prevLastTimestamp?.toString() ?? '');
    final prevLastMessageId = (prev?['lastMessageId'] ?? '').toString().trim();

    pending[chatId] = {
      'unreadCount': ((prev?['unreadCount'] as int?) ?? 0) + 1,
      // Keep the earliest timestamp so delta-fetch can use it as a lower bound.
      'pendingSince': (prevPendingSinceMs != null && prevPendingSinceMs > 0)
          ? (prevPendingSinceMs < ts ? prevPendingSinceMs : ts)
          : ts,
      // Newest push seen for this chat. Keep the identity and timestamp so the
      // resume-time delta pull can position its cursor correctly.
      'lastTimestamp': (prevLastTimestampMs != null && prevLastTimestampMs > ts)
          ? prevLastTimestampMs
          : ts,
      if (messageId.isNotEmpty)
        'lastMessageId': messageId
      else if (prevLastMessageId.isNotEmpty)
        // A push without a messageId must not erase the identity recorded by
        // an earlier one — the whole entry is replaced, not merged.
        'lastMessageId': prevLastMessageId,
    };

    await prefs.setString(kPendingChatUpdatesKey, jsonEncode(pending));
    debugPrint('[BGHandler] Saved pending tray: chatId=$chatId');
  } catch (error, stackTrace) {
    debugPrint('[BGHandler] Failed to process message: $error\n$stackTrace');
  }
}
