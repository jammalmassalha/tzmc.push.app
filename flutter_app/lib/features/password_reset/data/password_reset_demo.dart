/// Demo stand-in for the final step of the Windows password-reset flow.
///
/// Every verification step — birth-year check, request creation, SMS code
/// validation — still runs against the real backend. Only the submission that
/// would actually rewrite the Active Directory password is intercepted: on the
/// web build it is swallowed here and reported as a success, so the flow can be
/// walked through end-to-end in front of a customer without changing anybody's
/// credentials.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;

class PasswordResetDemo {
  PasswordResetDemo._();

  /// The submission is simulated on the web build only. Mobile releases
  /// perform the real reset.
  /// 
  /// Set to false to disable demo mode and use real backend for all requests.
  static bool get isEnabled => false;

  /// Number of status polls before the simulated request reports completion.
  /// The screen polls every 5 seconds, so the wait is roughly ten seconds —
  /// long enough for the "processing" state to be visible, short enough not to
  /// stall a live demo.
  static const int pollsUntilComplete = 2;

  static final Map<String, int> _pollCounts = <String, int>{};

  /// Clears simulation state so the flow can be replayed from the start.
  static void reset() => _pollCounts.clear();

  /// Stands in for the latency of the real submission call, so the screen's
  /// loading state is actually visible.
  static Future<void> _latency([int milliseconds = 900]) {
    return Future<void>.delayed(Duration(milliseconds: milliseconds));
  }

  // ── Flow A: self-service reset ───────────────────────────────────────────

  /// Accepts the new password and discards it. Nothing leaves the browser.
  static Future<void> submitPasswordReset(String user) async {
    await _latency();
    _pollCounts['self:$user'] = 0;
  }

  /// Returns `null` while the request is still "processing", mirroring the
  /// real endpoint, so the screen's polling loop works unchanged.
  static Future<String?> getPasswordResetStatus(String user) async {
    await _latency(250);
    return _advance('self:$user', _selfSuccessMessage);
  }

  // ── Flow B: reset on behalf of another user ──────────────────────────────

  /// Accepts the new password for the target account and discards it.
  static Future<void> submitResetPasswordByUsernamePassword(
    int requestId,
  ) async {
    await _latency();
    _pollCounts['byUser:$requestId'] = 0;
  }

  static Future<String?> getResetPasswordByUsernameStatus(
    int requestId,
  ) async {
    await _latency(250);
    return _advance('byUser:$requestId', _byUserSuccessMessage);
  }

  // ── Internals ────────────────────────────────────────────────────────────

  static String? _advance(String key, String successMessage) {
    final count = (_pollCounts[key] ?? 0) + 1;
    _pollCounts[key] = count;
    if (count < pollsUntilComplete) return null;
    _pollCounts.remove(key);
    return successMessage;
  }

  static const String _selfSuccessMessage =
      'הסיסמה אופסה בהצלחה.\n'
      'החשבון שוחרר מנעילה והסיסמה החדשה פעילה מעכשיו.\n'
      'ניתן להתחבר לתחנה עם הסיסמה שהוזנה.';

  static const String _byUserSuccessMessage =
      'הסיסמה אופסה בהצלחה עבור המשתמש המבוקש.\n'
      'נשלחה הודעה למשתמש עם הנחיות להתחברות.\n'
      'הפעולה תועדה ביומן מחלקת מחשוב.';
}
