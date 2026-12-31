/// Chat Store Service - central state management for chat data.
///
/// This is the Flutter equivalent of Angular's ChatStoreService.
/// Manages contacts, groups, messages, and real-time synchronization.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/chat_api_service.dart';
import '../database/chat_database.dart' hide Contact;
import '../database/web_storage.dart';
import '../models/api_payloads.dart';
import '../models/chat_models.dart';
import '../realtime/realtime_transport_service.dart';
import 'outbox_processor.dart';
import '../../features/auth/presentation/auth_state.dart';

// ---------------------------------------------------------------------------
// Constants (matching Angular constants)
// ---------------------------------------------------------------------------

/// Push recovery pull delays in milliseconds
const List<int> pushRecoveryPullDelaysMs = [1200, 3600];

/// Gap analysis cooldown in milliseconds
const int gapAnalysisCooldownMs = 30000;

/// Max messages to keep per chat
const int maxMessagesPerChat = 500;

/// Payloads larger than this are parsed in a background isolate.
const int _kOffThreadParseThreshold = 50;

List<IncomingServerMessage> _parseIncomingMessagesSync(List<dynamic> raw) => raw
    .whereType<Map>()
    .map((m) => IncomingServerMessage.fromJson(Map<String, dynamic>.from(m)))
    .toList();

/// Message types that must be treated as actions instead of regular bubbles
/// when importing server history during sync.
const Set<String> _kImportedActionTypes = {
  'read',
  'read-receipt',
  'read_receipt',
  'delivered',
  'delivery-receipt',
  'delivery_receipt',
  'message_send',
  'message_sent',
  'message_receive',
  'message_received',
  'message_read',
  'typing',
  'typing_indicator',
  'typing-indicator',
  'delete',
  'delete-action',
  'edit',
  'edit-action',
  'reaction',
  'group-update',
};

/// SharedPreferences key for the "pending chat updates" tray.
///
/// Written by [firebaseMessagingBackgroundHandler] (in
/// push_notification_service.dart) each time a notification arrives while
/// the app is not in the foreground. Read and cleared by
/// [ChatStoreNotifier.initialize] on the next app launch so that unread
/// badges are immediately available — even before the network recovery
/// pull completes — and so any messages missed by the pull are still counted.
const String kPendingChatUpdatesKey = 'tzmc_pending_chat_updates_v1';

/// SharedPreferences key for locally deleted chats.
///
/// Stores a JSON object of `{ chatId: deletedAtEpochMs }` so a locally deleted
/// chat stays hidden across app restarts and full syncs until newer messages
/// arrive after the stored delete timestamp.
const String kDeletedChatsKeyPrefix = 'tzmc_deleted_chats_v1';

/// SharedPreferences key prefix for the incremental-sync high-water mark.
///
/// Stores the newest message timestamp this device has ever applied, keyed by
/// user.  It is used as a floor for the `since` cursor of the delta pulls so a
/// trimmed, partially written, or unavailable local message table can never
/// silently reset the cursor to `0` (which would trigger a full history
/// re-download and, on the incremental path, an unread-count storm).
const String kSyncCursorKeyPrefix = 'tzmc_sync_cursor_v1';

/// SharedPreferences flag that records whether the first-launch local-data
/// cleanup has already been performed on this install.
const String kFirstLaunchCleanupCompleteKey = 'tzmc_first_launch_cleanup_v1';

// ---------------------------------------------------------------------------
// Community group seed data (mirrors Angular's SEED_COMMUNITY_GROUPS)
// ---------------------------------------------------------------------------

/// The creator identity used for all synthesised community groups —
/// mirrors Angular's `DOVRUT_SYSTEM_CREATOR = 'dovrut-system'`.
const String _kDovrutSystemCreator = 'dovrut-system';

/// Seed / fallback community group configs — used when the server returns no
/// configs (e.g. first boot before the DB tables are populated).
/// Mirrors Angular's `SEED_COMMUNITY_GROUPS`.
const List<CommunityGroupConfig> _kSeedCommunityGroups = [
  CommunityGroupConfig(
    id: 'דוברות',
    name: 'דוברות',
    allowedWriters: ['0506501040', '0506267447', '0543108095'],
  ),
  CommunityGroupConfig(
    id: 'בדיקה - דוברות',
    name: 'בדיקה - דוברות',
    staticMembers: ['0546799693', '0550000001', '0547997273', '0505203520'],
    allowedWriters: ['0546799693'],
  ),
  CommunityGroupConfig(
    id: 'אקרדיטציה',
    name: 'אקרדיטציה',
    allowedWriters: ['0502798700'],
  ),
];

// ---------------------------------------------------------------------------
// Chat State
// ---------------------------------------------------------------------------

/// Immutable chat state container
class ChatState {
  final Map<String, Contact> contacts;
  final Map<String, ChatGroup> groups;
  final Map<String, List<ChatMessage>> messagesByChat;
  final Map<String, int> unreadByChat;
  final Map<String, int> deletedChats;
  final String? currentChatId;
  final bool isLoading;
  final bool isInitialized;
  final bool isRestricted;
  final bool isInitialSyncing;

  /// Full-sync progress fields (mirrors Angular store.syncing /
  /// store.syncProgressPercent / store.syncProgressLabel).
  final bool isSyncing;
  final int syncProgressPercent;
  final String syncProgressLabel;

  /// Map of chatId → set of usernames currently typing in that chat.
  final Map<String, Set<String>> typingByChatId;

  /// Username of the currently authenticated user, normalized to lowercase.
  final String? currentUser;

  const ChatState({
    this.contacts = const {},
    this.groups = const {},
    this.messagesByChat = const {},
    this.unreadByChat = const {},
    this.deletedChats = const {},
    this.currentChatId,
    this.isLoading = false,
    this.isInitialized = false,
    this.isRestricted = false,
    this.isInitialSyncing = false,
    this.isSyncing = false,
    this.syncProgressPercent = 0,
    this.syncProgressLabel = '',
    this.typingByChatId = const <String, Set<String>>{},
    this.currentUser,
  });

  ChatState copyWith({
    Map<String, Contact>? contacts,
    Map<String, ChatGroup>? groups,
    Map<String, List<ChatMessage>>? messagesByChat,
    Map<String, int>? unreadByChat,
    Map<String, int>? deletedChats,
    String? currentChatId,
    bool? isLoading,
    bool? isInitialized,
    bool? isRestricted,
    bool? isInitialSyncing,
    bool clearCurrentChat = false,
    bool? isSyncing,
    int? syncProgressPercent,
    String? syncProgressLabel,
    Map<String, Set<String>>? typingByChatId,
    String? currentUser,
  }) {
    return ChatState(
      contacts: contacts ?? this.contacts,
      groups: groups ?? this.groups,
      messagesByChat: messagesByChat ?? this.messagesByChat,
      unreadByChat: unreadByChat ?? this.unreadByChat,
      deletedChats: deletedChats ?? this.deletedChats,
      currentChatId: clearCurrentChat ? null : (currentChatId ?? this.currentChatId),
      isLoading: isLoading ?? this.isLoading,
      isInitialized: isInitialized ?? this.isInitialized,
      isRestricted: isRestricted ?? this.isRestricted,
      isInitialSyncing: isInitialSyncing ?? this.isInitialSyncing,
      isSyncing: isSyncing ?? this.isSyncing,
      syncProgressPercent: syncProgressPercent ?? this.syncProgressPercent,
      syncProgressLabel: syncProgressLabel ?? this.syncProgressLabel,
      typingByChatId: typingByChatId ?? this.typingByChatId,
      currentUser: currentUser ?? this.currentUser,
    );
  }

  /// Get all chat list items sorted by last message timestamp
  List<ChatListItem> get chatListItems {
    final items = <ChatListItem>[];
    // Index contacts once; a linear scan per chat made the list O(chats x contacts).
    final contactsByKey = <String, Contact>{};
    for (final entry in contacts.entries) {
      contactsByKey.putIfAbsent(entry.key.trim().toLowerCase(), () => entry.value);
    }
    Contact? contactFor(String username) =>
        contactsByKey[username.trim().toLowerCase()];

    if (isRestricted) {
      // Return ALL contacts (the active secretaries returned by getContacts) EVEN if they have no messages!
      for (final contact in contacts.values) {
        final messages = messagesByChat[contact.username] ?? [];
        final lastMessage = messages.isNotEmpty ? messages.first : null;
        items.add(ChatListItem(
          id: contact.username,
          title: contact.displayName,
          info: contact.info,
          phone: contact.phone,
          subtitle: lastMessage != null
              ? _getMessagePreview(lastMessage, includeSender: true)
              : 'לחץ להתחלת שיחה',
          lastTimestamp: lastMessage != null ? lastMessage.timestamp : 0,
          unread: unreadByChat[contact.username] ?? 0,
          isGroup: false,
          pinned: false,
          avatarUrl: contact.upic,
        ));
      }
      // Sort so that those with messages or active chats are at the top, or just alphabetically
      items.sort((a, b) {
        if (a.lastTimestamp != b.lastTimestamp) {
          return b.lastTimestamp.compareTo(a.lastTimestamp);
        }
        return a.title.toLowerCase().compareTo(b.title.toLowerCase());
      });
      return items;
    }

    // Add direct contacts with messages
    final currentUser = this.currentUser ?? '';
    for (final entry in messagesByChat.entries) {
      final chatId = entry.key;
      final messages = entry.value;
      if (messages.isEmpty) continue;

      // Check if it's a group chat
      final group = groups[chatId];
      if (group != null || messages.first.groupId?.trim().isNotEmpty == true) {
        continue; // Handle groups separately
      }

      // Direct chat - use the peer name from the last message using getPeerName()
      final lastMessage = messages.first;
      final peerId = lastMessage.getPeerId(currentUser);
      final peerName = lastMessage.getPeerName(currentUser);
      final contact = contactFor(peerId);

      items.add(ChatListItem(
        id: chatId,
        title: contact?.displayName ?? peerName,
        info: contact?.info,
        phone: contact?.phone,
        subtitle: _getMessagePreview(lastMessage, includeSender: true),
        lastTimestamp: lastMessage.timestamp,
        unread: unreadByChat[chatId] ?? 0,
        isGroup: false,
        pinned: false,
        avatarUrl: contact?.upic,
      ));
    }

    // Add groups with messages. Prefer the group record, but use group
    // metadata carried by the message when the groups request is incomplete.
    final groupEntries = <String, List<ChatMessage>>{};
    for (final entry in messagesByChat.entries) {
      final last = entry.value.isEmpty ? null : entry.value.first;
      final groupId = last?.groupId?.trim().isNotEmpty == true
          ? normalizeChatId(last!.groupId!.trim())
          : (groups.containsKey(entry.key) ? entry.key : '');
      if (groupId.isNotEmpty) {
        groupEntries[groupId] = entry.value;
      }
    }
    for (final entry in groupEntries.entries) {
      final groupId = entry.key;
      final messages = entry.value;
      if (messages.isEmpty) continue;
      final lastMessage = messages.first;
      ChatGroup? group = groups[groupId];
      if (group == null) {
        for (final candidate in groups.values) {
          if (candidate.id.trim().toLowerCase() == groupId.toLowerCase()) {
            group = candidate;
            break;
          }
        }
      }
      final groupTitle = group?.name.trim().isNotEmpty == true
          ? group!.name.trim()
          : (lastMessage.groupName?.trim().isNotEmpty == true
              ? lastMessage.groupName!.trim()
              : groupId);

      items.add(ChatListItem(
        id: groupId,
        title: groupTitle,
        info: group == null ? null : '${group.members.length} חברים',
        phone: null,
        subtitle: _getMessagePreview(lastMessage, includeSender: true),
        lastTimestamp: lastMessage.timestamp,
        unread: unreadByChat[groupId] ?? 0,
        isGroup: true,
        pinned: false,
      ));
    }

    // Sort by timestamp descending
    items.sort((a, b) => b.lastTimestamp.compareTo(a.lastTimestamp));

    return items;
  }

  String _getMessagePreview(
    ChatMessage message, {
    bool includeSender = false,
  }) {
    final preview = _getMessageBodyPreview(message);
    if (!includeSender) return preview;

    final sender = message.senderDisplayName?.trim().isNotEmpty == true
        ? message.senderDisplayName!.trim()
        : (() {
            final normalizedSender = message.sender.trim().toLowerCase();
            for (final entry in contacts.entries) {
              if (entry.key.trim().toLowerCase() == normalizedSender) {
                return entry.value.displayName.trim();
              }
            }
            return message.sender.trim();
          })();
    return sender.isEmpty ? preview : '$sender: $preview';
  }

  String _getMessageBodyPreview(ChatMessage message) {
    if (message.deletedAt != null) return '🗑️ הודעה נמחקה';
    if (message.imageUrl != null) return '📷 תמונה';
    if (message.fileUrl != null) return '📎 קובץ';
    
    // Handle null or empty body with type-based fallbacks
    final body = message.body?.trim();
    if (body == null || body.isEmpty) {
      if (message.recordType == 'reaction') {
        return '👍 Reacted to a message';
      } else if (message.recordType == 'delete-action') {
        return '🚫 This message was deleted';
      }
      return '...';
    }
    
    return body.length > 50 ? '${body.substring(0, 50)}...' : body;
  }
}

// ---------------------------------------------------------------------------
// Chat Store Notifier
// ---------------------------------------------------------------------------

class ChatStoreNotifier extends Notifier<ChatState> {
  late final ChatApiService _api;
  late final ChatDatabase _db;
  late final RealtimeTransportService _transport;

  StreamSubscription<IncomingServerMessage>? _messageSubscription;
  StreamSubscription<bool>? _connectionSubscription;
  StreamSubscription<void>? _pollTickSubscription;
  StreamSubscription<bool>? _statusSubscription;

  int _lastGapAnalysisTime = 0;
  String? _currentUser;

  /// Newest message timestamp ever applied on this device (see
  /// [kSyncCursorKeyPrefix]).  Persisted alongside the state snapshot.
  int _syncCursorMs = 0;

  /// Lower bound for the next delta pull, derived from the FCM background
  /// tray.  Messages delivered while the app was backgrounded are only known
  /// through the tray, so the resume-time pull must start no later than the
  /// oldest pending push.  Cleared once it has been consumed.
  int? _pendingSyncFloorMs;

  /// True once the initial background server revalidation (contacts, groups,
  /// gap-analysis recovery) has completed at least once for the current user.
  /// Poll ticks are gated on this — NOT on [ChatState.isInitialized], which
  /// with the cache-first flow flips to true as soon as the local cache is
  /// rendered — so an early poll can never read latestTimestamp=0 from an
  /// empty DB and mark all historical messages as unread.
  bool _initialSyncCompleted = false;

  /// True once the server's authoritative `chats[].unreadCount` has been
  /// applied for this session. Until then the badges are deliberately empty
  /// rather than being rebuilt from locally re-imported history.
  bool _serverUnreadApplied = false;

  /// Guards against launching two concurrent initial revalidations when
  /// [initialize] is invoked again before the first background sync finishes.
  bool _initialSyncInFlight = false;
  Future<void>? _initialSyncFuture;
  Future<void>? _messageRecoveryFuture;
  bool _localCacheRestoreInFlight = false;

  /// Prevents concurrent calls to [pullMessages()] during incremental syncs.
  /// When true, subsequent poll ticks or recovery pulls are skipped until the
  /// current pull completes. This prevents overlapping API requests that could
  /// cause state corruption or duplicate processing.
  bool _isPullingMessages = false;

  /// Push payloads can arrive before the cache-first restore finishes. Keep
  /// them until hydration has established the complete local state; otherwise
  /// restoring the database snapshot would replace the notification message.
  final List<Map<String, dynamic>> _pendingPushPayloads = [];

  /// Community group configs loaded from the server; seeded with defaults.
  /// Mirrors Angular's `communityGroupConfigs` field.
  List<CommunityGroupConfig> _communityGroupConfigs = List.unmodifiable(_kSeedCommunityGroups);

  /// Per-chat timers that clear a typing indicator after an idle period.
  final Map<String, Map<String, Timer>> _typingClearTimers = {};

  /// How long after the last typing event to clear the indicator.
  static const Duration _typingClearDelay = Duration(seconds: 5);

  /// Username of the currently authenticated user, normalized to lowercase.
  /// Used to dedupe own-message echoes coming back from the server (which
  /// would otherwise show a duplicate "incoming from me" bubble).
  String? get currentUser => _currentUser;

  String _deletedChatsKeyForUser(String user) => '$kDeletedChatsKeyPrefix:${user.trim().toLowerCase()}';

  @override
  ChatState build() {
    _api = ref.watch(chatApiServiceProvider);
    _db = ref.watch(chatDatabaseProvider);
    _transport = ref.watch(realtimeTransportServiceProvider);
    
    _subscribeToTransport();
    ref.listen<bool>(isUserRestrictedProvider, (_, isRestricted) {
      unawaited(_applyRestriction(isRestricted));
    });
    
    // Clean up subscriptions when the notifier is disposed
    ref.onDispose(() {
      _messageSubscription?.cancel();
      _connectionSubscription?.cancel();
      _pollTickSubscription?.cancel();
      _statusSubscription?.cancel();
      for (final timers in _typingClearTimers.values) {
        for (final t in timers.values) {
          t.cancel();
        }
      }
      _typingClearTimers.clear();
    });
    
    return const ChatState();
  }

  String _messageDedupKey(ChatMessage message) {
    final messageId = message.messageId.trim();
    if (messageId.isNotEmpty) {
      return 'message:${messageId.toLowerCase()}';
    }

    final clientMsgId = message.clientMsgId?.trim() ?? '';
    if (clientMsgId.isNotEmpty) {
      return 'client:${clientMsgId.toLowerCase()}';
    }

    final chatId = normalizeChatId(message.chatId);
    final sender = message.sender.trim().toLowerCase();
    final body = _normalizedIncomingTextForDedup(
      message.body,
      imageUrl: message.imageUrl,
      fileUrl: message.fileUrl,
    );
    final imageUrl = message.imageUrl?.trim().toLowerCase() ?? '';
    final fileUrl = message.fileUrl?.trim().toLowerCase() ?? '';
    final replyToMessageId = message.replyTo?.messageId.trim().toLowerCase() ?? '';
    final forwardedFrom = message.forwardedFrom?.trim().toLowerCase() ?? '';
    final forwardedFromName = message.forwardedFromName?.trim().toLowerCase() ?? '';
    final sentTime = message.effectiveSentTime;
    return [
      'fallback',
      chatId,
      sender,
      body,
      imageUrl,
      fileUrl,
      replyToMessageId,
      forwardedFrom,
      forwardedFromName,
      sentTime,
      message.forwarded,
    ].join('|');
  }

  /// Canonical chat id for a stored message. Direct chats must always be keyed
  /// by the OTHER participant; a non-group message from someone else that is
  /// filed under the current user's own id (a "phantom" self-chat) is
  /// re-keyed to its sender.
  String _canonicalChatId(ChatMessage message) {
    final id = normalizeChatId(message.chatId);
    final me = _currentUser?.trim().toLowerCase() ?? '';
    if (me.isEmpty || !isSameUser(id, me)) return id;
    if ((message.groupId ?? '').trim().isNotEmpty || state.groups.containsKey(id)) {
      return id;
    }
    final sender = normalizeChatId(message.sender);
    return (sender.isNotEmpty && !isSameUser(sender, me)) ? sender : id;
  }

  Map<String, List<ChatMessage>> _normalizeMessagesByChatMap(
    Map<String, List<ChatMessage>> messagesByChat,
  ) {
    if (messagesByChat.isEmpty) return <String, List<ChatMessage>>{};

    final normalized = <String, List<ChatMessage>>{};
    for (final entry in messagesByChat.entries) {
      final chatId = normalizeChatId(entry.key);

      // Fast path: an already-normalized, duplicate-free chat keeps its list
      // identity, so selectors/widgets watching it are not invalidated.
      if (chatId == entry.key && !normalized.containsKey(chatId)) {
        final seen = <String>{};
        var clean = true;
        for (final message in entry.value) {
          if (message.chatId != chatId ||
              _canonicalChatId(message) != chatId ||
              !seen.add(_messageDedupKey(message))) {
            clean = false;
            break;
          }
        }
        if (clean) {
          normalized[chatId] = entry.value;
          continue;
        }
      }

      for (final message in entry.value) {
        final targetId = _canonicalChatId(message);
        final chatMessages = normalized.putIfAbsent(targetId, () => <ChatMessage>[]);
        final indexByKey = <String, int>{
          for (var i = 0; i < chatMessages.length; i++) _messageDedupKey(chatMessages[i]): i,
        };
        final normalizedMessage =
            message.chatId == targetId ? message : message.copyWith(chatId: targetId);
        final key = _messageDedupKey(normalizedMessage);
        final existingIndex = indexByKey[key] ?? -1;
        if (existingIndex >= 0) {
          chatMessages[existingIndex] =
              _hydrateExistingMessage(chatMessages[existingIndex], normalizedMessage);
        } else {
          indexByKey[key] = chatMessages.length;
          chatMessages.add(normalizedMessage);
        }
      }
    }
    return normalized;
  }

  int? _deletedChatTimestamp(String chatId) {
    final normalized = normalizeChatId(chatId);
    final direct = state.deletedChats[normalized];
    if (direct != null) return direct;
    for (final entry in state.deletedChats.entries) {
      if (normalizeChatId(entry.key) == normalized) {
        return entry.value;
      }
    }
    return null;
  }

  void _subscribeToTransport() {
    _messageSubscription = _transport.message$.listen(_handleServerMessage);
    _connectionSubscription = _transport.connected$.listen((connected) {
      _handleConnectionChange(connected);
      if (connected) {
        unawaited(ref.read(outboxProcessorProvider).drainQueue());
      }
    });
    _pollTickSubscription = _transport.pollTick$.listen((_) => _handlePollTick());
    _statusSubscription = _transport.status$.listen(_handleStatusChange);
  }

  void _handleStatusChange(bool isRestricted) {
    // The store reacts through its isUserRestrictedProvider listener.
    ref.read(authStateProvider.notifier).updateUserRestrictedStatus(isRestricted);
  }

