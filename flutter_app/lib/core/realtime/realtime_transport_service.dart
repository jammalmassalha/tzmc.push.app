/// Realtime transport service for WebSocket, SSE, and polling fallback.
///
/// This mirrors the Angular RealtimeTransportService behavior with the
/// same fallback strategy: Socket → SSE → Polling
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logger/logger.dart';
import 'package:socket_io_client/socket_io_client.dart' as socket_io;
import 'package:http/http.dart' as http;
import 'package:connectivity_plus/connectivity_plus.dart';

import '../config/app_config.dart';
import '../config/environment.dart';
import '../models/chat_models.dart';
import '../utils/device_id.dart';

final _logger = Logger(
  printer: PrettyPrinter(methodCount: 0, errorMethodCount: 5, lineLength: 80),
);

/// Transport mode enumeration
enum RealtimeTransportMode { socket, sse, polling }

/// Provider for the realtime transport service
final realtimeTransportServiceProvider = Provider<RealtimeTransportService>((ref) {
  return RealtimeTransportService();
});

/// Realtime transport service with fallback strategy
class RealtimeTransportService {
  /// Current transport mode
  RealtimeTransportMode _transportMode = RealtimeTransportMode.polling;
  RealtimeTransportMode get transportMode => _transportMode;
  bool _isConnected = false;
  bool get isConnected => _isConnected;

  /// Stream controller for incoming messages
  final _messageController = StreamController<IncomingServerMessage>.broadcast();
  Stream<IncomingServerMessage> get message$ => _messageController.stream;
  @Deprecated('Use message\$ instead')
  Stream<IncomingServerMessage> get messageStream => message$;

  /// Stream controller for connection events
  final _connectedController = StreamController<bool>.broadcast();
  Stream<bool> get connected$ => _connectedController.stream;
  @Deprecated('Use connected\$ instead')
  Stream<bool> get connectedStream => connected$;

  /// Stream controller for poll ticks
  final _pollTickController = StreamController<void>.broadcast();
  Stream<void> get pollTick$ => _pollTickController.stream;
  @Deprecated('Use pollTick\$ instead')
  Stream<void> get pollTickStream => pollTick$;

  /// Stream controller for user status updates
  final _statusController = StreamController<bool>.broadcast();
  Stream<bool> get status$ => _statusController.stream;

  final _analyticsInvalidationController = StreamController<void>.broadcast();
  Stream<void> get analyticsInvalidation$ => _analyticsInvalidationController.stream;

  // Internal state
  socket_io.Socket? _socket;
  bool _socketConnected = false;
  bool _socketConnecting = false;
  http.Client? _sseClient;
  StreamSubscription? _sseSubscription;
  StreamSubscription? _connectivitySubscription;
  Timer? _pollTimer;
  Timer? _reconnectTimer;
  Timer? _socketReconnectTimer;
  Timer? _socketSseFallbackTimer;
  bool _shuttingDown = false;
  int _socketConsecutiveFailures = 0;
  int _socketDisabledUntil = 0;

  String? _activeUser;
  bool Function()? _isNetworkReachable;
  bool _lastNetworkState = true; // Track last network connectivity state

  /// Stable per-install identifier sent in the socket handshake.
  ///
  /// Resolved asynchronously on [connect]; empty until it lands (and if
  /// SharedPreferences is unavailable), in which case echo suppression is
  /// simply skipped and `messageId` dedup handles duplicates as before.
  String _deviceId = '';

  /// The device id used for the current socket handshake, or `''`.
  String get deviceId => _deviceId;

  /// Human-readable label for current transport mode
  String get transportLabel {
    switch (_transportMode) {
      case RealtimeTransportMode.socket:
        return 'Socket';
      case RealtimeTransportMode.sse:
        return 'SSE';
      case RealtimeTransportMode.polling:
        return 'Polling';
    }
  }

