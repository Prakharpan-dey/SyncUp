import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:syncup/core/auth/current_user.dart';
import 'package:syncup/core/theme/app_theme.dart';
import 'package:syncup/core/widgets/loading_skeleton.dart';
import 'package:syncup/features/feed/presentation/screens/feed_screen.dart';
import 'package:syncup/features/feed/presentation/viewmodels/feed_viewmodel.dart';
import 'package:syncup/features/notifications/presentation/screens/notification_centre_screen.dart';
import 'package:syncup/features/notifications/presentation/viewmodels/notification_viewmodel.dart';
import 'package:syncup/features/social/presentation/screens/friend_requests_screen.dart';
import 'package:syncup/features/social/presentation/screens/group_list_screen.dart';
import 'package:syncup/features/social/presentation/viewmodels/social_viewmodel.dart';

/// Each stays in the state it is given: nothing reaches for the network.
class _Feed extends FeedViewModel {
  _Feed(this.loading);
  final bool loading;

  @override
  FeedState build() => FeedState(isLoading: loading);

  @override
  Future<void> loadFeed({String tab = 'friends'}) async {}
}

int _reloads = 0;

class _Social extends SocialViewModel {
  _Social(this.loading);
  final bool loading;

  @override
  SocialState build() => SocialState(isLoading: loading);

  @override
  Future<void> loadFriends(String userId) async => _reloads++;

  @override
  Future<void> loadPendingRequests(String userId) async {}

  @override
  Future<void> loadGroups(String userId) async {}

  @override
  Future<void> loadMyInvites() async {}
}

class _Notifications extends NotificationViewModel {
  _Notifications(this.loading);
  final bool loading;

  @override
  NotificationState build() => NotificationState(isLoading: loading);

  @override
  Future<void> loadNotifications() async {}
}

/// Lists that come from the server show the shape of what is coming, not a
/// spinner. Tasks and attendance are read from the phone and never wait.
void main() {
  Future<void> open(
    WidgetTester tester,
    Widget screen, {
    bool loading = true,
    bool dark = false,
  }) async {
    // A small phone with the text turned up, where a fixed layout breaks.
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = loading ? 2 : 1;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    await tester.pumpWidget(ProviderScope(
      overrides: [
        currentUserIdProvider.overrideWithValue('me'),
        feedViewModelProvider.overrideWith(() => _Feed(loading)),
        socialViewModelProvider.overrideWith(() => _Social(loading)),
        notificationViewModelProvider
            .overrideWith(() => _Notifications(loading)),
      ],
      child: MaterialApp.router(
        theme: dark ? AppTheme.dark : AppTheme.light,
        routerConfig: GoRouter(
          routes: [GoRoute(path: '/', builder: (_, _) => screen)],
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 100));
  }

  const screens = <String, Widget>{
    'the feed': FeedScreen(),
    'friend requests': FriendRequestsScreen(),
    'groups': GroupListScreen(),
    'notifications': NotificationCentreScreen(),
  };

  for (final MapEntry(key: name, value: screen) in screens.entries) {
    testWidgets('$name: placeholders while it loads', (tester) async {
      await open(tester, screen);
      expect(find.byType(LoadingSkeletonList), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    testWidgets('$name: also on a dark phone', (tester) async {
      await open(tester, screen, dark: true);
      expect(find.byType(LoadingSkeletonList), findsOneWidget);
    });

    testWidgets('$name: none once it has loaded', (tester) async {
      await open(tester, screen, loading: false);
      expect(find.byType(LoadingSkeletonList), findsNothing);
    });
  }

  testWidgets('the friends tab has them too', (tester) async {
    await open(tester, const FriendRequestsScreen());
    await tester.tap(find.textContaining('FRIENDS ('));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(LoadingSkeletonList), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('and can still be pulled to try again', (tester) async {
    await open(tester, const FriendRequestsScreen());
    _reloads = 0;
    await tester.fling(
        find.byType(LoadingSkeletonList), const Offset(0, 300), 1000);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(_reloads, 1);
  });
}
