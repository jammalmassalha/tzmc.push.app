/// Environment-specific configuration
///
/// **CORS Configuration Note:**
/// The Flutter web app can be hosted anywhere, but [baseUrl] must always point
/// to the canonical backend host: `https://tzmc.app/notify`.
///
/// Example:
/// - If deployed at `https://app.tzmc.app/`
///   → baseUrl should still be `https://tzmc.app/notify`
///
/// The backend must allow the web app origin in `ALLOWED_HOSTS` and return the
/// proper CORS headers when the app is hosted on a different origin.
library;

enum Environment {
  development,
  staging,
  production,
}

class EnvironmentConfig {
  final Environment environment;
  final String baseUrl;
  final bool enableLogging;
  final bool enableAnalytics;

  const EnvironmentConfig({
    required this.environment,
    required this.baseUrl,
    this.enableLogging = false,
    this.enableAnalytics = false,
  });

/// Development environment pointing to localhost for local testing (web/emulator only)
/// Note: Physical devices cannot reach 127.0.0.1 and must use https://tzmc.app/notify
  static const EnvironmentConfig developmentLocal = EnvironmentConfig(
    environment: Environment.development,
    baseUrl: 'http://127.0.0.1:3000',
    enableLogging: true,
    enableAnalytics: false,
  );

  /// Development environment pointing to production backend (AWS EC2)
  static const EnvironmentConfig development = EnvironmentConfig(
    environment: Environment.development,
    baseUrl: 'https://tzmc.app/notify',
    enableLogging: true,
    enableAnalytics: false,
  );

  /// Production environment (AWS EC2)
  static const EnvironmentConfig production = EnvironmentConfig(
    environment: Environment.production,
    baseUrl: 'https://tzmc.app/notify',
    enableLogging: false,
    enableAnalytics: true,
  );

  bool get isDevelopment => environment == Environment.development;
  bool get isProduction => environment == Environment.production;

  /// Get the socket.io path for realtime connections
  String get socketPath => '/notify/socket.io';

  /// Get the full URL for an endpoint
  String endpoint(String path) {
    if (path.startsWith('/')) {
      return '$baseUrl$path';
    }
    return '$baseUrl/$path';
  }
}

/// Current environment configuration - set at app startup
class Env {
  static EnvironmentConfig _current = EnvironmentConfig.production;

  static EnvironmentConfig get current => _current;

  static void initialize(EnvironmentConfig config) {
    _current = config;
  }
}
