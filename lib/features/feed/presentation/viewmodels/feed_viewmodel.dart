import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/auth/current_user.dart';
import '../../domain/entities/feed_item.dart';
import '../../di/feed_providers.dart';

class FeedState {
  final List<FeedItem> items;
  final String currentTab; // 'friends' or 'groups'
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

  FeedState copyWith({
    List<FeedItem>? items,
    String? currentTab,
    String? cursor,
    bool? hasMore,
    bool? isLoading,
    bool? isLoadingMore,
    String? error,
    DateTime? loadedAt,
  }) =>
      FeedState(
        items: items ?? this.items,
        currentTab: currentTab ?? this.currentTab,
        cursor: cursor,
        hasMore: hasMore ?? this.hasMore,
        isLoading: isLoading ?? this.isLoading,
        isLoadingMore: isLoadingMore ?? this.isLoadingMore,
        error: error,
        loadedAt: loadedAt ?? this.loadedAt,
      );
}

class FeedViewModel extends Notifier<FeedState> {
  @override
  FeedState build() {
    // Starts afresh for each person who signs in: see [currentUserIdProvider].
    ref.watch(currentUserIdProvider);
    return const FeedState();
  }

  /// Load first page of the feed
  Future<void> loadFeed({String tab = 'friends'}) async {
    final samePerson = ref.samePerson();
    state = state.copyWith(
        isLoading: true, error: null, currentTab: tab, items: []);
    final result = await ref.read(getFeedUseCaseProvider)(tab: tab);
    if (!samePerson()) return;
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

  /// Reloads unless the first page arrived within [freshFor].
  ///
  /// Opening the Feed tab used to refetch every time, so someone flicking
  /// between tabs cost a request per tap. Pull-to-refresh still always
  /// reloads, and a feed that failed or never loaded is always refetched.
  Future<void> refreshIfStale({DateTime Function() now = DateTime.now}) async {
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
    if (!state.hasMore || state.isLoadingMore) return;
    state = state.copyWith(isLoadingMore: true, error: null);
    final result = await ref.read(getFeedUseCaseProvider)(
      tab: state.currentTab,
      cursor: state.cursor,
    );
    if (!samePerson()) return;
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

  /// Toggles this user's reaction on an item.
  ///
  /// The count comes back from the server rather than being incremented here:
  /// reacting is now one-per-user and tapping again removes it, so a local
  /// guess would drift the moment anyone toggled.
  Future<void> reactToItem(String feedItemId, String emoji) async {
    final samePerson = ref.samePerson();
    final result = await ref.read(reactToFeedUseCaseProvider)(feedItemId, emoji);
    if (!samePerson()) return;
    result.fold(
      (f) => state = state.copyWith(error: f.message),
      (r) {
        final updated = state.items
            .map((item) => item.id == feedItemId
                ? item.copyWith(reactionCount: r.count, reacted: r.reacted)
                : item)
            .toList();
        state = state.copyWith(items: updated);
      },
    );
  }

  /// Drops everything [userId] posted, after they are blocked. The server
  /// already leaves them out of later pages; this clears what is on screen.
  void hideActor(String userId) {
    state = state.copyWith(
      items: state.items.where((item) => item.actorId != userId).toList(),
      cursor: state.cursor,
    );
  }
}

final feedViewModelProvider =
    NotifierProvider<FeedViewModel, FeedState>(FeedViewModel.new);
