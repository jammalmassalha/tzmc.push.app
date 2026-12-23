/// Application configuration constants that mirror the Angular frontend's runtime-config.ts
///
/// API endpoints and timeouts are configured to match the existing backend contract.
library;

/// Environment configuration class
class AppConfig {
  const AppConfig._();

  /// Application token for Windows desktop auto-login.
  /// Set at build time via --dart-define=WINDOWS_APP_SERVER_TOKEN=<value>.
  /// Must match the APP_SERVER_TOKEN configured on the backend server.
  static const String windowsAppToken = String.fromEnvironment(
    'WINDOWS_APP_SERVER_TOKEN',
    defaultValue: '',
  );

  /// Default backend origin (production)
  /// Updated to point to AWS EC2 server
  static const String defaultBackendOrigin = 'https://tzmc.app/notify';

  /// VAPID public key for web push (not used in mobile, but kept for reference)
  static const String vapidPublicKey =
      'BNgK2Le8hUyXIrFeuHJJsHwjOUkK5y5bf46QH80Ybd1AoQFfQDEanVCfjo9HwqdJwWoD2-2pxxgTRdTasf9YYMk';

  /// Base notify URL path
  static const String notifyPath = '/notify';

  /// Database name for local persistence
  static const String dbName = 'tzmc_push_db';

  /// System chat IDs (reserved names - matches Angular frontend)
  static const List<String> systemChatIds = [
    'ציפי',
    'הזמנת הסעה',
    'מוקד איחוד - קריאות',
    'הסעות',
    'דוברות',
    'בדיקה - דוברות',
    'אקרדיטציה',
  ];
}

/// API endpoints configuration
class ApiEndpoints {
  const ApiEndpoints._();

  // Auth
  static const String session = '/auth/session';
  // Read-only session status. `POST /auth/session` is reserved for the legacy
  // (disabled) login endpoint, so the status twin lives on its own path.
  static const String sessionStatus = '/auth/session/status';
  static const String requestCode = '/auth/session/request-code';
  static const String verifyCode = '/auth/session/verify-code';
  static const String windowsLogin = '/auth/session/windows-login';
  static const String windowsSso = '/auth/session/windows-sso';

  // Contacts & Groups
  static const String contacts = '/contacts';
  static const String groups = '/groups';
  static const String userChatGroups = '/user-chat-groups';
  static const String communityGroupConfigs = '/community-group-configs';

  // Messages
  static const String messages = '/messages';
  static const String chatSync = '/messages/sync';
  static const String messagesReceived = '/messages/received';
  static const String messagesReceivedBatch = '/messages/received-batch';
  static const String stream = '/stream';

  // Actions
  static const String reply = '/reply';
  static const String groupUpdate = '/group-update';
  static const String reaction = '/reaction';
  static const String typing = '/typing';
  static const String read = '/read';
  static const String delivered = '/delivered';
  static const String edit = '/edit';
  static const String delete = '/delete';
  static const String upload = '/upload';
  static const String markSeen = '/mark-seen';

  // Device & Push
  static const String registerDevice = '/register-device';
  // Flutter-only FCM token registration endpoints. The Angular frontend
  // continues to use `/register-device` for web-push subscriptions; the
  // mobile app uses these dedicated routes so the two pipelines stay
  // independent on the server.
  static const String registerFlutterFcm = '/flutter/register-fcm';
  static const String unregisterFlutterFcm = '/flutter/unregister-fcm';
  static const String flutterRegistrationDebug = '/flutter/registration-debug';
  static const String resetBadge = '/reset-badge';
  static const String subscriptions = '/subscriptions';

  // Utilities
  static const String version = '/version';
  static const String log = '/log';

  // HR
  static const String hrSteps = '/hr/steps';
  static const String hrActions = '/hr/actions';

  // Shuttle
  static const String shuttleOrders = '/shuttle/orders';
  static const String shuttleUserOrders = '/shuttle/orders/user';
  static const String shuttleOperationsOrders = '/shuttle/orders/operations';
  static const String shuttleEmployees = '/shuttle/employees';
  static const String shuttleStations = '/shuttle/stations';
  static const String shuttleShifts = '/shuttle/shifts';

  // Helpdesk
  static const String helpdesk = '/helpdesk';
  static const String helpdeskTickets = '/helpdesk/tickets';
  static const String helpdeskUserTickets = '/helpdesk/tickets/user';
  static const String helpdeskMyRole = '/helpdesk/my-role';
  static const String helpdeskHandlers = '/helpdesk/handlers';
  static const String helpdeskLocations = '/helpdesk/locations';
  static const String helpdeskDepartments = '/helpdesk/departments';
  static const String helpdeskDepartmentsActive = '/helpdesk/departments/active';
  static const String helpdeskDepartmentsTicketForm = '/helpdesk/departments';
  static const String helpdeskUsers = '/helpdesk/users';
  // Read twins for helpdesk paths whose base path already serves a POST
  // mutation (create user / create department / save permissions).
  static const String helpdeskUsersList = '/helpdesk/users/list';
  static const String helpdeskDepartmentsList = '/helpdesk/departments/list';
  static const String helpdeskUserDepartments = '/helpdesk/user-departments';

