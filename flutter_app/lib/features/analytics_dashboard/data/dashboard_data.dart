import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/http_client.dart';
import '../../auth/presentation/auth_state.dart';

final analyticsAccessProvider = Provider<bool>((ref) {
  final user = ref.watch(currentUserProvider);
  final restricted = ref.watch(isUserRestrictedProvider);
  return !restricted && user != null && ref.watch(analyticsPermissionProvider);
});

typedef DashboardFilter = ({
  String range,
  String? start,
  String? end,
  String? platform,
  String? department,
});

class RegistrationPoint {
  final String day;
  final int count;

  const RegistrationPoint(this.day, this.count);
}

class MessageHeatmapCell {
  final int weekday;
  final int hour;
  final int sent;

  const MessageHeatmapCell(this.weekday, this.hour, this.sent);
}

final dashboardHeatmapProvider = FutureProvider.autoDispose
    .family<List<MessageHeatmapCell>, DashboardFilter>((ref, filter) async {
      if (!ref.watch(analyticsAccessProvider)) throw StateError('Forbidden');
      final response = await ref
          .watch(httpClientProvider)
          .get<Map<String, dynamic>>(
            '/api/admin/dashboard/message-heatmap',
            queryParameters: {
              'range': filter.range,
              if (filter.start != null) 'start': filter.start,
              if (filter.end != null) 'end': filter.end,
            },
          );
      if (!response.isSuccessful || response.data == null) {
        throw StateError(
          'Message heatmap unavailable (${response.statusCode})',
        );
      }
      final rows = response.data!['cells'] as List<dynamic>;
      if (response.data!['timezone'] != 'UTC' || rows.length != 168) {
        throw StateError('Invalid message heatmap');
      }
      return List.generate(rows.length, (index) {
        final row = rows[index] as Map<String, dynamic>;
        final weekday = (row['weekday'] as num).toInt();
        final hour = (row['hour'] as num).toInt();
        final sent = (row['sent'] as num).toInt();
        if (weekday != index ~/ 24 || hour != index % 24 || sent < 0) {
          throw StateError('Invalid message heatmap cell');
        }
        return MessageHeatmapCell(weekday, hour, sent);
      }, growable: false);
    });

class DashboardData {
  final int total;
  final int approved;
  final int statusZero;
  final int registered;
  final int previousRegistered;
  final int? registeredToday;
  final int? registeredLast7Days;
  final int? registeredLast30Days;
  final List<RegistrationPoint> registration;
  final Map<String, Map<String, int>?> sections;
  final List<String> unmeasured;

  const DashboardData({
    required this.total,
    required this.approved,
    required this.statusZero,
    required this.registered,
    required this.previousRegistered,
    this.registeredToday,
    this.registeredLast7Days,
    this.registeredLast30Days,
    required this.registration,
    this.sections = const {},
    this.unmeasured = const [],
  });
}

final dashboardDataProvider = FutureProvider.autoDispose
    .family<DashboardData, DashboardFilter>((ref, filter) async {
      if (!ref.watch(analyticsAccessProvider)) {
        throw StateError('Forbidden');
      }
      final client = ref.watch(httpClientProvider);
      final query = <String, dynamic>{
        'range': filter.range,
        if (filter.start != null) 'start': filter.start,
        if (filter.end != null) 'end': filter.end,
      };
      final responses = await Future.wait([
        client.get<Map<String, dynamic>>(
          '/api/admin/dashboard/summary',
          queryParameters: query,
        ),
        client.get<Map<String, dynamic>>(
          '/api/admin/dashboard/timeseries',
          queryParameters: query,
        ),
        client.get<Map<String, dynamic>>(
          '/api/admin/dashboard/breakdowns',
          queryParameters: {
            ...query,
            if (filter.platform != null) 'platform': filter.platform,
            if (filter.department != null) 'department': filter.department,
          },
        ),
      ]);
      if (responses.any((response) => !response.isSuccessful)) {
        throw StateError(
          'Dashboard request failed (${responses.map((r) => r.statusCode).join(', ')})',
        );
      }
      final users = responses[0].data!['users'] as Map<String, dynamic>;
      final points = responses[1].data!['registration'] as List<dynamic>;
      final sections = responses[2].data!['sections'] as Map<String, dynamic>;
      return DashboardData(
        total: (users['total'] as num).toInt(),
        approved: (users['approved'] as num).toInt(),
        statusZero: (users['statusZero'] as num).toInt(),
        registered: (users['registered'] as num).toInt(),
        previousRegistered: (users['previousRegistered'] as num).toInt(),
        registeredToday: (users['registeredToday'] as num?)?.toInt(),
        registeredLast7Days: (users['registeredLast7Days'] as num?)?.toInt(),
        registeredLast30Days: (users['registeredLast30Days'] as num?)?.toInt(),
        unmeasured: (responses[2].data!['unmeasured'] as List<dynamic>? ?? [])
            .whereType<String>()
            .toList(growable: false),
        registration: points
            .map((raw) {
              final point = raw as Map<String, dynamic>;
              return RegistrationPoint(
                point['day'] as String,
                (point['registered'] as num).toInt(),
              );
            })
            .toList(growable: false),
        sections: sections.map((key, raw) {
          final section = raw as Map<String, dynamic>;
          final counts = section['counts'];
          return MapEntry(
            key,
            section['available'] == true && counts is Map<String, dynamic>
                ? counts.map(
                    (name, value) => MapEntry(name, (value as num).toInt()),
                  )
                : null,
          );
        }),
      );
    });

typedef DashboardDetailQuery = ({
  String kind,
  DashboardFilter filter,
  String? userId,
});

final dashboardDetailProvider = FutureProvider.autoDispose
    .family<Map<String, dynamic>, DashboardDetailQuery>((ref, query) async {
      if (!ref.watch(analyticsAccessProvider)) throw StateError('Forbidden');
      if (![
        'failed-resets',
        'stuck-outbox',
        'user-activity',
        'workers',
        'http-errors',
        'worker-heartbeats',
      ].contains(query.kind)) {
        throw ArgumentError('Invalid dashboard detail');
      }
      if (query.kind == 'user-activity' &&
          !RegExp(r'^05\d{8}$').hasMatch(query.userId ?? '')) {
        throw ArgumentError('Invalid user ID');
      }
      final params = <String, dynamic>{
        if (query.kind == 'failed-resets' || query.kind == 'user-activity' || query.kind == 'http-errors') ...{
          'range': query.filter.range,
          if (query.filter.start != null) 'start': query.filter.start,
          if (query.filter.end != null) 'end': query.filter.end,
        },
        if (query.userId != null) 'userId': query.userId,
      };
      final result = await ref
          .watch(httpClientProvider)
          .get<Map<String, dynamic>>(
            '/api/admin/dashboard/${query.kind}',
            queryParameters: params,
          );
      if (!result.isSuccessful || result.data == null) {
        throw StateError(
          'Dashboard detail request failed (${result.statusCode})',
        );
      }
      return result.data!;
    });
