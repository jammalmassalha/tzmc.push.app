/// Authentication service and state management.
///
/// Handles login, logout, SMS verification, and session persistence.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:logger/logger.dart';

import '../../../core/api/chat_api_service.dart';
import '../../../core/services/chat_store_service.dart';
import '../../../core/services/otp_throttle_service.dart';
import '../../../core/services/push_notification_service.dart';
import '../../../core/services/windows_auth_service.dart'
    // On web (dart.library.html is available) the stub is loaded instead,
    // because dart:io is unavailable on that platform.
    if (dart.library.html) '../../../core/services/windows_auth_service_stub.dart';

final _logger = Logger(
  printer: PrettyPrinter(methodCount: 0, errorMethodCount: 5, lineLength: 80),
);

/// Authentication state
sealed class AuthState {
  const AuthState();
}

/// Initial state - checking session
class AuthLoading extends AuthState {
  const AuthLoading();
}

/// User is not authenticated
class AuthUnauthenticated extends AuthState {
  const AuthUnauthenticated();
}

/// Awaiting SMS code verification
class AuthAwaitingCode extends AuthState {
  final String phoneNumber;
  final int expiresInSeconds;

  const AuthAwaitingCode({
    required this.phoneNumber,
    required this.expiresInSeconds,
  });
}

/// User is authenticated
class AuthAuthenticated extends AuthState {
  final String user;

  /// Phone number that was used to authenticate (stored for convenience, e.g.
  /// to pre-fill contact-phone fields).  May be null when restoring an older
  /// persisted session that pre-dates this field.
  final String? phone;

  final bool isRestricted;
  final bool canViewAnalytics;

  /// True only when this state was produced by a fresh interactive OTP login
  /// (as opposed to restoring a persisted session on app start). Drives the
  /// one-time AI initialization screen after login.
  final bool justLoggedIn;

  const AuthAuthenticated({
    required this.user,
    this.phone,
    this.isRestricted = false,
    this.canViewAnalytics = false,
    this.justLoggedIn = false,
  });
}

/// Authentication error
class AuthError extends AuthState {
  final String message;
  final AuthState previousState;

  const AuthError({
    required this.message,
    required this.previousState,
  });
}

/// Auth state provider
final authStateProvider = NotifierProvider<AuthNotifier, AuthState>(() {
  return AuthNotifier();
});

/// Auth notifier for state management
class AuthNotifier extends Notifier<AuthState> {
  late final ChatApiService _apiService;
  late final OtpThrottleService _otpThrottle;
  final FlutterSecureStorage _secureStorage = const FlutterSecureStorage();
  Timer? _sessionRefreshTimer;

  static const Duration _sessionRefreshInterval = Duration(minutes: 5);

  static const _userKey = 'tzmc_current_user';

  @override
  AuthState build() {
    _apiService = ref.watch(chatApiServiceProvider);
    _otpThrottle = ref.watch(otpThrottleServiceProvider);
    ref.onDispose(() => _sessionRefreshTimer?.cancel());
    _checkExistingSession();
    return const AuthLoading();
  }

