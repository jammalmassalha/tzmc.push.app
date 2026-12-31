/// Chat API service - mirrors the Angular ChatApiService
///
/// Provides all API methods for authentication, contacts, groups,
/// messages, and other chat-related operations.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../../features/it_helpdesk_agent/data/it_helpdesk_agent_response.dart';
import '../config/app_config.dart';
import '../models/api_payloads.dart';
import '../models/chat_models.dart';
import '../models/helpdesk_models.dart';
import '../utils/xfile.dart';
import 'http_client.dart';
import '../../features/accreditation_agent/data/accreditation_agent_response.dart';

Future<dynamic> _decodeJsonInIsolate(String body) => Isolate.run(() => jsonDecode(body));

/// Chat API service provider
final chatApiServiceProvider = Provider<ChatApiService>((ref) {
  final httpClient = ref.watch(httpClientProvider);
  return ChatApiService(httpClient);
});

/// Chat API service implementation
class ChatApiService {
  static const Duration _debugLogTimeout = Duration(seconds: 4);
  
  // Session status caching (5 minutes TTL)
  static const int _sessionCacheTtlMs = 5 * 60 * 1000; // 5 minutes
  SessionResponse? _cachedSessionResponse;
  int _cachedSessionTimestampMs = 0;
  Timer? _sessionCacheRefreshTimer;

  final HttpClient _client;

  ChatApiService(this._client);

  Map<String, dynamic> _coerceJsonMap(dynamic value) {
    if (value is Map<String, dynamic>) {
      return value;
    }
    if (value is Map) {
      return value.map(
        (key, val) => MapEntry(key.toString(), val),
      );
    }
    return const <String, dynamic>{};
  }

  String _extractErrorMessage(dynamic body, String fallback) {
    if (body is String && body.trim().isNotEmpty) {
      return body.trim();
    }
    final map = _coerceJsonMap(body);
    final message = map['error'] ?? map['message'];
    final normalized = message?.toString().trim() ?? '';
    return normalized.isNotEmpty ? normalized : fallback;
  }

  List<Map<String, dynamic>> _coerceMapList(dynamic value) {
    if (value is! List) return const <Map<String, dynamic>>[];
    return value
        .map(_coerceJsonMap)
        .where((entry) => entry.isNotEmpty)
        .toList();
  }

  String _normalizeHelpdeskRoleValue(String role) {
    switch (role.trim().toLowerCase()) {
      case 'admin':
        return 'Admin';
      case 'viewer':
        return 'Viewer';
      default:
        return 'Editor';
    }
  }

  String _normalizeHelpdeskStatusValue(String status) {
    return status.trim().toLowerCase() == 'active' ? 'Active' : 'Inactive';
  }

