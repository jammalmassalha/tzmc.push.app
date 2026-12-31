/// Chat shell screen - main chat interface.
///
/// This is the main screen shown after authentication,
/// containing the chat list, message view, and navigation.
library;

import 'dart:async';
import 'dart:developer' as developer;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/config/environment.dart';
import '../../../core/api/chat_api_service.dart';
import '../../../core/models/helpdesk_models.dart';
import '../../../core/navigation/root_navigator.dart';
import '../../../core/realtime/realtime_transport_service.dart';
import '../../../core/services/accessibility_service.dart';
import '../../../core/services/chat_store_service.dart';
import '../../../core/services/outbox_telemetry.dart';
import '../../../core/services/push_notification_service.dart';
import '../../auth/presentation/auth_state.dart';
import '../../analytics_dashboard/data/dashboard_data.dart';
import '../../helpdesk/presentation/helpdesk_screen.dart';
import '../../password_reset/data/password_reset_demo.dart';
import '../../password_reset/presentation/password_reset_bot_screen.dart';
import '../../shuttle/presentation/shuttle_screen.dart';
import '../../admin/presentation/admin_groups_screen.dart';
import '../../admin/presentation/admin_secretaries_screen.dart';
import '../../accreditation_agent/presentation/accreditation_agent_screen.dart';
import '../../it_helpdesk_agent/presentation/it_helpdesk_agent_screen.dart';
import '../../scanner/scanner_models.dart';
import '../../scanner/scanner_screen.dart';
import '../../../core/utils/toast_utils.dart';
import '../../../shared/theme/app_theme.dart';
import 'chat_list_screen.dart';
import 'create_group_dialog.dart';
import 'message_screen.dart';
import 'new_chat_dialog.dart';

/// How often the account's approval status is re-checked while the app is open.
/// Kept modest because many users can share one IP against the server's limit.
const Duration _kStatusPollInterval = Duration(seconds: 60);

/// Main tab enumeration
enum MainTab {
  adminDashboard,
  chats,
  groups,
  shuttle,
  helpdesk,
  ticketManager,
  passwordReset,
  accessibility,
  settings,
  adminGroups
}

/// Super-admin users who have access to the Admin Groups management tab.
/// This is a separate permission from helpdesk ticket manager access.
const List<String> _kSuperAdminUsers = ['0546799693'];
final Set<String> _kSuperAdminUsersNormalized =
    _kSuperAdminUsers.map((value) => value.trim().toLowerCase()).toSet();

final RegExp _kShuttlePhoneRegex = RegExp(r'05\d{8}');
const double _kDesktopShellBreakpoint = 1100;

/// Chat shell screen widget
class ChatShellScreen extends ConsumerStatefulWidget {
  /// Optional path to navigate to on first render (e.g. `/helpdesk`).
  final String? initialPath;

  const ChatShellScreen({super.key, this.initialPath});

  @override
  ConsumerState<ChatShellScreen> createState() => _ChatShellScreenState();
}

