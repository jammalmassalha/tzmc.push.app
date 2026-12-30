/// TZMC Push App - Flutter mobile client
///
/// Main entry point for the application.
library;

import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'core/api/http_client.dart';
import 'core/config/environment.dart';
import 'core/navigation/root_navigator.dart';
import 'core/services/accessibility_service.dart';
import 'core/services/push_notification_service.dart';
import 'firebase_options.dart';
import 'shared/theme/app_theme.dart';
import 'features/auth/presentation/auth_state.dart';
import 'features/auth/presentation/login_screen.dart';
import 'features/chat/presentation/chat_shell_screen.dart';
import 'features/analytics_dashboard/presentation/dashboard_screen.dart';

/// The app never writes to the console (web, iOS, Android): `debugPrint` is a
/// no-op and plain `print` calls are swallowed by the root zone.
void main() {
  debugPrint = (String? message, {int? wrapWidth}) {};
  runZonedGuarded(
    _bootstrap,
    (error, stack) {},
    zoneSpecification: ZoneSpecification(
      print: (self, parent, zone, line) {},
    ),
  );
}

Future<void> _bootstrap() async {
  WidgetsFlutterBinding.ensureInitialized();
  PaintingBinding.instance.imageCache.maximumSizeBytes = 50 * 1024 * 1024;

  // Initialize Hebrew (and default) date formatting symbols so DateFormat
  // calls like DateFormat.yMd('he') don't throw LocaleDataException at build
  // time (which would render screens as a blank/gray ErrorWidget).
  // Initialize environment (must precede HttpClient.create()).
  Env.initialize(EnvironmentConfig.production);

  // Run the independent startup tasks concurrently so the first frame is not
  // delayed by their sum (date symbols, Firebase, HTTP client/cookie jar).
  final results = await Future.wait<Object?>([
    initializeDateFormatting('he', null),
    _initFirebase(),
    HttpClient.create(),
  ]);
  final httpClient = results[2] as HttpClient;

  // Set system UI overlay style — edge-to-edge, flat, matching the surface.
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.dark,
      statusBarBrightness: Brightness.light,
      systemNavigationBarColor: AppColors.surface,
      systemNavigationBarDividerColor: AppColors.divider,
      systemNavigationBarIconBrightness: Brightness.dark,
    ),
  );

  // Lock to portrait mode for now
  SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);

  runApp(
    ProviderScope(
      overrides: [
        httpClientProvider.overrideWithValue(httpClient),
      ],
      child: const TzmcPushApp(),
    ),
  );
}

/// Main application widget
class TzmcPushApp extends ConsumerWidget {
  const TzmcPushApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accessibility = ref.watch(accessibilitySettingsProvider);
    return MaterialApp(
      title: 'מרכז רפואי צפון',
      debugShowCheckedModeBanner: false,
      navigatorKey: rootNavigatorKey,

      // RTL support for Hebrew
      locale: const Locale('he', 'IL'),
      supportedLocales: const [
        Locale('he', 'IL'),
        Locale('en', 'US'),
      ],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],

      // Theme
      // Match the Angular frontend, which is unconditionally light-themed
      // (see frontend/src/styles.scss: body background #f3f5fb, text #202330,
      // no prefers-color-scheme handling). Using ThemeMode.system caused the
      // Android app to fall back to a sparsely-styled dark theme, which made
      // the bottom navigation nearly unreadable on devices in dark mode.
      theme: AppTheme.light,
      darkTheme: AppTheme.light,
      themeMode: ThemeMode.light,
      builder: (context, child) {
        final mediaQuery = MediaQuery.maybeOf(context);
        if (child == null || mediaQuery == null) {
          return child ?? const SizedBox.shrink();
        }
        return MediaQuery(
          data: mediaQuery.copyWith(
            textScaler: TextScaler.linear(
              accessibility.effectiveTextScaleFactor,
            ),
          ),
          child: child,
        );
      },

