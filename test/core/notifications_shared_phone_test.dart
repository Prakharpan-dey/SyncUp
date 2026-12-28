import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:syncup/core/notifications/notification_service.dart';
import 'package:syncup/core/notifications/push_service.dart';
import 'package:syncup/features/auth/di/auth_providers.dart';
import 'package:syncup/features/auth/domain/entities/user.dart';
import 'package:syncup/features/auth/domain/repositories/auth_repositories.dart';
import 'package:syncup/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:syncup/features/tasks/domain/entities/task.dart';
import 'package:syncup/features/tasks/domain/services/task_notification_scheduler.dart';

class _MockMessaging extends Mock implements FirebaseMessaging {}

class _MockSettings extends Mock implements NotificationSettings {}

class _MockRepo extends Mock implements AuthRepository {}

class _MockNotifications extends Mock implements NotificationService {}

class _Auth extends AuthViewModel {
  @override
  AuthState build() => const AuthState(status: AuthStatus.unauthenticated);

  void become(String id) => state = AuthState(
        status: AuthStatus.authenticated,
        user: User(id: id, username: id, displayName: id, email: '$id@x.com'),
      );
  void signOut() =>
      state = const AuthState(status: AuthStatus.unauthenticated);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('push', () {
    late _MockMessaging messaging;
    late _MockRepo repo;
    late StreamController<String> newTokens;
    late List<String> registeredFor;
    late _Auth auth;
    late PushService push;

    setUp(() {
      messaging = _MockMessaging();
      repo = _MockRepo();
      newTokens = StreamController<String>.broadcast();
      registeredFor = [];
      auth = _Auth();
      final settings = _MockSettings();
      when(() => settings.authorizationStatus)
          .thenReturn(AuthorizationStatus.authorized);
      when(() => messaging.getNotificationSettings())
          .thenAnswer((_) async => settings);
      when(() => messaging.getToken()).thenAnswer((_) async => 'this-phone');
      when(() => messaging.getInitialMessage()).thenAnswer((_) async => null);
      when(() => messaging.onTokenRefresh).thenAnswer((_) => newTokens.stream);

      late ProviderContainer container;
      when(() => repo.registerDevice(
          fcmToken: any(named: 'fcmToken'),
          platform: any(named: 'platform'))).thenAnswer((_) async {
        registeredFor.add(container.read(authViewModelProvider).user!.id);
      });
      final service = Provider((ref) => PushService(ref, messaging: messaging));
      container = ProviderContainer(overrides: [
        authRepositoryProvider.overrideWithValue(repo),
        authViewModelProvider.overrideWith(() => auth),
      ]);
      addTearDown(container.dispose);
      container.read(authViewModelProvider);
      push = container.read(service);
    });

    test('each person who signs in is registered, without a restart', () async {
      auth.become('asha');
      await push.start();
      auth.signOut();
      auth.become('bilal');
      await push.start();

      expect(registeredFor, ['asha', 'bilal']);
      verify(() => messaging.onTokenRefresh).called(1);
    });

    test('a new token while signed out is registered to no one', () async {
      auth.become('asha');
      await push.start();
      auth.signOut();
      newTokens.add('new');
      await pumpEventQueue();
      expect(registeredFor, ['asha']);
    });

    group('before notifications are allowed', () {
      late AuthorizationStatus status;

      setUp(() {
        final settings = _MockSettings();
        when(() => settings.authorizationStatus).thenAnswer((_) => status);
        when(() => messaging.getNotificationSettings())
            .thenAnswer((_) async => settings);
        when(() => messaging.requestPermission()).thenAnswer((_) async {
          status = AuthorizationStatus.authorized;
          return settings;
        });
      });

      // Allowing them in the phone's settings tells the app nothing, so the
      // server has to know the phone already.
      for (final answer in [
        AuthorizationStatus.notDetermined,
        AuthorizationStatus.denied,
      ]) {
        test('signing in registers the phone all the same (${answer.name})',
            () async {
          status = answer;
          auth.become('asha');
          await push.start();

          expect(registeredFor, ['asha']);
          verify(() => messaging.onTokenRefresh).called(1);
          verifyNever(() => messaging.requestPermission());
        });
      }

      test('allowing them inside the app does not listen a second time',
          () async {
        status = AuthorizationStatus.notDetermined;
        auth.become('asha');
        await push.start();

        expect(await push.requestPermissionAndRegister(), isTrue);
        expect(registeredFor, isNotEmpty);
        verify(() => messaging.onTokenRefresh).called(1);
      });
    });
  });

