/// Message screen - displays messages in a chat conversation.
///
/// Shows message bubbles with support for text, images, reactions,
/// replies, and edit/delete status.
library;

import 'dart:async';
import 'dart:io' show Directory, File;
import 'dart:typed_data' show Uint8List;
import 'dart:ui' as ui;

import 'package:dio/dio.dart' show Options, ResponseType;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/models/chat_models.dart';
import '../../../core/services/chat_store_service.dart';
import '../../../core/services/push_notification_service.dart';
import '../../../core/api/http_client.dart';
import '../../../core/utils/toast_utils.dart';
import '../../../shared/theme/app_theme.dart';
import '../../../shared/widgets/authenticated_image.dart';
import '../../accreditation_agent/presentation/accreditation_agent_screen.dart';
import '../../auth/presentation/auth_state.dart';
import 'group_info_screen.dart';
import 'message_composer.dart';

/// Message screen widget
class MessageScreen extends ConsumerStatefulWidget {
  final String chatId;

  /// Number of unread messages at the time the screen was opened.
  /// When > 0 the list will be scrolled so the first unread message
  /// is visible at the bottom of the viewport, allowing the user to
  /// start reading from where they left off.
  final int initialUnreadCount;
  final bool embedded;
  final VoidCallback? onExit;

  const MessageScreen({
    super.key,
    required this.chatId,
    this.initialUnreadCount = 0,
    this.embedded = false,
    this.onExit,
  });

  @override
  ConsumerState<MessageScreen> createState() => _MessageScreenState();
}

class _MessageScreenState extends ConsumerState<MessageScreen> {
  late final ScrollController _scrollController;
  MessageReference? _replyTo;
  ChatMessage? _editingMessage;

  // Search state
  bool _searchActive = false;
  String _searchQuery = '';
  late final TextEditingController _searchController;
  late final FocusNode _searchFocus;

  /// Whether the user has scrolled up far enough that the scroll-to-bottom
  /// button should be visible. Updated by the scroll listener.
  bool _showScrollButton = false;

  /// Pixels from the bottom (offset 0 in a reversed list) that must be
  /// exceeded before the scroll-to-bottom button appears.  Mirrors Angular's
  /// `scrollBottomThresholdPx = 44`.
  static const double _scrollBottomThreshold = 44.0;

  /// Threshold to trigger load-more when user scrolls near the top (highest offset)
  /// of the reversed list. In a reversed list, scrolling to "top" means high offset.
  static const double _loadMoreThreshold = 300.0;

  /// The chat ID of the accreditation group that exposes the AI agent button.
  static const String _accreditationChatId = 'אקרדיטציה';

  /// The date label currently shown in the floating date badge at the top of
  /// the messages area (e.g. "היום", "אתמול", "01/05/2025").
  /// Mirrors Angular's `stickyMessageDateLabel` / `messages-sticky-date`.
  String? _stickyDate;

  /// Latest snapshot of the visible message list, kept in sync inside [build]
  /// so the scroll listener can compute the floating date without BuildContext.
  List<ChatMessage> _currentMessages = [];
  final GlobalKey _messagesListKey = GlobalKey(debugLabel: 'messagesList');

  /// Track loading state for initial message fetch and pagination
  bool _isLoadingInitialMessages = true;
  bool _isLoadingMoreMessages = false;
  bool _hasMoreMessages = true;

  /// Key placed on the "unread messages" divider so we can scroll to it
  /// precisely once the list has been laid out.
  final _unreadDividerKey = GlobalKey();

  /// Approximate height of one message item (bubble + padding).
  /// Represents a typical single-line text bubble: ~48 px content + 24 px
  /// vertical padding.  Used both for estimating the initial scroll offset
  /// when there are unread messages and for the floating date calculation.
  static const double _estimatedItemHeight = 72.0;
  static const Duration _stickyDateRefreshDelay = Duration(milliseconds: 350);
  bool _stickyDateRefreshScheduled = false;

  Future<void> _resetBadgeOnOpen() async {
    try {
      await ref.read(pushNotificationServiceProvider).resetBadge();
    } catch (e, st) {
      debugPrint('[MessageScreen] resetBadge on open failed: $e\n$st');
    }
  }

  static const String _messageKeyPrefix = 'msg_';

  Key _keyForMessage(String messageId) => ValueKey('$_messageKeyPrefix$messageId');

  /// Finds the render boxes of currently built message rows by walking the
  /// list's element tree (only visible/cached rows exist), so no per-message
  /// GlobalKey is needed.
  Map<String, RenderBox> _builtMessageBoxes(BuildContext listContext) {
    final result = <String, RenderBox>{};
    void visit(Element element) {
      final key = element.widget.key;
      if (key is ValueKey<String> && key.value.startsWith(_messageKeyPrefix)) {
        final object = element.renderObject;
        if (object is RenderBox && object.hasSize) {
          result[key.value.substring(_messageKeyPrefix.length)] = object;
        }
        return;
      }
      element.visitChildren(visit);
    }
    (listContext as Element).visitChildren(visit);
    return result;
  }

  Contact? _findContact(ChatState state, String value) {
    final normalized = value.trim().toLowerCase();
    if (normalized.isEmpty) return null;
    for (final entry in state.contacts.entries) {
      final contact = entry.value;
      if (entry.key.trim().toLowerCase() == normalized ||
          contact.username.trim().toLowerCase() == normalized ||
          (contact.phone?.trim().toLowerCase() == normalized) ||
          contact.displayName.trim().toLowerCase() == normalized) {
        return contact;
      }
    }
    return null;
  }

  Contact? _findCurrentChatContact(ChatState state) =>
      _findContact(state, widget.chatId);

