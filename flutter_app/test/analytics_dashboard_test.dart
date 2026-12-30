import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mocktail/mocktail.dart';
import 'package:tzmc_push/core/api/http_client.dart';
import 'package:tzmc_push/core/realtime/realtime_transport_service.dart';
import 'package:tzmc_push/features/analytics_dashboard/data/dashboard_data.dart';
import 'package:tzmc_push/features/analytics_dashboard/presentation/dashboard_screen.dart';
import 'package:tzmc_push/features/auth/presentation/auth_state.dart';

class FakeRealtimeTransport extends RealtimeTransportService {
  final invalidations = StreamController<void>.broadcast();

  @override
  Stream<void> get analyticsInvalidation$ => invalidations.stream;
}

class MockHttpClient extends Mock implements HttpClient {}

void main() {
  const filter = (range: '7d', start: null, end: null, platform: null, department: null);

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

  test('scoped filters are sent only to breakdowns', () async {
    final client = MockHttpClient();
    when(() => client.get<Map<String, dynamic>>(any(), queryParameters: any(named: 'queryParameters')))
      .thenAnswer((invocation) async {
        final path = invocation.positionalArguments.first as String;
        final data = path.endsWith('/summary')
          ? {'users': {'total': 0, 'approved': 0, 'statusZero': 0, 'registered': 0, 'previousRegistered': 0}}
          : path.endsWith('/timeseries') ? {'registration': []} : {
              'sections': <String, dynamic>{}, 'unmeasured': ['pushDeliveryCtr']
            };
        return Response<Map<String, dynamic>>(requestOptions: RequestOptions(path: path), statusCode: 200, data: data);
      });
    final container = ProviderContainer(overrides: [
      currentUserProvider.overrideWithValue('0546799693'),
      isUserRestrictedProvider.overrideWithValue(false),
      analyticsPermissionProvider.overrideWithValue(true),
      httpClientProvider.overrideWithValue(client),
    ]);
    addTearDown(container.dispose);
    final result = await container.read(dashboardDataProvider(
      (range: '7d', start: null, end: null, platform: 'ios', department: 'IT')).future);
    expect(result.unmeasured, ['pushDeliveryCtr']);
    final calls = verify(() => client.get<Map<String, dynamic>>(
      captureAny(), queryParameters: captureAny(named: 'queryParameters'))).captured;
    final queries = <String, Map<String, dynamic>>{};
    for (var index = 0; index < calls.length; index += 2) {
      queries[calls[index] as String] = calls[index + 1] as Map<String, dynamic>;
    }
    expect(queries['/api/admin/dashboard/breakdowns'], {'range': '7d', 'platform': 'ios', 'department': 'IT'});
    expect(queries['/api/admin/dashboard/summary'], {'range': '7d'});
    expect(queries['/api/admin/dashboard/timeseries'], {'range': '7d'});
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

  testWidgets('scoped filters update dashboard requests', (tester) async {
    const ios = (range: '7d', start: null, end: null, platform: 'ios', department: null);
    const scoped = (range: '7d', start: null, end: null, platform: 'ios', department: 'IT');
    const data = DashboardData(total: 0, approved: 0, statusZero: 0, registered: 0,
      previousRegistered: 0, registration: []);
    var scopedLoads = 0;
    await tester.pumpWidget(ProviderScope(
      overrides: [
        currentUserProvider.overrideWithValue('0546799693'),
        isUserRestrictedProvider.overrideWithValue(false),
        analyticsPermissionProvider.overrideWithValue(true),
        for (final item in [filter, ios, scoped])
          dashboardHeatmapProvider(item).overrideWith((ref) async => List.generate(
            168, (index) => MessageHeatmapCell(index ~/ 24, index % 24, 0))),
        dashboardDataProvider(filter).overrideWith((ref) async => data),
        dashboardDataProvider(ios).overrideWith((ref) async => data),
        dashboardDataProvider(scoped).overrideWith((ref) async { scopedLoads++; return data; }),
      ],
      child: const MaterialApp(home: AnalyticsDashboardScreen()),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('ios').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'IT');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(scopedLoads, 1);
    expect(find.text('Applied department: IT'), findsOneWidget);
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
                registration: [RegistrationPoint('2026-12-29', 2), RegistrationPoint('2026-12-30', 1)],
                unmeasured: ['pushDeliveryCtr'],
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
      final contentScroll = find.descendant(
        of: find.byType(ListView).first,
        matching: find.byType(Scrollable),
      ).first;
      final slider = find.byKey(const ValueKey('registration-slider'));
      await tester.scrollUntilVisible(slider, 300, scrollable: contentScroll);
      expect(tester.widget<Slider>(slider).semanticFormatterCallback!(1), '2026-12-30: 1');
      final chart = find.byKey(const ValueKey('registration-chart'));
      await tester.ensureVisible(chart);
      final rect = tester.getRect(chart);
      await tester.tapAt(Offset(rect.right - 2, rect.center.dy));
      await tester.pumpAndSettle();
      expect(find.text('2026-12-30: 1'), findsOneWidget);
      tester.widget<Slider>(slider).onChanged!(0);
      await tester.pumpAndSettle();
      expect(find.text('2026-12-29: 2'), findsOneWidget);
      tester.widget<Slider>(slider).onChanged!(1);
      await tester.pumpAndSettle();
      expect(find.text('2026-12-30: 1'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Message peak hours (UTC)'),
        300,
        scrollable: contentScroll,
      );
      expect(find.text('Message peak hours (UTC)'), findsOneWidget);
      expect(find.byTooltip('Mon 00:00 UTC: 3'), findsOneWidget);
      final coverage = find.text('Metrics not collected');
      await tester.scrollUntilVisible(coverage, 300, scrollable: contentScroll);
      await Scrollable.ensureVisible(tester.element(coverage), alignment: 0.5);
      await tester.pumpAndSettle();
      await tester.tap(coverage);
      await tester.pumpAndSettle();
      expect(find.text('Push delivery and open rate'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Reset stages'),
        300,
        scrollable: contentScroll,
      );
      expect(find.text('Reset stages'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Message receipt status'),
        300,
        scrollable: contentScroll,
      );
      expect(
        find.text('Messages sent: 3  ·  Delivered records: 2'),
        findsOneWidget,
      );
      await tester.scrollUntilVisible(
        find.text('Worker stream (current snapshot)'),
        300,
        scrollable: contentScroll,
      );
      expect(find.text('Undelivered stream entries: 7'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
