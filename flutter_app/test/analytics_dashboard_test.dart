import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tzmc_push/features/analytics_dashboard/data/dashboard_data.dart';
import 'package:tzmc_push/features/analytics_dashboard/presentation/dashboard_screen.dart';
import 'package:tzmc_push/features/auth/presentation/auth_state.dart';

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
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentUserProvider.overrideWithValue(user),
            isUserRestrictedProvider.overrideWithValue(false),
            analyticsPermissionProvider.overrideWithValue(true),
            dashboardDataProvider(filter).overrideWith(
              (ref) async => const DashboardData(
                total: 3,
                approved: 2,
                statusZero: 1,
                registered: 1,
                registration: [RegistrationPoint('2026-12-30', 1)],
              ),
            ),
          ],
          child: const MaterialApp(home: AnalyticsDashboardScreen()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Executive activity'), findsOneWidget);
      expect(find.text('Total subscribers'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