  /// Check for existing session on app start
  Future<void> _checkExistingSession() async {
    String? cachedUser;
    try {
      // Keep only the identity needed to associate the server session with the
      // current client. Authentication itself is always restored from the
      // server session cookie/API, never from locally cached auth metadata.
      cachedUser = (await _secureStorage.read(key: _userKey))?.trim().toLowerCase();

      // Silent server validation. A locally stored identity is not sufficient
      // to authenticate the user.
      final sessionInfo = await _apiService.getSessionInfo();

      if (sessionInfo != null) {
        final sessionUser = sessionInfo.user?.trim().toLowerCase() ?? cachedUser ?? '';
        if (cachedUser != null && cachedUser != sessionUser) {
          try {
            await ref.read(chatStoreProvider.notifier).clearAll();
          } catch (e) {
            _logger.w('Error clearing chat cache for switched session user: $e');
          }
        }
        await _secureStorage.write(key: _userKey, value: sessionUser);
        state = AuthAuthenticated(
          user: sessionUser,
          isRestricted: sessionInfo.isRestricted ?? false,
          canViewAnalytics: sessionInfo.canViewAnalytics ?? false,
        );
        _startSessionRefresh();
        _apiService.startSessionCacheRefreshTimer();  // Start 5-min cache refresh
        unawaited(_resetBadgeAfterAuth());
        _logger.i('Session restored for user: $sessionUser (isRestricted: ${sessionInfo.isRestricted})');
      } else if (cachedUser != null && cachedUser.isNotEmpty) {
        // Keep the last known signed-in user on startup when the persisted
        // server session cannot be revalidated immediately. This preserves the
        // remembered login across app restarts instead of forcing the user
        // back to the login screen every time.
        state = AuthAuthenticated(user: cachedUser, isRestricted: false);
        _startSessionRefresh();
        _apiService.startSessionCacheRefreshTimer();
        unawaited(_resetBadgeAfterAuth());
        _logger.i('Restored cached user without a fresh session check: $cachedUser');
      } else {
        await _secureStorage.delete(key: _userKey);

        // On Windows desktop, attempt auto-login via the Windows username
        // before falling back to the manual login screen.
        final windowsUser = await tryWindowsAutoLogin(_apiService);
        if (windowsUser != null) {
          await _secureStorage.write(key: _userKey, value: windowsUser);
          state = AuthAuthenticated(user: windowsUser, phone: null, isRestricted: false);
          _startSessionRefresh();
          unawaited(_resetBadgeAfterAuth());
          _logger.i('Windows auto-login succeeded for user: $windowsUser');
        } else {
          state = const AuthUnauthenticated();
          _logger.i('No active session found');
        }
      }
    } catch (e) {
      _logger.e('Error checking session: $e');
      // Web sessions can fail to revalidate transiently because of CORS,
      // cookie propagation, or a temporary backend/network issue. Keep the
      // cached user identity so the app stays signed in instead of dropping
      // the user back to the login screen on every refresh.
      if (cachedUser != null && cachedUser.isNotEmpty) {
        state = AuthAuthenticated(user: cachedUser, isRestricted: false);
        _startSessionRefresh();
        _apiService.startSessionCacheRefreshTimer();
        unawaited(_resetBadgeAfterAuth());
        _logger.i('Restored cached user after session check error: $cachedUser');
      } else {
        await _secureStorage.delete(key: _userKey);
        state = const AuthUnauthenticated();
      }
    }
  }

  /// Get current user if authenticated
  String? get currentUser {
    final currentState = state;
    if (currentState is AuthAuthenticated) {
      return currentState.user;
    }
    return null;
  }

  /// Login with phone number
  ///
  /// Since direct login is disabled on the server, this method now
  /// directly requests an SMS verification code.
  Future<void> login(String phoneNumber) async {
    // Direct login is disabled on the server.
    // Always use the SMS verification code flow.
    await requestCode(phoneNumber);
  }

  /// Request SMS verification code.
  ///
  /// Client-side throttling (see [OtpThrottleService]) caps the SMS traffic at
  /// [kOtpMaxSendsPerWindow] messages per phone per rolling hour with at least
  /// [kOtpMinInterval] between two messages. The check lives here — rather than
  /// only in the UI — so every caller (login button, resend button, deep link)
  /// is covered.
  Future<void> requestCode(String phoneNumber) async {
    // Guard against rapid duplicate submissions while a request is in flight.
    if (state is AuthLoading) {
      return;
    }

    final previousState = state;

    final normalizedPhone = normalizeOtpPhone(phoneNumber);
    if (!RegExp(r'^05\d{8}$').hasMatch(normalizedPhone)) {
      state = AuthError(
        message: 'מספר טלפון לא תקין',
        previousState: state,
      );
      return;
    }

    final throttleDecision = await _otpThrottle.check(normalizedPhone);
    if (!throttleDecision.allowed) {
      state = AuthError(
        message: throttleDecision.message,
        previousState: previousState is AuthLoading
            ? const AuthUnauthenticated()
            : previousState,
      );
      _logger.w(
        'SMS code request throttled for $phoneNumber '
        '(retry after ${throttleDecision.retryAfter.inSeconds}s)',
      );
      return;
    }

    state = const AuthLoading();

    try {
      final expiresIn = await _apiService.requestSessionCode(normalizedPhone);
      await _otpThrottle.recordSend(normalizedPhone);
      state = AuthAwaitingCode(
        phoneNumber: normalizedPhone,
        expiresInSeconds: expiresIn,
      );
      _logger.i('SMS code requested for: $phoneNumber, expires in: $expiresIn seconds');
    } on RateLimitException catch (e) {
      state = AuthError(message: e.message, previousState: previousState);
    } on AuthException catch (e) {
      state = AuthError(message: e.message, previousState: previousState);
    } catch (e) {
      state = AuthError(
        message: 'שגיאה בשליחת קוד אימות',
        previousState: previousState,
      );
      _logger.e('Request code error: $e');
    }
  }

