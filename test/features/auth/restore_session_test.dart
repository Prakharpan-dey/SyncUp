import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:syncup/core/auth/device_label.dart';
import 'package:syncup/core/auth/guest_data_migrator.dart';
import 'package:syncup/core/auth/local_data_eraser.dart';
import 'package:syncup/core/auth/pending_sign_outs.dart';
import 'package:syncup/core/di/core_providers.dart';
import 'package:syncup/core/network/auth_interceptor.dart';
import 'package:syncup/core/theme/theme_mode_provider.dart';
import 'package:syncup/features/auth/data/datasources/auth_remote_datasource.dart';
import 'package:syncup/features/auth/data/repositories/auth_repository_impl.dart';
import 'package:syncup/features/auth/di/auth_providers.dart';
import 'package:syncup/features/auth/presentation/viewmodels/auth_viewmodel.dart';

class _MockStorage extends Mock implements FlutterSecureStorage {}

class _MockRemote extends Mock implements AuthRemoteDataSource {}

class _MockLabel extends Mock implements DeviceLabelService {}

class _MockSignOuts extends Mock implements PendingSignOuts {}

class _MockEraser extends Mock implements LocalDataEraser {}

class _MockMigrator extends Mock implements GuestDataMigrator {}

String _token(String id) =>
    'h.${base64Url.encode(utf8.encode(jsonEncode({'sub': id})))}.s';

Map<String, dynamic> _profile(String id, String name) => {
      'id': id,
      'email': '$id@example.com',
      'username': id,
      'display_name': name,
    };

DioException _failure([int? status]) {
  final options = RequestOptions(path: '/auth/me');
  return DioException(
    requestOptions: options,
    type: status == null
        ? DioExceptionType.connectionError
        : DioExceptionType.badResponse,
    response: status == null
        ? null
        : Response(requestOptions: options, statusCode: status),
  );
}

