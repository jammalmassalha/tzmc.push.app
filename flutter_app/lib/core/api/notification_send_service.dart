/// Service for sending notifications via the notify/send endpoint.
library;

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logger/logger.dart';

import '../config/environment.dart';
import 'http_client.dart';

final _logger = Logger(
  printer: PrettyPrinter(methodCount: 0, errorMethodCount: 5, lineLength: 80),
);

/// Provider for the notification send service
final notificationSendServiceProvider = Provider<NotificationSendService>((ref) {
  final httpClient = ref.watch(httpClientProvider);
  return NotificationSendService(httpClient);
});

/// Request model for sending a notification
class SendNotificationRequest {
  final String targetUser;
  final String? title;
  final String? shortText;
  final String? longText;
  final String? senderUser;
  final String? imageUrl;

  const SendNotificationRequest({
    required this.targetUser,
    this.title,
    this.shortText,
    this.longText,
    this.senderUser,
    this.imageUrl,
  });

  /// Convert to JSON for API request
  Map<String, dynamic> toJson() => {
    'targetUser': targetUser,
    if (title != null) 'title': title,
    if (shortText != null) 'shortText': shortText,
    if (longText != null) 'longText': longText,
    if (senderUser != null) 'senderuser': senderUser,
    if (imageUrl != null) 'imageUrl': imageUrl,
  };
}

/// Response model from the notification send endpoint
class SendNotificationResponse {
  final String status;
  final NotificationDetails? details;
  final String? error;

  const SendNotificationResponse({
    required this.status,
    this.details,
    this.error,
  });

  /// Parse response from API
  factory SendNotificationResponse.fromJson(Map<String, dynamic> json) {
    return SendNotificationResponse(
      status: json['status'] as String? ?? 'unknown',
      details: json['details'] != null
          ? NotificationDetails.fromJson(json['details'] as Map<String, dynamic>)
          : null,
      error: json['error'] as String?,
    );
  }

  bool get isSuccess => status == 'done' && error == null;
}

/// Details about which devices received the notification
class NotificationDetails {
  final List<String> sentTo;
  final List<String> failedDevices;

  const NotificationDetails({
    required this.sentTo,
    required this.failedDevices,
  });

  /// Parse details from API response
  factory NotificationDetails.fromJson(Map<String, dynamic> json) {
    return NotificationDetails(
      sentTo: List<String>.from(json['sentTo'] as List? ?? []),
      failedDevices: List<String>.from(json['failedDevices'] as List? ?? []),
    );
  }
}

/// Service for sending notifications to users via the notify endpoint
class NotificationSendService {
  final HttpClient _httpClient;

  NotificationSendService(this._httpClient);

  /// Send a notification to a specific user
  ///
  /// [targetUser] is required - the user to send the notification to.
  /// Other fields are optional and have sensible defaults on the server side.
  ///
  /// Example:
  /// ```dart
  /// await notificationService.send(
  ///   targetUser: 'john.doe',
  ///   shortText: 'You have a new message',
  ///   title: 'New Message',
  /// );
  /// ```
  Future<SendNotificationResponse> send({
    required String targetUser,
    String? title,
    String? shortText,
    String? longText,
    String? senderUser,
    String? imageUrl,
  }) async {
    try {
      if (targetUser.trim().isEmpty) {
        throw ArgumentError('targetUser cannot be empty');
      }

      final request = SendNotificationRequest(
        targetUser: targetUser.trim(),
        title: title?.trim(),
        shortText: shortText?.trim(),
        longText: longText?.trim(),
        senderUser: senderUser?.trim(),
        imageUrl: imageUrl?.trim(),
      );

      _logger.d('[NOTIFY] Sending notification to $targetUser');

      final response = await _httpClient.post<Map<String, dynamic>>(
        '/notify',
        data: request.toJson(),
      );

      if (!response.isSuccessful) {
        _logger.w('[NOTIFY] Error response: ${response.statusCode}');
        return SendNotificationResponse(
          status: 'error',
          error: 'HTTP ${response.statusCode}: Failed to send notification',
        );
      }

      final responseData = response.data ?? {};
      final result = SendNotificationResponse.fromJson(
        responseData as Map<String, dynamic>,
      );

      if (result.isSuccess) {
        _logger.i(
          '[NOTIFY] Successfully sent to ${result.details?.sentTo.length ?? 0} devices',
        );
      } else {
        _logger.w('[NOTIFY] Send failed: ${result.error}');
      }

      return result;
    } on DioException catch (e) {
      _logger.e('[NOTIFY] Dio error: ${e.message}');
      return SendNotificationResponse(
        status: 'error',
        error: 'Network error: ${e.message}',
      );
    } catch (e) {
      _logger.e('[NOTIFY] Unexpected error: $e');
      return SendNotificationResponse(
        status: 'error',
        error: 'Error: $e',
      );
    }
  }

  /// Send a simple notification with just a message
  ///
  /// This is a convenience method for the most common use case.
  Future<SendNotificationResponse> sendSimple({
    required String targetUser,
    required String message,
    String? title,
    String? senderUser,
  }) =>
      send(
        targetUser: targetUser,
        shortText: message,
        longText: message,
        title: title,
        senderUser: senderUser,
      );

  /// Send a notification with an image
  ///
  /// This is a convenience method for notifications that include an image.
  Future<SendNotificationResponse> sendWithImage({
    required String targetUser,
    required String imageUrl,
    String? title,
    String? shortText,
    String? longText,
    String? senderUser,
  }) =>
      send(
        targetUser: targetUser,
        title: title,
        shortText: shortText,
        longText: longText,
        senderUser: senderUser,
        imageUrl: imageUrl,
      );
}