  /// Drops everything loaded under the previous approval status and reloads
  /// from the server, which only returns what the new status may see.
  Future<void> _applyRestriction(bool isRestricted) async {
    if (_currentUser == null ||
        state.isRestricted == isRestricted ||
        ref.read(authStateProvider) is! AuthAuthenticated) {
      return;
    }
    state = state.copyWith(isRestricted: isRestricted);
    try {
      // Let an older sync finish first so it cannot re-add purged data.
      await _initialSyncFuture;
    } catch (_) {}
    if (_currentUser == null) return;

    _pendingPushPayloads.clear();
    _syncCursorMs = 0;
    _pendingSyncFloorMs = null;
    state = state.copyWith(
      contacts: const {},
      groups: const {},
      messagesByChat: const {},
      unreadByChat: const {},
    );
    try {
      await _db.clearAll();
      if (kIsWeb) await WebChatStorage.clear(_currentUser!);
    } catch (e) {
      debugPrint('[ChatStore] Failed to purge local data: $e');
    }
    await syncOnLaunch();
  }

  // ---------------------------------------------------------------------------
  // Initialization
  // ---------------------------------------------------------------------------

  /// Initialize chat store — cache-first (stale-while-revalidate).
  ///
  /// Phase 1 (awaited, local-only): restore the persisted snapshot from the
  /// Drift/SQLite database and render it immediately.  When cached data
  /// exists the store is marked initialized on frame 1, so the UI never
  /// waits on the network.
  ///
  /// Phase 2 (fired without awaiting): pull fresh contacts, groups and
  /// missed messages from the server in the background and merge them into
  /// state as they arrive (see [_revalidateFromServer]).
  Future<void> initialize(
    String currentUser, {
    bool startBackgroundSync = true,
  }) async {
    final normalized = currentUser.trim().toLowerCase();

    // -----------------------------------------------------------------------
    // USER-CHANGE GUARD
    // If a different user is logging in while the store still holds data from
    // a previous session, wipe everything (in-memory state + persisted DB)
    // before proceeding.  Without this guard the new user would see the old
    // user's contacts and messages until the first server pull completes.
    // -----------------------------------------------------------------------
    if (_currentUser != null && _currentUser!.toLowerCase() != normalized) {
      // Null out _currentUser before clearAll() so any callbacks that fire
      // during the DB wipe don't accidentally act on the stale username.
      _currentUser = null;
      await clearAll(); // resets state (isInitialized → false) and wipes DB
      _lastGapAnalysisTime = 0;
    }

    // Always keep _currentUser up-to-date so own-message echoes are tagged
    // as outgoing (avoids the "see my message twice" bug).
    _currentUser = normalized;
    await _clearLocalDataOnFirstLaunch(normalized);
    try {
      await _db.repairSelfChatMessages(normalized);
    } catch (e) {
      debugPrint('[CHAT] repairSelfChatMessages failed: $e');
    }
    debugPrint('SYNC_TRACE: Auth complete, triggering syncOnLaunch()');
    unawaited(_retryOutbox());
    unawaited(ref.read(outboxProcessorProvider).drainQueue());

    final isRestricted = ref.read(isUserRestrictedProvider);

    if (state.isInitialized) {
      if (state.isRestricted != isRestricted) {
        state = state.copyWith(isRestricted: isRestricted, currentUser: _currentUser);
      }

      if (!_initialSyncCompleted && !_initialSyncInFlight) {
        unawaited(syncOnLaunch());
      }
      return;
    }

    state = state.copyWith(isLoading: true, isRestricted: isRestricted, currentUser: _currentUser);

    try {
      final deletedChats = await _readDeletedChats(normalized);
      state = state.copyWith(deletedChats: deletedChats, currentUser: _currentUser);

      // Load the persisted incremental-sync high-water mark and the oldest
      // pending background push, so the recovery pull below starts from a
      // cursor that survives a trimmed or partially written message table.
      _syncCursorMs = await _readSyncCursor(normalized);
      _pendingSyncFloorMs = await _readPendingTrayFloor();

      // Chat data is server-authoritative. Do not hydrate contacts, groups,
      // messages, or unread counts from Drift/SQLite or browser storage.
      // The API synchronization below is the only startup source of chat
      // data, avoiding stale or incomplete cache snapshots on web.
      // Unread counters are the exception: they are restored from the local
      // database and the FCM background tray so that opening the app does not
      // wipe the badges of chats the user has not opened yet.
      final restoredUnread = await _restoreUnreadCounts();
      state = state.copyWith(
        contacts: const {},
        groups: const {},
        messagesByChat: const {},
        unreadByChat: isRestricted ? const {} : restoredUnread,
        deletedChats: deletedChats,
        isLoading: false,
        isInitialized: true,
        currentUser: _currentUser,
      );
      // Try to restore cached data so the UI is not blank while syncing.
      // The sync will update with server-authoritative data.
      unawaited(restoreLocalCache());
      // Synchronize from the server in the background.
      if (startBackgroundSync) {
        unawaited(syncOnLaunch());
      }
    } catch (e) {
      // Initialization is best-effort: do not leave the shell permanently
      // behind a loading gate when local storage is unavailable.
      state = state.copyWith(
        isLoading: false,
        isInitialized: true,
        currentUser: _currentUser,
      );
      // Even if initialization fails, try to restore from cache as a fallback.
      unawaited(restoreLocalCache());
      rethrow;
    }

  }

  /// Parses raw sync JSON into models. Large payloads (full sync / deltas) are
  /// decoded in a background isolate so the UI thread never skips frames; the
  /// caller only emits state after the result is back. (On web `compute` runs
  /// inline, which is still correct.)
  Future<List<IncomingServerMessage>> _parseIncomingOffThread(List<dynamic> raw) async {
    if (raw.length < _kOffThreadParseThreshold) return _parseIncomingMessagesSync(raw);
    try {
      return await compute(_parseIncomingMessagesSync, raw);
    } catch (_) {
      return _parseIncomingMessagesSync(raw);
    }
  }

  /// Extracts the authoritative per-chat unread counts from a `/messages/sync`
  /// response.
  ///
  /// The server returns `chats[].unreadCount` on the initial (full) sync. That
  /// is the only source that knows what the user has actually read, because
  /// reads performed on another device never reach this client's local state.
  /// Returns `null` when there is nothing authoritative to apply — a delta
  /// sync carrying no chat list, or a non-web platform — so callers can tell
  /// "the server says everything is read" (an empty map) apart from "the
  /// server did not say", and fall back to their previous behaviour.
  Map<String, int>? _unreadFromServerChats(List<dynamic> chats) {
    // Web only. Mobile keeps its existing semantics, where the FCM background
    // tray contributes counts for pushes the server has not yet accounted for;
    // letting the server overwrite those would drop badges on that platform.
    if (!kIsWeb) return null;
    if (chats.isEmpty) return null;
    final unread = <String, int>{};
    for (final raw in chats) {
      if (raw is! Map) continue;
      final id = '${raw['chatId'] ?? raw['id'] ?? ''}'.trim();
      if (id.isEmpty) continue;
      final value = raw['unreadCount'];
      final count = value is num
          ? value.toInt()
          : int.tryParse('${value ?? ''}') ?? 0;
      if (count > 0) unread[normalizeChatId(id)] = count;
    }
    return unread;
  }

  /// Replaces the badge state with the server's view. Anything the server does
  /// not list as unread is treated as read, which is what makes a fresh load
  /// start clean instead of re-counting backfilled history.
  void _applyServerUnread(List<dynamic> chats) {
    final serverUnread = _unreadFromServerChats(chats);
    if (serverUnread == null) return;
    state = state.copyWith(unreadByChat: serverUnread);
    _serverUnreadApplied = true;
  }

  Future<void> _applyHydrationMessages(List<dynamic> rawMessages) async {
    if (rawMessages.isEmpty) return;

    final importedMessages = await _parseIncomingOffThread(rawMessages);
    await _applyImportedMessages(importedMessages);
  }

  /// Merge rows emitted directly by Drift into Riverpod when the initial
  /// snapshot restore is still catching up or another table failed to decode.
  /// The chat list must never hide valid offline messages merely because the
  /// database stream and the network/store initialization completed out of order.
  void restoreLocalMessages(List<ChatMessage> messages) {
    if (state.isRestricted || messages.isEmpty || state.messagesByChat.isNotEmpty) return;
    _applyMessagesBatch(messages);
  }

  /// Restore the complete persisted snapshot when the chat shell renders
  /// before its normal startup initializer reaches the database phase.
  Future<void> restoreLocalCache() async {
    // The local cache may hold data from before the account was restricted.
    if (_currentUser == null ||
        state.isRestricted ||
        _localCacheRestoreInFlight ||
        state.messagesByChat.isNotEmpty ||
        state.contacts.isNotEmpty ||
        state.groups.isNotEmpty) {
      return;
    }
    _localCacheRestoreInFlight = true;
    try {
      final deletedChats = await _readDeletedChats(_currentUser!);
      PersistedChatState? persisted;
      try {
        persisted = await _db.getPersistedState();
      } catch (error) {
        debugPrint('[ChatStore] Drift getPersistedState failed: $error');
      }
      if (persisted == null ||
          (persisted.messages.isEmpty &&
              persisted.contacts.isEmpty &&
              persisted.groups.isEmpty)) {
        persisted = await WebChatStorage.getPersistedState(_currentUser!);
      }
      if (persisted == null ||
          (persisted.messages.isEmpty &&
              persisted.contacts.isEmpty &&
              persisted.groups.isEmpty)) {
        return;
      }
      state = state.copyWith(
        contacts: Map.fromEntries(
          persisted.contacts.map((contact) => MapEntry(contact.username, contact)),
        ),
        groups: Map.fromEntries(
          persisted.groups.map((group) => MapEntry(group.id, group)),
        ),
        messagesByChat: _filterDeletedChatMessages(
          _groupMessagesByChat(persisted.messages),
          deletedChats,
        ),
        deletedChats: deletedChats,
        isLoading: false,
        isInitialized: true,
      );
      _flushPendingPushPayloads();
    } catch (error) {
      debugPrint('[ChatStore] Immediate local cache restore failed: $error');
    } finally {
      _localCacheRestoreInFlight = false;
    }
  }

  /// Starts the first server hydration with an observable state transition.
  Future<void> syncOnLaunch() async {
    final activeSync = _initialSyncFuture;
    if (_initialSyncInFlight && activeSync != null) {
      await activeSync;
      return;
    }
    state = state.copyWith(isInitialSyncing: true);
    final sync = _revalidateFromServer();
    _initialSyncFuture = sync;
    try {
      await sync;
    } finally {
      if (identical(_initialSyncFuture, sync)) {
        _initialSyncFuture = null;
      }
    }
  }

  Future<void> _retryOutbox() async {
    try {
      final pending = await _db.getOutboxItems();
      for (final item in pending) {
        final payload = ReplyPayload.fromJson(
          Map<String, dynamic>.from(jsonDecode(item.payload) as Map),
        );
        if (payload.user.trim().toLowerCase() != (_currentUser ?? '')) continue;
        try {
          final ack = await _sendReply(payload);
          final pts = ack?['pts'];
          if (pts is num && pts > 0) {
            _updateMessagePts(payload.messageId, pts.toInt());
          }
          _updateMessageStatus(payload.messageId, DeliveryStatus.sent);
          await _db.removeOutboxItem(item.id);
        } catch (_) {
          _updateMessageStatus(payload.messageId, DeliveryStatus.failed);
        }
      }
    } catch (error) {
      debugPrint('[ChatStore] Outbox retry failed: $error');
    }
  }

  /// Background revalidation phase of the cache-first [initialize] flow:
  /// pulls fresh contacts, groups, community configs and missed messages
  /// from the server, merges the background-notification tray, persists the
  /// result, and finally enables poll ticks via [_initialSyncCompleted].
  ///
  /// Never awaited by the UI; errors are logged and swallowed so a network
  /// failure degrades to "cached data only" instead of an error screen.
  Future<void> _revalidateFromServer() async {
    if (_initialSyncInFlight) return;
    _initialSyncInFlight = true;
    state = state.copyWith(isInitialSyncing: true);
    // Let the loading banner paint before any sync work starts, so the
    // spinner animates instead of freezing behind the first heavy step.
    await Future<void>.delayed(const Duration(milliseconds: 16));
    
    // Check for first load or hard reload and force full sync
    final user = _currentUser;
    if (user != null && user.isNotEmpty) {
      final isFirst = await _isFirstLoad(user);
      final isWebReload = await _isWebHardReload();
      
      if (isFirst || isWebReload) {
        await _forceFullSync(user);
        if (isFirst) {
        } else if (isWebReload) {
        }
      }
    }
    
    // Startup state is not hydrated from the local cache, so a delta request
    // would return only messages newer than the cursor and leave the chat
    // list incomplete. Request the full history whenever nothing is in memory.
    final hasInMemoryMessages =
        state.messagesByChat.values.any((messages) => messages.isNotEmpty);
    final startupSyncTimestamp = hasInMemoryMessages ? _syncCursorMs : 0;
    debugPrint('[SYNC-PIPELINE] Starting sync with lastSyncTimestamp: $startupSyncTimestamp');
    var hydratedFromServer = false;
    try {
      try {
        final hydration = await _api.syncChatsAndMessages(
          user: _currentUser!,
          lastSyncTimestamp: startupSyncTimestamp,
        );
        final hydrationMessages = hydration.messages;
        final hydrationChats = hydration.chats;
        debugPrint(
          '[SYNC-PIPELINE] Received mode=${hydration.mode} '
          'chats=${hydrationChats.length} messages=${hydrationMessages.length}',
        );
        try {
          await _db.syncOneToOne(
            chats: hydrationChats,
            messages: hydrationMessages,
            currentUserId: _currentUser,
          );
        } catch (dbError) {
          debugPrint('[SYNC-PIPELINE] DB syncOneToOne failed: $dbError');
        }
        // syncOneToOne persists the server response, but the chat list is
        // rendered from Riverpod state. Apply the same response in memory too;
        // otherwise a fresh install sees an empty list until a later poll even
        // though the database already contains the user's chats.
        // Yield a frame between the DB write and the in-memory merge so the UI
        // keeps animating while hydration completes.
        await Future<void>.delayed(Duration.zero);
        await _applyHydrationMessages(hydrationMessages);
        // The badges come from the server, never from re-importing history:
        // every message above is "new" to this session's empty state, so
        // counting them locally would mark every chat unread.
        _applyServerUnread(hydrationChats);
        hydratedFromServer = true;
        final nextCursor = hydration.nextSyncTimestamp;
        if (nextCursor > _syncCursorMs) {
          _syncCursorMs = nextCursor;
          await _writeSyncCursor(_currentUser!);
        }
      } catch (error, stackTrace) {
        debugPrint(
          '[SYNC-PIPELINE] Chat sync failed: $error\n$stackTrace',
        );
      }
      // 2. Pull fresh contacts and groups
      await Future.wait([
        _pullContacts(),
        _pullGroups(),
      ]);

      // 2a. Load community group configs from the server and synthesise the
      //     community group entries in state.  This must happen BEFORE
      //     recoverMissedMessages so that _normalizeLogMessageForImport can
      //     resolve group IDs from the sender field for community messages
      //     (e.g. sender = 'אקרדיטציה').
      //     Mirrors Angular's loadCommunityGroupConfigs() + the reactive
      //     dovrutGroupSyncEffect that calls syncHardcodedCommunityGroups().
      if (!state.isRestricted) {
        await _loadCommunityGroupConfigs();
        _syncCommunityGroups();
      }

      // 3. Pull missed messages (gap analysis).
      //
      // Use force:true to bypass the 30-second cooldown.  The realtime
      // transport can fire _handleConnectionChange(true) before we reach
      // this point, which advances _lastGapAnalysisTime.  Without force the
      // cooldown would silently skip the initial pull and leave the chat list
      // empty until the next poll tick (≥15 s).
      // The hydration request above already downloaded the same history, so
      // only repeat the (heavy) recovery pull when it failed.
      if (!hydratedFromServer) {
        await recoverMissedMessages(force: true);
      }

      // 4. Consume the pending sync floor; message and unread data come from
      // the server response rather than local notification storage.
      //
      // When notifications arrive while the app is terminated, the
      // firebaseMessagingBackgroundHandler saves each chat's pending unread
      // count to SharedPreferences.  Read that tray now and use it to fill
      // in any chats that the recovery pull may have missed (e.g. server
      // lag, network error, message not yet persisted when the sync endpoint
      // was queried).  We take the MAX so we never downgrade a count that
      // the pull already computed correctly.
      // The pending floor has now been consumed by the recovery pull above;
      // clear it so subsequent delta pulls use the normal high-water mark.
      _pendingSyncFloorMs = null;
      // 5. Persist the fully-synced state immediately so that if the user
      // closes the app right after the first open (before the 2-second deferred
      // timer fires), the recovered messages are already in the DB and the chat
      // list is populated on the very next cold start without needing another
      // server round-trip.
      try {
        await persistNow();
        debugPrint(
          'SYNC_TRACE: Successfully upserted '
          '${state.messagesByChat.values.where((messages) => messages.isNotEmpty).length} chats into local DB',
        );
      } catch (error, stackTrace) {
        debugPrint('SYNC_TRACE: Local DB upsert failed: $error\n$stackTrace');
      }

      // Mark initialization complete, keeping the freshly-accumulated unread
      // counts (from recoverMissedMessages + tray) intact.  This is a no-op
      // when the cache-first phase already flipped the flags.
      state = state.copyWith(
        isLoading: false,
        isInitialized: true,
      );

      // Poll ticks are safe from this point on: the DB now holds the full
      // recovered history, so pullMessages() can never see latestTimestamp=0.
      _initialSyncCompleted = true;

      // 6. Schedule periodic persistence for subsequent state changes
      _schedulePersistence();
    } catch (e, st) {
      debugPrint('[ChatStore] Background revalidation failed: $e\n$st');
      // Degrade gracefully to cached-only data; realtime transport events and
      // subsequent reconnects will retry the recovery pull.
      state = state.copyWith(isLoading: false);
      // Do not leave polling gated forever after a failed cold-start request.
      // The mailbox pull is the lossless recovery path while realtime
      // transports reconnect.
      _initialSyncCompleted = true;
    } finally {
      _initialSyncInFlight = false;
      state = state.copyWith(isInitialSyncing: false);
    }
  }

  Map<String, List<ChatMessage>> _groupMessagesByChat(List<ChatMessage> messages) {
    final result = <String, List<ChatMessage>>{};
    for (final message in messages) {
      final chatId = _canonicalChatId(message);
      final normalizedMessage = message.chatId == chatId ? message : message.copyWith(chatId: chatId);
      final chatMessages = result.putIfAbsent(chatId, () => []);
      final existingIndex = _findEquivalentMessageIndex(chatMessages, normalizedMessage);
      if (existingIndex >= 0) {
        chatMessages[existingIndex] = _hydrateExistingMessage(chatMessages[existingIndex], normalizedMessage);
      } else {
        chatMessages.add(normalizedMessage);
      }
    }
    // Sort each chat's messages by timestamp descending and keep only the most
    // recent [maxMessagesPerChat].  Persistence is non-destructive, so the
    // local DB retains history beyond the in-memory cap; trimming here keeps
    // the working set bounded while the full history stays on disk.
    for (final chatId in result.keys) {
      final msgs = result[chatId]!;
      msgs.sort(compareMessagesBySentTimeDesc);
      if (msgs.length > maxMessagesPerChat) {
        result[chatId] = msgs.sublist(0, maxMessagesPerChat);
      }
    }
    return result;
  }

  Map<String, List<ChatMessage>> _filterDeletedChatMessages(
    Map<String, List<ChatMessage>> messagesByChat,
    Map<String, int> deletedChats,
  ) {
    if (messagesByChat.isEmpty || deletedChats.isEmpty) return messagesByChat;

    final normalizedDeletedChats = <String, int>{
      for (final entry in deletedChats.entries) normalizeChatId(entry.key): entry.value,
    };
    final filtered = <String, List<ChatMessage>>{};
    for (final entry in messagesByChat.entries) {
      final deletedAt = normalizedDeletedChats[normalizeChatId(entry.key)];
      if (deletedAt == null) {
        filtered[normalizeChatId(entry.key)] = entry.value;
        continue;
      }

      final kept = entry.value.where((message) => message.timestamp > deletedAt).toList();
      if (kept.isNotEmpty) {
        kept.sort(compareMessagesBySentTimeDesc);
        filtered[normalizeChatId(entry.key)] = kept;
      }
    }
    return filtered;
  }

  // ---------------------------------------------------------------------------
  // Contacts
  // ---------------------------------------------------------------------------

  Future<void> _pullContacts() async {
    try {
      final contactList = await _api.getContacts();
      final contactMap = Map.fromEntries(contactList.map((c) => MapEntry(c.username, c)));
      state = state.copyWith(contacts: contactMap);
      await _db.upsertContacts(contactList);
    } catch (e) {
      // Use cached data on error
    }
  }

  Contact? getContact(String username) => state.contacts[username];

  String getDisplayName(String username) {
    return state.contacts[username]?.displayName ?? username;
  }

  // ---------------------------------------------------------------------------
  // Groups
  // ---------------------------------------------------------------------------

  Future<void> _pullGroups() async {
    try {
      final groupList = await _api.getGroups();
      final groupMap = Map.fromEntries(groupList.map((g) => MapEntry(g.id, g)));
      state = state.copyWith(groups: groupMap);
      await _db.upsertGroups(groupList);
    } catch (e) {
      // Use cached data on error
    }
  }

  ChatGroup? getGroup(String id) => state.groups[id];

  // ---------------------------------------------------------------------------
  // New chat / group creation (mirrors Angular ChatStoreService.startDirectChat
  // and createGroup so the Flutter "open new chat" / "create group" flows
  // behave identically to the Angular front-end).
  // ---------------------------------------------------------------------------

  /// Ensure a Contact exists for [username] (creating a placeholder if needed)
  /// so it shows up in the chat list right after the user picks it from the
  /// new-chat dialog. Equivalent to Angular `startDirectChat`. Returns the
  /// canonical chat id (case-preserving) the caller should navigate to.
  String startDirectChat(String username) {
    final normalized = username.trim().toLowerCase();
    if (normalized.isEmpty) return '';

    // Case-insensitive lookup — server-side contact keys are not normalized,
    // so we may have e.g. "Username" stored while the picker hands us
    // "username". Don't overwrite a real contact with a placeholder.
    final existing = state.contacts.entries.firstWhere(
      (e) => e.key.trim().toLowerCase() == normalized,
      orElse: () => const MapEntry('', Contact(username: '', displayName: '')),
    );

    String chatId;
    if (existing.key.isEmpty) {
      final placeholder = Contact(
        username: normalized,
        displayName: normalized,
      );
      final newContacts = Map<String, Contact>.from(state.contacts);
      newContacts[normalized] = placeholder;
      state = state.copyWith(contacts: newContacts);
      chatId = normalized;
    } else {
      chatId = existing.key;
    }

    setCurrentChat(chatId);
    return chatId;
  }