void main() {
  late Map<String, String> stored;
  late _MockStorage storage;
  late _MockRemote remote;
  late _MockMigrator migrator;
  late _MockSignOuts signOuts;
  late _MockEraser eraser;
  late ProviderContainer container;

  Future<void> build({String? guestId}) async {
    SharedPreferences.setMockInitialValues({
      if (guestId != null) ...{
        'guest_user_id': guestId,
        'guest_mode_active': true,
      },
    });
    final prefs = await SharedPreferences.getInstance();
    final interceptor = AuthInterceptor(storage);
    container = ProviderContainer(overrides: [
      authRepositoryProvider.overrideWithValue(
          AuthRepositoryImpl(
              remote, storage, _MockLabel(), interceptor, signOuts)),
      authInterceptorProvider.overrideWithValue(interceptor),
      guestDataMigratorProvider.overrideWithValue(migrator),
      localDataEraserProvider.overrideWithValue(eraser),
      sharedPrefsProvider.overrideWithValue(prefs),
    ]);
    addTearDown(container.dispose);
  }

  setUp(() {
    stored = {};
    storage = _MockStorage();
    remote = _MockRemote();
    migrator = _MockMigrator();
    signOuts = _MockSignOuts();
    eraser = _MockEraser();
    when(() => signOuts.deliver(pushToken: any(named: 'pushToken')))
        .thenAnswer((_) async {});
    when(() => signOuts.add(
        refreshToken: any(named: 'refreshToken'),
        accessToken: any(named: 'accessToken'))).thenAnswer((_) async {});
    when(() => storage.read(key: any(named: 'key'))).thenAnswer(
        (i) async => stored[i.namedArguments[#key] as String]);
    when(() => storage.write(
        key: any(named: 'key'),
        value: any(named: 'value'))).thenAnswer((i) async {
      stored[i.namedArguments[#key] as String] =
          i.namedArguments[#value] as String;
    });
    when(() => storage.delete(key: any(named: 'key'))).thenAnswer(
        (i) async => stored.remove(i.namedArguments[#key]));
    when(() => migrator.migrate(
        guestId: any(named: 'guestId'),
        accountId: any(named: 'accountId'))).thenAnswer((_) async => 0);
  });

  AuthState state() => container.read(authViewModelProvider);
  AuthViewModel vm() => container.read(authViewModelProvider.notifier);
  void signedInAs(String id, {Map<String, dynamic>? profile}) => stored.addAll({
        'access_token': _token(id),
        'refresh_token': 'r',
        if (profile != null) 'profile': jsonEncode(profile),
      });

  test('opens as the saved user before the server has answered', () async {
    signedInAs('a', profile: _profile('a', 'Asha'));
    final answer = Completer<Map<String, dynamic>>();
    when(() => remote.getMe()).thenAnswer((_) => answer.future);
    await build();

    await vm().restoreSession();
    expect(state().status, AuthStatus.authenticated);
    expect(state().user?.displayName, 'Asha');

    answer.complete({'user': _profile('a', 'Asha Rao')});
    await pumpEventQueue();
    expect(state().user?.displayName, 'Asha Rao');
    expect(jsonDecode(stored['profile']!)['display_name'], 'Asha Rao');
  });

  test('stays signed in offline, and catches up when asked again', () async {
    signedInAs('a', profile: _profile('a', 'Asha'));
    when(() => remote.getMe()).thenThrow(_failure());
    await build();
    await vm().restoreSession();
    await pumpEventQueue();
    expect(state().status, AuthStatus.authenticated);

    when(() => remote.getMe())
        .thenAnswer((_) async => {'user': _profile('a', 'Asha Rao')});
    await vm().refreshUserIfStale();
    expect(state().user?.displayName, 'Asha Rao');

    clearInteractions(remote);
    await vm().refreshUserIfStale();
    verifyNever(() => remote.getMe());
  });

  for (final (name, profile) in [
    ('none was saved, as in 1.0.1', null),
    ('it is someone else\'s', _profile('b', 'Bilal')),
    ('it is unreadable', {'id': 7}),
  ]) {
    test('goes by the session alone when the profile is no use: $name',
        () async {
      signedInAs('a', profile: profile);
      when(() => remote.getMe()).thenThrow(_failure(503));
      await build();
      await vm().restoreSession();
      await pumpEventQueue();

      expect(state().status, AuthStatus.authenticated);
      expect(state().user?.id, 'a');
      expect(state().user?.displayName, isNot('Bilal'));
      expect(state().user?.privacySharingDefault, 'none');
    });
  }

  for (final status in [401, 404]) {
    test('a session the server no longer knows ($status) is ended and forgotten',
        () async {
      signedInAs('a', profile: _profile('a', 'Asha'));
      when(() => remote.getMe()).thenThrow(_failure(status));
      await build();
      await vm().restoreSession();
      await pumpEventQueue();

      expect(state().status, AuthStatus.unauthenticated);
      expect(state().error, sessionExpiredMessage);
      expect(stored, isEmpty);
    });
  }

  test('signing out while it checks is not undone by the answer', () async {
    signedInAs('a', profile: _profile('a', 'Asha'));
    final answer = Completer<Map<String, dynamic>>();
    when(() => remote.getMe()).thenAnswer((_) => answer.future);
    await build();
    await vm().restoreSession();

    await container.read(authInterceptorProvider).clearTokens();
    container.read(authViewModelProvider.notifier).state =
        const AuthState(status: AuthStatus.unauthenticated);
    answer.complete({'user': _profile('a', 'Asha Rao')});
    await pumpEventQueue();

    expect(state().status, AuthStatus.unauthenticated);
    expect(stored, isEmpty, reason: 'their profile is not left behind');
  });

  test('storage that cannot be read means signed out, not stuck', () async {
    when(() => storage.read(key: any(named: 'key')))
        .thenThrow(Exception('BadPaddingException'));
    await build();
    await container.read(authInterceptorProvider).loadToken();
    await vm().restoreSession();
    expect(state().status, AuthStatus.unauthenticated);
  });

  test('no session: sign-in, or back to being a guest', () async {
    await build();
    await vm().restoreSession();
    expect(state().status, AuthStatus.unauthenticated);

    await build(guestId: 'g');
    await vm().restoreSession();
    expect(state().status, AuthStatus.guest);
  });

  test('work done as a guest while locked out comes along', () async {
    signedInAs('a', profile: _profile('a', 'Asha'));
    when(() => remote.getMe()).thenThrow(_failure());
    await build(guestId: 'g');
    await vm().restoreSession();

    verify(() => migrator.migrate(guestId: 'g', accountId: 'a')).called(1);
    expect(state().status, AuthStatus.authenticated);
  });

  group('signing out', () {
    Future<void> signedIn() async {
      signedInAs('a', profile: _profile('a', 'Asha'));
      when(() => remote.getMe()).thenThrow(_failure());
      await build();
      await vm().restoreSession();
      await pumpEventQueue();
    }

    test('finishes without the server, and leaves the session to be ended',
        () async {
      await signedIn();
      // Never completes, like a server that does not answer.
      when(() => signOuts.deliver(pushToken: any(named: 'pushToken')))
          .thenAnswer((_) => Completer<void>().future);

      await vm().logout();

      expect(state().status, AuthStatus.unauthenticated);
      expect(state().error, isNull);
      expect(stored, isEmpty);
      verify(() => signOuts.add(
          refreshToken: 'r', accessToken: _token('a'))).called(1);
    });

    test('finishes even if the sign-out cannot be noted', () async {
      await signedIn();
      when(() => signOuts.add(
          refreshToken: any(named: 'refreshToken'),
          accessToken: any(named: 'accessToken'))).thenThrow(Exception('full'));

      await vm().logout();

      expect(state().status, AuthStatus.unauthenticated);
      expect(stored, isEmpty);
    });

    test('keeps their work on the phone; deleting the account does not',
        () async {
      await signedIn();
      when(() => remote.deleteAccount('wrong')).thenThrow(_failure(403));
      expect(await vm().deleteAccount('wrong'), isFalse);
      verifyNever(() => eraser.erase(any()));

      when(() => remote.deleteAccount('right')).thenAnswer((_) async {});
      expect(await vm().deleteAccount('right'), isTrue);
      verify(() => eraser.erase('a')).called(1);

      await signedIn();
      clearInteractions(eraser);
      await vm().logout();
      verifyNever(() => eraser.erase(any()));
    });

    test('everywhere stays signed in when the server cannot be reached',
        () async {
      await signedIn();
      when(() => remote.logoutAll()).thenThrow(_failure());

      final result = await container.read(authRepositoryProvider).logoutAll();

      expect(result.isLeft(), isTrue);
      expect(stored, contains('refresh_token'));
    });
  });
}