  /// Start the transport state machine for the given user.
  /// Attempts Socket.io first, then falls back to SSE, with automatic reconnect.
  /// Also starts a periodic polling fallback so that messages are never missed
  /// even when both socket and SSE are unavailable (e.g. after backgrounding).
  void connect(String user, {bool Function()? isNetworkReachable}) {
    disconnect();
    _activeUser = user;
    _isNetworkReachable = isNetworkReachable ?? () => true;

    // Resolve (and persist) the device id in the background.  The first
    // connection may go out without it; the id is only an optimisation, and
    // every later reconnect will carry it.
    _deviceId = cachedDeviceId;
    if (_deviceId.isEmpty) {
      unawaited(ensureDeviceId().then((value) => _deviceId = value));
    }

    // Start the poll timer as a universal fallback. _handlePollTick on the
    // ChatStoreNotifier side skips the actual HTTP pull when socket/SSE is
    // active, so this only adds real network calls when truly needed.
    startPolling(user);

    // PHASE 6: Subscribe to connectivity changes (network state observer).
    // When network is restored from offline, reconnect the transport.
    // This ensures the outbox is drained (via ChatStoreService._handleConnectionChange)
    // even if FCM and lifecycle events miss the restoration.
    _subscribeToConnectivityChanges(user);

    if (!_isNetworkReachable!()) {
      return;
    }

    _connectSocketPreferred(user);
  }

  /// Reconnect both socket and SSE only when neither is currently active.
  ///
  /// Safe to call on every app-resume; does nothing when the transport is
  /// already connected so it won't interrupt an ongoing socket/SSE session.
  void reconnectIfNeeded(String user) {
    if (_socketConnected || _sseSubscription != null) {
      _logger.d('reconnectIfNeeded: skipped — transport already active (socket=$_socketConnected, sse=${_sseSubscription != null})');
      return;
    }
    // Both transports are down — attempt a fresh connection.
    _connectSocketPreferred(user);
  }

  /// Emit an event through the active socket and wait for acknowledgement.
  /// Returns null when socket is not connected or ack times out.
  Future<Map<String, dynamic>?> emitWithAck(
    String eventName,
    dynamic payload, {
    Duration timeout = RealtimeConfig.socketAckTimeout,
  }) async {
    if (_socket == null || !_socketConnected) {
      return null;
    }

    final completer = Completer<Map<String, dynamic>?>();
    Timer? timeoutTimer;

    void done(Map<String, dynamic>? value) {
      if (!completer.isCompleted) {
        timeoutTimer?.cancel();
        completer.complete(value);
      }
    }

    timeoutTimer = Timer(timeout, () => done(null));

    try {
      _socket!.emitWithAck(eventName, payload, ack: (ackPayload) {
        if (ackPayload is Map<String, dynamic>) {
          done(ackPayload);
        } else {
          done(null);
        }
      });
    } catch (e) {
      done(null);
    }

    return completer.future;
  }

  /// Tear down all transports and timers
  void disconnect() {
    _shuttingDown = true;
    _stopSocketOnly();
    _stopSseOnly();

    _pollTimer?.cancel();
    _pollTimer = null;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _socketReconnectTimer?.cancel();
    _socketReconnectTimer = null;
    _socketSseFallbackTimer?.cancel();
    _socketSseFallbackTimer = null;

    // PHASE 6: Unsubscribe from connectivity changes
    _connectivitySubscription?.cancel();
    _connectivitySubscription = null;

    _setTransportMode(RealtimeTransportMode.polling);
    _shuttingDown = false;
  }

  /// Start interval-based polling
  void startPolling(String user) {
    _pollTimer?.cancel();

    _pollTimer = Timer.periodic(RealtimeConfig.pollInterval, (_) {
      _pollTickController.add(null);
    });

    if (!_socketConnected && _sseSubscription == null) {
      _setTransportMode(RealtimeTransportMode.polling);
    }

    _pollTickController.add(null);
    _activeUser = user;
  }

  /// Dispose resources
  void dispose() {
    disconnect();
    _messageController.close();
    _connectedController.close();
    _pollTickController.close();
    _analyticsInvalidationController.close();
  }

  // ---------------------------------------------------------------------------
  // Socket.io Connection
  // ---------------------------------------------------------------------------