  /// Create a new group with the current user as the sole admin and notify
  /// the other members via the existing `/group-update` endpoint. Mirrors
  /// Angular `ChatStoreService.createGroup`.
  ///
  /// Throws if the user is not authenticated, the name is empty, or fewer
  /// than two distinct members were selected (Angular enforces the same).
  Future<ChatGroup> createGroup({
    required String name,
    required List<String> members,
    GroupType type = GroupType.group,
  }) async {
    final user = _currentUser;
    if (user == null || user.isEmpty) {
      throw Exception('יש להתחבר לפני יצירת קבוצה');
    }

    final groupName = name.trim();
    if (groupName.isEmpty) {
      throw Exception('יש להזין שם לקבוצה');
    }

    final normalizedMembers = <String>{
      ...members.map((m) => m.trim().toLowerCase()).where((m) => m.isNotEmpty),
      user,
    }.toList();

    if (normalizedMembers.length < 2) {
      throw Exception('יש לבחור לפחות שני משתתפים');
    }

    final groupId =
        'group:${DateTime.now().millisecondsSinceEpoch}-${DateTime.now().microsecond}';
    final group = ChatGroup(
      id: groupId,
      name: groupName,
      members: normalizedMembers,
      admins: [user],
      createdBy: user,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      type: type,
    );

    // Optimistically insert into state and persist locally.
    final newGroups = Map<String, ChatGroup>.from(state.groups);
    newGroups[group.id] = group;
    state = state.copyWith(groups: newGroups);
    setCurrentChat(group.id);
    await _db.upsertGroup(group);
    _schedulePersistence();

    final membersToNotify = group.members.where((m) => m != user).toList();
    if (membersToNotify.isEmpty) return group;

    // Notify the server (and other members). Failures are not fatal — the
    // group still exists locally and Angular's chat-store also tolerates a
    // failed `sendGroupUpdate` by queueing it.
    try {
      await _api.sendGroupUpdate(GroupUpdatePayload(
        groupId: group.id,
        groupName: group.name,
        groupMembers: group.members,
        groupCreatedBy: group.createdBy,
        groupAdmins: group.admins,
        actorUser: user,
        groupUpdatedAt: group.updatedAt,
        groupType: group.type,
        membersToNotify: membersToNotify,
      ));
    } catch (e) {
      // Silent — the group is already present locally and will be re-synced
      // on the next /group-update push or recoverMissedMessages cycle.
    }

    return group;
  }

  /// Whether the current user is an admin of [groupId].
  bool isGroupAdmin(String groupId) {
    final me = _currentUser;
    if (me == null || me.isEmpty) return false;
    final group = state.groups[groupId];
    if (group == null) return false;
    final admins = (group.admins ?? const <String>[])
        .map((a) => a.trim().toLowerCase())
        .where((a) => a.isNotEmpty)
        .toList();
    return admins.contains(me) || group.createdBy.trim().toLowerCase() == me;
  }

  /// Rename a group. Only admins may rename. Notifies all members.
  Future<void> renameGroup(String groupId, String newName) async {
    final user = _currentUser;
    if (user == null || user.isEmpty) return;
    final group = state.groups[groupId];
    if (group == null) return;
    final trimmedName = newName.trim();
    if (trimmedName.isEmpty || trimmedName == group.name) return;

    final updatedAt = DateTime.now().millisecondsSinceEpoch;
    final updated = ChatGroup(
      id: group.id,
      name: trimmedName,
      members: group.members,
      admins: group.admins,
      createdBy: group.createdBy,
      updatedAt: updatedAt,
      type: group.type,
    );

    final newGroups = Map<String, ChatGroup>.from(state.groups);
    newGroups[groupId] = updated;
    state = state.copyWith(groups: newGroups);
    await _db.upsertGroup(updated);
    _schedulePersistence();

    final membersToNotify = group.members.where((m) => m != user).toList();
    try {
      await _api.sendGroupUpdate(GroupUpdatePayload(
        groupId: updated.id,
        groupName: updated.name,
        groupMembers: updated.members,
        groupCreatedBy: updated.createdBy,
        groupAdmins: updated.admins,
        actorUser: user,
        groupUpdatedAt: updatedAt,
        groupType: updated.type,
        membersToNotify: membersToNotify,
      ));
    } catch (_) {}
  }

  /// Add new members to a group. Only admins may add. Notifies all members.
  Future<void> addGroupMembers(String groupId, List<String> newMembers) async {
    final user = _currentUser;
    if (user == null || user.isEmpty) return;
    final group = state.groups[groupId];
    if (group == null) return;

    final toAdd = newMembers
        .map((m) => m.trim().toLowerCase())
        .where((m) => m.isNotEmpty && !group.members.contains(m))
        .toList();
    if (toAdd.isEmpty) return;

    final updatedAt = DateTime.now().millisecondsSinceEpoch;
    final updatedMembers = [...group.members, ...toAdd];
    final updated = ChatGroup(
      id: group.id,
      name: group.name,
      members: updatedMembers,
      admins: group.admins,
      createdBy: group.createdBy,
      updatedAt: updatedAt,
      type: group.type,
    );

    final newGroups = Map<String, ChatGroup>.from(state.groups);
    newGroups[groupId] = updated;
    state = state.copyWith(groups: newGroups);
    await _db.upsertGroup(updated);
    _schedulePersistence();

    final membersToNotify = updatedMembers.where((m) => m != user).toList();
    try {
      await _api.sendGroupUpdate(GroupUpdatePayload(
        groupId: updated.id,
        groupName: updated.name,
        groupMembers: updated.members,
        groupCreatedBy: updated.createdBy,
        groupAdmins: updated.admins,
        actorUser: user,
        groupUpdatedAt: updatedAt,
        groupType: updated.type,
        membersToNotify: membersToNotify,
      ));
    } catch (_) {}
  }

  /// Remove a member from a group. Only admins may remove others.
  /// Members may remove themselves (leave).
  Future<void> removeGroupMember(String groupId, String member) async {
    final user = _currentUser;
    if (user == null || user.isEmpty) return;
    final group = state.groups[groupId];
    if (group == null) return;

    final normalizedMember = member.trim().toLowerCase();
    if (!group.members.contains(normalizedMember)) return;

    final updatedAt = DateTime.now().millisecondsSinceEpoch;
    final updatedMembers =
        group.members.where((m) => m != normalizedMember).toList();
    final updatedAdmins =
        group.admins?.where((a) => a != normalizedMember).toList();

    final updated = ChatGroup(
      id: group.id,
      name: group.name,
      members: updatedMembers,
      admins: updatedAdmins,
      createdBy: group.createdBy,
      updatedAt: updatedAt,
      type: group.type,
    );

    final newGroups = Map<String, ChatGroup>.from(state.groups);
    newGroups[groupId] = updated;
    state = state.copyWith(groups: newGroups);
    await _db.upsertGroup(updated);
    _schedulePersistence();

    // Notify remaining members and also the removed member so their client
    // can drop the group from their list.
    final membersToNotify = [
      ...updatedMembers,
      normalizedMember,
    ].where((m) => m != user).toList();
    try {
      await _api.sendGroupUpdate(GroupUpdatePayload(
        groupId: updated.id,
        groupName: updated.name,
        groupMembers: updated.members,
        groupCreatedBy: updated.createdBy,
        groupAdmins: updated.admins,
        actorUser: user,
        groupUpdatedAt: updatedAt,
        groupType: updated.type,
        membersToNotify: membersToNotify,
      ));
    } catch (_) {}
  }

  /// Leave a group (current user removes themselves and drops the group locally).
  Future<void> leaveGroup(String groupId) async {
    final user = _currentUser;
    if (user == null || user.isEmpty) return;
    await removeGroupMember(groupId, user);
    // After removeGroupMember the group still exists in state (without this
    // user). Fully remove it so it no longer appears in the user's list.
    final newGroups = Map<String, ChatGroup>.from(state.groups);
    newGroups.remove(groupId);
    state = state.copyWith(groups: newGroups);
  }

  /// Whether the current user is allowed to send messages to [chatId]. Always
  /// true for direct messages and regular groups; for community groups only
  /// admins (and the group creator) may post — mirroring Angular
  /// `canUserSendToCommunityGroup` / `canSendToActiveChat`.
  bool canSendToChat(String? chatId) {
    if (chatId == null || chatId.isEmpty) return false;
    final group = state.groups[chatId];
    if (group == null) return true; // direct chat
    if (group.type != GroupType.community) return true;

    final me = _currentUser;
    if (me == null || me.isEmpty) return false;

    final admins = (group.admins ?? const <String>[])
        .map((a) => a.trim().toLowerCase())
        .where((a) => a.isNotEmpty)
        .toList();
    if (admins.contains(me)) return true;
    return group.createdBy.trim().toLowerCase() == me;
  }

  // ---------------------------------------------------------------------------
  // Messages
  // ---------------------------------------------------------------------------

  /// Get messages for a chat
  List<ChatMessage> getMessages(String chatId) {
    final normalizedChatId = normalizeChatId(chatId);
    return state.messagesByChat[normalizedChatId] ?? state.messagesByChat[chatId] ?? [];
  }

  /// Fetch the current user's message history from the API for an opened chat.
  /// The result is kept only in the in-memory Riverpod state.
  /// Uses incremental sync (since the last sync cursor) instead of full history.
  Future<void> loadChatHistory(String chatId) async {
    final user = _currentUser;
    if (user == null || user.isEmpty || chatId.trim().isEmpty) return;
    // Realtime transport already delivers new messages while the app is open,
    // so re-pulling on every chat open only adds network and state churn that
    // makes opening a chat feel frozen. Throttle the pull per chat.
    final key = normalizeChatId(chatId);
    final now = DateTime.now().millisecondsSinceEpoch;
    final last = _lastChatHistoryPullMs[key] ?? 0;
    if (now - last < 60000) return;
    _lastChatHistoryPullMs[key] = now;
    // Use incremental sync to fetch only new messages since the last sync cursor.
    final since = await _resolveSyncCursor();
    await pullMessages(since: since);
  }

  final Map<String, int> _lastChatHistoryPullMs = {};

  /// PHASE 8: Load cached messages from SQLite for instant UI display.
  ///
  /// This method loads messages from the local SQLite database without making
  /// an API call. It's used to show cached messages immediately when the user
  /// opens a chat, creating the illusion of instant load. The actual sync
  /// (via loadChatHistory) happens in the background.
  ///
  /// Returns the number of messages loaded, or -1 on error.
  /// Does NOT modify state; only returns messages for the UI to display.
  Future<List<ChatMessage>> loadCachedMessagesForChat(String chatId) async {
    if (chatId.trim().isEmpty) {
      debugPrint(
        '🔍📱 [ChatStoreService] ⚠️ Empty chat ID for cached load',
      );
      return [];
    }

    try {
      debugPrint(
        '🔍📱 [ChatStoreService] PHASE 8: Loading cached messages for $chatId from SQLite',
      );

      // Load up to 100 recent messages from local database
      final cachedMessages = await _db.getMessagesByChatId(
        normalizeChatId(chatId),
        limit: 100,
      );

      if (cachedMessages.isNotEmpty) {
        debugPrint(
          '✅🔍📱 [ChatStoreService] Loaded ${cachedMessages.length} cached messages for $chatId',
        );
      } else {
        debugPrint(
          '🔍📱 [ChatStoreService] No cached messages found for $chatId (fresh chat or first load)',
        );
      }

      return cachedMessages;
    } catch (e, st) {
      debugPrint(
        '❌🔍📱 [ChatStoreService] Error loading cached messages for $chatId: $e\n$st',
      );
      return [];
    }
  }

  /// PHASE 8: Apply cached messages to state for instant UI display.
  ///
  /// This complements loadCachedMessagesForChat by updating the Riverpod state
  /// with the cached messages so they appear in the UI immediately.
  void applyCachedMessagesForChat(String chatId, List<ChatMessage> messages) {
    if (messages.isEmpty) return;
    
    debugPrint(
      '🔍📱 [ChatStoreService] PHASE 8: Applying ${messages.length} cached messages to state for $chatId',
    );
    
    // Use the internal _addMessagesToState to properly merge with existing state
    _addMessagesToState(messages);
  }

  /// Load older messages (pagination) for a specific chat.
  /// Fetches messages older than [beforeTimestamp] and returns the count of new messages added.
  /// This is used for "load more" functionality when scrolling to the top of the message list.
  Future<int?> loadOlderMessages(
    String chatId,
    int beforeTimestamp,
  ) async {
    final user = _currentUser;
    if (user == null || user.isEmpty || chatId.trim().isEmpty) {
      return null;
    }

    try {
      debugPrint(
        '📱🔄 [ChatStoreService] Loading older messages for $chatId before $beforeTimestamp',
      );

      // Fetch older messages from database (up to 20 older messages before this timestamp)
      final olderMessages = await _db.getOlderMessages(
        chatId: normalizeChatId(chatId),
        beforeTimestamp: beforeTimestamp,
        limit: 20,
      );

      if (olderMessages.isEmpty) {
        // Local history exhausted: fetch the next page from the server.
        final fetched = await _api.fetchOlderChatMessages(
          user: user,
          chatId: normalizeChatId(chatId),
          beforeTimestamp: beforeTimestamp,
          limit: 20,
        );
        if (fetched.isEmpty) return 0;
        final before = state.messagesByChat[normalizeChatId(chatId)]?.length ?? 0;
        await _applyImportedMessages(fetched);
        _schedulePersistence();
        final after = state.messagesByChat[normalizeChatId(chatId)]?.length ?? 0;
        return after > before ? after - before : 0;
      }

      if (olderMessages.isEmpty) {
        debugPrint(
          '✅📱 [ChatStoreService] No older messages found for $chatId before $beforeTimestamp',
        );
        return 0;
      }

      // Add to in-memory state (merge with existing messages, avoiding duplicates)
      _addMessagesToState(olderMessages);

      debugPrint(
        '✅📱 [ChatStoreService] Added ${olderMessages.length} older messages to state for $chatId',
      );

      return olderMessages.length;
    } catch (e) {
      debugPrint(
        '❌📱 [ChatStoreService] Error loading older messages: $e',
      );
      return null;
    }
  }

  /// Helper to add messages to in-memory state, avoiding duplicates
  void _addMessagesToState(List<ChatMessage> newMessages) {
    if (newMessages.isEmpty) return;

    final updatedByChat = Map<String, List<ChatMessage>>.from(state.messagesByChat);

    for (final message in newMessages) {
      final chatId = normalizeChatId(message.chatId);
      final normalizedMessage =
          message.chatId == chatId ? message : message.copyWith(chatId: chatId);
      final existing = List<ChatMessage>.from(updatedByChat[chatId] ?? []);

      final existingIndex = _findEquivalentMessageIndex(existing, normalizedMessage);
      if (existingIndex >= 0) {
        existing[existingIndex] = _hydrateExistingMessage(existing[existingIndex], normalizedMessage);
      } else {
        // Add and re-sort by timestamp descending (newest first)
        existing.add(normalizedMessage);
      }

      existing.sort(compareMessagesBySentTimeDesc);
      if (existing.length > maxMessagesPerChat) {
        existing.removeRange(maxMessagesPerChat, existing.length);
      }
      updatedByChat[chatId] = existing;
    }

    state = state.copyWith(messagesByChat: updatedByChat);
  }

  /// Pull messages since a timestamp
  Future<void> pullMessages({int? since}) async {
    final user = _currentUser;
    if (user == null || user.isEmpty) return;
    // The initial recovery downloads the complete durable history. An
    // incremental pull racing it can use the cursor written by the first
    // page, receive an empty delta, and make startup appear to have no chats.
    // Gate every caller (including delayed push-recovery timers), not only the
    // poll tick, until the authoritative startup recovery has completed.
    if (!_initialSyncCompleted || _initialSyncInFlight) return;

    // Prevent overlapping sync calls. If a pull is already in progress,
    // skip this call and rely on the next poll tick.
    if (_isPullingMessages) return;

    _isPullingMessages = true;
    try {
      int latestTimestamp;
      if (since != null) {
        latestTimestamp = since;
      } else {
        // Derive the cursor from the persisted high-water mark combined with
        // the local table, so a trimmed / unavailable / partially written
        // message table can't silently reset the cursor to 0 and stop the
        // polling fallback from making progress.
        latestTimestamp = await _resolveSyncCursor();
      }

      // A zero cursor with nothing in memory means the startup full sync did
      // not deliver any history (e.g. first request failed right after a fresh
      // install). Retry it as a full sync instead of silently doing nothing,
      // otherwise the chat list stays empty until the app is reinstalled.
      final needsFullSync = latestTimestamp <= 0 &&
          !state.messagesByChat.values.any((messages) => messages.isNotEmpty);
      if (latestTimestamp <= 0 && !needsFullSync) return;

      final syncResult = await _api.syncChatsAndMessages(
        user: user,
        lastSyncTimestamp: latestTimestamp,
      );

      final newMessages = syncResult.messages;
      final updatedChats = syncResult.chats;

      if (updatedChats.isNotEmpty || newMessages.isNotEmpty) {
        try {
          await _db.syncOneToOne(
            chats: updatedChats,
            messages: newMessages,
            currentUserId: user,
          );
        } catch (dbError) {
          debugPrint('[PULL] DB syncOneToOne failed: $dbError');
        }

        final normalizedMessages = await _parseIncomingOffThread(newMessages);

        if (needsFullSync) {
          final unreadBaseline = Map<String, int>.from(state.unreadByChat);
          await _applyImportedMessages(normalizedMessages);
          final serverUnread = _unreadFromServerChats(updatedChats);
          if (serverUnread != null) {
            state = state.copyWith(unreadByChat: serverUnread);
            _serverUnreadApplied = true;
          } else {
            state = state.copyWith(unreadByChat: unreadBaseline);
          }
          if (syncResult.nextSyncTimestamp > _syncCursorMs) {
            _syncCursorMs = syncResult.nextSyncTimestamp;
            await _writeSyncCursor(user);
          }
          _schedulePersistence();
          return;
        }

        // Route each message through the same handler used by realtime transport
        // so that action payloads (read-receipt, delete-action, etc.) are handled
        // correctly and regular messages are applied to the chat store.
        // Batch the delta: text messages are merged and emitted once (instead of
        // one state emission per message); unread badges are updated in a
        // single emission too. Action payloads keep their dedicated handlers.
        if (normalizedMessages.length > 1) {
          _applyDeltaBatch(normalizedMessages);
        } else {
          for (final message in normalizedMessages) {
            _handleServerMessage(_normalizeLogMessageForImport(message));
          }
        }

        if (syncResult.nextSyncTimestamp > _syncCursorMs) {
          _syncCursorMs = syncResult.nextSyncTimestamp;
          await _writeSyncCursor(user);
        }

        _schedulePersistence();
      }
    } catch (e) {
      // Log error, continue with cached data
      debugPrint('[PULL] pullMessages failed: $e');
    } finally {
      _isPullingMessages = false;
    }
  }

  /// Applies a delta of server messages with a single state emission for the
  /// text messages and a single emission for the unread badges.
  void _applyDeltaBatch(List<IncomingServerMessage> raw) {
    final prepared = _prepareImportedMessages(raw);

    final knownIds = <String>{
      for (final messages in state.messagesByChat.values)
        for (final m in messages) m.messageId,
    };
    final isAppForeground =
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    final activeChatId = normalizeChatId(state.currentChatId ?? '');
    final unreadIncrements = <String, int>{};
    if (_canIncrementUnread) {
      for (final m in prepared.textMessages) {
        if (m.messageId.isEmpty || knownIds.contains(m.messageId)) continue;
        if (m.direction != MessageDirection.incoming) continue;
        final chatId = normalizeChatId(m.chatId);
        if (chatId == activeChatId && isAppForeground) continue;
        unreadIncrements[chatId] = (unreadIncrements[chatId] ?? 0) + 1;
      }
    }

    if (prepared.textMessages.isNotEmpty) {
      _applyMessagesBatch(prepared.textMessages);
    }
    if (unreadIncrements.isNotEmpty) {
      final newUnread = Map<String, int>.from(state.unreadByChat);
      unreadIncrements.forEach((chatId, count) {
        newUnread[chatId] = (newUnread[chatId] ?? 0) + count;
      });
      state = state.copyWith(unreadByChat: newUnread);
    }
    for (final msg in prepared.actionMessages) {
      _handleServerMessage(msg);
    }
  }

  /// Recover missed messages (gap analysis)
  Future<void> recoverMissedMessages({bool force = false}) async {
    final activeRecovery = _messageRecoveryFuture;
    if (activeRecovery != null) {
      await activeRecovery;
      return;
    }

    final recovery = _recoverMissedMessages(force: force);
    _messageRecoveryFuture = recovery;
    try {
      await recovery;
    } finally {
      if (identical(_messageRecoveryFuture, recovery)) {
        _messageRecoveryFuture = null;
      }
    }
  }

