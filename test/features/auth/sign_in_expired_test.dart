import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:syncup/core/auth/guest_session.dart';
import 'package:syncup/features/auth/presentation/screens/sign_in_screen.dart';
import 'package:syncup/features/auth/presentation/viewmodels/auth_viewmodel.dart';

import '../../helpers/pump.dart';

class _FixedAuth extends AuthViewModel {
  _FixedAuth(this.message);
  final String message;

  @override
  AuthState build() =>
      AuthState(status: AuthStatus.unauthenticated, error: message);
}

class _NotGuest extends GuestSession {
  @override
  String? build() => null;
}

void main() {
  Future<void> open(WidgetTester tester, String message) async {
    final container = ProviderContainer(overrides: [
      guestSessionProvider.overrideWith(_NotGuest.new),
      authViewModelProvider.overrideWith(() => _FixedAuth(message)),
    ]);
    addTearDown(container.dispose);
    await pumpScreen(tester, const SignInScreen(), container: container);
    await tester.pumpAndSettle();
  }

  testWidgets('says that the session expired', (tester) async {
    await open(tester, sessionExpiredMessage);
    expect(find.text(sessionExpiredMessage), findsOneWidget);
  });

  testWidgets('drops an error left by another screen', (tester) async {
    await open(tester, 'Username already taken');
    expect(find.text('Username already taken'), findsNothing);
  });
}