  group('a registration that failed', () {
    late _MockMessaging messaging;
    late _MockRepo repo;
    late StreamController<String> newTokens;
    late List<String> registered;
    late _Auth auth;
    late PushService push;
    late bool online;
    Completer<void>? slow;

    setUp(() {
      messaging = _MockMessaging();
      repo = _MockRepo();
      newTokens = StreamController<String>.broadcast();
      registered = [];
      auth = _Auth();
      online = true;
      slow = null;
      when(() => messaging.getToken()).thenAnswer((_) async => 'this-phone');
      when(() => messaging.getInitialMessage()).thenAnswer((_) async => null);
      when(() => messaging.onTokenRefresh).thenAnswer((_) => newTokens.stream);

      late ProviderContainer container;
      when(() => repo.registerDevice(
          fcmToken: any(named: 'fcmToken'),
          platform: any(named: 'platform'))).thenAnswer((call) async {
        final who = container.read(authViewModelProvider).user!.id;
        await slow?.future;
        if (!online) throw Exception('no connection');
        registered.add('$who ${call.namedArguments[#fcmToken]}');
      });
      final service = Provider((ref) => PushService(ref, messaging: messaging));
      container = ProviderContainer(overrides: [
        authRepositoryProvider.overrideWithValue(repo),
        authViewModelProvider.overrideWith(() => auth),
      ]);
      addTearDown(container.dispose);
      container.read(authViewModelProvider);
      push = container.read(service);
    });

    test('is tried again until it works, and then left alone', () async {
      online = false;
      auth.become('asha');
      await push.start();
      await push.retry();
      expect(registered, isEmpty);

      online = true;
      await push.retry();
      await push.retry();
      expect(registered, ['asha this-phone']);
      verify(() => messaging.onTokenRefresh).called(1);
    });

    test('because Google gave no token is tried again too', () async {
      when(() => messaging.getToken()).thenThrow(Exception('unavailable'));
      auth.become('asha');
      await push.start();

      when(() => messaging.getToken()).thenAnswer((_) async => null);
      await push.retry();

      when(() => messaging.getToken()).thenAnswer((_) async => 'this-phone');
      await push.retry();
      expect(registered, ['asha this-phone']);
    });

    test('for a token that changed later is tried again', () async {
      auth.become('asha');
      await push.start();
      online = false;
      newTokens.add('changed');
      await pumpEventQueue();

      online = true;
      when(() => messaging.getToken()).thenAnswer((_) async => 'changed');
      await push.retry();
      expect(registered, ['asha this-phone', 'asha changed']);
    });

    // Signing out removed this phone from the account, so having registered
    // before says nothing about now.
    test('on signing back in is tried again', () async {
      auth.become('asha');
      await push.start();
      auth.signOut();
      online = false;
      auth.become('asha');
      await push.start();

      online = true;
      await push.retry();
      expect(registered, ['asha this-phone', 'asha this-phone']);
    });

    test('is not tried for someone who has signed out', () async {
      online = false;
      auth.become('asha');
      await push.start();
      auth.signOut();
      online = true;
      await push.retry();
      expect(registered, isEmpty);
    });

    test('is not doubled up while one is still on its way', () async {
      slow = Completer<void>();
      auth.become('asha');
      final starting = push.start();
      await pumpEventQueue();
      await push.retry();
      slow!.complete();
      await starting;
      expect(registered, ['asha this-phone']);
    });
  });

  group('reminders', () {
    late _MockNotifications notifications;
    late Set<int> scheduled;
    late TaskNotificationScheduler scheduler;
    final now = DateTime(2026, 12, 26, 9);
    Task task(int i) => Task(
          id: 't$i',
          userId: 'asha',
          title: 'Private $i',
          dueDate: DateTime(2026, 12, 26),
          dueMinutes: 600 + i,
          createdAt: now,
          updatedAt: now,
        );

    setUp(() {
      notifications = _MockNotifications();
      scheduled = {};
      registerFallbackValue(now);
      when(() => notifications.pending()).thenAnswer((_) async => [
            for (final id in scheduled)
              PendingNotificationRequest(id, null, null, null),
          ]);
      when(() => notifications.cancel(any())).thenAnswer(
          (i) async => scheduled.remove(i.positionalArguments.single));
      when(() => notifications.cancelAll())
          .thenAnswer((_) async => scheduled.clear());
      when(() => notifications.scheduleAt(
          id: any(named: 'id'),
          when: any(named: 'when'),
          title: any(named: 'title'),
          body: any(named: 'body'),
          payload: any(named: 'payload'))).thenAnswer((i) async {
        await Future<void>.delayed(const Duration(milliseconds: 1));
        scheduled.add(i.namedArguments[#id] as int);
        return true;
      });
      scheduler = TaskNotificationScheduler(notifications);
    });

    test('signing out while they are being scheduled leaves none', () async {
      final syncing = scheduler.sync([for (var i = 0; i < 20; i++) task(i)],
          remindersEnabled: true, now: now);
      await Future<void>.delayed(const Duration(milliseconds: 8));
      await scheduler.clear();
      await syncing;
      expect(scheduled, isEmpty);
    });

    test('the next person\'s are not caught up in it', () async {
      await scheduler.sync([task(1)], remindersEnabled: true, now: now);
      final clearing = scheduler.clear();
      final next =
          scheduler.sync([task(2), task(3)], remindersEnabled: true, now: now);
      await Future.wait([clearing, next]);
      expect(scheduled, hasLength(2));
    });
  });
}
