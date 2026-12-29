import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';
import 'package:mocktail/mocktail.dart';
import 'package:syncup/core/auth/current_user.dart';
import 'package:syncup/core/error/failures.dart';
import 'package:syncup/features/feed/di/feed_providers.dart';
import 'package:syncup/features/feed/domain/entities/feed_item.dart';
import 'package:syncup/features/feed/domain/repositories/feed_repository.dart';
import 'package:syncup/features/feed/presentation/viewmodels/feed_viewmodel.dart';

typedef _Page = Either<Failure, ({List<FeedItem> items, String? nextCursor})>;

class _MockFeedRepo extends Mock implements FeedRepository {}

FeedItem item({
  String id = 'item-1',
  int reactionCount = 0,
  bool reacted = false,
  FeedVisibility visibility = FeedVisibility.friends,
  String? groupName,
}) =>
    FeedItem(
      id: id,
      actorId: 'actor-1',
      actorName: 'Alex Dsouza',
      type: FeedItemType.taskCompleted,
      title: 'Finish DBMS assignment',
      visibility: visibility,
      groupName: groupName,
      reactionCount: reactionCount,
      reacted: reacted,
      createdAt: DateTime(2026, 8, 31),
    );

void main() {
  late _MockFeedRepo repo;
  late ProviderContainer container;

  FeedViewModel vm() => container.read(feedViewModelProvider.notifier);
  FeedState state() => container.read(feedViewModelProvider);

  setUp(() {
    repo = _MockFeedRepo();
    container = ProviderContainer(
      overrides: [
        feedRepositoryProvider.overrideWithValue(repo),
        currentUserIdProvider.overrideWithValue('me'),
      ],
    );
  });

  tearDown(() => container.dispose());

  void stubFeed(List<FeedItem> items, {String? cursor}) {
    when(() => repo.getFeed(
          tab: any(named: 'tab'),
          cursor: any(named: 'cursor'),
          limit: any(named: 'limit'),
        )).thenAnswer((_) async => Right((items: items, nextCursor: cursor)));
  }

  group('reactToItem', () {
    /// Reacting is a server-side toggle now, so the client cannot infer the
    /// result. Incrementing locally — as it used to — drifts the moment anyone
    /// toggles, and would show 1 for a tap that actually removed a reaction.
    test('adopts the count the server reports rather than incrementing', () async {
      stubFeed([item(reactionCount: 5, reacted: false)]);
      await vm().loadFeed();

      when(() => repo.react('item-1', '❤️'))
          .thenAnswer((_) async => const Right((reacted: true, count: 6)));

      await vm().reactToItem('item-1', '❤️');

      expect(state().items.first.reactionCount, 6);
      expect(state().items.first.reacted, isTrue);
    });

    test('applies a decrement when the reaction was withdrawn', () async {
      stubFeed([item(reactionCount: 3, reacted: true)]);
      await vm().loadFeed();

      when(() => repo.react('item-1', '❤️'))
          .thenAnswer((_) async => const Right((reacted: false, count: 2)));

      await vm().reactToItem('item-1', '❤️');

      expect(state().items.first.reactionCount, 2);
      expect(state().items.first.reacted, isFalse);
    });

    test('touches only the item that was reacted to', () async {
      stubFeed([
        item(id: 'a', reactionCount: 1),
        item(id: 'b', reactionCount: 7),
      ]);
      await vm().loadFeed();

      when(() => repo.react('a', '❤️'))
          .thenAnswer((_) async => const Right((reacted: true, count: 2)));

      await vm().reactToItem('a', '❤️');

      expect(state().items.firstWhere((i) => i.id == 'a').reactionCount, 2);
      expect(state().items.firstWhere((i) => i.id == 'b').reactionCount, 7);
    });

    test('leaves the count alone when the call fails', () async {
      stubFeed([item(reactionCount: 4, reacted: false)]);
      await vm().loadFeed();

      when(() => repo.react('item-1', '❤️'))
          .thenAnswer((_) async => const Left(NetworkFailure('offline')));

      await vm().reactToItem('item-1', '❤️');

      expect(state().items.first.reactionCount, 4);
      expect(state().items.first.reacted, isFalse);
      expect(state().error, isNotNull);
    });

    test('preserves the title and group while updating a reaction', () async {
      stubFeed([
        item(
          visibility: FeedVisibility.group,
          groupName: 'DBMS Study Group',
        ),
      ]);
      await vm().loadFeed();

      when(() => repo.react('item-1', '❤️'))
          .thenAnswer((_) async => const Right((reacted: true, count: 1)));

      await vm().reactToItem('item-1', '❤️');

      final updated = state().items.first;
      expect(updated.title, 'Finish DBMS assignment');
      expect(updated.groupName, 'DBMS Study Group');
      expect(updated.isGroupItem, isTrue);
    });
  });

  group('a reaction shows at once', () {
    late List<Completer<Either<Failure, ({bool reacted, int count})>>> sent;

    setUp(() {
      sent = [];
      when(() => repo.react(any(), any())).thenAnswer((_) {
        final reply = Completer<Either<Failure, ({bool reacted, int count})>>();
        sent.add(reply);
        return reply.future;
      });
    });

    (bool, int) shown([String id = 'item-1']) {
      final i = state().items.firstWhere((i) => i.id == id);
      return (i.reacted, i.reactionCount);
    }

    test('before the server answers, then takes its count', () async {
      stubFeed([item(reactionCount: 5)]);
      await vm().loadFeed();
      final tap = vm().reactToItem('item-1', '❤️');
      expect(shown(), (true, 6));

      // Two other people reacted in the meantime.
      sent.single.complete(const Right((reacted: true, count: 8)));
      await tap;
      expect(shown(), (true, 8));
    });

    test('and so does taking it back, never below zero', () async {
      stubFeed([
        item(id: 'a', reactionCount: 3, reacted: true),
        item(id: 'b', reactionCount: 0, reacted: true),
      ]);
      await vm().loadFeed();
      unawaited(vm().reactToItem('a', '❤️'));
      unawaited(vm().reactToItem('b', '❤️'));

      expect(shown('a'), (false, 2));
      expect(shown('b'), (false, 0));
    });

    test('is undone, and says why, when it does not get through', () async {
      stubFeed([item(reactionCount: 5)]);
      await vm().loadFeed();
      final tap = vm().reactToItem('item-1', '❤️');
      sent.single.complete(const Left(NetworkFailure('offline')));
      await tap;

      expect(shown(), (false, 5));
      expect(state().error, 'offline');
    });

    // The server toggles, so a double tap sent twice would cancel itself out.
    test('a second tap while it is being sent does nothing', () async {
      stubFeed([item(reactionCount: 5)]);
      await vm().loadFeed();
      final tap = vm().reactToItem('item-1', '❤️');
      await vm().reactToItem('item-1', '❤️');
      expect(sent, hasLength(1));
      expect(shown(), (true, 6));

      sent.single.complete(const Right((reacted: true, count: 6)));
      await tap;
      unawaited(vm().reactToItem('item-1', '❤️'));
      expect(sent, hasLength(2));
      expect(shown(), (false, 5));
    });

    test('a tap that failed can be tried again', () async {
      stubFeed([item()]);
      await vm().loadFeed();
      final tap = vm().reactToItem('item-1', '❤️');
      sent.single.complete(const Left(NetworkFailure('offline')));
      await tap;
      final again = vm().reactToItem('item-1', '❤️');
      expect(sent, hasLength(2));

      sent.last.complete(const Right((reacted: true, count: 1)));
      await again;
      expect(state().error, isNull);
    });

    // The refreshed post is newer than what was there before the tap.
    test('undoing leaves a feed refreshed since then alone', () async {
      stubFeed([item(reactionCount: 5)]);
      await vm().loadFeed();
      final tap = vm().reactToItem('item-1', '❤️');
      stubFeed([item(reactionCount: 9)]);
      await vm().loadFeed();
      sent.single.complete(const Left(NetworkFailure('offline')));
      await tap;

      expect(shown(), (false, 9));
    });
  });

  group('switchTab', () {
    test('refetches with the new tab', () async {
      stubFeed([item()]);
      await vm().loadFeed();

      await vm().switchTab('groups');

      verify(() => repo.getFeed(
            tab: 'groups',
            cursor: any(named: 'cursor'),
            limit: any(named: 'limit'),
          )).called(1);
      expect(state().currentTab, 'groups');
    });

    /// The two tabs are separate queries with separate results; leaving the
    /// previous tab's items on screen while the new ones load would show
    /// friends activity under the groups heading.
    test('clears the previous tab’s items while loading', () async {
      stubFeed([item(id: 'friends-item')]);
      await vm().loadFeed();
      expect(state().items, hasLength(1));

      stubFeed([item(id: 'group-item')]);
      await vm().switchTab('groups');

      expect(state().items.map((i) => i.id), ['group-item']);
    });

    test('does nothing when the tab has not actually changed', () async {
      stubFeed([item()]);
      await vm().loadFeed();
      clearInteractions(repo);

      await vm().switchTab('friends');

      verifyNever(() => repo.getFeed(
            tab: any(named: 'tab'),
            cursor: any(named: 'cursor'),
            limit: any(named: 'limit'),
          ));
    });
  });

  group('loadFeed', () {
    test('records the cursor so more can be paged in', () async {
      stubFeed([item()], cursor: '2026-08-31T06:31:00.000Z');
      await vm().loadFeed();

      expect(state().hasMore, isTrue);
      expect(state().cursor, '2026-08-31T06:31:00.000Z');
    });

    test('reports no more pages when the cursor is null', () async {
      stubFeed([item()]);
      await vm().loadFeed();

      expect(state().hasMore, isFalse);
    });

    test('surfaces a failure as an error message', () async {
      when(() => repo.getFeed(
            tab: any(named: 'tab'),
            cursor: any(named: 'cursor'),
            limit: any(named: 'limit'),
          )).thenAnswer((_) async =>
              const Left(NetworkFailure('Connect to the internet to view your feed')));

      await vm().loadFeed();

      expect(state().error, contains('internet'));
      expect(state().isLoading, isFalse);
    });
  });

  group('scrolling down', () {
    /// Three pages of two posts, handed out by cursor as the server does.
    /// What was asked for is kept: scrolling used to forget the cursor just
    /// before using it, so page one came back every time and posts past the
    /// first page could not be reached.
    late List<String?> asked;
    late Set<int> failing;

    setUp(() {
      asked = [];
      failing = {};
      when(() => repo.getFeed(
            tab: any(named: 'tab'),
            cursor: any(named: 'cursor'),
            limit: any(named: 'limit'),
          )).thenAnswer((call) async {
        final cursor = call.namedArguments[#cursor] as String?;
        asked.add(cursor);
        if (failing.remove(asked.length)) {
          return const Left(NetworkFailure('Cannot connect to the server'));
        }
        final page = int.parse(cursor ?? '0');
        return Right((
          items: [item(id: '${page * 2}'), item(id: '${page * 2 + 1}')],
          nextCursor: page < 2 ? '${page + 1}' : null,
        ));
      });
    });

    List<String> shown() => state().items.map((i) => i.id).toList();

    test('shows every page once, in order, then stops', () async {
      await vm().loadFeed();
      await vm().loadMore();
      await vm().loadMore();
      await vm().loadMore();

      expect(asked, [null, '1', '2']);
      expect(shown(), ['0', '1', '2', '3', '4', '5']);
      expect(state().hasMore, isFalse);
    });

    test('keeps its place after a reaction', () async {
      when(() => repo.react('1', '❤️'))
          .thenAnswer((_) async => const Right((reacted: true, count: 1)));
      await vm().loadFeed();
      await vm().reactToItem('1', '❤️');
      await vm().loadMore();

      expect(asked, [null, '1']);
    });

    test('asks for the same page again after it failed', () async {
      failing = {2};
      await vm().loadFeed();
      await vm().loadMore();
      expect(state().error, isNotNull);
      await vm().loadMore();

      expect(asked, [null, '1', '1']);
      expect(shown(), ['0', '1', '2', '3']);
      expect(state().error, isNull);
    });

    test('starts from the top on the other tab', () async {
      await vm().loadFeed();
      await vm().loadMore();
      await vm().switchTab('groups');

      expect(asked, [null, '1', null]);
    });

    // A page reference belongs to one tab. Kept through a failed load, the
    // next scroll would have sent a Friends position to the Groups feed.
    test('forgets its place when the other tab fails to load', () async {
      failing = {2};
      await vm().loadFeed();
      await vm().switchTab('groups');

      expect(state().cursor, isNull);
    });
  });

  group('replies that arrive late', () {
    /// Every request waits here until the test answers it.
    late List<({String tab, String? cursor, Completer<_Page> reply})> sent;

    setUp(() {
      sent = [];
      when(() => repo.getFeed(
            tab: any(named: 'tab'),
            cursor: any(named: 'cursor'),
            limit: any(named: 'limit'),
          )).thenAnswer((call) {
        final reply = Completer<_Page>();
        sent.add((
          tab: call.namedArguments[#tab] as String,
          cursor: call.namedArguments[#cursor] as String?,
          reply: reply,
        ));
        return reply.future;
      });
    });

    void answer(int i, List<String> ids, {String? next}) =>
        sent[i].reply.complete(Right(
            (items: [for (final id in ids) item(id: id)], nextCursor: next)));

    List<String> shown() => state().items.map((i) => i.id).toList();

    test('friends’ posts do not land under Groups', () async {
      final first = vm().loadFeed();
      final second = vm().switchTab('groups');
      answer(1, ['group-post'], next: 'g1');
      await second;
      answer(0, ['friend-post'], next: 'f1');
      await first;

      expect(state().currentTab, 'groups');
      expect(shown(), ['group-post']);
      expect(state().cursor, 'g1');
    });

    test('nor stop Groups from showing it is loading', () async {
      final first = vm().loadFeed();
      unawaited(vm().switchTab('groups'));
      answer(0, ['friend-post']);
      await first;

      expect(shown(), isEmpty);
      expect(state().isLoading, isTrue);
    });

    test('a next page asked for before switching is dropped', () async {
      final first = vm().loadFeed();
      answer(0, ['f0'], next: 'f1');
      await first;
      final more = vm().loadMore();
      final other = vm().switchTab('groups');
      answer(2, ['g0'], next: 'g1');
      await other;
      answer(1, ['f1'], next: 'f2');
      await more;

      expect(shown(), ['g0']);
      expect(state().cursor, 'g1');
      expect(state().isLoadingMore, isFalse);
    });

    test('and does not stop Groups from loading its own', () async {
      final first = vm().loadFeed();
      answer(0, ['f0'], next: 'f1');
      await first;
      unawaited(vm().loadMore());
      final other = vm().switchTab('groups');
      answer(2, ['g0'], next: 'g1');
      await other;
      unawaited(vm().loadMore());

      expect(sent.last.tab, 'groups');
      expect(sent.last.cursor, 'g1');
    });

    test('a next page asked for before a refresh is dropped', () async {
      final first = vm().loadFeed();
      answer(0, ['a'], next: '1');
      await first;
      final more = vm().loadMore();
      final again = vm().loadFeed();
      answer(2, ['new', 'a'], next: '1b');
      await again;
      answer(1, ['b'], next: '2');
      await more;

      expect(shown(), ['new', 'a']);
      expect(state().cursor, '1b');
    });

    // Tapping the Feed tab and the screen it opens both ask for the feed.
    test('opening the feed asks for it once', () async {
      unawaited(vm().refreshIfStale());
      unawaited(vm().refreshIfStale());

      expect(sent, hasLength(1));
    });
  });

  group('refreshIfStale', () {
    /// Opening the Feed tab used to refetch on every tap. It now skips a
    /// reload for 30 seconds after one — but never when nothing has loaded
    /// yet or the last attempt failed.
    void verifyFetched(int times) => verify(() => repo.getFeed(
          tab: any(named: 'tab'),
          cursor: any(named: 'cursor'),
          limit: any(named: 'limit'),
        )).called(times);

    test('loads when nothing has loaded yet', () async {
      stubFeed([item()]);
      await vm().refreshIfStale();
      verifyFetched(1);
    });

    test('skips a reload within 30 seconds of the last one', () async {
      stubFeed([item()]);
      await vm().loadFeed();
      clearInteractions(repo);

      await vm().refreshIfStale(
          now: () => DateTime.now().add(const Duration(seconds: 10)));
      verifyNever(() => repo.getFeed(
            tab: any(named: 'tab'),
            cursor: any(named: 'cursor'),
            limit: any(named: 'limit'),
          ));
    });

    test('reloads once 30 seconds have passed', () async {
      stubFeed([item()]);
      await vm().loadFeed();
      clearInteractions(repo);

      await vm().refreshIfStale(
          now: () => DateTime.now().add(const Duration(seconds: 31)));
      verifyFetched(1);
    });

    test('keeps the tab it is on', () async {
      stubFeed([item()]);
      await vm().loadFeed(tab: 'groups');
      clearInteractions(repo);

      await vm().refreshIfStale(
          now: () => DateTime.now().add(const Duration(minutes: 1)));
      verify(() => repo.getFeed(
            tab: 'groups',
            cursor: any(named: 'cursor'),
            limit: any(named: 'limit'),
          )).called(1);
    });

    test('retries straight away after a failed load', () async {
      when(() => repo.getFeed(
            tab: any(named: 'tab'),
            cursor: any(named: 'cursor'),
            limit: any(named: 'limit'),
          )).thenAnswer((_) async =>
              const Left(NetworkFailure('Connect to the internet to view your feed')));
      await vm().loadFeed();
      clearInteractions(repo);

      await vm().refreshIfStale(
          now: () => DateTime.now().add(const Duration(seconds: 1)));
      verifyFetched(1);
    });
  });
}