  Future<void> _connectSocketPreferred(String user) async {
    _shuttingDown = false;

    if (_socketDisabledUntil > DateTime.now().millisecondsSinceEpoch) {
      _startSseFallback(user);
      _scheduleSocketReconnect(user);
      return;
    }

    if (_isNetworkReachable != null && !_isNetworkReachable!()) {
      _startSseFallback(user);
      return;
    }

    if (_socketConnecting) {
      return;
    }
    _socketConnecting = true;

    _socketSseFallbackTimer?.cancel();
    _socketSseFallbackTimer = Timer(RealtimeConfig.socketFallbackToSseDelay, () {
      _socketSseFallbackTimer = null;
      if (!_socketConnected && _activeUser == user) {
        _startSseFallback(user);
      }
    });

    try {
      final socket = _createSocket(user);
      if (_activeUser != user) {
        socket.disconnect();
        return;
      }

      _shuttingDown = true;
      _stopSocketOnly();
      _shuttingDown = false;
      _socket = socket;

      socket.onConnect((_) {
        if (_activeUser != user) return;
        _resetSocketFailureState();
        _socketConnected = true;
        _socketConnecting = false;
        _setTransportMode(RealtimeTransportMode.socket);
        _socketSseFallbackTimer?.cancel();
        _socketSseFallbackTimer = null;
        _stopSseOnly();
        _isConnected = true;
        _connectedController.add(true);
        _logger.d('Socket connected');
      });

      socket.on('chat:message', (incoming) {
        if (incoming == null) return;
        try {
          final raw = incoming as Map<String, dynamic>;
          if (_isOwnEcho(raw)) return;
          final msg = IncomingServerMessage.fromJson(raw);
          _messageController.add(msg);
        } catch (e) {
          _logger.w('Failed to parse socket message: $e');
        }
      });

      socket.on('user:status_updated', (data) {
        if (data == null) return;
        try {
          final map = data as Map;
          final isRestricted = map['isRestricted'] == true;
          _statusController.add(isRestricted);
        } catch (e) {
          _logger.w('Failed to parse user:status_updated socket event: $e');
        }
      });

      socket.on('analytics:invalidate', (_) {
        if (_activeUser == user) _analyticsInvalidationController.add(null);
      });

      socket.on('chat:connected', (_) {
        if (_activeUser != user) return;
        _resetSocketFailureState();
        _socketConnected = true;
        _setTransportMode(RealtimeTransportMode.socket);
        _stopSseOnly();
        _isConnected = true;
        _connectedController.add(true);
      });

      socket.onDisconnect((_) {
        if (_shuttingDown || _activeUser != user) return;
        _shuttingDown = true;
        _stopSocketOnly();
        _shuttingDown = false;
        _socketConnected = false;
        _socketConnecting = false;
        _isConnected = false;
        _setTransportMode(RealtimeTransportMode.polling);
        _handleSocketConnectFailure(user);
        _logger.d('Socket disconnected');
      });

      socket.onConnectError((error) {
        if (_shuttingDown || _activeUser != user) return;
        _shuttingDown = true;
        _stopSocketOnly();
        _shuttingDown = false;
        _socketConnected = false;
        _socketConnecting = false;
        _setTransportMode(RealtimeTransportMode.polling);
        _handleSocketConnectFailure(user);
        _logger.e('Socket connect error: $error');
      });

      socket.connect();
    } catch (e) {
      _shuttingDown = true;
      _stopSocketOnly();
      _shuttingDown = false;
      _socketConnecting = false;
      _socketConnected = false;
      _setTransportMode(RealtimeTransportMode.polling);
      _handleSocketConnectFailure(user);
      _logger.e('Socket creation error: $e');
    }
  }

  /// Whether [raw] is the server's echo of a message this very device sent.
  ///
  /// The backend stamps `originDeviceId` on the self-echo it fans out to the
  /// sender's other sessions.  Suppressing it here avoids re-running the whole
  /// apply/persist pipeline for a bubble that is already on screen (and was
  /// already deduped by `messageId`), so this is an optimisation rather than a
  /// correctness guarantee — it is a no-op whenever the id is unknown.
  bool _isOwnEcho(Map<String, dynamic> raw) {
    if (_deviceId.isEmpty) return false;
    final origin = raw['originDeviceId'];
    if (origin == null) return false;
    return origin.toString() == _deviceId;
  }

