import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tzmc_push/core/realtime/realtime_transport_service.dart';
import 'package:tzmc_push/features/analytics_dashboard/data/dashboard_data.dart';
import 'package:tzmc_push/features/analytics_dashboard/presentation/dashboard_screen.dart';
import 'package:tzmc_push/features/auth/presentation/auth_state.dart';

class FakeRealtimeTransport extends RealtimeTransportService {
  final invalidations = StreamController<void>.broadcast();

  @override
  Stream<void> get analyticsInvalidation$ => invalidations.stream;
}

void main() {
  const filter = (range: '7d', start: null, end: null);

  test('unauthorized provider cannot obtain an HTTP client', () async {
    final container = ProviderContainer(
      overrides: [
        currentUserProvider.overrideWithValue('0500000000'),
        isUserRestrictedProvider.overrideWithValue(false),
        analyticsPermissionProvider.overrideWithValue(false),
      ],
    );
    addTearDown(container.dispose);
    await expectLater(
      container.read(dashboardDataProvider(filter).future),
      throwsA(isA<StateError>()),
    );
    await expectLater(
      container.read(dashboardHeatmapProvider(filter).future),
      throwsA(isA<StateError>()),
    );
  });

  test('restricted accounts do not gain analytics access', () {
    final container = ProviderContainer(
      overrides: [
        currentUserProvider.overrideWithValue('0546799693'),
        isUserRestrictedProvider.overrideWithValue(true),
        analyticsPermissionProvider.overrideWithValue(true),
      ],
    );
    addTearDown(container.dispose);
    expect(container.read(analyticsAccessProvider), isFalse);
  });

  testWidgets('dashboard denies non-admin users on direct navigation', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          currentUserProvider.overrideWithValue('0500000000'),
          isUserRestrictedProvider.overrideWithValue(false),
          analyticsPermissionProvider.overrideWithValue(false),
        ],
        child: const MaterialApp(home: AnalyticsDashboardScreen()),
      ),
    );
    expect(find.text('Access denied'), findsOneWidget);
    expect(find.text('Executive activity'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  for (final user in ['0546799693', '0505203520']) {
    testWidgets('authorized user $user can see measured results', (
      tester,
    ) async {
      final realtime = FakeRealtimeTransport();
      addTearDown(realtime.invalidations.close);
      addTearDown(realtime.dispose);
      var loads = 0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            realtimeTransportServiceProvider.overrideWithValue(realtime),
            currentUserProvider.overrideWithValue(user),
            isUserRestrictedProvider.overrideWithValue(false),
            analyticsPermissionProvider.overrideWithValue(true),
            dashboardHeatmapProvider(filter).overrideWith(
              (ref) async => List.generate(
                168,
                (index) => MessageHeatmapCell(
                  index ~/ 24,
                  index % 24,
                  index == 0 ? 3 : 0,
                ),
              ),
            ),
            dashboardDataProvider(filter).overrideWith(
              (ref) async {
                loads += 1;
                return const DashboardData(
                total: 3,
                approved: 2,
                statusZero: 1,
                registered: 1,
                previousRegistered: 3,
                registeredToday: 1,
                registeredLast7Days: 2,
                registeredLast30Days: 3,
                registration: [RegistrationPoint('2026-12-30', 1)],
                sections: {
                  'passwordReset': {
                    'requested': 3,
                    'birthYearVerified': 2,
                    'smsVerified': 1,
                    'encrypted': 1,
                    'adSuccess': 1,
                  },
                  'messages': {
                    'sent': 3,
                    'delivered': 2,
                    'read': 1,
                    'unread': 2,
                  },
                  'workerStream': {'streamLag': 7},
                },
                );
              },
            ),
          ],
          child: const MaterialApp(home: AnalyticsDashboardScreen()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Executive activity'), findsOneWidget);
      final initialLoads = loads;
      realtime.invalidations.add(null);
      await tester.pumpAndSettle();
      expect(loads, initialLoads + 1);
      expect(find.text('Total subscribers'), findsOneWidget);
      expect(find.text('New today (UTC)'), findsOneWidget);
      expect(find.text('-2 vs previous period'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Message peak hours (UTC)'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Message peak hours (UTC)'), findsOneWidget);
      expect(find.byTooltip('Mon 00:00 UTC: 3'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Reset stages'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Reset stages'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Message receipt status'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(
        find.text('Messages sent: 3  ·  Delivered records: 2'),
        findsOneWidget,
      );
      await tester.scrollUntilVisible(
        find.text('Worker stream (current snapshot)'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Undelivered stream entries: 7'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
