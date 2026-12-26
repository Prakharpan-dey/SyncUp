import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:syncup/core/theme/theme_mode_provider.dart';
import 'package:syncup/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:syncup/features/auth/presentation/widgets/auth_back.dart';

class _Auth extends AuthViewModel {
  @override
  AuthState build() => const AuthState(status: AuthStatus.unauthenticated);
}

void main() {
  /// Presses Back on [start]; returns whether the app stays open, and where.
  Future<(bool, String)> back(WidgetTester tester, String start,
      {bool guest = false}) async {
    SharedPreferences.setMockInitialValues({
      if (guest) ...{'guest_user_id': 'g', 'guest_mode_active': true},
    });
    final prefs = await SharedPreferences.getInstance();
    final router = GoRouter(initialLocation: start, routes: [
      GoRoute(
          path: '/auth/sign-in',
          builder: (_, _) => const AuthBack(child: Text('sign in'))),
      GoRoute(
          path: '/auth/sign-up',
          builder: (_, _) =>
              const AuthBack(to: '/auth/sign-in', child: Text('sign up'))),
      GoRoute(path: '/profile', builder: (_, _) => const Text('profile')),
    ]);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPrefsProvider.overrideWithValue(prefs),
        authViewModelProvider.overrideWith(_Auth.new),
      ],
      child: MaterialApp.router(routerConfig: router),
    ));
    await tester.pumpAndSettle();
    final handled = await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    return (handled, router.state.uri.path);
  }

  testWidgets('from sign up, back to sign in', (tester) async {
    expect(await back(tester, '/auth/sign-up'), (true, '/auth/sign-in'));
  });

  testWidgets('from sign in, a guest goes back to their tasks', (tester) async {
    expect(await back(tester, '/auth/sign-in', guest: true), (true, '/profile'));
  });

  testWidgets('from sign in, anyone else leaves the app', (tester) async {
    expect((await back(tester, '/auth/sign-in')).$1, isFalse);
  });
}