  socket_io.Socket _createSocket(String user) {
    final serverUrl = Env.current.baseUrl.replaceAll('/notify', '');

    return socket_io.io(
      serverUrl,
      socket_io.OptionBuilder()
          .setPath(Env.current.socketPath)
          .setTransports(['polling', 'websocket'])
          .disableReconnection()
          .setAuth({'user': user, if (_deviceId.isNotEmpty) 'deviceId': _deviceId})
          .setQuery({'user': user, if (_deviceId.isNotEmpty) 'deviceId': _deviceId})
          .disableAutoConnect()
          .build(),
    );
  }

  // ---------------------------------------------------------------------------
  // SSE Fallback
  // ---------------------------------------------------------------------------

  void _startSseFallback(String user) {
    if (_socketConnected || (_isNetworkReachable != null && !_isNetworkReachable!())) {
      return;
    }
    if (_sseSubscription != null) {
      return;
    }

    // On the web build `package:http`'s BrowserClient is backed by XHR and
    // cannot stream a response: `send()` only completes once the WHOLE body
    // has arrived, which for an infinite `/stream` SSE response is never.
    // The request would hang forever without delivering a single event or
    // error, and — because the transport used to report `sse` — the chat
    // store's poll ticks were skipped, leaving the web client with no
    // realtime updates at all. Skip SSE on web and rely on the polling
    // fallback (socket reconnects keep being attempted independently).
    if (kIsWeb) {
      _logger.d('SSE fallback skipped on web — staying on polling');
      if (!_socketConnected) {
        _setTransportMode(RealtimeTransportMode.polling);
      }
      return;
    }

    try {
      final streamUrl = '${Env.current.baseUrl}${ApiEndpoints.stream}?user=${Uri.encodeComponent(user)}';
      _sseClient = http.Client();

      _logger.d('Starting SSE connection');

      // Note: For production, use a proper SSE client library
      // This is a simplified implementation
      _startSseStream(streamUrl, user);
    } catch (e) {
      _scheduleStreamReconnect(user);
      _logger.e('SSE start error: $e');
    }
  }

