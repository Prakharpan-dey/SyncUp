import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:syncup/core/di/core_providers.dart';
import 'package:syncup/core/error/failures.dart';
import 'package:syncup/core/network/auth_interceptor.dart';
import 'package:syncup/core/theme/theme_mode_provider.dart';
import 'package:syncup/features/auth/data/models/user_dto.dart';
import 'package:syncup/features/auth/di/auth_providers.dart';
import 'package:syncup/features/auth/domain/entities/user.dart';
import 'package:syncup/features/auth/domain/repositories/auth_repositories.dart';
import 'package:syncup/features/auth/presentation/viewmodels/auth_viewmodel.dart';

class _MockRepo extends Mock implements AuthRepository {}

class _MockInterceptor extends Mock implements AuthInterceptor {}

void main() {
  late _MockRepo repo;
  late ProviderContainer container;
  final user = UserDto.fromJson({
    'id': 'me',
    'email': 'me@example.com',
    'username': 'me',
    'display_name': 'Me',
  }).toDomain();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    repo = _MockRepo();
    final interceptor = _MockInterceptor();
    when(() => interceptor.onSessionExpired)
        .thenAnswer((_) => const Stream.empty());
    container = ProviderContainer(overrides: [
      authRepositoryProvider.overrideWithValue(repo),
      authInterceptorProvider.overrideWithValue(interceptor),
      sharedPrefsProvider.overrideWithValue(prefs),
    ]);
    addTearDown(container.dispose);
  });

  Future<AuthStatus> check(Either<Failure, User?> answer) async {
    when(() => repo.getCurrentUser()).thenAnswer((_) async => answer);
    await container.read(authViewModelProvider.notifier).checkAuthStatus();
    return container.read(authViewModelProvider).status;
  }

  test('not reaching the server does not sign out someone using the app',
      () async {
    expect(await check(Right(user)), AuthStatus.authenticated);

    for (final failure in const [
      NetworkFailure(),
      ServerFailure('Timed out'),
      ServerFailure('Oops', statusCode: 503),
      ServerFailure('Slow down', statusCode: 429),
    ]) {
      expect(await check(Left(failure)), AuthStatus.authenticated,
          reason: '$failure');
    }
    expect(container.read(authViewModelProvider).user, user);
  });

  test('being told the session is over does', () async {
    await check(Right(user));
    expect(await check(const Left(AuthFailure('No', statusCode: 401))),
        AuthStatus.unauthenticated);
  });
}