  Future<void> _recoverMissedMessages({bool force = false}) async {
    final now = DateTime.now().millisecondsSinceEpoch;

    // Cooldown check (unless forced)
    if (!force && (now - _lastGapAnalysisTime) < gapAnalysisCooldownMs) {
      return;
    }

    _lastGapAnalysisTime = now;

    try {
      // The branch decision is based on whether this device has any local
      // history at all; a device with an empty message table must always take
      // the batch-import path so a full history load never inflates the unread
      // badges. The incremental branch uses the resolved cursor (which also
      // accounts for the persisted high-water mark and the FCM background
      // tray) rather than the raw table maximum.
      bool localDbHasMessages = true;
      try {
        localDbHasMessages = await _db.hasMessages();
      } catch (_) {
        // DB unavailable (web without WASM files); the in-memory state still
        // determines whether a complete visible history is required.
        localDbHasMessages = false;
      }

      // Startup intentionally begins with an empty in-memory state and does
      // not hydrate chat data from Drift/SQLite. Therefore a populated local
      // database must not make this look like an incremental-only startup:
      // using its cursor here would leave the UI empty because only messages
      // newer than the cursor are returned. Rebuild the visible chat list from
      // the authoritative server history whenever memory has no messages.
      final hasInMemoryMessages = state.messagesByChat.values.any((messages) => messages.isNotEmpty);
      final user = _currentUser;
      if (user == null || user.isEmpty) return;

      if (!localDbHasMessages || !hasInMemoryMessages) {
        // No visible in-memory history (first install, DB cleared, or a
        // server-authoritative startup): use /messages/sync with last_sync_timestamp: 0
        final unreadBaseline = Map<String, int>.from(state.unreadByChat);
        final syncResult = await _api.syncChatsAndMessages(
          user: user,
          lastSyncTimestamp: 0,
        );
        final chats = syncResult.chats;
        final messages = syncResult.messages;

        if (chats.isNotEmpty || messages.isNotEmpty) {
          try {
            await _db.syncOneToOne(
              chats: chats,
              messages: messages,
              currentUserId: user,
            );
          } catch (e) {
            debugPrint('[GAP-RECOVERY] DB sync failed: $e');
          }

          final normalized = await _parseIncomingOffThread(messages);

          if (normalized.isNotEmpty) {
            await _applyImportedMessages(normalized);
          }
        }

        if (syncResult.nextSyncTimestamp > _syncCursorMs) {
          _syncCursorMs = syncResult.nextSyncTimestamp;
          await _writeSyncCursor(user);
        }

        // The batch import above re-adds the whole history, so any counts it
        // produced are meaningless. Prefer the server's chat list; fall back to
        // the pre-import baseline when this response carried none.
        final serverUnread = _unreadFromServerChats(chats);
        if (serverUnread != null) {
          state = state.copyWith(unreadByChat: serverUnread);
          _serverUnreadApplied = true;
        } else {
          state = state.copyWith(unreadByChat: unreadBaseline);
        }
      } else {
        // Incremental update: use the normal per-message handler so that new
        // messages increment unread counts for the user.
        await pullMessages(since: await _resolveSyncCursor());
      }
    } catch (e) {
      debugPrint('[GAP-RECOVERY] Failed to recover missed messages: $e');
    }
  }

  /// Schedule push recovery pulls (for truncated push payloads)
  void schedulePushRecoveryPulls() {
    for (final delayMs in pushRecoveryPullDelaysMs) {
      Future.delayed(Duration(milliseconds: delayMs), pullMessages);
    }
  }

  // ---------------------------------------------------------------------------
  // Full sync (mirrors Angular ChatStoreService.forceSyncAllMessagesAndClearCache)
  // ---------------------------------------------------------------------------

  /// Wipe the local cache completely, then pull a fresh copy of all data
  /// from the server. Mirrors Angular's `forceSyncAllMessagesAndClearCache`.
  ///
  /// Progress is exposed via [state.isSyncing], [state.syncProgressPercent],
  /// and [state.syncProgressLabel] so the UI can show a progress overlay.
  ///
  /// Throws on unrecoverable errors (e.g. not authenticated, no network).
  Future<void> forceSyncAllMessagesAndClearCache() async {
    final user = _currentUser;
    if (user == null || user.isEmpty) {
      throw Exception('יש להתחבר לפני סנכרון מלא');
    }

    state = state.copyWith(
      isSyncing: true,
      syncProgressPercent: 0,
      syncProgressLabel: 'מנקה מטמון מקומי...',
    );

    try {
      // 1. Wipe the local Drift database (best-effort; may fail on Flutter web
      //    where the Drift SQLite WASM runtime requires sqlite3.wasm / drift_worker.js
      //    in the web/ folder. If missing, the batch-delete throws a non-Exception
      //    Dart Error. We catch it and continue – the in-memory state is cleared
      //    below and the server pull re-populates everything fresh.)
      try {
        await _db.clearAll();
      } catch (_) {
        // DB clear failed (e.g. sqlite3.wasm not available on web).
        // The in-memory state is still cleared in the copyWith below.
      }
      // The full sync re-downloads the entire history, so the incremental
      // high-water mark starts over and is rebuilt by the batch import below.
      _syncCursorMs = 0;
      _pendingSyncFloorMs = null;
      state = state.copyWith(
        messagesByChat: const {},
        unreadByChat: const {},
        groups: const {},
        syncProgressPercent: 10,
        syncProgressLabel: 'טוען אנשי קשר...',
      );

      // 2. Re-pull contacts.
      await _pullContacts();
      state = state.copyWith(
        syncProgressPercent: 20,
        syncProgressLabel: 'טוען קבוצות...',
      );

      // 3. Re-pull groups (community/runtime list).
      await _pullGroups();
      state = state.copyWith(
        syncProgressPercent: 30,
        syncProgressLabel: 'טוען נתוני קבוצות מהשרת...',
      );

      // 4. Load groups persisted in the server DB and merge them — mirrors
      //    Angular's `loadUserChatGroupsFromDb()` which prefers the server
      //    record when its `updatedAt` is newer than the local one.
      await _mergeUserChatGroups();

      // 4a. Reload community group configs and synthesise community groups so
      //     they appear in state before the logs pull.  Mirrors Angular's
      //     loadCommunityGroupConfigs() + syncHardcodedCommunityGroups().
      await _loadCommunityGroupConfigs();
      _syncCommunityGroups();

      state = state.copyWith(
        syncProgressPercent: 40,
        syncProgressLabel: 'מרענן נתונים...',
      );

      // 5. Sync all chats (1-to-1 conversations) and messages from the server.
      //    This ensures that all chat conversations are populated, even those
      //    without recent messages. The syncChatsAndMessages endpoint returns
      //    the complete list of active chats and full message history when lastSyncTimestamp is 0.
      state = state.copyWith(
        syncProgressPercent: 50,
        syncProgressLabel: 'סנכרון כל השיחות וההודעות...',
      );
      List<dynamic> syncedChats = const [];
      List<dynamic> rawSyncedMessages = const [];
      List<IncomingServerMessage> normalizedSyncedMessages = const [];
      try {
        final chatSync = await _api.syncChatsAndMessages(
          user: user,
          lastSyncTimestamp: 0, // Full sync from the beginning
        );
        syncedChats = chatSync.chats;
        final syncedMessages = chatSync.messages;
        rawSyncedMessages = syncedMessages;
        normalizedSyncedMessages = await _parseIncomingOffThread(syncedMessages);

        if (chatSync.nextSyncTimestamp > _syncCursorMs) {
          _syncCursorMs = chatSync.nextSyncTimestamp;
          await _writeSyncCursor(user);
        }

        debugPrint(
          '[FULL-SYNC] Synced ${syncedChats.length} chats and ${syncedMessages.length} messages',
        );
      } catch (error) {
        debugPrint('[FULL-SYNC] Chat sync failed: $error');
      }

      final polledMessages = <IncomingServerMessage>[];
      try {
        final polled = await _api.pollMessages();
        polledMessages.addAll(polled);
      } catch (_) {
        // Polling failures are non-fatal; syncChatsAndMessages covers history.
      }

      if (syncedChats.isNotEmpty || rawSyncedMessages.isNotEmpty) {
        try {
          await _db.syncOneToOne(
            chats: syncedChats,
            messages: rawSyncedMessages,
            currentUserId: user,
          );
        } catch (e) {
          debugPrint('[FULL-SYNC] DB syncOneToOne failed: $e');
        }
      }

      final importedMessages = <IncomingServerMessage>[
        ...normalizedSyncedMessages,
        ...polledMessages,
      ];
      if (importedMessages.isNotEmpty) {
        await _applyImportedMessages(importedMessages);
      }

      state = state.copyWith(
        syncProgressPercent: 60,
        syncProgressLabel: 'מושך הודעות...',
      );

      state = state.copyWith(
        syncProgressPercent: 85,
        syncProgressLabel: 'מסיים...',
      );

      // 7. Adopt the server's unread counts. The full re-import above made
      //    every message look new, so the only trustworthy source is the
      //    `unreadCount` the server returned with the chat list.
      _applyServerUnread(syncedChats);

      // 8. Persist to disk immediately (do not defer via _schedulePersistence so
      //    that data survives an app close that happens right after the sync).
      await persistNow();
      state = state.copyWith(
        syncProgressPercent: 100,
        isInitialized: true,
      );
      // A full sync is a comprehensive pull — the DB now holds complete
      // history, so poll ticks are safe even if the cache-first initial
      // revalidation never ran (e.g. sync triggered right after login).
      _initialSyncCompleted = true;
    } finally {
      // Safety reset: during the sync the local state is cleared and
      // repopulated, so realtime deliveries or poll ticks firing between async
      // steps can inflate badges for messages that belong to the (now-cleared)
      // history. Fall back to a clean slate only when the server never told us
      // what is unread; otherwise its counts, applied above, must survive.
      state = state.copyWith(
        isSyncing: false,
        syncProgressPercent: 0,
        syncProgressLabel: '',
        unreadByChat: _serverUnreadApplied ? state.unreadByChat : const {},
      );
    }
  }

  ({List<ChatMessage> textMessages, List<IncomingServerMessage> actionMessages})
      _prepareImportedMessages(List<IncomingServerMessage> rawMessages) {
    final filtered = <IncomingServerMessage>[];
    for (final raw in rawMessages) {
      if (_shouldSkipImportedMessage(raw)) continue;
      filtered.add(_normalizeLogMessageForImport(raw));
    }

    if (filtered.isEmpty) {
      return (
        textMessages: const <ChatMessage>[],
        actionMessages: const <IncomingServerMessage>[],
      );
    }

    debugPrint(
      '[LOGS SYNC] After filtering: ${filtered.length} messages remain '
      '(removed ${rawMessages.length - filtered.length} system/sentinel messages)',
    );

    _ensureGroupsFromImportedLogs(filtered);

    final textMessages = <ChatMessage>[];
    final actionMessages = <IncomingServerMessage>[];

    for (final msg in filtered) {
      final type = (msg.type ?? '').trim().toLowerCase();
      if (_kImportedActionTypes.contains(type)) {
        actionMessages.add(msg);
      } else {
        final chatMsg = _buildChatMessageFromServer(msg);
        if (chatMsg != null) textMessages.add(chatMsg);
      }
    }

    final dedupedTextMessages = _groupMessagesByChat(textMessages)
        .values
        .expand((messages) => messages)
        .toList();

    return (
      textMessages: dedupedTextMessages,
      actionMessages: actionMessages,
    );
  }

  bool _shouldSkipImportedMessage(IncomingServerMessage msg) {
    final type = (msg.type ?? '').trim().toLowerCase();
    if (_kImportedActionTypes.contains(type)) return false;

    final sender = (msg.sender ?? '').trim().toLowerCase();
    if (sender.isEmpty || sender == 'system') return true;

    final body = (msg.body ?? '').trim().toLowerCase();
    if ((body == 'new notification' || body == 'new reaction') &&
        msg.imageUrl == null &&
        msg.fileUrl == null) {
      return true;
    }

    return false;
  }

  Future<void> _applyImportedMessages(List<IncomingServerMessage> rawMessages) async {
    if (rawMessages.isEmpty) return;

    final prepared = _prepareImportedMessages(rawMessages);
    if (prepared.textMessages.isNotEmpty) {
      _applyMessagesBatch(prepared.textMessages);
    }

    for (final msg in prepared.actionMessages) {
      _handleServerMessage(msg); // delete / edit / reaction / group-update
    }

    debugPrint(
      '[LOGS SYNC] Applied ${prepared.textMessages.length} text messages + '
      '${prepared.actionMessages.length} action messages to state',
    );
  }

  // ---------------------------------------------------------------------------
  // Full-sync helpers (mirrors Angular normalizeLogsMessagesForImport,
  //   ensureGroupsFromImportedLogs, applyRegularIncomingMessagesBulk)
  // ---------------------------------------------------------------------------

  /// Normalise a single logs message for batch import.
  ///
  /// • Resolves [IncomingServerMessage.groupId] from the sender field when
  ///   the sender ID matches a known group (mirrors Angular's group:// check).
  /// • Strips the "SenderName: body" prefix embedded in group message bodies
  ///   by the server and promotes it to [IncomingServerMessage.groupSenderName].
  /// • Preserves the resolved group name from local state when the server
  ///   record only stores the group ID as its name.
  IncomingServerMessage _normalizeLogMessageForImport(IncomingServerMessage msg) {
    final rawGroupId = (msg.groupId ?? '').trim();
    final rawSender  = (msg.sender  ?? '').trim();

    // Resolve groupId from sender when sender looks like a group.
    String resolvedGroupId = normalizeChatId(rawGroupId);
    if (resolvedGroupId.isEmpty && rawSender.isNotEmpty) {
      final senderNorm = rawSender.toLowerCase();
      if (senderNorm.startsWith('group:') ||
          state.groups.keys.any((groupId) => normalizeChatId(groupId) == senderNorm)) {
        resolvedGroupId = senderNorm;
      }
    }

    if (resolvedGroupId.isEmpty) {
      // Not a group message — still strip an explicit sender-prefix if present.
      final gsn = (msg.groupSenderName ?? '').trim();
      if (gsn.isNotEmpty && msg.body != null) {
        final strippedBody = _stripGroupSenderPrefixFromBody(msg.body!, gsn);
        if (strippedBody != msg.body) {
          return _copyMsgWith(msg, body: strippedBody);
        }
      }
      return msg;
    }

    final existingGroup = state.groups[resolvedGroupId] ??
        (() {
          for (final entry in state.groups.entries) {
            if (normalizeChatId(entry.key) == resolvedGroupId) {
              return entry.value;
            }
          }
          return null;
        })();
    final rawGroupName   = (msg.groupName ?? '').trim();
    final rawBody        = (msg.body      ?? '').trim();

    // Determine the best group name.
    final String resolvedGroupName;
    if (rawGroupName.isNotEmpty &&
        rawGroupName.toLowerCase() != resolvedGroupId) {
      // The record carries a real human-readable name.
      resolvedGroupName = rawGroupName;
    } else if (existingGroup != null && existingGroup.name.isNotEmpty) {
      // Fall back to the locally-cached name.
      resolvedGroupName = existingGroup.name;
    } else {
      // Last resort: use the raw group-name field if present, else the ID.
      resolvedGroupName = rawGroupName.isNotEmpty ? rawGroupName : resolvedGroupId;
    }

    // groupSenderName comes exclusively from the server field — never extracted
    // from the message body.  The display name in the bubble is resolved via
    // getDisplayName(groupSenderName) so it reflects the device contact name.
    final String groupSenderName = (msg.groupSenderName ?? '').trim();
    String body = rawBody;

    // If groupSenderName was provided by the backend, strip any matching prefix
    // from the body so the name does not appear twice (in the bubble AND the text).
    if (groupSenderName.isNotEmpty && rawBody.isNotEmpty) {
      body = _stripGroupSenderPrefixFromBody(rawBody, groupSenderName);
    }

    return _copyMsgWith(
      msg,
      groupId:        resolvedGroupId,
      groupName:      resolvedGroupName,
      groupSenderName: groupSenderName.isNotEmpty ? groupSenderName : msg.groupSenderName,
      body:           body.isNotEmpty ? body : rawBody,
      groupType:      msg.groupType ?? existingGroup?.type.name,
    );
  }

  /// Return a shallow copy of [msg] with optional field overrides.
  IncomingServerMessage _copyMsgWith(
    IncomingServerMessage msg, {
    String? groupId,
    String? groupName,
    String? groupSenderName,
    String? body,
    String? groupType,
  }) {
    return IncomingServerMessage(
      messageId:        msg.messageId,
      sender:           msg.sender,
      toUser:           msg.toUser,
      recipient:        msg.recipient,
      type:             msg.type,
      chatId:           msg.chatId,
      isTyping:         msg.isTyping,
      editedAt:         msg.editedAt,
      deletedAt:        msg.deletedAt,
      messageIds:       msg.messageIds,
      readAt:           msg.readAt,
      targetMessageId:  msg.targetMessageId,
      emoji:            msg.emoji,
      reactor:          msg.reactor,
      reactorName:      msg.reactorName,
      body:             body          ?? msg.body,
      timestamp:        msg.timestamp,
      imageUrl:         msg.imageUrl,
      fileUrl:          msg.fileUrl,
      groupId:          groupId       ?? msg.groupId,
      groupName:        groupName     ?? msg.groupName,
      groupMembers:     msg.groupMembers,
      groupCreatedBy:   msg.groupCreatedBy,
      groupAdmins:      msg.groupAdmins,
      groupUpdatedAt:   msg.groupUpdatedAt,
      groupType:        groupType     ?? msg.groupType,
      groupSenderName:  groupSenderName ?? msg.groupSenderName,
      replyToMessageId: msg.replyToMessageId,
      replyToSender:    msg.replyToSender,
      replyToSenderName: msg.replyToSenderName,
      replyToBody:      msg.replyToBody,
      replyToImageUrl:  msg.replyToImageUrl,
      forwarded:        msg.forwarded,
      forwardedFrom:    msg.forwardedFrom,
      forwardedFromName: msg.forwardedFromName,
      userReceivedTime: msg.userReceivedTime,
    );
  }

  /// Remove the leading "SenderName: " prefix from a group message body.
  String _stripGroupSenderPrefixFromBody(String body, String senderName) {
    if (senderName.isEmpty) return body;
    final prefix = '$senderName:';
    if (body.startsWith(prefix)) {
      return body.substring(prefix.length).trimLeft();
    }
    return body;
  }

  /// Synthesise [ChatGroup] entries for any group referenced in the import
  /// batch that is not already present in [state.groups].
  ///
  /// Mirrors Angular's `ensureGroupsFromImportedLogs`:
  ///   • Only creates a group when its name is a real human-readable string
  ///     (not just the group ID). This prevents "ghost" groups for unknown IDs.
  ///   • Does NOT overwrite an existing group entry.
  void _ensureGroupsFromImportedLogs(List<IncomingServerMessage> messages) {
    final groupsById = Map<String, ChatGroup>.from(state.groups);
    final me = _currentUser ?? '';
    bool changed = false;

    for (final msg in messages) {
      final groupId = (msg.groupId ?? '').trim().toLowerCase();
      if (groupId.isEmpty) continue;
      if (groupsById.containsKey(groupId)) continue;

      final groupName = (msg.groupName ?? '').trim();
      // Skip if the name is absent or identical to the ID (ghost group guard).
      if (groupName.isEmpty || groupName.toLowerCase() == groupId) continue;

      groupsById[groupId] = ChatGroup(
        id: groupId,
        name: groupName,
        members: me.isNotEmpty ? [me] : const [],
        createdBy: me.isNotEmpty ? me : 'system',
        updatedAt: DateTime.now().millisecondsSinceEpoch,
        type: msg.groupType == 'community' ? GroupType.community : GroupType.group,
      );
      changed = true;
    }

    if (changed) {
      state = state.copyWith(groups: groupsById);
    }
  }