  /// Verify SMS code
  Future<void> verifyCode(String code) async {
    final currentState = state;
    // In-flight guard: a verification request is already running. Submitting
    // a second concurrent request would race the first (the code is
    // single-use on the server) and abort/invalidate it, so silently ignore
    // duplicate submissions instead of surfacing an error.
    if (currentState is AuthLoading) {
      return;
    }
    if (currentState is! AuthAwaitingCode) {
      state = AuthError(
        message: 'מצב לא תקין לאימות קוד',
        previousState: currentState,
      );
      return;
    }

    final previousState = currentState;
    state = const AuthLoading();

    try {
      final sessionResponse = await _apiService.verifySessionCodeResponse(
        currentState.phoneNumber,
        code,
      );
      final user = sessionResponse.user?.trim().toLowerCase() ?? currentState.phoneNumber;
      try {
        await ref.read(chatStoreProvider.notifier).clearAll();
      } catch (e) {
        _logger.w('Error clearing chat cache after verify-code login: $e');
      }
      // Clear session cache when user logs in (new session)
      _apiService.clearSessionCache();
      await _secureStorage.write(key: _userKey, value: user);
      state = AuthAuthenticated(
        user: user,
        phone: currentState.phoneNumber,
        isRestricted: sessionResponse.isRestricted ?? false,
        canViewAnalytics: sessionResponse.canViewAnalytics ?? false,
        justLoggedIn: true,
      );
      _startSessionRefresh();
      _apiService.startSessionCacheRefreshTimer();  // Start 5-min cache refresh
      unawaited(_resetBadgeAfterAuth());
      _logger.i('Code verification successful for: $user (isRestricted: ${sessionResponse.isRestricted})');
    } on AuthException catch (e) {
      state = AuthError(message: e.message, previousState: previousState);
    } catch (e) {
      state = AuthError(
        message: 'שגיאה באימות הקוד',
        previousState: previousState,
      );
      _logger.e('Verify code error: $e');
    }
  }

  /// Logout
  Future<void> logout() async {
    // Unregister the push device token first so the server stops targeting
    // this device for the user that is logging out.
    try {
      await ref.read(pushNotificationServiceProvider).unregisterToken();
    } catch (e) {
      _logger.w('Error unregistering push token: $e');
    }

    // Reset the app-icon badge and server-side badge counter on logout so
    // they start from zero on the next login — without this the old count
    // survives across reinstalls (iOS keychain) and is incorrectly shown
    // as unread when the user signs back in.
    try {
      await ref.read(pushNotificationServiceProvider).resetBadge();
    } catch (e) {
      _logger.w('Error resetting badge on logout: $e');
    }

    try {
      await _apiService.clearSession();
    } catch (e) {
      _logger.w('Error clearing server session: $e');
    }

    // Wipe all local chat data so the next user to log in on this device
    // starts with a completely clean slate and never sees the previous
    // user's contacts, messages, or unread counts.
    try {
      await ref.read(chatStoreProvider.notifier).clearAll();
    } catch (e) {
      _logger.w('Error clearing chat store on logout: $e');
    }

    // Clear session cache on logout
    _apiService.clearSessionCache();

    await _secureStorage.delete(key: _userKey);
    _sessionRefreshTimer?.cancel();
    _sessionRefreshTimer = null;
    state = const AuthUnauthenticated();
    _logger.i('User logged out');
  }

