List<MediaItem>? visibleTrialBooks(State<SearchPage>? state) {
  if (state is! _SearchPageState || !state.mounted) return null;
  final feed = state._feeds[state._tabIndex];
  if (feed.error != null && feed.items.isEmpty) throw StateError('online search failed');
  if (!feed.initialized || ModalRoute.of(state.context)?.isCurrent != true) return null;
  return feed.items.where(state._matchesFilters).toList();
}