  void _scheduleStickyDateRefresh() {
    if (_stickyDateRefreshScheduled) return;
    _stickyDateRefreshScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _stickyDateRefreshScheduled = false;
      if (!mounted) return;
      _updateStickyDate();
    });
  }

  @override
  void initState() {
    super.initState();
    _isLoadingInitialMessages = true;
    final unread = widget.initialUnreadCount;
    // Start the scroll near the boundary so the divider is in the initial
    // render window and `ensureVisible` can work on it.
    final estimatedOffset = unread > 0 ? (unread * _estimatedItemHeight) : 0.0;
    _scrollController = ScrollController(initialScrollOffset: estimatedOffset);
    _searchController = TextEditingController();
    _searchFocus = FocusNode();
    _searchController.addListener(() {
      setState(
        () => _searchQuery = _searchController.text.trim().toLowerCase(),
      );
    });

    // Listen for scroll position changes to show/hide the scroll-to-bottom
    // button, update the floating date badge, and detect scroll-to-top for
    // pagination (load more older messages).
    _scrollController.addListener(_onScrollChanged);

    if (unread > 0) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _scrollToFirstUnread(),
      );
    }

    // Seed the floating date badge on first layout.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _scheduleStickyDateRefresh(),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => _resetBadgeOnOpen());
    
    // PHASE 8: Optimized Startup Sync
    // Load cached messages immediately, then sync in background
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      _initializeMessagesPhase8();
    });
  }

  /// PHASE 8: Optimized Startup Sync - Load cached, then sync
  Future<void> _initializeMessagesPhase8() async {
    if (!mounted) return;
    
    final store = ref.read(chatStoreProvider.notifier);
    final chatId = _normalizedChatId;
    
    try {
      debugPrint('📱🔄 [MessageScreen] PHASE 8: Loading cached messages for $chatId');
      
      // Step 1: Load cached messages from SQLite (instant display)
      final cachedMessages = await store.loadCachedMessagesForChat(chatId);
      
      if (cachedMessages.isNotEmpty && mounted) {
        debugPrint('✅📱 [MessageScreen] PHASE 8: Loaded ${cachedMessages.length} cached messages, showing them now');
        // Apply cached messages to Riverpod state so UI renders them immediately
        store.applyCachedMessagesForChat(chatId, cachedMessages);
        setState(() {}); // Trigger rebuild with cached messages
      }
      
      // Step 2: Trigger full sync in background (doesn't block UI)
      debugPrint('📱🔄 [MessageScreen] PHASE 8: Triggering background sync for $chatId');
      unawaited(
        store.loadChatHistory(chatId).then((_) {
          if (mounted) {
            debugPrint('✅📱 [MessageScreen] PHASE 8: Background sync completed');
            setState(() => _isLoadingInitialMessages = false);
          }
        }).catchError((e) {
          if (mounted) {
            debugPrint('❌📱 [MessageScreen] PHASE 8: Background sync failed: $e');
            setState(() => _isLoadingInitialMessages = false);
          }
        }),
      );
    } catch (e, st) {
      if (mounted) {
        debugPrint('❌📱 [MessageScreen] PHASE 8: Error during initialization: $e\n$st');
        setState(() => _isLoadingInitialMessages = false);
      }
    }
  }

  void _clearCurrentChatSelection() {
    ref.read(chatStoreProvider.notifier).setCurrentChat(null);
  }

  String get _normalizedChatId => widget.chatId.trim().toLowerCase();

  void _handleExit() {
    if (widget.embedded) {
      widget.onExit?.call();
      if (widget.onExit == null) _clearCurrentChatSelection();
      return;
    }
    _clearCurrentChatSelection();
    Navigator.of(context).pop();
  }

  /// Updates [_showScrollButton], [_stickyDate], and detects scroll-to-top
  /// for pagination (loading older messages).
  /// Because the list is `reverse: true`, offset 0 is the bottom (newest
  /// messages). The button appears when the user has scrolled more than
  /// [_scrollBottomThreshold] pixels away from the bottom. Pagination is
  /// triggered when scrolling near the top (high offset).
  void _onScrollChanged() {
    final shouldShow =
        _scrollController.hasClients &&
        _scrollController.offset > _scrollBottomThreshold;
    if (shouldShow != _showScrollButton) {
      setState(() => _showScrollButton = shouldShow);
    }
    _updateStickyDate();

    // Trigger load-more when user scrolls near the top of the reversed list
    // (high offset means they've scrolled far from the bottom/newest messages)
    if (_scrollController.hasClients &&
        _hasMoreMessages &&
        !_isLoadingMoreMessages &&
        _scrollController.offset >
            (_scrollController.position.maxScrollExtent - _loadMoreThreshold)) {
      _loadMoreMessages();
    }
  }

  /// Computes and stores the floating date label for the topmost visible
  /// message using actual rendered message positions.
  void _updateStickyDate() {
    // No need to update while search is active — the badge is hidden.
    if (_searchActive) return;
    if (_currentMessages.isEmpty) {
      if (_stickyDate != null) setState(() => _stickyDate = null);
      return;
    }

    final listContext = _messagesListKey.currentContext;
    final listObject = listContext?.findRenderObject();
    if (listObject is! RenderBox) return;

    final listTop = listObject.localToGlobal(Offset.zero).dy;
    final listBottom = listTop + listObject.size.height;
    ChatMessage? topVisibleMessage;
    double? topVisibleDy;

    final builtBoxes = _builtMessageBoxes(listContext!);
    for (final message in _currentMessages) {
      final object = builtBoxes[message.id];
      if (object == null) continue;

      final top = object.localToGlobal(Offset.zero).dy;
      final bottom = top + object.size.height;
      if (bottom <= listTop || top >= listBottom) continue;

      if (topVisibleDy == null || top < topVisibleDy) {
        topVisibleDy = top;
        topVisibleMessage = message;
      }
    }

    if (topVisibleMessage == null) return;
    final date = _formatStickyDate(topVisibleMessage.timestamp);
    if (date != _stickyDate) {
      setState(() => _stickyDate = date);
    }
  }

  /// Returns a short human-readable date string for the floating date badge.
  /// Mirrors Angular's `formatMessageDateBadge`.
  String _formatStickyDate(int timestamp) {
    final date = DateTime.fromMillisecondsSinceEpoch(timestamp);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = today.subtract(const Duration(days: 1));
    final messageDay = DateTime(date.year, date.month, date.day);
    if (messageDay == today) return 'היום';
    if (messageDay == yesterday) return 'אתמול';
    return DateFormat('dd/MM/yyyy').format(date);
  }

  /// Load more messages when user scrolls to the top of the reversed list.
  /// This adds older messages to the chat history.
  Future<void> _loadMoreMessages() async {
    if (_isLoadingMoreMessages || !_hasMoreMessages || _currentMessages.isEmpty) {
      return;
    }

    setState(() => _isLoadingMoreMessages = true);
    try {
      // Get the oldest message timestamp (last in reverse-sorted list is oldest)
      final oldestMessage = _currentMessages.last;
      final oldestTimestamp = oldestMessage.timestamp;

      debugPrint('🔄📱 [MessageScreen] Loading older messages (before $oldestTimestamp)');

      // Load messages older than the oldest currently visible message
      final newMessages = await ref
          .read(chatStoreProvider.notifier)
          .loadOlderMessages(widget.chatId, oldestTimestamp);

      if (mounted) {
        if ((newMessages ?? 0) == 0) {
          debugPrint('✅📱 [MessageScreen] No more older messages available');
          setState(() => _hasMoreMessages = false);
        } else {
          debugPrint('✅📱 [MessageScreen] Loaded ${newMessages ?? 0} older messages');
        }
        setState(() => _isLoadingMoreMessages = false);
      }
    } catch (e) {
      if (mounted) {
        debugPrint('❌📱 [MessageScreen] Failed to load older messages: $e');
        setState(() => _isLoadingMoreMessages = false);
      }
    }
  }

  void _scrollToFirstUnread() {
    final ctx = _unreadDividerKey.currentContext;
    if (ctx == null) return;
    Scrollable.ensureVisible(
      ctx,
      alignment: 1.0, // place the divider at the bottom of the viewport
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
    );
    Future<void>.delayed(
      // Wait slightly longer than the ensureVisible animation (300ms) so the
      // final rendered positions are stable before recomputing the badge date.
      _stickyDateRefreshDelay,
      _scheduleStickyDateRefresh,
    );
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScrollChanged);
    _scrollController.dispose();
    _searchController.dispose();
    _searchFocus.dispose();
    // Best-effort cleanup for replacement/disposal paths that don't invoke
    // the pop callbacks.
    try {
      if (!widget.embedded) {
        _clearCurrentChatSelection();
      }
    } catch (_) {}
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final normalizedChatId = _normalizedChatId;
    // Rebuild only when data this screen renders changes (this chat's messages,
    // groups, contacts) instead of on every chat-store state emission.
    ref.watch(chatStoreProvider.select((s) => (
          s.messagesByChat[normalizedChatId] ?? s.messagesByChat[widget.chatId],
          s.groups,
          s.contacts,
        )));
    final state = ref.read(chatStoreProvider);
    final isRestricted = ref.watch(isUserRestrictedProvider);
    final canWrite =
        !isRestricted ||
        state.contacts.keys.any(
          (key) => normalizeChatId(key) == normalizedChatId,
        );
    final messagesAsync = ref.watch(chatMessagesStreamProvider(normalizedChatId));
    final cachedMessages =
        state.messagesByChat[normalizedChatId] ?? state.messagesByChat[widget.chatId] ?? const <ChatMessage>[];
    final streamedMessages = messagesAsync.when(
      data: (messages) => messages,
      loading: () => const <ChatMessage>[],
      error: (_, __) => const <ChatMessage>[],
    );
    // Rather than selecting either streamedMessages or cachedMessages, merge
    // both lists and deduplicate them (by messageId / clientMsgId / id),
    // falling back to in-memory messages so existing chat history remains visible
    // alongside streamed messages.
    // Also filter out internal background receipt and status events.
    bool isSilentReceiptOrStatusEvent(ChatMessage m) {
      final type = (m.recordType ?? '').trim().toLowerCase();
      if (type.isNotEmpty) {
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
        if (silentTypes.contains(type)) return true;
      }
      return false;
    }

    final combinedMessages = <ChatMessage>[];
    final seenKeys = <String>{};
    final seenClientMsgIds = <String>{};

    void addMessage(ChatMessage m) {
      if (isSilentReceiptOrStatusEvent(m)) return;

      final msgId = m.messageId.trim();
      final clientMsgId = m.clientMsgId?.trim() ?? '';
      final id = m.id.trim();

      if (msgId.isNotEmpty && seenKeys.contains(msgId)) return;
      if (clientMsgId.isNotEmpty && seenClientMsgIds.contains(clientMsgId)) return;
      if (id.isNotEmpty && seenKeys.contains(id)) return;

      if (msgId.isNotEmpty) seenKeys.add(msgId);
      if (id.isNotEmpty) seenKeys.add(id);
      if (clientMsgId.isNotEmpty) seenClientMsgIds.add(clientMsgId);

      combinedMessages.add(m);
    }

    // Add streamed (persisted Drift SQLite) messages first
    for (final m in streamedMessages) {
      addMessage(m);
    }
    // Fall back to in-memory cached messages so history remains visible
    for (final m in cachedMessages) {
      addMessage(m);
    }

    combinedMessages.sort(compareMessagesBySentTimeDesc);
    final allMessages = combinedMessages;
    final chatInfo = _getChatInfo(state, normalizedChatId);

    // Filter messages when search is active
    final messages = (_searchActive && _searchQuery.isNotEmpty)
        ? allMessages
              .where((m) => (m.body ?? '').toLowerCase().contains(_searchQuery))
              .toList()
        : allMessages;

    // Keep _currentMessages in sync so the scroll listener can access the
    // latest message list for floating-date computation.
    _currentMessages = messages;
    if (!_searchActive && messages.isNotEmpty) {
      _scheduleStickyDateRefresh();
    }

    if (messagesAsync.hasError && allMessages.isEmpty) {
      return Center(
        child: Text('שגיאה בטעינת ההודעות: ${messagesAsync.error}'),
      );
    }

    return Directionality(
      textDirection: ui.TextDirection.rtl,
      child: WillPopScope(
        onWillPop: () async {
          if (!widget.embedded) {
            _clearCurrentChatSelection();
          }
          return true;
        },
        child: Scaffold(
          appBar: _searchActive
              ? AppBar(
                  leading: IconButton(
                    icon: const Icon(Icons.arrow_back),
                    onPressed: _closeSearch,
                  ),
                  title: TextField(
                    controller: _searchController,
                    focusNode: _searchFocus,
                    textDirection: ui.TextDirection.rtl,
                    cursorColor: Theme.of(context).colorScheme.onPrimary,
                    style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                      color: Theme.of(context).colorScheme.onPrimary,
                    ),
                    decoration: InputDecoration(
                      hintText: 'חיפוש בשיחה...',
                      hintStyle: TextStyle(
                        color: Theme.of(context)
                            .colorScheme
                            .onPrimary
                            .withValues(alpha: 0.7),
                      ),
                      filled: false,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      contentPadding: EdgeInsets.zero,
                    ),
                  ),
                  actions: [
                    if (_searchQuery.isNotEmpty)
                      IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () {
                          _searchController.clear();
                          setState(() => _searchQuery = '');
                        },
                      ),
                  ],
                )
              : AppBar(
                  leading: IconButton(
                    icon: const Icon(Icons.arrow_back),
                    onPressed: _handleExit,
                  ),
                  title: GestureDetector(
                    onTap: chatInfo.isGroup
                        ? _openGroupInfo
                        : (chatInfo.avatarUrl != null
                              ? () => _showAvatarPreview(
                                  context,
                                  chatInfo.title,
                                  chatInfo.avatarUrl!,
                                )
                              : null),
                    child: Row(
                      children: [
                        AuthenticatedCircleAvatar(
                          url: chatInfo.avatarUrl,
                          radius: 20,
                          fallback: CircleAvatar(
                            radius: 20,
                            backgroundColor:
                                Theme.of(context).colorScheme.primaryContainer,
                            child: Text(
                              chatInfo.title.isNotEmpty
                                  ? chatInfo.title[0].toUpperCase()
                                  : '?',
                              style: TextStyle(
                                color: Theme.of(context)
                                    .colorScheme
                                    .onPrimaryContainer,
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                chatInfo.title,
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                              if (chatInfo.subtitle != null)
                                Text(
                                  chatInfo.subtitle!,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Colors.white.withAlpha(
                                      (255 * 0.7).round(),
                                    ),
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  actions: [
                    if (!chatInfo.isGroup)
                      Builder(
                        builder: (context) {
                          final contact = _findCurrentChatContact(state);
                          final phone =
                              (contact?.phone?.trim().isNotEmpty == true
                              ? contact!.phone!.trim()
                              : widget.chatId.trim());
                          return IconButton(
                            icon: const Icon(Icons.call),
                            tooltip: 'התקשר',
                            onPressed: () async {
                              final uri = Uri(scheme: 'tel', path: phone);
                              if (await canLaunchUrl(uri)) {
                                await launchUrl(uri);
                              }
                            },
                          );
                        },
                      ),
                    if (!isRestricted &&
                        normalizedChatId == _accreditationChatId.toLowerCase())
                      IconButton(
                        icon: const Icon(Icons.auto_awesome_outlined),
                        tooltip: 'סוכן AI',
                        onPressed: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => const AccreditationAgentScreen(),
                          ),
                        ),
                      ),
                    IconButton(
                      icon: const Icon(Icons.search),
                      tooltip: 'חיפוש',
                      onPressed: _openSearch,
                    ),
                    PopupMenuButton<String>(
                      icon: const Icon(Icons.more_vert),
                      onSelected: _handleMenuAction,
                      itemBuilder: (context) {
                        final contact = _findCurrentChatContact(state);
                        final phone = contact?.phone?.trim().isNotEmpty == true
                            ? contact!.phone!.trim()
                            : widget.chatId.trim();
                        return [
                          const PopupMenuItem(
                            value: 'info',
                            child: Row(
                              children: [
                                Icon(Icons.info_outline, size: 20),
                                SizedBox(width: 12),
                                Text('פרטים'),
                              ],
                            ),
                          ),
                          if (!chatInfo.isGroup)
                            const PopupMenuItem(
                              value: 'call',
                              child: Row(
                                children: [
                                  Icon(Icons.call_outlined, size: 20),
                                  SizedBox(width: 12),
                                  Text('התקשר'),
                                ],
                              ),
                            ),
                          PopupMenuItem(
                            value: 'delete_chat',
                            child: Row(
                              children: [
                                Icon(
                                  Icons.delete_outline,
                                  size: 20,
                                  color: Theme.of(context).colorScheme.error,
                                ),
                                const SizedBox(width: 12),
                                Text(
                                  'מחק שיחה',
                                  style: TextStyle(
                                    color: Theme.of(context).colorScheme.error,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ];
                      },
                    ),
                  ],
                ),
          body: Column(
            children: [
              // Messages list + scroll-to-bottom FAB
              Expanded(
                child: Stack(
                  children: [
                    // ── Message list ──────────────────────────────────────────
                    messages.isEmpty
                        ? (_searchActive && _searchQuery.isNotEmpty
                              ? _buildSearchEmpty(context)
                              : _buildEmptyState(context))
                        : ListView.builder(
                            key: _messagesListKey,
                            controller: _scrollController,
                            reverse: true,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 16,
                            ),
                            // Count messages + optional unread divider + optional loading indicator
                            itemCount:
                                messages.length +
                                (!_searchActive && widget.initialUnreadCount > 0
                                    ? 1
                                    : 0) +
                                (_isLoadingMoreMessages ? 1 : 0),
                            itemBuilder: (context, index) {
                              // With reverse: true, index 0 = newest message (bottom).
                              // The first item after reversal is the loading indicator (if present).
                              if (_isLoadingMoreMessages && index == messages.length) {
                                return Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 16),
                                  child: Center(
                                    child: SizedBox(
                                      width: 32,
                                      height: 32,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2.5,
                                        valueColor: AlwaysStoppedAnimation<Color>(
                                          Theme.of(context).primaryColor,
                                        ),
                                      ),
                                    ),
                                  ),
                                );
                              }

                              // The unread divider sits just below the first unread message,
                              // i.e. at position `initialUnreadCount` in the reversed list
                              // (between last-read and first-unread).
                              final unread = !_searchActive
                                  ? widget.initialUnreadCount
                                  : 0;
                              if (unread > 0 && index == unread) {
                                return _buildUnreadDivider(context);
                              }

                              // Shift the message index down by 1 after the divider slot.
                              final msgIndex = (unread > 0 && index > unread)
                                  ? index - 1
                                  : index;
                              if (msgIndex >= messages.length) {
                                return const SizedBox.shrink();
                              }

                              final message = messages[msgIndex];
                              final previousMessage =
                                  msgIndex < messages.length - 1
                                  ? messages[msgIndex + 1]
                                  : null;
                              final showDateHeader = _shouldShowDateHeader(
                                message,
                                previousMessage,
                              );

                              // Resolve a non-null sender label for group bubbles.
                              // Older messages or edge-case payloads may arrive
                              // without `senderDisplayName`; fall back to contacts
                              // and finally to the raw sender username so the
                              // user can always tell who sent the message in a
                              // group (matches what the FCM notification shows).
                              //
                              // Use `message.groupId != null` as the per-message
                              // group check in addition to `chatInfo.isGroup`.
                              // `chatInfo.isGroup` is only true when the group entry
                              // is already present in `state.groups`; on a cold
                              // start the groups map may still be empty when the
                              // first frame is rendered, silently suppressing every
                              // sender label.  `message.groupId != null` is set the
                              // moment the message is built from the server payload
                              // so it is always reliable.
                              final messageIsFromGroup =
                                  chatInfo.isGroup || message.groupId != null;
                              String? resolvedSenderLabel;
                              if (messageIsFromGroup &&
                                  message.direction !=
                                      MessageDirection.outgoing) {
                                final senderId = message.sender.trim();
                                final senderIsGroupId =
                                    senderId.toLowerCase() ==
                                    widget.chatId.trim().toLowerCase();
                                final fromName =
                                    (message.senderDisplayName ?? '').trim();
                                // fromName may be a raw phone/username stored as
                                // groupSenderName — try resolving it against the
                                // local contact list so the receiver sees a real
                                // display name instead of a phone number.
                                final fromNameContact = fromName.isNotEmpty
                                    ? _findContact(state, fromName)
                                    : null;
                                final fromContact = _findContact(
                                  state,
                                  senderId,
                                );
                                if ((fromNameContact?.displayName ?? '')
                                    .isNotEmpty) {
                                  resolvedSenderLabel =
                                      fromNameContact!.displayName;
                                } else if (fromName.isNotEmpty) {
                                  resolvedSenderLabel = fromName;
                                } else if ((fromContact?.displayName ?? '')
                                    .isNotEmpty) {
                                  resolvedSenderLabel =
                                      fromContact!.displayName;
                                } else if (!senderIsGroupId &&
                                    senderId.isNotEmpty) {
                                  resolvedSenderLabel = senderId;
                                }
                              }

                              return KeyedSubtree(
                                key: _keyForMessage(message.id),
                                child: Column(
                                  children: [
                                    if (showDateHeader)
                                      _buildDateHeader(
                                        context,
                                        message.timestamp,
                                      ),
                                    RepaintBoundary(
                                      child: _MessageBubble(
                                      message: message,
                                      isGroup: messageIsFromGroup,
                                      resolvedSenderLabel: resolvedSenderLabel,
                                      onSenderTap: () =>
                                          _showGroupSenderActions(
                                            senderId: message.sender,
                                            senderLabel:
                                                resolvedSenderLabel ??
                                                message.sender,
                                          ),
                                      searchQuery: _searchActive
                                          ? _searchQuery
                                          : null,
                                      onReply: () => setState(
                                        () => _replyTo = MessageReference(
                                          messageId: message.messageId,
                                          sender: message.sender,
                                          senderDisplayName:
                                              message.senderDisplayName,
                                          body: message.body,
                                          imageUrl: message.imageUrl,
                                        ),
                                      ),
                                      onReact: (emoji) =>
                                          _handleReaction(message, emoji),
                                      onEdit:
                                          !isRestricted &&
                                              message.direction ==
                                                  MessageDirection.outgoing
                                          ? () => setState(
                                              () => _editingMessage = message,
                                            )
                                          : null,
                                      onDelete:
                                          !isRestricted &&
                                              message.direction ==
                                                  MessageDirection.outgoing
                                          ? () => _handleDelete(message)
                                          : null,
                                      onCopy: () => _handleCopy(message),
                                      onForward: () => _handleForward(message),
                                    ),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),

                    // ── Scroll-to-bottom button ───────────────────────────────
                    // Shown when the user has scrolled up (offset > threshold).
                    // Mirrors Angular's `scroll-bottom-btn`.
                    if (!_searchActive)
                      Positioned(
                        bottom: 12,
                        left: 12,
                        child: AnimatedOpacity(
                          opacity: _showScrollButton ? 1.0 : 0.0,
                          duration: const Duration(milliseconds: 200),
                          child: IgnorePointer(
                            ignoring: !_showScrollButton,
                            child: FloatingActionButton.small(
                              heroTag: 'scrollToBottom_${widget.chatId}',
                              onPressed: _scrollToBottom,
                              tooltip: 'גלול להודעה האחרונה',
                              backgroundColor: Theme.of(context)
                                  .colorScheme
                                  .primaryContainer,
                              foregroundColor: Theme.of(context)
                                  .colorScheme
                                  .onPrimaryContainer,
                              elevation: 0,
                              shape: const CircleBorder(),
                              child: const Icon(Icons.keyboard_arrow_down),
                            ),
                          ),
                        ),
                      ),

                    // ── Floating date badge ───────────────────────────────────
                    // Shows the date of the topmost visible message, mirroring
                    // Angular's `messages-sticky-date` chip.
                    if (!_searchActive &&
                        _stickyDate != null &&
                        messages.isNotEmpty)
                      Positioned(
                        top: 8,
                        left: 0,
                        right: 0,
                        child: Center(
                          child: AnimatedOpacity(
                            opacity: 1.0,
                            duration: const Duration(milliseconds: 200),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 6,
                              ),
                              decoration: BoxDecoration(
                                color: Theme.of(context).colorScheme.surface,
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .outlineVariant,
                                ),
                              ),
                              child: Text(
                                _stickyDate!,
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),

              // Reply preview (hidden while searching)
              if (!_searchActive && _replyTo != null)
                _ReplyPreview(
                  replyTo: _replyTo!,
                  onCancel: () => setState(() => _replyTo = null),
                ),

              // Edit preview (hidden while searching)
              if (!_searchActive && _editingMessage != null)
                _EditPreview(
                  message: _editingMessage!,
                  onCancel: () => setState(() => _editingMessage = null),
                ),

              // Typing indicator (hidden while searching)
              if (!_searchActive)
                _TypingIndicatorRow(chatId: normalizedChatId),

              // Restricted accounts may only write to secretaries (their
              // whole contact list); other chats can open from notifications.
              if (!_searchActive && !canWrite)
                const SafeArea(
                  top: false,
                  child: Padding(
                    padding: EdgeInsets.all(16),
                    child: Text('ניתן לשלוח הודעות למזכירות בלבד'),
                  ),
                ),

              // Message composer (hidden while searching)
              if (!_searchActive && canWrite)
                MessageComposer(
                  chatId: normalizedChatId,
                  isGroup: chatInfo.isGroup,
                  replyTo: _replyTo,
                  editingMessage: _editingMessage,
                  onMessageSent: () {
                    setState(() {
                      _replyTo = null;
                      _editingMessage = null;
                    });
                    _scrollToBottom();
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  ({String title, String? subtitle, bool isGroup, String? avatarUrl})
  _getChatInfo(ChatState state, String normalizedChatId) {
    final group = state.groups[normalizedChatId] ?? state.groups[widget.chatId];
    if (group != null) {
      return (
        title: group.name,
        subtitle: '${group.members.length} חברים',
        isGroup: true,
        avatarUrl: null,
      );
    }

    final contact = _findCurrentChatContact(state);
    return (
      title: contact?.displayName ?? widget.chatId,
      subtitle: contact?.info,
      isGroup: false,
      avatarUrl: (contact?.upic?.trim().isNotEmpty ?? false)
          ? contact!.upic
          : null,
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    if (_isLoadingInitialMessages) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SizedBox(
              width: 48,
              height: 48,
              child: CircularProgressIndicator(
                strokeWidth: 3,
                valueColor: AlwaysStoppedAnimation<Color>(
                  Theme.of(context).primaryColor,
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              'טוען הודעות...',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurface
                    .withAlpha((255 * 0.6).round()),
              ),
            ),
          ],
        ),
      );
    }

    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Image.asset(
            'assets/images/logo.png',
            width: 80,
            height: 80,
            color: Theme.of(context).colorScheme.primary
                .withAlpha((255 * 0.3).round()),
            colorBlendMode: BlendMode.modulate,
          ),
          const SizedBox(height: 16),
          Text(
            'אין הודעות עדיין',
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
              color: Theme.of(context).colorScheme.onSurface
                  .withAlpha((255 * 0.6).round()),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'שלח הודעה ראשונה!',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: Theme.of(context).colorScheme.onSurface
                  .withAlpha((255 * 0.4).round()),
            ),
          ),
        ],
      ),
    );
  }

  bool _shouldShowDateHeader(ChatMessage current, ChatMessage? previous) {
    if (previous == null) return true;

    final currentDate = DateTime.fromMillisecondsSinceEpoch(current.timestamp);
    final previousDate = DateTime.fromMillisecondsSinceEpoch(
      previous.timestamp,
    );

    return currentDate.year != previousDate.year ||
        currentDate.month != previousDate.month ||
        currentDate.day != previousDate.day;
  }

  Widget _buildUnreadDivider(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // Flat marker: one hairline rule carrying a tonal pill — the previous
    // triple-rule + glow stack read as heavy chrome.
    return Padding(
      key: _unreadDividerKey,
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Row(
        children: [
          Expanded(child: Divider(color: scheme.primary.withValues(alpha: 0.4))),
          const SizedBox(width: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            decoration: BoxDecoration(
              color: scheme.primaryContainer,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              '${widget.initialUnreadCount} הודעות שלא נקראו',
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: scheme.onPrimaryContainer,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(child: Divider(color: scheme.primary.withValues(alpha: 0.4))),
        ],
      ),
    );
  }

  Widget _buildDateHeader(BuildContext context, int timestamp) {
    final date = DateTime.fromMillisecondsSinceEpoch(timestamp);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = today.subtract(const Duration(days: 1));
    final messageDate = DateTime(date.year, date.month, date.day);

    String dateText;
    if (messageDate == today) {
      dateText = 'היום';
    } else if (messageDate == yesterday) {
      dateText = 'אתמול';
    } else {
      dateText = DateFormat.yMMMMd('he').format(date);
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Text(dateText, style: Theme.of(context).textTheme.bodySmall),
        ),
      ),
    );
  }

  void _handleMenuAction(String action) {
    switch (action) {
      case 'info':
        _showChatInfo();
        break;
      case 'call':
        _callCurrentChatUser();
        break;
      case 'delete_chat':
        _confirmDeleteCurrentChat();
        break;
    }
  }

  Future<void> _callCurrentChatUser() async {
    final contact = _findCurrentChatContact(ref.read(chatStoreProvider));
    final phone = contact?.phone?.trim().isNotEmpty == true
        ? contact!.phone!.trim()
        : widget.chatId.trim();
    final uri = Uri(scheme: 'tel', path: phone);
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri);
      return;
    }
    if (mounted) {
      showTopToast(context, 'לא ניתן להתחיל שיחה');
    }
  }

  Future<void> _confirmDeleteCurrentChat() async {
    final chatInfo = _getChatInfo(ref.read(chatStoreProvider), _normalizedChatId);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('מחיקת שיחה', textDirection: ui.TextDirection.rtl),
        content: Text(
          'האם למחוק את השיחה עם "${chatInfo.title}"?',
          textDirection: ui.TextDirection.rtl,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('ביטול'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(
              'מחק',
              style: TextStyle(color: Theme.of(ctx).colorScheme.error),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final deleted = await ref
        .read(chatStoreProvider.notifier)
        .deleteChat(widget.chatId);
    if (!mounted) return;
    if (deleted) {
      if (widget.embedded) {
        widget.onExit?.call();
        if (widget.onExit == null) _clearCurrentChatSelection();
      } else {
        Navigator.of(context).pop();
      }
      showTopToast(context, 'השיחה נמחקה');
    } else {
      showTopToast(context, 'לא ניתן למחוק את השיחה');
    }
  }

  Future<void> _showGroupSenderActions({
    required String senderId,
    required String senderLabel,
  }) async {
    final state = ref.read(chatStoreProvider);
    final senderContact =
        _findContact(state, senderId) ?? _findContact(state, senderLabel);
    final contactUsername = senderContact?.username.trim() ?? '';
    final normalizedSender = contactUsername.isNotEmpty
        ? contactUsername
        : senderId.trim();
    final senderPhone = senderContact?.phone?.trim() ?? '';
    final senderDisplayLabel =
        senderContact?.displayName.trim().isNotEmpty == true
        ? senderContact!.displayName
        : senderLabel;
    if (normalizedSender.isEmpty &&
        senderPhone.isEmpty &&
        senderDisplayLabel.trim().isEmpty) {
      return;
    }
    final normalizedSenderLower = normalizedSender.toLowerCase();
    final currentChatLower = widget.chatId.trim().toLowerCase();
    final currentUserLower =
        (ref.read(chatStoreProvider.notifier).currentUser ?? '').toLowerCase();
    // Some group records store `sender == currentChatId` (the group id). When we
    // successfully resolved a real contact from the sender label, keep going so
    // the action sheet still opens for that person.
    if (normalizedSenderLower == currentChatLower && senderContact == null)
      return;
    if (normalizedSenderLower == currentUserLower) {
      return;
    }

    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                senderDisplayLabel,
                style: Theme.of(ctx).textTheme.titleMedium,
                textDirection: ui.TextDirection.rtl,
              ),
            ),
            ListTile(
              leading: const Icon(Icons.person_outline),
              title: const Text('הצג פרטים'),
              onTap: () {
                Navigator.of(ctx).pop();
                _showSenderDetails(senderContact, senderDisplayLabel);
              },
            ),
            if (senderPhone.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.call_outlined),
                title: const Text('התקשר'),
                onTap: () async {
                  Navigator.of(ctx).pop();
                  final uri = Uri(scheme: 'tel', path: senderPhone);
                  if (await canLaunchUrl(uri)) {
                    await launchUrl(uri);
                  } else if (mounted) {
                    showTopToast(context, 'לא ניתן להתחיל שיחה');
                  }
                },
              ),
            ListTile(
              leading: const Icon(Icons.chat_bubble_outline),
              title: const Text('שלח הודעה פרטית'),
              onTap: () {
                Navigator.of(ctx).pop();
                final chatId = ref
                    .read(chatStoreProvider.notifier)
                    .startDirectChat(normalizedSender);
                if (chatId.isEmpty) {
                  if (mounted) {
                    showTopToast(context, 'לא ניתן לפתוח שיחה פרטית');
                  }
                  return;
                }
                if (!mounted) return;
                final unread =
                    ref.read(chatStoreProvider).unreadByChat[chatId] ?? 0;
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => MessageScreen(
                      chatId: chatId,
                      initialUnreadCount: unread,
                    ),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  void _showSenderDetails(Contact? contact, String fallbackLabel) {
    final info = contact?.info?.trim() ?? '';
    final phone = contact?.phone?.trim() ?? '';
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          contact?.displayName ?? fallbackLabel,
          textDirection: ui.TextDirection.rtl,
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (info.isNotEmpty)
              Text(info, textDirection: ui.TextDirection.rtl),
            if (phone.isNotEmpty) ...[
              if (info.isNotEmpty) const SizedBox(height: 8),
              Text(phone, textDirection: ui.TextDirection.rtl),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('סגור'),
          ),
        ],
      ),
    );
  }

  void _showChatInfo() {
    final state = ref.read(chatStoreProvider);
    final chatInfo = _getChatInfo(state, _normalizedChatId);
    if (chatInfo.isGroup) {
      _openGroupInfo();
    } else if (chatInfo.avatarUrl != null) {
      _showAvatarPreview(context, chatInfo.title, chatInfo.avatarUrl!);
    } else {
      showTopToast(context, 'פרטי שיחה - בקרוב');
    }
  }

  void _openGroupInfo() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => GroupInfoScreen(groupId: widget.chatId),
      ),
    );
  }

  void _openSearch() {
    setState(() {
      _searchActive = true;
      _searchQuery = '';
    });
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _searchFocus.requestFocus(),
    );
  }

  void _closeSearch() {
    _searchController.clear();
    setState(() {
      _searchActive = false;
      _searchQuery = '';
    });
  }

  Widget _buildSearchEmpty(BuildContext context) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.search_off,
            size: 60,
            color: Theme.of(context).colorScheme.onSurface
                .withAlpha((255 * 0.3).round()),
          ),
          const SizedBox(height: 12),
          Text(
            'לא נמצאו הודעות עבור "$_searchQuery"',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: Theme.of(context).colorScheme.onSurface
                  .withAlpha((255 * 0.5).round()),
            ),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  void _showAvatarPreview(
    BuildContext context,
    String title,
    String avatarUrl,
  ) {
    showDialog(
      context: context,
      barrierColor: Colors.black87,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Align(
              alignment: Alignment.topLeft,
              child: IconButton(
                icon: const Icon(Icons.close, color: Colors.white),
                onPressed: () => Navigator.of(ctx).pop(),
              ),
            ),
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: AuthenticatedNetworkImage(
                url: avatarUrl,
                fit: BoxFit.contain,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              title,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  void _handleReaction(ChatMessage message, String emoji) {
    // Check if user already reacted with this emoji
    final existingReaction = message.reactions?.firstWhere(
      (r) => r.emoji == emoji,
      orElse: () => const MessageReaction(emoji: '', reactor: ''),
    );

    if (existingReaction?.emoji == emoji) {
      ref
          .read(chatStoreProvider.notifier)
          .removeReaction(message.messageId, emoji);
    } else {
      ref
          .read(chatStoreProvider.notifier)
          .addReaction(message.messageId, emoji);
    }
  }

  void _handleDelete(ChatMessage message) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('מחיקת הודעה', textDirection: ui.TextDirection.rtl),
        content: const Text(
          'האם אתה בטוח שברצונך למחוק הודעה זו?',
          textDirection: ui.TextDirection.rtl,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('ביטול'),
          ),
          TextButton(
            onPressed: () {
              Navigator.of(context).pop();
              ref
                  .read(chatStoreProvider.notifier)
                  .deleteMessage(message.messageId);
            },
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            child: const Text('מחק'),
          ),
        ],
      ),
    );
  }

  void _handleCopy(ChatMessage message) {
    Clipboard.setData(ClipboardData(text: message.body ?? ''));
    showTopToast(
      context,
      'ההודעה הועתקה',
      duration: const Duration(seconds: 1),
    );
  }

  void _handleForward(ChatMessage message) {
    final state = ref.read(chatStoreProvider);
    final contacts = state.contacts.values.toList()
      ..sort((a, b) => a.displayName.compareTo(b.displayName));

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => _ForwardContactPicker(
        contacts: contacts,
        onContactSelected: (contact) async {
          Navigator.of(ctx).pop();
          final senderName =
              state.contacts[message.sender]?.displayName ??
              ref
                  .read(chatStoreProvider.notifier)
                  .getDisplayName(message.sender);
          try {
            await ref
                .read(chatStoreProvider.notifier)
                .sendDirectMessage(
                  recipient: contact.username,
                  body: message.body ?? '',
                  imageUrl: message.imageUrl,
                  fileUrl: message.fileUrl,
                  forwarded: true,
                  forwardedFrom: message.sender,
                  forwardedFromName: senderName,
                );
            if (mounted) {
              showTopToast(context, 'ההודעה הועברה ל${contact.displayName}');
            }
          } catch (_) {
            if (mounted) {
              showTopToast(context, 'שגיאה בהעברת ההודעה');
            }
          }
        },
      ),
    );
  }

  void _scrollToBottom() {
    if (_scrollController.hasClients) {
      _scrollController
          .animateTo(
            0,
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOut,
          )
          .whenComplete(_scheduleStickyDateRefresh);
    }
  }
}

// ---------------------------------------------------------------------------
// Full-screen image viewer (top-level so _MessageBubble can call it)
// ---------------------------------------------------------------------------

/// Extracts a filename from a URL for use as the saved file name.
String _extractSaveFilename(String url) {
  try {
    final segment = Uri.parse(url).pathSegments
        .lastWhere((s) => s.isNotEmpty, orElse: () => '');
    final decoded = Uri.decodeComponent(segment);
    if (decoded.isNotEmpty) return decoded;
  } catch (_) {}
  // Fallback when the URL has no recognisable path segments (e.g. query-only
  // URLs or malformed URIs). Using the current timestamp avoids filename
  // collisions between concurrent downloads.
  return 'file_${DateTime.now().millisecondsSinceEpoch}';
}

String _sanitizeSaveFilename(String name) {
  final normalized = name.replaceAll('\\', '/');
  final segments = normalized
      .split('/')
      .where((segment) => segment.isNotEmpty)
      .toList();
  final basename = segments.isNotEmpty ? segments.last : null;
  final candidate = (basename ?? name).replaceAll('\u0000', '');
  final safe = candidate
      .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_')
      .trim();
  if (safe.isEmpty || safe == '.' || safe == '..') {
    return 'file_${DateTime.now().millisecondsSinceEpoch}';
  }
  return safe;
}

Future<File> _createUniqueSaveFile(String filename) async {
  Directory? dir;
  try {
    dir = await getDownloadsDirectory();
  } catch (_) {}
  dir ??= await getApplicationDocumentsDirectory();

  final safeName = _sanitizeSaveFilename(filename);
  final file = File('${dir.path}/$safeName');
  if (!await file.exists()) return file;

  final dot = safeName.lastIndexOf('.');
  final hasExt = dot > 0 && dot < safeName.length - 1;
  final base = hasExt ? safeName.substring(0, dot) : safeName;
  final ext = hasExt ? safeName.substring(dot) : '';
  final suffix = DateTime.now().millisecondsSinceEpoch;
  return File('${dir.path}/${base}_$suffix$ext');
}

/// Image file extensions that must never be written to the device.
///
/// Deliberately broader than [_isImageUrl] (which only decides how to *render*
/// a link inline): an attachment sent through the file picker keeps its
/// original extension, so formats like HEIC or TIFF reach `fileUrl` even
/// though they are never rendered as an inline `_ImagePart`.
const Set<String> _kBlockedSaveExtensions = {
  'jpg',
  'jpeg',
  'png',
  'gif',
  'webp',
  'bmp',
  'heic',
  'heif',
  'tif',
  'tiff',
  'avif',
  'svg',
  'ico',
};

/// Whether [url] points at an image, which users are not allowed to save.
///
/// Images may be viewed in the app but not exported to the device. This is the
/// single choke point for that rule — the UI hides the save affordances, and
/// this guard makes sure a caller cannot bypass them.
bool _isSaveBlockedUrl(String url) {
  final path = Uri.tryParse(resolveToAbsoluteUrl(url))?.path ?? url;
  final lastSegment = path.split('/').last;
  final dot = lastSegment.lastIndexOf('.');
  if (dot < 0 || dot == lastSegment.length - 1) return false;
  return _kBlockedSaveExtensions.contains(
    lastSegment.substring(dot + 1).toLowerCase(),
  );
}

/// Downloads [url] with the authenticated HTTP client and saves the bytes
/// to the Downloads directory when available (fallback: app documents dir).
///
/// Images are refused — see [_isSaveBlockedUrl].
///
/// On web the file is opened in a new tab instead (no local file system).
/// The caller should pre-capture any context-sensitive objects before the
/// `await` if the calling widget may be unmounted during the download.
Future<void> _saveFileToDevice(
  BuildContext context,
  String url, {
  bool openAfterSave = false,
}) async {
  if (_isSaveBlockedUrl(url)) return;

  if (kIsWeb) {
    final uri = Uri.tryParse(url);
    if (uri != null) {
      try {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      } catch (_) {}
    }
    return;
  }

  // Capture overlay and provider container before any async gap so we can
  // show a toast even if the originating widget was unmounted.
  final overlay = Overlay.of(context, rootOverlay: true);
  final container = ProviderScope.containerOf(context, listen: false);

  try {
    final client = container.read(httpClientProvider);
    final resolvedUrl = resolveToAbsoluteUrl(url);
    final response = await client.get<List<int>>(
      resolvedUrl,
      options: Options(responseType: ResponseType.bytes),
    );

    if (response.statusCode != 200 || response.data == null) {
      showTopToastOnOverlay(
        overlay,
        'שגיאה בהורדת הקובץ (${response.statusCode ?? "?"})',
      );
      return;
    }

    final bytes = Uint8List.fromList(response.data!);
    final filename = _extractSaveFilename(resolvedUrl);
    final file = await _createUniqueSaveFile(filename);
    await file.writeAsBytes(bytes, flush: true);

    if (openAfterSave) {
      // Use open_filex instead of launchUrl(file.uri) because on Android 7+
      // file:// URIs cannot be shared with external apps without a FileProvider.
      // open_filex handles the FileProvider content:// wrapping automatically.
      final result = await OpenFilex.open(file.path);
      if (result.type != ResultType.done) {
        showTopToastOnOverlay(overlay, 'הקובץ נשמר ב: ${file.path}');
      }
      return;
    }

    showTopToastOnOverlay(overlay, 'הקובץ נשמר ב: ${file.path}');
  } catch (e) {
    debugPrint('_saveFileToDevice error: $e');
    showTopToastOnOverlay(overlay, 'שגיאה בשמירת הקובץ');
  }
}

bool _isAuthenticatedUploadUrl(String url) {
  final resolved = resolveToAbsoluteUrl(url);
  final uri = Uri.tryParse(resolved);
  if (uri == null) return false;
  final path = uri.path.toLowerCase();
  return path.startsWith('/notify/uploads/') || path.startsWith('/uploads/');
}

void _showFullScreenImage(
  BuildContext context,
  String? imageUrl, {
  String? localFilePath,
}) {
  final size = MediaQuery.of(context).size;
  showDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierColor: Colors.black87,
    builder: (ctx) => Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: EdgeInsets.zero,
      child: Stack(
        children: [
          // Tap outside the image to dismiss
          GestureDetector(
            onTap: () => Navigator.of(ctx).pop(),
            child: const SizedBox.expand(),
          ),
          Center(
            child: InteractiveViewer(
              maxScale: 4,
              child: AuthenticatedNetworkImage(
                url: imageUrl ?? '',
                localFilePath: localFilePath,
                width: size.width,
                height: size.height * 0.85,
                fit: BoxFit.contain,
              ),
            ),
          ),
          Positioned(
            top: MediaQuery.of(ctx).padding.top + 4,
            right: 4,
            child: IconButton(
              onPressed: () => Navigator.of(ctx).pop(),
              icon: const Icon(Icons.close, color: Colors.white, size: 28),
              style: IconButton.styleFrom(backgroundColor: Colors.black38),
            ),
          ),
        ],
      ),
    ),
  );
}

// ---------------------------------------------------------------------------
// Message body part types
// ---------------------------------------------------------------------------

sealed class _MessagePart {}

class _TextPart extends _MessagePart {
  final String text;
  _TextPart(this.text);
}

class _PhonePart extends _MessagePart {
  final String display;
  final String phone;
  _PhonePart({required this.display, required this.phone});
}

class _ImagePart extends _MessagePart {
  final String url;
  _ImagePart(this.url);
}

class _FilePart extends _MessagePart {
  final String url;
  _FilePart(this.url);
}

class _LinkPart extends _MessagePart {
  final String url;
  _LinkPart(this.url);
}

class _LocationPart extends _MessagePart {
  final String url;
  _LocationPart(this.url);
}

// ---------------------------------------------------------------------------
// Message body parser functions
// ---------------------------------------------------------------------------

/// Normalises a raw URL extracted from a message body.
String _normalizeMessageUrl(String url) {
  var value = url.trim();
  if (value.isEmpty) return '';

  // geo: URI → convert to Google Maps web URL for cross-platform support.
  if (RegExp(r'^geo:', caseSensitive: false).hasMatch(value)) {
    final coords = value.substring(4).split(',');
    if (coords.length >= 2) {
      final lat = coords[0].trim().split(';').first;
      final lon = coords[1].trim().split(';').first;
      return 'https://www.google.com/maps?q=$lat,$lon';
    }
    return value;
  }

  if (RegExp(r'^www\.', caseSensitive: false).hasMatch(value)) {
    value = 'https://$value';
  } else if (RegExp(
    r'^/?(?:notify/)?uploads/',
    caseSensitive: false,
  ).hasMatch(value)) {
    value = value.startsWith('/') ? value : '/$value';
  }

  // Strip trailing slash after a known file extension (e.g. ".pdf/").
  value = value.replaceAllMapped(
    RegExp(
      r'(\.(?:pdf|doc|docx|xls|xlsx|ppt|pptx|txt|csv|zip|rar|7z|jpeg|jpg|png|gif|webp))/(?=$|[?#])',
      caseSensitive: false,
    ),
    (m) => m.group(1)!,
  );

  return value;
}

bool _isImageUrl(String url) => RegExp(
  r'\.(jpeg|jpg|png|gif|webp)(\?|$)',
  caseSensitive: false,
).hasMatch(url);

bool _isImagePath(String? path) {
  if (path == null || path.isEmpty) return false;
  return _isImageUrl(path);
}

bool _isFileUrl(String url) =>
    RegExp(r'\.(pdf|doc|docx)(\?|$)', caseSensitive: false).hasMatch(url);

bool _isLocationUrl(String url) {
  final lower = url.toLowerCase();
  return lower.contains('maps.google.com') ||
      lower.contains('google.com/maps') ||
      lower.contains('maps.app.goo.gl') ||
      lower.startsWith('geo:');
}

/// Strips trailing punctuation characters from a URL.
({String cleanUrl, String trailingText}) _stripTrailingPunctuationUrl(
  String url,
) {
  var clean = url;
  var trailing = '';
  while (clean.isNotEmpty && '),.!?;:'.contains(clean[clean.length - 1])) {
    trailing = '${clean[clean.length - 1]}$trailing';
    clean = clean.substring(0, clean.length - 1);
  }
  return (cleanUrl: clean, trailingText: trailing);
}

/// Strips trailing punctuation characters from a phone number.
({String cleanPhone, String trailingText}) _stripTrailingPhonePunctuation(
  String phone,
) {
  var clean = phone;
  var trailing = '';
  while (clean.isNotEmpty && '),.!?;:'.contains(clean[clean.length - 1])) {
    trailing = '${clean[clean.length - 1]}$trailing';
    clean = clean.substring(0, clean.length - 1);
  }
  return (cleanPhone: clean, trailingText: trailing);
}

/// Validates and normalises a phone number for use with tel: URIs.
/// Returns an empty string if [value] is not a recognised Israeli number.
String _normalizePhoneForAction(String value) {
  final src = value.trim().replaceAll(RegExp(r'\s+'), '');
  if (src.isEmpty) return '';
  if (RegExp(r'^05\d{8}$').hasMatch(src)) return src;
  if (RegExp(r'^\+9725\d{8}$').hasMatch(src)) return src;
  if (RegExp(r'^\+97205\d{8}$').hasMatch(src)) return src;
  return '';
}

/// Appends [_TextPart], [_PhonePart], and [_LocationPart] items derived from
/// plain text that contains no URL tokens.
///
/// Mirrors Angular's `appendTextAndPhoneParts` with the addition of GPS
/// coordinate detection (requires at least 4 decimal digits to avoid false positives).
void _appendTextAndPhoneParts(List<_MessagePart> parts, String text) {
  if (text.isEmpty) return;

  // Combined regex: group 1 = GPS coords, group 0 (no group 1) = phone.
  // Coordinate pattern requires at least 4 decimal digits to avoid false positives.
  final combined = RegExp(
    r'(-?\d{1,2}\.\d{4,}\s*,\s*-?\d{1,3}\.\d{4,})|(?:\+97205\d{8}|\+9725\d{8}|05\d{8})',
  );

  int lastIndex = 0;
  for (final match in combined.allMatches(text)) {
    final start = match.start;
    final rawMatch = match.group(0)!;

    if (start > lastIndex) {
      parts.add(_TextPart(text.substring(lastIndex, start)));
    }

    if (match.group(1) != null) {
      // GPS coordinate pair — convert to Google Maps URL.
      final subParts = rawMatch.split(RegExp(r'\s*,\s*'));
      if (subParts.length >= 2) {
        parts.add(
          _LocationPart(
            'https://www.google.com/maps?q=${subParts[0].trim()},${subParts[1].trim()}',
          ),
        );
      } else {
        parts.add(_TextPart(rawMatch));
      }
    } else {
      // Phone number — validate word boundaries and normalise.
      final prevChar = start > 0 ? text[start - 1] : '';
      final nextChar = start + rawMatch.length < text.length
          ? text[start + rawMatch.length]
          : '';
      final validBefore =
          prevChar.isEmpty || !RegExp(r'[0-9+]').hasMatch(prevChar);
      final validAfter =
          nextChar.isEmpty || !RegExp(r'[0-9]').hasMatch(nextChar);

      if (!validBefore || !validAfter) {
        parts.add(_TextPart(rawMatch));
        lastIndex = start + rawMatch.length;
        continue;
      }

      final (:cleanPhone, :trailingText) = _stripTrailingPhonePunctuation(
        rawMatch,
      );
      final normalized = _normalizePhoneForAction(cleanPhone);
      if (normalized.isNotEmpty) {
        parts.add(_PhonePart(display: cleanPhone, phone: normalized));
      } else {
        parts.add(_TextPart(cleanPhone));
      }
      if (trailingText.isNotEmpty) {
        parts.add(_TextPart(trailingText));
      }
    }

    lastIndex = start + rawMatch.length;
  }

  if (lastIndex < text.length) {
    parts.add(_TextPart(text.substring(lastIndex)));
  }
}

/// Parses [body] into a list of typed render parts.
///
/// Mirrors the Angular `parseMessageBody` logic with the addition of
/// `geo:` URI and bare GPS-coordinate support.
List<_MessagePart> _parseMessageBody(String body) {
  final value = body.trim();
  if (value.isEmpty) return [];

  final urlRegex = RegExp(
    '(https?://[^\\s<>"\']+|/?(?:notify/)?uploads/[^\\s<>"\']+|www\\.[^\\s<>"\']+|geo:[^\\s<>"\']+)',
    caseSensitive: false,
  );

  final parts = <_MessagePart>[];
  int lastIndex = 0;

  for (final match in urlRegex.allMatches(value)) {
    final start = match.start;
    final rawMatch = match.group(0)!;

    if (start > lastIndex) {
      _appendTextAndPhoneParts(parts, value.substring(lastIndex, start));
    }

    final (:cleanUrl, :trailingText) = _stripTrailingPunctuationUrl(rawMatch);
    final normalizedUrl = _normalizeMessageUrl(cleanUrl);

    if (_isImageUrl(normalizedUrl)) {
      parts.add(_ImagePart(normalizedUrl));
    } else if (_isLocationUrl(normalizedUrl)) {
      parts.add(_LocationPart(normalizedUrl));
    } else if (_isFileUrl(normalizedUrl)) {
      parts.add(_FilePart(normalizedUrl));
    } else {
      parts.add(_LinkPart(normalizedUrl));
    }

    if (trailingText.isNotEmpty) {
      _appendTextAndPhoneParts(parts, trailingText);
    }

    lastIndex = start + rawMatch.length;
  }

  if (lastIndex < value.length) {
    _appendTextAndPhoneParts(parts, value.substring(lastIndex));
  }

  if (parts.isEmpty) {
    _appendTextAndPhoneParts(parts, value);
  }

  return parts;
}

// ---------------------------------------------------------------------------
// Message Bubble
// ---------------------------------------------------------------------------

class _MessageBubble extends StatelessWidget {
  final ChatMessage message;
  final bool isGroup;
  final String? resolvedSenderLabel;
  final VoidCallback? onSenderTap;
  final String? searchQuery;
  final VoidCallback onReply;
  final void Function(String emoji) onReact;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;
  final VoidCallback onCopy;
  final VoidCallback onForward;

  const _MessageBubble({
    required this.message,
    required this.isGroup,
    this.resolvedSenderLabel,
    this.onSenderTap,
    this.searchQuery,
    required this.onReply,
    required this.onReact,
    this.onEdit,
    this.onDelete,
    required this.onCopy,
    required this.onForward,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isOutgoing = message.direction == MessageDirection.outgoing;
    final isDeleted = message.deletedAt != null;

    return GestureDetector(
      onLongPress: () => _showMessageActions(context),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          mainAxisAlignment: isOutgoing
              ? MainAxisAlignment.start
              : MainAxisAlignment.end,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            if (isOutgoing) const SizedBox(width: 8),
            Flexible(
              child: Container(
                constraints: BoxConstraints(
                  maxWidth: MediaQuery.of(context).size.width * 0.75,
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: isOutgoing
                      ? AppColors.outgoingBubble
                      : AppColors.incomingBubble,
                  // Flat bubbles: the incoming side is separated from the
                  // tonal chat backdrop by a hairline, never a drop shadow.
                  border: isOutgoing
                      ? null
                      : Border.all(color: AppColors.chatBubbleIncomingBorder),
                  borderRadius: BorderRadius.only(
                    topLeft: Radius.circular(isOutgoing ? 18 : 6),
                    topRight: const Radius.circular(18),
                    bottomLeft: const Radius.circular(18),
                    bottomRight: Radius.circular(isOutgoing ? 6 : 18),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Sender name (for groups). `resolvedSenderLabel`
                    // already incorporates the fallback through
                    // `message.senderDisplayName` and contact lookup.
                    if (isGroup &&
                        !isOutgoing &&
                        resolvedSenderLabel != null &&
                        resolvedSenderLabel!.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(4),
                          onTap: onSenderTap,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 2,
                              vertical: 1,
                            ),
                            child: Text(
                              resolvedSenderLabel!,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                                color: _getSenderColor(message.sender),
                              ),
                            ),
                          ),
                        ),
                      ),

                    // Reply reference
                    if (message.replyTo != null) _buildReplyReference(context),

                    // Forwarded indicator
                    if (message.forwarded)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.forward,
                              size: 14,
                              color: theme.colorScheme.onSurface.withAlpha(
                                (255 * 0.5).round(),
                              ),
                            ),
                            const SizedBox(width: 4),
                            Text(
                              'הועבר',
                              style: theme.textTheme.bodySmall?.copyWith(
                                fontStyle: FontStyle.italic,
                                color: theme.colorScheme.onSurface.withAlpha(
                                  (255 * 0.5).round(),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),

                    // Image
                    if (!isDeleted &&
                        (message.imageUrl != null ||
                            _isImagePath(message.localFilePath)))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: _ImageAttachmentCard(
                          url: message.imageUrl,
                          localFilePath: message.localFilePath,
                        ),
                      ),

                    // File attachment
                    if (!isDeleted &&
                        (message.fileUrl != null ||
                            (message.localFilePath != null &&
                                !_isImagePath(message.localFilePath))))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: _FileAttachmentButton(
                          url: message.fileUrl ?? message.localFilePath!,
                          localFilePath: message.localFilePath,
                        ),
                      ),

                    // Message body
                    if (isDeleted)
                      Text(
                        '🗑️ הודעה זו נמחקה',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontStyle: FontStyle.italic,
                          color: theme.colorScheme.onSurface.withAlpha(
                            (255 * 0.5).round(),
                          ),
                        ),
                      )
                    else
                      _MessageBody(
                        body: message.body,
                        theme: theme,
                        searchQuery: searchQuery,
                      ),

                    const SizedBox(height: 4),

                    // Timestamp, edited, and status
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          DateFormat.Hm('he').format(
                            DateTime.fromMillisecondsSinceEpoch(
                              message.timestamp,
                            ),
                          ),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurface.withAlpha(
                              (255 * 0.5).round(),
                            ),
                          ),
                        ),
                        if (message.editedAt != null) ...[
                          const SizedBox(width: 4),
                          Text(
                            '(נערך)',
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontStyle: FontStyle.italic,
                              color: theme.colorScheme.onSurface.withAlpha(
                                (255 * 0.5).round(),
                              ),
                            ),
                          ),
                        ],
                        if (isOutgoing) ...[
                          const SizedBox(width: 4),
                          _buildStatusIcon(message.deliveryStatus),
                        ],
                      ],
                    ),

                    // Reactions
                    if (message.reactions != null &&
                        message.reactions!.isNotEmpty)
                      _buildReactions(context),
                  ],
                ),
              ),
            ),
            if (!isOutgoing) const SizedBox(width: 8),
          ],
        ),
      ),
    );
  }

  Widget _buildReplyReference(BuildContext context) {
    final replyTo = message.replyTo!;
    final theme = Theme.of(context);

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withAlpha(
          (255 * 0.5).round(),
        ),
        borderRadius: BorderRadius.circular(8),
        border: const Border(
          right: const BorderSide(color: AppColors.primary, width: 3),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            replyTo.senderDisplayName ?? replyTo.sender,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: AppColors.primary,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            replyTo.imageUrl != null
                ? '📷 תמונה'
                : (replyTo.body ?? '').length > 50
                ? '${replyTo.body!.substring(0, 50)}...'
                : (replyTo.body ?? ''),
            style: theme.textTheme.bodySmall,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }

  Widget _buildStatusIcon(DeliveryStatus status) {
    IconData icon;
    Color color;

    switch (status) {
      case DeliveryStatus.pending:
        icon = Icons.schedule;
        color = Colors.grey;
        break;
      case DeliveryStatus.sent:
      case DeliveryStatus.queued:
        icon = Icons.check;
        color = Colors.grey;
        break;
      case DeliveryStatus.delivered:
        icon = Icons.done_all;
        color = Colors.grey;
        break;
      case DeliveryStatus.read:
        icon = Icons.done_all;
        color = AppColors.primary;
        break;
      case DeliveryStatus.failed:
        icon = Icons.error_outline;
        color = Colors.red;
        break;
    }

    return Icon(icon, size: 14, color: color);
  }

  Widget _buildReactions(BuildContext context) {
    final reactions = message.reactions!;
    final reactionCounts = <String, int>{};

    for (final reaction in reactions) {
      reactionCounts[reaction.emoji] =
          (reactionCounts[reaction.emoji] ?? 0) + 1;
    }

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Wrap(
        spacing: 4,
        runSpacing: 4,
        children: reactionCounts.entries.map((entry) {
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              '${entry.key} ${entry.value}',
              style: const TextStyle(fontSize: 12),
            ),
          );
        }).toList(),
      ),
    );
  }

  Color _getSenderColor(String sender) {
    // Generate consistent color based on sender name
    final hash = sender.hashCode;
    final colors = [
      Colors.blue,
      Colors.green,
      Colors.orange,
      Colors.purple,
      Colors.teal,
      Colors.pink,
      Colors.indigo,
      Colors.amber,
    ];
    return colors[hash.abs() % colors.length];
  }

  void _showMessageActions(BuildContext context) {
    showModalBottomSheet(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.reply),
              title: const Text('הגב'),
              onTap: () {
                Navigator.of(context).pop();
                onReply();
              },
            ),
            ListTile(
              leading: const Icon(Icons.emoji_emotions_outlined),
              title: const Text('הגב באימוג\'י'),
              onTap: () {
                Navigator.of(context).pop();
                _showEmojiPicker(context);
              },
            ),
            ListTile(
              leading: const Icon(Icons.copy),
              title: const Text('העתק'),
              onTap: () {
                Navigator.of(context).pop();
                onCopy();
              },
            ),
            ListTile(
              leading: const Icon(Icons.forward),
              title: const Text('העבר'),
              onTap: () {
                Navigator.of(context).pop();
                onForward();
              },
            ),
            if (onEdit != null)
              ListTile(
                leading: const Icon(Icons.edit),
                title: const Text('ערוך'),
                onTap: () {
                  Navigator.of(context).pop();
                  onEdit!();
                },
              ),
            if (onDelete != null)
              ListTile(
                leading: Icon(
                  Icons.delete,
                  color: Theme.of(context).colorScheme.error,
                ),
                title: Text(
                  'מחק',
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
                onTap: () {
                  Navigator.of(context).pop();
                  onDelete!();
                },
              ),
            if (message.deletedAt == null &&
                message.fileUrl != null &&
                !_isSaveBlockedUrl(message.fileUrl!))
              ListTile(
                leading: const Icon(Icons.download),
                title: const Text('שמור במכשיר'),
                onTap: () {
                  Navigator.of(context).pop();
                  _saveFileToDevice(
                    context,
                    message.fileUrl!,
                    openAfterSave: false,
                  );
                },
              ),
          ],
        ),
      ),
    );
  }

  void _showEmojiPicker(BuildContext context) {
    final commonEmojis = ['👍', '❤️', '😂', '😮', '😢', '🙏', '🔥', '👏'];

    showModalBottomSheet(
      context: context,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Wrap(
            spacing: 16,
            runSpacing: 16,
            alignment: WrapAlignment.center,
            children: commonEmojis.map((emoji) {
              return InkWell(
                onTap: () {
                  Navigator.of(context).pop();
                  onReact(emoji);
                },
                child: Text(emoji, style: const TextStyle(fontSize: 32)),
              );
            }).toList(),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Reply Preview
// ---------------------------------------------------------------------------

class _ReplyPreview extends StatelessWidget {
  final MessageReference replyTo;
  final VoidCallback onCancel;

  const _ReplyPreview({required this.replyTo, required this.onCancel});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        border: Border(top: BorderSide(color: theme.dividerColor)),
      ),
      child: Row(
        children: [
          Container(width: 3, height: 40, color: AppColors.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'מגיב ל: ${replyTo.senderDisplayName ?? replyTo.sender}',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: AppColors.primary,
                  ),
                ),
                Text(
                  replyTo.body ?? '📷 תמונה',
                  style: theme.textTheme.bodySmall,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.close, size: 20),
            onPressed: onCancel,
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Edit Preview
// ---------------------------------------------------------------------------

class _EditPreview extends StatelessWidget {
  final ChatMessage message;
  final VoidCallback onCancel;

  const _EditPreview({required this.message, required this.onCancel});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        border: Border(top: BorderSide(color: theme.dividerColor)),
      ),
      child: Row(
        children: [
          const Icon(Icons.edit, size: 20, color: AppColors.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'עריכת הודעה',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: AppColors.primary,
                  ),
                ),
                Text(
                  message.body ?? '',
                  style: theme.textTheme.bodySmall,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.close, size: 20),
            onPressed: onCancel,
          ),
        ],
      ),
    );
  }
}

