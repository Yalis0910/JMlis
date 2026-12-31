import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/i18n/app_i18n.dart';
import '../../data/models/comic_models.dart';
import '../../data/repositories/hybrid_controller.dart';
import '../../data/sources/comic_data_source.dart';
import '../../plugins/models/plugin_models.dart';
import '../../plugins/providers/plugin_controller.dart';
import '../../plugins/runtime/browser_transport.dart';
import '../../plugins/storage/plugin_library_store.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/comic_widgets.dart';
import '../widgets/desktop_ui.dart';
import '../widgets/liquid_glass.dart';
import 'plugin_detail_screen.dart';
import 'plugin_feed_player_controller.dart';
import 'plugin_lightbox_viewer.dart';
import 'plugin_masonry_view.dart';
import 'plugin_short_video_screen.dart';
import 'plugin_timeline_view.dart';
import 'plugin_ui_primitives.dart';
import 'plugin_widgets.dart';

class PluginBrowseScreen extends ConsumerStatefulWidget {
  final String pluginKey;
  final String? initialQuery;
  final Map<String, dynamic>? initialFilters;
  final bool initialFavorites;

  const PluginBrowseScreen({
    super.key,
    required this.pluginKey,
    this.initialQuery,
    this.initialFilters,
    this.initialFavorites = false,
  });

  @override
  ConsumerState<PluginBrowseScreen> createState() => _PluginBrowseScreenState();
}

enum _BrowseMode { feed, localShelf, originFavorites, search }

enum _LocalShelfSort { recentFavorite, recentProgress, title }

class _BrowseStateSnapshot {
  final _BrowseMode mode;
  final _BrowseMode lastNonSearchMode;
  final String feedKey;
  final Map<String, String> feedOptions;
  final String activeQuery;
  final String searchText;
  final Map<String, dynamic> searchFilters;
  final String selectedFavoriteFolder;
  final List<PluginWorkItem> items;
  final int page;
  final int? totalPages;
  final bool hasNext;
  final Map<int, String> pageCursors;
  final Object? error;
  final Object? loadMoreError;
  final bool wasLoading;
  final double scrollOffset;
  final PluginBrowseLayout? layoutOverride;

  const _BrowseStateSnapshot({
    required this.mode,
    required this.lastNonSearchMode,
    required this.feedKey,
    required this.feedOptions,
    required this.activeQuery,
    required this.searchText,
    required this.searchFilters,
    required this.selectedFavoriteFolder,
    required this.items,
    required this.page,
    required this.totalPages,
    required this.hasNext,
    required this.pageCursors,
    required this.error,
    required this.loadMoreError,
    required this.wasLoading,
    required this.scrollOffset,
    required this.layoutOverride,
  });
}

class _PluginBrowseScreenState extends ConsumerState<PluginBrowseScreen> {
  final TextEditingController _searchCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();
  CancelToken _activeCancel = CancelToken();
  CancelToken _foldersCancel = CancelToken();
  Timer? _suggestDebounce;
  CancelToken _suggestCancel = CancelToken();
  List<String> _suggestions = const [];
  int _suggestGen = 0;

  String _feedKey = '';
  Map<String, String> _feedOptions = {};
  final Map<String, dynamic> _searchFilters = {};
  final Map<String, List<PluginOptionChoice>> _dynamicOptions = {};
  final Map<String, int> _dynamicGen = {};
  final Set<String> _loadingDynamicKeys = {};
  PluginBrowseLayout? _layoutOverride;
  int _layoutPrefSeq = 0;
  final Map<String, int> _layoutWriteSeqByKey = {};
  static const String _layoutPrefPrefix = 'jmlis_plugin_layout_pref_v1_';
  late final PluginFeedPlayerController _feedPlayerCtrl;
  late final PluginController _pluginCtrl;
  String _activeQuery = '';
  _BrowseMode _mode = _BrowseMode.feed;
  _BrowseMode _lastNonSearchMode = _BrowseMode.feed;
  _LocalShelfSort _localSort = _LocalShelfSort.recentFavorite;
  _BrowseStateSnapshot? _preLocalShelfSnapshot;
  List<PluginFavoriteFolder> _favoriteFolders = const [];
  bool _favoriteFoldersLoaded = false;
  bool _loadingFavoriteFolders = false;
  String _selectedFavoriteFolder = '';

  List<PluginWorkItem> _items = const [];
  int _page = 1;
  int? _totalPages;
  bool _hasNext = false;
  final Map<int, String> _pageCursors = {};
  bool _loading = false;
  bool _loadingMore = false;
  bool _showScrollToTop = false;
  Object? _error;
  Object? _loadMoreError;
  ValueNotifier<List<PluginFilterGroupData>>? _multiFilterNotifier;
  List<PluginFilterGroupData> Function()? _multiFilterBuilder;