  int? _parseRetryAfterSeconds(dynamic body) {
    final map = _coerceJsonMap(body);
    final value = map['retryAfterSeconds'];
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim());
    return null;
  }

  // ---------------------------------------------------------------------------
  // Session caching
  // ---------------------------------------------------------------------------

  /// Check if cached session is still valid (within 5-minute TTL)
  bool _isSessionCacheValid() {
    if (_cachedSessionResponse == null) return false;
    final ageMs = DateTime.now().millisecondsSinceEpoch - _cachedSessionTimestampMs;
    return ageMs < _sessionCacheTtlMs;
  }

  /// Update session cache with new response
  void _updateSessionCache(SessionResponse? response) {
    _cachedSessionResponse = response;
    _cachedSessionTimestampMs = DateTime.now().millisecondsSinceEpoch;
    if (response != null) {
    }
  }

  /// Get cached session response, making API call if cache expired
  Future<SessionResponse?> _getSessionResponseWithCache({
    bool forceRefresh = false,
  }) async {
    // Return cached response if still valid
    if (!forceRefresh && _isSessionCacheValid()) {
      return _cachedSessionResponse;
    }

    // Cache expired or missing - fetch from API
    try {
      String? clientVersion;
      try {
        final info = await PackageInfo.fromPlatform().timeout(const Duration(seconds: 2));
        if (RegExp(r'^\d{1,6}\.\d{1,6}\.\d{1,6}(?:-[a-zA-Z0-9.-]{1,19})?$').hasMatch(info.version)) {
          clientVersion = info.version;
        } else {
          debugPrint('[ANALYTICS] App version is unavailable or invalid');
        }
      } catch (error) {
        debugPrint('[ANALYTICS] App version could not be read: $error');
      }
      final response = await _client.post<Map<String, dynamic>>(
        ApiEndpoints.sessionStatus,
        data: {
          'clientPlatform': kIsWeb ? 'web' : defaultTargetPlatform.name.toLowerCase(),
          if (clientVersion != null) 'clientVersion': clientVersion,
        },
        retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 8)),
      );

      if (!response.isSuccessful) {
        // A failed status poll says nothing about the session itself.
        if (!forceRefresh) _client.clearCsrfToken();
        return null;
      }

      final body = SessionResponse.fromJson(response.data ?? {});
      _client.setCsrfToken(body.csrfToken);
      
      // Validate and cache the response
      final user = body.user?.trim().toLowerCase();
      if (body.authenticated && (user?.isNotEmpty ?? false)) {
        _updateSessionCache(body);
        return body;
      } else {
        _client.clearCsrfToken();
        _updateSessionCache(null);
        return null;
      }
    } catch (e) {
      if (!forceRefresh) _client.clearCsrfToken();
      return null;
    }
  }

  /// Clear session cache (e.g., on logout)
  void clearSessionCache() {
    _cachedSessionResponse = null;
    _cachedSessionTimestampMs = 0;
    _sessionCacheRefreshTimer?.cancel();
    _sessionCacheRefreshTimer = null;
  }

  /// Start periodic refresh of session cache every 5 minutes
  void startSessionCacheRefreshTimer() {
    _sessionCacheRefreshTimer?.cancel();
    _sessionCacheRefreshTimer = Timer.periodic(
      const Duration(minutes: 5),
      (_) {
        _getSessionResponseWithCache().catchError((_) {});
      },
    );
  }

  // ---------------------------------------------------------------------------
  // Authentication
  // ---------------------------------------------------------------------------

  /// Get current session user
  Future<String?> getSessionUser() async {
    try {
      final response = await _getSessionResponseWithCache();
      final user = response?.user?.trim().toLowerCase();
      return response?.authenticated == true && (user?.isNotEmpty ?? false) ? user : null;
    } catch (e) {
      _client.clearCsrfToken();
      return null;
    }
  }

  /// Get current session info (with isRestricted status)
  Future<SessionResponse?> getSessionInfo({bool forceRefresh = false}) async {
    try {
      final response =
          await _getSessionResponseWithCache(forceRefresh: forceRefresh);
      final user = response?.user?.trim().toLowerCase();
      if (response?.authenticated == true && (user?.isNotEmpty ?? false)) {
        return response;
      } else {
        _client.clearCsrfToken();
        return null;
      }
    } catch (e) {
      _client.clearCsrfToken();
      return null;
    }
  }

  // NOTE: Direct login (createSession) has been removed because it is disabled on the server.
  // All login flows must use the SMS verification code flow via requestSessionCode() and verifySessionCode().

  /// Request SMS verification code
  Future<int> requestSessionCode(String user) async {
    final normalized = user.replaceAll(RegExp(r'\D'), '');
    if (!RegExp(r'^05\d{8}$').hasMatch(normalized)) {
      throw AuthException('מספר טלפון לא תקין');
    }

    // Retry logic with exponential backoff for transient failures only
    // Note: We reduce retries here because the server is rate-limiting
    int maxRetries = 1; // 1 retry = 2 total attempts (reduced from 2)
    Duration delayBetweenRetries = const Duration(seconds: 3); // Increased from 2s
    
    for (int attempt = 1; attempt <= maxRetries + 1; attempt++) {
      try {
        final response = await _client.post<Map<String, dynamic>>(
          ApiEndpoints.requestCode,
          data: {'user': normalized},
          // The server persists the code and dispatches the SMS (each with
          // internal retries) before responding — override the 10s default Dio
          // receiveTimeout or the app reports a timeout while the SMS arrives.
          options: Options(
            receiveTimeout: NetworkTimeouts.requestCodeTimeout,
            sendTimeout: NetworkTimeouts.requestCodeTimeout,
          ),
          // No retry at Dio level: a client-side retry would request a NEW code that
          // overwrites (invalidates) the code from the SMS already in flight.
          retryOptions:
              const RetryOptions(retries: 0, timeout: NetworkTimeouts.requestCodeTimeout),
        );

        
        if (!response.isSuccessful) {
          final body = _coerceJsonMap(response.data);
          final message = _extractErrorMessage(body, '');

          // Handle specific error codes
          if (response.statusCode == 400) {
            throw AuthException('מספר טלפון לא תקין');
          } else if (response.statusCode == 403) {
            throw AuthException('המשתמש אינו מורשה');
          } else if (response.statusCode == 429) {
            // Rate limit - respect Retry-After header if present
            final retryAfter = _parseRetryAfterSeconds(body);
            final retryMessage = retryAfter == null
                ? 'יותר מדי ניסיונות. נסה שוב מאוחר יותר'
                : 'יותר מדי ניסיונות. נסה שוב בעוד $retryAfter שניות';
            throw RateLimitException(retryMessage, retryAfter);
          } else if (response.statusCode == 503) {
            // Service Unavailable - server is overloaded
            // Don't retry - inform user to try later
            throw AuthException('השרת עומס כרגע. בחר שוב בעוד כמה רגעים');
          } else if (response.statusCode! >= 500) {
            // Other server errors (500, 502, 504, etc.)
            // Don't retry these - they indicate server issues
            throw AuthException('בעיה בשרת. אנא נסה שוב מאוחר יותר');
          } else if (message.isNotEmpty) {
            throw AuthException(message);
          }
          throw AuthException('שליחת קוד אימות נכשלה');
        }

        final body = SessionResponse.fromJson(_coerceJsonMap(response.data));
        final expiresInSeconds = body.expiresInSeconds ?? 300;
        return expiresInSeconds > 0 ? expiresInSeconds : 300;
      } on TimeoutException catch (e) {
        if (attempt <= maxRetries) {
          await Future.delayed(delayBetweenRetries);
          delayBetweenRetries *= 2; // Exponential backoff
          continue;
        }
        throw AuthException('השרת לא הגיב בזמן. נסה שוב');
      } on DioException catch (e) {
        
        // Don't retry on response errors (4xx, 5xx)
        if (e.response != null && e.response!.statusCode! >= 400) {
          final message = _extractErrorMessage(e.response?.data, '');
          throw AuthException(message.isNotEmpty ? message : 'שליחת קוד אימות נכשלה');
        }
        
        // Only retry on network errors (timeouts, connection failures)
        if (attempt <= maxRetries && 
            (e.type == DioExceptionType.connectionTimeout || 
             e.type == DioExceptionType.receiveTimeout ||
             e.type == DioExceptionType.sendTimeout ||
             e.type == DioExceptionType.unknown)) {
          await Future.delayed(delayBetweenRetries);
          delayBetweenRetries *= 2; // Exponential backoff
          continue;
        }
        
        final message = _extractErrorMessage(e.response?.data, '');
        throw AuthException(message.isNotEmpty ? message : 'שליחת קוד אימות נכשלה');
      } catch (error, stackTrace) {
        if (attempt <= maxRetries && error is! AuthException && error is! RateLimitException) {
          await Future.delayed(delayBetweenRetries);
          delayBetweenRetries *= 2; // Exponential backoff
          continue;
        }
        debugPrint('requestSessionCode unexpected error: $error\n$stackTrace');
        if (error is AuthException || error is RateLimitException) {
          rethrow;
        }
        Error.throwWithStackTrace(AuthException('שליחת קוד אימות נכשלה'), stackTrace);
      }
    }
    
    // Should never reach here, but just in case
    throw AuthException('שליחת קוד אימות נכשלה');
  }

  /// Verify SMS code
  Future<String> verifySessionCode(String user, String code) async {
    final normalized = user.trim().toLowerCase();
    final normalizedCode = code.trim();

    if (normalized.isEmpty) {
      throw AuthException('מספר טלפון לא תקין');
    }
    if (!RegExp(r'^\d{6}$').hasMatch(normalizedCode)) {
      throw AuthException('יש להזין קוד אימות בן 6 ספרות');
    }

    try {
      // The backend holds this request open for up to ~45 s while it waits for
      // an external service to set the user's final Status, so allow plenty of
      // headroom and do not retry (a retry here would double the wait).
      final response = await _client.post<Map<String, dynamic>>(
        ApiEndpoints.verifyCode,
        data: {'user': normalized, 'code': normalizedCode},
        options: Options(
          receiveTimeout: NetworkTimeouts.verifyCodeTimeout,
          sendTimeout: NetworkTimeouts.verifyCodeTimeout,
        ),
        retryOptions: const RetryOptions(retries: 0, timeout: NetworkTimeouts.verifyCodeTimeout),
      );


      if (!response.isSuccessful) {
        final body = response.data;
        final message = (body?['message'] ?? body?['error'] ?? '').toString().trim();

        if (response.statusCode == 400) {
          throw AuthException('קוד אימות לא תקין');
        } else if (response.statusCode == 401) {
          throw AuthException('קוד האימות שגוי או פג תוקף');
        } else if (response.statusCode == 403) {
          throw AuthException('המשתמש אינו מורשה');
        } else if (response.statusCode == 429) {
          final retryAfter = body?['retryAfterSeconds'] as int?;
          throw RateLimitException('יותר מדי ניסיונות. נסה שוב בעוד $retryAfter שניות', retryAfter);
        } else if (message.isNotEmpty) {
          throw AuthException(message);
        }
        throw AuthException('אימות הקוד נכשל');
      }

      final body = SessionResponse.fromJson(response.data ?? {});
      _client.setCsrfToken(body.csrfToken);

      final sessionUser = body.user?.trim().toLowerCase();
      if (!body.authenticated || (sessionUser?.isEmpty ?? true)) {
        _client.clearCsrfToken();
        throw AuthException('אימות הקוד נכשל');
      }

      return sessionUser!;
    } on DioException catch (e) {
      throw AuthException('אימות הקוד נכשל');
    } catch (e) {
      throw AuthException('אימות הקוד נכשל');
    }
  }

  /// Verify SMS code and return full SessionResponse
  Future<SessionResponse> verifySessionCodeResponse(String user, String code) async {
    final normalized = user.trim().toLowerCase();
    final normalizedCode = code.trim();

    if (normalized.isEmpty) {
      throw AuthException('מספר טלפון לא תקין');
    }
    if (!RegExp(r'^\d{6}$').hasMatch(normalizedCode)) {
      throw AuthException('יש להזין קוד אימות בן 6 ספרות');
    }

    // The backend holds this request open for up to ~45 s while it waits for
    // an external service to set the user's final Status, so allow plenty of
    // headroom and do not retry (a retry here would double the wait).
    final response = await _client.post<Map<String, dynamic>>(
      ApiEndpoints.verifyCode,
      data: {'user': normalized, 'code': normalizedCode},
      options: Options(
        receiveTimeout: NetworkTimeouts.verifyCodeTimeout,
        sendTimeout: NetworkTimeouts.verifyCodeTimeout,
      ),
      retryOptions: const RetryOptions(retries: 0, timeout: NetworkTimeouts.verifyCodeTimeout),
    );

    if (!response.isSuccessful) {
      final body = response.data;
      final message = (body?['message'] ?? body?['error'] ?? '').toString().trim();

      if (response.statusCode == 400) {
        throw AuthException('קוד אימות לא תקין');
      } else if (response.statusCode == 401) {
        throw AuthException('קוד האימות שגוי או פג תוקף');
      } else if (response.statusCode == 403) {
        throw AuthException('המשתמש אינו מורשה');
      } else if (response.statusCode == 429) {
        final retryAfter = body?['retryAfterSeconds'] as int?;
        throw RateLimitException('יותר מדי ניסיונות. נסה שוב בעוד $retryAfter שניות', retryAfter);
      } else if (message.isNotEmpty) {
        throw AuthException(message);
      }
      throw AuthException('אימות הקוד נכשל');
    }

    final body = SessionResponse.fromJson(response.data ?? {});
    _client.setCsrfToken(body.csrfToken);

    final sessionUser = body.user?.trim().toLowerCase();
    if (!body.authenticated || (sessionUser?.isEmpty ?? true)) {
      _client.clearCsrfToken();
      throw AuthException('אימות הקוד נכשל');
    }

    return body;
  }

  /// Clear session (logout)
  Future<void> clearSession() async {
    await _client.delete(
      ApiEndpoints.session,
      retryOptions: const RetryOptions(retries: 0, timeout: Duration(seconds: 8)),
    );
    _client.clearCsrfToken();
    await _client.clearCookies();
  }

  /// Windows desktop auto-login — looks up [windowsUser] in column O of the
  /// Subscribe sheet via the backend and creates a session without SMS.
  /// Returns the matched user identifier on success, or null if not found / token invalid.
  Future<String?> windowsAutoLogin(String windowsUser, String appToken) async {
    final normalizedUser = windowsUser.trim();
    if (normalizedUser.isEmpty || appToken.isEmpty) return null;

    try {
      final response = await _client.post<Map<String, dynamic>>(
        ApiEndpoints.windowsLogin,
        data: {'windowsUser': normalizedUser, 'token': appToken},
        retryOptions: const RetryOptions(retries: 1, timeout: NetworkTimeouts.sessionTimeout),
      );

      if (!response.isSuccessful) return null;

      final body = _coerceJsonMap(response.data);
      final authenticated = body['authenticated'] == true;
      if (!authenticated) return null;

      final sessionUser = (body['user'] as String?)?.trim().toLowerCase();
      if (sessionUser == null || sessionUser.isEmpty) return null;

      final csrfToken = body['csrfToken'] as String?;
      if (csrfToken != null && csrfToken.isNotEmpty) {
        _client.setCsrfToken(csrfToken);
      }

      return sessionUser;
    } catch (e) {
      debugPrint('windowsAutoLogin error: $e');
      return null;
    }
  }

  /// Web Integrated Windows Authentication (SSO).
  ///
  /// Sends **no body at all** — the username is derived server-side from the
  /// Negotiate handshake terminated by the reverse proxy. Deliberately does not
  /// carry [AppConfig.windowsAppToken]: on the web that token would be readable
  /// inside `main.dart.js`, so a token-gated endpoint that accepts a
  /// client-supplied username would let anyone mint a session for any account.
  ///
  /// Returns the matched user identifier, or null when the browser did not
  /// participate in the handshake, the user is off the domain, or the account
  /// is not registered. Callers should treat null as "show the SMS login
  /// screen" rather than as an error.
  Future<String?> windowsSsoLogin() async {
    debugPrint('[WindowsSSO] [2/5] POST ${ApiEndpoints.windowsSso} (no body, cookies included)');
    try {
      final response = await _client.post<Map<String, dynamic>>(
        ApiEndpoints.windowsSso,
        retryOptions: const RetryOptions(retries: 0, timeout: NetworkTimeouts.sessionTimeout),
      );

      debugPrint('[WindowsSSO] [3/5] Response status: ${response.statusCode}');

      if (!response.isSuccessful) {
        if (response.statusCode == 401) {
          debugPrint(
            '[WindowsSSO] [3/5] 401 — the server has no Windows identity for this '
            'connection. Either SSO is disabled (WINDOWS_SSO_ENABLED) or no reverse '
            'proxy injected an identity header. Falling back to the login screen.',
          );
        } else if (response.statusCode == 403) {
          debugPrint(
            '[WindowsSSO] [3/5] 403 — the Windows account was recognised by the proxy '
            'but is not registered in column O of the Subscribe sheet.',
          );
        }
        return null;
      }

      final body = _coerceJsonMap(response.data);
      if (body['authenticated'] != true) {
        debugPrint('[WindowsSSO] [4/5] 200 but authenticated != true — treating as failure.');
        return null;
      }

      final sessionUser = (body['user'] as String?)?.trim().toLowerCase();
      if (sessionUser == null || sessionUser.isEmpty) {
        debugPrint('[WindowsSSO] [4/5] 200 but no user in the response body — treating as failure.');
        return null;
      }

      final csrfToken = body['csrfToken'] as String?;
      if (csrfToken != null && csrfToken.isNotEmpty) {
        _client.setCsrfToken(csrfToken);
        debugPrint('[WindowsSSO] [4/5] CSRF token stored.');
      } else {
        debugPrint('[WindowsSSO] [4/5] WARNING: no csrfToken in the response.');
      }

      debugPrint('[WindowsSSO] [5/5] Authenticated as: $sessionUser (isRestricted: ${body['isRestricted']})');
      return sessionUser;
    } catch (e) {
      debugPrint('[WindowsSSO] [3/5] Request failed: $e');
      return null;
    }
  }

  // ---------------------------------------------------------------------------
  // Contacts & Groups
  // ---------------------------------------------------------------------------

  /// Get contacts list
  Future<List<Contact>> getContacts({String? user}) async {
    final normalizedUser = user?.trim() ?? '';

    // Try multiple URL patterns for compatibility
    final queryParams = normalizedUser.isNotEmpty ? {'user': normalizedUser} : null;

    final response = await _client.post<Map<String, dynamic>>(
      ApiEndpoints.contacts,
      data: queryParams,
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
    );

    if (!response.isSuccessful) {
      throw ApiException('Contacts request failed with ${response.statusCode}');
    }

    final users = (response.data?['users'] as List?) ?? [];
    final seen = <String>{};

    return users
        .where((item) {
          // Mirror Angular: when the row has a fullName/full_name field that is
          // empty, filter it out (these are header/dummy rows from the sheet
          // that contain only a phone number and no real display name).
          final json = item as Map<String, dynamic>;
          final hasFullNameField =
              json.containsKey('fullName') || json.containsKey('full_name');
          if (hasFullNameField) {
            final fullName =
                (json['fullName'] ?? json['full_name'] ?? '').toString().trim();
            if (fullName.isEmpty) return false;
          }
          return true;
        })
        .map((item) => Contact.fromJson(item as Map<String, dynamic>))
        .where((contact) {
          final key = contact.username.toLowerCase();
          if (key.isEmpty || contact.displayName.isEmpty || seen.contains(key)) {
            return false;
          }
          seen.add(key);
          return true;
        })
        .toList();
  }

  /// Get groups list
  Future<List<ChatGroup>> getGroups({String? user}) async {
    final normalizedUser = user?.trim().toLowerCase() ?? '';
    final queryParams = normalizedUser.isNotEmpty ? {'user': normalizedUser} : null;

    final response = await _client.post<Map<String, dynamic>>(
      ApiEndpoints.groups,
      data: queryParams,
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
    );

    if (!response.isSuccessful) {
      throw ApiException('Groups request failed with ${response.statusCode}');
    }

    final groups = (response.data?['groups'] as List?) ?? [];
    return groups
        .map((item) => ChatGroup.fromJson(item as Map<String, dynamic>))
        .where((group) => group.id.isNotEmpty && group.name.isNotEmpty)
        .toList();
  }

  /// Get user chat groups
  Future<List<ChatGroup>> getUserChatGroups() async {
    try {
      final response = await _client.post<Map<String, dynamic>>(
        ApiEndpoints.userChatGroups,
        retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
      );

      if (!response.isSuccessful) return [];

      final groups = (response.data?['groups'] as List?) ?? [];
      return groups
          .map((item) => ChatGroup.fromJson(item as Map<String, dynamic>))
          .where((group) => group.id.isNotEmpty && group.name.isNotEmpty)
          .toList();
    } catch (_) {
      return [];
    }
  }

  /// Get community group configurations — mirrors Angular's getCommunityGroupConfigs().
  ///
  /// Returns the server-persisted list of community group configs, falling back
  /// to an empty list on any error so the caller can use seed defaults.
  Future<List<CommunityGroupConfig>> getCommunityGroupConfigs() async {
    try {
      final response = await _client.post<Map<String, dynamic>>(
        ApiEndpoints.communityGroupConfigs,
        retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
      );

      if (!response.isSuccessful) return [];

      final configs = (response.data?['configs'] as List?) ?? [];
      return configs
          .map((item) => CommunityGroupConfig.fromJson(item as Map<String, dynamic>))
          .where((cfg) => cfg.id.isNotEmpty && cfg.name.isNotEmpty)
          .toList();
    } catch (_) {
      return [];
    }
  }

  // ---------------------------------------------------------------------------
  // Messages
  // ---------------------------------------------------------------------------

  /// Poll messages
  Future<List<IncomingServerMessage>> pollMessages({String? user}) async {
    final normalizedUser = user?.trim().toLowerCase() ?? '';
    final queryParams = normalizedUser.isNotEmpty ? {'user': normalizedUser} : null;

    final response = await _client.post<Map<String, dynamic>>(
      ApiEndpoints.messages,
      data: queryParams,
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
    );

    if (!response.isSuccessful) {
      throw ApiException('Messages request failed with ${response.statusCode}');
    }

    final messages = (response.data?['messages'] as List?) ?? [];
    return messages.map((item) => IncomingServerMessage.fromJson(item as Map<String, dynamic>)).toList();
  }

  /// Fetches one page of history older than [beforeTimestamp] for a chat room
  /// from `/messages/sync` (used when scrolling back past the local history).
  Future<List<IncomingServerMessage>> fetchOlderChatMessages({
    required String user,
    required String chatId,
    required int beforeTimestamp,
    int limit = 20,
  }) async {
    final response = await _client.post<Map<String, dynamic>>(
      ApiEndpoints.chatSync,
      data: {
        'user': user.trim().toLowerCase(),
        'last_sync_timestamp': 0,
        'chat_id': chatId,
        'before_timestamp': beforeTimestamp,
        'limit': limit,
      },
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 15)),
    );
    if (!response.isSuccessful || response.data == null) {
      throw ApiException('Older messages request failed with ${response.statusCode}');
    }
    final messages = (response.data!['messages'] as List?) ?? const [];
    return messages
        .whereType<Map>()
        .map((raw) => IncomingServerMessage.fromJson(Map<String, dynamic>.from(raw)))
        .toList();
  }

  Future<MessagesSyncResponse> syncChatsAndMessages({
    required String user,
    required int lastSyncTimestamp,
  }) async {
    final response = await _client.post<Map<String, dynamic>>(
      ApiEndpoints.chatSync,
      data: {
        'user': user.trim().toLowerCase(),
        'last_sync_timestamp': lastSyncTimestamp,
      },
      options: Options(
        sendTimeout: NetworkTimeouts.chatSyncTimeout,
        connectTimeout: NetworkTimeouts.chatSyncTimeout,
        receiveTimeout: NetworkTimeouts.chatSyncTimeout,
      ),
      retryOptions: const RetryOptions(
        retries: 1,
        timeout: NetworkTimeouts.chatSyncTimeout,
      ),
    );
    if (!response.isSuccessful || response.data == null) {
      throw ApiException('Chat hydration sync failed with ${response.statusCode}');
    }
    return MessagesSyncResponse.fromJson(response.data!);
  }

  Future<void> acknowledgeDelivery(String messageId) async {
    final response = await _client.post<Map<String, dynamic>>(
      '/messages/ack-delivery',
      data: {'server_msg_id': messageId},
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
    );
    if (!response.isSuccessful) {
      throw ApiException('Delivery ACK failed with ${response.statusCode}');
    }
  }

  /// Report message received
  Future<void> reportMessageReceived(String msgId, int receivedAt) async {
    final safeMsgId = msgId.trim();
    if (safeMsgId.isEmpty || receivedAt <= 0) return;

    await _client.post(
      ApiEndpoints.messagesReceived,
      data: {'msgId': safeMsgId, 'receivedAt': receivedAt},
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
    );
  }

  /// Report messages received (batch)
  Future<void> reportMessagesReceivedBatch(List<({String msgId, int receivedAt})> entries) async {
    final validEntries = entries
        .where((e) => e.msgId.trim().isNotEmpty && e.receivedAt > 0)
        .map((e) => {'msgId': e.msgId.trim(), 'receivedAt': e.receivedAt})
        .toList();

    if (validEntries.isEmpty) return;

    await _client.post(
      ApiEndpoints.messagesReceivedBatch,
      data: {'entries': validEntries},
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 15)),
    );
  }

  // ---------------------------------------------------------------------------
  // Message Actions
  // ---------------------------------------------------------------------------

  /// Send direct message
  Future<void> sendDirectMessage(ReplyPayload payload) async {
    final response = await _client.post(
      ApiEndpoints.reply,
      data: payload.toJson(),
      retryOptions: const RetryOptions(retries: 2, timeout: Duration(seconds: 10)),
    );

    if (!response.isSuccessful) {
      throw ApiException('Message send failed with ${response.statusCode}');
    }
  }

  /// Send group update
  Future<void> sendGroupUpdate(GroupUpdatePayload payload) async {
    final response = await _client.post(
      ApiEndpoints.groupUpdate,
      data: payload.toJson(),
      retryOptions: const RetryOptions(retries: 2, timeout: Duration(seconds: 10)),
    );

    if (!response.isSuccessful) {
      throw ApiException('Group update failed with ${response.statusCode}');
    }
  }

  /// Send reaction
  Future<void> sendReaction(ReactionPayload payload) async {
    final response = await _client.post(
      ApiEndpoints.reaction,
      data: payload.toJson(),
      retryOptions: const RetryOptions(retries: 2, timeout: Duration(seconds: 10)),
    );

    if (!response.isSuccessful) {
      throw ApiException('Reaction update failed with ${response.statusCode}');
    }
  }

  /// Send typing state
  Future<void> sendTypingState(TypingPayload payload) async {
    final response = await _client.post(
      ApiEndpoints.typing,
      data: payload.toJson(),
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 4)),
    );

    if (!response.isSuccessful) {
      throw ApiException('Typing update failed with ${response.statusCode}');
    }
  }

  /// Send read receipt
  Future<void> sendReadReceipt(ReadReceiptPayload payload) async {
    final response = await _client.post(
      ApiEndpoints.read,
      data: payload.toJson(),
      retryOptions: const RetryOptions(retries: 2, timeout: Duration(seconds: 10)),
    );

    if (!response.isSuccessful) {
      throw ApiException('Read receipt failed with ${response.statusCode}');
    }
  }

  /// Send delivery acknowledgment for received messages
  Future<void> sendDeliveryReceipt(DeliveryReceiptPayload payload) async {
    final response = await _client.post(
      ApiEndpoints.delivered,
      data: payload.toJson(),
      retryOptions: const RetryOptions(retries: 2, timeout: Duration(seconds: 10)),
    );

    if (!response.isSuccessful) {
      throw ApiException('Delivery receipt failed with ${response.statusCode}');
    }
  }

  /// Edit message
  Future<void> editMessageForEveryone(EditMessagePayload payload) async {
    final response = await _client.post(
      ApiEndpoints.edit,
      data: payload.toJson(),
      retryOptions: const RetryOptions(retries: 2, timeout: Duration(seconds: 10)),
    );

    if (!response.isSuccessful) {
      throw ApiException('Edit message failed with ${response.statusCode}');
    }
  }

  /// Delete message
  Future<void> deleteMessageForEveryone(DeleteMessagePayload payload) async {
    final response = await _client.post(
      ApiEndpoints.delete,
      data: payload.toJson(),
      retryOptions: const RetryOptions(retries: 2, timeout: Duration(seconds: 10)),
    );

    if (!response.isSuccessful) {
      throw ApiException('Delete message failed with ${response.statusCode}');
    }
  }

  /// Mark messages as seen
  Future<int> markMessagesSeen(String user, String chatId, {String? deviceId}) async {
    final normalized = user.trim().toLowerCase();

    final response = await _client.post<Map<String, dynamic>>(
      ApiEndpoints.markSeen,
      data: {
        'user': normalized,
        'chatId': chatId.trim().toLowerCase(),
        if (deviceId != null && deviceId.isNotEmpty) 'deviceId': deviceId,
      },
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 8)),
    );

    return (response.data?['marked'] as int?) ?? 0;
  }

  // ---------------------------------------------------------------------------
  // File Upload
  // ---------------------------------------------------------------------------

  /// Upload file (cross-platform)
  Future<UploadResponse> uploadFile(
    XFile file, {
    XFile? thumbnail,
    String? chatId,
  }) async {
    final response = await _client.uploadFile<Map<String, dynamic>>(
      ApiEndpoints.upload,
      file: file,
      thumbnail: thumbnail,
      additionalFields: {
        if (chatId != null && chatId.trim().isNotEmpty) 'chatId': chatId.trim(),
      },
      retryOptions: const RetryOptions(retries: 2, timeout: NetworkTimeouts.uploadTimeout),
    );

    if (!response.isSuccessful) {
      throw ApiException('Upload failed with ${response.statusCode}');
    }

    return UploadResponse.fromJson(response.data ?? {});
  }

  // ---------------------------------------------------------------------------
  // Device Registration
  // ---------------------------------------------------------------------------

  /// Register device for push notifications
  Future<void> registerDevice({
    required String user,
    required String? fcmToken,
    required String deviceType,
    required String platform,
    String action = 'subscribe',
  }) async {
    final payload = {
      'username': user.toLowerCase(),
      'fcmToken': fcmToken,
      'deviceType': deviceType,
      'action': action,
      'platform': platform,
    };

    await _client.post(
      ApiEndpoints.registerDevice,
      data: payload,
      retryOptions: const RetryOptions(retries: 2, timeout: Duration(seconds: 12)),
    );
  }

  /// Reset server badge
  Future<void> resetServerBadge(String user) async {
    final normalized = user.trim().toLowerCase();
    if (normalized.isEmpty) return;

    await _client.post(
      ApiEndpoints.resetBadge,
      data: {'user': normalized},
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 8)),
    );
  }

  // ---------------------------------------------------------------------------
  // Version & Misc
  // ---------------------------------------------------------------------------

  /// Get server version
  Future<({String version, List<String> notes})> getVersion() async {
    final response = await _client.post<Map<String, dynamic>>(
      ApiEndpoints.version,
      data: {'t': DateTime.now().millisecondsSinceEpoch.toString()},
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 8)),
    );

    if (!response.isSuccessful) {
      throw ApiException('Version check failed with ${response.statusCode}');
    }

    final body = response.data ?? {};
    return (
      version: (body['version'] ?? '').toString(),
      notes: ((body['notes'] ?? body['releaseNotes']) as List?)?.cast<String>() ?? [],
    );
  }

  /// Send client log
  Future<void> sendClientLog(String event, Map<String, dynamic> payload, {String? user}) async {
    final safeEvent = event.trim();
    if (safeEvent.isEmpty) return;

    await _client.post(
      ApiEndpoints.log,
      data: {
        'event': safeEvent,
        'payload': payload,
        if (user != null) 'user': user.trim(),
        'timestamp': DateTime.now().millisecondsSinceEpoch,
      },
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 8)),
    );
  }

  // ---------------------------------------------------------------------------
  // Shuttle
  // ---------------------------------------------------------------------------

  /// Get shuttle employees
  /// 
  /// [user] is required for backend authorization when session cookies are not available.
  Future<List<String>> getShuttleEmployees(String user) async {
    final normalizedUser = user.trim();
    if (normalizedUser.isEmpty) {
      throw ApiException('User is required for shuttle employees request');
    }
    
    final response = await _client.post<Map<String, dynamic>>(
      ApiEndpoints.shuttleEmployees,
      data: {
        'user': normalizedUser,
        '_ts': DateTime.now().millisecondsSinceEpoch.toString(),
      },
      retryOptions: const RetryOptions(retries: 2, timeout: Duration(seconds: 12)),
    );

    if (!response.isSuccessful) {
      throw ApiException('Shuttle employees request failed with ${response.statusCode}');
    }

    final data = response.data?['data'] as List?;
    return data?.map((item) => item.toString().trim()).where((s) => s.isNotEmpty).toList() ?? [];
  }

  /// Get shuttle stations
  /// 
  /// [user] is required for backend authorization when session cookies are not available.
  Future<List<String>> getShuttleStations(String user) async {
    final normalizedUser = user.trim();
    if (normalizedUser.isEmpty) {
      throw ApiException('User is required for shuttle stations request');
    }
    
    final response = await _client.post<Map<String, dynamic>>(
      ApiEndpoints.shuttleStations,
      data: {
        'user': normalizedUser,
        '_ts': DateTime.now().millisecondsSinceEpoch.toString(),
      },
      retryOptions: const RetryOptions(retries: 2, timeout: Duration(seconds: 12)),
    );

    if (!response.isSuccessful) {
      throw ApiException('Shuttle stations request failed with ${response.statusCode}');
    }

    final data = response.data?['data'] as List?;
    return data?.map((item) => item.toString().trim()).where((s) => s.isNotEmpty).toList() ?? [];
  }

  Future<({List<ShuttleShiftOption> options, bool canManage})>
      getShuttleShiftOptions(String user) async {
    final normalizedUser = user.trim();
    if (normalizedUser.isEmpty) {
      throw ApiException('User is required for shuttle times request');
    }

    final response = await _client.post<Map<String, dynamic>>(
      ApiEndpoints.shuttleShifts,
      data: {
        'user': normalizedUser,
        '_ts': DateTime.now().millisecondsSinceEpoch.toString(),
      },
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 8)),
    );
    if (!response.isSuccessful) {
      throw ApiException('Shuttle times request failed with ${response.statusCode}');
    }

    final body = response.data ?? const <String, dynamic>{};
    if (body['result'] != 'success') {
      throw ApiException(body['message']?.toString() ?? 'Failed to load shuttle times');
    }
    final options = (body['options'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => ShuttleShiftOption.fromJson(
              Map<String, dynamic>.from(item),
            ))
        .where((option) => option.label.isNotEmpty && option.submitValue.isNotEmpty)
        .toList();
    return (
      options: options,
      canManage: body['canManage'] == true,
    );
  }

  Future<List<ShuttleShiftOption>> saveShuttleShiftOptions(
    String user,
    List<String> times,
  ) async {
    final normalizedUser = user.trim();
    if (normalizedUser.isEmpty) {
      throw ApiException('User is required to manage shuttle times');
    }
    final response = await _client.put<Map<String, dynamic>>(
      ApiEndpoints.shuttleShifts,
      data: {'user': normalizedUser, 'times': times},
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 8)),
    );
    if (!response.isSuccessful) {
      throw ApiException('Saving shuttle times failed with ${response.statusCode}');
    }
    final body = response.data ?? const <String, dynamic>{};
    if (body['result'] != 'success') {
      throw ApiException(body['message']?.toString() ?? 'Failed to save shuttle times');
    }
    return (body['options'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => ShuttleShiftOption.fromJson(
              Map<String, dynamic>.from(item),
            ))
        .where((option) => option.label.isNotEmpty && option.submitValue.isNotEmpty)
        .toList();
  }

  /// Submit shuttle order
  ///
  /// [user] is required for backend authorization when session cookies are not available.
  Future<void> submitShuttleOrder(ShuttleOrderSubmitPayload payload, String user) async {
    final normalizedUser = user.trim();
    if (normalizedUser.isEmpty) {
      throw ApiException('User is required for shuttle order submission');
    }

    final response = await _client.post<String>(
      ApiEndpoints.shuttleOrders,
      // The caller identity travels in the body – never in the URL – so it
      // cannot leak through proxy/access logs or browser history.
      data: {...payload.toJson(), 'user': normalizedUser},
      retryOptions: const RetryOptions(retries: 2, timeout: Duration(seconds: 12)),
    );

    if (!response.isSuccessful) {
      throw ApiException('Shuttle submit failed with ${response.statusCode}');
    }

    // Validate response body
    final bodyText = (response.data ?? '').trim().toLowerCase();
    if (bodyText.isEmpty) {
      throw ApiException('Shuttle submit returned empty response');
    }

    if (bodyText == 'success' ||
        bodyText == '"success"' ||
        bodyText == 'ok' ||
        bodyText == '"ok"' ||
        bodyText.startsWith('updated-existing-')) {
      return;
    }

    // Check for HTML/login page
    if (bodyText.contains('<html') || bodyText.contains('accounts.google.com')) {
      throw ApiException('Shuttle submit was not authorized by Apps Script deployment');
    }
  }

  /// Get shuttle user orders
  Future<List<ShuttleUserOrderPayload>> getShuttleUserOrders(String user) async {
    final normalizedUser = user.trim();
    if (normalizedUser.isEmpty) return [];

    final response = await _client.post<Map<String, dynamic>>(
      ApiEndpoints.shuttleUserOrders,
      data: {
        'user': normalizedUser,
        '_ts': DateTime.now().millisecondsSinceEpoch.toString(),
      },
      retryOptions: const RetryOptions(retries: 1, timeout: NetworkTimeouts.shuttleTimeout),
    );

    if (!response.isSuccessful) {
      throw ApiException('Shuttle user orders request failed with ${response.statusCode}');
    }

    final orders = (response.data?['orders'] as List?) ?? [];
    return orders.map((item) => ShuttleUserOrderPayload.fromJson(item as Map<String, dynamic>)).toList();
  }

  // ---------------------------------------------------------------------------
  // Helpdesk
  // ---------------------------------------------------------------------------

  /// Get helpdesk user tickets (dashboard)
  /// 
  /// [user] is required for backend authorization when session cookies are not available.
  Future<HelpdeskDashboard> getHelpdeskDashboard(String user) async {
    final normalizedUser = user.trim();
    if (normalizedUser.isEmpty) {
      throw ApiException('User is required for helpdesk dashboard request');
    }
    
    final response = await _client.post<Map<String, dynamic>>(
      ApiEndpoints.helpdeskUserTickets,
      data: {'user': normalizedUser},
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 15)),
    );

    if (!response.isSuccessful) {
      throw ApiException('Helpdesk tickets request failed with ${response.statusCode}');
    }

    final data = response.data ?? {};
    // Backend returns result, ongoing, past, assigned
    if (data['result'] != 'success') {
      throw ApiException(data['message']?.toString() ?? 'שגיאה בטעינת הקריאות');
    }

    return HelpdeskDashboard.fromJson(data);
  }

  /// Create helpdesk ticket (internal with payload)
  /// 
  /// [user] is required for backend authorization when session cookies are not available.
  Future<HelpdeskTicket> _createHelpdeskTicketFromPayload(HelpdeskTicketPayload payload, String user) async {
    final normalizedUser = user.trim();
    if (normalizedUser.isEmpty) {
      throw ApiException('User is required for helpdesk ticket creation');
    }
    
    final response = await _client.post<Map<String, dynamic>>(
      ApiEndpoints.helpdeskTickets,
      data: {...payload.toJson(), 'user': normalizedUser},
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
    );

    final body = response.data ?? {};
    
    // Check for HTTP-level failure first
    if (!response.isSuccessful) {
      // Extract error message from response body if available
      final errorMessage = body['message'] as String? ?? 'שגיאה ביצירת הקריאה';
      throw ApiException(errorMessage);
    }
    
    // Check for application-level error (result != 'success')
    if (body['result'] == 'error') {
      final errorMessage = body['message'] as String? ?? 'שגיאה ביצירת הקריאה';
      throw ApiException(errorMessage);
    }

    // Extract ticket from response (backend returns { result: 'success', ticket: {...} })
    final ticketData = body['ticket'] as Map<String, dynamic>? ?? body;
    return HelpdeskTicket.fromJson(ticketData);
  }

  /// Update helpdesk ticket status
  /// 
  /// [user] is required for backend authorization when session cookies are not available.
  Future<void> updateHelpdeskTicketStatus(int ticketId, String status, String user) async {
    final normalizedUser = user.trim();
    final normalizedStatus = status.trim();
    if (normalizedUser.isEmpty) {
      throw ApiException('User is required for helpdesk ticket status update');
    }
    if (normalizedStatus.isEmpty) {
      throw ApiException('Status is required for helpdesk ticket status update');
    }
    
    final response = await _client.put<Map<String, dynamic>>(
      '${ApiEndpoints.helpdeskTickets}/$ticketId/status',
      data: {'status': normalizedStatus, 'user': normalizedUser},
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
    );

    final body = response.data ?? {};
    
    if (!response.isSuccessful) {
      final errorMessage = body['message'] as String? ?? 'שגיאה בעדכון סטטוס הקריאה';
      throw ApiException(errorMessage);
    }
    
    if (body['result'] == 'error') {
      final errorMessage = body['message'] as String? ?? 'שגיאה בעדכון סטטוס הקריאה';
      throw ApiException(errorMessage);
    }
  }

  /// Assign a handler to a helpdesk ticket (Editor/Admin only)
  ///
  /// Pass [handlerUsername] as null to unassign the current handler.
  /// [user] is required for backend authorization when session cookies are not available.
  Future<void> assignHelpdeskHandler(int ticketId, String? handlerUsername, String user) async {
    final normalizedUser = user.trim();
    if (normalizedUser.isEmpty) {
      throw ApiException('User is required for helpdesk handler assignment');
    }

    final response = await _client.post<Map<String, dynamic>>(
      '${ApiEndpoints.helpdeskTickets}/$ticketId/handler',
      data: {
        'handler_username': handlerUsername,
        'user': normalizedUser,
      },
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
    );

    final body = response.data ?? {};

    if (!response.isSuccessful) {
      final errorMessage = body['message'] as String? ?? 'שגיאה בשיוך מטפל';
      throw ApiException(errorMessage);
    }

    if (body['result'] == 'error') {
      final errorMessage = body['message'] as String? ?? 'שגיאה בשיוך מטפל';
      throw ApiException(errorMessage);
    }
  }

  /// Transfer a helpdesk ticket to another department (Editor/Admin only).
  Future<void> transferHelpdeskTicketDepartment(
    int ticketId,
    int departmentId,
    String user,
  ) async {
    final normalizedUser = user.trim();
    if (normalizedUser.isEmpty) {
      throw ApiException('User is required for helpdesk ticket transfer');
    }
    if (departmentId <= 0) {
      throw ApiException('Department is required for helpdesk ticket transfer');
    }

    final response = await _client.patch<Map<String, dynamic>>(
      '${ApiEndpoints.helpdeskTickets}/$ticketId/department',
      data: {
        'department_id': departmentId,
        'user': normalizedUser,
      },
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
    );

    final body = response.data ?? {};

    if (!response.isSuccessful) {
      final errorMessage = body['message'] as String? ?? 'שגיאה בהעברת הקריאה למחלקה אחרת';
      throw ApiException(errorMessage);
    }

    if (body['result'] == 'error') {
      final errorMessage = body['message'] as String? ?? 'שגיאה בהעברת הקריאה למחלקה אחרת';
      throw ApiException(errorMessage);
    }
  }

  /// Get helpdesk ticket history
  /// 
  /// [user] is required for backend authorization when session cookies are not available.
  Future<List<HelpdeskStatusHistoryEntry>> getHelpdeskTicketHistory(int ticketId, String user) async {
    final normalizedUser = user.trim();
    if (normalizedUser.isEmpty) {
      throw ApiException('User is required for helpdesk ticket history request');
    }
    
    final response = await _client.post<Map<String, dynamic>>(
      '${ApiEndpoints.helpdeskTickets}/$ticketId/history',
      data: {'user': normalizedUser},
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
    );

    final body = response.data ?? {};
    
    if (!response.isSuccessful) {
      final errorMessage = body['message'] as String? ?? 'שגיאה בטעינת היסטוריית הקריאה';
      throw ApiException(errorMessage);
    }
    
    if (body['result'] == 'error') {
      final errorMessage = body['message'] as String? ?? 'שגיאה בטעינת היסטוריית הקריאה';
      throw ApiException(errorMessage);
    }

    final history = (body['history'] as List?) ?? [];
    return history.map((item) => HelpdeskStatusHistoryEntry.fromJson(item as Map<String, dynamic>)).toList();
  }

  /// Get helpdesk ticket handler assignment history
  ///
  /// [user] is required for backend authorization when session cookies are not available.
  Future<List<HelpdeskHandlerHistoryEntry>> getHelpdeskTicketHandlerHistory(int ticketId, String user) async {
    final normalizedUser = user.trim();
    if (normalizedUser.isEmpty) {
      throw ApiException('User is required for helpdesk handler history request');
    }

    final response = await _client.post<Map<String, dynamic>>(
      '${ApiEndpoints.helpdeskTickets}/$ticketId/handler-history',
      data: {'user': normalizedUser},
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
    );

    final body = response.data ?? {};

    if (!response.isSuccessful) {
      final errorMessage = body['message'] as String? ?? 'שגיאה בטעינת היסטוריית המטפלים';
      throw ApiException(errorMessage);
    }

    if (body['result'] == 'error') {
      final errorMessage = body['message'] as String? ?? 'שגיאה בטעינת היסטוריית המטפלים';
      throw ApiException(errorMessage);
    }

    final history = (body['history'] as List?) ?? [];
    return history.map((item) => HelpdeskHandlerHistoryEntry.fromJson(item as Map<String, dynamic>)).toList();
  }

  /// Get helpdesk ticket notes
  /// 
  /// [user] is required for backend authorization when session cookies are not available.
  Future<List<HelpdeskNote>> getHelpdeskTicketNotes(int ticketId, String user) async {
    final normalizedUser = user.trim();
    if (normalizedUser.isEmpty) {
      throw ApiException('User is required for helpdesk ticket notes request');
    }
    
    final response = await _client.post<Map<String, dynamic>>(
      '${ApiEndpoints.helpdeskTickets}/$ticketId/notes/list',
      data: {'user': normalizedUser},
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
    );

    final body = response.data ?? {};
    
    if (!response.isSuccessful) {
      final errorMessage = body['message'] as String? ?? 'שגיאה בטעינת תגובות הקריאה';
      throw ApiException(errorMessage);
    }
    
    if (body['result'] == 'error') {
      final errorMessage = body['message'] as String? ?? 'שגיאה בטעינת תגובות הקריאה';
      throw ApiException(errorMessage);
    }

    final notes = (body['notes'] as List?) ?? [];
    return notes.map((item) => HelpdeskNote.fromJson(item as Map<String, dynamic>)).toList();
  }

  /// Add helpdesk ticket note
  /// 
  /// [user] is required for backend authorization when session cookies are not available.
  Future<HelpdeskNote> addHelpdeskTicketNote(int ticketId, String noteText, String user, {XFile? attachment}) async {
    final normalizedUser = user.trim();
    if (normalizedUser.isEmpty) {
      throw ApiException('User is required for helpdesk note creation');
    }
    
    if (attachment != null) {
      final response = await _client.uploadFile<Map<String, dynamic>>(
        '${ApiEndpoints.helpdeskTickets}/$ticketId/notes',
        file: attachment,
        fieldName: 'attachment',
        additionalFields: {'note_text': noteText, 'user': normalizedUser},
        retryOptions: const RetryOptions(retries: 1, timeout: NetworkTimeouts.uploadTimeout),
      );

      final body = response.data ?? {};
      
      if (!response.isSuccessful) {
        final errorMessage = body['message'] as String? ?? 'שגיאה בהוספת תגובה';
        throw ApiException(errorMessage);
      }
      
      if (body['result'] == 'error') {
        final errorMessage = body['message'] as String? ?? 'שגיאה בהוספת תגובה';
        throw ApiException(errorMessage);
      }

      final noteData = body['note'] as Map<String, dynamic>? ?? body;
      return HelpdeskNote.fromJson(noteData);
    } else {
      final response = await _client.post<Map<String, dynamic>>(
        '${ApiEndpoints.helpdeskTickets}/$ticketId/notes',
        data: {'note_text': noteText, 'user': normalizedUser},
        retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
      );

      final body = response.data ?? {};
      
      if (!response.isSuccessful) {
        final errorMessage = body['message'] as String? ?? 'שגיאה בהוספת תגובה';
        throw ApiException(errorMessage);
      }
      
      if (body['result'] == 'error') {
        final errorMessage = body['message'] as String? ?? 'שגיאה בהוספת תגובה';
        throw ApiException(errorMessage);
      }

      final noteData = body['note'] as Map<String, dynamic>? ?? body;
      return HelpdeskNote.fromJson(noteData);
    }
  }

  /// Get helpdesk locations for dropdown
  /// 
  /// [user] is required for backend authorization when session cookies are not available.
  Future<List<String>> getHelpdeskLocations(String user) async {
    final normalizedUser = user.trim();
    if (normalizedUser.isEmpty) {
      throw ApiException('User is required for helpdesk locations request');
    }
    
    final response = await _client.post<Map<String, dynamic>>(
      ApiEndpoints.helpdeskLocations,
      data: {'user': normalizedUser},
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
    );

    if (!response.isSuccessful) {
      throw ApiException('Helpdesk locations request failed with ${response.statusCode}');
    }

    final locations = response.data?['locations'] as List?;
    return locations?.map((e) => e.toString()).toList() ?? [];
  }

  /// Upload helpdesk attachment (cross-platform)
  Future<String> uploadHelpdeskAttachment(XFile file) async {
    final response = await _client.uploadFile<Map<String, dynamic>>(
      ApiEndpoints.upload,
      file: file,
      fieldName: 'file',
      retryOptions: const RetryOptions(retries: 2, timeout: NetworkTimeouts.uploadTimeout),
    );

    if (!response.isSuccessful) {
      throw ApiException('Helpdesk attachment upload failed with ${response.statusCode}');
    }

    final url = response.data?['url'] as String? ?? response.data?['fileUrl'] as String?;
    if (url == null || url.isEmpty) {
      throw ApiException('No URL returned from upload');
    }
    return url;
  }

  /// Get department-specific ticket form config.
  Future<HelpdeskDepartmentTicketFormConfig>
      getHelpdeskDepartmentTicketFormConfig(
      String user, String department) async {
    final normalizedUser = user.trim();
    if (normalizedUser.isEmpty) throw ApiException('User is required');

    final encodedDept = Uri.encodeComponent(department.trim());
    if (encodedDept.isEmpty) {
      return const HelpdeskDepartmentTicketFormConfig();
    }

    final response = await _client.post<Map<String, dynamic>>(
      '${ApiEndpoints.helpdeskDepartmentsTicketForm}/$encodedDept/ticket-form',
      data: {'user': normalizedUser},
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 8)),
    );

    if (!response.isSuccessful) {
      // Non-critical — treat as empty form on failure
      return const HelpdeskDepartmentTicketFormConfig();
    }

    final body = response.data ?? {};
    if (body['result'] != 'success') {
      return const HelpdeskDepartmentTicketFormConfig();
    }
    return HelpdeskDepartmentTicketFormConfig.fromJson(body);
  }

  /// Backward-compatible helper returning only custom fields.
  Future<List<HelpdeskTicketFormField>> getHelpdeskDepartmentTicketForm(
      String user, String department) async {
    final config = await getHelpdeskDepartmentTicketFormConfig(user, department);
    return config.fields;
  }


  Future<List<HelpdeskDepartmentEntry>> getActiveHelpdeskDepartments() async {
    try {
      final response = await _client.post<dynamic>(
        ApiEndpoints.helpdeskDepartmentsActive,
        retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
      );

      if (!response.isSuccessful) {
        throw ApiException(
          _extractErrorMessage(response.data, 'שגיאה בטעינת המחלקות'),
        );
      }

      final data = _coerceJsonMap(response.data);
      final list = _coerceMapList(data['departments']);
      return list.map(HelpdeskDepartmentEntry.fromJson).toList();
    } on ApiException {
      rethrow;
    } catch (e) {
      throw ApiException('שגיאה בעיבוד נתוני המחלקות');
    }
  }

  /// Get all helpdesk departments (Admin only).
  Future<List<HelpdeskDepartmentEntry>> getAllHelpdeskDepartments() async {
    final response = await _client.post<Map<String, dynamic>>(
      ApiEndpoints.helpdeskDepartmentsList,
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
    );

    if (!response.isSuccessful) {
      final msg = response.data?['message'] as String? ?? 'שגיאה בטעינת המחלקות';
      throw ApiException(msg);
    }

    final list = response.data?['departments'] as List? ?? [];
    return list
        .map((e) => HelpdeskDepartmentEntry.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// Add a new helpdesk department (Admin only).
  Future<int> addHelpdeskDepartment(String user, {
    required String name,
    String? icon,
    String status = 'active',
    int sortOrder = 0,
    List<HelpdeskTicketStatus> ticketStatuses = const [],
    List<HelpdeskTicketFormField> ticketForm = const [],
    HelpdeskInitialFormConfig initialForm = const HelpdeskInitialFormConfig(),
  }) async {
    final normalizedUser = user.trim();
    if (normalizedUser.isEmpty) throw ApiException('User is required');

    final response = await _client.post<Map<String, dynamic>>(
      ApiEndpoints.helpdeskDepartments,
      data: {
        'user': normalizedUser,
        'name': name,
        'icon': icon,
        'status': status,
        'sortOrder': sortOrder,
        'ticketStatuses': ticketStatuses.map((status) => status.toJson()).toList(),
        'ticketForm': ticketForm.map((f) => f.toJson()).toList(),
        'initialForm': initialForm.toJson(),
      },
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
    );

    final body = response.data ?? {};
    if (!response.isSuccessful || body['result'] == 'error') {
      throw ApiException(body['message'] as String? ?? 'שגיאה בהוספת המחלקה');
    }
    return (body['id'] as num?)?.toInt() ?? 0;
  }

  /// Update a helpdesk department (Admin only).
  Future<void> updateHelpdeskDepartment(String user, int deptId, {
    String? name,
    String? icon,
    String? status,
    int? sortOrder,
    List<HelpdeskTicketStatus>? ticketStatuses,
    List<HelpdeskTicketFormField>? ticketForm,
    HelpdeskInitialFormConfig? initialForm,
  }) async {
    final normalizedUser = user.trim();
    if (normalizedUser.isEmpty) throw ApiException('User is required');

    final data = <String, dynamic>{'user': normalizedUser};
    if (name != null) data['name'] = name;
    if (icon != null) data['icon'] = icon;
    if (status != null) data['status'] = status;
    if (sortOrder != null) data['sortOrder'] = sortOrder;
    if (ticketStatuses != null) {
      data['ticketStatuses'] =
          ticketStatuses.map((status) => status.toJson()).toList();
    }
    if (ticketForm != null) {
      data['ticketForm'] = ticketForm.map((f) => f.toJson()).toList();
    }
    if (initialForm != null) {
      data['initialForm'] = initialForm.toJson();
    }

    final response = await _client.put<Map<String, dynamic>>(
      '${ApiEndpoints.helpdeskDepartments}/$deptId',
      data: data,
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
    );

    final body = response.data ?? {};
    if (!response.isSuccessful || body['result'] == 'error') {
      throw ApiException(body['message'] as String? ?? 'שגיאה בעדכון המחלקה');
    }
  }

  /// Delete a helpdesk department (Admin only).
  Future<void> deleteHelpdeskDepartment(String user, int deptId) async {
    final normalizedUser = user.trim();
    if (normalizedUser.isEmpty) throw ApiException('User is required');

    final response = await _client.delete<Map<String, dynamic>>(
      '${ApiEndpoints.helpdeskDepartments}/$deptId',
      data: {'user': normalizedUser},
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
    );

    final body = response.data ?? {};
    if (!response.isSuccessful || body['result'] == 'error') {
      throw ApiException(body['message'] as String? ?? 'שגיאה במחיקת המחלקה');
    }
  }

  /// Get permission entries for a department (Admin only).
  Future<List<DepartmentUserPermission>> getDepartmentPermissions(
      String user, int deptId) async {
    final normalizedUser = user.trim();
    if (normalizedUser.isEmpty) throw ApiException('User is required');

    try {
      final response = await _client.post<dynamic>(
        '${ApiEndpoints.helpdeskDepartments}/$deptId/permissions/list',
        data: {'user': normalizedUser},
        retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
      );
      if (!response.isSuccessful) {
        throw ApiException(
          _extractErrorMessage(response.data, 'שגיאה בטעינת הרשאות המחלקה'),
        );
      }
      final data = _coerceJsonMap(response.data);
      return _coerceMapList(data['permissions'])
          .map(DepartmentUserPermission.fromJson)
          .toList();
    } on ApiException {
      rethrow;
    } catch (e) {
      throw ApiException('שגיאה בעיבוד הרשאות המחלקה');
    }
  }

  /// Replace permission entries for a department (Admin only).
  Future<void> setDepartmentPermissions(
      String user, int deptId, List<DepartmentUserPermission> permissions) async {
    final normalizedUser = user.trim();
    if (normalizedUser.isEmpty) throw ApiException('User is required');

    final response = await _client.post<dynamic>(
      '${ApiEndpoints.helpdeskDepartments}/$deptId/permissions',
      data: {
        'user': normalizedUser,
        'permissions': permissions.map((p) => p.toJson()).toList(),
      },
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
    );
    if (!response.isSuccessful) {
      throw ApiException(
        _extractErrorMessage(response.data, 'שגיאה בשמירת הרשאות המחלקה'),
      );
    }
  }

  /// Get departments accessible to the current user, with per-department role.
  Future<List<HelpdeskDepartmentEntry>> getUserAccessibleDepartments() async {
    try {
      final response = await _client.post<dynamic>(
        ApiEndpoints.helpdeskUserDepartments,
        retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
      );
      if (!response.isSuccessful) {
        throw ApiException(
          _extractErrorMessage(response.data, 'שגיאה בטעינת המחלקות'),
        );
      }
      final data = _coerceJsonMap(response.data);
      return _coerceMapList(data['departments'])
          .map(HelpdeskDepartmentEntry.fromJson)
          .toList();
    } on ApiException {
      rethrow;
    } catch (e) {
      throw ApiException('שגיאה בעיבוד נתוני המחלקות');
    }
  }

  /// Get helpdesk departments for admin CRUD flows.
  Future<List<HelpdeskDepartment>> fetchHelpdeskDepartments(String user) async {
    final normalizedUser = user.trim();
    if (normalizedUser.isEmpty) throw ApiException('User is required');

    final response = await _client.post<Map<String, dynamic>>(
      ApiEndpoints.helpdeskDepartmentsList,
      data: {'user': normalizedUser},
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
    );
    if (!response.isSuccessful) {
      throw ApiException(
        _extractErrorMessage(response.data, 'שגיאה בטעינת המחלקות'),
      );
    }

    final data = response.data ?? {};
    final rawList = data['departments'];
    if (rawList is! List) return [];
    return rawList
        .whereType<Map>()
        .map((e) => HelpdeskDepartment.fromJson(
              e.map((key, value) => MapEntry(key.toString(), value)),
            ))
        .toList();
  }

  /// Get helpdesk users for admin CRUD flows.
  Future<List<HelpdeskUser>> fetchHelpdeskUsers({
    String? department,
  }) async {
    final normalizedDepartment = department?.trim();
    const handlerDebugSource = 'ChatApiService';
    if (kDebugMode) {
      debugPrint(
        '[HelpdeskDebug][ChatApiService.fetchHelpdeskUsers] request '
        '{source: $handlerDebugSource, '
        'department: ${normalizedDepartment?.isNotEmpty == true ? normalizedDepartment : 'null'}, '
        'path: ${ApiEndpoints.helpdeskUsers}}',
      );
    }

    try {
      final response = await _client.post<dynamic>(
        ApiEndpoints.helpdeskUsersList,
        data: {
          if (normalizedDepartment != null && normalizedDepartment.isNotEmpty)
            'department': normalizedDepartment,
        },
        retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
      );
      if (!response.isSuccessful) {
        throw ApiException(
          _extractErrorMessage(response.data, 'שגיאה בטעינת משתמשי המוקד'),
        );
      }

      final data = _coerceJsonMap(response.data);
      if (kDebugMode) {
        debugPrint(
          '[HelpdeskDebug][ChatApiService.fetchHelpdeskUsers] response '
          '{source: $handlerDebugSource, '
          'department: ${normalizedDepartment?.isNotEmpty == true ? normalizedDepartment : 'null'}, '
          'uri: ${response.requestOptions.uri}, status: ${response.statusCode}, '
          'result: ${data['result']}, message: ${data['message']}, body: $data}',
        );
      }
      if (data['result'] == 'error') {
        throw ApiException(
          _extractErrorMessage(data, 'שגיאה בטעינת משתמשי המוקד'),
        );
      }
      final rawList = data['users'] ?? data['helpdeskUsers'] ?? data['data'];
      final users = _coerceMapList(rawList).map(HelpdeskUser.fromJson).toList();
      if (kDebugMode) {
        debugPrint(
          '[HelpdeskDebug][ChatApiService.fetchHelpdeskUsers] parsed '
          '{source: $handlerDebugSource, '
          'department: ${normalizedDepartment?.isNotEmpty == true ? normalizedDepartment : 'null'}, '
          'usersCount: ${users.length}, users: $users}',
        );
      }
      return users;
    } on ApiException {
      rethrow;
    } catch (e) {
      if (kDebugMode) {
        debugPrint(
          '[HelpdeskDebug][ChatApiService.fetchHelpdeskUsers] error '
          '{source: $handlerDebugSource, '
          'department: ${normalizedDepartment?.isNotEmpty == true ? normalizedDepartment : 'null'}, error: $e}',
        );
      }
      throw ApiException('שגיאה בעיבוד נתוני משתמשי המוקד');
    }
  }

  /// Create a helpdesk user.
  Future<void> createHelpdeskUser({
    required String username,
    required String role,
    required List<String> departments,
    required String status,
  }) async {
    final response = await _client.post<Map<String, dynamic>>(
      ApiEndpoints.helpdeskUsers,
      data: {
        'username': username.trim(),
        'role': _normalizeHelpdeskRoleValue(role),
        'departments': departments.map((d) => d.trim()).toList(),
        'status': _normalizeHelpdeskStatusValue(status),
      },
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
    );
    if (!response.isSuccessful) {
      throw ApiException(
        _extractErrorMessage(response.data, 'שגיאה ביצירת משתמש מוקד'),
      );
    }
  }

  /// Update a helpdesk user.
  Future<void> updateHelpdeskUser(
    int id, {
    required String username,
    required String role,
    required List<String> departments,
    required String status,
  }) async {
    final response = await _client.put<Map<String, dynamic>>(
      '${ApiEndpoints.helpdeskUsers}/$id',
      data: {
        'username': username.trim(),
        'role': _normalizeHelpdeskRoleValue(role),
        'departments': departments.map((d) => d.trim()).toList(),
        'status': _normalizeHelpdeskStatusValue(status),
      },
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
    );
    if (!response.isSuccessful) {
      throw ApiException(
        _extractErrorMessage(response.data, 'שגיאה בעדכון משתמש מוקד'),
      );
    }
  }

  /// Toggle a helpdesk user status.
  Future<void> toggleHelpdeskUserStatus(
    int id,
    String newStatus,
  ) async {
    final response = await _client.patch<Map<String, dynamic>>(
      '${ApiEndpoints.helpdeskUsers}/$id/status',
      data: {'status': _normalizeHelpdeskStatusValue(newStatus)},
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
    );
    if (!response.isSuccessful) {
      throw ApiException(
        _extractErrorMessage(response.data, 'שגיאה בעדכון סטטוס המשתמש'),
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Convenience Methods (for Flutter screens)
  // ---------------------------------------------------------------------------

  /// Get shuttle routes (wrapper for compatibility)
  Future<List<Map<String, dynamic>>> getShuttleRoutes() async {
    // This would need a backend endpoint - for now return empty
    // The shuttle feature in this app uses a different flow
    return [];
  }

  /// Get shuttle user bookings
  Future<List<Map<String, dynamic>>> getShuttleUserBookings() async {
    // This would need a backend endpoint - for now return empty
    return [];
  }

  /// Book shuttle
  Future<void> bookShuttle({
    required String routeId,
    required String date,
    required int passengers,
  }) async {
    // Use existing submitShuttleOrder when implemented
    throw UnimplementedError('Use submitShuttleOrder instead');
  }

  /// Cancel shuttle booking
  Future<void> cancelShuttleBooking(String bookingId) async {
    // This would need a backend endpoint
    throw UnimplementedError('Backend endpoint needed');
  }

  /// Get helpdesk tickets (convenience wrapper)
  /// 
  /// [user] is required for backend authorization when session cookies are not available.
  Future<List<HelpdeskTicket>> getHelpdeskTickets(String user) async {
    final dashboard = await getHelpdeskDashboard(user);
    return dashboard.tickets;
  }

  /// Create helpdesk ticket (convenience wrapper with named params)
  /// 
  /// [user] is required for backend authorization when session cookies are not available.
  Future<HelpdeskTicket> createHelpdeskTicket({
    required String user,
    required String subject,
    required String description,
    required String department,
    required String priority,
    String? location,
    String? phone,
    String? attachmentUrl,
    Map<String, dynamic> customFields = const {},
  }) async {
    final payload = HelpdeskTicketPayload(
      subject: subject,
      description: description,
      department: department,
      priority: priority,
      location: location,
      phone: phone,
      attachmentUrl: attachmentUrl,
      customFields: customFields,
    );
    return _createHelpdeskTicketFromPayload(payload, user);
  }

  /// Add helpdesk comment (wrapper)
  /// 
  /// [user] is required for backend authorization when session cookies are not available.
  Future<void> addHelpdeskComment(String ticketId, String comment, String user) async {
    await addHelpdeskTicketNote(int.parse(ticketId), comment, user);
  }

  /// Get ticket history (wrapper)
  /// 
  /// [user] is required for backend authorization when session cookies are not available.
  Future<List<HelpdeskStatusHistory>> getTicketHistory(String ticketId, String user) async {
    final entries = await getHelpdeskTicketHistory(int.parse(ticketId), user);
    return entries.map((e) => HelpdeskStatusHistory(
      id: e.id,
      oldStatus: e.oldStatus,
      newStatus: e.newStatus,
      changedBy: e.changedBy,
      createdAt: e.createdAt,
    )).toList();
  }

  /// Register an FCM (Android) / APNs (iOS) device push token with the
  /// backend so the server can deliver pushes to this device via Firebase
  /// Admin.
  ///
  /// Uses the Flutter-only endpoint `/flutter/register-fcm`. The Angular
  /// frontend continues to use `/register-device` for web-push subscriptions
  /// — the two pipelines are independent on the server.
  Future<void> registerDeviceToken({
    required String username,
    required String token,
    required String platform,
  }) async {
    final normalizedUser = username.trim().toLowerCase();
    if (normalizedUser.isEmpty || token.isEmpty) return;

    final payload = <String, dynamic>{
      'username': normalizedUser,
      'fcmToken': token,
      'platform': _normalizeRegisterDevicePlatform(platform),
    };

    final response = await _client.post<Map<String, dynamic>>(
      ApiEndpoints.registerFlutterFcm,
      data: payload,
      retryOptions: const RetryOptions(retries: 2, timeout: Duration(seconds: 12)),
    );
    if (!response.isSuccessful) {
      throw ApiException(_pushRegistrationFailureMessage(
        response.data,
        response.statusCode,
        'registration',
      ));
    }
  }

  /// Log a Flutter push registration debug step to the backend.
  ///
  /// This is intentionally best-effort: callers use it for visibility into
  /// iOS APNs/FCM/backend registration progress, so logging failures must not
  /// break the registration flow itself. Raw tokens are not sent here.
  Future<void> logFlutterPushRegistrationStep({
    required String action,
    required String status,
    String? username,
    String? platform,
    String? message,
    int? tokenLength,
    String? fullResponse,
  }) async {
    final payload = <String, dynamic>{
      'action': action,
      'status': status,
      // Normalize defensively so all callers produce the same backend key.
      if (username != null && username.trim().isNotEmpty)
        'username': username.trim().toLowerCase(),
      if (platform != null && platform.trim().isNotEmpty)
        'platform': _normalizeRegisterDevicePlatform(platform),
      if (message != null && message.trim().isNotEmpty) 'message': message.trim(),
      if (tokenLength != null && tokenLength > 0) 'tokenLength': tokenLength,
      if (fullResponse != null && fullResponse.trim().isNotEmpty)
        'fullResponse': fullResponse.trim(),
    };

    try {
      await _client.post<Map<String, dynamic>>(
        ApiEndpoints.flutterRegistrationDebug,
        data: payload,
        retryOptions: const RetryOptions(retries: 0, timeout: _debugLogTimeout),
      );
    } catch (_) {
      // Debug logging is best-effort only.
    }
  }

  /// Unregister an FCM/APNs device token (called on logout).
  Future<void> unregisterDeviceToken({
    required String username,
    required String token,
    required String platform,
  }) async {
    final normalizedUser = username.trim().toLowerCase();
    if (normalizedUser.isEmpty || token.isEmpty) return;

    final payload = <String, dynamic>{
      'username': normalizedUser,
      'fcmToken': token,
      'platform': _normalizeRegisterDevicePlatform(platform),
    };

    final response = await _client.post<Map<String, dynamic>>(
      ApiEndpoints.unregisterFlutterFcm,
      data: payload,
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 8)),
    );
    if (!response.isSuccessful) {
      throw ApiException(_pushRegistrationFailureMessage(
        response.data,
        response.statusCode,
        'unregistration',
      ));
    }
  }

  String _pushRegistrationFailureMessage(
    Map<String, dynamic>? body,
    int? statusCode,
    String action,
  ) {
    final message = (body?['message'] ?? body?['error'] ?? '').toString().trim();
    if (message.isNotEmpty) return message;
    return 'FCM token $action failed with $statusCode';
  }

  /// Normalize the Flutter platform name to the values the backend
  /// expects ('android', 'ios').
  String _normalizeRegisterDevicePlatform(String platform) {
    switch (platform.toLowerCase()) {
      case 'android':
        return 'android';
      case 'ios':
        return 'ios';
      default:
        return platform.toLowerCase();
    }
  }

  // ---------------------------------------------------------------------------
  // Convenience Methods for ChatStoreService
  // ---------------------------------------------------------------------------

  /// Send direct message with named parameters (wrapper for sendDirectMessage)
  ///
  /// [sender] is the currently signed-in user — it MUST match the session
  /// cookie or the backend's `requireAuthorizedUser` middleware returns 403.
  /// [recipient] is the other party in the 1:1 conversation and is sent as
  /// `originalSender` (matching the Angular client's payload shape).
  ///
  /// [messageId] should be the same id used for the optimistic local insertion
  /// so that the socket/SSE echo from the server dedupes against the local
  /// bubble instead of producing a duplicate "incoming from me" message.
  Future<void> sendDirectMessageWithParams({
    required String sender,
    required String senderName,
    required String recipient,
    required String body,
    String? imageUrl,
    String? fileUrl,
    String? replyToMessageId,
    String? messageId,
  }) async {
    final id = messageId ??
        '${DateTime.now().millisecondsSinceEpoch}-${DateTime.now().microsecond}';
    final payload = ReplyPayload(
      user: sender,
      senderName: senderName,
      reply: body,
      imageUrl: imageUrl,
      fileUrl: fileUrl,
      originalSender: recipient,
      messageId: id,
      replyToMessageId: replyToMessageId,
    );
    await sendDirectMessage(payload);
  }

  /// Send group message (wrapper using ReplyPayload with group fields)
  ///
  /// [sender] is the currently signed-in user (matches session). [recipients]
  /// is the full group member list; the caller should also pass
  /// [membersToNotify] excluding [sender] so the server doesn't fan out a
  /// notification back to the author.
  ///
  /// [messageId] should be the same id used for the optimistic local insertion
  /// so that the socket/SSE echo dedupes against the local bubble.
  Future<void> sendGroupMessage({
    required String sender,
    required String senderName,
    required String groupId,
    required String groupName,
    required List<String> recipients,
    required List<String> membersToNotify,
    required String body,
    String? groupCreatedBy,
    List<String>? groupAdmins,
    int? groupUpdatedAt,
    GroupType? groupType,
    String? imageUrl,
    String? fileUrl,
    String? replyToMessageId,
    String? messageId,
  }) async {
    final id = messageId ??
        '${DateTime.now().millisecondsSinceEpoch}-${DateTime.now().microsecond}';
    final originalSender = membersToNotify.isNotEmpty
        ? membersToNotify.first
        : (recipients.isNotEmpty ? recipients.first : groupId);
    final payload = ReplyPayload(
      user: sender,
      senderName: senderName,
      reply: body,
      imageUrl: imageUrl,
      fileUrl: fileUrl,
      originalSender: originalSender,
      messageId: id,
      groupId: groupId,
      groupName: groupName,
      groupMembers: recipients,
      groupCreatedBy: groupCreatedBy,
      groupAdmins: groupAdmins,
      groupUpdatedAt: groupUpdatedAt,
      groupType: groupType,
      groupSenderName: senderName,
      membersToNotify: membersToNotify,
      replyToMessageId: replyToMessageId,
    );
    await sendDirectMessage(payload);
  }

  /// Add reaction to a message
  Future<void> addReaction(
    String messageId,
    String emoji,
    String user, {
    String? targetUser,
    String? groupId,
    String? groupName,
    List<String>? groupMembers,
    String? groupCreatedBy,
    List<String>? groupAdmins,
    int? groupUpdatedAt,
    GroupType? groupType,
  }) async {
    final payload = ReactionPayload(
      targetMessageId: messageId,
      emoji: emoji,
      reactor: user,
      reactorName: user,
      targetUser: targetUser,
      groupId: groupId,
      groupName: groupName,
      groupMembers: groupMembers,
      groupCreatedBy: groupCreatedBy,
      groupAdmins: groupAdmins,
      groupUpdatedAt: groupUpdatedAt,
      groupType: groupType,
    );
    await sendReaction(payload);
  }

  /// Remove reaction from a message
  Future<void> removeReaction(
    String messageId,
    String emoji,
    String user, {
    String? targetUser,
    String? groupId,
    String? groupName,
    List<String>? groupMembers,
    String? groupCreatedBy,
    List<String>? groupAdmins,
    int? groupUpdatedAt,
    GroupType? groupType,
  }) async {
    // Removing a reaction uses the same endpoint with empty emoji or special action
    final payload = ReactionPayload(
      targetMessageId: messageId,
      emoji: '', // Empty to remove
      reactor: user,
      reactorName: user,
      targetUser: targetUser,
      groupId: groupId,
      groupName: groupName,
      groupMembers: groupMembers,
      groupCreatedBy: groupCreatedBy,
      groupAdmins: groupAdmins,
      groupUpdatedAt: groupUpdatedAt,
      groupType: groupType,
    );
    await sendReaction(payload);
  }

  /// Edit a message
  Future<void> editMessage(
    String messageId,
    String newBody,
    String user, {
    String? recipient,
    List<String>? recipients,
    String? groupId,
    String? groupName,
    List<String>? groupMembers,
    String? groupCreatedBy,
    List<String>? groupAdmins,
    int? groupUpdatedAt,
    GroupType? groupType,
  }) async {
    final payload = EditMessagePayload(
      sender: user,
      messageId: messageId,
      body: newBody,
      editedAt: DateTime.now().millisecondsSinceEpoch,
      recipient: recipient,
      recipients: recipients,
      groupId: groupId,
      groupName: groupName,
      groupMembers: groupMembers,
      groupCreatedBy: groupCreatedBy,
      groupAdmins: groupAdmins,
      groupUpdatedAt: groupUpdatedAt,
      groupType: groupType,
    );
    await editMessageForEveryone(payload);
  }

  /// Delete a message
  Future<void> deleteMessage(
    String messageId,
    String user, {
    String? recipient,
    List<String>? recipients,
    String? groupId,
    String? groupName,
    List<String>? groupMembers,
    String? groupCreatedBy,
    List<String>? groupAdmins,
    int? groupUpdatedAt,
    GroupType? groupType,
  }) async {
    final payload = DeleteMessagePayload(
      sender: user,
      messageId: messageId,
      deletedAt: DateTime.now().millisecondsSinceEpoch,
      recipient: recipient,
      recipients: recipients,
      groupId: groupId,
      groupName: groupName,
      groupMembers: groupMembers,
      groupCreatedBy: groupCreatedBy,
      groupAdmins: groupAdmins,
      groupUpdatedAt: groupUpdatedAt,
      groupType: groupType,
    );
    await deleteMessageForEveryone(payload);
  }

  /// Mark messages as read
  Future<void> markMessagesAsRead(
    String chatId,
    List<String> messageIds,
    String user, {
    String? deviceId,
  }) async {
    final payload = ReadReceiptPayload(
      reader: user,
      sender: chatId, // The chat/sender we're marking as read
      messageIds: messageIds,
      readAt: DateTime.now().millisecondsSinceEpoch,
      deviceId: deviceId,
    );
    await sendReadReceipt(payload);
  }

  // ---------------------------------------------------------------------------
  // Password Reset Bot
  // ---------------------------------------------------------------------------

  /// Verify user's birth year against the Subscribe sheet (column N)
  Future<({bool verified, String message})> verifyBirthYear(
    String user,
    String birthYear,
  ) async {
    try {
      final response = await _client.post<Map<String, dynamic>>(
        ApiEndpoints.resetPasswordVerifyYear,
        data: {'user': user, 'birthYear': birthYear},
        options: Options(
          receiveTimeout: NetworkTimeouts.resetPasswordTimeout,
          sendTimeout: NetworkTimeouts.resetPasswordTimeout,
        ),
        retryOptions: const RetryOptions(
          retries: 1,
          timeout: NetworkTimeouts.resetPasswordTimeout,
        ),
      );
      if (!response.isSuccessful) {
        final body = response.data;
        final msg = body?['error'] ?? body?['message'] ?? 'שגיאה';
        return (verified: false, message: msg.toString());
      }
      final data = response.data ?? {};
      final verified = data['verified'] == true;
      final message = (data['message'] ?? (verified ? '' : 'שנת הלידה שגויה')).toString();
      return (verified: verified, message: message);
    } on ApiException {
      rethrow;
    } on DioException catch (e) {
      final msg = (e.type == DioExceptionType.receiveTimeout ||
              e.type == DioExceptionType.connectionTimeout ||
              e.type == DioExceptionType.sendTimeout)
          ? 'הבקשה לא הושלמה בזמן, נסה שנית.'
          : 'שגיאת חיבור לשרת, בדוק את החיבור לאינטרנט ונסה שנית.';
      throw ApiException(msg);
    } on TimeoutException {
      throw ApiException('הבקשה לא הושלמה בזמן, נסה שנית.');
    }
  }

  /// Submit a Windows password reset request.
  ///
  /// Returns the optional server `requestId` when one is included in the
  /// response. Some successful responses omit it, so callers must treat `null`
  /// as a valid success case and continue polling for completion.
  Future<String?> submitPasswordReset(String user, String password) async {
    try {
      final response = await _client.post<dynamic>(
        ApiEndpoints.resetPasswordSubmit,
        data: {'user': user, 'password': password},
        options: Options(
          receiveTimeout: NetworkTimeouts.resetPasswordTimeout,
          sendTimeout: NetworkTimeouts.resetPasswordTimeout,
        ),
        retryOptions: const RetryOptions(
          retries: 1,
          timeout: NetworkTimeouts.resetPasswordTimeout,
        ),
      );
      if (!response.isSuccessful) {
        throw ApiException(
          _extractErrorMessage(response.data, 'שגיאה בשמירת הבקשה'),
        );
      }
      final data = _coerceJsonMap(response.data);
      return data['requestId']?.toString();
    } on ApiException {
      rethrow;
    } on DioException catch (e) {
      final msg = (e.type == DioExceptionType.receiveTimeout ||
              e.type == DioExceptionType.connectionTimeout ||
              e.type == DioExceptionType.sendTimeout)
          ? 'הבקשה לא הושלמה בזמן, נסה שנית.'
          : 'שגיאת חיבור לשרת, בדוק את החיבור לאינטרנט ונסה שנית.';
      throw ApiException(msg);
    } on TimeoutException {
      throw ApiException('הבקשה לא הושלמה בזמן, נסה שנית.');
    }
  }

  /// Poll for the server response to a password reset request
  /// Returns null when still pending, or the response string when complete
  Future<String?> getPasswordResetStatus(String user) async {
    final response = await _client.post<Map<String, dynamic>>(
      ApiEndpoints.resetPasswordStatus,
      data: {'user': user},
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 15)),
    );
    if (!response.isSuccessful) return null;
    final data = response.data ?? {};
    final responseValue = data['response'];
    if (responseValue == null) return null;
    final str = responseValue.toString().trim();
    return str.isEmpty ? null : str;
  }

  /// Start reset-password-by-username request; returns sheet row id.
  Future<int> startResetPasswordByUsername(String userRequested, String forUserName) async {
    final response = await _client.post<Map<String, dynamic>>(
      ApiEndpoints.resetPasswordByUsernameStart,
      data: {'user': userRequested, 'forUserName': forUserName},
      options: Options(
        receiveTimeout: NetworkTimeouts.resetPasswordTimeout,
        sendTimeout: NetworkTimeouts.resetPasswordTimeout,
      ),
      retryOptions: const RetryOptions(
        retries: 1,
        timeout: NetworkTimeouts.resetPasswordTimeout,
      ),
    );

    if (!response.isSuccessful) {
      throw ApiException(_extractErrorMessage(response.data, 'שגיאה בשמירת הבקשה'));
    }

    final data = response.data ?? {};
    final requestId = (data['requestId'] as num?)?.toInt() ??
        int.tryParse('${data['requestId'] ?? ''}') ??
        0;
    if (requestId < 2) {
      throw ApiException('התקבלה תגובה לא תקינה מהשרת');
    }
    return requestId;
  }

  /// Verify SMS code for an existing reset-password-by-username request.
  Future<({bool verified, String message})> verifyResetPasswordByUsernameSms(
    String userRequested,
    int requestId,
    String smsUser,
  ) async {
    final response = await _client.post<Map<String, dynamic>>(
      ApiEndpoints.resetPasswordByUsernameVerifySms,
      data: {
        'user': userRequested,
        'requestId': requestId,
        'smsUser': smsUser,
      },
      options: Options(
        receiveTimeout: NetworkTimeouts.resetPasswordTimeout,
        sendTimeout: NetworkTimeouts.resetPasswordTimeout,
      ),
      retryOptions: const RetryOptions(
        retries: 1,
        timeout: NetworkTimeouts.resetPasswordTimeout,
      ),
    );

    final data = response.data ?? {};
    if (!response.isSuccessful) {
      return (
        verified: false,
        message: _extractErrorMessage(data, 'שגיאה באימות קוד ה-SMS'),
      );
    }

    final verified = data['verified'] == true;
    final message = (data['message'] ?? (verified ? '' : 'קוד ה-SMS שגוי')).toString();
    return (verified: verified, message: message);
  }

  /// Submit new password for reset-password-by-username flow.
  Future<void> submitResetPasswordByUsernamePassword(
    String userRequested,
    int requestId,
    String smsUser,
    String password,
  ) async {
    final response = await _client.post<Map<String, dynamic>>(
      ApiEndpoints.resetPasswordByUsernameSubmit,
      data: {
        'user': userRequested,
        'requestId': requestId,
        'smsUser': smsUser,
        'password': password,
      },
      options: Options(
        receiveTimeout: NetworkTimeouts.resetPasswordTimeout,
        sendTimeout: NetworkTimeouts.resetPasswordTimeout,
      ),
      retryOptions: const RetryOptions(
        retries: 1,
        timeout: NetworkTimeouts.resetPasswordTimeout,
      ),
    );

    if (!response.isSuccessful) {
      throw ApiException(
        _extractErrorMessage(response.data, 'שגיאה בשליחת הסיסמה החדשה'),
      );
    }
  }

  /// Poll for reset-password-by-username response by request id.
  Future<String?> getResetPasswordByUsernameStatus(String userRequested, int requestId) async {
    final response = await _client.post<Map<String, dynamic>>(
      ApiEndpoints.resetPasswordByUsernameStatus,
      data: {'user': userRequested, 'requestId': requestId},
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 15)),
    );
    if (!response.isSuccessful) return null;
    final data = response.data ?? {};
    final responseValue = data['response'];
    if (responseValue == null) return null;
    final str = responseValue.toString().trim();
    return str.isEmpty ? null : str;
  }

  // ---------------------------------------------------------------------------
  // Admin: Community Group Management
  // ---------------------------------------------------------------------------

  /// List ALL community groups (including disabled) — super-admin only.
  Future<List<Map<String, dynamic>>> adminListCommunityGroups(String user) async {
    final response = await _client.post<Map<String, dynamic>>(
      ApiEndpoints.adminCommunityGroupsList,
      data: {'user': user},
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
    );
    if (!response.isSuccessful) {
      throw ApiException(
        _extractErrorMessage(response.data, 'שגיאה בטעינת הקבוצות'),
      );
    }
    final data = response.data ?? {};
    final rawList = data['groups'];
    if (rawList is! List) return [];
    return rawList
        .whereType<Map>()
        .map((e) => e.map((k, v) => MapEntry(k.toString(), v)))
        .toList();
  }

  /// Create a new community group — super-admin only.
  Future<void> adminCreateCommunityGroup({
    required String user,
    required String groupId,
    required String groupName,
    required List<String> members,
    required List<String> writers,
  }) async {
    final response = await _client.post<Map<String, dynamic>>(
      ApiEndpoints.adminCommunityGroups,
      data: {
        'user': user,
        'groupId': groupId,
        'groupName': groupName,
        'members': members,
        'writers': writers,
      },
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
    );
    if (!response.isSuccessful) {
      throw ApiException(
        _extractErrorMessage(response.data, 'שגיאה ביצירת הקבוצה'),
      );
    }
  }

  /// Update an existing community group — super-admin only.
  Future<void> adminUpdateCommunityGroup({
    required String user,
    required String groupId,
    required String groupName,
    required List<String> members,
    required List<String> writers,
    required bool isEnabled,
  }) async {
    final encodedId = Uri.encodeComponent(groupId);
    final response = await _client.put<Map<String, dynamic>>(
      '${ApiEndpoints.adminCommunityGroups}/$encodedId',
      data: {
        'user': user,
        'groupName': groupName,
        'members': members,
        'writers': writers,
        'isEnabled': isEnabled,
      },
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
    );
    if (!response.isSuccessful) {
      throw ApiException(
        _extractErrorMessage(response.data, 'שגיאה בעדכון הקבוצה'),
      );
    }
  }

  /// Enable a community group — super-admin only.
  Future<void> adminEnableCommunityGroup(String user, String groupId) async {
    final encodedId = Uri.encodeComponent(groupId);
    final response = await _client.post<Map<String, dynamic>>(
      '${ApiEndpoints.adminCommunityGroups}/$encodedId/enable',
      data: {'user': user},
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
    );
    if (!response.isSuccessful) {
      throw ApiException(
        _extractErrorMessage(response.data, 'שגיאה בהפעלת הקבוצה'),
      );
    }
  }

  /// Disable a community group — super-admin only.
  Future<void> adminDisableCommunityGroup(String user, String groupId) async {
    final encodedId = Uri.encodeComponent(groupId);
    final response = await _client.post<Map<String, dynamic>>(
      '${ApiEndpoints.adminCommunityGroups}/$encodedId/disable',
      data: {'user': user},
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
    );
    if (!response.isSuccessful) {
      throw ApiException(
        _extractErrorMessage(response.data, 'שגיאה בהשבתת הקבוצה'),
      );
    }
  }

  /// Permanently delete a community group — super-admin only.
  Future<void> adminDeleteCommunityGroup(String user, String groupId) async {
    final encodedId = Uri.encodeComponent(groupId);
    final response = await _client.delete<Map<String, dynamic>>(
      '${ApiEndpoints.adminCommunityGroups}/$encodedId',
      data: {'user': user},
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
    );
    if (!response.isSuccessful) {
      throw ApiException(
        _extractErrorMessage(response.data, 'שגיאה במחיקת הקבוצה'),
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Admin: Secretaries Management
  // ---------------------------------------------------------------------------

  /// List ALL secretaries — super-admin only.
  Future<List<Map<String, dynamic>>> adminListSecretaries(String user) async {
    final response = await _client.post<Map<String, dynamic>>(
      ApiEndpoints.adminSecretariesList,
      data: {'user': user},
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
    );
    if (!response.isSuccessful) {
      throw ApiException(
        _extractErrorMessage(response.data, 'שגיאה בטעינת המזכירויות'),
      );
    }
    final data = response.data ?? {};
    final rawList = data['secretaries'];
    if (rawList is! List) return [];
    return rawList
        .whereType<Map>()
        .map((e) => e.map((k, v) => MapEntry(k.toString(), v)))
        .toList();
  }

  /// Create a new secretary — super-admin only.
  Future<void> adminCreateSecretary({
    required String user,
    required String departName,
    required String phoneNumber,
    required int status,
  }) async {
    final response = await _client.post<Map<String, dynamic>>(
      ApiEndpoints.adminSecretaries,
      data: {
        'user': user,
        'DepartName': departName,
        'PhoneNumber': phoneNumber,
        'Status': status,
      },
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
    );
    if (!response.isSuccessful) {
      throw ApiException(
        _extractErrorMessage(response.data, 'שגיאה ביצירת המזכירות'),
      );
    }
  }

  /// Update an existing secretary — super-admin only.
  Future<void> adminUpdateSecretary({
    required String user,
    required int id,
    required String departName,
    required String phoneNumber,
    required int status,
  }) async {
    final response = await _client.put<Map<String, dynamic>>(
      '${ApiEndpoints.adminSecretaries}/$id',
      data: {
        'user': user,
        'DepartName': departName,
        'PhoneNumber': phoneNumber,
        'Status': status,
      },
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
    );
    if (!response.isSuccessful) {
      throw ApiException(
        _extractErrorMessage(response.data, 'שגיאה בעדכון המזכירות'),
      );
    }
  }

  /// Delete a secretary — super-admin only.
  Future<void> adminDeleteSecretary(String user, int id) async {
    final response = await _client.delete<Map<String, dynamic>>(
      '${ApiEndpoints.adminSecretaries}/$id',
      data: {'user': user},
      retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 10)),
    );
    if (!response.isSuccessful) {
      throw ApiException(
        _extractErrorMessage(response.data, 'שגיאה במחיקת המזכירות'),
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Accreditation AI Agent
  // ---------------------------------------------------------------------------

  /// Sends [question] to the Gemini-powered accreditation AI agent.
  ///
  /// Returns an [AccreditationAgentResponse] containing the generated
  /// answer and a list of the relevant source PDF files.
  Future<AccreditationAgentResponse> askAccreditationAgent(String question) async {
    final response = await _client.post<Map<String, dynamic>>(
      ApiEndpoints.accreditationAgent,
      data: {'question': question},
      options: Options(
        receiveTimeout: NetworkTimeouts.aiAgentTimeout,
        sendTimeout: NetworkTimeouts.aiAgentTimeout,
      ),
      retryOptions: const RetryOptions(retries: 1, timeout: NetworkTimeouts.aiAgentTimeout),
    );
    if (!response.isSuccessful) {
      throw ApiException(
        _extractErrorMessage(response.data, 'שגיאה בשאילתת הסוכן'),
      );
    }
    final body = _coerceJsonMap(response.data);
    return AccreditationAgentResponse.fromJson(body);
  }

  /// Asks the IT helpdesk assistant to search resolved IT tickets and approved
  /// knowledge files for troubleshooting guidance.
  Future<ItHelpdeskAgentResponse> askItHelpdeskAgent(String question) async {
    final response = await _client.post<Map<String, dynamic>>(
      ApiEndpoints.itHelpdeskAgent,
      data: {'question': question},
      options: Options(
        receiveTimeout: NetworkTimeouts.aiAgentTimeout,
        sendTimeout: NetworkTimeouts.aiAgentTimeout,
      ),
      retryOptions: const RetryOptions(
        retries: 1,
        timeout: NetworkTimeouts.aiAgentTimeout,
      ),
    );
    if (!response.isSuccessful) {
      throw ApiException(
        _extractErrorMessage(response.data, 'שגיאה בשאילתת סוכן מערכות מידע'),
      );
    }
    return ItHelpdeskAgentResponse.fromJson(_coerceJsonMap(response.data));
  }
}

/// Base API exception
class ApiException implements Exception {
  final String message;
  ApiException(this.message);

  @override
  String toString() => 'ApiException: $message';
}

/// Authentication exception
class AuthException extends ApiException {
  AuthException(super.message);

  @override
  String toString() => 'AuthException: $message';
}

/// Rate limit exception
class RateLimitException extends AuthException {
  final int? retryAfterSeconds;
  RateLimitException(super.message, this.retryAfterSeconds);

  @override
  String toString() => 'RateLimitException: $message (retry after: $retryAfterSeconds seconds)';
}

/// Exception for when direct login is disabled - redirect to SMS verification flow
class LegacyLoginDisabledException extends AuthException {
  LegacyLoginDisabledException() : super('יש להשתמש באימות SMS לכניסה');

  @override
  String toString() => 'LegacyLoginDisabledException: Direct login is disabled. Use SMS verification code flow.';
}