/// Shows a "…is typing" bubble below the message list.
/// Only visible when another user in this chat is actively typing.
class _TypingIndicatorRow extends ConsumerWidget {
  final String chatId;

  const _TypingIndicatorRow({required this.chatId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final typingSet = ref.watch(
      chatStoreProvider.select((s) => s.typingByChatId[chatId] ?? const <String>{}),
    );
    if (typingSet.isEmpty) return const SizedBox.shrink();
    final state = ref.read(chatStoreProvider);

    // Resolve display names for the typing users.
    String label;
    if (typingSet.length == 1) {
      final username = typingSet.first;
      final displayName = state.contacts[username]?.displayName ?? username;
      label = '$displayName מקליד/ה...';
    } else {
      label = 'כמה אנשים מקלידים...';
    }

    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Row(
        children: [
          // Animated three-dot indicator
          const _DotsAnimation(),
          const SizedBox(width: 8),
          Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(
              fontStyle: FontStyle.italic,
              color: theme.colorScheme.onSurface.withAlpha((255 * 0.6).round()),
            ),
          ),
        ],
      ),
    );
  }
}

/// Three animated dots used as the typing indicator.
class _DotsAnimation extends StatefulWidget {
  const _DotsAnimation();

  @override
  State<_DotsAnimation> createState() => _DotsAnimationState();
}