  /// Apply a list of already-built [ChatMessage]s to the store in a single
  /// state update, without incrementing unread counters.
  ///
  /// Used by the full-sync batch import to avoid O(n) Riverpod state rebuilds.
  /// 
  /// CRITICAL: Even if [messages] is empty, this method ensures state consistency
  /// by maintaining messagesByChat. This prevents the sync from leaving an
  /// incomplete/stale state when the backend returns no messages or all messages
  /// are filtered out.
  void _applyMessagesBatch(List<ChatMessage> messages) {
    // Don't return early for empty messages! We still need to maintain state
    // consistency after clearing during full sync. If we return early, the state
    // will remain with empty messagesByChat even after sync completes.

    final newMessagesByChat =
        _normalizeMessagesByChatMap(state.messagesByChat);
    final touchedChatIds = <String>{};

    for (final message in messages) {
      final chatId = _canonicalChatId(message);
      final normalizedMessage =
          message.chatId == chatId ? message : message.copyWith(chatId: chatId);
      final deletedAt = _deletedChatTimestamp(chatId);
      if (deletedAt != null && normalizedMessage.timestamp <= deletedAt) {
        continue;
      }
      final chatMessages =
          List<ChatMessage>.from(newMessagesByChat[chatId] ?? const <ChatMessage>[]);

      final existingIndex = _findEquivalentMessageIndex(chatMessages, normalizedMessage);

      if (existingIndex >= 0) {
        chatMessages[existingIndex] =
            _hydrateExistingMessage(chatMessages[existingIndex], normalizedMessage);
      } else {
        chatMessages.add(normalizedMessage);
      }

      newMessagesByChat[chatId] = chatMessages;
      touchedChatIds.add(chatId);
    }

    // Sort only the chats that changed (descending by timestamp) and trim to
    // the per-chat cap; untouched chats keep their identity.
    for (final chatId in touchedChatIds) {
      final msgs = newMessagesByChat[chatId]!;
      msgs.sort(compareMessagesBySentTimeDesc);
      if (msgs.length > maxMessagesPerChat) {
        newMessagesByChat[chatId] = msgs.sublist(0, maxMessagesPerChat);
      }
    }

    for (final message in messages) {
      _recordSyncCursor(message.timestamp);
    }

    state = state.copyWith(messagesByChat: newMessagesByChat);

    // Asynchronously persist imported messages to Drift via _db.upsertMessages(...)
    // so SQLite remains in sync with in-memory history.
    if (messages.isNotEmpty) {
      try {
        final messagesToPersist = messages.where((m) {
          final type = (m.recordType ?? '').trim().toLowerCase();
          const silentTypes = {
            'message_send',
            'message_sent',
            'message_receive',
            'message_received',
            'message_read',
            'read',
            'read-receipt',
            'read_receipt',
            'delivered',
            'delivery-receipt',
            'delivery_receipt',
            'typing',
            'typing_indicator',
            'typing-indicator',
            'delete-action',
            'edit-action',
            'group-update',
          };
          return !silentTypes.contains(type);
        }).toList();

        if (messagesToPersist.isNotEmpty) {
          _db.upsertMessages(messagesToPersist).catchError((Object err) {
            debugPrint('⚠️ [ChatStoreService] Failed to persist imported messages batch to Drift: $err');
          });
        }
      } catch (err) {
        debugPrint('⚠️ [ChatStoreService] Drift unavailable for batch persist: $err');
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Community group config loading + synthesis (mirrors Angular's
  //   loadCommunityGroupConfigs() + syncHardcodedCommunityGroups())
  // ---------------------------------------------------------------------------

  /// Fetch community group configs from the server and update
  /// [_communityGroupConfigs].  Falls back to the seed list on any error.
  ///
  /// Mirrors Angular's `loadCommunityGroupConfigs()`.
  Future<void> _loadCommunityGroupConfigs() async {
    try {
      final configs = await _api.getCommunityGroupConfigs();
      if (configs.isNotEmpty) {
        _communityGroupConfigs = List.unmodifiable(configs);
      }
    } catch (_) {
      // Keep seed defaults on error.
    }
  }

  /// Synthesise / update community group entries in [state.groups] based on
  /// [_communityGroupConfigs].
  ///
  /// Mirrors Angular's `syncHardcodedCommunityGroups`:
  ///   • Groups with no [CommunityGroupConfig.staticMembers] (or an empty list)
  ///     are open to all users — their member list is set to all contacts.
  ///   • Groups with a non-empty [CommunityGroupConfig.staticMembers] are only
  ///     shown to users in that list.
  ///   • Each group is created with `type = community`, `createdBy =
  ///     _kDovrutSystemCreator`, and `admins = allowedWriters`.
  ///
  /// Call this **after** contacts have been pulled so the open-group member
  /// list is accurate, and **before** `recoverMissedMessages` so that
  /// `_normalizeLogMessageForImport` can resolve group IDs from the sender
  /// field for community group messages.
  void _syncCommunityGroups() {
    final user = _currentUser;
    if (user == null || user.isEmpty) return;

    final configs = _communityGroupConfigs;
    if (configs.isEmpty) return;

    // All contact usernames, normalised — used as member list for open groups.
    final allContacts = state.contacts.keys
        .map((k) => k.trim().toLowerCase())
        .where((k) => k.isNotEmpty)
        .toList()
      ..sort();

    final groupsById = Map<String, ChatGroup>.from(state.groups);
    bool changed = false;

    final hardcodedIds =
        configs.map((cfg) => cfg.id.trim().toLowerCase()).toList();

    for (final cfg in configs) {
      final normalizedId = cfg.id.trim().toLowerCase();

      // Determine if this group has an explicit member allow-list.
      final isRestricted =
          cfg.staticMembers != null && cfg.staticMembers!.isNotEmpty;

      // Compute expected member list.
      final List<String> expectedMembers;
      if (isRestricted) {
        expectedMembers = cfg.staticMembers!
            .map((m) => m.trim().toLowerCase())
            .where((m) => m.isNotEmpty)
            .toList()
          ..sort();
      } else {
        // Open group — all contacts are considered members.
        expectedMembers = allContacts;
      }

      // Determine if this user should see the group.
      final shouldInclude =
          !isRestricted || expectedMembers.contains(user);

      if (!shouldInclude) {
        if (groupsById.containsKey(normalizedId)) {
          groupsById.remove(normalizedId);
          changed = true;
        }
        continue;
      }

      final admins = cfg.allowedWriters
          .map((w) => w.trim().toLowerCase())
          .where((w) => w.isNotEmpty)
          .toList();

      final existing = groupsById[normalizedId];

      // Sorted existing member list for comparison.
      final existingMembers = existing != null
          ? (existing.members
                .map((m) => m.trim().toLowerCase())
                .where((m) => m.isNotEmpty)
                .toList()
              ..sort())
          : <String>[];

      final needsUpdate = existing == null ||
          existing.name != cfg.name ||
          existing.type != GroupType.community ||
          existing.createdBy.trim().toLowerCase() != _kDovrutSystemCreator ||
          !_areStringListsEqual(existingMembers, expectedMembers);

      if (!needsUpdate) continue;

      changed = true;
      groupsById[normalizedId] = ChatGroup(
        id: normalizedId,
        name: cfg.name,
        members: expectedMembers,
        admins: admins.isEmpty ? null : admins,
        createdBy: _kDovrutSystemCreator,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
        type: GroupType.community,
      );
    }

    if (!changed) return;

    // Reorder: hardcoded community groups first, then the rest.
    final hardcodedFirst = hardcodedIds
        .map((id) => groupsById[id])
        .whereType<ChatGroup>()
        .toList();
    final remaining =
        groupsById.values.where((g) => !hardcodedIds.contains(g.id)).toList();

    state = state.copyWith(
      groups: Map.fromEntries(
        [...hardcodedFirst, ...remaining].map((g) => MapEntry(g.id, g)),
      ),
    );
    _schedulePersistence();
  }

  /// Returns true when [a] and [b] are equal element-by-element.
  static bool _areStringListsEqual(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Loads the groups that are persisted in the server DB and merges them into
  /// the local state — mirrors Angular's `loadUserChatGroupsFromDb()`.
  ///
  /// The server record wins when its `updatedAt` is ≥ the local copy's, but a
  /// real human-readable name is never replaced by a bare group-ID string
  /// (matching Angular's `isGroupNameLikeId` guard).
  Future<void> _mergeUserChatGroups() async {
    try {
      final dbGroups = await _api.getUserChatGroups();
      if (dbGroups.isEmpty) return;

      final groupsById = Map<String, ChatGroup>.from(state.groups);
      bool changed = false;

      for (final dbGroup in dbGroups) {
        final existing = groupsById[dbGroup.id];
        final dbUpdatedAt = dbGroup.updatedAt;
        final localUpdatedAt = existing?.updatedAt ?? 0;

        if (existing == null || dbUpdatedAt >= localUpdatedAt) {
          // Preserve a real cached name when the DB record only stores the
          // group ID as its name — mirrors Angular's `isGroupNameLikeId` guard.
          final dbNameLooksLikeId =
              dbGroup.name.trim().toLowerCase() == dbGroup.id.trim().toLowerCase();
          final localHasRealName = existing != null &&
              existing.name.trim().toLowerCase() != existing.id.trim().toLowerCase() &&
              existing.name.trim().isNotEmpty;

          if (localHasRealName && dbNameLooksLikeId) {
            groupsById[dbGroup.id] = ChatGroup(
              id: dbGroup.id,
              name: existing.name,
              members: dbGroup.members,
              admins: dbGroup.admins,
              createdBy: dbGroup.createdBy,
              updatedAt: dbGroup.updatedAt,
              type: dbGroup.type,
            );
          } else {
            groupsById[dbGroup.id] = dbGroup;
          }
          changed = true;
        }
      }

      if (changed) {
        state = state.copyWith(groups: groupsById);
      }
    } catch (_) {
      // Non-fatal: groups will be reconstructed from messages.
    }
  }

  /// Apply an incoming message from an FCM push payload.
  ///
  /// The [data] map mirrors the `notificationExtraData` / `compactCustomData`
  /// emitted by `backend/src/services/notification.service.ts` and
  /// `server.js` (notificationExtraData around server.js:2136). The payload
  /// may be truncated (groupMessageText is trimmed to 120 chars when the
  /// payload exceeds maxPushPayloadBytes), so this method also schedules
  /// recovery pulls to hydrate the full body shortly after.
  void applyIncomingFromPushPayload(Map<String, dynamic> data) {
    if (data.isEmpty) return;
    if (!state.isInitialized) {
      _pendingPushPayloads.add(Map<String, dynamic>.from(data));
      return;
    }
    _applyIncomingFromPushPayloadNow(data);
  }

  void _flushPendingPushPayloads() {
    if (_pendingPushPayloads.isEmpty || !state.isInitialized) return;
    final pending = List<Map<String, dynamic>>.from(_pendingPushPayloads);
    _pendingPushPayloads.clear();
    for (final data in pending) {
      _applyIncomingFromPushPayloadNow(data);
    }
  }

  void _applyIncomingFromPushPayloadNow(Map<String, dynamic> data) {
    if (data.isEmpty) return;

    String? str(dynamic v) {
      if (v == null) return null;
      final s = v.toString().trim();
      return s.isEmpty ? null : s;
    }

    int? parseInt(dynamic v) {
      if (v == null) return null;
      if (v is int) return v;
      if (v is num) return v.toInt();
      return int.tryParse(v.toString());
    }

    // Helper: FCM coerces all data values to strings on Android; arrays are
    // JSON-encoded strings like '["id1","id2"]'. Decode them back to a list.
    List<String>? strList(dynamic v) {
      if (v == null) return null;
      if (v is List) return v.map((e) => e.toString()).toList();
      final s = v.toString().trim();
      if (s.isEmpty) return null;
      try {
        final decoded = jsonDecode(s);
        if (decoded is List) {
          return decoded.map((e) => e.toString()).toList();
        }
        return [s];
      } catch (_) {
        return [s];
      }
    }

    final type = (str(data['type']) ?? '').toLowerCase();

    // ── Action / housekeeping payloads ────────────────────────────────────
    // These should never create a new ChatMessage or increment the unread
    // counter. Delegate to the same action handlers used by socket/SSE so the
    // UI reflects the action (e.g. marking messages as read, hiding deleted).

    switch (type) {
      case 'read-receipt':
      case 'read':
        {
          final ids = strList(data['messageIds']);
          if (ids == null || ids.isEmpty) return;
          final msg = IncomingServerMessage(
            type: type,
            messageIds: ids,
            readAt: parseInt(data['readAt']),
            sender: str(data['sender']),
          );
          _handleReadReceipt(msg);
          return;
        }

      case 'delivery-receipt':
      case 'delivered':
        {
          final ids = strList(data['messageIds']);
          if (ids == null || ids.isEmpty) return;
          final msg = IncomingServerMessage(
            type: type,
            messageIds: ids,
            deliveredAt: parseInt(data['deliveredAt']),
            sender: str(data['sender']),
          );
          _handleDeliveryReceipt(msg);
          return;
        }

      case 'delete-action':
      case 'delete':
        {
          // The server sends `messageId` (the deleted message's ID).
          // `_handleDelete` expects `targetMessageId`.
          final targetId = str(data['messageId']) ?? str(data['targetMessageId']);
          if (targetId == null) return;
          final msg = IncomingServerMessage(
            type: type,
            targetMessageId: targetId,
            deletedAt: parseInt(data['deletedAt']) ?? parseInt(data['timestamp']),
            sender: str(data['sender']),
          );
          _handleDelete(msg);
          return;
        }

      case 'edit-action':
      case 'edit':
        {
          final targetId = str(data['messageId']) ?? str(data['targetMessageId']);
          if (targetId == null) return;
          final msg = IncomingServerMessage(
            type: type,
            targetMessageId: targetId,
            body: str(data['body']),
            editedAt: parseInt(data['editedAt']) ?? parseInt(data['timestamp']),
            sender: str(data['sender']),
          );
          _handleEdit(msg);
          return;
        }

      case 'group-update':
        {
          final groupId = str(data['groupId']);
          if (groupId == null) return;
          final msg = IncomingServerMessage(
            type: type,
            groupId: normalizeChatId(groupId),
            groupName: str(data['groupName']),
            groupMembers: strList(data['groupMembers']),
            groupCreatedBy: str(data['groupCreatedBy']),
            groupAdmins: strList(data['groupAdmins']),
            groupUpdatedAt: parseInt(data['groupUpdatedAt']),
            groupType: str(data['groupType']),
            sender: str(data['sender']),
          );
          _handleGroupUpdate(msg);
          return;
        }

      case 'typing':
      case 'typing_indicator':
      case 'typing-indicator':
      case 'message_send':
      case 'message_sent':
      case 'message_receive':
      case 'message_received':
      case 'message_read':
        return; // Silent status and typing indicators from push are not actionable.

      case 'reaction':
        {
          // Reaction pushes must update the emoji on the target message, not
          // create a new chat bubble. Route through the same handler used by
          // socket/SSE so the UI reflects the change silently.
          final targetId = str(data['targetMessageId']) ?? str(data['messageId']);
          if (targetId == null) return;
          final msg = IncomingServerMessage(
            type: type,
            targetMessageId: targetId,
            emoji: str(data['emoji']),
            reactor: str(data['reactor']) ?? str(data['sender']),
            reactorName: str(data['reactorName']),
            sender: str(data['sender']),
          );
          _handleReaction(msg);
          return;
        }
    }

    // ── Regular chat message ───────────────────────────────────────────────
    final messageId = str(data['messageId']);
    final sender = str(data['sender']) ?? str(data['fromUser']);
    if (messageId == null || sender == null) return;

    // Self-echo: the server sends a copy to the sender's other devices with
    // skipNotification: true so the outgoing bubble is confirmed delivered.
    // Apply the message but do NOT increment the unread counter.
    final skipNotification = data['skipNotification'] == true ||
        data['skipNotification'] == 'true';

    final groupId = str(data['groupId']);
    final normalizedGroupId = groupId == null ? null : normalizeChatId(groupId);
    final isGroup = normalizedGroupId != null;

    // For self-echo push notifications (skipNotification: true), the server
    // sends sender=currentUser and toUser=the other party. Using sender as
    // chatId would create a spurious "self-chat".
    //
    // Two scenarios handled:
    //  1. Normal: _currentUser is set → isSelfEcho detects sender==me, routes
    //     by toUser.
    //  2. Race condition on cold-start: _currentUser may be null when the push
    //     fires.  We can't confirm "isSelfEcho" via phone comparison, but the
    //     skipNotification flag alone tells us this is a self-echo → use toUser.
    //
    // In both cases we must NOT fall back to data['recipient'] — on some paths
    // that field equals me's phone and would produce a self-chat chatId.
    final meNorm = _currentUser?.trim().toLowerCase() ?? '';
    final senderNorm = sender.trim().toLowerCase();
    final isSelfEcho = meNorm.isNotEmpty && isSameUser(senderNorm, meNorm);
    final payloadChatId = str(data['chatId'])?.toLowerCase();
    final toUserNorm = (str(data['toUser']) ?? '').trim().toLowerCase();
    // The server's `chatId` for a direct message is the RECIPIENT's id, which
    // on the receiving device is the current user. Never trust it blindly:
    // direct chats are always keyed by the other participant.
    String chatId;
    if (isGroup) {
      chatId = normalizedGroupId!;
    } else if (isSelfEcho || skipNotification) {
      // Self-echo: sender is me, so the partner is toUser (or a payload chatId
      // that is not me). Never fall back to recipient.
      final candidate = toUserNorm.isNotEmpty
          ? toUserNorm
          : ((payloadChatId != null && !isSameUser(payloadChatId, meNorm)) ? payloadChatId : '');
      // Discard if there is no deterministic chat partner (old self-echo DB
      // log entries where ToUser == sender).
      if (candidate.isEmpty || isSameUser(candidate, meNorm) || isSameUser(candidate, senderNorm)) return;
      chatId = candidate;
    } else if (meNorm.isNotEmpty && isSameUser(senderNorm, meNorm)) {
      final candidate = toUserNorm.isNotEmpty
          ? toUserNorm
          : ((payloadChatId != null && !isSameUser(payloadChatId, meNorm)) ? payloadChatId : '');
      if (candidate.isEmpty || isSameUser(candidate, meNorm)) {
        debugPrint('[CHAT] ⚠️ Skipping self-echo without deterministic toUser: sender=$senderNorm');
        return;
      }
      chatId = candidate;
    } else {
      // Incoming DM from someone else: the thread is the sender.
      chatId = senderNorm;
    }

    // Backend may include either the full body (messageText) or a truncated
    // groupMessageText. Prefer the longer one — _hydrateExistingMessage will
    // still keep the longer body if a fresher pull replaces it.
    final messageText = str(data['messageText']);
    final groupMessageText = str(data['groupMessageText']);
    final rawBody = (messageText != null && groupMessageText != null)
        ? (messageText.length >= groupMessageText.length ? messageText : groupMessageText)
        : (messageText ?? groupMessageText ?? str(data['body']) ?? str(data['message']) ?? '');
    final locationUrl = str(data['locationUrl']) ?? str(data['location']);
    final lat = str(data['latitude']) ?? str(data['lat']);
    final lon = str(data['longitude']) ?? str(data['lng']) ?? str(data['lon']);
    final isGenericPlaceholder = {
      'new notification',
      'new message',
      'new alert',
      'work alert',
      'worker alert',
      'alert',
      'message',
    }.contains(rawBody.trim().toLowerCase());
    final body = rawBody.isNotEmpty
        ? (isGenericPlaceholder && ((data['imageUrl'] ?? data['image']) != null || (data['fileUrl'] ?? data['file']) != null)
            ? ''
            : rawBody)
        : ((lat != null && lon != null)
            ? '📍 https://www.google.com/maps?q=$lat,$lon'
            : (locationUrl ?? ''));

    final groupTypeRaw = str(data['groupType']);
    final groupType = groupTypeRaw == 'community'
        ? GroupType.community
        : (isGroup ? GroupType.group : null);

    // When the server rewrites sender to the groupId (server.js:2138) and no
    // groupSenderName was provided, getDisplayName would return the raw group
    // ID string (e.g. "group:grp_F...") because there is no contact for it.
    // Guard against that by only calling getDisplayName when sender is an
    // actual user identifier, not the group ID itself.
    final senderIsGroupId = isGroup &&
        sender.trim().toLowerCase() == (groupId ?? '').trim().toLowerCase();
    // groupSenderName from the server may be a raw phone number (e.g. when
    // sourced from MessageActivities.Sender).  Always run it through
    // getDisplayName so the bubble shows the contact name when available;
    // getDisplayName returns the input unchanged when no match is found.
    final rawGroupSenderName = str(data['groupSenderName']) ?? '';
    final senderDisplayName = rawGroupSenderName.isNotEmpty
        ? getDisplayName(rawGroupSenderName)
        : (senderIsGroupId ? null : getDisplayName(sender));
    // Prefer the explicit sender dispatch time from the payload; fall back to
    // the legacy epoch-ms `timestamp`, then to receipt time. Without this, a
    // notification tapped late is stamped with "now" and lands at the bottom
    // of the chat instead of its true chronological position.
    final sentDateTime = ChatMessage.parseFlexibleDateTime(data['sentDateTime']);
    final timestamp = sentDateTime?.millisecondsSinceEpoch ??
        parseInt(data['timestamp']) ??
        DateTime.now().millisecondsSinceEpoch;

    final message = ChatMessage(
      id: messageId,
      messageId: messageId,
      clientMsgId: str(data['client_msg_id']) ?? str(data['clientMsgId']),
      chatId: chatId,
      pts: parseInt(data['pts']),
      sender: sender,
      senderDisplayName: senderDisplayName,
      body: body,
      imageUrl: str(data['image']) ?? str(data['imageUrl']) ?? str(data['imageURL']),
      fileUrl: str(data['fileUrl']) ?? str(data['file']) ?? str(data['attachmentUrl']) ?? str(data['url']),
      direction: (isSelfEcho || skipNotification) ? MessageDirection.outgoing : MessageDirection.incoming,
      timestamp: timestamp,
      deliveryStatus: (isSelfEcho || skipNotification) ? DeliveryStatus.sent : DeliveryStatus.delivered,
      groupId: groupId == null ? null : normalizeChatId(groupId),
      groupName: str(data['groupName']),
      groupType: groupType,
      sentDateTime: sentDateTime ??
          DateTime.fromMillisecondsSinceEpoch(timestamp, isUtc: true),
    );

    final isNew = _applyIncomingMessage(message);
    if (!isSelfEcho && message.messageId.isNotEmpty) {
      unawaited(_transport.emitWithAck('message:ack_delivery', {
        'server_msg_id': message.messageId,
        'chat_id': chatId,
        'pts': message.pts ?? 0,
        'sender': message.sender,
      }));
    }

    // Update unread count if not the currently open chat.
    // Skip for self-echo messages (sender's own devices) to avoid
    // incrementing the badge for messages the user just sent.
    // Also skip when the message was already known locally (isNew == false) to
    // prevent re-incrementing a badge the user has already cleared by reading.
    final isAppForeground =
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    if (isNew &&
        !skipNotification &&
        (chatId != state.currentChatId || !isAppForeground)) {
      final newUnread = Map<String, int>.from(state.unreadByChat);
      newUnread[chatId] = (newUnread[chatId] ?? 0) + 1;
      state = state.copyWith(unreadByChat: newUnread);
    }

    _schedulePersistence();

    // Pull full message content shortly after, in case the push body was
    // truncated to fit the FCM payload size limit.
    if (!skipNotification) schedulePushRecoveryPulls();
  }

  /// Apply an incoming message to state.
  ///
  /// Returns `true` when the message was genuinely new (inserted for the first
  /// time), or `false` when it was a hydration of an already-known entry.
  ///
  /// Callers that increment the unread badge should only do so when this
  /// method returns `true` — returning `false` means the message was already
  /// present in the local state (e.g. a server-side duplicate returned by the
  /// logs endpoint near the `since` boundary) and the user may have already
  /// read it, so re-incrementing the badge would be incorrect.
  bool _applyIncomingMessage(ChatMessage message) {
    final recordType = (message.recordType ?? '').trim().toLowerCase();
    const silentTypes = {
      'message_send',
      'message_sent',
      'message_receive',
      'message_received',
      'message_read',
      'read',
      'read-receipt',
      'read_receipt',
      'delivered',
      'delivery-receipt',
      'delivery_receipt',
      'typing',
      'typing_indicator',
      'typing-indicator',
      'delete-action',
      'edit-action',
      'group-update',
    };
    if (silentTypes.contains(recordType)) {
      return false;
    }

    final chatId = normalizeChatId(message.chatId);
    final normalizedMessage =
        message.chatId == chatId ? message : message.copyWith(chatId: chatId);
    final deletedAt = _deletedChatTimestamp(chatId);
    if (deletedAt != null && normalizedMessage.timestamp <= deletedAt) {
      return false;
    }
    final newMessagesByChat = _normalizeMessagesByChatMap(state.messagesByChat);
    final chatMessages = List<ChatMessage>.from(newMessagesByChat[chatId] ?? []);

    final existingIndex = _findEquivalentMessageIndex(chatMessages, normalizedMessage);

    final isNew = existingIndex < 0;

    final ChatMessage applied;
    if (!isNew) {
      // Hydrate existing message (keep longer body)
      final existing = chatMessages[existingIndex];
      final hydrated = _hydrateExistingMessage(existing, normalizedMessage);
      chatMessages[existingIndex] = hydrated;
      applied = hydrated;
    } else {
      // Insert new message
      chatMessages.insert(0, normalizedMessage);
      applied = normalizedMessage;
    }

    // Write the applied message straight through to the local DB so a
    // realtime delivery survives an immediate background/kill, and advance the
    // incremental-sync high-water mark.
    _writeMessageThrough(applied);
    _recordSyncCursor(applied.timestamp);

    // Acknowledge delivery back to the server (batched, best-effort) so the
    // sender's ticks upgrade to delivered ✓✓.
    if (isNew) _queueDeliveryAck(applied);

    // Sort strictly by effective sent time (sentDateTime, fallback timestamp)
    // descending so a message delivered late — e.g. via an older notification
    // tap — slots into its correct chronological position instead of the tail.
    chatMessages.sort(compareMessagesBySentTimeDesc);

    // Trim to max messages
    if (chatMessages.length > maxMessagesPerChat) {
      chatMessages.removeRange(maxMessagesPerChat, chatMessages.length);
    }

    newMessagesByChat[chatId] = chatMessages;
    state = state.copyWith(messagesByChat: newMessagesByChat);

    return isNew;
  }

  int _findEquivalentMessageIndex(List<ChatMessage> messages, ChatMessage candidate) {
    if (messages.isEmpty) return -1;

    final candidateKey = _messageDedupKey(candidate);
    final candidateMessageId = candidate.messageId.trim();
    final candidateClientMsgId = candidate.clientMsgId?.trim() ?? '';
    final candidateChatId = candidate.chatId.trim().toLowerCase();
    final candidateSender = candidate.sender.trim().toLowerCase();
    final candidateBody = _normalizedIncomingTextForDedup(
      candidate.body,
      imageUrl: candidate.imageUrl,
      fileUrl: candidate.fileUrl,
    );
    final candidateImageUrl = candidate.imageUrl?.trim() ?? '';
    final candidateFileUrl = candidate.fileUrl?.trim() ?? '';
    final candidateReplyToMessageId = candidate.replyTo?.messageId.trim() ?? '';
    final candidateForwardedFrom = candidate.forwardedFrom?.trim() ?? '';
    final candidateForwardedFromName = candidate.forwardedFromName?.trim() ?? '';
    final candidateSentTime = candidate.effectiveSentTime;
    const dedupWindowMs = 2000;

    for (var i = 0; i < messages.length; i++) {
      final existing = messages[i];
      if (_messageDedupKey(existing) == candidateKey) {
        return i;
      }

      if (candidateMessageId.isNotEmpty && existing.messageId.trim() == candidateMessageId) {
        return i;
      }

      final existingClientMsgId = existing.clientMsgId?.trim() ?? '';
      if (candidateClientMsgId.isNotEmpty &&
          existingClientMsgId.isNotEmpty &&
          existingClientMsgId == candidateClientMsgId) {
        return i;
      }

      if (existing.chatId.trim().toLowerCase() != candidateChatId) continue;
      if (existing.sender.trim().toLowerCase() != candidateSender) continue;
      final existingBody = _normalizedIncomingTextForDedup(
        existing.body,
        imageUrl: existing.imageUrl,
        fileUrl: existing.fileUrl,
      );
      final existingImageUrl = existing.imageUrl?.trim() ?? '';
      final existingFileUrl = existing.fileUrl?.trim() ?? '';
      if (existingBody != candidateBody ||
          existingImageUrl != candidateImageUrl ||
          existingFileUrl != candidateFileUrl) {
        continue;
      }
      if ((existing.replyTo?.messageId.trim() ?? '') != candidateReplyToMessageId) continue;
      if ((existing.forwardedFrom?.trim() ?? '') != candidateForwardedFrom) continue;
      if ((existing.forwardedFromName?.trim() ?? '') != candidateForwardedFromName) continue;
      if (existing.forwarded != candidate.forwarded) continue;

      final existingSentTime = existing.effectiveSentTime;
      if ((existingSentTime - candidateSentTime).abs() <= dedupWindowMs) {
        return i;
      }
    }

    return -1;
  }

  String _normalizedIncomingTextForDedup(
    String? value, {
    String? imageUrl,
    String? fileUrl,
  }) {
    final normalized = (value ?? '').replaceAll(RegExp(r'\s+'), ' ').trim().toLowerCase();
    if (normalized.isEmpty) return '';
    const genericPlaceholders = {
      'new notification',
      'new message',
      'new alert',
      'work alert',
      'worker alert',
      'alert',
      'message',
    };
    if (genericPlaceholders.contains(normalized) &&
        ((imageUrl?.trim().isNotEmpty ?? false) || (fileUrl?.trim().isNotEmpty ?? false))) {
      return '';
    }
    return normalized;
  }

  // ── Delivery acknowledgments ───────────────────────────────────────────────

  /// Only recently sent messages are acknowledged; a cold full-history sync
  /// must not spam the sender with delivery receipts for old messages.
  static const int _deliveryAckMaxAgeMs = 48 * 60 * 60 * 1000;
  static const int _deliveryAckDedupCap = 2000;

  final Map<String, Set<String>> _pendingDeliveryAcks = {};
  final Set<String> _ackedDeliveryMessageIds = <String>{};
  Timer? _deliveryAckTimer;

  /// Queue a delivery acknowledgment for a newly received direct message.
  /// Acks are deduplicated per messageId and flushed in per-chat batches.
  void _queueDeliveryAck(ChatMessage message) {
    final me = (_currentUser ?? '').trim();
    if (me.isEmpty) return;
    if (message.direction != MessageDirection.incoming) return;
    // Group delivery receipts are ambiguous (many recipients) — direct only.
    if (message.groupId != null && message.groupId!.isNotEmpty) return;
    final ageMs =
        DateTime.now().millisecondsSinceEpoch - message.effectiveSentTime;
    if (ageMs > _deliveryAckMaxAgeMs) return;
    if (!_ackedDeliveryMessageIds.add(message.messageId)) return;
    if (_ackedDeliveryMessageIds.length > _deliveryAckDedupCap) {
      _ackedDeliveryMessageIds.remove(_ackedDeliveryMessageIds.first);
    }
    _pendingDeliveryAcks
        .putIfAbsent(message.chatId, () => <String>{})
        .add(message.messageId);
    _deliveryAckTimer ??=
        Timer(const Duration(milliseconds: 500), () => _flushDeliveryAcks());
  }

  Future<void> _flushDeliveryAcks() async {
    _deliveryAckTimer = null;
    final me = (_currentUser ?? '').trim();
    if (me.isEmpty) {
      _pendingDeliveryAcks.clear();
      return;
    }
    final batches = Map<String, Set<String>>.from(_pendingDeliveryAcks);
    _pendingDeliveryAcks.clear();
    final deliveredAt = DateTime.now().millisecondsSinceEpoch;
    for (final entry in batches.entries) {
      try {
        await _api.sendDeliveryReceipt(DeliveryReceiptPayload(
          recipient: me,
          sender: entry.key,
          messageIds: entry.value.toList(),
          deliveredAt: deliveredAt,
        ));
      } catch (_) {
        // Best-effort — the server also stamps receiveDateTime at ingest, so
        // a missed ack degrades gracefully to history-derived status.
      }
    }
  }

  /// Hydrate existing message with new data (pick longer body)
  ChatMessage _hydrateExistingMessage(ChatMessage existing, ChatMessage incoming) {
    // Pick the more up-to-date body.
    // - If the existing message was already edited (editedAt != null), always
    //   keep the edited body. The poll returns the original text which is
    //   outdated — applying the longer-body heuristic here would revert an
    //   edit that made the text shorter (e.g. "Hello World" → "Hi").
    // - Otherwise fall back to the longer-body heuristic which guards against
    //   push truncation where the cached body is shorter than the full text.
    final String? body;
    if (existing.editedAt != null) {
      body = existing.body;
    } else {
      final incomingLen = incoming.body?.length ?? 0;
      final existingLen = existing.body?.length ?? 0;
      if (incomingLen > existingLen) {
        body = incoming.body;
      } else {
        body = existing.body;
      }
    }

    return existing.copyWith(
      body: body,
      senderDisplayName: incoming.senderDisplayName ?? existing.senderDisplayName,
      editedAt: incoming.editedAt ?? existing.editedAt,
      deletedAt: incoming.deletedAt ?? existing.deletedAt,
      reactions: incoming.reactions ?? existing.reactions,
      // Never downgrade the delivery status: once a message is `read` or
      // `delivered`, a stale server echo (which always carries `sent`) must
      // not revert it back.
      deliveryStatus: _maxDeliveryStatus(existing.deliveryStatus, incoming.deliveryStatus),
      // Hydrate the reply reference from the incoming message when the
      // existing optimistic bubble was created without it (e.g. the optimistic
      // message is created locally with replyTo from state, but the server
      // echo carries the canonically stored reference fields).
      replyTo: existing.replyTo ?? incoming.replyTo,
      // Lifecycle timestamps: keep the earliest known dispatch time and fill
      // in receive/read times as they become known.
      sentDateTime: existing.sentDateTime ?? incoming.sentDateTime,
      receiveDateTime: existing.receiveDateTime ?? incoming.receiveDateTime,
      readDateTime: existing.readDateTime ?? incoming.readDateTime,
    );
  }

  // ---------------------------------------------------------------------------
  // Send Messages
  // ---------------------------------------------------------------------------

  /// Deliver a [ReplyPayload] via socket.io when connected, falling back to
  /// HTTP POST otherwise.
  ///
  /// The socket.io connection is already authenticated via its handshake
  /// query (`user=<phone>`), so the server identifies the sender without
  /// inspecting session cookies or the `body.user` field.  When the socket
  /// is unavailable (not connected, or ack times out) we fall back to the
  /// regular HTTP path which uses the session cookie + `body.user`.
  Future<Map<String, dynamic>?> _sendReply(ReplyPayload payload) async {
    // Try socket first.
    final socketResult = await _transport.emitWithAck(
      'chat:reply',
      payload.toJson(),
    );
    if (socketResult != null && socketResult['status'] == 'success') {
      return socketResult;
    }
    // Socket not available, timed out, or returned an error — fall back to HTTP.
    await _api.sendDirectMessage(payload);
    return null;
  }

  /// Send a direct message
  Future<void> sendDirectMessage({
    required String recipient,
    required String body,
    String? imageUrl,
    String? fileUrl,
    String? localFilePath,
    MessageReference? replyTo,
    bool forwarded = false,
    String? forwardedFrom,
    String? forwardedFromName,
  }) async {
    final normalizedRecipient = normalizeChatId(recipient);
    final messageId = _generateMessageId();
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final sender = _currentUser ?? '';

    // Create optimistic message
    // CRITICAL: chatId MUST be the recipient's ID (the target conversation).
    // This ensures the message appears in the correct chat thread when stored
    // to the local database and displayed in the UI.
    final message = ChatMessage(
      id: messageId,
      messageId: messageId,
      clientMsgId: messageId,
      chatId: normalizedRecipient,  // ✅ Target chat ID is the recipient, not the sender
      sender: sender.isNotEmpty ? sender : 'me',
      body: body,
      imageUrl: imageUrl,
      fileUrl: fileUrl,
      localFilePath: localFilePath,
      direction: MessageDirection.outgoing,
      timestamp: timestamp,
      deliveryStatus: DeliveryStatus.pending,
      replyTo: replyTo,
      forwarded: forwarded,
      forwardedFrom: forwardedFrom,
      forwardedFromName: forwardedFromName,
      sentDateTime: DateTime.fromMillisecondsSinceEpoch(timestamp, isUtc: true),
    );

    // Add to state optimistically
    _applyIncomingMessage(message);

    try {
      // Build the payload once and reuse it for both socket and HTTP paths.
      // messageId is shared so the server echo dedupes against the optimistic
      // bubble instead of producing a second "incoming from me" copy.
      final payload = ReplyPayload(
        user: sender,
        senderName: getDisplayName(sender),
        reply: body,
        imageUrl: imageUrl,
        fileUrl: fileUrl,
        originalSender: normalizedRecipient,
        messageId: messageId,
        replyToMessageId: replyTo?.messageId,
        replyToSender: replyTo?.sender,
        replyToSenderName: replyTo?.senderDisplayName,
        replyToBody: replyTo?.body,
        replyToImageUrl: replyTo?.imageUrl,
        forwarded: forwarded,
        forwardedFrom: forwardedFrom,
        forwardedFromName: forwardedFromName,
        deviceId: _transport.deviceId,
        sentDateTime:
            DateTime.fromMillisecondsSinceEpoch(timestamp, isUtc: true).toIso8601String(),
      );
      await _db.enqueueOutbox(
        id: messageId,
        kind: 'direct',
        payload: payload.toJson(),
        messageId: messageId,
      );
      final ack = await _sendReply(payload);
      final pts = ack?['pts'];
      if (pts is num && pts > 0) {
        _updateMessagePts(messageId, pts.toInt());
      }

      // Update status to sent
      _updateMessageStatus(messageId, DeliveryStatus.sent);
      await _db.removeOutboxItem(messageId);
    } catch (e) {
      // Update status to failed
      _updateMessageStatus(messageId, DeliveryStatus.failed);
      rethrow;
    }
  }

  /// Send a group message
  Future<void> sendGroupMessage({
    required String groupId,
    required String body,
    String? imageUrl,
    String? fileUrl,
    String? localFilePath,
    MessageReference? replyTo,
  }) async {
    final normalizedGroupId = normalizeChatId(groupId);
    final group = state.groups[normalizedGroupId] ?? state.groups[groupId];
    if (group == null) throw Exception('Group not found');

    final messageId = _generateMessageId();
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final sender = _currentUser ?? '';

    // Create optimistic message
    final message = ChatMessage(
      id: messageId,
      messageId: messageId,
      clientMsgId: messageId,
      chatId: normalizedGroupId,
      sender: sender.isNotEmpty ? sender : 'me',
      body: body,
      imageUrl: imageUrl,
      fileUrl: fileUrl,
      localFilePath: localFilePath,
      direction: MessageDirection.outgoing,
      timestamp: timestamp,
      deliveryStatus: DeliveryStatus.pending,
      groupId: normalizedGroupId,
      groupName: group.name,
      groupType: group.type,
      replyTo: replyTo,
      sentDateTime: DateTime.fromMillisecondsSinceEpoch(timestamp, isUtc: true),
    );

    // Add to state optimistically
    _applyIncomingMessage(message);

    try {
      // Compute notify list excluding self so the backend doesn't echo a
      // group push back to the sender.
      final me = sender.trim().toLowerCase();
      final notify = group.members
          .where((m) => m.trim().toLowerCase() != me)
          .toList();

      final originalSender = notify.isNotEmpty
          ? notify.first
          : (group.members.isNotEmpty ? group.members.first : normalizedGroupId);

      final payload = ReplyPayload(
        user: sender,
        senderName: getDisplayName(sender),
        reply: body,
        imageUrl: imageUrl,
        fileUrl: fileUrl,
        originalSender: originalSender,
        messageId: messageId,
        groupId: normalizedGroupId,
        groupName: group.name,
        groupMembers: group.members,
        groupCreatedBy: group.createdBy,
        groupAdmins: group.admins,
        groupUpdatedAt: group.updatedAt,
        groupType: group.type,
        groupSenderName: getDisplayName(sender),
        membersToNotify: notify,
        replyToMessageId: replyTo?.messageId,
        replyToSender: replyTo?.sender,
        replyToSenderName: replyTo?.senderDisplayName,
        replyToBody: replyTo?.body,
        replyToImageUrl: replyTo?.imageUrl,
        deviceId: _transport.deviceId,
        sentDateTime:
            DateTime.fromMillisecondsSinceEpoch(timestamp, isUtc: true).toIso8601String(),
      );
      await _db.enqueueOutbox(
        id: messageId,
        kind: 'group',
        payload: payload.toJson(),
        messageId: messageId,
        recipients: notify,
      );
      final ack = await _sendReply(payload);
      final pts = ack?['pts'];
      if (pts is num && pts > 0) {
        _updateMessagePts(messageId, pts.toInt());
      }

      // Update status to sent
      _updateMessageStatus(messageId, DeliveryStatus.sent);
      await _db.removeOutboxItem(messageId);
    } catch (e) {
      // Update status to failed
      _updateMessageStatus(messageId, DeliveryStatus.failed);
      rethrow;
    }
  }

  void _updateMessageStatus(String messageId, DeliveryStatus status) {
    final newMessagesByChat = <String, List<ChatMessage>>{};

    for (final entry in state.messagesByChat.entries) {
      final chatMessages = entry.value.map((m) {
        if (m.messageId == messageId) {
          final updated = m.copyWith(deliveryStatus: status);
          _writeMessageThrough(updated);
          return updated;
        }

        return m;
      }).toList();
      newMessagesByChat[entry.key] = chatMessages;
    }

    state = state.copyWith(messagesByChat: newMessagesByChat);
  }

  void _updateMessagePts(String messageId, int pts) {
    final messagesByChat = Map<String, List<ChatMessage>>.from(state.messagesByChat);
    for (final entry in messagesByChat.entries) {
      final index = entry.value.indexWhere((message) => message.messageId == messageId);
      if (index < 0) continue;
      final messages = List<ChatMessage>.from(entry.value);
      messages[index] = messages[index].copyWith(pts: pts);
      messagesByChat[entry.key] = messages;
      state = state.copyWith(messagesByChat: messagesByChat);
      _schedulePersistence();
      return;
    }
  }

  /// Returns the higher-ranked of two [DeliveryStatus] values so that status
  /// transitions only ever advance (pending → sent → delivered → read) and
  /// never regress.
  static DeliveryStatus _maxDeliveryStatus(DeliveryStatus a, DeliveryStatus b) {
    const rank = {
      DeliveryStatus.pending: 0,
      DeliveryStatus.queued: 1,
      DeliveryStatus.sent: 2,
      DeliveryStatus.delivered: 3,
      DeliveryStatus.read: 4,
      DeliveryStatus.failed: -1,
    };
    // Keep `failed` unless the incoming status is a positive advancement.
    if (a == DeliveryStatus.failed) return b == DeliveryStatus.failed ? a : b;
    if (b == DeliveryStatus.failed) return a;
    return (rank[a] ?? 0) >= (rank[b] ?? 0) ? a : b;
  }

  String _generateMessageId() {
    return '${DateTime.now().millisecondsSinceEpoch}-${DateTime.now().microsecond}';
  }

  /// Find a message in the in-memory store by its [messageId] field.
  ChatMessage? _findMessageByMessageId(String messageId) {
    for (final msgs in state.messagesByChat.values) {
      for (final m in msgs) {
        if (m.messageId == messageId) return m;
      }
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // Reactions
  // ---------------------------------------------------------------------------

  Future<void> addReaction(String messageId, String emoji) async {
    final user = _currentUser ?? '';
    final msg = _findMessageByMessageId(messageId);
    final group = msg?.groupId != null ? state.groups[msg!.groupId] : null;
    // Apply optimistically so the sender sees the reaction immediately.
    _applyReactionToState(messageId, emoji, user, getDisplayName(user));
    await _api.addReaction(
      messageId,
      emoji,
      user,
      targetUser: group == null ? msg?.chatId : null,
      groupId: group?.id,
      groupName: group?.name,
      groupMembers: group?.members,
      groupCreatedBy: group?.createdBy,
      groupAdmins: group?.admins,
      groupUpdatedAt: group?.updatedAt,
      groupType: group?.type,
    );
  }

  Future<void> removeReaction(String messageId, String emoji) async {
    final user = _currentUser ?? '';
    final msg = _findMessageByMessageId(messageId);
    final group = msg?.groupId != null ? state.groups[msg!.groupId] : null;
    // Apply optimistically so the sender sees the removal immediately.
    _applyReactionToState(messageId, '', user, getDisplayName(user));
    await _api.removeReaction(
      messageId,
      emoji,
      user,
      targetUser: group == null ? msg?.chatId : null,
      groupId: group?.id,
      groupName: group?.name,
      groupMembers: group?.members,
      groupCreatedBy: group?.createdBy,
      groupAdmins: group?.admins,
      groupUpdatedAt: group?.updatedAt,
      groupType: group?.type,
    );
  }

  /// Updates the reactions on a single message in local state.
  /// Passing an empty [emoji] removes the reactor's existing reaction.
  /// This is called both optimistically (on the sender's device) and when
  /// the server broadcasts the reaction event to the other participant.
  void _applyReactionToState(
    String targetMessageId,
    String? emoji,
    String reactor,
    String? reactorName,
  ) {
    final newMessagesByChat = <String, List<ChatMessage>>{};
    for (final entry in state.messagesByChat.entries) {
      final chatMessages = entry.value.map((m) {
        if (m.messageId == targetMessageId) {
          final reactions = List<MessageReaction>.from(m.reactions ?? []);
          reactions.removeWhere((r) => r.reactor == reactor);
          if (emoji != null && emoji.isNotEmpty) {
            reactions.add(MessageReaction(
              emoji: emoji,
              reactor: reactor,
              reactorName: reactorName,
            ));
          }
          return m.copyWith(reactions: reactions);
        }
        return m;
      }).toList();
      newMessagesByChat[entry.key] = chatMessages;
    }
    state = state.copyWith(messagesByChat: newMessagesByChat);
    _schedulePersistence();
  }

  // ---------------------------------------------------------------------------
  // Edit/Delete
  // ---------------------------------------------------------------------------

  Future<void> editMessage(String messageId, String newBody) async {
    final user = _currentUser ?? '';
    final msg = _findMessageByMessageId(messageId);
    final group = msg?.groupId != null ? state.groups[msg!.groupId] : null;
    final editedAt = DateTime.now().millisecondsSinceEpoch;
    // Apply optimistically so the sender sees the edit immediately.
    _applyEditToState(messageId, newBody, editedAt);
    await _api.editMessage(
      messageId,
      newBody,
      user,
      recipient: group == null ? msg?.chatId : null,
      groupId: group?.id,
      groupName: group?.name,
      groupMembers: group?.members,
      groupCreatedBy: group?.createdBy,
      groupAdmins: group?.admins,
      groupUpdatedAt: group?.updatedAt,
      groupType: group?.type,
    );
  }

  Future<void> deleteMessage(String messageId) async {
    final user = _currentUser ?? '';
    final msg = _findMessageByMessageId(messageId);
    final group = msg?.groupId != null ? state.groups[msg!.groupId] : null;
    final deletedAt = DateTime.now().millisecondsSinceEpoch;
    // Apply optimistically so the sender sees the deletion immediately.
    _applyDeleteToState(messageId, deletedAt);
    await _api.deleteMessage(
      messageId,
      user,
      recipient: group == null ? msg?.chatId : null,
      groupId: group?.id,
      groupName: group?.name,
      groupMembers: group?.members,
      groupCreatedBy: group?.createdBy,
      groupAdmins: group?.admins,
      groupUpdatedAt: group?.updatedAt,
      groupType: group?.type,
    );
  }

  void _applyEditToState(String targetMessageId, String newBody, int editedAt) {
    final newMessagesByChat = <String, List<ChatMessage>>{};
    for (final entry in state.messagesByChat.entries) {
      final chatMessages = entry.value.map((m) {
        if (m.messageId == targetMessageId) {
          return m.copyWith(body: newBody, editedAt: editedAt);
        }
        return m;
      }).toList();
      newMessagesByChat[entry.key] = chatMessages;
    }
    state = state.copyWith(messagesByChat: newMessagesByChat);
  }

  void _applyDeleteToState(String targetMessageId, int deletedAt) {
    final newMessagesByChat = <String, List<ChatMessage>>{};
    for (final entry in state.messagesByChat.entries) {
      final chatMessages = entry.value.map((m) {
        if (m.messageId == targetMessageId) {
          return m.copyWith(deletedAt: deletedAt);
        }
        return m;
      }).toList();
      newMessagesByChat[entry.key] = chatMessages;
    }
    state = state.copyWith(messagesByChat: newMessagesByChat);
  }

  // ---------------------------------------------------------------------------
  // Read Receipts
  // ---------------------------------------------------------------------------

  Future<void> markAsRead(String chatId, List<String> messageIds) async {
    if (messageIds.isEmpty ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }

    final normalizedChatId = normalizeChatId(chatId);

    // Clear unread count locally
    final newUnread = <String, int>{
      for (final entry in state.unreadByChat.entries) normalizeChatId(entry.key): entry.value,
    };
    newUnread[normalizedChatId] = 0;
    state = state.copyWith(unreadByChat: newUnread);

    // Persist the cleared count immediately so it survives app restart /
    // full sync without requiring the full state snapshot.
    try {
      await _db.clearUnreadCount(normalizedChatId);
    } catch (_) {
      // Non-fatal – the in-memory count is already correct.
    }

    // Remove this chat from the FCM "pending tray" so that a stale
    // background-notification count cannot re-show the badge on the next
    // cold start.  The tray is written by firebaseMessagingBackgroundHandler
    // while the app is not running; without this call the badge would
    // re-appear after the user reads the messages and restarts the app.
    unawaited(_clearChatFromPendingTray(normalizedChatId));

    try {
      final messages = state.messagesByChat[normalizedChatId] ?? const <ChatMessage>[];
      final messageIdSet = messageIds.toSet();
      final readUpToPts = messages
          .where((message) => messageIdSet.contains(message.messageId))
          .map((message) => message.pts ?? 0)
          .fold<int>(0, (maxPts, pts) => pts > maxPts ? pts : maxPts);
      unawaited(_transport.emitWithAck('message:ack_read', {
        'message_ids': messageIds,
        'chat_id': normalizedChatId,
        'read_up_to_pts': readUpToPts,
      }));
      await _api.markMessagesAsRead(
        normalizedChatId,
        messageIds,
        _currentUser ?? '',
        deviceId: _transport.deviceId,
      );
      await markChatSeen(normalizedChatId);
    } catch (e) {
      // Silent failure
    }
  }

  /// Clears all local unread badges and the persisted background tray counts.
  ///
  /// Used by the push-permission onboarding flow so the app starts from a clean
  /// unread state right after notifications are enabled for the first time.
  Future<void> clearAllUnreadBadgesInBackground() async {
    state = state.copyWith(unreadByChat: const {});
    _schedulePersistence();

    try {
      await _db.setAllUnreadCounts(const {});
    } catch (e) {
      debugPrint('[ChatStore] Failed to clear unread counts: $e');
    }

    await _clearPendingTrayUnreadCounts();
  }

  Future<void> markChatSeen(String chatId) async {
    final user = (_currentUser ?? '').trim().toLowerCase();
    final normalizedChatId = normalizeChatId(chatId);
    if (user.isEmpty || normalizedChatId.isEmpty) return;
    try {
      await _api.markMessagesSeen(user, normalizedChatId, deviceId: _transport.deviceId);
    } catch (_) {
      // Best-effort.
    }
  }

  // ---------------------------------------------------------------------------
  // Chat Navigation
  // ---------------------------------------------------------------------------

  void setCurrentChat(String? chatId) {
    final normalizedChatId = chatId == null ? null : normalizeChatId(chatId);
    state = state.copyWith(
      currentChatId: normalizedChatId,
      clearCurrentChat: normalizedChatId == null,
    );

    // Clear the local unread badge immediately when opening a chat.
    // This must happen here — unconditionally — rather than relying solely on
    // markAsRead(), which has an early-return guard for empty message IDs.
    // On the first visit the messages may not be loaded into memory yet
    // (messagesByChat[chatId] == null), so getMessages() returns [] and
    // markAsRead() exits before resetting the count.  By zeroing the badge
    // here we ensure it resets on the very first open.
    final isAppForeground =
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    if (isAppForeground &&
        normalizedChatId != null &&
        (state.unreadByChat[normalizedChatId] ?? state.unreadByChat[chatId] ?? 0) > 0) {
      final newUnread = <String, int>{
        for (final entry in state.unreadByChat.entries) normalizeChatId(entry.key): entry.value,
      };
      newUnread[normalizedChatId] = 0;
      state = state.copyWith(unreadByChat: newUnread);

      // Also persist to DB and send the server read-receipt for any messages
      // already in memory.  If messages aren't loaded yet the API call is
      // skipped (markAsRead returns early) but the local count is already 0.
      final messages = getMessages(normalizedChatId);
      final messageIds = messages.map((m) => m.messageId).toList();
      if (messageIds.isNotEmpty) {
        markAsRead(normalizedChatId, messageIds);
      } else {
        // Persist the cleared count to DB even without message IDs.
        _db.clearUnreadCount(normalizedChatId).catchError((_) {});
        // Also clear the FCM pending tray so the badge is not re-shown on
        // the next cold start when messages haven't been loaded yet.
        unawaited(_clearChatFromPendingTray(normalizedChatId));
        // Persist SeenTime on the server even when we couldn't build a
        // message-id read receipt (e.g. chat opened before messages loaded),
        // so other connected devices can sync badge clearing.
        unawaited(markChatSeen(normalizedChatId));
      }
    }

  }

  /// Remove a chat locally from the dashboard list and persisted store.
  ///
  /// This is a local-delete action (client-side only): it removes the chat's
  /// messages and unread counter from the current device state.
  /// Returns true when the chat existed and was removed; false otherwise.
  Future<bool> deleteChat(String chatId) async {
    final normalized = normalizeChatId(chatId);
    if (normalized.isEmpty) return false;

    final newMessagesByChat = _normalizeMessagesByChatMap(state.messagesByChat);
    final existingMessages = newMessagesByChat[normalized] ?? const <ChatMessage>[];
    final hadChat = newMessagesByChat.remove(normalized) != null;
    if (!hadChat) return false;

    final newUnread = <String, int>{
      for (final entry in state.unreadByChat.entries) normalizeChatId(entry.key): entry.value,
    };
    newUnread.remove(normalized);

    final newGroups = <String, ChatGroup>{
      for (final entry in state.groups.entries) normalizeChatId(entry.key): entry.value,
    };
    newGroups.remove(normalized);

    final newDeletedChats = Map<String, int>.from(state.deletedChats);
    int deletedAt = 0;
    for (final message in existingMessages) {
      if (message.timestamp > deletedAt) {
        deletedAt = message.timestamp;
      }
    }
    if (deletedAt == 0) deletedAt = DateTime.now().millisecondsSinceEpoch;
    newDeletedChats[normalized] = deletedAt;

    state = state.copyWith(
      messagesByChat: newMessagesByChat,
      unreadByChat: newUnread,
      groups: newGroups,
      deletedChats: newDeletedChats,
      // Clear the current selection when deleting the chat that is open now.
      clearCurrentChat: state.currentChatId == normalized,
    );

    await _clearChatFromPendingTray(normalized);
    final user = _currentUser;
    if (user != null && user.trim().isNotEmpty) {
      await _writeDeletedChats(user, newDeletedChats);
    }
    _schedulePersistence();
    return true;
  }

  // ---------------------------------------------------------------------------
  // Real-time Message Handling
  // ---------------------------------------------------------------------------

  void _handleServerMessage(IncomingServerMessage message) {
    // Backend emits regular chat messages over socket.io / SSE without an
    // explicit `type` field (see server `addToQueue` → notifyRealtimeClients).
    // Action payloads use the suffixed names `delete-action`, `edit-action`,
    // `read-receipt`. The Angular client matches the same convention by
    // treating any non-action type as a regular text message
    // (frontend chat-store.service.ts → `isIncomingActionType`).
    // Mirror that behavior here so messages from the Angular frontend are
    // actually applied to the Flutter chat store instead of being silently
    // dropped by an over-strict switch.
    final type = (message.type ?? '').trim().toLowerCase();

    switch (type) {
      case 'typing':
      case 'typing_indicator':
      case 'typing-indicator':
        _handleTypingIndicator(message);
        break;
      case 'read':
      case 'read-receipt':
      case 'read_receipt':
      case 'message_read':
        _handleReadReceipt(message);
        break;
      case 'delivered':
      case 'delivery-receipt':
      case 'delivery_receipt':
      case 'message_received':
      case 'message_receive':
        _handleDeliveryReceipt(message);
        break;
      case 'message_send':
      case 'message_sent':
        // Outgoing status ack - silent, do not render as chat bubble
        break;
      case 'reaction':
        _handleReaction(message);
        break;
      case 'edit':
      case 'edit-action':
        _handleEdit(message);
        break;
      case 'delete':
      case 'delete-action':
        _handleDelete(message);
        break;
      case 'group-update':
        _handleGroupUpdate(message);
        break;
      case '':
      case 'message':
      default:
        // Treat anything else (including the common no-type payload from the
        // backend) as a regular incoming text message so 1:1 and group
        // messages from the Angular frontend reach the Flutter user.
        _handleIncomingTextMessage(message);
        break;
    }
  }

  /// Whether a newly applied message may raise a badge.
  ///
  /// Before the server's counts have been adopted, the local state is still
  /// being rebuilt from the server's history: every message looks new, so
  /// counting them would mark every chat unread. Badges therefore stay under
  /// the server's control until that baseline lands.
  ///
  /// [_initialSyncCompleted] is the release valve: a sync that returns no chat
  /// list (empty account, partial failure) must not leave the session unable
  /// to ever raise a badge for genuinely new traffic.
  bool get _canIncrementUnread =>
      !kIsWeb || _serverUnreadApplied || _initialSyncCompleted;

  void _handleIncomingTextMessage(IncomingServerMessage msg) {
    final chatMessage = _buildChatMessageFromServer(msg);
    if (chatMessage != null) {
      final isNew = _applyIncomingMessage(chatMessage);

      // Only increment the unread badge when:
      //  • the message is for a chat the user is NOT currently viewing, or
      //    the app is backgrounded, AND
      //  • the message is incoming (not our own echo), AND
      //  • the message is genuinely new — not an already-known entry returned
      //    by the logs endpoint near the `since` boundary (the server
      //    intentionally returns 1-2 such duplicates to avoid missing rows;
      //    _applyIncomingMessage returns false for those so we never re-count
      //    a message the user has already read).
      final isAppForeground =
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
      final activeChatId = normalizeChatId(state.currentChatId ?? '');
      if (isNew &&
          _canIncrementUnread &&
          (chatMessage.chatId != activeChatId || !isAppForeground) &&
          chatMessage.direction == MessageDirection.incoming) {
        final newUnread = Map<String, int>.from(state.unreadByChat);
        newUnread[chatMessage.chatId] = (newUnread[chatMessage.chatId] ?? 0) + 1;
        state = state.copyWith(unreadByChat: newUnread);
      }

      _schedulePersistence();
    }
  }

  ChatMessage? _buildChatMessageFromServer(IncomingServerMessage msg) {
    if (msg.messageId == null || msg.sender == null) return null;

    final normalizedGroupId = msg.groupId == null ? null : normalizeChatId(msg.groupId!);
    final isGroup = normalizedGroupId != null;
    final me = _currentUser;
    final senderNorm = msg.sender!.trim().toLowerCase();
    final isFromMe = me != null && senderNorm == me.trim().toLowerCase();

    // Use the bulletproof helper to resolve chatId, preventing self-chats
    // Try multiple field names for recipientId: toUser, to, recipient
    var recipientId = isGroup ? null : (msg.toUser ?? msg.recipient ?? '');
    
    // For direct messages where recipientId is missing, attempt to infer it
    // from the sender field when we receive messages from the logs endpoint.
    // The logs endpoint sometimes omits the toUser field for certain message
    // types (particularly action messages like reactions, edits, deletes).
    // In such cases, we still have the sender and can infer that we're the
    // recipient.
    if (!isGroup && (recipientId?.isEmpty ?? true) && msg.sender != null) {
      // If the message is from someone else and we don't have recipientId,
      // the recipientId should be us (the current user)
      if (!isFromMe && me != null && me.isNotEmpty) {
        recipientId = me;
      }
    }
    
    final chatId = resolveChatRoomId(
      groupId: normalizedGroupId,
      senderId: msg.sender,
      recipientId: recipientId,
      currentUserId: me ?? '',
    );

    // Skip if resolution returned null (would create a self-chat)
    if (chatId == null) {
      debugPrint(
        '[CHAT] ⚠️ Skipping message that would create self-chat: '
        'sender=${msg.sender}, toUser=${msg.toUser}, recipient=${msg.recipient}, groupId=${msg.groupId}, me=$me'
      );
      return null;
    }

    // If the echo is for a message *we* just sent, tag it as outgoing so
    // the chat bubble doesn't render as "incoming from me" (the duplicate
    // bug). The optimistic bubble was inserted with the same messageId, so
    // _applyIncomingMessage will hydrate it in place rather than appending
    // a second row.
    //
    // For 1:1 messages msg.sender == currentUser, so the direct match works.
    // For group messages the backend rewrites pollingMessage.sender to the
    // groupId (server.js:2138), so a sender-based check fails. Fall back to
    // matching against an existing optimistic outgoing message in the same
    // chat by body+timestamp window.
     final body = msg.body ?? '';
     final ts = msg.sentDateTime ?? msg.timestamp ?? DateTime.now().millisecondsSinceEpoch;
     // Scan only recent outgoing messages (chatMessages are sorted newest-first
     // by _applyIncomingMessage), bailing out as soon as we step outside the
     // 30s dedup window so the lookup stays O(k) instead of O(n) on long chats.
     final existing = state.messagesByChat[chatId] ?? const <ChatMessage>[];
     bool hasOptimisticEcho = false;
     final trimmedBody = body.trim();
     for (final m in existing) {
       if ((m.timestamp - ts).abs() >= 30000) break;
       if (m.direction != MessageDirection.outgoing) continue;
       if (m.messageId == msg.messageId || (m.body?.trim() ?? '') == trimmedBody) {
         hasOptimisticEcho = true;
         break;
       }
     }

    // Fallback for group messages fetched from the notification logs: the DB's
    // `From` column stores the group ID instead of the actual sender's phone
    // number (the server writes `senderForPush = isGroup ? groupId : user`).
    // When sender == groupId we can't use a direct phone comparison, so we
    // look at `groupSenderName` (extracted from the "SenderName: body" prefix
    // by the logs endpoint) and match it against _currentUser's phone or their
    // display name.
    bool isFromMeFallback = false;
    if (!isFromMe && isGroup) {
      if (senderNorm == normalizedGroupId) {
        final gsn = (msg.groupSenderName ?? '').trim().toLowerCase();
        final meNorm = (me ?? '').trim().toLowerCase();
        if (meNorm.isNotEmpty && gsn.isNotEmpty) {
          final myDisplayName = getDisplayName(meNorm).trim().toLowerCase();
          isFromMeFallback = gsn == meNorm || gsn == myDisplayName;
        }
      }
    }

    final isOutgoing = isFromMe || isFromMeFallback || hasOptimisticEcho;
    final direction =
        isOutgoing ? MessageDirection.outgoing : MessageDirection.incoming;

    return ChatMessage(
      id: msg.messageId!,
      messageId: msg.messageId!,
      chatId: chatId,
      sender: msg.sender!,
      // When the server stores the group ID as sender (server.js:2138) and
      // groupSenderName is absent, avoid showing the raw group ID string.
      // groupSenderName may be a raw phone (sourced from MessageActivities),
      // so always resolve it through getDisplayName for a proper contact name.
      senderDisplayName: (msg.groupSenderName != null && msg.groupSenderName!.isNotEmpty)
          ? getDisplayName(msg.groupSenderName!)
          : (isGroup &&
                  msg.sender!.trim().toLowerCase() ==
                      (normalizedGroupId ?? '').trim().toLowerCase()
              ? null
              : getDisplayName(msg.sender!)),
      body: body,
      imageUrl: msg.imageUrl,
      fileUrl: msg.fileUrl,
      direction: direction,
      timestamp: ts,
      deliveryStatus: isOutgoing
          // Derive the tick state from the lifecycle timestamps so ticks are
          // correct after a history load instead of being stuck at `sent`.
          ? (msg.readDateTime != null
              ? DeliveryStatus.read
              : (msg.receiveDateTime != null
                  ? DeliveryStatus.delivered
                  : DeliveryStatus.sent))
          : DeliveryStatus.delivered,
      groupId: normalizedGroupId,
      groupName: msg.groupName,
      groupType: msg.groupType == 'community' ? GroupType.community : GroupType.group,
      replyTo: msg.replyToMessageId != null
          ? MessageReference(
              messageId: msg.replyToMessageId!,
              sender: msg.replyToSender ?? '',
              senderDisplayName: msg.replyToSenderName,
              body: msg.replyToBody,
              imageUrl: msg.replyToImageUrl,
            )
          : null,
      forwarded: msg.forwarded ?? false,
      forwardedFrom: msg.forwardedFrom,
      forwardedFromName: msg.forwardedFromName,
      sentDateTime: msg.sentDateTime != null
          ? DateTime.fromMillisecondsSinceEpoch(msg.sentDateTime!, isUtc: true)
          : DateTime.fromMillisecondsSinceEpoch(ts, isUtc: true),
      receiveDateTime: msg.receiveDateTime != null
          ? DateTime.fromMillisecondsSinceEpoch(msg.receiveDateTime!, isUtc: true)
          : null,
      readDateTime: msg.readDateTime != null
          ? DateTime.fromMillisecondsSinceEpoch(msg.readDateTime!, isUtc: true)
          : null,
    );
  }

  void _handleTypingIndicator(IncomingServerMessage msg) {
    final sender = msg.sender?.trim();
    if (sender == null || sender.isEmpty) return;

    // Ignore own typing echoes.
    final me = _currentUser?.trim().toLowerCase();
    if (sender.trim().toLowerCase() == me) return;

    // Determine which chat the typing is for.
    // Mirrors Angular: groupId takes precedence over chatId, then falls back
    // to sender (for direct messages the server sets toUser/targetUser but
    // sender is the easiest canonical key to use on the recipient side).
    final chatId = normalizeChatId(msg.groupId ?? msg.chatId ?? sender);

    final isTyping = msg.isTyping ?? true;

    final newTyping = Map<String, Set<String>>.from(
      state.typingByChatId.map((k, v) => MapEntry(k, Set<String>.from(v))),
    );

    if (isTyping) {
      newTyping[chatId] = {...(newTyping[chatId] ?? {}), sender};

      // Start/reset the auto-clear timer for this sender in this chat.
      _typingClearTimers[chatId] ??= {};
      _typingClearTimers[chatId]![sender]?.cancel();
      _typingClearTimers[chatId]![sender] = Timer(_typingClearDelay, () {
        _clearTypingForSender(chatId, sender);
      });
    } else {
      newTyping[chatId]?.remove(sender);
      if (newTyping[chatId]?.isEmpty ?? false) newTyping.remove(chatId);
      _typingClearTimers[chatId]?[sender]?.cancel();
      _typingClearTimers[chatId]?.remove(sender);
    }

    state = state.copyWith(typingByChatId: newTyping);
  }

  void _clearTypingForSender(String chatId, String sender) {
    final newTyping = Map<String, Set<String>>.from(
      state.typingByChatId.map((k, v) => MapEntry(k, Set<String>.from(v))),
    );
    newTyping[chatId]?.remove(sender);
    if (newTyping[chatId]?.isEmpty ?? false) newTyping.remove(chatId);
    state = state.copyWith(typingByChatId: newTyping);
    _typingClearTimers[chatId]?.remove(sender);
  }

  /// Notify the server (and thereby the other user) that the current user is
  /// typing (or has stopped typing) in [chatId].
  ///
  /// [isGroup] controls whether group metadata is included in the payload.
  Future<void> sendTypingIndicator({
    required String chatId,
    required bool isTyping,
    bool isGroup = false,
  }) async {
    final user = _currentUser;
    if (user == null || user.isEmpty) return;

    final normalizedChatId = normalizeChatId(chatId);
    final group = isGroup ? state.groups[normalizedChatId] ?? state.groups[chatId] : null;

    final payload = TypingPayload(
      user: user,
      isTyping: isTyping,
      targetUser: isGroup ? null : normalizedChatId,
      chatId: normalizedChatId,
      groupId: isGroup ? normalizedChatId : null,
      groupName: group?.name,
      groupMembers: group?.members,
    );

    try {
      await _api.sendTypingState(payload);
    } catch (_) {
      // Typing indicators are best-effort; failures are silently ignored.
    }
  }

  void _handleReadReceipt(IncomingServerMessage msg) {
    // Self-read-clear: server tells our OTHER devices that WE just read a chat.
    // The payload includes chatId to distinguish it from a regular read-receipt
    // (where the other party read OUR messages).
    if (msg.chatId != null && msg.chatId!.isNotEmpty) {
      final chatId = normalizeChatId(msg.chatId!);
      final newUnread = <String, int>{
        for (final entry in state.unreadByChat.entries) normalizeChatId(entry.key): entry.value,
      };
      if ((newUnread[chatId] ?? 0) > 0) {
        newUnread[chatId] = 0;
        state = state.copyWith(unreadByChat: newUnread);
        _schedulePersistence();
      }
      // The two persisted unread sources are cleared unconditionally, not only
      // when the in-memory badge is non-zero.  A device that was backgrounded
      // when the messages arrived holds the count *only* in the FCM pending
      // tray (the background isolate never touches `state`), and a device that
      // was offline may hold a stale row in the local database.  Skipping
      // these writes because the in-memory count happens to be 0 is what let
      // the badge survive the read and re-appear on the next cold start.
      _db.clearUnreadCount(chatId).catchError((_) {});
      unawaited(_clearChatFromPendingTray(chatId));
      return;
    }

    if (msg.messageIds == null || msg.messageIds!.isEmpty) return;

    final readAtDateTime = DateTime.fromMillisecondsSinceEpoch(
      msg.readAt ?? DateTime.now().millisecondsSinceEpoch,
      isUtc: true,
    );
    final newMessagesByChat = <String, List<ChatMessage>>{};

    for (final entry in state.messagesByChat.entries) {
      final chatMessages = entry.value.map((m) {
        if (msg.messageIds!.contains(m.messageId)) {
          return m.copyWith(
            deliveryStatus: DeliveryStatus.read,
            readDateTime: m.readDateTime ?? readAtDateTime,
          );
        }
        return m;
      }).toList();
      newMessagesByChat[entry.key] = chatMessages;
    }

    state = state.copyWith(messagesByChat: newMessagesByChat);
    // Persist the upgraded receipt state so the blue ticks survive an app
    // restart instead of reverting to the last stored status.
    _schedulePersistence();
  }

  /// Handles a `delivery-receipt` event: the recipient's device confirmed it
  /// received our outgoing messages, so upgrade their ticks to delivered ✓✓
  /// (never downgrading a message that is already read).
  void _handleDeliveryReceipt(IncomingServerMessage msg) {
    if (msg.messageIds == null || msg.messageIds!.isEmpty) return;

    final deliveredAtDateTime = DateTime.fromMillisecondsSinceEpoch(
      msg.deliveredAt ?? DateTime.now().millisecondsSinceEpoch,
      isUtc: true,
    );
    final newMessagesByChat = <String, List<ChatMessage>>{};

    for (final entry in state.messagesByChat.entries) {
      final chatMessages = entry.value.map((m) {
        if (msg.messageIds!.contains(m.messageId)) {
          return m.copyWith(
            deliveryStatus:
                _maxDeliveryStatus(m.deliveryStatus, DeliveryStatus.delivered),
            receiveDateTime: m.receiveDateTime ?? deliveredAtDateTime,
          );
        }
        return m;
      }).toList();
      newMessagesByChat[entry.key] = chatMessages;
    }

    state = state.copyWith(messagesByChat: newMessagesByChat);
    _schedulePersistence();
  }

  void _handleReaction(IncomingServerMessage msg) {
    final targetMessageId = msg.targetMessageId ?? msg.messageId;
    if (targetMessageId == null) return;
    _applyReactionToState(
      targetMessageId,
      msg.emoji,
      msg.reactor ?? '',
      msg.reactorName,
    );
  }

  void _handleEdit(IncomingServerMessage msg) {
    // Server sends `messageId` for the target on both socket/SSE and push.
    // Fall back to msg.messageId when targetMessageId is absent.
    final targetId = msg.targetMessageId ?? msg.messageId;
    if (targetId == null) return;

    final newBody = msg.body;
    final editedAt = msg.editedAt;

    if (newBody == null || editedAt == null) return;

    _applyEditToState(targetId, newBody, editedAt);
  }

  void _handleDelete(IncomingServerMessage msg) {
    // Server sends `messageId` for the target on both socket/SSE and push.
    // Fall back to msg.messageId when targetMessageId is absent.
    final targetId = msg.targetMessageId ?? msg.messageId;
    if (targetId == null) return;

    final deletedAt = msg.deletedAt ?? DateTime.now().millisecondsSinceEpoch;

    _applyDeleteToState(targetId, deletedAt);
  }

  void _handleGroupUpdate(IncomingServerMessage msg) {
    if (msg.groupId == null) return;

    final group = ChatGroup.fromJson({
      'id': msg.groupId,
      'name': msg.groupName,
      'members': msg.groupMembers,
      'admins': msg.groupAdmins,
      'createdBy': msg.groupCreatedBy,
      'updatedAt': msg.groupUpdatedAt,
      'type': msg.groupType,
    });

    final newGroups = Map<String, ChatGroup>.from(state.groups);
    newGroups[group.id] = group;
    state = state.copyWith(groups: newGroups);

    _db.upsertGroup(group);
  }

  void _handleConnectionChange(bool connected) {
    if (connected) {
      // Do not trigger a gap-analysis pull while a full sync is in progress —
      // the sync itself performs a comprehensive server pull. Calling
      // recoverMissedMessages here would race with the sync's cleared state
      // and could mark historical messages as unread.
      if (state.isSyncing) return;
      unawaited(_syncOnReconnect());
    }
  }

  Future<void> _syncOnReconnect() async {
    final user = _currentUser;
    if (user == null || user.isEmpty) return;

    try {
      final cursor = await _resolveSyncCursor();
      final syncResult = await _api.syncChatsAndMessages(
        user: user,
        lastSyncTimestamp: cursor,
      );

      final newMessages = syncResult.messages;
      final updatedChats = syncResult.chats;

      if (updatedChats.isNotEmpty || newMessages.isNotEmpty) {
        try {
          await _db.syncOneToOne(
            chats: updatedChats,
            messages: newMessages,
            currentUserId: user,
          );
        } catch (dbError) {
          debugPrint('[RECONNECT-SYNC] DB syncOneToOne failed: $dbError');
        }

        final normalized = await _parseIncomingOffThread(newMessages);

        // One batched state emission for the whole delta.
        if (normalized.length > 1) {
          _applyDeltaBatch(normalized);
        } else {
          for (final message in normalized) {
            _handleServerMessage(_normalizeLogMessageForImport(message));
          }
        }

        if (syncResult.nextSyncTimestamp > _syncCursorMs) {
          _syncCursorMs = syncResult.nextSyncTimestamp;
          await _writeSyncCursor(user);
        }

        _schedulePersistence();
      }
    } catch (e) {
      debugPrint('[RECONNECT-SYNC] Reconnection sync failed: $e');
    }
  }

  void _handlePollTick() {
    // Polling is a lossless safety net even while Socket/SSE reports connected:
    // a connected transport can still stall or lose an event during reconnect.
    // Client-side message IDs make overlapping delivery idempotent.
    // With the cache-first flow state.isInitialized flips to true as soon as
    // the cached snapshot renders, but polling before the recovery pull
    // finishes results in pullMessages() reading latestTimestamp=0 from an
    // empty DB, fetching ALL historical messages through the incremental path,
    // and marking every incoming message as unread. The batch-import path in
    // recoverMissedMessages resets unreadByChat to {} at the end of the sync,
    // but intermediate poll ticks during the several-second sync window can
    // still cause all chats to briefly (or permanently) show unread badges
    // after an app update or reinstall.
    if (!_initialSyncCompleted) return;
    // Do not poll during a full sync; it performs its own comprehensive pull.
    if (state.isSyncing) return;
    pullMessages();
  }

  // ---------------------------------------------------------------------------
  // Background Notification Tray
  // ---------------------------------------------------------------------------

  /// Read the SharedPreferences "pending chat updates" tray that was written
  /// by [firebaseMessagingBackgroundHandler] while the app was not in the
  /// foreground, then clear it so the same counts are never applied twice.
  ///
  /// Returns a map of chatId → accumulated unread count.  Returns an empty
  /// map on web (where the FCM background handler is not used) and on any
  /// error (failures are non-fatal; the recovery pull already handles the
  /// common case).
  Future<Map<String, int>> _restoreUnreadCounts() async {
    final restored = <String, int>{};
    // On web the server's chat list is authoritative and arrives moments later
    // in the startup sync. Seeding from the local snapshot here only produces
    // stale badges on first paint — including for chats the user already read
    // on another device — so the list starts fully read instead.
    if (kIsWeb) return restored;
    try {
      final stored = await _db.getAllUnreadCounts();
      stored.forEach((chatId, count) {
        if (count > 0) restored[normalizeChatId(chatId)] = count;
      });
    } catch (e) {
      debugPrint('[ChatStore] Failed to restore unread counts: $e');
    }
    final tray = await _readAndClearPendingTray();
    tray.forEach((chatId, count) {
      final id = normalizeChatId(chatId);
      final current = restored[id] ?? 0;
      if (count > current) restored[id] = count;
    });
    return restored;
  }

  Future<Map<String, int>> _readAndClearPendingTray() async {
    if (kIsWeb) return {};
    try {
      final prefs = await SharedPreferences.getInstance();
      final json = prefs.getString(kPendingChatUpdatesKey);
      if (json == null || json.isEmpty) return {};
      // Clear immediately so a crash/re-entry can't double-apply.
      await prefs.remove(kPendingChatUpdatesKey);
      final raw = jsonDecode(json) as Map<String, dynamic>;
      final result = <String, int>{};
      for (final entry in raw.entries) {
        final val = entry.value;
        int count = 0;
        if (val is int) {
          count = val;
        } else if (val is Map) {
          count = (val['unreadCount'] as int?) ?? 0;
        }
        if (count > 0) result[entry.key] = count;
      }
      return result;
    } catch (e) {
      debugPrint('[ChatStore] Failed to read pending tray: $e');
      return {};
    }
  }

  /// Peek at the "pending chat updates" tray and return the oldest
  /// `pendingSince` timestamp across all pending chats, or `null` when the
  /// tray is empty.
  ///
  /// Messages that were delivered as FCM pushes while the app was backgrounded
  /// are not in the local database, so the resume-time delta pull must start
  /// no later than the oldest pending push.  The tray is *not* cleared here —
  /// [_readAndClearPendingTray] still owns that, so unread badges are applied
  /// exactly once.
  Future<int?> _readPendingTrayFloor() async {
    if (kIsWeb) return null;
    try {
      final prefs = await SharedPreferences.getInstance();
      final json = prefs.getString(kPendingChatUpdatesKey);
      if (json == null || json.isEmpty) return null;
      final decoded = jsonDecode(json);
      if (decoded is! Map) return null;

      int? floor;
      for (final value in decoded.values) {
        if (value is! Map) continue;
        final raw = value['pendingSince'];
        final ts = raw is int ? raw : int.tryParse(raw?.toString() ?? '');
        if (ts == null || ts <= 0) continue;
        if (floor == null || ts < floor) floor = ts;
      }
      return floor;
    } catch (e) {
      debugPrint('[ChatStore] Failed to read pending tray floor: $e');
      return null;
    }
  }

  /// Removes [chatId] from the FCM "pending chat updates" tray in
  /// SharedPreferences.
  ///
  /// Called by [markAsRead] and [setCurrentChat] so that when the user reads
  /// a chat, any background-notification count stored for that chat is cleared
  /// immediately.  Without this call the count would persist to the next cold
  /// start and incorrectly re-set the badge for already-read messages.
  Future<void> _clearChatFromPendingTray(String chatId) async {
    if (kIsWeb) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final json = prefs.getString(kPendingChatUpdatesKey);
      if (json == null || json.isEmpty) return;
      final decoded = jsonDecode(json);
      if (decoded is! Map<String, dynamic>) return;
      if (!decoded.containsKey(chatId)) return;
      decoded.remove(chatId);
      if (decoded.isEmpty) {
        await prefs.remove(kPendingChatUpdatesKey);
      } else {
        await prefs.setString(kPendingChatUpdatesKey, jsonEncode(decoded));
      }
    } catch (e) {
      debugPrint('[ChatStore] Failed to clear pending tray for $chatId: $e');
    }
  }

  // ---------------------------------------------------------------------------
  // Persistence
  // ---------------------------------------------------------------------------

  void _schedulePersistence() {
    // Messages are written to Drift at their point of mutation. Persist only
    // the small metadata snapshot needed by the chat shell.
    unawaited(_persistState());
  }

  Future<void> _persistState() async {
    try {
      final user = _currentUser;
      if (user == null || user.trim().isEmpty) {
        return;
      }
      
      final messageCount = state.messagesByChat.values.fold(0, (sum, msgs) => sum + msgs.length);
      
      final snapshot = PersistedChatState(
        contacts: state.contacts.values.toList(),
        groups: state.groups.values.toList(),
        unreadByChat: state.unreadByChat,
        messages: const [],
      );

      try {
        await _db.persistState(snapshot);
      } catch (e) {
        // Drift DB unavailable (e.g. web without sqlite3.wasm).
        // Fall back to shared_preferences-based localStorage snapshot.
        if (kIsWeb) {
          await WebChatStorage.persistState(user, snapshot);
        }
      }
      await _writeDeletedChats(user, state.deletedChats);
      await _writeSyncCursor(user);
    } catch (e) {
      // Persistence failure is non-fatal – data remains available in memory
      // for the current session and will be retried on the next trigger.
    }
  }

  // ---------------------------------------------------------------------------
  // Incremental-sync cursor
  // ---------------------------------------------------------------------------

  String _syncCursorKeyForUser(String user) =>
      '$kSyncCursorKeyPrefix:${user.trim().toLowerCase()}';

  Future<int> _readSyncCursor(String user) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final stored = prefs.getInt(_syncCursorKeyForUser(user)) ?? 0;
      return stored > 0 ? stored : 0;
    } catch (_) {
      return 0;
    }
  }

  Future<void> _writeSyncCursor(String user) async {
    if (_syncCursorMs <= 0) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_syncCursorKeyForUser(user), _syncCursorMs);
    } catch (_) {
      // Best-effort; the in-memory cursor still guards the current session.
    }
  }

  Future<void> _clearSyncCursor(String user) async {
    _syncCursorMs = 0;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_syncCursorKeyForUser(user));
    } catch (_) {
      // Best-effort.
    }
  }