  /// Clear error and return to previous state
  void clearError() {
    final currentState = state;
    if (currentState is AuthError) {
      state = currentState.previousState;
    }
  }

  /// Reset to unauthenticated state
  void reset() {
    _sessionRefreshTimer?.cancel();
    _sessionRefreshTimer = null;
    state = const AuthUnauthenticated();
  }

  void _startSessionRefresh() {
    _sessionRefreshTimer?.cancel();
    _sessionRefreshTimer = Timer.periodic(
      _sessionRefreshInterval,
      (_) => unawaited(_refreshCachedSession()),
    );
  }

  Future<void> _refreshCachedSession() async {
    final currentState = state;
    if (currentState is! AuthAuthenticated) return;

    try {
      final sessionInfo = await _apiService.getSessionInfo();
      if (sessionInfo == null) {
        // getSessionInfo() also returns null for network failures. Keep the
        // cached session available for offline use and retry next interval.
        return;
      }

      final refreshedUser =
          sessionInfo.user?.trim().toLowerCase() ?? currentState.user;
      if (refreshedUser.isEmpty || refreshedUser != currentState.user) return;

      await _secureStorage.write(key: _userKey, value: refreshedUser);
      state = AuthAuthenticated(
        user: refreshedUser,
        phone: currentState.phone,
        isRestricted: sessionInfo.isRestricted ?? currentState.isRestricted,
        canViewAnalytics: sessionInfo.canViewAnalytics ?? false,
        justLoggedIn: false,
      );
      _logger.i('Background session refresh completed for $refreshedUser');
    } catch (e) {
      _logger.w('Background session refresh failed: $e');
    }
  }

  /// Update the isRestricted status for the authenticated user dynamically
  void updateUserRestrictedStatus(bool isRestricted, {bool? canViewAnalytics}) {
    final currentState = state;
    if (currentState is AuthAuthenticated) {
      if (currentState.isRestricted != isRestricted ||
          (canViewAnalytics != null && currentState.canViewAnalytics != canViewAnalytics)) {
        state = AuthAuthenticated(
          user: currentState.user,
          phone: currentState.phone,
          isRestricted: isRestricted,
          canViewAnalytics: canViewAnalytics ?? currentState.canViewAnalytics,
          justLoggedIn: currentState.justLoggedIn,
        );
        _logger.i('Dynamic status updated for user: ${currentState.user} (isRestricted: $isRestricted)');
      }
    }
  }

  Future<void> _resetBadgeAfterAuth() async {
    try {
      await ref.read(pushNotificationServiceProvider).resetBadge();
    } catch (e) {
      _logger.w('Error resetting badge after auth: $e');
    }
  }
}

/// Provider for current user
final currentUserProvider = Provider<String?>((ref) {
  final authState = ref.watch(authStateProvider);
  if (authState is AuthAuthenticated) {
    return authState.user;
  }
  return null;
});

/// Provider for authentication status
final isAuthenticatedProvider = Provider<bool>((ref) {
  final authState = ref.watch(authStateProvider);
  return authState is AuthAuthenticated;
});

final analyticsPermissionProvider = Provider<bool>((ref) {
  final state = ref.watch(authStateProvider);
  return state is AuthAuthenticated && state.canViewAnalytics;
});

/// Provider for checking if current user is restricted
final isUserRestrictedProvider = Provider<bool>((ref) {
  final authState = ref.watch(authStateProvider);
  if (authState is AuthAuthenticated) {
    return authState.isRestricted;
  }
  return false;
});

/// Provider for the current user's phone number (the phone used to log in).
/// Returns null when not authenticated or when the session pre-dates phone
/// persistence.
final currentUserPhoneProvider = Provider<String?>((ref) {
  final authState = ref.watch(authStateProvider);
  if (authState is AuthAuthenticated) {
    return authState.phone;
  }
  return null;
});