class _DotsAnimationState extends State<_DotsAnimation>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    )..repeat();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.onSurface
        .withAlpha((255 * 0.5).round());
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (_, __) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: List.generate(3, (i) {
            final delay = i / 3;
            final phase = ((_ctrl.value - delay) % 1.0 + 1.0) % 1.0;
            final scale =
                0.6 + 0.4 * (phase < 0.5 ? phase * 2 : (1 - phase) * 2);
            return Container(
              margin: const EdgeInsets.symmetric(horizontal: 2),
              width: 6,
              height: 6,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              transform: Matrix4.identity()..scale(scale),
            );
          }),
        );
      },
    );
  }
}

class _MessageBody extends StatelessWidget {
  final String? body;
  final ThemeData theme;
  final String? searchQuery;

  const _MessageBody({
    required this.body,
    required this.theme,
    this.searchQuery,
  });

  /// Builds a [TextSpan] with search-term highlights applied to [text].
  InlineSpan _buildHighlightedSpan(String text, TextStyle base) {
    final q = searchQuery;
    if (q == null || q.isEmpty) return TextSpan(text: text, style: base);

    final lower = text.toLowerCase();
    final spans = <InlineSpan>[];
    int start = 0;
    int idx;
    while ((idx = lower.indexOf(q, start)) != -1) {
      if (idx > start) {
        spans.add(TextSpan(text: text.substring(start, idx), style: base));
      }
      spans.add(
        TextSpan(
          text: text.substring(idx, idx + q.length),
          style: base.copyWith(
            backgroundColor: Colors.yellow.shade600,
            color: Colors.black,
            fontWeight: FontWeight.bold,
          ),
        ),
      );
      start = idx + q.length;
    }
    if (start < text.length) {
      spans.add(TextSpan(text: text.substring(start), style: base));
    }
    return TextSpan(children: spans);
  }