  // ---------------------------------------------------------------------------
  // First-load and hard-reload detection
  // ---------------------------------------------------------------------------

  /// Detects if this is the first load on the device (all platforms).
  /// A first load is when the sync cursor is 0 (never been synced before).
  Future<bool> _isFirstLoad(String user) async {
    try {
      final syncCursor = await _readSyncCursor(user);
      final isFirst = syncCursor == 0;
      if (isFirst) {
      }
      return isFirst;
    } catch (_) {
      return false;
    }
  }

  /// Detects web hard reload by checking if page visibility state changed.
  /// On hard reload, the session storage is cleared, which we can detect.
  /// This is specific to Flutter Web and uses dart:html.
  Future<bool> _isWebHardReload() async {
    if (!kIsWeb) return false;
    
    try {
      final prefs = await SharedPreferences.getInstance();
      const hardReloadKey = 'web_session_id';
      final newSessionId = DateTime.now().millisecondsSinceEpoch.toString();
      final lastSessionId = prefs.getString(hardReloadKey);
      
      // If no previous session ID, this is either first load or hard reload
      if (lastSessionId == null) {
        await prefs.setString(hardReloadKey, newSessionId);
        return true;
      }
      
      // If session ID changed significantly (not in same session), it's a hard reload
      // This catches browser refresh, tab reload, or F5 reload on web
      await prefs.setString(hardReloadKey, newSessionId);
      return false; // Only first load detected here, actual hard reload caught by page reload
    } catch (_) {
      return false;
    }
  }