  void _startSseStream(String url, String user) async {
    try {
      final request = http.Request('GET', Uri.parse(url));
      request.headers['Accept'] = 'text/event-stream';
      request.headers['Cache-Control'] = 'no-cache';

      // Guard the connection phase with a timeout so a stalled connect can
      // never wedge the transport: until the stream is proven live the mode
      // stays `polling`, and on timeout we tear down and retry.
      final response = await _sseClient!
          .send(request)
          .timeout(RealtimeConfig.sseConnectTimeout);

      if (response.statusCode != 200) {
        _stopSseOnly();
        _scheduleStreamReconnect(user);
        return;
      }

      // Only now — with the stream established — report the SSE transport
      // mode. Flipping it before the connection succeeds would silence the
      // polling fallback while no events can actually arrive.
      _setTransportMode(RealtimeTransportMode.sse);
      _isConnected = true;
      _connectedController.add(true);

      _sseSubscription = response.stream
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
        (line) {
          if (line.startsWith('data: ')) {
            final data = line.substring(6);
            try {
              final parsed = jsonDecode(data);
              if (parsed is Map<String, dynamic>) {
                if (_isOwnEcho(parsed)) return;
                final msg = IncomingServerMessage.fromJson(parsed);
                _messageController.add(msg);
              }
            } catch (e) {
              _logger.w('Failed to parse SSE message: $e');
            }
          }
        },
        onError: (error) {
          _stopSseOnly();
          _scheduleStreamReconnect(user);
        },
        onDone: () {
          _stopSseOnly();
          _scheduleStreamReconnect(user);
        },
      );
    } catch (e) {
      _stopSseOnly();
      _scheduleStreamReconnect(user);
    }
  }

  // ---------------------------------------------------------------------------
  // Failure Handling & Reconnect
  // ---------------------------------------------------------------------------

  void _handleSocketConnectFailure(String user) {
    if (_activeUser != user) return;

    _socketConsecutiveFailures += 1;
    _startSseFallback(user);

    if (_socketConsecutiveFailures >= RealtimeConfig.maxSocketFailuresBeforeCooldown) {
      _socketConsecutiveFailures = 0;
      _socketDisabledUntil =
          DateTime.now().millisecondsSinceEpoch + RealtimeConfig.socketFailureCooldown.inMilliseconds;
    }

    _scheduleSocketReconnect(user);
  }

  void _resetSocketFailureState() {
    _socketConsecutiveFailures = 0;
    _socketDisabledUntil = 0;
  }

  void _scheduleStreamReconnect(String user) {
    if (_socketConnected || _reconnectTimer != null) return;

    _reconnectTimer = Timer(RealtimeConfig.streamRetryDelay, () {
      _reconnectTimer = null;
      if (_activeUser != user) return;
      _startSseFallback(user);
    });
  }

  void _scheduleSocketReconnect(String user) {
    if (_socketReconnectTimer != null) return;

    final now = DateTime.now().millisecondsSinceEpoch;
    final waitMs = _socketDisabledUntil > now
        ? (_socketDisabledUntil - now).clamp(RealtimeConfig.socketRetryDelay.inMilliseconds, double.infinity).toInt()
        : RealtimeConfig.socketRetryDelay.inMilliseconds;

    _socketReconnectTimer = Timer(Duration(milliseconds: waitMs), () {
      _socketReconnectTimer = null;
      if (_activeUser != user || (_isNetworkReachable != null && !_isNetworkReachable!())) return;
      _connectSocketPreferred(user);
    });
  }

  // ---------------------------------------------------------------------------
  // Internal Teardown Helpers
  // ---------------------------------------------------------------------------

  void _stopSocketOnly() {
    _socketConnected = false;
    _socketConnecting = false;
    if (_socket != null) {
      _socket!.disconnect();
      _socket!.dispose();
      _socket = null;
    }
    if (_sseSubscription != null) {
      _setTransportMode(RealtimeTransportMode.sse);
    } else {
      _setTransportMode(RealtimeTransportMode.polling);
    }
  }

  void _stopSseOnly() {
    _sseSubscription?.cancel();
    _sseSubscription = null;
    _sseClient?.close();
    _sseClient = null;
    if (!_socketConnected) {
      _setTransportMode(RealtimeTransportMode.polling);
    }
  }

  void _setTransportMode(RealtimeTransportMode mode) {
    if (_transportMode == mode) return;
    _transportMode = mode;
    _logger.d('Transport mode changed to: ${mode.name}');
  }

  /// PHASE 6: Subscribe to network connectivity changes.
  /// When network is restored from offline, reconnect the transport so
  /// the outbox can be drained (via ChatStoreService._handleConnectionChange).
  /// This is the fourth trigger in the multi-trigger sync architecture:
  /// 1. FCM notification (push_notification_service.dart)
  /// 2. App lifecycle foreground (chat_shell_screen.dart)
  /// 3. WebSocket reconnection (here)
  /// 4. Network connectivity restoration (here) ← Phase 6 addition
  void _subscribeToConnectivityChanges(String user) {
    _connectivitySubscription?.cancel();
    _connectivitySubscription = NetworkConnectivity.onConnectivityChanged.listen(
      (isConnected) {
        _logger.d('[Phase6-Connectivity] Network state changed: isConnected=$isConnected, lastState=$_lastNetworkState');

        // Transition from offline to online: reconnect the transport
        if (isConnected && !_lastNetworkState) {
          _logger.i('[Phase6-Connectivity] Network restored, reconnecting transport');
          reconnectIfNeeded(user);
        }

        _lastNetworkState = isConnected;
      },
      onError: (error) {
        _logger.e('[Phase6-Connectivity] Connectivity stream error: $error');
      },
    );
  }
}

/// Network connectivity helper
class NetworkConnectivity {
  static Future<bool> isConnected() async {
    final connectivityResult = await Connectivity().checkConnectivity();
    return !connectivityResult.contains(ConnectivityResult.none);
  }

  static Stream<bool> get onConnectivityChanged {
    return Connectivity().onConnectivityChanged.map(
      (result) => !result.contains(ConnectivityResult.none),
    );
  }
}
