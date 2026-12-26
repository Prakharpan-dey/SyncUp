import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart' hide Group, Task;
import 'package:mocktail/mocktail.dart';
import 'package:syncup/core/auth/current_user.dart';
import 'package:syncup/core/error/failures.dart';
import 'package:syncup/features/attendance/domain/entities/subject.dart';
import 'package:syncup/features/attendance/presentation/viewmodels/attendance_viewmodel.dart';
import 'package:syncup/features/feed/presentation/viewmodels/feed_viewmodel.dart';
import 'package:syncup/features/notifications/presentation/viewmodels/notification_viewmodel.dart';
import 'package:syncup/features/social/di/social_providers.dart';
import 'package:syncup/features/social/domain/entities/user_summary.dart';
import 'package:syncup/features/social/domain/repositories/social_repository.dart';
import 'package:syncup/features/social/presentation/viewmodels/social_viewmodel.dart';
import 'package:syncup/features/tasks/domain/entities/task.dart';
import 'package:syncup/features/tasks/presentation/viewmodels/task_viewmodel.dart';

class _MockSocialRepo extends Mock implements SocialRepository {}

class _User extends Notifier<String> {
  @override
  String build() => 'asha';
  void become(String id) => state = id;
}

final _user = NotifierProvider<_User, String>(_User.new);

/// Two people taking turns on one phone, without restarting the app.
void main() {
  final now = DateTime(2026, 12, 26);
  late _MockSocialRepo repo;
  late ProviderContainer container;

  setUp(() {
    repo = _MockSocialRepo();
    container = ProviderContainer(overrides: [
      currentUserIdProvider.overrideWith((ref) => ref.watch(_user)),
      socialRepositoryProvider.overrideWithValue(repo),
    ]);
    addTearDown(container.dispose);
  });

  void nextUser() => container.read(_user.notifier).become('bilal');
  const friend = UserSummary(id: 'f', username: 'f', displayName: 'Friend');

  test('nothing of the last person is left on any screen', () {
    container.read(taskViewModelProvider.notifier).state = TaskListState(tasks: [
      Task(id: 't', userId: 'asha', title: 'Private', createdAt: now, updatedAt: now),
    ]);
    container.read(attendanceViewModelProvider.notifier).state =
        AttendanceState(subjects: [
      Subject(id: 's', userId: 'asha', name: 'Maths', createdAt: now, updatedAt: now),
    ]);
    container.read(socialViewModelProvider.notifier).state =
        const SocialState(friends: [friend], blockedUsers: [friend]);
    container.read(feedViewModelProvider.notifier).state =
        FeedState(currentTab: 'groups', loadedAt: now);
    container.read(notificationViewModelProvider.notifier).state =
        const NotificationState(unreadCount: 4);

    nextUser();

    expect(container.read(taskViewModelProvider).tasks, isEmpty);
    expect(container.read(attendanceViewModelProvider).subjects, isEmpty);
    expect(container.read(socialViewModelProvider).friends, isEmpty);
    expect(container.read(socialViewModelProvider).blockedUsers, isEmpty);
    // Or the Feed tab would count as fresh and not load at all.
    expect(container.read(feedViewModelProvider).loadedAt, isNull);
    expect(container.read(notificationViewModelProvider).unreadCount, 0);
  });

  test('a reply meant for the last person does not reach the next', () async {
    final reply = Completer<Either<Failure, List<UserSummary>>>();
    when(() => repo.getFriends('asha')).thenAnswer((_) => reply.future);
    final load = container
        .read(socialViewModelProvider.notifier)
        .loadFriends('asha')
        .then((_) {}, onError: (_) {});

    nextUser();
    expect(container.read(socialViewModelProvider).isLoading, isFalse);
    reply.complete(const Right([friend]));
    await load;

    expect(container.read(socialViewModelProvider).friends, isEmpty);
  });

  test('the same person keeps what is loaded', () {
    container.read(socialViewModelProvider.notifier).state =
        const SocialState(friends: [friend]);
    container.read(_user.notifier).become('asha');
    expect(container.read(socialViewModelProvider).friends, [friend]);
  });
}