  /// Force full sync by resetting the sync cursor to 0.
  /// Called on first load or hard reload to ensure complete data sync.
  Future<void> _forceFullSync(String user) async {
    _syncCursorMs = 0;
    await _clearSyncCursor(user);
  }

  Future<void> _clearLocalDataOnFirstLaunch(String user) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(kFirstLaunchCleanupCompleteKey) ?? false) {
        return;
      }

      // Preserve the authenticated session; only the local chat cache is reset.
      _currentUser = user;
      await clearAll();
      _currentUser = user;
      await prefs.setBool(kFirstLaunchCleanupCompleteKey, true);
    } catch (e) {
      debugPrint('[ChatStore] First-launch local DB cleanup failed: $e');
    }
  }

  /// Advance the high-water mark when a newer message is applied.
  void _recordSyncCursor(int timestamp) {
    if (timestamp > _syncCursorMs) {
      _syncCursorMs = timestamp;
    }
  }

  /// Resolve the `since` cursor for a delta pull.
  ///
  /// Uses the highest of the local message table, the in-memory state, and the
  /// persisted high-water mark, then lowers it to the oldest pending
  /// background push so messages that only arrived as FCM payloads are still
  /// fetched on resume.
  Future<int> _resolveSyncCursor() async {
    int localLatest;
    try {
      localLatest = await _db.getLatestMessageTimestamp();
    } catch (_) {
      // DB unavailable (e.g. web without sqlite3.wasm).
      localLatest = 0;
    }
    if (localLatest <= 0) {
      localLatest = _latestTimestampFromState();
    }

    var cursor = localLatest > _syncCursorMs ? localLatest : _syncCursorMs;

    final floor = _pendingSyncFloorMs;
    if (floor != null && floor > 0 && cursor > floor) {
      // Re-fetch from just before the oldest pending push so nothing that was
      // delivered while backgrounded is skipped.
      cursor = floor - 1;
    }

    return cursor > 0 ? cursor : 0;
  }

  /// Persist a single message to the local DB immediately.
  ///
  /// Realtime deliveries (socket / SSE / foreground FCM) and optimistic
  /// outgoing bubbles would otherwise only reach SQLite through the 2-second
  /// debounced state snapshot, so a message that arrives right before the app
  /// is backgrounded or killed would be lost. Failures are non-fatal.
  void _writeMessageThrough(ChatMessage message) {
    try {
      // `catchError` covers async failures; the surrounding `try` covers the
      // synchronous throw Drift raises when its lazy executor cannot open
      // (e.g. Web without `sqlite3.wasm`).
      _db.upsertMessage(message).catchError((Object _) {});
    } catch (_) {
      // Drift unavailable — the debounced snapshot fallback covers this.
    }
  }

  Future<Map<String, int>> _readDeletedChats(String user) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final json = prefs.getString(_deletedChatsKeyForUser(user));
      if (json == null || json.trim().isEmpty) return const {};
      final decoded = jsonDecode(json);
      if (decoded is! Map) return const {};

      final result = <String, int>{};
      decoded.forEach((key, value) {
        final chatId = key.toString().trim();
        final deletedAt = value is int ? value : int.tryParse(value.toString());
        if (chatId.isNotEmpty && deletedAt != null && deletedAt > 0) {
          result[chatId] = deletedAt;
        }
      });
      return result;
    } catch (_) {
      return const {};
    }
  }

  Future<void> _writeDeletedChats(String user, Map<String, int> deletedChats) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (deletedChats.isEmpty) {
        await prefs.remove(_deletedChatsKeyForUser(user));
        return;
      }
      await prefs.setString(_deletedChatsKeyForUser(user), jsonEncode(deletedChats));
    } catch (_) {
      // Best-effort local persistence; in-memory state remains authoritative.
    }
  }

  /// Force immediate persistence
  Future<void> persistNow() async {
    await _persistState();
  }

  /// Returns the latest message timestamp from in-memory state.
  ///
  /// Used as a fallback when the Drift DB is unavailable (e.g. Flutter web
  /// without sqlite3.wasm) so that gap-analysis pulls still work correctly.
  int _latestTimestampFromState() {
    var latest = 0;
    for (final msgs in state.messagesByChat.values) {
      for (final msg in msgs) {
        if (msg.timestamp > latest) latest = msg.timestamp;
      }
    }
    return latest;
  }

  /// Clear all local data and reset to a clean state.
  ///
  /// Called during explicit logout and when a different user logs in on the
  /// same device so the previous user's data is never exposed to the new user.
  Future<void> clearAll() async {
    _pendingPushPayloads.clear();
    // Drop any queued delivery acknowledgments belonging to the previous user.
    _deliveryAckTimer?.cancel();
    _deliveryAckTimer = null;
    _pendingDeliveryAcks.clear();
    _ackedDeliveryMessageIds.clear();

    // Reset per-session tracking fields.
    final previousUser = _currentUser;
    _currentUser = null;
    _lastGapAnalysisTime = 0;
    _pendingSyncFloorMs = null;
    _syncCursorMs = 0;
    _initialSyncCompleted = false;
    _serverUnreadApplied = false;

    await _db.clearAll();
    if (previousUser != null && previousUser.trim().isNotEmpty) {
      await _clearSyncCursor(previousUser);
    }
    if (kIsWeb && previousUser != null && previousUser.trim().isNotEmpty) {
      await WebChatStorage.clear(previousUser);
    }
    if (previousUser != null && previousUser.trim().isNotEmpty) {
      await _writeDeletedChats(previousUser, const {});
    }

    // Clear the FCM background-notification pending tray so that stale unread
    // counts written before a logout, update, or reinstall are never replayed
    // as badge counts on the next login.  Without this, the tray survives app
    // updates (SharedPreferences is preserved across updates on Android/iOS)
    // and would incorrectly re-show badges for messages the user already read.
    await _clearPendingTrayUnreadCounts();

    state = const ChatState();
  }

  Future<void> _clearPendingTrayUnreadCounts() async {
    if (kIsWeb) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(kPendingChatUpdatesKey);
    } catch (e) {
      debugPrint('[ChatStore] Failed to clear pending tray unread counts: $e');
    }
  }
}