  // Password Reset Bot
  static const String resetPasswordVerifyYear = '/reset-password/verify-year';
  static const String resetPasswordSubmit = '/reset-password/submit';
  static const String resetPasswordStatus = '/reset-password/status';
  static const String resetPasswordByUsernameStart = '/reset-password/by-username/start';
  static const String resetPasswordByUsernameVerifySms = '/reset-password/by-username/verify-sms';
  static const String resetPasswordByUsernameSubmit = '/reset-password/by-username/submit';
  static const String resetPasswordByUsernameStatus = '/reset-password/by-username/status';

  // Admin: Community Group Management
  static const String adminCommunityGroups = '/admin/community-groups';
  // Read twin: the base path already serves POST (create group).
  static const String adminCommunityGroupsList = '/admin/community-groups/list';

  // Admin: Secretaries Management
  static const String adminSecretaries = '/api/admin/secretaries';
  // Read twin: the base path already serves POST (create secretary).
  static const String adminSecretariesList = '/api/admin/secretaries/list';

  // Accreditation AI Agent
  static const String accreditationAgent = '/accreditation/ask';
  // IT Helpdesk AI Agent
  static const String itHelpdeskAgent = '/helpdesk/it-agent/ask';
}

/// Network timeouts (matching Angular frontend behavior)
class NetworkTimeouts {
  const NetworkTimeouts._();

  /// Default request timeout
  static const Duration defaultTimeout = Duration(seconds: 10);

  /// Session operations timeout
  static const Duration sessionTimeout = Duration(seconds: 12);

  /// SMS request-code timeout. The server persists the code to the Subscribe
  /// sheet and dispatches the SMS through the gateway (each with internal
  /// retries and a sender fallback) before responding. The client must allow
  /// enough time for both gateway attempts, otherwise Android reports a
  /// failure while the server is still sending the code.
  static const Duration requestCodeTimeout = Duration(seconds: 150);

  /// SMS verify-code timeout. The server holds the request open for up to
  /// ~45 s after a successful code match while it waits for an external
  /// service to set the user's final Status on the Subscribe sheet, so the
  /// client needs plenty of headroom.
  static const Duration verifyCodeTimeout = Duration(seconds: 90);

  /// Upload timeout (longer for file uploads)
  static const Duration uploadTimeout = Duration(seconds: 30);

  /// Chat synchronization can take longer while the backend wakes or the
  /// network reconnects after the app resumes.
  static const Duration chatSyncTimeout = Duration(seconds: 30);

  /// Shuttle orders timeout (Apps Script can be slow)
  static const Duration shuttleTimeout = Duration(seconds: 65);

  /// Password-reset submit/verify timeout.
  /// The server proxies to Google Sheets with its own 15 s × 2 retries (≈ 30 s
  /// worst-case), so give the Flutter client enough headroom.
  static const Duration resetPasswordTimeout = Duration(seconds: 45);

  /// AI agent timeout (Gemini PDF embedding + generation can take 60-90 s).
  static const Duration aiAgentTimeout = Duration(seconds: 120);

  /// Default retry backoff
  static const Duration retryBackoff = Duration(milliseconds: 450);
}

/// Realtime transport configuration (matching Angular frontend)
class RealtimeConfig {
  const RealtimeConfig._();

  /// Polling interval when fallback to polling mode.
  /// Reduced to 5 s so that edits and reactions reach polling-mode users
  /// within a few seconds even when socket/SSE is unavailable.
  static const Duration pollInterval = Duration(seconds: 5);

  /// SSE stream retry delay
  static const Duration streamRetryDelay = Duration(seconds: 5);

  /// Max time to wait for the SSE connection (response headers) to be
  /// established before tearing down and falling back to polling.
  static const Duration sseConnectTimeout = Duration(seconds: 15);

  /// Socket reconnect retry delay
  static const Duration socketRetryDelay = Duration(milliseconds: 3500);

  /// Delay before falling back from socket to SSE
  static const Duration socketFallbackToSseDelay = Duration(milliseconds: 1800);

  /// Max consecutive socket failures before cooldown
  static const int maxSocketFailuresBeforeCooldown = 3;

  /// Socket cooldown duration after multiple failures
  static const Duration socketFailureCooldown = Duration(minutes: 5);

  /// Socket acknowledgement timeout
  static const Duration socketAckTimeout = Duration(seconds: 6);
}

/// Push recovery configuration (matching Angular frontend)
class PushRecoveryConfig {
  const PushRecoveryConfig._();

  /// Delays for recovery pulls after receiving a push notification
  /// These help recover truncated message bodies
  static const List<Duration> recoveryPullDelays = [
    Duration(milliseconds: 1200),
    Duration(milliseconds: 3600),
  ];

  /// Max push payload size before truncation (bytes)
  static const int maxPushPayloadBytes = 3584;
}