  @override
  void initState() {
    super.initState();
    _pluginCtrl = ref.read(pluginControllerProvider.notifier);
    _feedPlayerCtrl = PluginFeedPlayerController();
    _scrollCtrl.addListener(_onScrollForInfiniteLoad);
    final plugin = ref.read(pluginControllerProvider.notifier).pluginByKey(widget.pluginKey);
    if (plugin != null) {
      _feedKey = plugin.manifest.defaultFeed.isNotEmpty
          ? plugin.manifest.defaultFeed
          : (plugin.manifest.feeds.isNotEmpty ? plugin.manifest.feeds.first.key : '');
      _initFeedOptions(plugin.manifest);
      for (final f in plugin.manifest.searchFilters) {
        if (f.defaultValue.isNotEmpty) _searchFilters[f.key] = f.defaultValue;
      }
      if (widget.initialFilters != null && widget.initialFilters!.isNotEmpty) {
        _searchFilters.addAll(widget.initialFilters!);
      }
    }
    final hasInitialQuery =
        widget.initialQuery != null && widget.initialQuery!.trim().isNotEmpty;
    final hasInitialFilters =
        widget.initialFilters != null && widget.initialFilters!.isNotEmpty;
    if (hasInitialQuery || hasInitialFilters) {
      _activeQuery = (widget.initialQuery ?? '').trim();
      _searchCtrl.text = _activeQuery;
      _mode = _BrowseMode.search;
      if (plugin != null && plugin.manifest.feeds.isNotEmpty) {
        _lastNonSearchMode = _BrowseMode.feed;
      } else if (plugin != null && plugin.manifest.capabilities.favorites) {
        _lastNonSearchMode = _BrowseMode.originFavorites;
      } else {
        _lastNonSearchMode = _BrowseMode.localShelf;
      }
    } else if (plugin != null &&
        plugin.manifest.capabilities.favorites &&
        widget.initialFavorites) {
      _mode = _BrowseMode.originFavorites;
      _lastNonSearchMode = _mode;
    } else if (plugin != null && plugin.manifest.feeds.isNotEmpty) {
      _mode = _BrowseMode.feed;
      _lastNonSearchMode = _mode;
    } else if (plugin != null && plugin.manifest.capabilities.favorites) {
      _mode = _BrowseMode.originFavorites;
      _lastNonSearchMode = _mode;
    } else {
      _mode = _BrowseMode.localShelf;
      _lastNonSearchMode = _mode;
    }
    unawaited(_loadSavedLayoutPreference());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(ref.read(pluginLibraryProvider.notifier).ensureLoaded());
      if (_mode == _BrowseMode.localShelf) return;
      if (plugin != null) {
        if (_mode == _BrowseMode.originFavorites) {
          unawaited(_ensureFavoriteFolders(plugin.manifest));
        } else {
          _ensureDynamicOptions(plugin.manifest);
        }
      }
      _resetAndLoad();
    });
  }

  String _layoutPrefStorageKey() {
    final feedPart = _mode == _BrowseMode.feed ? _feedKey : _mode.name;
    return '$_layoutPrefPrefix${widget.pluginKey}::$feedPart';
  }

  Future<void> _loadSavedLayoutPreference() async {
    final seq = ++_layoutPrefSeq;
    final key = _layoutPrefStorageKey();
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted || seq != _layoutPrefSeq || key != _layoutPrefStorageKey()) {
        return;
      }
      final raw = prefs.getString(key) ??
          prefs.getString('$_layoutPrefPrefix${widget.pluginKey}');
      final parsed = PluginBrowseLayout.tryParse(raw);
      if (mounted &&
          seq == _layoutPrefSeq &&
          key == _layoutPrefStorageKey() &&
          parsed != _layoutOverride) {
        setState(() => _layoutOverride = parsed);
      }
    } catch (_) {}
  }

  Future<void> _persistLayoutPreference(PluginBrowseLayout? next) async {
    final seq = ++_layoutPrefSeq;
    final key = _layoutPrefStorageKey();
    _layoutWriteSeqByKey[key] = seq;
    if (mounted) setState(() => _layoutOverride = next);
    unawaited(_feedPlayerCtrl.stop());
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_layoutWriteSeqByKey[key] != seq) return;
      if (next == null) {
        await prefs.remove(key);
        await prefs.remove('$_layoutPrefPrefix${widget.pluginKey}');
      } else {
        await prefs.setString(key, next.wireName);
      }
    } catch (_) {}
  }

  void _onScrollForInfiniteLoad() {
    if (_scrollCtrl.hasClients) {
      final shouldShow = _scrollCtrl.offset > 640;
      if (shouldShow != _showScrollToTop && mounted) {
        setState(() => _showScrollToTop = shouldShow);
      }
    }
    if (_mode == _BrowseMode.localShelf || _loading || _loadingMore || !_hasNext) {
      return;
    }
    if (_error != null || _loadMoreError != null) return;
    if (!_scrollCtrl.hasClients) return;
    final plugin =
        ref.read(pluginControllerProvider.notifier).pluginByKey(widget.pluginKey);
    if (plugin == null) return;
    final activeFeed = _mode == _BrowseMode.feed
        ? plugin.manifest.feeds.where((f) => f.key == _feedKey).firstOrNull
        : null;
    final viewConfig = resolvePluginViewConfig(
      manifest: plugin.manifest,
      feed: activeFeed,
      userOverride: _layoutOverride,
    );
    if (viewConfig.pagination != PluginPaginationMode.infinite) return;
    if (_scrollCtrl.position.extentAfter < 600) {
      unawaited(_loadMore());
    }
  }

  void _initFeedOptions(PluginManifest manifest) {
    _feedOptions = {};
    final feed = manifest.feeds.where((f) => f.key == _feedKey).firstOrNull;
    if (feed != null) {
      for (final opt in feed.options) {
        if (opt.defaultValue.isNotEmpty) _feedOptions[opt.key] = opt.defaultValue;
      }
    }
  }

  String _dynamicKey(String scope, String? feed, String filter) =>
      '$scope:${feed ?? ''}:$filter';

  List<PluginOptionChoice> _choicesFor(
    String scope,
    String? feed,
    PluginFilterDef opt,
  ) {
    final loaded = _dynamicOptions[_dynamicKey(scope, feed, opt.key)];
    if (loaded != null && loaded.isNotEmpty) return loaded;
    return opt.options;
  }

  void _notifyMultiFilterListeners() {
    final notifier = _multiFilterNotifier;
    final builder = _multiFilterBuilder;
    if (notifier != null && builder != null) {
      notifier.value = builder();
    }
  }

  void _invalidateDependentFilters({
    required PluginManifest manifest,
    required String scope,
    required String? feed,
    required List<PluginFilterDef> defs,
    required Set<String> changedKeys,
    required Map<String, dynamic> targetMap,
  }) {
    if (changedKeys.isEmpty) return;
    final affected = Set<String>.from(changedKeys);
    var added = true;
    while (added) {
      added = false;
      for (final opt in defs) {
        if (affected.contains(opt.key)) continue;
        if (opt.dependsOn.any(affected.contains)) {
          affected.add(opt.key);
          added = true;
        }
      }
    }
    var invalidatedAny = false;
    for (final opt in defs) {
      if (!opt.dependsOn.any(affected.contains)) continue;
      invalidatedAny = true;
      final cacheKey = _dynamicKey(scope, feed, opt.key);
      _dynamicGen[cacheKey] = (_dynamicGen[cacheKey] ?? 0) + 1;
      _dynamicOptions.remove(cacheKey);
      _loadingDynamicKeys.remove(cacheKey);
      if (opt.defaultValue.isNotEmpty) {
        targetMap[opt.key] = opt.defaultValue;
      } else {
        targetMap.remove(opt.key);
      }
    }
    if (!invalidatedAny) return;
    _notifyMultiFilterListeners();
    if (mounted) setState(() {});
    _ensureDynamicOptions(manifest);
  }

  void _ensureDynamicOptions(PluginManifest m) {
    if (!m.capabilities.filterOptions) return;
    if (_mode == _BrowseMode.localShelf || _mode == _BrowseMode.originFavorites) return;
    final isSearch = _mode == _BrowseMode.search;
    final scope = isSearch ? 'search' : 'feed';
    final feed = isSearch ? null : _feedKey;
    final activeFeed = isSearch
        ? null
        : m.feeds.where((f) => f.key == _feedKey).firstOrNull;
    final defs = isSearch
        ? m.searchFilters
        : (activeFeed?.options ?? const <PluginFilterDef>[]);
    final currentValues = isSearch
        ? Map<String, dynamic>.from(_searchFilters)
        : Map<String, dynamic>.from(_feedOptions);
    for (final opt in defs) {
      if (!opt.isDynamic && opt.dependsOn.isEmpty && opt.options.length > 1) continue;
      final cacheKey = _dynamicKey(scope, feed, opt.key);
      if (_dynamicOptions.containsKey(cacheKey) || _loadingDynamicKeys.contains(cacheKey)) {
        continue;
      }
      final gen = (_dynamicGen[cacheKey] ?? 0) + 1;
      _dynamicGen[cacheKey] = gen;
      _loadingDynamicKeys.add(cacheKey);
      _notifyMultiFilterListeners();
      if (mounted) setState(() {});
      unawaited(() async {
        try {
          final choices = await ref
              .read(pluginControllerProvider.notifier)
              .fetchFilterOptions(
                widget.pluginKey,
                scope: scope,
                feed: feed,
                filter: opt.key,
                values: currentValues,
              );
          if (!mounted || _dynamicGen[cacheKey] != gen) return;
          if (choices.isNotEmpty) {
            setState(() => _dynamicOptions[cacheKey] = choices);
            _notifyMultiFilterListeners();
          }
        } catch (_) {
          // Keep static fallback choices when dynamic option loading fails.
        } finally {
          if (_dynamicGen[cacheKey] == gen) {
            _loadingDynamicKeys.remove(cacheKey);
            _notifyMultiFilterListeners();
            if (mounted) setState(() {});
          }
        }
      }());
    }
  }

  Future<void> _ensureFavoriteFolders(
    PluginManifest m, {
    bool force = false,
  }) async {
    if (!m.capabilities.favoriteFolders) return;
    if (!force && (_favoriteFoldersLoaded || _loadingFavoriteFolders)) return;
    if (!_foldersCancel.isCancelled) _foldersCancel.cancel('reload');
    final token = CancelToken();
    _foldersCancel = token;
    if (mounted) setState(() => _loadingFavoriteFolders = true);
    try {
      final folders = await ref
          .read(pluginControllerProvider.notifier)
          .fetchFavoriteFolders(widget.pluginKey, cancelToken: token);
      if (!mounted || token.isCancelled) return;
      setState(() {
        _favoriteFolders = folders;
        _favoriteFoldersLoaded = true;
        if (_selectedFavoriteFolder.isNotEmpty &&
            !folders.any((f) => f.id == _selectedFavoriteFolder)) {
          _selectedFavoriteFolder = '';
        }
      });
    } catch (_) {
      // Keep _favoriteFoldersLoaded false so retrying or logging in reloads folders.
      // Primary LOGIN_REQUIRED/network error is surfaced by fetchFavorites().
    } finally {
      if (mounted && !token.isCancelled) {
        setState(() => _loadingFavoriteFolders = false);
      }
    }
  }

  Map<String, dynamic> _cloneSearchFilters(Map<String, dynamic> src) {
    final copy = <String, dynamic>{};
    for (final entry in src.entries) {
      final v = entry.value;
      copy[entry.key] = v is List ? List<dynamic>.from(v) : v;
    }
    return copy;
  }

  void _enterLocalShelfMode() {
    if (_mode == _BrowseMode.localShelf) return;
    _layoutPrefSeq++;
    _preLocalShelfSnapshot = _BrowseStateSnapshot(
      mode: _mode,
      lastNonSearchMode: _lastNonSearchMode,
      feedKey: _feedKey,
      feedOptions: Map<String, String>.from(_feedOptions),
      activeQuery: _activeQuery,
      searchText: _searchCtrl.text,
      searchFilters: _cloneSearchFilters(_searchFilters),
      selectedFavoriteFolder: _selectedFavoriteFolder,
      items: List<PluginWorkItem>.from(_items),
      page: _page,
      totalPages: _totalPages,
      hasNext: _hasNext,
      pageCursors: Map<int, String>.from(_pageCursors),
      error: _error,
      loadMoreError: _loadMoreError,
      wasLoading: _loading,
      scrollOffset: _scrollCtrl.hasClients ? _scrollCtrl.offset : 0.0,
      layoutOverride: _layoutOverride,
    );
    unawaited(_feedPlayerCtrl.stop());
    if (!_activeCancel.isCancelled) _activeCancel.cancel('local_shelf');
    _clearSuggestions();
    setState(() {
      _mode = _BrowseMode.localShelf;
      _lastNonSearchMode = _BrowseMode.localShelf;
      _activeQuery = '';
      _searchCtrl.clear();
      _loading = false;
      _loadingMore = false;
      _error = null;
      _loadMoreError = null;
    });
    unawaited(ref.read(pluginLibraryProvider.notifier).ensureLoaded());
    if (_scrollCtrl.hasClients) {
      unawaited(
        _scrollCtrl.animateTo(
          0,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        ),
      );
    }
  }

  bool _restoreFromLocalShelf(PluginManifest m) {
    final snap = _preLocalShelfSnapshot;
    if (snap == null) return false;
    _preLocalShelfSnapshot = null;
    _layoutPrefSeq++;
    if (!_activeCancel.isCancelled) _activeCancel.cancel('restore_from_local_shelf');
    _activeCancel = CancelToken();
    _clearSuggestions(updateUi: false);
    unawaited(_feedPlayerCtrl.stop());
    setState(() {
      _mode = snap.mode;
      _lastNonSearchMode = snap.lastNonSearchMode;
      _feedKey = snap.feedKey;
      _feedOptions = Map<String, String>.from(snap.feedOptions);
      _activeQuery = snap.activeQuery;
      _searchCtrl.value = TextEditingValue(
        text: snap.searchText,
        selection: TextSelection.collapsed(offset: snap.searchText.length),
      );
      _searchFilters
        ..clear()
        ..addAll(_cloneSearchFilters(snap.searchFilters));
      _selectedFavoriteFolder = snap.selectedFavoriteFolder;
      _items = List<PluginWorkItem>.from(snap.items);
      _page = snap.page;
      _totalPages = snap.totalPages;
      _hasNext = snap.hasNext;
      _pageCursors
        ..clear()
        ..addAll(snap.pageCursors);
      _error = snap.error;
      _loadMoreError = snap.loadMoreError;
      _loading = false;
      _loadingMore = false;
      _layoutOverride = snap.layoutOverride;
    });
    if (snap.wasLoading) {
      if (snap.mode == _BrowseMode.originFavorites) {
        unawaited(_ensureFavoriteFolders(m));
      } else {
        _ensureDynamicOptions(m);
      }
      unawaited(_loadPage(snap.page));
    } else {
      if (snap.mode == _BrowseMode.originFavorites) {
        unawaited(_ensureFavoriteFolders(m));
      } else {
        _ensureDynamicOptions(m);
      }
      final targetOffset = snap.scrollOffset;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scrollCtrl.hasClients) return;
        final pos = _scrollCtrl.position;
        final clamped = targetOffset.clamp(pos.minScrollExtent, pos.maxScrollExtent);
        if ((pos.pixels - clamped).abs() > 0.5) {
          _scrollCtrl.jumpTo(clamped);
        }
      });
    }
    return true;
  }

  void _exitLocalShelfMode(PluginManifest m) {
    if (_restoreFromLocalShelf(m)) return;
    if (m.feeds.isNotEmpty) {
      setState(() {
        _mode = _BrowseMode.feed;
        _lastNonSearchMode = _BrowseMode.feed;
      });
      _ensureDynamicOptions(m);
      _resetAndLoad();
    } else if (m.capabilities.favorites) {
      _enterFavoritesMode(m);
    }
  }

  void _enterFavoritesMode(PluginManifest m) {
    _preLocalShelfSnapshot = null;
    _clearSuggestions();
    setState(() {
      _activeQuery = '';
      _searchCtrl.clear();
      _mode = _BrowseMode.originFavorites;
      _lastNonSearchMode = _BrowseMode.originFavorites;
    });
    unawaited(_ensureFavoriteFolders(m));
    _resetAndLoad();
  }

  Future<void> _openAccountAndRefresh(InstalledPluginRecord plugin) async {
    final before = ref.read(pluginControllerProvider).accountStatuses[widget.pluginKey];
    await showPluginAccountSheet(context, ref, plugin);
    if (!mounted) return;
    final after = ref.read(pluginControllerProvider).accountStatuses[widget.pluginKey];
    final changed = before?.loggedIn != after?.loggedIn ||
        before?.username != after?.username ||
        before?.checkedAtMs != after?.checkedAtMs;
    if (changed) {
      _pluginCtrl.clearVideoSourcePrefetchCache(widget.pluginKey);
      _preLocalShelfSnapshot = null;
      if (_mode == _BrowseMode.localShelf) return;
      if (_mode == _BrowseMode.originFavorites) {
        _favoriteFoldersLoaded = false;
        _selectedFavoriteFolder = '';
        unawaited(_ensureFavoriteFolders(plugin.manifest, force: true));
      }
      _resetAndLoad();
    } else if (_error != null && _mode != _BrowseMode.localShelf) {
      if (_mode == _BrowseMode.originFavorites) {
        _favoriteFoldersLoaded = false;
        unawaited(_ensureFavoriteFolders(plugin.manifest, force: true));
      }
      unawaited(_loadPage(_page));
    }
  }

  @override
  void dispose() {
    _layoutPrefSeq++;
    _suggestDebounce?.cancel();
    if (!_suggestCancel.isCancelled) _suggestCancel.cancel('disposed');
    if (!_activeCancel.isCancelled) _activeCancel.cancel('disposed');
    if (!_foldersCancel.isCancelled) _foldersCancel.cancel('disposed');
    _multiFilterNotifier?.dispose();
    _multiFilterNotifier = null;
    _multiFilterBuilder = null;
    _scrollCtrl.removeListener(_onScrollForInfiniteLoad);
    _scrollCtrl.dispose();
    _searchCtrl.dispose();
    _feedPlayerCtrl.dispose();
    _pluginCtrl.clearVideoSourcePrefetchCache(widget.pluginKey);
    super.dispose();
  }

  void _clearSuggestions({bool updateUi = true}) {
    _suggestDebounce?.cancel();
    _suggestGen++;
    if (!_suggestCancel.isCancelled) _suggestCancel.cancel('cleared');
    _suggestCancel = CancelToken();
    if (updateUi && _suggestions.isNotEmpty && mounted) {
      setState(() => _suggestions = const []);
    } else {
      _suggestions = const [];
    }
  }

  void _onSearchChanged(PluginManifest m, String raw) {
    if (!m.capabilities.searchSuggestions) return;
    _suggestDebounce?.cancel();
    if (!_suggestCancel.isCancelled) _suggestCancel.cancel('typing');
    _suggestCancel = CancelToken();
    final gen = ++_suggestGen;
    final query = raw.trim();
    if (query.isEmpty) {
      if (_suggestions.isNotEmpty && mounted) {
        setState(() => _suggestions = const []);
      }
      return;
    }
    _suggestDebounce = Timer(const Duration(milliseconds: 280), () {
      if (!mounted || gen != _suggestGen) return;
      final token = _suggestCancel;
      unawaited(() async {
        try {
          final items = await ref
              .read(pluginControllerProvider.notifier)
              .fetchSearchSuggestions(
                widget.pluginKey,
                query,
                cancelToken: token,
              );
          if (!mounted || gen != _suggestGen || token.isCancelled) return;
          setState(() => _suggestions = items);
        } catch (_) {
          if (!mounted || gen != _suggestGen || token.isCancelled) return;
          if (_suggestions.isNotEmpty) {
            setState(() => _suggestions = const []);
          }
        }
      }());
    });
  }

  bool _useLandscapeGrid(
    PluginManifest m,
    List<PluginWorkItem> items,
    PluginFeedDef? activeFeed,
  ) {
    final withAspect = items.where((it) => it.coverAspect != null).toList(growable: false);
    if (withAspect.isNotEmpty) {
      final landscapeCount = withAspect.where((it) => it.coverAspect! > 1.15).length;
      return landscapeCount * 2 >= withAspect.length;
    }
    if (items.isNotEmpty) {
      final videoCount = items
          .where(
            (it) =>
                resolvePluginWorkMediaType(
                  manifest: m,
                  preview: it,
                  feed: activeFeed,
                ) ==
                PluginMediaType.video,
          )
          .length;
      return videoCount * 2 >= items.length;
    }
    return (activeFeed?.mediaType ?? m.type) == PluginMediaType.video;
  }

  bool _useSquareGrid(
    PluginManifest m,
    List<PluginWorkItem> items,
    PluginFeedDef? activeFeed,
  ) {
    if (_useLandscapeGrid(m, items, activeFeed)) return false;
    final withAspect = items.where((it) => it.coverAspect != null).toList(growable: false);
    if (withAspect.isNotEmpty) {
      final squareCount =
          withAspect.where((it) => it.coverAspect! >= 0.85 && it.coverAspect! <= 1.15).length;
      return squareCount * 2 >= withAspect.length;
    }
    return m.category.trim().toLowerCase() == 'asmr';
  }

  bool _isBlockedByRules(PluginWorkItem item, List<ParsedBlockRule> compiledRules) {
    if (compiledRules.isEmpty) return false;
    return matchComicWithCompiledRules(
          title: item.title,
          authors: item.authors,
          tags: item.tags,
          category: item.category,
          rules: compiledRules,
        ) !=
        null;
  }

  void _resetAndLoad() {
    _pageCursors.clear();
    _totalPages = null;
    _hasNext = false;
    unawaited(_loadPage(1, scrollToTop: true));
  }

  void _changePage(int nextPage) {
    final safePage = nextPage < 1 ? 1 : nextPage;
    if (safePage == _page && !_loading && _error == null) return;
    unawaited(_loadPage(safePage, scrollToTop: true));
  }

  Future<void> _loadPage(int targetPage, {bool scrollToTop = false}) async {
    if (_mode == _BrowseMode.localShelf) return;
    final safePage = targetPage < 1 ? 1 : targetPage;
    if (!_activeCancel.isCancelled) _activeCancel.cancel('reload');
    _activeCancel = CancelToken();
    if (scrollToTop && _scrollCtrl.hasClients) {
      unawaited(
        _scrollCtrl.animateTo(
          0,
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutCubic,
        ),
      );
    }
    setState(() {
      _page = safePage;
      _loading = true;
      _loadingMore = false;
      _error = null;
      _loadMoreError = null;
      _items = const [];
    });
    unawaited(_feedPlayerCtrl.stop());

    final token = _activeCancel;
    final ctrl = ref.read(pluginControllerProvider.notifier);

    try {
      final PluginWorkPage res;
      if (_mode == _BrowseMode.search) {
        res = await ctrl.search(
          widget.pluginKey,
          keyword: _activeQuery,
          page: safePage,
          cursor: _pageCursors[safePage],
          filters: _searchFilters,
          cancelToken: token,
        );
      } else if (_mode == _BrowseMode.originFavorites) {
        res = await ctrl.fetchFavorites(
          widget.pluginKey,
          folder: _selectedFavoriteFolder.isEmpty ? null : _selectedFavoriteFolder,
          page: safePage,
          cursor: _pageCursors[safePage],
          cancelToken: token,
        );
      } else {
        res = await ctrl.fetchFeed(
          widget.pluginKey,
          feedKey: _feedKey,
          page: safePage,
          cursor: _pageCursors[safePage],
          options: _feedOptions,
          cancelToken: token,
        );
      }
      if (!mounted || token.isCancelled) return;
      final resolvedPage = res.page > 0 ? res.page : safePage;
      setState(() {
        _items = res.items;
        _page = resolvedPage;
        _hasNext = res.hasNext;
        if (res.totalPages != null && res.totalPages! > 0) {
          _totalPages = res.totalPages;
        }
        if (res.cursor != null && res.cursor!.isNotEmpty) {
          _pageCursors[resolvedPage + 1] = res.cursor!;
        }
        _loading = false;
      });
    } catch (e) {
      if (!mounted || token.isCancelled) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  Future<void> _loadMore() async {
    if (_mode == _BrowseMode.localShelf || _loading || _loadingMore || !_hasNext) {
      return;
    }
    final nextPage = _page + 1;
    final token = _activeCancel;
    final ctrl = ref.read(pluginControllerProvider.notifier);
    setState(() {
      _loadingMore = true;
      _loadMoreError = null;
    });
    try {
      final PluginWorkPage res;
      if (_mode == _BrowseMode.search) {
        res = await ctrl.search(
          widget.pluginKey,
          keyword: _activeQuery,
          page: nextPage,
          cursor: _pageCursors[nextPage],
          filters: _searchFilters,
          cancelToken: token,
        );
      } else if (_mode == _BrowseMode.originFavorites) {
        res = await ctrl.fetchFavorites(
          widget.pluginKey,
          folder: _selectedFavoriteFolder.isEmpty ? null : _selectedFavoriteFolder,
          page: nextPage,
          cursor: _pageCursors[nextPage],
          cancelToken: token,
        );
      } else {
        res = await ctrl.fetchFeed(
          widget.pluginKey,
          feedKey: _feedKey,
          page: nextPage,
          cursor: _pageCursors[nextPage],
          options: _feedOptions,
          cancelToken: token,
        );
      }
      if (!mounted || token.isCancelled) return;
      final resolvedPage = res.page > 0 ? res.page : nextPage;
      final seen = _items.map((e) => e.id).toSet();
      final merged = List<PluginWorkItem>.from(_items);
      for (final it in res.items) {
        if (it.id.isNotEmpty && !seen.add(it.id)) continue;
        merged.add(it);
      }
      setState(() {
        _items = merged;
        _page = resolvedPage;
        _hasNext = res.hasNext;
        if (res.totalPages != null && res.totalPages! > 0) {
          _totalPages = res.totalPages;
        }
        if (res.cursor != null && res.cursor!.isNotEmpty) {
          _pageCursors[resolvedPage + 1] = res.cursor!;
        }
        _loadingMore = false;
        _loadMoreError = null;
      });
    } catch (e) {
      if (!mounted || token.isCancelled) return;
      setState(() {
        _loadingMore = false;
        _loadMoreError = e;
      });
    }
  }

  List<String> _activeTagFilters() {
    final raw = _searchFilters['tags'];
    if (raw is List) {
      return raw
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList(growable: false);
    }
    if (raw is String && raw.trim().isNotEmpty) {
      return [raw.trim()];
    }
    return const [];
  }

  void _clearTagFilter(String tag) {
    final current = _activeTagFilters();
    final next = current.where((t) => t != tag).toList(growable: false);
    setState(() {
      if (next.isEmpty) {
        _searchFilters.remove('tags');
        if (_activeQuery.isEmpty) {
          _mode = _lastNonSearchMode;
          if (_mode == _BrowseMode.localShelf) {
            _loading = false;
            _error = null;
          }
        }
      } else {
        _searchFilters['tags'] = next;
      }
    });
    if (_mode == _BrowseMode.localShelf) {
      if (!_activeCancel.isCancelled) _activeCancel.cancel('local_shelf');
      unawaited(ref.read(pluginLibraryProvider.notifier).ensureLoaded());
      return;
    }
    _resetAndLoad();
  }

  void _submitSearch(String raw) {
    _clearSuggestions();
    final q = raw.trim();
    final plugin = ref.read(pluginControllerProvider.notifier).pluginByKey(widget.pluginKey);
    if (q.isEmpty) {
      final hasTags = _activeTagFilters().isNotEmpty;
      setState(() {
        _activeQuery = '';
        if (!hasTags) {
          _mode = _lastNonSearchMode;
          if (_mode == _BrowseMode.localShelf) {
            _loading = false;
            _error = null;
          }
        } else {
          _mode = _BrowseMode.search;
        }
      });
      if (_mode == _BrowseMode.localShelf) {
        if (!_activeCancel.isCancelled) _activeCancel.cancel('local_shelf');
        unawaited(ref.read(pluginLibraryProvider.notifier).ensureLoaded());
        return;
      }
    } else {
      setState(() {
        _mode = _BrowseMode.search;
        _activeQuery = q;
      });
    }
    if (plugin != null) {
      if (_mode == _BrowseMode.originFavorites) {
        unawaited(_ensureFavoriteFolders(plugin.manifest));
      } else {
        _ensureDynamicOptions(plugin.manifest);
      }
    }
    _resetAndLoad();
  }

  String _formatProgressBadge(PluginProgressRecord p) {
    return switch (p.mediaType) {
      PluginMediaType.video =>
        '${(p.positionSeconds ~/ 60).toString().padLeft(2, '0')}:${(p.positionSeconds % 60).toString().padLeft(2, '0')}',
      PluginMediaType.novel => '第 ${p.pageIndex + 1} 章',
      PluginMediaType.comic => '第 ${p.pageIndex + 1} 页',
      PluginMediaType.mixed => '第 ${p.pageIndex + 1} 页',
    };
  }

  static const int _inlineFilterMaxChoices = 6;

  String _defaultValueFor(PluginFilterDef opt, List<PluginOptionChoice> choices) {
    if (choices.any((c) => c.value == opt.defaultValue)) return opt.defaultValue;
    if (opt.defaultValue.isNotEmpty) return opt.defaultValue;
    if (choices.isNotEmpty) return choices.first.value;
    return '';
  }

  String _effectiveValueFor(
    PluginFilterDef opt,
    List<PluginOptionChoice> choices,
    String? rawValue,
  ) {
    if (rawValue != null) return rawValue;
    return _defaultValueFor(opt, choices);
  }

  String _choiceLabelFor(List<PluginOptionChoice> choices, String value) {
    final found = choices.where((c) => c.value == value).firstOrNull;
    if (found != null && found.label.isNotEmpty) return found.label;
    if (value.isNotEmpty) return value;
    return '默认';
  }

  List<PluginFilterGroupData> _buildFilterGroups({
    required String scope,
    required String? feed,
    required List<PluginFilterDef> defs,
    required String? Function(String key) readRawValue,
  }) {
    final groups = <PluginFilterGroupData>[];
    for (final opt in defs) {
      final choices = _choicesFor(scope, feed, opt);
      final loading = _loadingDynamicKeys.contains(_dynamicKey(scope, feed, opt.key));
      final defaultVal = _defaultValueFor(opt, choices);
      final effectiveVal = _effectiveValueFor(opt, choices, readRawValue(opt.key));
      groups.add(
        PluginFilterGroupData(
          key: opt.key,
          label: opt.label,
          selectedValue: effectiveVal,
          defaultValue: defaultVal,
          choices: choices,
          loading: loading,
        ),
      );
    }
    return groups;
  }

  Widget _buildFilterSection({
    required BuildContext context,
    required String scope,
    required String? feed,
    required List<PluginFilterDef> defs,
    required String? Function(String key) readRawValue,
    required void Function(Map<String, String> updates) onApplyValues,
    required VoidCallback onResetAll,
  }) {
    if (defs.isEmpty) return const SizedBox.shrink();

    final groups = _buildFilterGroups(
      scope: scope,
      feed: feed,
      defs: defs,
      readRawValue: readRawValue,
    );

    if (groups.length == 1 && groups.first.choices.length <= _inlineFilterMaxChoices) {
      final g = groups.first;
      return Padding(
        padding: const EdgeInsets.only(top: 6),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${g.label}：',
                    style: TextStyle(fontSize: 12, color: LiquidTokens.muted(context)),
                  ),
                  if (g.loading) ...[
                    const SizedBox(width: 2),
                    const CupertinoActivityIndicator(radius: 7),
                    const SizedBox(width: 6),
                  ],
                ],
              ),
              for (final choice in g.choices)
                Padding(
                  padding: const EdgeInsets.only(right: 6, bottom: 2),
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: CupertinoButton(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      minimumSize: Size.zero,
                      color: g.selectedValue == choice.value
                          ? LiquidTokens.accentSoft(context)
                          : LiquidTokens.solid(context),
                      borderRadius: BorderRadius.circular(999),
                      onPressed: () {
                        if (choice.value == g.selectedValue) return;
                        onApplyValues({g.key: choice.value});
                      },
                      child: Text(
                        choice.label,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight:
                              g.selectedValue == choice.value ? FontWeight.w600 : FontWeight.w500,
                          color: g.selectedValue == choice.value
                              ? LiquidTokens.accentStrong(context)
                              : LiquidTokens.muted(context),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    }

    final modifiedCount = groups.where((g) => g.selectedValue != g.defaultValue).length;

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (final g in groups)
            Builder(
              builder: (ctx) {
                final isModified = g.selectedValue != g.defaultValue;
                final selectedLabel = _choiceLabelFor(g.choices, g.selectedValue);
                final bgColor = isModified
                    ? LiquidTokens.accentSoft(ctx)
                    : LiquidTokens.solid(ctx);
                final borderColor = isModified
                    ? LiquidTokens.accentStrong(ctx).withValues(alpha: 0.28)
                    : LiquidTokens.separator(ctx);
                final labelColor = isModified
                    ? LiquidTokens.accentStrong(ctx)
                    : LiquidTokens.muted(ctx);
                final valueColor = isModified
                    ? LiquidTokens.accentStrong(ctx)
                    : LiquidTokens.ink(ctx);
                return MouseRegion(
                  cursor: g.choices.isNotEmpty
                      ? SystemMouseCursors.click
                      : SystemMouseCursors.basic,
                  child: Container(
                    decoration: BoxDecoration(
                      color: bgColor,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: borderColor, width: 0.8),
                    ),
                    child: CupertinoButton(
                      key: ValueKey('plugin_filter_pill_${scope}_${g.key}'),
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      minimumSize: Size.zero,
                      borderRadius: BorderRadius.circular(999),
                      onPressed: g.choices.isEmpty
                          ? null
                          : () async {
                              final picked = await showPluginSingleFilterSheet(
                                context: ctx,
                                title: g.label,
                                choices: g.choices,
                                selectedValue: g.selectedValue,
                              );
                              if (!mounted || picked == null || picked == g.selectedValue) return;
                              onApplyValues({g.key: picked});
                            },
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 180),
                            child: Text.rich(
                              TextSpan(
                                children: [
                                  TextSpan(
                                    text: '${g.label}：',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w500,
                                      color: labelColor,
                                    ),
                                  ),
                                  TextSpan(
                                    text: selectedLabel,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: valueColor,
                                    ),
                                  ),
                                ],
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 4),
                          if (g.loading)
                            const CupertinoActivityIndicator(radius: 6.5)
                          else
                            Icon(
                              CupertinoIcons.chevron_down,
                              size: 11,
                              color: isModified
                                  ? LiquidTokens.accentStrong(ctx)
                                  : LiquidTokens.muted(ctx),
                            ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          if (groups.length >= 2)
            Builder(
              builder: (ctx) {
                final hasModified = modifiedCount > 0;
                return MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: Container(
                    decoration: BoxDecoration(
                      color: hasModified
                          ? LiquidTokens.accentSoft(ctx)
                          : LiquidTokens.elevated(ctx),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: hasModified
                            ? LiquidTokens.accentStrong(ctx).withValues(alpha: 0.28)
                            : LiquidTokens.separator(ctx),
                        width: 0.8,
                      ),
                    ),
                    child: CupertinoButton(
                      key: ValueKey('plugin_filter_all_btn_$scope'),
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      minimumSize: Size.zero,
                      borderRadius: BorderRadius.circular(999),
                      onPressed: () async {
                        final notifier = ValueNotifier<List<PluginFilterGroupData>>(groups);
                        _multiFilterNotifier?.dispose();
                        _multiFilterNotifier = notifier;
                        _multiFilterBuilder = () => _buildFilterGroups(
                              scope: scope,
                              feed: feed,
                              defs: defs,
                              readRawValue: readRawValue,
                            );
                        Map<String, String>? result;
                        try {
                          result = await showPluginMultiFilterSheet(
                            context: ctx,
                            groups: groups,
                            groupsListenable: notifier,
                          );
                        } finally {
                          if (identical(_multiFilterNotifier, notifier)) {
                            _multiFilterNotifier = null;
                            _multiFilterBuilder = null;
                          }
                          notifier.dispose();
                        }
                        if (!mounted || result == null) return;
                        final changed = <String, String>{};
                        final latestGroups = _buildFilterGroups(
                          scope: scope,
                          feed: feed,
                          defs: defs,
                          readRawValue: readRawValue,
                        );
                        for (final g in latestGroups) {
                          final nextVal = result[g.key];
                          if (nextVal != null && nextVal != g.selectedValue) {
                            changed[g.key] = nextVal;
                          }
                        }
                        if (changed.isNotEmpty) {
                          onApplyValues(changed);
                        }
                      },
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            CupertinoIcons.slider_horizontal_3,
                            size: 12.5,
                            color: hasModified
                                ? LiquidTokens.accentStrong(ctx)
                                : LiquidTokens.ink(ctx),
                          ),
                          const SizedBox(width: 4),
                          Text(
                            hasModified ? '筛选 ($modifiedCount)' : '筛选',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: hasModified
                                  ? LiquidTokens.accentStrong(ctx)
                                  : LiquidTokens.ink(ctx),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          if (modifiedCount > 0)
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: CupertinoButton(
                key: ValueKey('plugin_filter_reset_btn_$scope'),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                minimumSize: Size.zero,
                onPressed: onResetAll,
                child: Text(
                  '重置',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: LiquidTokens.muted(context),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildEditorialCard({
    required BuildContext context,
    required PluginManifest manifest,
    required PluginFeedDef? activeFeed,
    required bool showMediaBadge,
    required PluginWorkItem item,
    required AppI18n i18n,
    required Color accentColor,
    required bool fixedHeight,
    required bool isBlurPrivacy,
    VoidCallback? onRemoveLocalFavorite,
  }) {
    final itemType = resolvePluginWorkMediaType(
      manifest: manifest,
      preview: item,
      feed: activeFeed,
    );
    final metaParts = <String>[
      if (item.authors.isNotEmpty) item.authors.join(' / '),
      if (item.category.isNotEmpty) item.category,
      if (item.views != null && item.views! > 0) '${formatPluginCount(item.views!)}次',
      if (item.likes.isNotEmpty) '赞 ${item.likes}',
      if (item.uploaded.isNotEmpty) item.uploaded,
      if (item.pages != null) '${item.pages}P',
      if (item.cover.isEmpty && item.duration.isNotEmpty) item.duration,
    ];
    final landscapeCover = (item.coverAspect != null && item.coverAspect! > 1.15) ||
        (item.coverAspect == null && itemType == PluginMediaType.video);
    final coverW = landscapeCover ? 124.0 : 72.0;
    final coverH = landscapeCover ? 76.0 : 104.0;
    final hasMeta = metaParts.isNotEmpty;
    final hasSubtitle = item.subtitle.isNotEmpty;
    final hasTags = item.tags.isNotEmpty;
    final displayTags = item.tags.take(4).toList(growable: false);

    final bodyColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: fixedHeight ? MainAxisSize.max : MainAxisSize.min,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Text(
                i18n.td(item.title),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w600,
                  height: 1.3,
                  color: LiquidTokens.ink(context),
                ),
              ),
            ),
            if (showMediaBadge) ...[
              const SizedBox(width: 6),
              PluginMediaTypeBadge(mediaType: itemType, compact: true),
            ],
            if (item.badge.isNotEmpty) ...[
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: accentColor.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  i18n.td(item.badge),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: accentColor,
                  ),
                ),
              ),
            ],
          ],
        ),
        if (hasMeta) ...[
          const SizedBox(height: 5),
          Row(
            children: [
              Icon(
                item.authors.isNotEmpty ? CupertinoIcons.person : CupertinoIcons.tag,
                size: 12,
                color: LiquidTokens.muted(context),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  i18n.td(metaParts.join(' · ')),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: LiquidTokens.muted(context)),
                ),
              ),
            ],
          ),
        ],
        if (hasSubtitle) ...[
          const SizedBox(height: 5),
          Text(
            i18n.td(item.subtitle),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              height: 1.35,
              color: LiquidTokens.muted(context).withValues(alpha: 0.92),
            ),
          ),
        ],
        if (hasTags) ...[
          if (fixedHeight) const Spacer() else const SizedBox(height: 6),
          ClipRect(
            child: Wrap(
              spacing: 5,
              runSpacing: 4,
              children: [
                for (final tag in displayTags)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: LiquidTokens.elevated(context),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      i18n.td(tag),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 10.5,
                        color: LiquidTokens.muted(context),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ],
    );

    final desktopCard = isDesktopLayout(context);
    return PluginInteractiveCard(
      borderRadius: 14,
      padding: const EdgeInsets.all(12),
      accentGlowColor: accentColor,
      onTap: () => Navigator.of(context, rootNavigator: true).push(
        CupertinoPageRoute(
          builder: (_) => PluginDetailScreen(
            pluginKey: widget.pluginKey,
            workId: item.id,
            preview: item.mediaType != null ? item : item.withMediaType(itemType),
          ),
        ),
      ),
      builder: (cardCtx, hovered) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (item.cover.isNotEmpty) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: SizedBox(
                width: coverW,
                height: coverH,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    AnimatedScale(
                      scale: (hovered && desktopCard) ? 1.04 : 1.0,
                      duration: const Duration(milliseconds: 220),
                      curve: Curves.easeOutCubic,
                      child: PluginCoverImage(
                        pluginKey: widget.pluginKey,
                        url: item.cover,
                        width: coverW,
                        height: coverH,
                        borderRadius: 0,
                        fallbackIcon: pluginMediaTypeIcon(itemType),
                      ),
                    ),
                    if (item.duration.isNotEmpty) ...[
                      const PluginCoverScrim(height: 28, bottomAlpha: 0.56),
                      Positioned(
                        top: (isBlurPrivacy && !landscapeCover) ? 4 : null,
                        right: (isBlurPrivacy && landscapeCover) ? 40 : 4,
                        bottom: (isBlurPrivacy && !landscapeCover)
                            ? null
                            : (isBlurPrivacy ? 8 : 4),
                        child: IgnorePointer(
                          child: PluginCoverDurationBadge(duration: item.duration),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(width: 12),
          ] else
            Container(
              width: 34,
              height: 44,
              margin: const EdgeInsets.only(top: 1, right: 12),
              decoration: BoxDecoration(
                color: accentColor.withValues(alpha: 0.11),
                borderRadius: BorderRadius.circular(9),
                border: Border(
                  left: BorderSide(color: accentColor.withValues(alpha: 0.8), width: 3),
                ),
              ),
              alignment: Alignment.center,
              child: Icon(
                pluginMediaTypeIcon(itemType),
                size: 16,
                color: accentColor,
              ),
            ),
          Expanded(
            child: fixedHeight ? ClipRect(child: bodyColumn) : bodyColumn,
          ),
          if (onRemoveLocalFavorite != null)
            Padding(
              padding: const EdgeInsets.only(left: 4),
              child: CupertinoButton(
                padding: const EdgeInsets.all(4),
                minimumSize: const Size(28, 28),
                onPressed: onRemoveLocalFavorite,
                child: Icon(
                  CupertinoIcons.xmark_circle_fill,
                  size: 18,
                  color: LiquidTokens.muted(cardCtx).withValues(alpha: 0.72),
                ),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.only(left: 6, top: 2),
              child: AnimatedSlide(
                duration: const Duration(milliseconds: 160),
                offset: hovered ? const Offset(0.14, 0) : Offset.zero,
                child: Icon(
                  CupertinoIcons.chevron_right,
                  size: 14,
                  color: hovered
                      ? accentColor
                      : LiquidTokens.muted(cardCtx).withValues(alpha: 0.55),
                ),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pluginState = ref.watch(pluginControllerProvider);
    final plugin = pluginState.plugins.where((p) => p.key == widget.pluginKey).firstOrNull ??
        ref.read(pluginControllerProvider.notifier).pluginByKey(widget.pluginKey);
    if (plugin == null) {
      return CupertinoPageScaffold(
        navigationBar: const CupertinoNavigationBar(middle: Text('插件不存在')),
        child: const Center(child: Text('未找到该插件')),
      );
    }
    final m = plugin.manifest;
    final i18n = ref.watch(appI18nProvider);
    final blockedRules = ref.watch(hybridControllerProvider.select((s) => s.settings.blockedTags));
    final gridSetting = ref.watch(hybridControllerProvider.select((s) => s.settings.gridColumns));
    final isBlurPrivacy = ref.watch(
      hybridControllerProvider.select((s) => s.settings.coverPrivacyMode == CoverPrivacyMode.blur),
    );
    final compiledRules = compileBlockRules(blockedRules);
    final libState = ref.watch(pluginLibraryProvider);
    final localFavorites = libState.favoritesForPlugin(widget.pluginKey);
    final isLocalShelfMode = _mode == _BrowseMode.localShelf;
    final isOriginFavMode = _mode == _BrowseMode.originFavorites;
    final isSearchMode = _mode == _BrowseMode.search;
    final desktop = isDesktopLayout(context);

    final List<PluginWorkItem> visibleItems;
    if (isLocalShelfMode) {
      final sorted = List<PluginFavoriteRecord>.from(localFavorites);
      switch (_localSort) {
        case _LocalShelfSort.recentFavorite:
          sorted.sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
        case _LocalShelfSort.recentProgress:
          sorted.sort((a, b) {
            final pa = libState.progressFor(widget.pluginKey, a.workId)?.updatedAtMs ?? 0;
            final pb = libState.progressFor(widget.pluginKey, b.workId)?.updatedAtMs ?? 0;
            final cmp = pb.compareTo(pa);
            return cmp != 0 ? cmp : b.updatedAtMs.compareTo(a.updatedAtMs);
          });
        case _LocalShelfSort.title:
          sorted.sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
      }
      visibleItems = sorted.map((fav) {
        final prog = libState.progressFor(widget.pluginKey, fav.workId);
        return PluginWorkItem(
          id: fav.workId,
          title: fav.title,
          cover: fav.cover,
          authors: fav.authors,
          category: fav.category,
          badge: prog != null ? _formatProgressBadge(prog) : '',
          mediaType: fav.mediaType.isConcrete ? fav.mediaType : null,
        );
      }).toList(growable: false);
    } else {
      visibleItems =
          _items.where((it) => !_isBlockedByRules(it, compiledRules)).toList(growable: false);
    }

    final activeFeed = _mode == _BrowseMode.feed
        ? m.feeds.where((f) => f.key == _feedKey).firstOrNull
        : null;
    final viewConfig = resolvePluginViewConfig(
      manifest: m,
      feed: activeFeed,
      userOverride: _layoutOverride,
    );
    final activeLayout = isLocalShelfMode &&
            viewConfig.activeLayout == PluginBrowseLayout.shortVideo
        ? PluginBrowseLayout.grid
        : viewConfig.activeLayout;
    final isList = activeLayout == PluginBrowseLayout.list;
    final isTimeline = activeLayout == PluginBrowseLayout.timeline;
    final isMasonry = activeLayout == PluginBrowseLayout.masonry;
    final isShortVideo = activeLayout == PluginBrowseLayout.shortVideo;
    final isInfinite = !isLocalShelfMode &&
        viewConfig.pagination == PluginPaginationMode.infinite;
    final showItemMediaBadge = m.type == PluginMediaType.mixed &&
        (_mode != _BrowseMode.feed || activeFeed?.mediaType == null);
    final accentColor = parsePluginColor(m.color, LiquidTokens.scene(context));

    void openItemDetail(PluginWorkItem item) {
      final itemType = resolvePluginWorkMediaType(
        manifest: m,
        preview: item,
        feed: activeFeed,
      );
      unawaited(_feedPlayerCtrl.stop());
      Navigator.of(context, rootNavigator: true).push(
        CupertinoPageRoute(
          builder: (_) => PluginDetailScreen(
            pluginKey: widget.pluginKey,
            workId: item.id,
            preview: item.mediaType != null ? item : item.withMediaType(itemType),
            sourceLayout: activeLayout,
          ),
        ),
      );
    }

    void openSearchTarget(PluginSearchTarget target) {
      unawaited(_feedPlayerCtrl.stop());
      Navigator.of(context).push(
        CupertinoPageRoute(
          builder: (_) => PluginBrowseScreen(
            pluginKey: widget.pluginKey,
            initialQuery: target.keyword.isNotEmpty ? target.keyword : null,
            initialFilters: target.filters.isNotEmpty ? target.filters : null,
          ),
        ),
      );
    }

    Future<void> openLayoutAction() async {
      if (viewConfig.supportedLayouts.length <= 2) {
        final other = viewConfig.supportedLayouts
                .where((l) => l != activeLayout)
                .firstOrNull ??
            PluginBrowseLayout.grid;
        await _persistLayoutPreference(other);
        return;
      }
      final picked = await showPluginLayoutPickerSheet(
        context,
        supported: viewConfig.supportedLayouts,
        active: activeLayout,
        defaultLayout: viewConfig.defaultLayout,
        hasUserOverride: _layoutOverride != null,
      );
      if (!mounted || picked == null) return;
      if (picked.resetToDefault) {
        await _persistLayoutPreference(null);
      } else if (picked.layout != null && picked.layout != activeLayout) {
        await _persistLayoutPreference(picked.layout);
      }
    }

    void selectFeedByKey(String nextKey) {
      final feed = m.feeds.where((f) => f.key == nextKey).firstOrNull;
      if (feed == null) return;
      if (_mode == _BrowseMode.feed && _feedKey == feed.key) return;
      if (_mode == _BrowseMode.localShelf &&
          _preLocalShelfSnapshot?.mode == _BrowseMode.feed &&
          _preLocalShelfSnapshot?.feedKey == feed.key) {
        _restoreFromLocalShelf(m);
        return;
      }
      _preLocalShelfSnapshot = null;
      _clearSuggestions();
      unawaited(_feedPlayerCtrl.stop());
      setState(() {
        _mode = _BrowseMode.feed;
        _lastNonSearchMode = _BrowseMode.feed;
        _feedKey = feed.key;
        _layoutOverride = null;
        _initFeedOptions(m);
        for (final opt in feed.options) {
          if (opt.dependsOn.isEmpty) continue;
          final ck = _dynamicKey('feed', _feedKey, opt.key);
          _dynamicGen[ck] = (_dynamicGen[ck] ?? 0) + 1;
          _dynamicOptions.remove(ck);
          _loadingDynamicKeys.remove(ck);
        }
      });
      unawaited(_loadSavedLayoutPreference());
      _ensureDynamicOptions(m);
      _resetAndLoad();
    }

    // Fullscreen vertical short-video immersive stream (shares loaded items/cursors).
    if (isShortVideo &&
        !isLocalShelfMode &&
        !_loading &&
        _error == null &&
        visibleItems.isNotEmpty) {
      final activeDefs = isSearchMode
          ? m.searchFilters
          : (activeFeed?.options ?? const <PluginFilterDef>[]);
      final scope = isSearchMode ? 'search' : 'feed';
      final filterFeed = isSearchMode ? null : _feedKey;
      final groups = activeDefs.isEmpty
          ? const <PluginFilterGroupData>[]
          : _buildFilterGroups(
              scope: scope,
              feed: filterFeed,
              defs: activeDefs,
              readRawValue: (k) => isSearchMode
                  ? _searchFilters[k]?.toString()
                  : _feedOptions[k],
            );
      final modifiedFilterCount =
          groups.where((g) => g.selectedValue != g.defaultValue).length;

      return PluginShortVideoFeedView(
        plugin: plugin,
        items: visibleItems,
        hasNext: _hasNext,
        loadingMore: _loadingMore,
        onLoadMore: () => unawaited(_loadMore()),
        onBack: () => Navigator.of(context).maybePop(),
        onSwitchToGrid: () => unawaited(_persistLayoutPreference(PluginBrowseLayout.grid)),
        onOpenLayoutPicker: () => unawaited(openLayoutAction()),
        onOpenSearch: () {
          unawaited(_persistLayoutPreference(PluginBrowseLayout.grid));
        },
        hasFilters: activeDefs.isNotEmpty,
        modifiedFilterCount: modifiedFilterCount,
        onOpenFilter: activeDefs.isEmpty
            ? null
            : () async {
                final notifier = ValueNotifier<List<PluginFilterGroupData>>(groups);
                _multiFilterNotifier?.dispose();
                _multiFilterNotifier = notifier;
                _multiFilterBuilder = () => _buildFilterGroups(
                      scope: scope,
                      feed: filterFeed,
                      defs: activeDefs,
                      readRawValue: (k) => isSearchMode
                          ? _searchFilters[k]?.toString()
                          : _feedOptions[k],
                    );
                Map<String, String>? result;
                try {
                  result = await showPluginMultiFilterSheet(
                    context: context,
                    groups: groups,
                    groupsListenable: notifier,
                  );
                } finally {
                  if (identical(_multiFilterNotifier, notifier)) {
                    _multiFilterNotifier = null;
                    _multiFilterBuilder = null;
                  }
                  notifier.dispose();
                }
                if (!mounted || result == null) return;
                final changed = <String, String>{};
                final latest = _buildFilterGroups(
                  scope: scope,
                  feed: filterFeed,
                  defs: activeDefs,
                  readRawValue: (k) => isSearchMode
                      ? _searchFilters[k]?.toString()
                      : _feedOptions[k],
                );
                for (final g in latest) {
                  final nextVal = result[g.key];
                  if (nextVal != null && nextVal != g.selectedValue) {
                    changed[g.key] = nextVal;
                  }
                }
                if (changed.isEmpty) return;
                setState(() {
                  if (isSearchMode) {
                    _searchFilters.addAll(changed);
                  } else {
                    _feedOptions.addAll(changed);
                  }
                });
                _invalidateDependentFilters(
                  manifest: m,
                  scope: scope,
                  feed: filterFeed,
                  defs: activeDefs,
                  changedKeys: changed.keys.toSet(),
                  targetMap: isSearchMode ? _searchFilters : _feedOptions,
                );
                _resetAndLoad();
              },
        feeds: isSearchMode ? const [] : m.feeds,
        activeFeedKey: _feedKey,
        onSelectFeed: selectFeedByKey,
        onOpenSearchTarget: openSearchTarget,
        externalPlayerController: _feedPlayerCtrl,
      );
    }

    final controls = Padding(
      padding: EdgeInsets.fromLTRB(desktop ? 0 : 16, 10, desktop ? 0 : 16, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          CupertinoSearchTextField(
            controller: _searchCtrl,
            placeholder: m.searchHint.isNotEmpty ? m.searchHint : '搜索作品或作者',
            onChanged: (value) => _onSearchChanged(m, value),
            onSubmitted: _submitSearch,
            onSuffixTap: () {
              setState(() {
                _searchCtrl.clear();
                _searchFilters.clear();
                for (final f in m.searchFilters) {
                  if (f.defaultValue.isNotEmpty) {
                    _searchFilters[f.key] = f.defaultValue;
                  }
                }
                for (final f in m.searchFilters) {
                  if (f.dependsOn.isEmpty) continue;
                  final ck = _dynamicKey('search', null, f.key);
                  _dynamicGen[ck] = (_dynamicGen[ck] ?? 0) + 1;
                  _dynamicOptions.remove(ck);
                  _loadingDynamicKeys.remove(ck);
                }
              });
              _clearSuggestions();
              _submitSearch('');
            },
          ),
          if (_suggestions.isNotEmpty) ...[
            const SizedBox(height: 8),
            LiquidSolidCard(
              borderRadius: 14,
              padding: const EdgeInsets.fromLTRB(12, 9, 10, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Text(
                        '搜索建议',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: LiquidTokens.muted(context),
                        ),
                      ),
                      const Spacer(),
                      GestureDetector(
                        onTap: _clearSuggestions,
                        child: Icon(
                          CupertinoIcons.xmark,
                          size: 13,
                          color: LiquidTokens.muted(context),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 7),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final s in _suggestions)
                        MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: CupertinoButton(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                            minimumSize: Size.zero,
                            color: LiquidTokens.elevated(context),
                            borderRadius: BorderRadius.circular(999),
                            onPressed: () {
                              _searchCtrl.text = s;
                              _searchCtrl.selection = TextSelection.collapsed(offset: s.length);
                              _clearSuggestions();
                              _submitSearch(s);
                            },
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  CupertinoIcons.search,
                                  size: 11.5,
                                  color: LiquidTokens.muted(context),
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  s,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: LiquidTokens.ink(context),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
          if (isLocalShelfMode || isOriginFavMode) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: LiquidTokens.accentSoft(context),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: LiquidTokens.accent(context).withValues(alpha: 0.25),
                  width: 0.8,
                ),
              ),
              child: Row(
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: LiquidTokens.accentStrong(context),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Text(
                      isLocalShelfMode
                          ? '正在浏览本地书架 · 共 ${visibleItems.length} 项'
                          : '正在浏览原站收藏夹',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: LiquidTokens.accentStrong(context),
                      ),
                    ),
                  ),
                  if (m.feeds.isNotEmpty)
                    CupertinoButton(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      minimumSize: Size.zero,
                      onPressed: () {
                        if (isLocalShelfMode) {
                          _exitLocalShelfMode(m);
                        } else {
                          selectFeedByKey(m.feeds.first.key);
                        }
                      },
                      child: Text(
                        '返回常规',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: LiquidTokens.accentStrong(context),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
          if (!isSearchMode && m.feeds.isNotEmpty) ...[
            const SizedBox(height: 12),
            LiquidEditorialTabBar<String>(
              value: _mode == _BrowseMode.feed ? _feedKey : '',
              items: [
                for (final feed in m.feeds) (value: feed.key, label: feed.label),
              ],
              onChanged: selectFeedByKey,
            ),
          ],
          if (isLocalShelfMode) ...[
            const SizedBox(height: 6),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  Text(
                    '排序：',
                    style: TextStyle(fontSize: 12, color: LiquidTokens.muted(context)),
                  ),
                  for (final opt in const [
                    (value: _LocalShelfSort.recentFavorite, label: '最近收藏'),
                    (value: _LocalShelfSort.recentProgress, label: '最近进度'),
                    (value: _LocalShelfSort.title, label: '标题'),
                  ])
                    Padding(
                      padding: const EdgeInsets.only(right: 6, bottom: 2),
                      child: MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: CupertinoButton(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          minimumSize: Size.zero,
                          color: _localSort == opt.value
                              ? LiquidTokens.accentSoft(context)
                              : LiquidTokens.solid(context),
                          borderRadius: BorderRadius.circular(999),
                          onPressed: () => setState(() => _localSort = opt.value),
                          child: Text(
                            opt.label,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight:
                                  _localSort == opt.value ? FontWeight.w600 : FontWeight.w500,
                              color: _localSort == opt.value
                                  ? LiquidTokens.accentStrong(context)
                                  : LiquidTokens.muted(context),
                            ),
                          ),
                        ),
                      ),
                    ),
                  const SizedBox(width: 6),
                  Text(
                    '仅存本地 · 无需登录',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: LiquidTokens.muted(context).withValues(alpha: 0.78),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (_mode == _BrowseMode.feed &&
              activeFeed != null &&
              activeFeed.options.isNotEmpty)
            _buildFilterSection(
              context: context,
              scope: 'feed',
              feed: _feedKey,
              defs: activeFeed.options,
              readRawValue: (key) => _feedOptions[key],
              onApplyValues: (updates) {
                setState(() {
                  _feedOptions.addAll(updates);
                });
                _invalidateDependentFilters(
                  manifest: m,
                  scope: 'feed',
                  feed: _feedKey,
                  defs: activeFeed.options,
                  changedKeys: updates.keys.toSet(),
                  targetMap: _feedOptions,
                );
                _resetAndLoad();
              },
              onResetAll: () {
                final changed = <String>{};
                setState(() {
                  for (final opt in activeFeed.options) {
                    final defVal = _defaultValueFor(opt, _choicesFor('feed', _feedKey, opt));
                    final prev = _feedOptions[opt.key];
                    if (defVal.isNotEmpty) {
                      if (prev != defVal) changed.add(opt.key);
                      _feedOptions[opt.key] = defVal;
                    } else {
                      if (prev != null) changed.add(opt.key);
                      _feedOptions.remove(opt.key);
                    }
                  }
                });
                if (changed.isNotEmpty) {
                  _invalidateDependentFilters(
                    manifest: m,
                    scope: 'feed',
                    feed: _feedKey,
                    defs: activeFeed.options,
                    changedKeys: changed,
                    targetMap: _feedOptions,
                  );
                }
                _resetAndLoad();
              },
            ),
          if (isOriginFavMode &&
              m.capabilities.favoriteFolders &&
              (_favoriteFolders.isNotEmpty || _loadingFavoriteFolders)) ...[
            const SizedBox(height: 6),
            Builder(
              builder: (ctx) {
                final displayFolders = <PluginFavoriteFolder>[
                  if (!_favoriteFolders.any((f) => f.id.isEmpty))
                    const PluginFavoriteFolder(id: '', name: '全部'),
                  ..._favoriteFolders,
                ];
                return SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      Text(
                        '收藏夹：',
                        style: TextStyle(fontSize: 12, color: LiquidTokens.muted(ctx)),
                      ),
                      if (_loadingFavoriteFolders) ...[
                        const SizedBox(width: 2),
                        const CupertinoActivityIndicator(radius: 7),
                        const SizedBox(width: 6),
                      ],
                      for (final folder in displayFolders)
                        Padding(
                          padding: const EdgeInsets.only(right: 6, bottom: 2),
                          child: MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: CupertinoButton(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                              minimumSize: Size.zero,
                              color: _selectedFavoriteFolder == folder.id
                                  ? LiquidTokens.accentSoft(ctx)
                                  : LiquidTokens.solid(ctx),
                              borderRadius: BorderRadius.circular(999),
                              onPressed: () {
                                if (_selectedFavoriteFolder == folder.id) return;
                                setState(() => _selectedFavoriteFolder = folder.id);
                                _resetAndLoad();
                              },
                              child: Text(
                                folder.count != null
                                    ? '${folder.name} (${folder.count})'
                                    : folder.name,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: _selectedFavoriteFolder == folder.id
                                      ? FontWeight.w600
                                      : FontWeight.w500,
                                  color: _selectedFavoriteFolder == folder.id
                                      ? LiquidTokens.accentStrong(ctx)
                                      : LiquidTokens.muted(ctx),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
          ],
          if (isSearchMode && _activeTagFilters().isNotEmpty) ...[
            const SizedBox(height: 8),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  Text(
                    '筛选标签：',
                    style: TextStyle(fontSize: 12, color: LiquidTokens.muted(context)),
                  ),
                  for (final tag in _activeTagFilters())
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: CupertinoButton(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        minimumSize: Size.zero,
                        color: LiquidTokens.accentSoft(context),
                        borderRadius: BorderRadius.circular(999),
                        onPressed: () => _clearTagFilter(tag),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              i18n.td(tag),
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: LiquidTokens.accentStrong(context),
                              ),
                            ),
                            const SizedBox(width: 4),
                            Icon(
                              CupertinoIcons.xmark,
                              size: 11,
                              color: LiquidTokens.accentStrong(context),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
          if (isSearchMode && m.searchFilters.isNotEmpty)
            _buildFilterSection(
              context: context,
              scope: 'search',
              feed: null,
              defs: m.searchFilters,
              readRawValue: (key) => _searchFilters[key]?.toString(),
              onApplyValues: (updates) {
                setState(() {
                  _searchFilters.addAll(updates);
                });
                _invalidateDependentFilters(
                  manifest: m,
                  scope: 'search',
                  feed: null,
                  defs: m.searchFilters,
                  changedKeys: updates.keys.toSet(),
                  targetMap: _searchFilters,
                );
                _resetAndLoad();
              },
              onResetAll: () {
                final changed = <String>{};
                setState(() {
                  for (final f in m.searchFilters) {
                    final defVal = _defaultValueFor(f, _choicesFor('search', null, f));
                    final prev = _searchFilters[f.key]?.toString();
                    if (defVal.isNotEmpty) {
                      if (prev != defVal) changed.add(f.key);
                      _searchFilters[f.key] = defVal;
                    } else {
                      if (prev != null) changed.add(f.key);
                      _searchFilters.remove(f.key);
                    }
                  }
                });
                if (changed.isNotEmpty) {
                  _invalidateDependentFilters(
                    manifest: m,
                    scope: 'search',
                    feed: null,
                    defs: m.searchFilters,
                    changedKeys: changed,
                    targetMap: _searchFilters,
                  );
                }
                _resetAndLoad();
              },
            ),
        ],
      ),
    );

    Widget contentSliver;
    if (!isLocalShelfMode && _loading) {
      final loadingLandscape =
          m.type == PluginMediaType.video || m.category.trim().toLowerCase() == 'video';
      contentSliver = PluginBrowseSkeletonSliver(
        layout: activeLayout,
        desktop: desktop,
        landscape: loadingLandscape,
      );
    } else if (!isLocalShelfMode && _error != null) {
      contentSliver = SliverFillRemaining(
        hasScrollBody: false,
        child: Center(
          child: Padding(
            padding: EdgeInsets.only(bottom: desktop ? 24 : 96),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                PluginErrorView(
                  error: _error!,
                  onRetry: () => _loadPage(_page),
                  onOpenAccount: () => unawaited(_openAccountAndRefresh(plugin)),
                  onSolveChallenge: () async {
                    final challengeUrl = BrowserTransport.resolveChallengeUrl(
                      error: _error,
                      manifest: plugin.manifest,
                    );
                    if (challengeUrl == null || challengeUrl.isEmpty) return;
                    final bridge =
                        await ref.read(pluginControllerProvider.notifier).bridgeFor(plugin.key);
                    if (!context.mounted) return;
                    try {
                      final ok = await BrowserTransport.instance.openInteractiveBrowser(
                        context: context,
                        plugin: plugin,
                        bridge: bridge,
                        initialUrl: challengeUrl,
                        mode: BrowserTransport.sessionModeForError(_error),
                      );
                      if (ok && mounted) {
                        unawaited(_loadPage(_page));
                      }
                    } catch (_) {}
                  },
                ),
                if (_page > 1)
                  LiquidPaginationBar(
                    page: _page,
                    pageCount: _totalPages,
                    hasNext: false,
                    onPageChange: _changePage,
                  ),
              ],
            ),
          ),
        ),
      );
    } else if (visibleItems.isEmpty) {
      if (isLocalShelfMode) {
        contentSliver = SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: Padding(
              padding: EdgeInsets.fromLTRB(28, 24, 28, desktop ? 24 : 96),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    CupertinoIcons.collections,
                    size: 40,
                    color: LiquidTokens.muted(context).withValues(alpha: 0.55),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    '本地书架暂无收藏',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: LiquidTokens.ink(context),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '在作品详情页点击「本地收藏」即可加入，无需登录且各插件相互独立。',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 12.5, color: LiquidTokens.muted(context)),
                  ),
                ],
              ),
            ),
          ),
        );
      } else {
        contentSliver = SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: Padding(
              padding: EdgeInsets.fromLTRB(24, 24, 24, desktop ? 24 : 96),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _page > 1
                        ? i18n.s.noMoreOnPage
                        : (isOriginFavMode ? '原站收藏夹暂无作品' : '暂无内容'),
                    style: TextStyle(color: LiquidTokens.muted(context)),
                  ),
                  if (_page > 1 || _hasNext || (_totalPages != null && _totalPages! > 1)) ...[
                    const SizedBox(height: 12),
                    LiquidPaginationBar(
                      page: _page,
                      pageCount: _totalPages,
                      hasNext: _items.isEmpty ? false : _hasNext,
                      onPageChange: _changePage,
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      }
    } else if (isTimeline) {
      contentSliver = PluginTimelineSliver(
        plugin: plugin,
        items: visibleItems,
        activeFeed: activeFeed,
        playerController: _feedPlayerCtrl,
        showMediaBadge: showItemMediaBadge,
        desktop: desktop,
        onOpenDetail: openItemDetail,
        onOpenSearchTarget: openSearchTarget,
        onRemoveLocalFavorite: isLocalShelfMode
            ? (it) => unawaited(
                  ref
                      .read(pluginLibraryProvider.notifier)
                      .removeFavorite(widget.pluginKey, it.id),
                )
            : null,
      );
    } else if (isMasonry) {
      contentSliver = PluginMasonrySliver(
        plugin: plugin,
        items: visibleItems,
        activeFeed: activeFeed,
        i18n: i18n,
        gridColumns: gridSetting,
        desktop: desktop,
        isLocalShelfMode: isLocalShelfMode,
        isBlurPrivacy: isBlurPrivacy,
        showMediaBadge: showItemMediaBadge,
        onOpenDetail: (idx) => openItemDetail(visibleItems[idx]),
        onTapItem: (idx) {
          final tapped = visibleItems[idx];
          final tappedType = resolvePluginWorkMediaType(
            manifest: m,
            preview: tapped,
            feed: activeFeed,
          );
          if (tappedType == PluginMediaType.comic &&
              (tapped.pages == null || tapped.pages! <= 1)) {
            final lbItems = <PluginLightboxItem>[];
            var lbIdx = 0;
            for (var i = 0; i < visibleItems.length; i++) {
              final it = visibleItems[i];
              final url = it.media.isNotEmpty
                  ? it.media.first.fullUrl
                  : it.cover;
              if (url.isEmpty) continue;
              if (i == idx) lbIdx = lbItems.length;
              lbItems.add(
                PluginLightboxItem(
                  url: url,
                  preview: it.cover,
                  title: it.title,
                  onOpenDetail: () => openItemDetail(it),
                ),
              );
            }
            if (lbItems.isNotEmpty) {
              Navigator.of(context, rootNavigator: true).push(
                CupertinoPageRoute(
                  fullscreenDialog: true,
                  builder: (_) => PluginLightboxViewer(
                    pluginKey: widget.pluginKey,
                    items: lbItems,
                    initialIndex: lbIdx,
                  ),
                ),
              );
              return;
            }
          }
          openItemDetail(tapped);
        },
        onRemoveLocalFavorite: isLocalShelfMode
            ? (it) => unawaited(
                  ref
                      .read(pluginLibraryProvider.notifier)
                      .removeFavorite(widget.pluginKey, it.id),
                )
            : null,
      );
    } else if (isList) {
      final anyCover = visibleItems.any((e) => e.cover.isNotEmpty);
      final anyRich = visibleItems.any((e) => e.subtitle.isNotEmpty || e.tags.isNotEmpty);
      final double extent = anyCover ? (anyRich ? 156 : 132) : (anyRich ? 132 : 96);

      if (desktop) {
        contentSliver = SliverPadding(
          padding: const EdgeInsets.only(top: 4, bottom: 16),
          sliver: SliverLayoutBuilder(
            builder: (ctx, constraints) {
              if (constraints.crossAxisExtent >= 760) {
                return SliverGrid(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12,
                    mainAxisExtent: extent,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (itemCtx, idx) => _buildEditorialCard(
                      context: itemCtx,
                      manifest: m,
                      activeFeed: activeFeed,
                      showMediaBadge: showItemMediaBadge,
                      item: visibleItems[idx],
                      i18n: i18n,
                      accentColor: accentColor,
                      fixedHeight: true,
                      isBlurPrivacy: isBlurPrivacy,
                      onRemoveLocalFavorite: isLocalShelfMode
                          ? () => unawaited(
                                ref
                                    .read(pluginLibraryProvider.notifier)
                                    .removeFavorite(widget.pluginKey, visibleItems[idx].id),
                              )
                          : null,
                    ),
                    childCount: visibleItems.length,
                  ),
                );
              }
              return SliverList.separated(
                itemCount: visibleItems.length,
                separatorBuilder: (_, __) => const SizedBox(height: 10),
                itemBuilder: (itemCtx, idx) => _buildEditorialCard(
                  context: itemCtx,
                  manifest: m,
                  activeFeed: activeFeed,
                  showMediaBadge: showItemMediaBadge,
                  item: visibleItems[idx],
                  i18n: i18n,
                  accentColor: accentColor,
                  fixedHeight: false,
                  isBlurPrivacy: isBlurPrivacy,
                  onRemoveLocalFavorite: isLocalShelfMode
                      ? () => unawaited(
                            ref
                                .read(pluginLibraryProvider.notifier)
                                .removeFavorite(widget.pluginKey, visibleItems[idx].id),
                          )
                      : null,
                ),
              );
            },
          ),
        );
      } else {
        contentSliver = SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
          sliver: SliverList.separated(
            itemCount: visibleItems.length,
            separatorBuilder: (_, __) => const SizedBox(height: 10),
            itemBuilder: (itemCtx, idx) => _buildEditorialCard(
              context: itemCtx,
              manifest: m,
              activeFeed: activeFeed,
              showMediaBadge: showItemMediaBadge,
              item: visibleItems[idx],
              i18n: i18n,
              accentColor: accentColor,
              fixedHeight: false,
              isBlurPrivacy: isBlurPrivacy,
              onRemoveLocalFavorite: isLocalShelfMode
                  ? () => unawaited(
                        ref
                            .read(pluginLibraryProvider.notifier)
                            .removeFavorite(widget.pluginKey, visibleItems[idx].id),
                      )
                  : null,
            ),
          ),
        );
      }
    } else {
      final landscapeGrid = _useLandscapeGrid(m, visibleItems, activeFeed);
      final squareGrid = !landscapeGrid && _useSquareGrid(m, visibleItems, activeFeed);
      final isLiveCategory = m.category.trim().toLowerCase() == 'live';
      final isAsmrCategory = m.category.trim().toLowerCase() == 'asmr';
      final viewportWidth = MediaQuery.sizeOf(context).width;
      final subMetas = visibleItems
          .map(
            (item) => [
              if (item.authors.isNotEmpty) item.authors.first,
              if (item.pages != null) '${item.pages}P',
              if (item.views != null && item.views! > 0) '${formatPluginCount(item.views!)}次',
              if (item.likes.isNotEmpty) '赞 ${item.likes}',
              if (item.category.isNotEmpty) i18n.td(item.category),
              if (item.badge.isNotEmpty) i18n.td(item.badge),
            ].join(' · '),
          )
          .toList(growable: false);
      final hasAnySubMeta = subMetas.any((s) => s.isNotEmpty);
      contentSliver = SliverPadding(
        padding: EdgeInsets.fromLTRB(desktop ? 0 : 16, 4, desktop ? 0 : 16, 16),
        sliver: SliverLayoutBuilder(
          builder: (ctx, constraints) {
            final metrics = resolvePluginGridMetrics(
              viewportWidth: viewportWidth,
              contentWidth: constraints.crossAxisExtent,
              gridColumns: gridSetting,
              desktop: desktop,
              landscape: landscapeGrid,
              square: squareGrid,
            );
            final isCompact = !desktop && metrics.crossAxisCount >= 3;
            final isUltraCompact = !desktop && metrics.crossAxisCount >= 4;
            final cardRadius = isUltraCompact ? 10.0 : (isCompact ? 12.0 : 14.0);
            final cardPad = isUltraCompact ? 4.0 : (isCompact ? 5.0 : 6.0);
            final coverRadius = isUltraCompact ? 7.0 : (isCompact ? 8.5 : 10.0);
            final titleSize = isUltraCompact ? 10.5 : (isCompact ? 11.5 : 12.5);
            final metaSize = isUltraCompact ? 9.5 : (isCompact ? 10.0 : 10.5);
            final titleGap = isUltraCompact ? 4.0 : (isCompact ? 5.0 : 7.0);
            final titleMaxLines = (isUltraCompact && landscapeGrid) ? 1 : 2;
            final removeSize = isCompact ? 22.0 : 26.0;
            final removeIconSize = isCompact ? 11.0 : 13.0;
            final removeInset = isCompact ? 4.0 : 6.0;

            return SliverGrid(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: metrics.crossAxisCount,
                mainAxisSpacing: metrics.mainAxisSpacing,
                crossAxisSpacing: metrics.crossAxisSpacing,
                childAspectRatio: metrics.childAspectRatio,
              ),
              delegate: SliverChildBuilderDelegate(
                (itemCtx, idx) {
                  final item = visibleItems[idx];
                  final itemType = resolvePluginWorkMediaType(
                    manifest: m,
                    preview: item,
                    feed: activeFeed,
                  );
                  final subMeta = subMetas[idx];
                  final showLiveBadge = !showItemMediaBadge && (isLiveCategory || item.isLive == true);
                  final showAsmrBadge = !showItemMediaBadge && !showLiveBadge && isAsmrCategory;
                  final showLiveViewers = showLiveBadge && item.views != null && item.views! > 0;
                  final needsStack = isLocalShelfMode ||
                      item.duration.isNotEmpty ||
                      showItemMediaBadge ||
                      showLiveBadge ||
                      showAsmrBadge ||
                      showLiveViewers;
                  return PluginInteractiveCard(
                    borderRadius: cardRadius,
                    padding: EdgeInsets.all(cardPad),
                    accentGlowColor: accentColor,
                    enablePressSpring: false,
                    onTap: () => Navigator.of(itemCtx, rootNavigator: true).push(
                      CupertinoPageRoute(
                        builder: (_) => PluginDetailScreen(
                          pluginKey: widget.pluginKey,
                          workId: item.id,
                          preview: item.mediaType != null ? item : item.withMediaType(itemType),
                        ),
                      ),
                    ),
                    builder: (_, hovered) => Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(coverRadius),
                            child: needsStack
                                ? Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      AnimatedScale(
                                        scale: (hovered && desktop) ? 1.035 : 1.0,
                                        duration: const Duration(milliseconds: 240),
                                        curve: Curves.easeOutCubic,
                                        child: PluginCoverImage(
                                          pluginKey: widget.pluginKey,
                                          url: item.cover,
                                          borderRadius: 0,
                                          allowPreview: !isUltraCompact,
                                          fallbackIcon: pluginMediaTypeIcon(itemType),
                                        ),
                                      ),
                                      if (item.duration.isNotEmpty || showLiveViewers)
                                        const PluginCoverScrim(height: 36, bottomAlpha: 0.58),
                                      if (showItemMediaBadge)
                                        Positioned(
                                          top: removeInset,
                                          left: removeInset,
                                          child: IgnorePointer(
                                            child: PluginMediaTypeBadge(
                                              mediaType: itemType,
                                              compact: true,
                                              overlay: true,
                                            ),
                                          ),
                                        ),
                                      if (showLiveBadge)
                                        Positioned(
                                          top: removeInset,
                                          left: removeInset,
                                          child: IgnorePointer(
                                            child: Container(
                                              key: ValueKey('live_badge_${item.id}'),
                                              padding: EdgeInsets.symmetric(
                                                horizontal: isUltraCompact ? 5 : 6.5,
                                                vertical: 2,
                                              ),
                                              decoration: BoxDecoration(
                                                color: const Color(0xE8E11D48),
                                                borderRadius: BorderRadius.circular(999),
                                                border: Border.all(
                                                  color: CupertinoColors.white.withValues(alpha: 0.28),
                                                  width: 0.6,
                                                ),
                                                boxShadow: const [
                                                  BoxShadow(
                                                    color: Color(0x55E11D48),
                                                    blurRadius: 8,
                                                  ),
                                                ],
                                              ),
                                              child: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Container(
                                                    width: 5,
                                                    height: 5,
                                                    decoration: const BoxDecoration(
                                                      color: CupertinoColors.white,
                                                      shape: BoxShape.circle,
                                                    ),
                                                  ),
                                                  const SizedBox(width: 4),
                                                  Text(
                                                    'LIVE',
                                                    style: TextStyle(
                                                      fontSize: isUltraCompact ? 8.5 : 9.5,
                                                      fontWeight: FontWeight.w800,
                                                      letterSpacing: 0.4,
                                                      color: CupertinoColors.white,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ),
                                      if (showAsmrBadge)
                                        Positioned(
                                          top: removeInset,
                                          left: removeInset,
                                          child: IgnorePointer(
                                            child: Container(
                                              padding: const EdgeInsets.all(4.5),
                                              decoration: BoxDecoration(
                                                color: const Color(0x9E0F1920),
                                                shape: BoxShape.circle,
                                                border: Border.all(
                                                  color: CupertinoColors.white.withValues(alpha: 0.22),
                                                  width: 0.6,
                                                ),
                                              ),
                                              child: Icon(
                                                CupertinoIcons.headphones,
                                                size: isUltraCompact ? 10 : 12,
                                                color: CupertinoColors.white,
                                              ),
                                            ),
                                          ),
                                        ),
                                      if (showLiveViewers)
                                        Positioned(
                                          left: removeInset,
                                          bottom: removeInset,
                                          child: IgnorePointer(
                                            child: PluginBadgePill(
                                              label: formatPluginCount(item.views!),
                                              icon: CupertinoIcons.eye_fill,
                                              compact: true,
                                              darkOverlay: true,
                                            ),
                                          ),
                                        ),
                                      if (isLocalShelfMode)
                                        Positioned(
                                          top: removeInset,
                                          right: removeInset,
                                          child: GestureDetector(
                                            behavior: HitTestBehavior.opaque,
                                            onTap: () => unawaited(
                                              ref
                                                  .read(pluginLibraryProvider.notifier)
                                                  .removeFavorite(widget.pluginKey, item.id),
                                            ),
                                            child: Container(
                                              width: removeSize,
                                              height: removeSize,
                                              decoration: BoxDecoration(
                                                color: const Color(0xA80F1920),
                                                shape: BoxShape.circle,
                                                border: Border.all(
                                                  color: CupertinoColors.white.withValues(alpha: 0.24),
                                                  width: 0.6,
                                                ),
                                              ),
                                              alignment: Alignment.center,
                                              child: Icon(
                                                CupertinoIcons.xmark,
                                                size: removeIconSize,
                                                color: CupertinoColors.white,
                                              ),
                                            ),
                                          ),
                                        ),
                                      if (item.duration.isNotEmpty)
                                        Positioned(
                                          right: (isBlurPrivacy && !isUltraCompact && item.cover.trim().isNotEmpty)
                                              ? 40
                                              : removeInset,
                                          bottom: (isBlurPrivacy && !isUltraCompact && item.cover.trim().isNotEmpty)
                                              ? 8
                                              : removeInset,
                                          child: IgnorePointer(
                                            child: PluginCoverDurationBadge(duration: item.duration),
                                          ),
                                        ),
                                    ],
                                  )
                                : AnimatedScale(
                                    scale: (hovered && desktop) ? 1.035 : 1.0,
                                    duration: const Duration(milliseconds: 240),
                                    curve: Curves.easeOutCubic,
                                    child: PluginCoverImage(
                                      pluginKey: widget.pluginKey,
                                      url: item.cover,
                                      borderRadius: 0,
                                      allowPreview: !isUltraCompact,
                                      fallbackIcon: pluginMediaTypeIcon(itemType),
                                    ),
                                  ),
                          ),
                        ),
                        SizedBox(height: titleGap),
                        Padding(
                          padding: EdgeInsets.symmetric(horizontal: isUltraCompact ? 1 : 2),
                          child: FixedLineTextSlot(
                            text: i18n.td(item.title),
                            lines: titleMaxLines,
                            style: TextStyle(
                              fontSize: titleSize,
                              fontWeight: FontWeight.w600,
                              height: 1.22,
                              color: LiquidTokens.ink(itemCtx),
                            ),
                          ),
                        ),
                        if (hasAnySubMeta) ...[
                          const SizedBox(height: 2),
                          Padding(
                            padding: EdgeInsets.symmetric(horizontal: isUltraCompact ? 1 : 2),
                            child: FixedLineTextSlot(
                              text: subMeta,
                              lines: 1,
                              style: TextStyle(
                                fontSize: metaSize,
                                height: 1.22,
                                color: LiquidTokens.muted(itemCtx),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  );
                },
                childCount: visibleItems.length,
              ),
            );
          },
        ),
      );
    }

    final actions = desktop
        ? <Widget>[
            DesktopIconButton(
              key: const ValueKey('plugin_top_local_shelf_btn'),
              icon: isLocalShelfMode
                  ? CupertinoIcons.collections_solid
                  : CupertinoIcons.collections,
              tooltip: '本地书架',
              active: isLocalShelfMode,
              size: 32,
              iconSize: 17,
              onTap: () {
                if (isLocalShelfMode) {
                  _exitLocalShelfMode(m);
                } else {
                  _enterLocalShelfMode();
                }
              },
            ),
            if (m.capabilities.favorites)
              DesktopIconButton(
                key: const ValueKey('plugin_top_origin_favorites_btn'),
                icon: isOriginFavMode
                    ? CupertinoIcons.bookmark_fill
                    : CupertinoIcons.bookmark,
                tooltip: '原站收藏',
                active: isOriginFavMode,
                size: 32,
                iconSize: 17,
                onTap: () {
                  if (isOriginFavMode && m.feeds.isNotEmpty) {
                    _preLocalShelfSnapshot = null;
                    setState(() {
                      _mode = _BrowseMode.feed;
                      _lastNonSearchMode = _BrowseMode.feed;
                    });
                    _ensureDynamicOptions(m);
                    _resetAndLoad();
                  } else if (isLocalShelfMode &&
                      _preLocalShelfSnapshot?.mode == _BrowseMode.originFavorites) {
                    _restoreFromLocalShelf(m);
                  } else {
                    _enterFavoritesMode(m);
                  }
                },
              ),
            DesktopIconButton(
              key: const ValueKey('plugin_top_layout_btn'),
              icon: viewConfig.supportedLayouts.length <= 2
                  ? (isList
                      ? CupertinoIcons.square_grid_2x2
                      : CupertinoIcons.list_bullet)
                  : pluginBrowseLayoutIcon(activeLayout),
              tooltip: '切换浏览布局',
              size: 32,
              iconSize: 17,
              onTap: () => unawaited(openLayoutAction()),
            ),
            DesktopIconButton(
              icon: CupertinoIcons.refresh,
              tooltip: '刷新当前列表',
              size: 32,
              iconSize: 16.5,
              onTap: () {
                if (isLocalShelfMode) {
                  unawaited(() async {
                    await ref.read(pluginLibraryProvider.notifier).ensureLoaded();
                    if (!mounted) return;
                    ref.read(pluginLibraryProvider.notifier).refreshFromStore();
                  }());
                  return;
                }
                if (isOriginFavMode) {
                  unawaited(_ensureFavoriteFolders(m, force: true));
                }
                unawaited(_loadPage(_page));
              },
            ),
            DesktopIconButton(
              icon: CupertinoIcons.person_crop_circle,
              tooltip: '站点账号与 Cookie',
              size: 32,
              iconSize: 18,
              onTap: () => unawaited(_openAccountAndRefresh(plugin)),
            ),
            if (m.settings.isNotEmpty)
              DesktopIconButton(
                icon: CupertinoIcons.slider_horizontal_3,
                tooltip: '插件设置',
                size: 32,
                iconSize: 17,
                onTap: () => showPluginSettingsSheet(context, ref, plugin),
              ),
          ]
        : <Widget>[
            Semantics(
              button: true,
              label: '本地书架',
              child: CupertinoButton(
                key: const ValueKey('plugin_top_local_shelf_btn'),
                padding: const EdgeInsets.symmetric(horizontal: 6),
                minimumSize: Size.zero,
                onPressed: () {
                  if (isLocalShelfMode) {
                    _exitLocalShelfMode(m);
                  } else {
                    _enterLocalShelfMode();
                  }
                },
                child: Icon(
                  isLocalShelfMode
                      ? CupertinoIcons.collections_solid
                      : CupertinoIcons.collections,
                  size: 18,
                  color: isLocalShelfMode ? LiquidTokens.accentStrong(context) : null,
                ),
              ),
            ),
            if (m.capabilities.favorites)
              Semantics(
                button: true,
                label: '原站收藏',
                child: CupertinoButton(
                  key: const ValueKey('plugin_top_origin_favorites_btn'),
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  minimumSize: Size.zero,
                  onPressed: () {
                    if (isOriginFavMode && m.feeds.isNotEmpty) {
                      _preLocalShelfSnapshot = null;
                      setState(() {
                        _mode = _BrowseMode.feed;
                        _lastNonSearchMode = _BrowseMode.feed;
                      });
                      _ensureDynamicOptions(m);
                      _resetAndLoad();
                    } else if (isLocalShelfMode &&
                        _preLocalShelfSnapshot?.mode == _BrowseMode.originFavorites) {
                      _restoreFromLocalShelf(m);
                    } else {
                      _enterFavoritesMode(m);
                    }
                  },
                  child: Icon(
                    isOriginFavMode
                        ? CupertinoIcons.bookmark_fill
                        : CupertinoIcons.bookmark,
                    size: 18,
                    color: isOriginFavMode ? LiquidTokens.accentStrong(context) : null,
                  ),
                ),
              ),
            CupertinoButton(
              key: const ValueKey('plugin_top_layout_btn'),
              padding: const EdgeInsets.symmetric(horizontal: 7),
              minimumSize: Size.zero,
              onPressed: () => unawaited(openLayoutAction()),
              child: Icon(
                viewConfig.supportedLayouts.length <= 2
                    ? (isList
                        ? CupertinoIcons.square_grid_2x2
                        : CupertinoIcons.list_bullet)
                    : pluginBrowseLayoutIcon(activeLayout),
                size: 19,
              ),
            ),
            CupertinoButton(
              padding: const EdgeInsets.symmetric(horizontal: 7),
              minimumSize: Size.zero,
              onPressed: () {
                if (isLocalShelfMode) {
                  unawaited(() async {
                    await ref.read(pluginLibraryProvider.notifier).ensureLoaded();
                    if (!mounted) return;
                    ref.read(pluginLibraryProvider.notifier).refreshFromStore();
                  }());
                  return;
                }
                if (isOriginFavMode) {
                  unawaited(_ensureFavoriteFolders(m, force: true));
                }
                unawaited(_loadPage(_page));
              },
              child: const Icon(CupertinoIcons.refresh, size: 18),
            ),
            CupertinoButton(
              padding: const EdgeInsets.symmetric(horizontal: 7),
              minimumSize: Size.zero,
              onPressed: () => unawaited(_openAccountAndRefresh(plugin)),
              child: const Icon(CupertinoIcons.person_crop_circle, size: 20),
            ),
            if (m.settings.isNotEmpty)
              CupertinoButton(
                padding: const EdgeInsets.symmetric(horizontal: 7),
                minimumSize: Size.zero,
                onPressed: () => showPluginSettingsSheet(context, ref, plugin),
                child: const Icon(CupertinoIcons.slider_horizontal_3, size: 19),
              ),
          ];

    final showPagination = !isLocalShelfMode &&
        !isInfinite &&
        !_loading &&
        _error == null &&
        visibleItems.isNotEmpty &&
        (_page > 1 || (_totalPages != null && _totalPages! > 1) || _hasNext);

    final showInfiniteFooter = !isLocalShelfMode &&
        isInfinite &&
        !_loading &&
        _error == null &&
        visibleItems.isNotEmpty;

    Widget buildInfiniteFooter() {
      if (_loadingMore) {
        return const Padding(
          padding: EdgeInsets.symmetric(vertical: 18),
          child: Center(child: CupertinoActivityIndicator(radius: 10)),
        );
      }
      if (_loadMoreError != null) {
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 14),
          child: Center(
            child: CupertinoButton(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
              minimumSize: Size.zero,
              color: LiquidTokens.accentSoft(context),
              borderRadius: BorderRadius.circular(999),
              onPressed: () => unawaited(_loadMore()),
              child: Text(
                '加载更多失败 · 点击重试',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: LiquidTokens.accentStrong(context),
                ),
              ),
            ),
          ),
        );
      }
      if (_hasNext) {
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Center(
            child: CupertinoButton(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              minimumSize: Size.zero,
              onPressed: () => unawaited(_loadMore()),
              child: Text(
                '加载更多',
                style: TextStyle(
                  fontSize: 12.5,
                  color: LiquidTokens.muted(context),
                ),
              ),
            ),
          ),
        );
      }
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 32),
        child: Row(
          children: [
            Expanded(
              child: Container(height: 0.6, color: LiquidTokens.separator(context)),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Text(
                '已加载全部内容',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: LiquidTokens.muted(context).withValues(alpha: 0.72),
                ),
              ),
            ),
            Expanded(
              child: Container(height: 0.6, color: LiquidTokens.separator(context)),
            ),
          ],
        ),
      );
    }

    return CupertinoPageScaffold(
      backgroundColor: LiquidTokens.canvas(context),
      child: Stack(
        children: [
          CustomScrollView(
            controller: _scrollCtrl,
            slivers: [
              if (desktop)
                DesktopPageHeader(
                  title: m.name,
                  subtitle: pluginManifestTypeSummary(m),
                  showBack: true,
                  onBack: () => Navigator.of(context).maybePop(),
                  actions: actions,
                )
              else
                CupertinoSliverNavigationBar(
                  largeTitle: Text(m.name),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: actions),
                  backgroundColor: LiquidTokens.tintedGlassFill(context),
                  border: Border(
                    bottom: BorderSide(color: LiquidTokens.separator(context), width: 0.5),
                  ),
                ),
              if (isInfinite && !desktop)
                CupertinoSliverRefreshControl(
                  onRefresh: () => _loadPage(1),
                ),
              if (desktop)
                DesktopSliverContentFrame(sliver: SliverToBoxAdapter(child: controls))
              else
                SliverToBoxAdapter(child: controls),
              if (desktop)
                DesktopSliverContentFrame(sliver: contentSliver)
              else
                contentSliver,
              if (showPagination)
                if (desktop)
                  DesktopSliverContentFrame(
                    sliver: SliverToBoxAdapter(
                      child: LiquidPaginationBar(
                        page: _page,
                        pageCount: _totalPages,
                        hasNext: _hasNext,
                        onPageChange: _changePage,
                      ),
                    ),
                  )
                else
                  SliverToBoxAdapter(
                    child: LiquidPaginationBar(
                      page: _page,
                      pageCount: _totalPages,
                      hasNext: _hasNext,
                      onPageChange: _changePage,
                    ),
                  ),
              if (showInfiniteFooter)
                if (desktop)
                  DesktopSliverContentFrame(
                    sliver: SliverToBoxAdapter(child: buildInfiniteFooter()),
                  )
                else
                  SliverToBoxAdapter(child: buildInfiniteFooter()),
              SliverToBoxAdapter(child: SizedBox(height: desktop ? 40 : 112)),
            ],
          ),
          if (_showScrollToTop)
            Positioned(
              right: desktop ? 24 : 18,
              bottom: desktop ? 24 : 96,
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  key: const ValueKey('plugin_browse_scroll_top_btn'),
                  onTap: () => unawaited(
                    _scrollCtrl.animateTo(
                      0,
                      duration: const Duration(milliseconds: 360),
                      curve: Curves.easeOutCubic,
                    ),
                  ),
                  child: LiquidGlassSurface(
                    variant: LiquidGlassVariant.tinted,
                    borderRadius: 999,
                    padding: const EdgeInsets.all(11),
                    child: Icon(
                      CupertinoIcons.arrow_up,
                      size: 18,
                      color: LiquidTokens.accentStrong(context),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