  @override
  Widget build(BuildContext context) {
    final base = theme.textTheme.bodyMedium ?? const TextStyle();
    final parts = _parseMessageBody(body ?? '');

    if (parts.isEmpty) return const SizedBox.shrink();

    // Group consecutive inline parts (text / phone) into RichText blocks;
    // non-inline parts (image, file, link, location) become their own widgets.
    final widgets = <Widget>[];
    final inlineSpans = <InlineSpan>[];

    void flushInline() {
      if (inlineSpans.isNotEmpty) {
        widgets.add(RichText(text: TextSpan(children: List.of(inlineSpans))));
        inlineSpans.clear();
      }
    }

    for (final part in parts) {
      switch (part) {
        case _TextPart(:final text):
          inlineSpans.add(_buildHighlightedSpan(text, base));
        case _PhonePart(:final display, :final phone):
          inlineSpans.add(
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: _PhoneButton(display: display, phone: phone),
            ),
          );
        case _ImagePart(:final url):
          flushInline();
          widgets.add(
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: _ImageAttachmentCard(url: url),
            ),
          );
        case _FilePart(:final url):
          flushInline();
          widgets.add(
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: _FileAttachmentButton(url: resolveToAbsoluteUrl(url)),
            ),
          );
        case _LinkPart(:final url):
          flushInline();
          widgets.add(
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: _LinkButton(url: resolveToAbsoluteUrl(url)),
            ),
          );
        case _LocationPart(:final url):
          flushInline();
          widgets.add(
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: _LocationButton(url: url),
            ),
          );
      }
    }

    flushInline();

    if (widgets.length == 1) return widgets.first;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: widgets,
    );
  }
}