      // Start at the chat list. AuthRouter still redirects unauthenticated
      // users to login, while authenticated users see the shell immediately.
      initialRoute: _initialRouteName(),
      onGenerateInitialRoutes: (initialRoute) {
        // Build one root route only. This prevents the framework from adding
        // an extra home route while authentication settles.
        return [
          MaterialPageRoute<void>(
            settings: RouteSettings(name: initialRoute),
            builder: (_) => AuthRouter(
              requestedPath: AppRouteRequest.fromName(initialRoute).path,
              redirectPath: AppRouteRequest.fromName(initialRoute).redirectPath,
            ),
          ),
        ];
      },
      onGenerateRoute: (settings) {
        final request = AppRouteRequest.fromName(settings.name);
        return MaterialPageRoute<void>(
          settings: settings,
          builder: (_) => AuthRouter(
            requestedPath: request.path,
            redirectPath: request.redirectPath,
          ),
        );
      },
    );
  }

  String _initialRouteName() {
    if (kIsWeb) {
      final fragment = Uri.base.fragment;
      if (fragment.isNotEmpty && fragment != AppRoutes.home) {
        return AppRoutes.normalizePath(fragment);
      }
    }
    return AppRoutes.chatList;
  }
}

/// Router that shows appropriate screen based on auth state
class AuthRouter extends ConsumerStatefulWidget {
  final String requestedPath;
  final String? redirectPath;

  const AuthRouter({
    super.key,
    required this.requestedPath,
    this.redirectPath,
  });

  @override
  ConsumerState<AuthRouter> createState() => _AuthRouterState();
}

class _AuthRouterState extends ConsumerState<AuthRouter> {
  bool _isNavigating = false;
  bool _hasAttemptedPushRoute = false;
  bool _hasScheduledAuthNavigation = false;

  @override
  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authStateProvider);
    final requestedPath = AppRoutes.normalizePath(widget.requestedPath);

    
    return switch (authState) {
      AuthLoading() => const SplashScreen(),
      AuthUnauthenticated() || AuthAwaitingCode() || AuthError() => _buildUnauthenticated(
          requestedPath,
        ),
      AuthAuthenticated() => _buildAuthenticated(),
    };
  }

  Widget _buildUnauthenticated(String requestedPath) {
    if (requestedPath != AppRoutes.login) {
      _scheduleNavigation(AppRoutes.loginWithRedirect(requestedPath));
    }
    return const LoginScreen();
  }

  Widget _buildAuthenticated() {
    final targetPath = widget.redirectPath ?? widget.requestedPath;
    if (!_hasAttemptedPushRoute) {
      _hasAttemptedPushRoute = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          ref.read(pushNotificationServiceProvider).completeLaunchRouting();
        }
      });
    }
    if (targetPath == AppRoutes.analytics) {
      return const AnalyticsDashboardScreen();
    }
    return ChatShellScreen(
      key: const ValueKey('chat-shell'),
      initialPath: targetPath,
    );
  }

  void _scheduleNavigation(String routeName) {
    if (_isNavigating || _hasScheduledAuthNavigation || !mounted) return;
    _hasScheduledAuthNavigation = true;
    _isNavigating = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (ref.read(authStateProvider) is AuthAuthenticated) {
        _isNavigating = false;
        return;
      }
      Navigator.of(context).pushNamedAndRemoveUntil(
        routeName,
        (route) => false,
      );
      _isNavigating = false;
    });
  }
}

/// Splash screen shown while checking authentication.
///
/// Flat by design: a light surface, the mark in a tonal container, and a
/// slim linear progress bar instead of a saturated full-bleed brand slab.
class SplashScreen extends StatelessWidget {
  const SplashScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      backgroundColor: theme.colorScheme.surface,
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            // App logo on a tonal container — no shadow, no gradient.
            Container(
              width: 112,
              height: 112,
              decoration: BoxDecoration(
                color: theme.colorScheme.primaryContainer,
                borderRadius: AppRadius.xlAll,
              ),
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.lg),
                child: Image.asset(
                  'assets/images/logo.png',
                  fit: BoxFit.contain,
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.xl),
            Text(
              'מרכז רפואי צפון',
              style: theme.textTheme.headlineLarge,
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              'טוען את סביבת העבודה שלך',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: AppSpacing.xxl),
            SizedBox(
              width: 148,
              child: ClipRRect(
                borderRadius: AppRadius.pillAll,
                child: LinearProgressIndicator(
                  minHeight: 4,
                  backgroundColor: theme.colorScheme.surfaceContainerHighest,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Initializes Firebase and registers the native background handler.
/// Failures are tolerated so the app still launches when Firebase is
/// misconfigured.
Future<void> _initFirebase() async {
  try {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
    if (!kIsWeb) {
      FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
    }
  } catch (e, st) {
    debugPrint('[main] Firebase init skipped: $e\n$st');
  }
}
