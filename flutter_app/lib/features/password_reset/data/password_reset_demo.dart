/// Client-side simulation of the Windows password-reset backend.
///
/// This exists so the reset flow can be demonstrated on the web build without
/// touching the real Active Directory integration: every call below resolves
/// locally after a short, deliberately realistic delay. It mirrors the shape of
/// the matching `ChatApiService` methods one-for-one, so the screen can swap
/// between the two without branching on anything other than [isEnabled].
///
/// The simulation is intentionally stateful (see [reset]) so a presenter can
/// run the same flow repeatedly in one session.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;

/// Scripted values the demo accepts. Anything else is rejected, which is what
/// makes the failure branches presentable.
class PasswordResetDemo {
  PasswordResetDemo._();

  /// The demo replaces the backend on the web build only. Mobile releases keep
  /// talking to the real server.
  static bool get isEnabled => kIsWeb;

  /// The only birth year the self-service flow accepts.
  static const String birthYear = '1985';

  /// The only SMS code the reset-by-username flow accepts.
  static const String smsCode = '4821';

  /// Stand-in for the signed-in account when the demo runs without a session.
  static const String fallbackUser = 'demo.user';

  /// Number of status polls before the request is reported as completed. The
  /// screen polls every 5 seconds, so the wait is roughly ten seconds — long
  /// enough to read the "processing" state, short enough not to stall a live
  /// demo.
  static const int pollsUntilComplete = 2;

  static int _nextRequestId = 4100;
  static final Set<int> _openRequests = <int>{};
  static final Map<String, int> _pollCounts = <String, int>{};

  /// Clears simulation state so the flow can be replayed from the start.
  static void reset() {
    _openRequests.clear();
    _pollCounts.clear();
  }

  /// Latency stand-in, so the UI's loading states are actually visible.
  static Future<void> _latency([int milliseconds = 700]) {
    return Future<void>.delayed(Duration(milliseconds: milliseconds));
  }

  // ── Flow A: self-service reset ───────────────────────────────────────────

  static Future<({bool verified, String message})> verifyBirthYear(
    String year,
  ) async {
    await _latency();
    if (year.trim() == birthYear) {
      return (verified: true, message: '');
    }
    return (
      verified: false,
      message: 'שנת הלידה אינה תואמת את הרשומה במערכת. נסה שנית.',
    );
  }

  static Future<void> submitPasswordReset(String user) async {
    await _latency(900);
    _pollCounts['self:$user'] = 0;
  }

  /// Returns `null` while the request is still "processing", mirroring the
  /// real endpoint, so the screen's existing polling loop works unchanged.
  static Future<String?> getPasswordResetStatus(String user) async {
    await _latency(250);
    final key = 'self:$user';
    final count = (_pollCounts[key] ?? 0) + 1;
    _pollCounts[key] = count;
    if (count < pollsUntilComplete) return null;
    _pollCounts.remove(key);
    return 'הסיסמה אופסה בהצלחה.\n'
        'החשבון שוחרר מנעילה והסיסמה החדשה פעילה מעכשיו.\n'
        'ניתן להתחבר לתחנה עם הסיסמה שהוזנה.';
  }

  // ── Flow B: reset on behalf of another user ──────────────────────────────

  static Future<int> startResetPasswordByUsername(String forUserName) async {
    await _latency(900);
    final requestId = _nextRequestId++;
    _openRequests.add(requestId);
    return requestId;
  }

  static Future<({bool verified, String message})>
      verifyResetPasswordByUsernameSms(int requestId, String code) async {
    await _latency();
    if (!_openRequests.contains(requestId)) {
      return (verified: false, message: 'הבקשה אינה פעילה עוד. נא להתחיל מחדש.');
    }
    if (code.trim() == smsCode) {
      return (verified: true, message: '');
    }
    return (verified: false, message: 'קוד ה-SMS שגוי, נסה שנית.');
  }

  static Future<void> submitResetPasswordByUsernamePassword(
    int requestId,
  ) async {
    await _latency(900);
    _pollCounts['byUser:$requestId'] = 0;
  }

  static Future<String?> getResetPasswordByUsernameStatus(
    int requestId,
  ) async {
    await _latency(250);
    final key = 'byUser:$requestId';
    final count = (_pollCounts[key] ?? 0) + 1;
    _pollCounts[key] = count;
    if (count < pollsUntilComplete) return null;
    _pollCounts.remove(key);
    _openRequests.remove(requestId);
    return 'הסיסמה אופסה בהצלחה עבור המשתמש המבוקש.\n'
        'נשלחה הודעה למשתמש עם הנחיות להתחברות.\n'
        'הפעולה תועדה ביומן מחלקת מחשוב.';
  }
}