/// A tappable button that opens a Google Maps URL.
class _LocationButton extends StatelessWidget {
  final String url;

  const _LocationButton({required this.url});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () async {
        final uri = Uri.tryParse(url);
        if (uri != null) {
          try {
            await launchUrl(uri, mode: LaunchMode.externalApplication);
          } catch (_) {}
        }
      },
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: AppColors.primary.withAlpha((255 * 0.1).round()),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: AppColors.primary.withAlpha((255 * 0.3).round()),
          ),
        ),
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.location_on, color: AppColors.primary, size: 20),
            SizedBox(width: 6),
            const Text(
              'המיקום שלי',
              style: const TextStyle(
                color: AppColors.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A styled image attachment card that mirrors the AI-agent attachment look.
class _ImageAttachmentCard extends StatelessWidget {
  final String? url;
  final String? localFilePath;

  const _ImageAttachmentCard({this.url, this.localFilePath});

  static const Color _imageFileColor = Color(0xFF00897B);

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: _imageFileColor.withAlpha(40)),
      ),
      child: InkWell(
        onTap: (url != null || localFilePath != null)
            ? () => _showFullScreenImage(
                  context,
                  url,
                  localFilePath: localFilePath,
                )
            : null,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: AuthenticatedNetworkImage(
                  url: url ?? '',
                  localFilePath: localFilePath,
                  width: 200,
                  height: 150,
                ),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Container(
                    width: 26,
                    height: 26,
                    decoration: BoxDecoration(
                      color: _imageFileColor.withAlpha(15),
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: const Icon(
                      Icons.image_rounded,
                      size: 16,
                      color: _imageFileColor,
                    ),
                  ),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'תמונה',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: _imageFileColor,
                      ),
                    ),
                  ),
                  Icon(
                    Icons.open_in_new_rounded,
                    size: 17,
                    color: Colors.grey.shade400,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FileAttachmentButton extends StatelessWidget {
  final String url;
  final String? localFilePath;

  const _FileAttachmentButton({required this.url, this.localFilePath});

  bool get _isPdf => url.toLowerCase().contains('.pdf');

  String get _fileName {
    try {
      final path = Uri.parse(url).pathSegments.last;
      return Uri.decodeComponent(path);
    } catch (_) {
      return 'קובץ מצורף';
    }
  }

  @override
  Widget build(BuildContext context) {
    final icon = _isPdf ? Icons.picture_as_pdf : Icons.attach_file;
    final iconColor = _isPdf ? const Color(0xFFE53935) : AppColors.primary;
    final bgColor = iconColor.withAlpha(15);

    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: iconColor.withAlpha(40)),
      ),
      child: InkWell(
        onTap: () async {
          if (localFilePath != null && localFilePath!.isNotEmpty) {
            final result = await OpenFilex.open(localFilePath!);
            if (result.type != ResultType.done) {
              showTopToast(context, 'שגיאה בפתיחת הקובץ');
            }
            return;
          }
          if (_isAuthenticatedUploadUrl(url)) {
            final opened = await openAuthenticatedFileExternally(context, url);
            if (!opened) {
              showTopToast(context, 'שגיאה בפתיחת הקובץ');
            }
            return;
          }
          final uri = Uri.tryParse(url);
          if (uri != null) {
            try {
              await launchUrl(uri, mode: LaunchMode.externalApplication);
            } catch (_) {}
          }
        },
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.only(
            left: 12,
            right: 8,
            top: 10,
            bottom: 10,
          ),
          child: Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: bgColor,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, color: iconColor, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _fileName,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _isPdf ? 'מסמך PDF' : 'קובץ',
                      style: TextStyle(fontSize: 11, color: iconColor),
                    ),
                  ],
                ),
              ),
              IconButton(
                padding: const EdgeInsets.all(4),
                constraints: const BoxConstraints(),
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.download, color: iconColor, size: 18),
                tooltip: 'שמור במכשיר',
                onPressed: () =>
                    _saveFileToDevice(context, url, openAfterSave: false),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Phone button (inline in message body)