// ---------------------------------------------------------------------------
// Provider
// ---------------------------------------------------------------------------

final chatStoreProvider = NotifierProvider<ChatStoreNotifier, ChatState>(() {
  return ChatStoreNotifier();
});

/// Reactive, bounded message window for the active chat.
///
/// Drift owns the message data; consumers rebuild only when this chat's rows
/// change instead of depending on the entire store snapshot.
final chatMessagesStreamProvider =
    StreamProvider.autoDispose.family<List<ChatMessage>, String>((ref, chatId) {
  return ref.watch(chatDatabaseProvider).watchMessagesForChat(normalizeChatId(chatId));
});

// ---------------------------------------------------------------------------
// Convenience Providers
// ---------------------------------------------------------------------------

/// Provider for chat list items
final chatListItemsProvider = Provider<List<ChatListItem>>((ref) {
  return ref.watch(chatStoreProvider).chatListItems;
});

/// Provider for messages in current chat
final currentChatMessagesProvider = Provider<List<ChatMessage>>((ref) {
  final state = ref.watch(chatStoreProvider);
  if (state.currentChatId == null) return [];
  final chatId = normalizeChatId(state.currentChatId!);
  return state.messagesByChat[chatId] ?? state.messagesByChat[state.currentChatId!] ?? [];
});

/// Provider for current chat contact/group info
final currentChatInfoProvider = Provider<({String title, String? subtitle, bool isGroup})?>((ref) {
  final state = ref.watch(chatStoreProvider);
  if (state.currentChatId == null) return null;

  final chatId = normalizeChatId(state.currentChatId!);
  final group = state.groups[chatId];
  
  if (group != null) {
    return (
      title: group.name,
      subtitle: '${group.members.length} חברים',
      isGroup: true,
    );
  }

  final contact = state.contacts[chatId];
  return (
    title: contact?.displayName ?? chatId,
    subtitle: contact?.info,
    isGroup: false,
  );
});
