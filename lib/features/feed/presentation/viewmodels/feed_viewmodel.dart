import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/auth/current_user.dart';
import '../../domain/entities/feed_item.dart';
import '../../di/feed_providers.dart';

/// Stands for "not passed", so that null can mean "none".
const Object _unchanged = Object();

class FeedState {
  final List<FeedItem> items;
  final String currentTab; // 'friends' or 'groups'

  /// Where the next page starts. Belongs to [currentTab].
  final String? cursor;
  final bool hasMore;
  final bool isLoading;
  final bool isLoadingMore;
  final String? error;

  /// When the first page last arrived, for [FeedViewModel.refreshIfStale].
  final DateTime? loadedAt;

  const FeedState({
    this.items = const [],
    this.currentTab = 'friends',
    this.cursor,
    this.hasMore = true,
    this.isLoading = false,
    this.isLoadingMore = false,
    this.error,
    this.loadedAt,
  });

  /// [cursor] stays as it is unless passed. It used to be wiped by every other
  /// change, "loading more" included, so scrolling fetched page one for ever.
  FeedState copyWith({
    List<FeedItem>? items,
    String? currentTab,
    Object? cursor = _unchanged,
    bool? hasMore,
    bool? isLoading,
    bool? isLoadingMore,
    String? error,
    DateTime? loadedAt,
  }) =>
      FeedState(
        items: items ?? this.items,
        currentTab: currentTab ?? this.currentTab,
        cursor: identical(cursor, _unchanged) ? this.cursor : cursor as String?,
        hasMore: hasMore ?? this.hasMore,
        isLoading: isLoading ?? this.isLoading,
        isLoadingMore: isLoadingMore ?? this.isLoadingMore,
        error: error,
        loadedAt: loadedAt ?? this.loadedAt,
      );
}

class FeedViewModel extends Notifier<FeedState> {
  /// Counts first-page loads. A reply only counts if none has started since it
  /// was asked for: a slow one for Friends used to land under Groups.
  int _load = 0;

  @override
  FeedState build() {
    // Starts afresh for each person who signs in: see [currentUserIdProvider].
    ref.watch(currentUserIdProvider);
    return const FeedState();
  }

  /// Load first page of the feed
  Future<void> loadFeed({String tab = 'friends'}) async {
    final samePerson = ref.samePerson();
    final load = ++_load;
    state = state.copyWith(
      isLoading: true,
      // A next page still on its way is for the list being replaced.
      isLoadingMore: false,
      error: null,
      currentTab: tab,
      items: [],
      cursor: null,
    );
    final result = await ref.read(getFeedUseCaseProvider)(tab: tab);
    if (!samePerson() || load != _load) return;
    result.fold(
      (f) => state = state.copyWith(isLoading: false, error: f.message),
      (data) => state = state.copyWith(
        isLoading: false,
        items: data.items,
        cursor: data.nextCursor,
        hasMore: data.nextCursor != null,
        loadedAt: DateTime.now(),
      ),
    );
  }

  /// How long a loaded feed counts as fresh when the Feed tab is reopened.
  static const freshFor = Duration(seconds: 30);

  /// Reloads [tab], by default the one showing, unless its first page arrived
  /// within [freshFor] or is on its way.
  ///
  /// Opening the Feed tab used to refetch every time, so someone flicking
  /// between tabs cost a request per tap. Pull-to-refresh still always
  /// reloads, and a feed that failed or never loaded is always refetched.
  Future<void> refreshIfStale({
    String? tab,
    DateTime Function() now = DateTime.now,
  }) async {
    if (tab != null && tab != state.currentTab) return loadFeed(tab: tab);
    if (state.isLoading) return;
    final loadedAt = state.loadedAt;
    final fresh = loadedAt != null &&
        state.error == null &&
        now().difference(loadedAt) < freshFor;
    if (fresh) return;
    await loadFeed(tab: state.currentTab);
  }

  /// Load next page (infinite scroll).
  Future<void> loadMore() async {
    final samePerson = ref.samePerson();
    final load = _load;
    if (!state.hasMore || state.isLoadingMore) return;
    state = state.copyWith(isLoadingMore: true, error: null);
    final result = await ref.read(getFeedUseCaseProvider)(
      tab: state.currentTab,
      cursor: state.cursor,
    );
    if (!samePerson() || load != _load) return;
    result.fold(
      (f) => state = state.copyWith(isLoadingMore: false, error: f.message),
      (data) => state = state.copyWith(
        isLoadingMore: false,
        items: [...state.items, ...data.items],
        cursor: data.nextCursor,
        hasMore: data.nextCursor != null,
      ),
    );
  }

  /// Switch tab and reload.
  Future<void> switchTab(String tab) async {
    if (tab == state.currentTab) return;
    await loadFeed(tab: tab);
  }

  /// Posts whose reaction is on its way to the server.
  final Set<String> _reacting = {};

  /// Toggles this user's reaction on an item.
  ///
  /// Shown at once, then corrected to what the server reports: others react
  /// too, so its count is the one that is right. Undone if it did not get
  /// through. Further taps wait for the answer, because the server toggles and
  /// a double tap would cancel itself out.
  Future<void> reactToItem(String feedItemId, String emoji) async {
    final before = state.items.where((i) => i.id == feedItemId).firstOrNull;
    if (before == null || !_reacting.add(feedItemId)) return;

    final samePerson = ref.samePerson();
    final load = _load;
    _showReaction(
      feedItemId,
      reacted: !before.reacted,
      count: max(0, before.reactionCount + (before.reacted ? -1 : 1)),
    );
    try {
      final result =
          await ref.read(reactToFeedUseCaseProvider)(feedItemId, emoji);
      if (!samePerson()) return;
      result.fold(
        (f) {
          // A feed loaded since then is newer than what was here before.
          if (load == _load) {
            _showReaction(
              feedItemId,
              reacted: before.reacted,
              count: before.reactionCount,
            );
          }
          state = state.copyWith(error: f.message);
        },
        (r) => _showReaction(feedItemId, reacted: r.reacted, count: r.count),
      );
    } finally {
      _reacting.remove(feedItemId);
    }
  }

  void _showReaction(String id, {required bool reacted, required int count}) {
    state = state.copyWith(
      items: [
        for (final item in state.items)
          item.id == id
              ? item.copyWith(reactionCount: count, reacted: reacted)
              : item,
      ],
    );
  }

  /// Drops everything [userId] posted, after they are blocked. The server
  /// already leaves them out of later pages; this clears what is on screen.
  void hideActor(String userId) {
    state = state.copyWith(
      items: state.items.where((item) => item.actorId != userId).toList(),
    );
  }
}

final feedViewModelProvider =
    NotifierProvider<FeedViewModel, FeedState>(FeedViewModel.new);