// ---------------------------------------------------------------------------

/// A compact tappable widget that represents a phone number in the message body.
/// Tapping shows a bottom sheet with "copy" and "call" actions, mirroring the
/// Angular `openPhoneActions` flow.
class _PhoneButton extends StatelessWidget {
  final String display;
  final String phone;

  const _PhoneButton({required this.display, required this.phone});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () => _showPhoneActions(context),
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: AppColors.primary.withAlpha((255 * 0.1).round()),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: AppColors.primary.withAlpha((255 * 0.3).round()),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.phone, size: 14, color: AppColors.primary),
            const SizedBox(width: 4),
            Text(
              display,
              style: const TextStyle(
                color: AppColors.primary,
                fontWeight: FontWeight.w600,
                fontSize: 13,
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showPhoneActions(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                display,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
                textDirection: ui.TextDirection.ltr,
              ),
            ),
            ListTile(
              leading: const Icon(Icons.copy),
              title: const Text('העתק מספר'),
              onTap: () async {
                Navigator.of(ctx).pop();
                await Clipboard.setData(ClipboardData(text: phone));
              },
            ),
            ListTile(
              leading: const Icon(Icons.phone, color: AppColors.primary),
              title: const Text(
                'חייג עכשיו',
                style: const TextStyle(color: AppColors.primary),
              ),
              onTap: () async {
                Navigator.of(ctx).pop();
                final uri = Uri(scheme: 'tel', path: phone);
                try {
                  await launchUrl(uri);
                } catch (_) {}
              },
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Link button (inline in message body)
// ---------------------------------------------------------------------------

/// A tappable button that opens a generic URL in an external application,
/// mirroring Angular's `link` part rendering.
class _LinkButton extends StatelessWidget {
  final String url;

  const _LinkButton({required this.url});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () async {
        // An image whose extension isn't recognised by `_isImageUrl` (HEIC,
        // BMP, …) is parsed as a plain link rather than an inline image.
        // Opening it externally would write it to disk, so route it to the
        // in-app viewer instead.
        if (_isSaveBlockedUrl(url)) {
          _showFullScreenImage(context, url);
          return;
        }
        if (_isAuthenticatedUploadUrl(url)) {
          final opened = await openAuthenticatedFileExternally(context, url);
          if (!opened) {
            showTopToast(context, 'שגיאה בפתיחת הקובץ');
          }
          return;
        }
        final uri = Uri.tryParse(url);
        if (uri != null) {
          try {
            await launchUrl(uri, mode: LaunchMode.externalApplication);
          } catch (_) {}
        }
      },
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: AppColors.primary.withAlpha((255 * 0.1).round()),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: AppColors.primary.withAlpha((255 * 0.3).round()),
          ),
        ),
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.link, color: AppColors.primary, size: 20),
            SizedBox(width: 6),
            const Flexible(
              child: const Text(
                'לחץ כאן לפתיחת קובץ/קישור',
                style: const TextStyle(
                  color: AppColors.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Forward contact picker
// ---------------------------------------------------------------------------

class _ForwardContactPicker extends StatefulWidget {
  final List<Contact> contacts;
  final void Function(Contact contact) onContactSelected;

  const _ForwardContactPicker({
    required this.contacts,
    required this.onContactSelected,
  });

  @override
  State<_ForwardContactPicker> createState() => _ForwardContactPickerState();
}

class _ForwardContactPickerState extends State<_ForwardContactPicker> {
  String _query = '';

  List<Contact> get _filtered {
    if (_query.isEmpty) return widget.contacts;
    final q = _query.toLowerCase();
    return widget.contacts
        .where(
          (c) =>
              c.displayName.toLowerCase().contains(q) ||
              c.username.toLowerCase().contains(q),
        )
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _filtered;
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
      maxChildSize: 0.9,
      minChildSize: 0.4,
      builder: (_, scrollController) => Column(
        children: [
          const SizedBox(height: 12),
          Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: Colors.grey[400],
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(height: 12),
          const Text(
            'העבר הודעה',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            textDirection: ui.TextDirection.rtl,
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              autofocus: false,
              textDirection: ui.TextDirection.rtl,
              decoration: const InputDecoration(
                hintText: 'חפש איש קשר...',
                prefixIcon: Icon(Icons.search),
                border: OutlineInputBorder(),
                isDense: true,
                contentPadding: EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: filtered.isEmpty
                ? const Center(child: Text('לא נמצאו אנשי קשר'))
                : ListView.builder(
                    controller: scrollController,
                    itemCount: filtered.length,
                    itemBuilder: (_, i) {
                      final contact = filtered[i];
                      return ListTile(
                        leading: CircleAvatar(
                          child: Text(
                            contact.displayName.isNotEmpty
                                ? contact.displayName[0].toUpperCase()
                                : '?',
                          ),
                        ),
                        title: Text(
                          contact.displayName,
                          textDirection: ui.TextDirection.rtl,
                        ),
                        subtitle: contact.info != null
                            ? Text(
                                contact.info!,
                                textDirection: ui.TextDirection.rtl,
                              )
                            : null,
                        onTap: () => widget.onContactSelected(contact),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