class _ChatShellScreenState extends ConsumerState<ChatShellScreen>
    with WidgetsBindingObserver {
  MainTab _currentTab = MainTab.chats;
  late final PageController _pageController;
  bool _canAccessShuttle = false;
  bool _canAccessTicketManager = false;
  bool _canAccessItHelpdeskAgent = false;
  bool _canAccessAdminGroups = false;
  late bool _isDefaultLandingRequest;
  Timer? _statusPoll;
  List<MainTab> _visibleTabs = [
    MainTab.adminDashboard,
    MainTab.chats,
    MainTab.groups,
    MainTab.helpdesk,
    // Always show password reset - demo mode only affects submission behavior
    MainTab.passwordReset,
  ];

  List<MainTab> get _navigationTabs =>
      _visibleTabs
          .where((tab) =>
              tab != MainTab.accessibility && tab != MainTab.adminGroups)
          .toList();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final initialPath = AppRoutes.normalizePath(widget.initialPath);
    _isDefaultLandingRequest =
        initialPath == AppRoutes.home || initialPath == AppRoutes.chatList;
    _currentTab = _isDefaultLandingRequest &&
            !ref.read(isUserRestrictedProvider)
        ? MainTab.adminDashboard
        : _tabForPath(widget.initialPath);
    // Start the PageView at the correct tab immediately so there is no
    // visible flash of the chats page while _refreshTabPermissions() completes
    // its async shuttle-employees HTTP call.
    if (ref.read(isUserRestrictedProvider)) {
      _recomputeVisibleTabs();
      _currentTab = MainTab.chats;
    }
    _statusPoll = Timer.periodic(
      _kStatusPollInterval,
      (_) => unawaited(_refreshAccountStatus()),
    );
    unawaited(_refreshAccountStatus());
    final startIndex = _visibleTabs.indexOf(_currentTab);
    _pageController = PageController(
      initialPage: startIndex < 0 ? 0 : startIndex,
    );
    _initializeServices();
    unawaited(_restoreCachedTabPermissions());
    unawaited(_refreshTabPermissions());
  }

  /// Re-evaluates the shell when the account's approval status changes.
  ///
  /// A user approved mid-session (Status 0 → 1) must get the full navigation
  /// immediately; the tab list computed while the account was still pending
  /// only contained the chats tab. A newly restricted user is moved back to
  /// the chat list, closing any module that is open on top of it.
  void _handleRestrictionChanged(bool isRestricted) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (isRestricted) {
        Navigator.of(context).popUntil((route) => route.isFirst);
        ref.read(chatStoreProvider.notifier).setCurrentChat(null);
      }
      unawaited(_refreshTabPermissions());
    });
  }

  Future<void> _refreshAccountStatus() async {
    try {
      final session = await ref
          .read(chatApiServiceProvider)
          .getSessionInfo(forceRefresh: true);
      if (!mounted || session == null) return;
      final bool isRestricted =
          session.isRestricted ?? ref.read<bool>(isUserRestrictedProvider);
      ref
          .read(authStateProvider.notifier)
          .updateUserRestrictedStatus(isRestricted, canViewAnalytics: session.canViewAnalytics ?? false);
      try {
        unawaited(ref.read(outboxTelemetryProvider).report());
      } catch (error) {
        debugPrint('[ANALYTICS] Outbox report could not start: $error');
      }
    } catch (_) {
      // Offline / transient failure — the next tick retries.
    }
  }

  /// Called when the app returns to the foreground.
  ///
  /// Pulls any messages that arrived while the app was backgrounded so the
  /// chat is up-to-date.  All pending notifications are cleared from the OS
  /// notification tray and the app-icon badge is reset to zero.
  /// PHASE 5: Multi-Trigger Sync Trigger #2 - App Lifecycle Observer
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
   if (state == AppLifecycleState.resumed) {
     unawaited(_handleAppResumed());
   }
  }

  /// Handle app resume (PHASE 5: Sync Trigger #2 - Lifecycle)
  ///
  /// This is the second sync trigger in the multi-trigger architecture.
  /// When the app returns to the foreground, we:
  /// 1. Reconnect the WebSocket/SSE in case it dropped while backgrounded
  /// 2. Call recoverMissedMessages(force: true) to sync messages from the server
  /// 3. Re-register the FCM token (in case push credentials expired)
  /// 4. Reset the app-icon badge
  ///
  /// See RELIABILITY_ARCHITECTURE.md and FLUTTER_IMPLEMENTATION_GUIDE.md for details.
  Future<void> _handleAppResumed() async {
   // Pull missed messages so the chat list reflects whatever arrived while
   // the app was backgrounded.
   final user = ref.read(currentUserProvider);
   if (user != null) {
     // Timers are suspended in the background, so check the status right away.
     unawaited(_refreshAccountStatus());

     // PHASE 5: Reconnect the realtime transport in case socket/SSE dropped while the
     // app was in the background. Auto-reconnect is disabled in socket.io so
     // we need to trigger it explicitly on every resume.
     ref.read(realtimeTransportServiceProvider).reconnectIfNeeded(user);

     try {
       // PHASE 5: Sync trigger - call full message recovery
       await ref
           .read(chatStoreProvider.notifier)
           .recoverMissedMessages(force: true);
     } catch (e, st) {
       debugPrint('[ChatShellScreen] recoverMissedMessages on resume failed: $e\n$st');
     }

      try {
        await ref
            .read(pushNotificationServiceProvider)
            .registerPendingTokenForUser();
      } catch (e, st) {
        debugPrint(
          '[ChatShellScreen] push token registration on resume failed: $e\n$st',
        );
      }

      // Reset the app-icon badge now that the user has opened the app.
      try {
        await ref.read(pushNotificationServiceProvider).resetBadge();
      } catch (e, st) {
        debugPrint('[ChatShellScreen] resetBadge on resume failed: $e\n$st');
      }
    }
  }

  void _initializeServices() {
    final user = ref.read(currentUserProvider);
    if (user == null) return;

    // Initialize realtime transport.
    final transport = ref.read(realtimeTransportServiceProvider);
    transport.connect(user, isNetworkReachable: () => true);

    // Kick off chat store initialization.
    unawaited(_initializeChatStore(user));

    // Initialize push notifications and request permission independently of
    // chat store init. ensurePermissionAndRegister() shows a Hebrew
    // rationale dialog before the OS / browser prompt, so wait one frame
    // to make sure [context] is mounted.
    unawaited(_initializePushNotifications());
  }

  /// Initializes the chat store and resets the app-icon badge.
  Future<void> _initializeChatStore(String user) async {
    try {
      await ref.read(chatStoreProvider.notifier).initialize(user);
      await ref.read(pushNotificationServiceProvider).completeLaunchRouting();
    } catch (e, st) {
      debugPrint('[ChatShellScreen] chatStore.initialize error: $e\n$st');
    }
    // Reset the app-icon badge on cold start now that the user is in the app.
    try {
      await ref.read(pushNotificationServiceProvider).resetBadge();
    } catch (e, st) {
      debugPrint('[ChatShellScreen] resetBadge on startup failed: $e\n$st');
    }
  }

  Future<void> _initializePushNotifications() async {
    try {
      await ref.read(pushNotificationServiceProvider).initialize();
    } catch (e) {
      debugPrint('[ChatShellScreen] pushNotificationService.initialize error: $e');
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final push = ref.read(pushNotificationServiceProvider);
      push.ensurePermissionAndRegister(context);
      // Replay any FCM token that was fetched before the auth user was
      // available (race on Android during cold-start / re-login).
      unawaited(push.registerPendingTokenForUser());
    });
  }

  @override
  void dispose() {
    _statusPoll?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final chatState = ref.watch(chatStoreProvider);
    ref.listen<bool>(isUserRestrictedProvider, (previous, next) {
      if (previous == next) return;
      _handleRestrictionChanged(next);
    });

    final isDesktopWeb =
        kIsWeb && MediaQuery.sizeOf(context).width >= _kDesktopShellBreakpoint;

    
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Stack(
        children: [
          isDesktopWeb
              ? _buildDesktopScaffold(chatState, _currentTab)
              : _buildMobileScaffold(_currentTab),

          // Full-sync progress overlay — mirrors Angular's sync-loader-backdrop.
          if (chatState.isSyncing)
            Positioned.fill(
              child: ColoredBox(
                color: Colors.black.withValues(alpha: 0.38),
                child: Center(
                  child: Container(
                    width: 300,
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.xl,
                      vertical: AppSpacing.xl,
                    ),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.surface,
                      borderRadius: AppRadius.lgAll,
                      border: Border.all(
                        color: Theme.of(context).colorScheme.outlineVariant,
                      ),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'מסנכרן הודעות...',
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        const SizedBox(height: AppSpacing.lg),
                        ClipRRect(
                          borderRadius: AppRadius.pillAll,
                          child: LinearProgressIndicator(
                            value: chatState.syncProgressPercent / 100,
                            minHeight: 6,
                          ),
                        ),
                        const SizedBox(height: AppSpacing.md),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Flexible(
                              child: Text(
                                chatState.syncProgressLabel,
                                style: Theme.of(context).textTheme.bodySmall,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            Text(
                              '${chatState.syncProgressPercent}%',
                              style: Theme.of(context).textTheme.labelMedium,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Scaffold _buildMobileScaffold(MainTab currentTab) {
    final theme = Theme.of(context);
    final navigationTabs = _navigationTabs;
    return Scaffold(
      appBar: _buildAppBar(currentTab),
      body: PageView(
        controller: _pageController,
        onPageChanged: (index) {
          if (index < 0 || index >= _visibleTabs.length) return;
          final nextTab = _visibleTabs[index];
          if (nextTab == _currentTab) return;
          _selectTab(nextTab);
        },
        children: _visibleTabs.map(_buildTabBody).toList(),
      ),
      // Flat M3 navigation bar: a hairline instead of a drop shadow marks
      // the boundary with the content above it.
      bottomNavigationBar: navigationTabs.length < 2
          ? null
          : DecoratedBox(
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(color: theme.colorScheme.outlineVariant),
                ),
              ),
              child: NavigationBar(
                selectedIndex: () {
                  final idx = navigationTabs.indexOf(currentTab);
                  return idx < 0 ? 0 : idx;
                }(),
                onDestinationSelected: (index) {
                  if (index < 0 || index >= navigationTabs.length) return;
                  _selectTab(navigationTabs[index]);
                },
                destinations: navigationTabs.map(_buildNavDestination).toList(),
              ),
            ),
    );
  }

  Scaffold _buildDesktopScaffold(ChatState chatState, MainTab currentTab) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: _buildAppBar(currentTab),
      // Flat desktop shell: edge-to-edge workspace, no floating card, no
      // rounded corners — panes are separated by hairline rules only.
      body: ColoredBox(
        color: theme.colorScheme.surface,
        child: Row(
          children: [
            if (_navigationTabs.length >= 2) ...[
              _buildDesktopNavigationRail(currentTab),
              Container(width: 1, color: theme.colorScheme.outlineVariant),
            ],
            Expanded(
              child: _isChatSplitTab(currentTab)
                  ? _buildDesktopChatLayout(chatState, currentTab)
                  : _buildDesktopContentCard(_buildTabBody(currentTab)),
            ),
          ],
        ),
      ),
    );
  }

  PreferredSizeWidget _buildAppBar(MainTab currentTab) {
    final isRestricted = ref.watch(isUserRestrictedProvider);
    return AppBar(
      title: Text(_getTabTitle(currentTab)),
      leading: (!isRestricted && (currentTab == MainTab.chats || currentTab == MainTab.groups))
          ? Padding(
              padding: const EdgeInsetsDirectional.only(start: 4),
              child: Semantics(
                button: true,
                label: currentTab == MainTab.groups
                    ? 'פתח אפשרויות ליצירת קבוצה חדשה'
                    : 'פתח אפשרויות להתחלת שיחה חדשה',
                child: IconButton(
                  tooltip: currentTab == MainTab.groups ? 'קבוצה חדשה' : 'שיחה חדשה',
                  onPressed: _handleNewChat,
                  icon: Icon(
                    currentTab == MainTab.groups
                        ? Icons.group_add_outlined
                        : Icons.add_comment_outlined,
                  ),
                ),
              ),
            )
          : null,
      actions: [
        Consumer(
          builder: (context, ref, _) {
            final transport = ref.watch(realtimeTransportServiceProvider);
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Tooltip(
                message: transport.transportLabel,
                child: Icon(
                  _getConnectionIcon(transport.transportMode),
                  size: 20,
                  color: _getConnectionColor(transport.transportMode),
                ),
              ),
            );
          },
        ),
        PopupMenuButton<String>(
          icon: const Icon(Icons.more_vert),
          onSelected: (value) {
            switch (value) {
              case 'logout':
                _handleLogout();
                break;
              case 'refresh':
                _handleRefresh();
                break;
              case 'fullsync':
                _handleFullSync();
                break;
              case 'scanner':
                _handleOpenScanner();
                break;
              case 'settings':
                _handleOpenSettings();
                break;
              case 'accessibility':
                _selectTab(MainTab.accessibility);
                break;
              case 'admin_groups':
                _selectTab(MainTab.adminGroups);
                break;
              case 'accreditation':
                _handleOpenAccreditationAgent();
                break;
              case 'secretaries_admin':
                _handleOpenSecretariesAdmin();
                break;
            }
          },
          itemBuilder: (context) => [
            const PopupMenuItem(
              value: 'refresh',
              child: Row(
                children: [
                  Icon(Icons.refresh, size: 20),
                  SizedBox(width: 12),
                  Text('רענון'),
                ],
              ),
            ),
            const PopupMenuItem(
              value: 'fullsync',
              child: Row(
                children: [
                  Icon(Icons.sync, size: 20),
                  SizedBox(width: 12),
                  Text('סנכרון הודעות'),
                ],
              ),
            ),
            if (!isRestricted)
              const PopupMenuItem(
                value: 'scanner',
                child: Row(
                  children: [
                    Icon(Icons.qr_code_scanner, size: 20),
                    SizedBox(width: 12),
                    Text('סריקת ברקוד וזיהוי טקסט'),
                  ],
                ),
              ),
            const PopupMenuItem(
              value: 'accessibility',
              child: Row(
                children: [
                  Icon(Icons.accessibility_new_outlined, size: 20),
                  SizedBox(width: 12),
                  Text('נגישות'),
                ],
              ),
            ),
            if (_canAccessAdminGroups && !isRestricted)
              const PopupMenuItem(
                value: 'admin_groups',
                child: Row(
                  children: [
                    Icon(Icons.admin_panel_settings_outlined, size: 20),
                    SizedBox(width: 12),
                    Text('ניהול קבוצות'),
                  ],
                ),
              ),
            const PopupMenuItem(
              value: 'settings',
              child: Row(
                children: [
                  Icon(Icons.settings_outlined, size: 20),
                  SizedBox(width: 12),
                  Text('הגדרות'),
                ],
              ),
            ),
            if (!isRestricted)
              const PopupMenuItem(
                value: 'accreditation',
                child: Row(
                  children: [
                    Icon(Icons.auto_awesome_outlined, size: 20),
                    SizedBox(width: 12),
                    Text('סוכן אקרדיטציה'),
                  ],
                ),
              ),
            if (_canAccessAdminGroups && !isRestricted)
              const PopupMenuItem(
                value: 'secretaries_admin',
                child: Row(
                  children: [
                    Icon(Icons.settings_phone, size: 20),
                    SizedBox(width: 12),
                    Text('ניהול מזכירות'),
                  ],
                ),
              ),
            const PopupMenuDivider(),
            PopupMenuItem(
              value: 'logout',
              child: Row(
                children: [
                  Icon(Icons.logout, size: 20, color: Theme.of(context).colorScheme.error),
                  const SizedBox(width: 12),
                  Text('התנתקות', style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildDesktopNavigationRail(MainTab currentTab) {
    final theme = Theme.of(context);
    final navigationTabs = _navigationTabs;
    return NavigationRail(
      extended: false,
      minWidth: 88,
      selectedIndex: navigationTabs.contains(currentTab)
          ? navigationTabs.indexOf(currentTab)
          : null,
      groupAlignment: -1,
      backgroundColor: theme.colorScheme.surfaceContainerLow,
      leading: Padding(
        padding: const EdgeInsets.only(top: AppSpacing.md),
        child: Column(
          children: [
            // Tonal compose affordance — flat container, no elevation.
            SizedBox(
              width: 48,
              height: 48,
              child: Material(
                color: theme.colorScheme.primaryContainer,
                shape: const RoundedRectangleBorder(
                  borderRadius: AppRadius.mdAll,
                ),
                child: IconButton(
                  tooltip: 'שיחה חדשה',
                  onPressed:
                      (currentTab == MainTab.chats ||
                          currentTab == MainTab.groups)
                      ? _handleNewChat
                      : null,
                  icon: Icon(
                    Icons.add_comment_outlined,
                    color: theme.colorScheme.onPrimaryContainer,
                  ),
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.lg),
          ],
        ),
      ),
      onDestinationSelected: (index) {
        if (index < 0 || index >= navigationTabs.length) return;
        final nextTab = navigationTabs[index];
        _selectTab(nextTab);
      },
      destinations: navigationTabs
          .map(
            (tab) => NavigationRailDestination(
              icon: Icon(_navIcon(tab)),
              selectedIcon: Icon(_navActiveIcon(tab)),
              label: Text(_navLabel(tab)),
            ),
          )
          .toList(),
    );
  }

  bool _isChatSplitTab(MainTab tab) =>
      tab == MainTab.chats || tab == MainTab.groups;

  IconData _navIcon(MainTab tab) {
    switch (tab) {
      case MainTab.chats:
        return Icons.chat_bubble_outline;
      case MainTab.adminDashboard:
        return Icons.dashboard_outlined;
      case MainTab.groups:
        return Icons.group_outlined;
      case MainTab.shuttle:
        return Icons.directions_bus_outlined;
      case MainTab.helpdesk:
        return Icons.support_agent_outlined;
      case MainTab.ticketManager:
        return Icons.manage_accounts_outlined;
      case MainTab.passwordReset:
        return Icons.lock_reset_outlined;
      case MainTab.accessibility:
        return Icons.accessibility_new_outlined;
      case MainTab.settings:
        return Icons.settings_outlined;
      case MainTab.adminGroups:
        return Icons.admin_panel_settings_outlined;
    }
    return Icons.dashboard_outlined;
  }

  IconData _navActiveIcon(MainTab tab) {
    switch (tab) {
      case MainTab.chats:
        return Icons.chat_bubble;
      case MainTab.adminDashboard:
        return Icons.dashboard;
      case MainTab.groups:
        return Icons.group;
      case MainTab.shuttle:
        return Icons.directions_bus;
      case MainTab.helpdesk:
        return Icons.support_agent;
      case MainTab.ticketManager:
        return Icons.manage_accounts;
      case MainTab.passwordReset:
        return Icons.lock_reset;
      case MainTab.accessibility:
        return Icons.accessibility_new;
      case MainTab.settings:
        return Icons.settings;
      case MainTab.adminGroups:
        return Icons.admin_panel_settings;
    }
    return Icons.dashboard;
  }

  Widget _buildDesktopChatLayout(ChatState chatState, MainTab currentTab) {
    final currentChatId = chatState.currentChatId;
    final theme = Theme.of(context);

    return Row(
      children: [
        SizedBox(
          width: 420,
          child: ColoredBox(
            color: theme.colorScheme.surfaceContainerLow,
            child: Column(
              children: [
                _buildDesktopPaneHeader(currentTab),
                Expanded(child: _buildDesktopListPane(currentChatId, currentTab)),
              ],
            ),
          ),
        ),
        Container(width: 1, color: theme.colorScheme.outlineVariant),
        Expanded(
          child: currentChatId == null
              ? _buildDesktopConversationPlaceholder()
              : MessageScreen(
                  chatId: currentChatId,
                  embedded: true,
                  onExit: () => ref.read(chatStoreProvider.notifier).setCurrentChat(null),
                ),
        ),
      ],
    );
  }

  Widget _buildDesktopPaneHeader(MainTab currentTab) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xl,
        AppSpacing.xl,
        AppSpacing.xl,
        AppSpacing.lg,
      ),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        border: Border(
          bottom: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _getTabTitle(currentTab),
            style: theme.textTheme.headlineMedium,
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            currentTab == MainTab.groups
                ? 'בחר קבוצה כדי להמשיך את השיחה'
                : 'בחר שיחה כדי לפתוח את חלון ההודעות',
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
    );
  }

  Widget _buildDesktopListPane(String? currentChatId, MainTab currentTab) {
    switch (currentTab) {
      case MainTab.chats:
        return ChatListScreen(
          selectedChatId: currentChatId,
          onChatSelected: (_) {},
        );
      case MainTab.groups:
        return GroupListScreen(
          selectedChatId: currentChatId,
          onGroupSelected: (_, __) {},
        );
      default:
        return _buildTabBody(currentTab);
    }
  }

  /// Full-bleed content surface for non-split tabs.
  Widget _buildDesktopContentCard(Widget child) {
    return ColoredBox(
      color: Theme.of(context).colorScheme.surface,
      child: child,
    );
  }

  Widget _buildDesktopConversationPlaceholder() {
    final theme = Theme.of(context);
    return ColoredBox(
      color: theme.colorScheme.surfaceContainerLow,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Flat tonal medallion — colour, not shadow, carries the emphasis.
            Container(
              width: 128,
              height: 128,
              decoration: BoxDecoration(
                color: theme.colorScheme.primaryContainer,
                borderRadius: AppRadius.xlAll,
              ),
              child: Icon(
                Icons.forum_outlined,
                size: 60,
                color: theme.colorScheme.onPrimaryContainer,
              ),
            ),
            const SizedBox(height: AppSpacing.xl),
            Text('ברוכים הבאים', style: theme.textTheme.displaySmall),
            const SizedBox(height: AppSpacing.sm),
            Text(
              'בחר שיחה מהרשימה כדי לפתוח את חלון ההודעות',
              style: theme.textTheme.bodyLarge?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildChatsTab() {
    return const ChatListScreen();
  }

  Widget _buildTabBody(MainTab tab) {
    switch (tab) {
      case MainTab.adminDashboard:
        return _buildUserDashboard();
      case MainTab.chats:
        return _buildChatsTab();
      case MainTab.groups:
        return _buildGroupsTab();
      case MainTab.shuttle:
        return _buildShuttleTab();
      case MainTab.helpdesk:
        return _buildHelpdeskTab();
      case MainTab.ticketManager:
        return _buildTicketManagerTab();
      case MainTab.passwordReset:
        return _buildPasswordResetTab();
      case MainTab.accessibility:
        return _buildAccessibilityTab();
      case MainTab.settings:
        return _buildSettingsTab();
      case MainTab.adminGroups:
        return _buildAdminGroupsTab();
    }
  }

  NavigationDestination _buildNavDestination(MainTab tab) {
    return NavigationDestination(
      icon: Icon(_navIcon(tab)),
      selectedIcon: Icon(_navActiveIcon(tab)),
      label: _navLabel(tab),
      tooltip: _navLabel(tab),
    );
  }

  String _navLabel(MainTab tab) {
    switch (tab) {
      case MainTab.adminDashboard:
        return 'ראשי';
      case MainTab.chats:
        return 'צ\'אטים';
      case MainTab.groups:
        return 'קבוצות';
      case MainTab.shuttle:
        return 'הסעות';
      case MainTab.helpdesk:
        return 'מוקד איחוד';
      case MainTab.ticketManager:
        return 'מנהל קריאות';
      case MainTab.passwordReset:
        return 'איפוס סיסמה';
      case MainTab.accessibility:
        return 'נגישות';
      case MainTab.settings:
        return 'הגדרות';
      case MainTab.adminGroups:
        return 'ניהול קבוצות';
    }
  }

  Widget _buildGroupsTab() {
    return const GroupListScreen();
  }

  Widget _buildShuttleTab() {
    return const ShuttleScreen();
  }

  Widget _buildHelpdeskTab() {
    return const HelpdeskScreen();
  }

  Widget _buildTicketManagerTab() {
    return const TicketManagerScreen();
  }

  Widget _buildPasswordResetTab() {
    return const PasswordResetBotScreen();
  }

  Widget _buildAdminGroupsTab() {
    return const AdminGroupsScreen();
  }

  Widget _buildUserDashboard() {
    final roles = <String>[
      if (_canAccessAdminGroups) 'סופר־אדמין',
      if (_canAccessTicketManager) 'מנהל/עורך Helpdesk',
    ];
    if (roles.isEmpty) roles.add('משתמש/ת מורשה');
    final modules = <_DashboardModuleCardData>[
      _DashboardModuleCardData(
        key: 'chats',
        title: 'צ׳אטים',
        subtitle: 'שיחות ועדכונים ארגוניים',
        onTap: () => _selectTab(MainTab.chats),
      ),
      if (ref.watch(analyticsAccessProvider))
        _DashboardModuleCardData(
          key: 'analytics',
          title: 'לוח נתונים ניהולי',
          subtitle: 'נתונים ומגמות פעילות',
          onTap: () => Navigator.of(context).pushNamed(AppRoutes.analytics),
        ),
      _DashboardModuleCardData(
        key: 'groups',
        title: 'קבוצות',
        subtitle: 'שיחות וקבוצות עבודה',
        onTap: () => _selectTab(MainTab.groups),
      ),
      _DashboardModuleCardData(
        key: 'helpdesk',
        title: 'מוקד תמיכה',
        subtitle: 'פתיחת קריאות ומעקב',
        onTap: () => _selectTab(MainTab.helpdesk),
      ),
      if (_canAccessTicketManager)
        _DashboardModuleCardData(
          key: 'ticket_manager',
          title: 'ניהול קריאות',
          subtitle: 'ניהול קריאות לפי ההרשאות שלך',
          onTap: () => _selectTab(MainTab.ticketManager),
        ),
      if (_canAccessItHelpdeskAgent)
        _DashboardModuleCardData(
          key: 'it_helpdesk_agent',
          title: 'סוכן תמיכת IT',
          subtitle: 'חיפוש פתרונות בקריאות ובנהלים',
          onTap: _handleOpenItHelpdeskAgent,
        ),
      if (_canAccessShuttle)
        _DashboardModuleCardData(
          key: 'shuttle',
          title: 'הסעות',
          subtitle: 'הזמנות והזמנים הזמינים',
          onTap: () => _selectTab(MainTab.shuttle),
        ),
      _DashboardModuleCardData(
        key: 'password_reset',
        title: 'איפוס סיסמה',
        subtitle: 'סיוע בתהליך איפוס הסיסמה',
        onTap: () => _selectTab(MainTab.passwordReset),
      ),
      if (_canAccessAdminGroups)
        _DashboardModuleCardData(
          key: 'admin_groups',
          title: 'ניהול קבוצות',
          subtitle: 'ניהול קבוצות והרשאות',
          onTap: () => _selectTab(MainTab.adminGroups),
        ),
      if (_canAccessAdminGroups)
        _DashboardModuleCardData(
          key: 'secretaries',
          title: 'ניהול מזכירות',
          subtitle: 'ניהול מזכירויות מחלקתיות',
          onTap: _handleOpenSecretariesAdmin,
        ),
      _DashboardModuleCardData(
        key: 'accreditation_agent',
        title: 'סוכן אקרדיטציה',
        subtitle: 'חיפוש נהלים ומידע מקצועי',
        onTap: _handleOpenAccreditationAgent,
      ),
      _DashboardModuleCardData(
        key: 'scanner',
        title: 'סריקת ברקוד וזיהוי טקסט',
        subtitle: 'סריקת QR, ברקודים ותמונות',
        onTap: _handleOpenScanner,
      ),
      _DashboardModuleCardData(
        key: 'accessibility',
        title: 'נגישות',
        subtitle: 'הגדרות תצוגה ונגישות',
        onTap: () => _selectTab(MainTab.accessibility),
      ),
      _DashboardModuleCardData(
        key: 'settings',
        title: 'הגדרות',
        subtitle: 'הגדרות חשבון ואפליקציה',
        onTap: _handleOpenSettings,
      ),
    ];

    final currentUser = ref.watch(currentUserProvider);
    final contacts = ref.watch(
      chatStoreProvider.select((state) => state.contacts),
    );
    final normalizedUser = currentUser?.trim().toLowerCase();
    var displayName = '';
    if (normalizedUser != null && normalizedUser.isNotEmpty) {
      for (final contact in contacts.values) {
        if (contact.username.trim().toLowerCase() == normalizedUser &&
            contact.displayName.trim().isNotEmpty) {
          displayName = contact.displayName.trim();
          break;
        }
      }
    }

    return _UserDashboard(
      displayName: displayName,
      roles: roles,
      modules: modules,
    );
  }

  Widget _buildAccessibilityTab() {
    return const _AccessibilitySettingsScreen();
  }

  Widget _buildSettingsTab() {
    final user = ref.watch(currentUserProvider);
    return _SettingsPlaceholder(user: user);
  }

  void _recomputeVisibleTabs() {
    final isRestricted = ref.read(isUserRestrictedProvider);
    if (isRestricted) {
      _visibleTabs = [MainTab.chats, MainTab.accessibility];
      return;
    }

    final tabs = <MainTab>[
      MainTab.adminDashboard,
      MainTab.chats,
      MainTab.groups,
      if (_canAccessShuttle) MainTab.shuttle,
      MainTab.helpdesk,
      if (_canAccessTicketManager) MainTab.ticketManager,
      // Always show password reset - demo mode only affects submission behavior
      MainTab.passwordReset,
      MainTab.accessibility,
      if (_canAccessAdminGroups) MainTab.adminGroups,
    ];
    _visibleTabs = tabs;
  }

  void _updateLandingTab() {
    if (ref.read(isUserRestrictedProvider)) {
      _currentTab = MainTab.chats;
      return;
    }
    if (_isDefaultLandingRequest) {
      _currentTab = MainTab.adminDashboard;
    } else if (!_visibleTabs.contains(_currentTab)) {
      _currentTab = _visibleTabs.first;
    }
  }

  Future<void> _refreshTabPermissions() async {
    final user = ref.read(currentUserProvider);
    // Restricted accounts have no modules, so there is nothing to look up.
    if (user == null || ref.read(isUserRestrictedProvider)) {
      if (!mounted) return;
      setState(() {
        _canAccessShuttle = false;
        _canAccessTicketManager = false;
        _canAccessItHelpdeskAgent = false;
        _canAccessAdminGroups = false;
        _recomputeVisibleTabs();
        _updateLandingTab();
      });
      _syncPageToCurrentTab();
      return;
    }
    final normalizedUser = _normalizeUser(user);

    // Check if user has ticket manager access via helpdesk role (Admin or Editor)
    bool canAccessTicketManager = false;
    bool canAccessItHelpdeskAgent = false;
    try {
      final api = ref.read(chatApiServiceProvider);
      final dashboard = await api.getHelpdeskDashboard(user);
      if (dashboard.myRole != null) {
        // User has Admin or Editor role in at least one department
        canAccessTicketManager = dashboard.myRole!.role == HelpdeskRole.admin ||
            dashboard.myRole!.role == HelpdeskRole.editor;
        canAccessItHelpdeskAgent =
            dashboard.myRole!.role == HelpdeskRole.admin ||
                dashboard.myRole!.allDepartments.any(
                  (department) =>
                      department.trim().toLowerCase() == 'מערכות מידע',
                );
      }
    } catch (e, st) {
      debugPrint('[ChatShellScreen] helpdesk permission check failed: $e\n$st');
      canAccessTicketManager = false;
    }

    final canAccessAdminGroups =
        _kSuperAdminUsersNormalized.contains(normalizedUser);

    bool canAccessShuttle = false;
    try {
      final api = ref.read(chatApiServiceProvider);
      final employees = await api.getShuttleEmployees(user);
      if (employees.isNotEmpty) {
        canAccessShuttle = _isUserAllowedForShuttle(normalizedUser, employees);
      }
    } catch (e, st) {
      debugPrint('[ChatShellScreen] shuttle permission check failed: $e\n$st');
      canAccessShuttle = false;
    }

    if (!mounted) return;
    setState(() {
      _canAccessShuttle = canAccessShuttle;
      _canAccessTicketManager = canAccessTicketManager;
      _canAccessItHelpdeskAgent = canAccessItHelpdeskAgent;
      _canAccessAdminGroups = canAccessAdminGroups;
      _recomputeVisibleTabs();
      _updateLandingTab();
    });
    unawaited(_saveCachedTabPermissions(normalizedUser));
    _syncPageToCurrentTab();
  }

  String _tabPermissionsKey(String user) =>
      'tzmc_tab_permissions_v1:${user.trim().toLowerCase()}';

  Future<void> _restoreCachedTabPermissions() async {
    final user = ref.read(currentUserProvider);
    if (user == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final cached = prefs.getStringList(_tabPermissionsKey(user));
      if (cached == null || !mounted) return;
      final canAccessShuttle = cached.contains('shuttle');
      final canAccessTicketManager = cached.contains('ticket_manager');
      final canAccessItHelpdeskAgent = cached.contains('it_helpdesk_agent');
      final canAccessAdminGroups = cached.contains('admin_groups');
      setState(() {
        _canAccessShuttle = canAccessShuttle;
        _canAccessTicketManager = canAccessTicketManager;
        _canAccessItHelpdeskAgent = canAccessItHelpdeskAgent;
        _canAccessAdminGroups = canAccessAdminGroups;
        _recomputeVisibleTabs();
        _updateLandingTab();
      });
      _syncPageToCurrentTab();
    } catch (error) {
      debugPrint('[ChatShellScreen] cached permission restore failed: $error');
    }
  }

  Future<void> _saveCachedTabPermissions(String user) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final permissions = <String>[
        if (_canAccessShuttle) 'shuttle',
        if (_canAccessTicketManager) 'ticket_manager',
        if (_canAccessItHelpdeskAgent) 'it_helpdesk_agent',
        if (_canAccessAdminGroups) 'admin_groups',
      ];
      await prefs.setStringList(_tabPermissionsKey(user), permissions);
    } catch (error) {
      debugPrint('[ChatShellScreen] cached permission save failed: $error');
    }
  }

  bool _isUserAllowedForShuttle(String normalizedUser, List<String> employees) {
    final userPhone = _extractShuttlePhone(normalizedUser);
    for (final entry in employees) {
      final normalizedEntry = _normalizeUser(entry);
      if (normalizedEntry == normalizedUser) {
        return true;
      }
      if (userPhone.isNotEmpty && _extractShuttlePhone(normalizedEntry) == userPhone) {
        return true;
      }
    }
    return false;
  }

  String _normalizeUser(String value) => value.trim().toLowerCase();

  String _extractShuttlePhone(String value) {
    final match = _kShuttlePhoneRegex.firstMatch(value);
    return match?.group(0) ?? '';
  }

  void _syncPageToCurrentTab({bool animate = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_pageController.hasClients) return;
      final targetIndex = _visibleTabs.indexOf(_currentTab);
      if (targetIndex < 0) return;
      final currentPage = _pageController.page?.round() ?? 0;
      if (currentPage != targetIndex) {
        if (animate) {
          _pageController.animateToPage(
            targetIndex,
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeInOut,
          );
        } else {
          _pageController.jumpToPage(targetIndex);
        }
      }
    });
  }

  MainTab _tabForPath(String? path) {
    switch (AppRoutes.shellRouteForPath(path)) {
      case AppShellRoute.chats:
        return MainTab.chats;
      case AppShellRoute.groups:
        return MainTab.groups;
      case AppShellRoute.shuttle:
        return MainTab.shuttle;
      case AppShellRoute.helpdesk:
        return MainTab.helpdesk;
      case AppShellRoute.ticketManager:
        return MainTab.ticketManager;
      case AppShellRoute.passwordReset:
        return MainTab.passwordReset;
      case AppShellRoute.accessibility:
        return MainTab.accessibility;
      case AppShellRoute.admin:
        return MainTab.adminGroups;
    }
  }

  String _pathForTab(MainTab tab) {
    switch (tab) {
      case MainTab.adminDashboard:
        return AppRoutes.home;
      case MainTab.chats:
        return AppRoutes.home;
      case MainTab.groups:
        return AppRoutes.groups;
      case MainTab.shuttle:
        return AppRoutes.shuttle;
      case MainTab.helpdesk:
        return AppRoutes.helpdesk;
      case MainTab.ticketManager:
        return AppRoutes.ticketManager;
      case MainTab.passwordReset:
        return AppRoutes.passwordReset;
      case MainTab.accessibility:
        return AppRoutes.accessibility;
      case MainTab.settings:
        return AppRoutes.home;
      case MainTab.adminGroups:
        return AppRoutes.admin;
    }
  }

  void _selectTab(MainTab nextTab) {
    if (!_visibleTabs.contains(nextTab)) return;
    if (nextTab != _currentTab) {
      setState(() {
        _currentTab = nextTab;
      });
    }
    _syncPageToCurrentTab(animate: true);
  }

  String _getTabTitle(MainTab tab) {
    switch (tab) {
      case MainTab.adminDashboard:
        return 'לוח בקרה';
      case MainTab.chats:
        return 'צ\'אטים';
      case MainTab.groups:
        return 'קבוצות';
      case MainTab.shuttle:
        return 'הסעות';
      case MainTab.helpdesk:
        return 'מוקד איחוד';
      case MainTab.ticketManager:
        return 'מנהל קריאות';
      case MainTab.passwordReset:
        return 'איפוס סיסמת Windows';
      case MainTab.accessibility:
        return 'נגישות';
      case MainTab.settings:
        return 'הגדרות';
      case MainTab.adminGroups:
        return 'ניהול קבוצות';
    }
  }

  IconData _getConnectionIcon(RealtimeTransportMode mode) {
    switch (mode) {
      case RealtimeTransportMode.socket:
        return Icons.wifi;
      case RealtimeTransportMode.sse:
        return Icons.sync;
      case RealtimeTransportMode.polling:
        return Icons.sync_problem;
    }
  }

  /// Container tints, not the base tones — this icon sits on the coloured
  /// app bar, where the dark base green/amber would be unreadable.
  Color _getConnectionColor(RealtimeTransportMode mode) {
    switch (mode) {
      case RealtimeTransportMode.socket:
        return AppColors.successContainer;
      case RealtimeTransportMode.sse:
        return AppColors.warningContainer;
      case RealtimeTransportMode.polling:
        return Colors.white70;
    }
  }

  void _handleNewChat() {
    final isRestricted = ref.read(isUserRestrictedProvider);
    if (isRestricted) return;

    // Bottom sheet that mirrors the Angular FAB menu: choose between starting
    // a new direct chat (NewChatDialog) or creating a group (CreateGroupDialog).
    final isGroupTab = _currentTab == MainTab.groups;
    showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) {
        return Directionality(
          textDirection: TextDirection.rtl,
          child: SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!isGroupTab)
                  ListTile(
                    leading: const Icon(Icons.chat_bubble_outline),
                    title: const Text('צ\'אט חדש'),
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      _openNewChatDialog();
                    },
                  ),
                ListTile(
                  leading: const Icon(Icons.group_add_outlined),
                  title: const Text('קבוצה חדשה'),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    _openCreateGroupDialog();
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _handleOpenSettings() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            appBar: AppBar(title: const Text('הגדרות')),
            body: _SettingsPlaceholder(user: ref.read(currentUserProvider)),
          ),
        ),
      ),
    );
  }

  void _handleOpenScanner() {
    unawaited(
      Navigator.of(context).push<ScanResult>(
        MaterialPageRoute<ScanResult>(
          builder: (_) => const ScannerScreen(),
        ),
      ),
    );
  }

  void _handleOpenAccreditationAgent() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const AccreditationAgentScreen(),
      ),
    );
  }

  void _handleOpenItHelpdeskAgent() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const ItHelpdeskAgentScreen(),
      ),
    );
  }

  void _handleOpenSecretariesAdmin() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const AdminSecretariesScreen(),
      ),
    );
  }

  Future<void> _openNewChatDialog() async {
    final username = await showNewChatDialog(context);
    if (username == null || !mounted) return;
    final notifier = ref.read(chatStoreProvider.notifier);
    final chatId = notifier.startDirectChat(username);
    if (chatId.isEmpty || !mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => MessageScreen(chatId: chatId),
      ),
    );
  }

  Future<void> _openCreateGroupDialog() async {
    final result = await showCreateGroupDialog(context);
    if (result == null || !mounted) return;
    final notifier = ref.read(chatStoreProvider.notifier);
    try {
      final group = await notifier.createGroup(
        name: result.name,
        members: result.members,
        type: result.type,
      );
      if (!mounted) return;
      showTopToast(context, 'הקבוצה נוצרה');
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => MessageScreen(chatId: group.id),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      showTopToast(context, e.toString().replaceFirst('Exception: ', ''));
    }
  }

  void _handleRefresh() {
    final user = ref.read(currentUserProvider);
    if (user != null) {
      final transport = ref.read(realtimeTransportServiceProvider);
      transport.disconnect();
      transport.connect(user, isNetworkReachable: () => true);
    }
  }

  Future<void> _handleFullSync() async {
    try {
      await ref.read(chatStoreProvider.notifier).forceSyncAllMessagesAndClearCache();
      if (!mounted) return;
      showTopToast(context, 'סנכרון מלא הושלם.', duration: const Duration(seconds: 2));
    } catch (e) {
      if (!mounted) return;
      String message;
      if (e is Exception) {
        message = e.toString().replaceFirst('Exception: ', '');
      } else {
        final raw = e.toString().trim();
        message = raw.isNotEmpty ? raw : 'הסנכרון נכשל. נסה שוב.';
      }
      showTopToast(context, message, duration: const Duration(seconds: 3));
    }
  }

  void _handleLogout() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('התנתקות', textDirection: TextDirection.rtl),
        content: const Text('האם אתה בטוח שברצונך להתנתק?', textDirection: TextDirection.rtl),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('ביטול'),
          ),
          TextButton(
            onPressed: () {
              Navigator.of(context).pop();
              ref.read(authStateProvider.notifier).logout();
            },
            style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
            child: const Text('התנתק'),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Settings Placeholder (still using placeholder for now)
// ---------------------------------------------------------------------------

class _DashboardModuleCardData {
  final String key;
  final String title;
  final String subtitle;
  final IconData? icon;
  final VoidCallback onTap;

  const _DashboardModuleCardData({
    required this.key,
    required this.title,
    required this.subtitle,
    this.icon,
    required this.onTap,
  });

  IconData get resolvedIcon => icon ?? _defaultDashboardModuleIcon(key);
}

IconData _defaultDashboardModuleIcon(String key) {
  switch (key) {
    case 'chats':
      return Icons.chat_bubble_outline;
    case 'analytics':
      // Already in older tree-shaken icon fonts that browsers may have cached.
      return Icons.dashboard_outlined;
    case 'groups':
      return Icons.groups_outlined;
    case 'helpdesk':
      return Icons.support_agent_outlined;
    case 'ticket_manager':
      return Icons.manage_accounts_outlined;
    case 'it_helpdesk_agent':
      return Icons.menu_book_outlined;
    case 'shuttle':
      return Icons.directions_bus_outlined;
    case 'password_reset':
      return Icons.lock_reset_outlined;
    case 'admin_groups':
      return Icons.admin_panel_settings_outlined;
    case 'secretaries':
      return Icons.settings_phone_outlined;
    case 'accreditation_agent':
      return Icons.auto_awesome_outlined;
    case 'scanner':
      return Icons.qr_code_scanner;
    case 'accessibility':
      return Icons.accessibility_new_outlined;
    case 'settings':
      return Icons.settings_outlined;
    default:
      return Icons.dashboard_outlined;
  }
}

class _UserDashboard extends StatelessWidget {
  final String displayName;
  final List<String> roles;
  final List<_DashboardModuleCardData> modules;

  const _UserDashboard({
    required this.displayName,
    required this.roles,
    required this.modules,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth >= 1000
            ? 4
            : constraints.maxWidth >= 640
                ? 3
                : 2;
        return SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1200),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    displayName.isEmpty ? 'שלום' : 'שלום, $displayName',
                    style: theme.textTheme.headlineSmall
                        ?.copyWith(fontWeight: FontWeight.bold),
                    textAlign: TextAlign.start,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'לוח הבקרה שלך — קיצורי דרך למודולים הזמינים בחשבון',
                    style: theme.textTheme.bodyLarge?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  if (roles.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: roles
                          .map(
                            (role) => Chip(
                              avatar: const Icon(
                                Icons.verified_user_outlined,
                                size: 18,
                              ),
                              label: Text(role),
                              visualDensity: VisualDensity.compact,
                            ),
                          )
                          .toList(),
                    ),
                  ],
                  const SizedBox(height: 20),
                  GridView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: modules.length,
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: columns,
                      crossAxisSpacing: 12,
                      mainAxisSpacing: 12,
                      mainAxisExtent: 158,
                    ),
                    itemBuilder: (context, index) {
                      final module = modules[index];
                      return Card(
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          onTap: module.onTap,
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Container(
                                  width: 48,
                                  height: 48,
                                  decoration: BoxDecoration(
                                    color: theme.colorScheme.primaryContainer,
                                    borderRadius: BorderRadius.circular(14),
                                  ),
                                  alignment: Alignment.center,
                                  child: Icon(
                                    module.resolvedIcon,
                                    color:
                                        theme.colorScheme.onPrimaryContainer,
                                    size: 28,
                                  ),
                                ),
                                const Spacer(),
                                Text(
                                  module.title,
                                  style: theme.textTheme.titleMedium
                                      ?.copyWith(fontWeight: FontWeight.w600),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  module.subtitle,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _SettingsPlaceholder extends ConsumerWidget {
  final String? user;

  const _SettingsPlaceholder({this.user});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accessibility = ref.watch(accessibilitySettingsProvider);
    final accessibilityNotifier = ref.read(accessibilitySettingsProvider.notifier);

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 30,
                  backgroundColor: Theme.of(context).colorScheme.primary,
                  child: Text(
                    user?.isNotEmpty == true ? user![0].toUpperCase() : '?',
                    style: const TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        user ?? 'משתמש',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'מחובר',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: AppColors.success,
                            ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        ListTile(
          leading: const Icon(Icons.accessibility_new_outlined),
          title: const Text('נגישות'),
          subtitle: Text(
            accessibility.enabled
                ? 'פעיל (גודל טקסט ${accessibility.textScaleFactor.toStringAsFixed(2)}x)'
                : 'כבוי',
          ),
          trailing: Switch.adaptive(
            value: accessibility.enabled,
            onChanged: accessibilityNotifier.setEnabled,
          ),
        ),
        const Divider(),
        const ListTile(
          leading: Icon(Icons.notifications_outlined),
          title: Text('התראות'),
          subtitle: Text('הגדרות התראות push'),
          trailing: Icon(Icons.chevron_left),
        ),
        const Divider(),
        const ListTile(
          leading: Icon(Icons.palette_outlined),
          title: Text('מראה'),
          subtitle: Text('ערכת נושא ועיצוב'),
          trailing: Icon(Icons.chevron_left),
        ),
        const Divider(),
        const ListTile(
          leading: Icon(Icons.info_outline),
          title: Text('אודות'),
          subtitle: Text('גרסה 1.0.0'),
          trailing: Icon(Icons.chevron_left),
        ),
      ],
    );
  }
}

class _AccessibilitySettingsScreen extends ConsumerWidget {
  const _AccessibilitySettingsScreen();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(accessibilitySettingsProvider);
    final notifier = ref.read(accessibilitySettingsProvider.notifier);
    final textScale = settings.textScaleFactor;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.accessibility_new),
                    const SizedBox(width: 8),
                    Text(
                      'מצב נגישות',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const Spacer(),
                    Switch.adaptive(
                      value: settings.enabled,
                      onChanged: notifier.setEnabled,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  settings.enabled
                      ? 'מצב נגישות פעיל בכל האפליקציה'
                      : 'הפעל כדי להחיל הגדרות נגישות בכל האפליקציה',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'גודל טקסט',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 6),
                Text(
                  '${textScale.toStringAsFixed(2)}x',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                Slider(
                  min: kAccessibilityMinTextScale,
                  max: kAccessibilityMaxTextScale,
                  divisions: 6,
                  value: textScale,
                  onChanged: settings.enabled
                      ? notifier.setTextScaleFactor
                      : null,
                ),
                const SizedBox(height: 4),
                Text(
                  'טקסט לדוגמה לנגישות: האפליקציה מתאימה את גודל הטקסט בכל המסכים.',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
