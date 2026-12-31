import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/desktop/desktop_lan_server.dart';
import '../../plugins/storage/plugin_lan_sync.dart';
import '../../core/network/app_proxy.dart';
import '../../core/network/app_updater.dart';
import '../../core/network/jm_image_decoder.dart';
import '../../core/platform/platform_capabilities.dart';
import '../../core/storage/media_disk_cache.dart';
import '../../core/storage/offline_storage_helper.dart';
import '../../core/storage/secure_credential_store.dart';
import '../../core/utils/opencc_converter.dart';
import '../models/comic_models.dart';
import '../sources/comic_data_source.dart';
import '../sources/direct_jm_source.dart';
import '../sources/lan_server_source.dart';
import 'offline_archive_helper.dart';
import 'offline_plugin_delegate.dart';

class HybridSettings {
  final String serverUrl;
  final String panelToken;
  final ConnectionPreference preference;
  final AppThemeMode themeMode;
  final CoverPrivacyMode coverPrivacyMode;
  final int preloadCount;
  final MobileReaderMode readerMode;
  final ReaderBackdropMode readerBackdrop;
  final ReaderBackdropMode novelReaderBackdrop;
  final int readerPageGap;
  final bool readerDragLock;
  final int readerSideInsetPortrait;
  final int readerSideInsetLandscape;
  final int autoScrollSpeed;
  final bool doublePageRtl;
  final bool doublePageCoverOffset;
  final List<String> blockedTags;
  final List<String> commentBlockedKeywords;
  final bool enrichBlockedTags;
  final List<String> localFavoriteTags;
  final bool appLockEnabled;
  final int appLockTimeoutSeconds;
  final bool proxyEnabled;
  final String proxyUrl;
  final String proxyUsername;
  final String proxyPassword;
  final bool autoCheckUpdates;
  final AppLanguage language;
  final RemoteConversionMode remoteConversionMode;
  final int gridColumns;
  final bool desktopLanHostEnabled;
  final int desktopLanHostPort;
  final String desktopLanHostPin;
  final String offlineDownloadDir;
  final String customHiddenCoverPath;

  static const String defaultDesktopServerUrl = 'http://127.0.0.1:8800';
  static const String defaultMobileServerUrl = 'http://192.168.1.10:8800';
  static const int defaultDesktopLanHostPort = 8800;

  static const List<String> defaultLocalFavoriteTags = [
    '同人',
    '单行本',
    '全彩',
    '无修正',
    '中文',
    '短篇',
    '韩漫',
  ];

  /// Normalizes persisted/user grid column counts: `0` means Auto, `2..6` fixed.
  static int sanitizeGridColumns(int value) =>
      (value >= 2 && value <= 6) ? value : 0;

  const HybridSettings({
    this.serverUrl = 'http://192.168.1.10:8800',
    this.panelToken = '',
    this.preference = ConnectionPreference.auto,
    this.themeMode = AppThemeMode.system,
    this.coverPrivacyMode = CoverPrivacyMode.show,
    this.preloadCount = 6,
    this.readerMode = MobileReaderMode.vertical,
    this.readerBackdrop = ReaderBackdropMode.obsidian,
    this.novelReaderBackdrop = ReaderBackdropMode.paper,
    this.readerPageGap = 0,
    this.readerDragLock = false,
    this.readerSideInsetPortrait = 0,
    this.readerSideInsetLandscape = 0,
    this.autoScrollSpeed = 40,
    this.doublePageRtl = false,
    this.doublePageCoverOffset = true,
    this.blockedTags = const [],
    this.commentBlockedKeywords = const [],
    this.enrichBlockedTags = true,
    this.localFavoriteTags = defaultLocalFavoriteTags,
    this.appLockEnabled = false,
    this.appLockTimeoutSeconds = 60,
    this.proxyEnabled = false,
    this.proxyUrl = '',
    this.proxyUsername = '',
    this.proxyPassword = '',
    this.autoCheckUpdates = true,
    this.language = AppLanguage.zhHans,
    this.remoteConversionMode = RemoteConversionMode.auto,
    this.gridColumns = 0,
    this.desktopLanHostEnabled = false,
    this.desktopLanHostPort = defaultDesktopLanHostPort,
    this.desktopLanHostPin = '',
    this.offlineDownloadDir = '',
    this.customHiddenCoverPath = '',
  });

  bool get darkMode => themeMode == AppThemeMode.dark;
  bool get showCovers => coverPrivacyMode == CoverPrivacyMode.show;
  bool get convertRemoteToSimplified => switch (remoteConversionMode) {
        RemoteConversionMode.auto => language == AppLanguage.zhHans,
        RemoteConversionMode.always => true,
        RemoteConversionMode.off => false,
      };

  HybridSettings copyWith({
    String? serverUrl,
    String? panelToken,
    ConnectionPreference? preference,
    AppThemeMode? themeMode,
    CoverPrivacyMode? coverPrivacyMode,
    bool? darkMode,
    bool? showCovers,
    int? preloadCount,
    MobileReaderMode? readerMode,
    ReaderBackdropMode? readerBackdrop,
    ReaderBackdropMode? novelReaderBackdrop,
    int? readerPageGap,
    bool? readerDragLock,
    int? readerSideInsetPortrait,
    int? readerSideInsetLandscape,
    int? autoScrollSpeed,
    bool? doublePageRtl,
    bool? doublePageCoverOffset,
    List<String>? blockedTags,
    List<String>? commentBlockedKeywords,
    bool? enrichBlockedTags,
    List<String>? localFavoriteTags,
    bool? appLockEnabled,
    int? appLockTimeoutSeconds,
    bool? proxyEnabled,
    String? proxyUrl,
    String? proxyUsername,
    String? proxyPassword,
    bool? autoCheckUpdates,
    AppLanguage? language,
    RemoteConversionMode? remoteConversionMode,
    int? gridColumns,
    bool? desktopLanHostEnabled,
    int? desktopLanHostPort,
    String? desktopLanHostPin,
    String? offlineDownloadDir,
    String? customHiddenCoverPath,
  }) =>
      HybridSettings(
        serverUrl: serverUrl ?? this.serverUrl,
        panelToken: panelToken ?? this.panelToken,
        preference: preference ?? this.preference,
        themeMode: themeMode ?? (darkMode != null ? (darkMode ? AppThemeMode.dark : AppThemeMode.light) : this.themeMode),
        coverPrivacyMode: coverPrivacyMode ??
            (showCovers != null ? (showCovers ? CoverPrivacyMode.show : CoverPrivacyMode.hide) : this.coverPrivacyMode),
        preloadCount: (preloadCount ?? this.preloadCount).clamp(1, 20),
        readerMode: readerMode ?? this.readerMode,
        readerBackdrop: readerBackdrop ?? this.readerBackdrop,
        novelReaderBackdrop: novelReaderBackdrop ?? this.novelReaderBackdrop,
        readerPageGap: (readerPageGap ?? this.readerPageGap).clamp(0, 32),
        readerDragLock: readerDragLock ?? this.readerDragLock,
        readerSideInsetPortrait:
            (readerSideInsetPortrait ?? this.readerSideInsetPortrait).clamp(0, 25),
        readerSideInsetLandscape:
            (readerSideInsetLandscape ?? this.readerSideInsetLandscape).clamp(0, 30),
        autoScrollSpeed: (autoScrollSpeed ?? this.autoScrollSpeed).clamp(10, 180),
        doublePageRtl: doublePageRtl ?? this.doublePageRtl,
        doublePageCoverOffset: doublePageCoverOffset ?? this.doublePageCoverOffset,
        blockedTags: blockedTags ?? this.blockedTags,
        commentBlockedKeywords:
            commentBlockedKeywords ?? this.commentBlockedKeywords,
        enrichBlockedTags: enrichBlockedTags ?? this.enrichBlockedTags,
        localFavoriteTags: localFavoriteTags ?? this.localFavoriteTags,
        appLockEnabled: appLockEnabled ?? this.appLockEnabled,
        appLockTimeoutSeconds:
            (appLockTimeoutSeconds ?? this.appLockTimeoutSeconds).clamp(0, 3600),
        proxyEnabled: proxyEnabled ?? this.proxyEnabled,
        proxyUrl: proxyUrl ?? this.proxyUrl,
        proxyUsername: proxyUsername ?? this.proxyUsername,
        proxyPassword: proxyPassword ?? this.proxyPassword,
        autoCheckUpdates: autoCheckUpdates ?? this.autoCheckUpdates,
        language: language ?? this.language,
        remoteConversionMode: remoteConversionMode ?? this.remoteConversionMode,
        gridColumns: sanitizeGridColumns(gridColumns ?? this.gridColumns),
        desktopLanHostEnabled: desktopLanHostEnabled ?? this.desktopLanHostEnabled,
        desktopLanHostPort: (desktopLanHostPort ?? this.desktopLanHostPort).clamp(1024, 65535),
        desktopLanHostPin: desktopLanHostPin ?? this.desktopLanHostPin,
        offlineDownloadDir: offlineDownloadDir ?? this.offlineDownloadDir,
        customHiddenCoverPath: customHiddenCoverPath ?? this.customHiddenCoverPath,
      );
}

class LanProbeResult {
  final bool lanReachable;
  final bool pinAuthFailed;
  final bool isSyncOnlyHost;
  final int latencyMs;
  final String matchedUrl;
  final String message;

  const LanProbeResult({
    required this.lanReachable,
    this.pinAuthFailed = false,
    this.isSyncOnlyHost = false,
    this.latencyMs = 0,
    this.matchedUrl = '',
    required this.message,
  });
}

class HybridState {
  final HybridSettings settings;
  final ActiveMode activeMode;
  final bool probing;
  final int? lanLatencyMs;
  final String? connectedServerUrl;
  final bool lanSyncOnly;
  final bool pinAuthRequired;
  final DesktopLanHostStatus desktopLanHost;
  final bool checkingUpdate;
  final AppReleaseInfo? latestRelease;
  final List<HistoryRecord> history;
  final List<BookmarkRecord> bookmarks;
  final List<TrackedComicRecord> tracked;
  final UserAccountStatus account;
  final List<FavoriteTagItem> cloudFavoriteTags;
  final bool cloudFavoriteTagsLoading;
  final List<OfflineDownloadTask> offlineTasks;
  final List<OfflineFolderModel> offlineFolders;
  final List<OfflineAlbumGroup> offlineAlbums;
  final bool offlineReady;
  final String favContentType; // 'comic' | 'novel'
  final int resolvedTagsVersion;

  const HybridState({
    required this.settings,
    required this.activeMode,
    this.probing = false,
    this.lanLatencyMs,
    this.connectedServerUrl,
    this.lanSyncOnly = false,
    this.pinAuthRequired = false,
    this.desktopLanHost = const DesktopLanHostStatus(),
    this.checkingUpdate = false,
    this.latestRelease,
    this.history = const [],
    this.bookmarks = const [],
    this.tracked = const [],
    this.account = UserAccountStatus.empty,
    this.cloudFavoriteTags = const [],
    this.cloudFavoriteTagsLoading = false,
    this.offlineTasks = const [],
    this.offlineFolders = const [],
    this.offlineAlbums = const [],
    this.offlineReady = false,
    this.favContentType = 'comic',
    this.resolvedTagsVersion = 0,
  });

  bool get isFullLanConnected =>
      activeMode == ActiveMode.lanServer && connectedServerUrl != null && !lanSyncOnly;
  bool get hasLanSync => connectedServerUrl != null;
  bool get hasLanLibrary => connectedServerUrl != null;
  bool get isDesktopSyncConnected => connectedServerUrl != null && lanSyncOnly;

  HybridState copyWith({
    HybridSettings? settings,
    ActiveMode? activeMode,
    bool? probing,
    int? lanLatencyMs,
    String? connectedServerUrl,
    bool? lanSyncOnly,
    bool clearLanTelemetry = false,
    bool? pinAuthRequired,
    DesktopLanHostStatus? desktopLanHost,
    bool? checkingUpdate,
    AppReleaseInfo? latestRelease,
    bool clearLatestRelease = false,
    List<HistoryRecord>? history,
    List<BookmarkRecord>? bookmarks,
    List<TrackedComicRecord>? tracked,
    UserAccountStatus? account,
    List<FavoriteTagItem>? cloudFavoriteTags,
    bool? cloudFavoriteTagsLoading,
    List<OfflineDownloadTask>? offlineTasks,
    List<OfflineFolderModel>? offlineFolders,
    List<OfflineAlbumGroup>? offlineAlbums,
    bool? offlineReady,
    String? favContentType,
    int? resolvedTagsVersion,
  }) =>
      HybridState(
        settings: settings ?? this.settings,
        activeMode: activeMode ?? this.activeMode,
        probing: probing ?? this.probing,
        lanLatencyMs: clearLanTelemetry ? null : (lanLatencyMs ?? this.lanLatencyMs),
        connectedServerUrl: clearLanTelemetry ? null : (connectedServerUrl ?? this.connectedServerUrl),
        lanSyncOnly: clearLanTelemetry ? false : (lanSyncOnly ?? this.lanSyncOnly),
        pinAuthRequired: pinAuthRequired ?? this.pinAuthRequired,
        desktopLanHost: desktopLanHost ?? this.desktopLanHost,
        checkingUpdate: checkingUpdate ?? this.checkingUpdate,
        latestRelease: clearLatestRelease ? null : (latestRelease ?? this.latestRelease),
        history: history ?? this.history,
        bookmarks: bookmarks ?? this.bookmarks,
        tracked: tracked ?? this.tracked,
        account: account ?? this.account,
        cloudFavoriteTags: cloudFavoriteTags ?? this.cloudFavoriteTags,
        cloudFavoriteTagsLoading: cloudFavoriteTagsLoading ?? this.cloudFavoriteTagsLoading,
        offlineTasks: offlineTasks ?? this.offlineTasks,
        offlineFolders: offlineFolders ?? this.offlineFolders,
        offlineAlbums: offlineAlbums ?? this.offlineAlbums,
        offlineReady: offlineReady ?? this.offlineReady,
        favContentType: favContentType ?? this.favContentType,
        resolvedTagsVersion: resolvedTagsVersion ?? this.resolvedTagsVersion,
      );
}

class HybridController extends StateNotifier<HybridState>
    implements DesktopLanSyncDelegate {
  static bool initialAppLockEnabled = false;
  static int initialAppLockTimeoutSeconds = 60;

  /// Seeds frame-0 app lock settings from SharedPreferences before `runApp`
  /// so `AppLockGate` never races with async `_init()`.
  static void bootstrapAppLock({
    required bool enabled,
    required int timeoutSeconds,
  }) {
    initialAppLockEnabled = enabled;
    initialAppLockTimeoutSeconds = timeoutSeconds.clamp(0, 3600);
  }

  HybridController()
      : super(
          HybridState(
            settings: HybridSettings(
              appLockEnabled: initialAppLockEnabled,
              appLockTimeoutSeconds: initialAppLockTimeoutSeconds,
            ),
            activeMode: ActiveMode.directJm,
          ),
        ) {
    _init();
  }

  /// Exposes current snapshot safely for callers that cannot read `ref` (e.g. `dispose()`).
  HybridState get currentState => state;

  static const _kServerUrl = 'hybrid_server_url';
  static const _kPanelToken = 'hybrid_panel_token';
  static const _kPref = 'hybrid_pref';
  static const _kDark = 'hybrid_dark';
  static const _kThemeMode = 'hybrid_theme_mode';
  static const _kShowCovers = 'hybrid_show_covers';
  static const _kCoverPrivacy = 'hybrid_cover_privacy';
  static const _kPreloadCount = 'hybrid_preload_count';
  static const _kReaderMode = 'hybrid_reader_mode';
  static const _kReaderBackdrop = 'hybrid_reader_backdrop';
  static const _kNovelReaderBackdrop = 'hybrid_novel_reader_backdrop';
  static const _kReaderPageGap = 'hybrid_reader_page_gap';
  static const _kReaderDragLock = 'hybrid_reader_drag_lock';
  static const _kReaderSideInsetPortrait = 'hybrid_reader_side_inset_portrait';
  static const _kReaderSideInsetLandscape = 'hybrid_reader_side_inset_landscape';
  static const _kAutoScrollSpeed = 'hybrid_auto_scroll_speed';
  static const _kDoubleRtl = 'hybrid_double_rtl';
  static const _kDoubleOffset = 'hybrid_double_offset';
  static const _kBlockedTags = 'hybrid_blocked_tags';
  static const _kCommentBlockedKeywords = 'hybrid_comment_blocked_keywords';
  static const _kEnrichBlockedTags = 'hybrid_enrich_blocked_tags';
  static const _kAppLockEnabled = 'hybrid_app_lock_enabled';
  static const _kAppLockTimeoutSeconds = 'hybrid_app_lock_timeout_seconds';
  static const _kLocalFavoriteTags = 'hybrid_local_favorite_tags';
  static const _kLocalFavoriteTagsUpdatedAt = 'hybrid_local_favorite_tags_updated_at';
  static const _kProxyEnabled = 'hybrid_proxy_enabled';
  static const _kProxyUrl = 'hybrid_proxy_url';
  static const _kProxyUsername = 'hybrid_proxy_username';
  static const _kProxyPassword = 'hybrid_proxy_password';
  static const _kAutoCheckUpdates = 'hybrid_auto_check_updates';
  static const _kLanguage = 'hybrid_app_language';
  static const _kRemoteConversionMode = 'hybrid_remote_conversion_mode';
  static const _kGridColumns = 'hybrid_grid_columns';
  static const _kIgnoredUpdateVersion = 'hybrid_ignored_update_version';
  static const _kHistory = 'hybrid_history';
  static const _kHistoryTombstones = 'hybrid_history_tombstones';
  static const _kBookmarks = 'hybrid_bookmarks';
  static const _kBookmarkTombstones = 'hybrid_bookmark_tombstones';
  static const _kTracked = 'hybrid_tracked';
  static const _kTrackedTombstones = 'hybrid_tracked_tombstones';
  static const _kBlockedTagsUpdatedAt = 'hybrid_blocked_tags_updated_at';
  static const _kLocalShelves = 'hybrid_local_shelves';
  static const _kLocalShelfItems = 'hybrid_local_shelf_items';
  static const _kDeletedShelves = 'hybrid_deleted_shelves';
  static const _kDeletedShelfItems = 'hybrid_deleted_shelf_items';
  static const _kFavContentType = 'hybrid_fav_content_type';
  static const _kDesktopLanHostEnabled = 'hybrid_desktop_lan_host_enabled';
  static const _kDesktopLanHostPort = 'hybrid_desktop_lan_host_port';
  static const _kDesktopLanHostPin = 'hybrid_desktop_lan_host_pin';
  static const _kDesktopLanHostSalt = 'hybrid_desktop_lan_host_salt';
  static const _kOfflineDownloadDir = 'hybrid_offline_download_dir';
  static const _kCustomHiddenCoverPath = 'hybrid_custom_hidden_cover_path';

  final Map<String, List<String>> _resolvedTagsCache = <String, List<String>>{};
  final Set<String> _attemptedEmptyTagIds = <String>{};
  final Set<String> _inflightTagIds = <String>{};

  final SecureCredentialStore _credentialStore = const FlutterSecureCredentialStore();
  late final DirectJmSource _directSource = DirectJmSource(credentialStore: _credentialStore);
  late final DesktopLanServer _desktopLanServer = DesktopLanServer(
    delegate: this,
    pluginSyncDelegate: PluginLanSyncHub.instance,
    onClientActivity: _onDesktopLanClientActivity,
  );
  LanServerSource? _lanSource;
  String _desktopLanHostSalt = '';
  String _cachedCustomOfflineDownloadDir = '';

  @override
  void dispose() {
    for (final token in _offlineCancelTokens.values) {
      if (!token.isCancelled) token.cancel('disposed');
    }
    _offlineCancelTokens.clear();
    unawaited(_desktopLanServer.stop());
    super.dispose();
  }

  void _onDesktopLanClientActivity(String clientIp, int timestampMs) {
    if (!mounted) return;
    state = state.copyWith(
      desktopLanHost: state.desktopLanHost.copyWith(
        lastSyncAtMs: timestampMs,
        lastClientIp: clientIp,
      ),
    );
  }
  String? _defaultOfflineRootPath;
  bool _startupUpdateChecked = false;
  bool _offlineWorkerRunning = false;
  final Map<String, CancelToken> _offlineCancelTokens = {};
  final Map<String, Future<void>> _activeOfflineTaskFutures = {};
  final Map<String, String> _offlineCancelIntent = {}; // 'pause' | 'cancel'
  OfflinePluginDownloadDelegate? _pluginDownloadDelegate;
  final Map<String, List<String>> _pluginCoverFallbacks = {};
  final Set<String> _pluginCoverBackfillAttempted = {};
  final Map<String, Future<void>> _inFlightPluginCoverCaches = {};
  int _coverTmpSeq = 0;
  int _offlineMutationEpoch = 0;

  void attachPluginDownloadDelegate(OfflinePluginDownloadDelegate delegate) {
    _pluginDownloadDelegate = delegate;
    if (state.offlineReady && state.offlineAlbums.isNotEmpty) {
      _scheduleMissingPluginCoverBackfills(state.offlineAlbums);
    }
  }
  Future<void> _syncLanTail = Future<void>.value();
  Future<void> _settingsTail = Future<void>.value();
  Future<void> _offlineIoTail = Future<void>.value();
  int _atomicWriteSeq = 0;

  Future<T> _runSerial<T>(
    Future<void> Function() getTail,
    void Function(Future<void>) setTail,
    Future<T> Function() action,
  ) {
    final prev = getTail();
    final completer = Completer<T>();
    final next = prev.catchError((_) {}).then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    setTail(next);
    return completer.future;
  }

  Future<T> _runOfflineIo<T>(Future<T> Function() action) =>
      _runSerial(() => _offlineIoTail, (f) => _offlineIoTail = f, action);

  Future<void> _atomicWriteText(File file, String content) async {
    await file.parent.create(recursive: true);
    final seq = ++_atomicWriteSeq;
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final tmp = File('${file.path}.tmp.$stamp.$seq');
    await tmp.writeAsString(content, flush: true);
    try {
      await tmp.rename(file.path);
    } on FileSystemException {
      // Windows 上目标已存在时采用 .bak 备份式替换，避免先 delete 原文件导致二次失败丢失索引
      final bak = File('${file.path}.bak.$stamp.$seq');
      var movedOld = false;
      try {
        if (await file.exists()) {
          await file.rename(bak.path);
          movedOld = true;
        }
        await tmp.rename(file.path);
        if (movedOld && await bak.exists()) {
          try {
            await bak.delete();
          } catch (_) {}
        }
      } catch (_) {
        if (movedOld && await bak.exists() && !await file.exists()) {
          try {
            await bak.rename(file.path);
          } catch (_) {}
        }
        try {
          if (await tmp.exists()) await tmp.delete();
        } catch (_) {}
        rethrow;
      }
    }
  }

  List<T> _safeDecodeModelList<T>(
    String? raw,
    T Function(Map<String, dynamic>) fromJson,
  ) {
    if (raw == null || raw.isEmpty) return <T>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return <T>[];
      final out = <T>[];
      for (final e in decoded) {
        if (e is Map) {
          try {
            out.add(fromJson(Map<String, dynamic>.from(e)));
          } catch (_) {}
        }
      }
      return out;
    } catch (_) {
      return <T>[];
    }
  }

  Future<void> _cleanupStaleExportTempFiles() async {
    try {
      final tempDir = await getTemporaryDirectory();
      if (!await tempDir.exists()) return;
      final cutoff = DateTime.now().subtract(const Duration(hours: 1));
      await for (final entity in tempDir.list()) {
        if (entity is! File) continue;
        final name = entity.path.split(Platform.pathSeparator).last.split('/').last;
        if ((name.startsWith('jmlis_export_') && (name.endsWith('.cbz') || name.endsWith('.zip'))) ||
            (name.startsWith('.tmp_') && name.endsWith('.jmlis-meta.json'))) {
          try {
            final stat = await entity.stat();
            if (stat.modified.isBefore(cutoff)) {
              await entity.delete();
            }
          } catch (_) {}
        }
      }
    } catch (_) {}
  }
  DateTime _lastTaskPersistAt = DateTime.fromMillisecondsSinceEpoch(0);

  Future<void> _init() async {
    final prefs = await SharedPreferences.getInstance();
    final prefIdx = prefs.getInt(_kPref) ?? 0;
    final readerModeIdx = prefs.getInt(_kReaderMode) ?? 0;
    final themeIdx = prefs.getInt(_kThemeMode);
    final resolvedTheme = themeIdx != null
        ? AppThemeMode.values[themeIdx.clamp(0, AppThemeMode.values.length - 1)]
        : (prefs.containsKey(_kDark)
            ? ((prefs.getBool(_kDark) ?? false) ? AppThemeMode.dark : AppThemeMode.light)
            : AppThemeMode.system);
    final privacyIdx = prefs.getInt(_kCoverPrivacy);
    final resolvedPrivacy = privacyIdx != null
        ? CoverPrivacyMode.values[privacyIdx.clamp(0, CoverPrivacyMode.values.length - 1)]
        : ((prefs.getBool(_kShowCovers) ?? true) ? CoverPrivacyMode.show : CoverPrivacyMode.hide);

    final rawServerUrl = prefs.getString(_kServerUrl) ??
        (isDesktopPlatform
            ? HybridSettings.defaultDesktopServerUrl
            : HybridSettings.defaultMobileServerUrl);
    final rawProxyUrl = prefs.getString(_kProxyUrl) ?? '';
    final rawProxyUser = prefs.getString(_kProxyUsername) ?? '';
    final rawProxyPass = prefs.getString(_kProxyPassword) ?? '';
    final proxyReady = parseProxyConfig(
          rawProxyUrl,
          username: rawProxyUser,
          password: rawProxyPass,
        ) !=
        null;
    final resolvedProxyEnabled = (prefs.getBool(_kProxyEnabled) ?? false) && proxyReady;

    AppProxyManager.instance.applySettings(
      enabled: resolvedProxyEnabled,
      proxyUrl: rawProxyUrl,
      username: rawProxyUser,
      password: rawProxyPass,
      lanServerUrl: rawServerUrl,
    );

    final langIdx = prefs.getInt(_kLanguage) ?? 0;
    final convIdx = prefs.getInt(_kRemoteConversionMode) ?? 0;
    _desktopLanHostSalt = prefs.getString(_kDesktopLanHostSalt) ?? '';
    final hostEnabled = prefs.getBool(_kDesktopLanHostEnabled) ?? false;
    final hostPort = (prefs.getInt(_kDesktopLanHostPort) ?? HybridSettings.defaultDesktopLanHostPort).clamp(1024, 65535);
    final hostPin = prefs.getString(_kDesktopLanHostPin) ?? '';
    final offlineDir = normalizeOfflineStoragePath(prefs.getString(_kOfflineDownloadDir) ?? '');
    _cachedCustomOfflineDownloadDir = offlineDir;
    final customHiddenCover = (prefs.getString(_kCustomHiddenCoverPath) ?? '').trim();
    final loaded = HybridSettings(
      serverUrl: rawServerUrl,
      panelToken: prefs.getString(_kPanelToken) ?? '',
      preference: ConnectionPreference.values[prefIdx.clamp(0, 2)],
      themeMode: resolvedTheme,
      coverPrivacyMode: resolvedPrivacy,
      preloadCount: (prefs.getInt(_kPreloadCount) ?? 6).clamp(1, 20),
      readerMode: MobileReaderMode.values[readerModeIdx.clamp(0, MobileReaderMode.values.length - 1)],
      readerBackdrop: ReaderBackdropMode.values[(prefs.getInt(_kReaderBackdrop) ?? 0).clamp(0, ReaderBackdropMode.values.length - 1)],
      novelReaderBackdrop: ReaderBackdropMode.values[(prefs.getInt(_kNovelReaderBackdrop) ?? ReaderBackdropMode.paper.index).clamp(0, ReaderBackdropMode.values.length - 1)],
      readerPageGap: (prefs.getInt(_kReaderPageGap) ?? 0).clamp(0, 32),
      readerDragLock: prefs.getBool(_kReaderDragLock) ?? false,
      readerSideInsetPortrait:
          (prefs.getInt(_kReaderSideInsetPortrait) ?? 0).clamp(0, 25),
      readerSideInsetLandscape:
          (prefs.getInt(_kReaderSideInsetLandscape) ?? 0).clamp(0, 30),
      autoScrollSpeed: (prefs.getInt(_kAutoScrollSpeed) ?? 40).clamp(10, 180),
      doublePageRtl: prefs.getBool(_kDoubleRtl) ?? false,
      doublePageCoverOffset: prefs.getBool(_kDoubleOffset) ?? true,
      blockedTags: prefs.getStringList(_kBlockedTags) ?? const [],
      commentBlockedKeywords:
          prefs.getStringList(_kCommentBlockedKeywords) ?? const [],
      enrichBlockedTags: prefs.getBool(_kEnrichBlockedTags) ?? true,
      appLockEnabled: prefs.getBool(_kAppLockEnabled) ?? false,
      appLockTimeoutSeconds:
          (prefs.getInt(_kAppLockTimeoutSeconds) ?? 60).clamp(0, 3600),
      localFavoriteTags: prefs.containsKey(_kLocalFavoriteTags)
          ? (prefs.getStringList(_kLocalFavoriteTags) ?? const [])
          : HybridSettings.defaultLocalFavoriteTags,
      proxyEnabled: resolvedProxyEnabled,
      proxyUrl: rawProxyUrl,
      proxyUsername: rawProxyUser,
      proxyPassword: rawProxyPass,
      autoCheckUpdates: prefs.getBool(_kAutoCheckUpdates) ?? true,
      language: AppLanguage.values[langIdx.clamp(0, AppLanguage.values.length - 1)],
      remoteConversionMode: RemoteConversionMode.values[convIdx.clamp(0, RemoteConversionMode.values.length - 1)],
      gridColumns: HybridSettings.sanitizeGridColumns(prefs.getInt(_kGridColumns) ?? 0),
      desktopLanHostEnabled: hostEnabled,
      desktopLanHostPort: hostPort,
      desktopLanHostPin: hostPin,
      offlineDownloadDir: offlineDir,
      customHiddenCoverPath: customHiddenCover,
    );
    if (loaded.convertRemoteToSimplified) {
      unawaited(OpenCcManager.instance.ensureInitialized());
    }
    final histList = _safeDecodeModelList<HistoryRecord>(
      prefs.getString(_kHistory),
      HistoryRecord.fromJson,
    ).where((h) => !h.deleted).toList();
    final bmList = _safeDecodeModelList<BookmarkRecord>(
      prefs.getString(_kBookmarks),
      BookmarkRecord.fromJson,
    ).where((b) => !b.deleted).toList();
    final trackedList = _safeDecodeModelList<TrackedComicRecord>(
      prefs.getString(_kTracked),
      TrackedComicRecord.fromJson,
    ).where((t) => !t.deleted).toList();
    final savedFavType = prefs.getString(_kFavContentType) == 'novel' ? 'novel' : 'comic';
    if (!mounted) return;
    state = state.copyWith(
      settings: loaded,
      history: histList,
      bookmarks: bmList,
      tracked: trackedList,
      favContentType: savedFavType,
    );
    unawaited(_cleanupStaleExportTempFiles());
    await refreshOfflineState(normalizeInterruptedTasks: true);
    if (!mounted) return;
    if (isDesktopPlatform && loaded.desktopLanHostEnabled) {
      await _applyDesktopLanHost(
        enabled: true,
        port: loaded.desktopLanHostPort,
        pin: loaded.desktopLanHostPin,
      );
      if (!mounted) return;
    }
    await probeAndSwitch();
  }

  Future<String> _ensureDesktopLanSalt() async {
    if (_desktopLanHostSalt.isNotEmpty) return _desktopLanHostSalt;
    final prefs = await SharedPreferences.getInstance();
    final existing = prefs.getString(_kDesktopLanHostSalt) ?? '';
    if (existing.isNotEmpty) {
      _desktopLanHostSalt = existing;
      return existing;
    }
    final generated = generateDesktopLanSalt();
    _desktopLanHostSalt = generated;
    await prefs.setString(_kDesktopLanHostSalt, generated);
    return generated;
  }

  Future<DesktopLanHostStatus> _applyDesktopLanHost({
    required bool enabled,
    required int port,
    required String pin,
  }) async {
    final safePort = port.clamp(1024, 65535);
    final cleanPin = pin.trim();
    if (!enabled) {
      final stopped = await _desktopLanServer.stop();
      if (mounted) {
        state = state.copyWith(
          desktopLanHost: stopped.copyWith(port: safePort),
        );
      }
      return stopped;
    }
    final salt = await _ensureDesktopLanSalt();
    if (mounted) {
      state = state.copyWith(
        desktopLanHost: state.desktopLanHost.copyWith(
          starting: true,
          port: safePort,
          pinEnabled: cleanPin.isNotEmpty,
          clearError: true,
        ),
      );
    }
    final nextStatus = await _desktopLanServer.start(
      port: safePort,
      pin: cleanPin,
      salt: salt,
    );
    if (mounted) {
      state = state.copyWith(desktopLanHost: nextStatus);
    }
    return nextStatus;
  }

  Future<DesktopLanHostStatus> configureDesktopLanHost({
    required bool enabled,
    int? port,
    String? pin,
  }) async {
    final nextPort = (port ?? state.settings.desktopLanHostPort).clamp(1024, 65535);
    final nextPin = (pin ?? state.settings.desktopLanHostPin).trim();
    await updateSettings(
      state.settings.copyWith(
        desktopLanHostEnabled: enabled,
        desktopLanHostPort: nextPort,
        desktopLanHostPin: nextPin,
      ),
    );
    final status = await _applyDesktopLanHost(
      enabled: enabled,
      port: nextPort,
      pin: nextPin,
    );
    // Avoid accidentally staying connected to self if port changed while running
    if (status.running && _isSelfDesktopLanUrl(state.connectedServerUrl ?? '')) {
      state = state.copyWith(
        activeMode: ActiveMode.directJm,
        clearLanTelemetry: true,
        pinAuthRequired: false,
      );
    }
    return status;
  }

  Future<DesktopLanHostStatus> refreshDesktopLanHost() async {
    if (!_desktopLanServer.isRunning) {
      if (state.settings.desktopLanHostEnabled) {
        return _applyDesktopLanHost(
          enabled: true,
          port: state.settings.desktopLanHostPort,
          pin: state.settings.desktopLanHostPin,
        );
      }
      return state.desktopLanHost;
    }
    final status = await _desktopLanServer.refreshNetworkInfo();
    if (mounted) {
      state = state.copyWith(desktopLanHost: status);
    }
    return status;
  }

  bool _isSelfDesktopLanUrl(String url) {
    if (!isDesktopPlatform || !state.desktopLanHost.running) return false;
    final clean = url.trim().replaceAll(RegExp(r'/+$'), '');
    if (clean.isEmpty) return false;
    final parsed = Uri.tryParse(clean);
    if (parsed == null) return false;
    final hostPort = state.desktopLanHost.port;
    final uriPort = parsed.hasPort
        ? parsed.port
        : (parsed.scheme.toLowerCase() == 'https' ? 443 : 80);
    final host = parsed.host.toLowerCase();
    if ((host == '127.0.0.1' || host == 'localhost' || host == '::1') &&
        uriPort == hostPort) {
      return true;
    }
    return state.desktopLanHost.lanUrls.any(
      (u) => u.trim().replaceAll(RegExp(r'/+$'), '') == clean,
    );
  }

  LanServerSource get lanSource => _getLanSource();
  DirectJmSource get directSource => _directSource;

  LanServerSource _getLanSource() {
    final existing = _lanSource;
    if (existing != null &&
        existing.baseUrl == state.settings.serverUrl &&
        existing.panelToken == state.settings.panelToken) {
      return existing;
    }
    final next = LanServerSource(
      baseUrl: state.settings.serverUrl,
      panelToken: state.settings.panelToken,
    );
    _lanSource = next;
    return next;
  }

  ComicDataSource get activeSource {
    if (state.activeMode == ActiveMode.lanServer) {
      return _getLanSource();
    }
    return _directSource;
  }

  Future<void> setFavContentType(String nextType) async {
    final normalized = nextType == 'novel' ? 'novel' : 'comic';
    if (state.favContentType == normalized) return;
    state = state.copyWith(favContentType: normalized);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kFavContentType, normalized);
  }

  static bool _stringListEquals(List<String> a, List<String> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static HybridSettings _mergeSettingsPatch(
    HybridSettings base,
    HybridSettings incoming,
    HybridSettings latest,
  ) {
    if (identical(base, latest)) return incoming;
    return latest.copyWith(
      serverUrl: incoming.serverUrl != base.serverUrl ? incoming.serverUrl : latest.serverUrl,
      panelToken: incoming.panelToken != base.panelToken ? incoming.panelToken : latest.panelToken,
      preference: incoming.preference != base.preference ? incoming.preference : latest.preference,
      themeMode: incoming.themeMode != base.themeMode ? incoming.themeMode : latest.themeMode,
      coverPrivacyMode:
          incoming.coverPrivacyMode != base.coverPrivacyMode ? incoming.coverPrivacyMode : latest.coverPrivacyMode,
      preloadCount: incoming.preloadCount != base.preloadCount ? incoming.preloadCount : latest.preloadCount,
      readerMode: incoming.readerMode != base.readerMode ? incoming.readerMode : latest.readerMode,
      readerBackdrop: incoming.readerBackdrop != base.readerBackdrop ? incoming.readerBackdrop : latest.readerBackdrop,
      novelReaderBackdrop: incoming.novelReaderBackdrop != base.novelReaderBackdrop
          ? incoming.novelReaderBackdrop
          : latest.novelReaderBackdrop,
      readerPageGap: incoming.readerPageGap != base.readerPageGap ? incoming.readerPageGap : latest.readerPageGap,
      readerDragLock: incoming.readerDragLock != base.readerDragLock
          ? incoming.readerDragLock
          : latest.readerDragLock,
      readerSideInsetPortrait:
          incoming.readerSideInsetPortrait != base.readerSideInsetPortrait
              ? incoming.readerSideInsetPortrait
              : latest.readerSideInsetPortrait,
      readerSideInsetLandscape:
          incoming.readerSideInsetLandscape != base.readerSideInsetLandscape
              ? incoming.readerSideInsetLandscape
              : latest.readerSideInsetLandscape,
      autoScrollSpeed:
          incoming.autoScrollSpeed != base.autoScrollSpeed ? incoming.autoScrollSpeed : latest.autoScrollSpeed,
      doublePageRtl: incoming.doublePageRtl != base.doublePageRtl ? incoming.doublePageRtl : latest.doublePageRtl,
      doublePageCoverOffset: incoming.doublePageCoverOffset != base.doublePageCoverOffset
          ? incoming.doublePageCoverOffset
          : latest.doublePageCoverOffset,
      blockedTags: !_stringListEquals(incoming.blockedTags, base.blockedTags)
          ? incoming.blockedTags
          : latest.blockedTags,
      commentBlockedKeywords: !_stringListEquals(
        incoming.commentBlockedKeywords,
        base.commentBlockedKeywords,
      )
          ? incoming.commentBlockedKeywords
          : latest.commentBlockedKeywords,
      enrichBlockedTags:
          incoming.enrichBlockedTags != base.enrichBlockedTags ? incoming.enrichBlockedTags : latest.enrichBlockedTags,
      appLockEnabled: incoming.appLockEnabled != base.appLockEnabled
          ? incoming.appLockEnabled
          : latest.appLockEnabled,
      appLockTimeoutSeconds:
          incoming.appLockTimeoutSeconds != base.appLockTimeoutSeconds
              ? incoming.appLockTimeoutSeconds
              : latest.appLockTimeoutSeconds,
      localFavoriteTags: !_stringListEquals(incoming.localFavoriteTags, base.localFavoriteTags)
          ? incoming.localFavoriteTags
          : latest.localFavoriteTags,
      proxyEnabled: incoming.proxyEnabled != base.proxyEnabled ? incoming.proxyEnabled : latest.proxyEnabled,
      proxyUrl: incoming.proxyUrl != base.proxyUrl ? incoming.proxyUrl : latest.proxyUrl,
      proxyUsername: incoming.proxyUsername != base.proxyUsername ? incoming.proxyUsername : latest.proxyUsername,
      proxyPassword: incoming.proxyPassword != base.proxyPassword ? incoming.proxyPassword : latest.proxyPassword,
      autoCheckUpdates:
          incoming.autoCheckUpdates != base.autoCheckUpdates ? incoming.autoCheckUpdates : latest.autoCheckUpdates,
      language: incoming.language != base.language ? incoming.language : latest.language,
      remoteConversionMode: incoming.remoteConversionMode != base.remoteConversionMode
          ? incoming.remoteConversionMode
          : latest.remoteConversionMode,
      gridColumns: incoming.gridColumns != base.gridColumns ? incoming.gridColumns : latest.gridColumns,
      desktopLanHostEnabled: incoming.desktopLanHostEnabled != base.desktopLanHostEnabled
          ? incoming.desktopLanHostEnabled
          : latest.desktopLanHostEnabled,
      desktopLanHostPort: incoming.desktopLanHostPort != base.desktopLanHostPort
          ? incoming.desktopLanHostPort
          : latest.desktopLanHostPort,
      desktopLanHostPin: incoming.desktopLanHostPin != base.desktopLanHostPin
          ? incoming.desktopLanHostPin
          : latest.desktopLanHostPin,
      offlineDownloadDir: incoming.offlineDownloadDir != base.offlineDownloadDir
          ? incoming.offlineDownloadDir
          : latest.offlineDownloadDir,
      customHiddenCoverPath: incoming.customHiddenCoverPath != base.customHiddenCoverPath
          ? incoming.customHiddenCoverPath
          : latest.customHiddenCoverPath,
    );
  }

  Future<void> updateSettings(HybridSettings next) {
    final baseSnapshot = state.settings;
    return _runSerial(
      () => _settingsTail,
      (f) => _settingsTail = f,
      () => _updateSettingsInner(next, baseSnapshot: baseSnapshot),
    );
  }

  Future<void> setNovelReaderBackdrop(ReaderBackdropMode mode) {
    return _runSerial(
      () => _settingsTail,
      (f) => _settingsTail = f,
      () => _updateSettingsInner(state.settings.copyWith(novelReaderBackdrop: mode)),
    );
  }

  Future<void> _updateSettingsInner(HybridSettings rawNext, {HybridSettings? baseSnapshot}) async {
    final prev = state.settings;
    final next = baseSnapshot != null ? _mergeSettingsPatch(baseSnapshot, rawNext, prev) : rawNext;
    final cleanProxyUrl = next.proxyUrl.trim();
    final cleanProxyUser = next.proxyUsername.trim();
    final proxyReady = parseProxyConfig(
          cleanProxyUrl,
          username: cleanProxyUser,
          password: next.proxyPassword,
        ) !=
        null;
    final sanitized = next.copyWith(
      proxyUrl: cleanProxyUrl,
      proxyUsername: cleanProxyUser,
      proxyEnabled: next.proxyEnabled && proxyReady,
    );

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kServerUrl, sanitized.serverUrl);
    await prefs.setString(_kPanelToken, sanitized.panelToken);
    await prefs.setInt(_kPref, sanitized.preference.index);
    await prefs.setInt(_kThemeMode, sanitized.themeMode.index);
    await prefs.setBool(_kDark, sanitized.darkMode);
    await prefs.setInt(_kCoverPrivacy, sanitized.coverPrivacyMode.index);
    await prefs.setBool(_kShowCovers, sanitized.showCovers);
    await prefs.setInt(_kPreloadCount, sanitized.preloadCount);
    await prefs.setInt(_kReaderMode, sanitized.readerMode.index);
    await prefs.setInt(_kReaderBackdrop, sanitized.readerBackdrop.index);
    await prefs.setInt(_kNovelReaderBackdrop, sanitized.novelReaderBackdrop.index);
    await prefs.setInt(_kReaderPageGap, sanitized.readerPageGap);
    await prefs.setBool(_kReaderDragLock, sanitized.readerDragLock);
    await prefs.setInt(_kReaderSideInsetPortrait, sanitized.readerSideInsetPortrait);
    await prefs.setInt(_kReaderSideInsetLandscape, sanitized.readerSideInsetLandscape);
    await prefs.setInt(_kAutoScrollSpeed, sanitized.autoScrollSpeed);
    await prefs.setBool(_kDoubleRtl, sanitized.doublePageRtl);
    await prefs.setBool(_kDoubleOffset, sanitized.doublePageCoverOffset);
    await prefs.setStringList(_kBlockedTags, sanitized.blockedTags);
    await prefs.setStringList(_kCommentBlockedKeywords, sanitized.commentBlockedKeywords);
    await prefs.setBool(_kEnrichBlockedTags, sanitized.enrichBlockedTags);
    await prefs.setBool(_kAppLockEnabled, sanitized.appLockEnabled);
    await prefs.setInt(_kAppLockTimeoutSeconds, sanitized.appLockTimeoutSeconds);
    await prefs.setStringList(_kLocalFavoriteTags, sanitized.localFavoriteTags);
    await prefs.setBool(_kProxyEnabled, sanitized.proxyEnabled);
    await prefs.setString(_kProxyUrl, sanitized.proxyUrl);
    await prefs.setString(_kProxyUsername, sanitized.proxyUsername);
    await prefs.setString(_kProxyPassword, sanitized.proxyPassword);
    await prefs.setBool(_kAutoCheckUpdates, sanitized.autoCheckUpdates);
    await prefs.setInt(_kLanguage, sanitized.language.index);
    await prefs.setInt(_kRemoteConversionMode, sanitized.remoteConversionMode.index);
    await prefs.setInt(_kGridColumns, sanitized.gridColumns);
    await prefs.setBool(_kDesktopLanHostEnabled, sanitized.desktopLanHostEnabled);
    await prefs.setInt(_kDesktopLanHostPort, sanitized.desktopLanHostPort);
    await prefs.setString(_kDesktopLanHostPin, sanitized.desktopLanHostPin);
    await prefs.setString(_kOfflineDownloadDir, sanitized.offlineDownloadDir);
    _cachedCustomOfflineDownloadDir = normalizeOfflineStoragePath(sanitized.offlineDownloadDir);
    await prefs.setString(_kCustomHiddenCoverPath, sanitized.customHiddenCoverPath);
    if (sanitized.convertRemoteToSimplified) {
      unawaited(OpenCcManager.instance.ensureInitialized());
    }
    state = state.copyWith(settings: sanitized);

    final proxyChanged = prev.proxyEnabled != sanitized.proxyEnabled ||
        prev.proxyUrl != sanitized.proxyUrl ||
        prev.proxyUsername != sanitized.proxyUsername ||
        prev.proxyPassword != sanitized.proxyPassword ||
        prev.serverUrl != sanitized.serverUrl;
    if (proxyChanged) {
      AppProxyManager.instance.applySettings(
        enabled: sanitized.proxyEnabled,
        proxyUrl: sanitized.proxyUrl,
        username: sanitized.proxyUsername,
        password: sanitized.proxyPassword,
        lanServerUrl: sanitized.serverUrl,
      );
      _directSource.resetHttpClient();
      MediaDiskCache.instance.resetHttpClient();
      PaintingBinding.instance.imageCache.clear();
    }

    if (prev.serverUrl != sanitized.serverUrl ||
        prev.panelToken != sanitized.panelToken ||
        prev.preference != sanitized.preference) {
      _lanSource = null;
      await probeAndSwitch();
    } else if (state.hasLanSync) {
      if (prev.blockedTags.join('|') != sanitized.blockedTags.join('|')) {
        final ts = prefs.getInt(_kBlockedTagsUpdatedAt) ?? DateTime.now().millisecondsSinceEpoch;
        unawaited(
          lanSource
              .updateBlockedTagsWithMeta(sanitized.blockedTags, updatedAt: ts)
              .then((res) async {
                final p = await SharedPreferences.getInstance();
                await p.setInt(_kBlockedTagsUpdatedAt, res.updatedAt);
                if (res.updatedAt > ts && res.tags.join('|') != state.settings.blockedTags.join('|')) {
                  state = state.copyWith(settings: state.settings.copyWith(blockedTags: res.tags));
                  await p.setStringList(_kBlockedTags, res.tags);
                }
              })
              .catchError((_) {}),
        );
      }
      if (prev.localFavoriteTags.join('|') != sanitized.localFavoriteTags.join('|')) {
        final ts = prefs.getInt(_kLocalFavoriteTagsUpdatedAt) ?? DateTime.now().millisecondsSinceEpoch;
        unawaited(
          lanSource
              .updateLocalFavoriteTags(sanitized.localFavoriteTags, updatedAt: ts)
              .then((res) async {
                final p = await SharedPreferences.getInstance();
                await p.setInt(_kLocalFavoriteTagsUpdatedAt, res.updatedAt);
                if (res.updatedAt > ts && res.tags.join('|') != state.settings.localFavoriteTags.join('|')) {
                  state = state.copyWith(settings: state.settings.copyWith(localFavoriteTags: res.tags));
                  await p.setStringList(_kLocalFavoriteTags, res.tags);
                }
              })
              .catchError((_) {}),
        );
      }
    }
  }

  Future<LanProbeResult> _probeSingleServer(String serverUrl, String panelToken) async {
    final cleanBase = serverUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (cleanBase.isEmpty) {
      return const LanProbeResult(lanReachable: false, message: '请先填写局域网服务端地址');
    }
    final sw = Stopwatch()..start();
    try {
      final dio = Dio(
        BaseOptions(
          connectTimeout: const Duration(milliseconds: 1200),
          receiveTimeout: const Duration(milliseconds: 1500),
        ),
      );
      final res = await dio.get('$cleanBase/api/v2/system/health');
      if (res.statusCode == 200) {
        final body = res.data;
        final data = body is Map ? body['data'] : null;
        final pinEnabled = data is Map && data['pin_enabled'] == true;
        final isSyncOnly = data is Map && data['server_kind'] == 'desktop_sync';
        if (pinEnabled) {
          final cleanToken = panelToken.trim();
          if (cleanToken.isEmpty) {
            sw.stop();
            return LanProbeResult(
              lanReachable: false,
              pinAuthFailed: true,
              latencyMs: sw.elapsedMilliseconds,
              matchedUrl: cleanBase,
              message: '服务端已开启 PIN 锁，请配对、填写 Token 或输入 PIN 解锁',
            );
          }
          final authRes = await dio.get(
            '$cleanBase/api/v2/system/settings',
            options: Options(
              headers: {'X-Panel-Token': cleanToken},
              validateStatus: (status) => status != null && status < 500,
            ),
          );
          sw.stop();
          if (authRes.statusCode == 401) {
            return LanProbeResult(
              lanReachable: false,
              pinAuthFailed: true,
              latencyMs: sw.elapsedMilliseconds,
              matchedUrl: cleanBase,
              message: 'PIN Token 无效或已过期，请重新配对或输入 PIN 解锁',
            );
          }
          if (authRes.statusCode != 200) {
            return LanProbeResult(
              lanReachable: false,
              latencyMs: sw.elapsedMilliseconds,
              matchedUrl: cleanBase,
              message: '服务端鉴权校验失败 (HTTP ${authRes.statusCode})',
            );
          }
        } else {
          sw.stop();
        }
        return LanProbeResult(
          lanReachable: true,
          isSyncOnlyHost: isSyncOnly,
          latencyMs: sw.elapsedMilliseconds,
          matchedUrl: cleanBase,
          message: isSyncOnly
              ? '已连接电脑局域网同步服务 (${sw.elapsedMilliseconds}ms)'
              : '局域网服务端连接成功 (${sw.elapsedMilliseconds}ms)',
        );
      }
      sw.stop();
    } catch (_) {
      sw.stop();
    }
    return LanProbeResult(
      lanReachable: false,
      latencyMs: sw.elapsedMilliseconds,
      message: '未检测到局域网服务端，已自动切至直连模式',
    );
  }

  Future<LanProbeResult> probeCandidates(List<String> candidateUrls, String panelToken) async {
    state = state.copyWith(probing: true);
    LanProbeResult? pinError;
    LanProbeResult? lastResult;
    try {
      for (final url in candidateUrls) {
        final res = await _probeSingleServer(url, panelToken);
        lastResult = res;
        if (res.lanReachable) {
          return res;
        }
        if (res.pinAuthFailed && pinError == null) {
          pinError = res;
        }
      }
    } finally {
      if (mounted) state = state.copyWith(probing: false);
    }
    return pinError ??
        lastResult ??
        const LanProbeResult(lanReachable: false, message: '未检测到局域网服务端');
  }

  Future<String> unlockLanPin(String serverUrl, String pin) async {
    final cleanBase = serverUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(milliseconds: 2000),
        receiveTimeout: const Duration(milliseconds: 3000),
      ),
    );
    final res = await dio.post(
      '$cleanBase/api/v2/system/unlock',
      data: {'pin': pin.trim()},
      options: Options(validateStatus: (status) => status != null && status < 500),
    );
    if (res.statusCode == 200 && res.data is Map && res.data['code'] == 0) {
      final token = '${res.data['data']?['token'] ?? ''}'.trim();
      return token;
    }
    final detail = res.data is Map ? '${res.data['detail'] ?? res.data['message'] ?? ''}' : '';
    throw Exception(detail.isNotEmpty ? detail : 'PIN 码验证失败');
  }

  Future<LanProbeResult> probeAndSwitch() async {
    if (!mounted) {
      return const LanProbeResult(lanReachable: false, message: '');
    }
    final pref = state.settings.preference;
    if (pref == ConnectionPreference.directOnly) {
      state = state.copyWith(
        activeMode: ActiveMode.directJm,
        probing: false,
        clearLanTelemetry: true,
        pinAuthRequired: false,
      );
      await refreshAccount();
      return const LanProbeResult(lanReachable: false, message: '已切换为仅直连模式');
    }

    final configuredUrl = state.settings.serverUrl.trim();
    if (_isSelfDesktopLanUrl(configuredUrl)) {
      state = state.copyWith(
        activeMode: ActiveMode.directJm,
        probing: false,
        clearLanTelemetry: true,
        pinAuthRequired: false,
      );
      await refreshAccount();
      return const LanProbeResult(lanReachable: false, message: '本机正在作为局域网共享主机运行');
    }

    state = state.copyWith(probing: true);
    var probe = await _probeSingleServer(configuredUrl, state.settings.panelToken);
    if (!mounted) return probe;
    final selfUsingDefaultPort =
        isDesktopPlatform && state.desktopLanHost.running && state.desktopLanHost.port == 8800;
    if (!probe.lanReachable &&
        !probe.pinAuthFailed &&
        isDesktopPlatform &&
        !selfUsingDefaultPort &&
        (configuredUrl.isEmpty ||
            configuredUrl.replaceAll(RegExp(r'/+$'), '') == HybridSettings.defaultMobileServerUrl)) {
      final localProbe = await _probeSingleServer(
        HybridSettings.defaultDesktopServerUrl,
        state.settings.panelToken,
      );
      if (!mounted) return probe;
      if (localProbe.lanReachable || localProbe.pinAuthFailed) {
        probe = localProbe;
        _lanSource = null;
        state = state.copyWith(
          settings: state.settings.copyWith(serverUrl: HybridSettings.defaultDesktopServerUrl),
        );
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(_kServerUrl, HybridSettings.defaultDesktopServerUrl);
        } catch (_) {}
        if (!mounted) return probe;
      }
    }
    if (probe.lanReachable) {
      if (probe.isSyncOnlyHost) {
        state = state.copyWith(
          activeMode: ActiveMode.directJm,
          lanSyncOnly: true,
          probing: false,
          lanLatencyMs: probe.latencyMs,
          connectedServerUrl: probe.matchedUrl,
          pinAuthRequired: false,
        );
        _refreshInMemoryLanCoverUrls();
        await Future.wait([_syncWithLan(), refreshAccount()]);
        return probe;
      }
      state = state.copyWith(
        activeMode: ActiveMode.lanServer,
        lanSyncOnly: false,
        probing: false,
        lanLatencyMs: probe.latencyMs,
        connectedServerUrl: probe.matchedUrl,
        pinAuthRequired: false,
      );
      _refreshInMemoryLanCoverUrls();
      await Future.wait([_syncWithLan(), refreshAccount()]);
      return probe;
    }

    if (pref == ConnectionPreference.lanOnly) {
      state = state.copyWith(
        activeMode: ActiveMode.lanServer,
        probing: false,
        clearLanTelemetry: true,
        pinAuthRequired: probe.pinAuthFailed,
      );
      _refreshInMemoryLanCoverUrls();
      return LanProbeResult(
        lanReachable: false,
        pinAuthFailed: probe.pinAuthFailed,
        latencyMs: probe.latencyMs,
        matchedUrl: probe.matchedUrl,
        message: probe.pinAuthFailed ? probe.message : '局域网探测失败，当前强制保持局域网模式',
      );
    }

    state = state.copyWith(
      activeMode: ActiveMode.directJm,
      probing: false,
      clearLanTelemetry: true,
      pinAuthRequired: probe.pinAuthFailed,
    );
    await refreshAccount();
    return probe;
  }

  Future<void> refreshAccount() async {
    if (!mounted) return;
    try {
      final acc = await activeSource.getUserStatus();
      if (!mounted) return;
      state = state.copyWith(
        account: acc,
        cloudFavoriteTags: acc.isLoggedIn ? state.cloudFavoriteTags : const [],
      );
      if (acc.isLoggedIn) {
        unawaited(refreshCloudFavoriteTags(silent: true));
      }
    } catch (_) {
      if (!mounted) return;
      state = state.copyWith(account: UserAccountStatus.empty, cloudFavoriteTags: const []);
    }
  }

  Future<({bool remember, String username, String password})> loadRememberedLoginCredentials() {
    return _credentialStore.readRememberedCredentials();
  }

  Future<void> setRememberLoginCredentials(bool enabled) {
    return _credentialStore.setRememberCredentialsPreference(enabled);
  }

  Future<UserAccountStatus> login(
    String username,
    String password, {
    bool? rememberCredentials,
  }) async {
    final acc = await activeSource.login(username, password);
    if (rememberCredentials == true) {
      await _credentialStore.saveRememberedCredentials(
        username: username,
        password: password,
      );
    } else if (rememberCredentials == false) {
      await _credentialStore.setRememberCredentialsPreference(false);
    }
    state = state.copyWith(account: acc);
    unawaited(refreshCloudFavoriteTags(silent: true));
    return acc;
  }

  Future<void> logout() async {
    await activeSource.logout();
    state = state.copyWith(
      account: UserAccountStatus.empty,
      cloudFavoriteTags: const [],
      cloudFavoriteTagsLoading: false,
    );
  }

  Future<void> refreshCloudFavoriteTags({bool silent = false}) async {
    if (!state.account.isLoggedIn) {
      state = state.copyWith(cloudFavoriteTags: const [], cloudFavoriteTagsLoading: false);
      return;
    }
    state = state.copyWith(cloudFavoriteTagsLoading: true);
    try {
      final tags = await activeSource.getFavoriteTags();
      state = state.copyWith(cloudFavoriteTags: tags, cloudFavoriteTagsLoading: false);
    } catch (_) {
      state = state.copyWith(cloudFavoriteTagsLoading: false);
      if (!silent) rethrow;
    }
  }

  Future<void> addCloudFavoriteTag(String tag) async {
    final clean = tag.trim();
    if (clean.isEmpty) return;
    final tags = await activeSource.addFavoriteTags([clean]);
    state = state.copyWith(cloudFavoriteTags: tags);
  }

  Future<void> removeCloudFavoriteTag(String tag) async {
    final clean = tag.trim();
    if (clean.isEmpty) return;
    final tags = await activeSource.removeFavoriteTags([clean]);
    state = state.copyWith(cloudFavoriteTags: tags);
  }

  /// 检查 GitHub Releases 最新版本；静默模式用于启动自动检查，遇到网络异常或已忽略版本时返回 null。
  Future<AppReleaseInfo?> checkForUpdates({bool silent = false}) async {
    if (silent) {
      if (_startupUpdateChecked || state.checkingUpdate) return null;
      _startupUpdateChecked = true;
      final prefs = await SharedPreferences.getInstance();
      final autoCheck = prefs.getBool(_kAutoCheckUpdates) ?? true;
      if (!autoCheck) return null;
      try {
        final info = await AppUpdater.instance.fetchLatestRelease();
        state = state.copyWith(latestRelease: info);
        final ignoredTag = prefs.getString(_kIgnoredUpdateVersion) ?? '';
        if (!info.hasUpdate || (ignoredTag.isNotEmpty && ignoredTag == info.tagName)) {
          return null;
        }
        return info;
      } catch (_) {
        return null;
      }
    }

    if (state.checkingUpdate) return state.latestRelease;
    state = state.copyWith(checkingUpdate: true);
    try {
      final info = await AppUpdater.instance.fetchLatestRelease();
      state = state.copyWith(latestRelease: info, checkingUpdate: false);
      return info;
    } catch (_) {
      state = state.copyWith(checkingUpdate: false);
      rethrow;
    }
  }

  Future<void> ignoreUpdateVersion(String tagName) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kIgnoredUpdateVersion, tagName);
  }

  Future<DailyCheckinInfo> getDailyInfo() async {
    return activeSource.getDailyInfo();
  }

  Future<CheckinResult> dailyCheckin() async {
    final res = await activeSource.dailyCheckin();
    await refreshAccount();
    return res;
  }

  Future<void> recordReading(HistoryRecord rec) async {
    final updated = [
      rec,
      ...state.history.where((h) => h.albumId != rec.albumId),
    ].take(100).toList();
    state = state.copyWith(history: updated);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kHistory, jsonEncode(updated.map((e) => e.toJson()).toList()));
    final histTombs = await _readTombstoneList<HistoryRecord>(_kHistoryTombstones, HistoryRecord.fromJson);
    if (histTombs.any((t) => t.albumId == rec.albumId)) {
      await _writeTombstoneList(
        _kHistoryTombstones,
        histTombs.where((t) => t.albumId != rec.albumId).toList(),
        (e) => e.toJson(),
      );
    }
    if (state.hasLanSync) {
      await _syncWithLan();
    }
  }

  Future<void> deleteHistoryItem(String albumId) async {
    final existing = state.history.where((h) => h.albumId == albumId).toList();
    final now = DateTime.now().millisecondsSinceEpoch;
    final next = state.history.where((h) => h.albumId != albumId).toList();
    state = state.copyWith(history: next);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kHistory, jsonEncode(next.map((e) => e.toJson()).toList()));
    if (state.hasLanSync) {
      try {
        await _getLanSource().deleteHistoryItem(albumId);
        return;
      } catch (_) {}
    }
    final tombs = await _readTombstoneList<HistoryRecord>(_kHistoryTombstones, HistoryRecord.fromJson);
    tombs.removeWhere((t) => t.albumId == albumId);
    tombs.add(
      HistoryRecord(
        albumId: albumId,
        photoId: existing.isNotEmpty ? existing.first.photoId : '0',
        source: existing.isNotEmpty ? existing.first.source : 'online',
        title: existing.isNotEmpty ? existing.first.title : '',
        pageIndex: 0,
        totalPages: 0,
        updatedAt: now,
        deleted: true,
      ),
    );
    await _writeTombstoneList(_kHistoryTombstones, tombs, (e) => e.toJson());
  }

  Future<void> clearHistory() async {
    final prev = List<HistoryRecord>.from(state.history);
    final now = DateTime.now().millisecondsSinceEpoch;
    state = state.copyWith(history: const []);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kHistory, '[]');
    if (state.hasLanSync) {
      try {
        await _getLanSource().clearHistory();
        await prefs.remove(_kHistoryTombstones);
        return;
      } catch (_) {}
    }
    final tombs = await _readTombstoneList<HistoryRecord>(_kHistoryTombstones, HistoryRecord.fromJson);
    for (final h in prev) {
      tombs.removeWhere((t) => t.albumId == h.albumId);
      tombs.add(
        HistoryRecord(
          albumId: h.albumId,
          photoId: h.photoId,
          source: h.source,
          title: h.title,
          pageIndex: 0,
          totalPages: 0,
          updatedAt: now,
          deleted: true,
        ),
      );
    }
    await _writeTombstoneList(_kHistoryTombstones, tombs, (e) => e.toJson());
  }

  Future<List<T>> _readTombstoneList<T>(
    String key,
    T Function(Map<String, dynamic>) fromJson,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(key);
    if (raw == null || raw.isEmpty) return [];
    try {
      return (jsonDecode(raw) as List).map((e) => fromJson(Map<String, dynamic>.from(e as Map))).toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> _writeTombstoneList<T>(
    String key,
    List<T> items,
    Map<String, dynamic> Function(T) toJson,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    if (items.isEmpty) {
      await prefs.remove(key);
    } else {
      await prefs.setString(key, jsonEncode(items.map(toJson).toList()));
    }
  }

  Future<void> toggleBookmark({
    required String albumId,
    required String photoId,
    String source = 'online',
    required String title,
    String chapterTitle = '',
    String coverUrl = '',
    required int pageIndex,
    String? note,
  }) async {
    final bmId = '$source:$albumId:$photoId:$pageIndex';
    final exists = state.bookmarks.any((b) => b.bookmarkId == bmId && !b.deleted);
    final now = DateTime.now().millisecondsSinceEpoch;
    List<BookmarkRecord> next;
    BookmarkRecord changed;
    if (exists && note == null) {
      final existing = state.bookmarks.firstWhere((b) => b.bookmarkId == bmId);
      changed = BookmarkRecord(
        bookmarkId: bmId,
        albumId: albumId,
        photoId: photoId,
        source: source,
        title: title,
        chapterTitle: chapterTitle,
        coverUrl: coverUrl,
        pageIndex: pageIndex,
        note: existing.note,
        createdAt: existing.createdAt,
        updatedAt: now,
        deleted: true,
      );
      next = state.bookmarks.where((b) => b.bookmarkId != bmId).toList();
    } else {
      final existing = exists ? state.bookmarks.firstWhere((b) => b.bookmarkId == bmId) : null;
      changed = BookmarkRecord(
        bookmarkId: bmId,
        albumId: albumId,
        photoId: photoId,
        source: source,
        title: title,
        chapterTitle: chapterTitle,
        coverUrl: coverUrl,
        pageIndex: pageIndex,
        note: note ?? existing?.note ?? '',
        createdAt: existing?.createdAt ?? now,
        updatedAt: now,
      );
      next = [changed, ...state.bookmarks.where((b) => b.bookmarkId != bmId)];
    }
    state = state.copyWith(bookmarks: next);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kBookmarks, jsonEncode(next.map((e) => e.toJson()).toList()));
    final bmTombs = await _readTombstoneList<BookmarkRecord>(_kBookmarkTombstones, BookmarkRecord.fromJson);
    bmTombs.removeWhere((b) => b.bookmarkId == bmId);
    if (changed.deleted) {
      bmTombs.add(changed);
    }
    await _writeTombstoneList(_kBookmarkTombstones, bmTombs, (e) => e.toJson());
    if (state.hasLanSync) {
      try {
        await _getLanSource().mergeBookmarks([changed]);
        if (changed.deleted) {
          bmTombs.removeWhere((b) => b.bookmarkId == bmId);
          await _writeTombstoneList(_kBookmarkTombstones, bmTombs, (e) => e.toJson());
        }
      } catch (_) {}
    }
  }

  Future<void> _syncWithLan() =>
      _runSerial(() => _syncLanTail, (f) => _syncLanTail = f, _syncWithLanInner);

  Future<void> _syncWithLanInner() async {
    try {
      final lan = _getLanSource();
      final prefs = await SharedPreferences.getInstance();

      final histTombs = await _readTombstoneList<HistoryRecord>(_kHistoryTombstones, HistoryRecord.fromJson);
      final sentHistTombTs = <String, int>{for (final t in histTombs) t.albumId: t.updatedAt};
      final mergedRaw = (await lan.mergeHistory([...state.history, ...histTombs]))
          .where((h) => !h.deleted)
          .toList();
      final latestHistTombs = await _readTombstoneList<HistoryRecord>(_kHistoryTombstones, HistoryRecord.fromJson);
      final remainingHistTombs = latestHistTombs
          .where((t) => (sentHistTombTs[t.albumId] ?? -1) < t.updatedAt)
          .toList();
      if (remainingHistTombs.isEmpty) {
        await prefs.remove(_kHistoryTombstones);
      } else {
        await _writeTombstoneList(_kHistoryTombstones, remainingHistTombs, (e) => e.toJson());
      }
      final histMap = <String, HistoryRecord>{for (final h in mergedRaw) h.albumId: h};
      for (final local in state.history) {
        final cur = histMap[local.albumId];
        if (!local.deleted && (cur == null || local.updatedAt > cur.updatedAt)) {
          histMap[local.albumId] = local;
        }
      }
      for (final t in remainingHistTombs) {
        final cur = histMap[t.albumId];
        if (cur != null && t.updatedAt >= cur.updatedAt) histMap.remove(t.albumId);
      }
      final merged = histMap.values.toList()..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      state = state.copyWith(history: merged);
      await prefs.setString(_kHistory, jsonEncode(merged.map((e) => e.toJson()).toList()));

      final bmTombs = await _readTombstoneList<BookmarkRecord>(_kBookmarkTombstones, BookmarkRecord.fromJson);
      final sentBmTombTs = <String, int>{for (final t in bmTombs) t.bookmarkId: t.updatedAt};
      final mergedBmRaw = (await lan.mergeBookmarks([...state.bookmarks, ...bmTombs]))
          .where((b) => !b.deleted)
          .toList();
      final latestBmTombs = await _readTombstoneList<BookmarkRecord>(_kBookmarkTombstones, BookmarkRecord.fromJson);
      final remainingBmTombs = latestBmTombs
          .where((t) => (sentBmTombTs[t.bookmarkId] ?? -1) < t.updatedAt)
          .toList();
      if (remainingBmTombs.isEmpty) {
        await prefs.remove(_kBookmarkTombstones);
      } else {
        await _writeTombstoneList(_kBookmarkTombstones, remainingBmTombs, (e) => e.toJson());
      }
      final bmMap = <String, BookmarkRecord>{for (final b in mergedBmRaw) b.bookmarkId: b};
      for (final local in state.bookmarks) {
        final cur = bmMap[local.bookmarkId];
        if (!local.deleted && (cur == null || local.updatedAt > cur.updatedAt)) {
          bmMap[local.bookmarkId] = local;
        }
      }
      for (final t in remainingBmTombs) {
        final cur = bmMap[t.bookmarkId];
        if (cur != null && t.updatedAt >= cur.updatedAt) bmMap.remove(t.bookmarkId);
      }
      final mergedBm = bmMap.values.toList()..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));

      state = state.copyWith(bookmarks: mergedBm);
      await prefs.setString(_kBookmarks, jsonEncode(mergedBm.map((e) => e.toJson()).toList()));

      try {
        final remotePrefs = await lan.getSyncPreferences();
        final localTagsTs = prefs.getInt(_kBlockedTagsUpdatedAt) ?? 0;
        final remoteTagsTs = remotePrefs.blockedTagsUpdatedAt;
        if (remoteTagsTs == 0) {
          if (state.settings.blockedTags.isNotEmpty) {
            final ts = localTagsTs > 0 ? localTagsTs : DateTime.now().millisecondsSinceEpoch;
            final saved = await lan.updateBlockedTagsWithMeta(
              state.settings.blockedTags,
              updatedAt: ts,
            );
            await prefs.setInt(_kBlockedTagsUpdatedAt, saved.updatedAt);
          }
        } else if (localTagsTs == 0 && state.settings.blockedTags.isNotEmpty) {
          final merged = await lan.updateBlockedTagsWithMeta(
            state.settings.blockedTags,
            merge: true,
          );
          final nextSettings = state.settings.copyWith(blockedTags: merged.tags);
          state = state.copyWith(settings: nextSettings);
          await prefs.setStringList(_kBlockedTags, merged.tags);
          await prefs.setInt(_kBlockedTagsUpdatedAt, merged.updatedAt);
        } else if (remoteTagsTs > localTagsTs) {
          final nextSettings = state.settings.copyWith(blockedTags: remotePrefs.blockedTags);
          state = state.copyWith(settings: nextSettings);
          await prefs.setStringList(_kBlockedTags, remotePrefs.blockedTags);
          await prefs.setInt(_kBlockedTagsUpdatedAt, remoteTagsTs);
        } else if (localTagsTs > remoteTagsTs) {
          final saved = await lan.updateBlockedTagsWithMeta(
            state.settings.blockedTags,
            updatedAt: localTagsTs,
          );
          await prefs.setInt(_kBlockedTagsUpdatedAt, saved.updatedAt);
        }

        final localFavTs = prefs.getInt(_kLocalFavoriteTagsUpdatedAt) ?? 0;
        if (remotePrefs.localFavoriteTagsUpdatedAt == 0) {
          if (state.settings.localFavoriteTags.isNotEmpty) {
            final ts = localFavTs > 0 ? localFavTs : DateTime.now().millisecondsSinceEpoch;
            final saved = await lan.updateLocalFavoriteTags(state.settings.localFavoriteTags, updatedAt: ts);
            await prefs.setInt(_kLocalFavoriteTagsUpdatedAt, saved.updatedAt);
          }
        } else if (remotePrefs.localFavoriteTagsUpdatedAt > localFavTs) {
          final nextSettings = state.settings.copyWith(localFavoriteTags: remotePrefs.localFavoriteTags);
          state = state.copyWith(settings: nextSettings);
          await prefs.setStringList(_kLocalFavoriteTags, remotePrefs.localFavoriteTags);
          await prefs.setInt(_kLocalFavoriteTagsUpdatedAt, remotePrefs.localFavoriteTagsUpdatedAt);
        } else if (localFavTs > remotePrefs.localFavoriteTagsUpdatedAt) {
          final saved = await lan.updateLocalFavoriteTags(
            state.settings.localFavoriteTags,
            updatedAt: localFavTs,
          );
          await prefs.setInt(_kLocalFavoriteTagsUpdatedAt, saved.updatedAt);
        }
      } catch (_) {}

      try {
        final trackedTombs = await _readTombstoneList<TrackedComicRecord>(
          _kTrackedTombstones,
          TrackedComicRecord.fromJson,
        );
        final sentTrackedTombTs = <String, int>{for (final t in trackedTombs) t.albumId: t.updatedAt};
        final mergedTrackedRaw = (await lan.mergeTracked([...state.tracked, ...trackedTombs]))
            .where((t) => !t.deleted)
            .toList();
        final latestTrackedTombs = await _readTombstoneList<TrackedComicRecord>(
          _kTrackedTombstones,
          TrackedComicRecord.fromJson,
        );
        final remainingTrackedTombs = latestTrackedTombs
            .where((t) => (sentTrackedTombTs[t.albumId] ?? -1) < t.updatedAt)
            .toList();
        if (remainingTrackedTombs.isEmpty) {
          await prefs.remove(_kTrackedTombstones);
        } else {
          await _writeTombstoneList(_kTrackedTombstones, remainingTrackedTombs, (e) => e.toJson());
        }
        final trackedMap = <String, TrackedComicRecord>{for (final t in mergedTrackedRaw) t.albumId: t};
        for (final local in state.tracked) {
          final cur = trackedMap[local.albumId];
          if (!local.deleted && (cur == null || local.updatedAt > cur.updatedAt)) {
            trackedMap[local.albumId] = local;
          }
        }
        for (final t in remainingTrackedTombs) {
          final cur = trackedMap[t.albumId];
          if (cur != null && t.updatedAt >= cur.updatedAt) trackedMap.remove(t.albumId);
        }
        final mergedTracked = trackedMap.values.toList();
        state = state.copyWith(tracked: mergedTracked);
        await prefs.setString(_kTracked, jsonEncode(mergedTracked.map((e) => e.toJson()).toList()));
      } catch (_) {}

      try {
        final localShelves = await _readDeviceShelves();
        final deletedShelves = await _readTombstoneList<LocalShelfModel>(
          _kDeletedShelves,
          LocalShelfModel.fromJson,
        );
        final itemsMap = await _readDeviceShelfItemsMap();
        final localItems = itemsMap.values.expand((e) => e).toList();
        final deletedItems = await _readTombstoneList<LocalShelfItemModel>(
          _kDeletedShelfItems,
          LocalShelfItemModel.fromJson,
        );

        final sentDeletedShelfTs = <String, int>{for (final s in deletedShelves) s.shelfId: s.updatedAt};
        final sentDeletedItemTs = <String, int>{
          for (final it in deletedItems) '${it.shelfId}|${it.albumId}': it.updatedAt,
        };

        final snapshot = await lan.mergeShelves(
          shelves: [...localShelves, ...deletedShelves],
          items: [...localItems, ...deletedItems],
        );
        final latestDeletedShelves = await _readTombstoneList<LocalShelfModel>(
          _kDeletedShelves,
          LocalShelfModel.fromJson,
        );
        final remainingDeletedShelves = latestDeletedShelves
            .where((s) => (sentDeletedShelfTs[s.shelfId] ?? -1) < s.updatedAt)
            .toList();
        if (remainingDeletedShelves.isEmpty) {
          await prefs.remove(_kDeletedShelves);
        } else {
          await _writeTombstoneList(_kDeletedShelves, remainingDeletedShelves, (e) => e.toJson());
        }

        final latestDeletedItems = await _readTombstoneList<LocalShelfItemModel>(
          _kDeletedShelfItems,
          LocalShelfItemModel.fromJson,
        );
        final remainingDeletedItems = latestDeletedItems
            .where((it) => (sentDeletedItemTs['${it.shelfId}|${it.albumId}'] ?? -1) < it.updatedAt)
            .toList();
        if (remainingDeletedItems.isEmpty) {
          await prefs.remove(_kDeletedShelfItems);
        } else {
          await _writeTombstoneList(_kDeletedShelfItems, remainingDeletedItems, (e) => e.toJson());
        }

        final remDeletedShelfMap = <String, int>{for (final s in remainingDeletedShelves) s.shelfId: s.updatedAt};
        final remDeletedItemMap = <String, int>{
          for (final it in remainingDeletedItems) '${it.shelfId}|${it.albumId}': it.updatedAt,
        };

        final shelves = snapshot
            .map((e) => e.shelf)
            .where((s) => (remDeletedShelfMap[s.shelfId] ?? -1) < s.updatedAt)
            .toList();
        final validShelfIds = shelves.map((s) => s.shelfId).toSet();
        final nextItemsMap = <String, List<LocalShelfItemModel>>{
          for (final entry in snapshot)
            if (validShelfIds.contains(entry.shelf.shelfId))
              entry.shelf.shelfId: entry.items
                  .where((it) => (remDeletedItemMap['${it.shelfId}|${it.albumId}'] ?? -1) < it.updatedAt)
                  .toList(),
        };
        await _writeDeviceShelves(shelves);
        await _writeDeviceShelfItemsMap(nextItemsMap);
      } catch (_) {}

      // Optional credential-free LWW sync for plugin subscriptions & multi-source library.
      unawaited(
        PluginLanSyncHub.instance.syncWithPeer(
          serverUrl: state.settings.serverUrl,
          panelToken: state.settings.panelToken,
        ),
      );
    } catch (_) {}
  }

  Future<void> addBlockedTag(String tag) async {
    final clean = tag.trim();
    if (clean.isEmpty) return;
    final exists = state.settings.blockedTags.any((t) => t.toLowerCase() == clean.toLowerCase());
    if (exists) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kBlockedTagsUpdatedAt, DateTime.now().millisecondsSinceEpoch);
    final nextTags = [...state.settings.blockedTags, clean];
    await updateSettings(state.settings.copyWith(blockedTags: nextTags));
  }

  Future<void> removeBlockedTag(String tag) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kBlockedTagsUpdatedAt, DateTime.now().millisecondsSinceEpoch);
    final nextTags = state.settings.blockedTags.where((t) => t != tag).toList();
    await updateSettings(state.settings.copyWith(blockedTags: nextTags));
  }

  Future<void> updateBlockedTag(String oldRule, String newRule) async {
    final cleanNew = newRule.trim();
    if (cleanNew.isEmpty) {
      await removeBlockedTag(oldRule);
      return;
    }
    if (oldRule == cleanNew) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kBlockedTagsUpdatedAt, DateTime.now().millisecondsSinceEpoch);
    final current = state.settings.blockedTags;
    final hasDuplicate = current.any(
      (t) => t != oldRule && t.toLowerCase() == cleanNew.toLowerCase(),
    );
    final nextTags = <String>[];
    var replaced = false;
    for (final t in current) {
      if (t == oldRule) {
        if (!hasDuplicate && !replaced) {
          nextTags.add(cleanNew);
          replaced = true;
        }
      } else {
        nextTags.add(t);
      }
    }
    if (!replaced && !hasDuplicate) {
      nextTags.add(cleanNew);
    }
    await updateSettings(state.settings.copyWith(blockedTags: nextTags));
  }

  Future<void> clearBlockedTags() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kBlockedTagsUpdatedAt, DateTime.now().millisecondsSinceEpoch);
    await updateSettings(state.settings.copyWith(blockedTags: const []));
  }

  Future<void> addCommentBlockedKeyword(String keyword) async {
    final clean = normalizeHalfWidth(keyword);
    if (clean.isEmpty) return;
    final lower = clean.toLowerCase();
    final exists = state.settings.commentBlockedKeywords
        .any((k) => normalizeHalfWidth(k).toLowerCase() == lower);
    if (exists) return;
    final next = [...state.settings.commentBlockedKeywords, clean];
    await updateSettings(state.settings.copyWith(commentBlockedKeywords: next));
  }

  Future<void> removeCommentBlockedKeyword(String keyword) async {
    final targetLower = normalizeHalfWidth(keyword).toLowerCase();
    final next = state.settings.commentBlockedKeywords
        .where(
          (k) =>
              k != keyword &&
              normalizeHalfWidth(k).toLowerCase() != targetLower,
        )
        .toList();
    await updateSettings(state.settings.copyWith(commentBlockedKeywords: next));
  }

  Future<void> clearCommentBlockedKeywords() async {
    await updateSettings(
      state.settings.copyWith(commentBlockedKeywords: const []),
    );
  }

  void seedResolvedAlbumTags(String albumId, List<String> tags) {
    final aid = albumId.trim();
    if (aid.isEmpty) return;
    _resolvedTagsCache[aid] = tags;
    if (tags.isEmpty) {
      _attemptedEmptyTagIds.add(aid);
    } else {
      _attemptedEmptyTagIds.remove(aid);
    }
  }

  List<ComicSummary> hydrateComicsWithCachedTags(List<ComicSummary> albums) {
    if (albums.isEmpty) return albums;
    var changed = false;
    final next = <ComicSummary>[];
    for (final a in albums) {
      if (a.tags.isNotEmpty) {
        seedResolvedAlbumTags(a.albumId, a.tags);
        next.add(a);
        continue;
      }
      final cached = _resolvedTagsCache[a.albumId];
      if (cached != null && cached.isNotEmpty) {
        changed = true;
        next.add(a.copyWith(tags: cached));
      } else {
        next.add(a);
      }
    }
    return changed ? next : albums;
  }

  Future<void> enrichAlbumTagsIfNeeded(
    List<ComicSummary> albums, {
    Map<String, dynamic>? htmlHint,
    int maxBatch = 40,
  }) async {
    if (!state.settings.enrichBlockedTags || albums.isEmpty) return;
    final rules = compileBlockRules(state.settings.blockedTags);
    final needsTagMatching = rules.any((r) => r.scope == BlockRuleScope.all || r.scope == BlockRuleScope.tag);
    if (!needsTagMatching) return;

    final missing = <String>[];
    final seen = <String>{};
    for (final a in albums) {
      final aid = a.albumId.trim();
      if (aid.isEmpty || !seen.add(aid)) continue;
      if (a.tags.isNotEmpty) {
        seedResolvedAlbumTags(aid, a.tags);
        continue;
      }
      if (_resolvedTagsCache.containsKey(aid) ||
          _attemptedEmptyTagIds.contains(aid) ||
          _inflightTagIds.contains(aid)) {
        continue;
      }
      missing.add(aid);
      if (missing.length >= maxBatch) break;
    }
    if (missing.isEmpty) return;

    _inflightTagIds.addAll(missing);
    try {
      final map = await activeSource.fetchAlbumTagsBatch(missing, htmlHint: htmlHint);
      var anyUpdated = false;
      for (final aid in missing) {
        final got = map[aid];
        if (got != null) {
          seedResolvedAlbumTags(aid, got);
          anyUpdated = true;
        }
      }
      if (anyUpdated && mounted) {
        state = state.copyWith(resolvedTagsVersion: state.resolvedTagsVersion + 1);
      }
    } catch (_) {
      // 静默降级
    } finally {
      _inflightTagIds.removeAll(missing);
    }
  }

  Future<void> addLocalFavoriteTag(String tag) async {
    final clean = tag.trim();
    if (clean.isEmpty) return;
    final exists = state.settings.localFavoriteTags.any((t) => t.trim().toLowerCase() == clean.toLowerCase());
    if (exists) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kLocalFavoriteTagsUpdatedAt, DateTime.now().millisecondsSinceEpoch);
    final nextTags = [...state.settings.localFavoriteTags, clean];
    await updateSettings(state.settings.copyWith(localFavoriteTags: nextTags));
  }

  Future<void> removeLocalFavoriteTag(String tag) async {
    final clean = tag.trim().toLowerCase();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kLocalFavoriteTagsUpdatedAt, DateTime.now().millisecondsSinceEpoch);
    final nextTags = state.settings.localFavoriteTags.where((t) => t.trim().toLowerCase() != clean).toList();
    await updateSettings(state.settings.copyWith(localFavoriteTags: nextTags));
  }

  void _refreshInMemoryLanCoverUrls() {
    final lan = _getLanSource();
    String resolveIfLanPath(String url) {
      final clean = sanitizePersistCoverUrl(url);
      if (clean.startsWith('/api/v2/media/') || clean.startsWith('/api/v2/library/')) {
        return lan.resolveMediaUrl(clean);
      }
      return url;
    }

    final nextHist = state.history
        .map((h) => HistoryRecord(
              albumId: h.albumId,
              photoId: h.photoId,
              source: h.source,
              title: h.title,
              chapterTitle: h.chapterTitle,
              coverUrl: resolveIfLanPath(h.coverUrl),
              pageIndex: h.pageIndex,
              totalPages: h.totalPages,
              updatedAt: h.updatedAt,
              deleted: h.deleted,
              fromJmlis: h.fromJmlis,
              localFormat: h.localFormat,
            ))
        .toList();
    final nextBm = state.bookmarks
        .map((b) => BookmarkRecord(
              bookmarkId: b.bookmarkId,
              albumId: b.albumId,
              photoId: b.photoId,
              source: b.source,
              title: b.title,
              chapterTitle: b.chapterTitle,
              coverUrl: resolveIfLanPath(b.coverUrl),
              pageIndex: b.pageIndex,
              note: b.note,
              createdAt: b.createdAt,
              updatedAt: b.updatedAt,
              deleted: b.deleted,
            ))
        .toList();
    final nextTracked = state.tracked
        .map((t) => t.copyWith(
              coverUrl: t.coverUrl.isNotEmpty
                  ? resolveIfLanPath(t.coverUrl)
                  : lan.resolveMediaUrl('/api/v2/media/cover/${t.albumId}'),
            ))
        .toList();
    state = state.copyWith(
      history: nextHist,
      bookmarks: nextBm,
      tracked: nextTracked,
    );
  }

  Future<void> _persistTracked(List<TrackedComicRecord> list) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kTracked, jsonEncode(list.map((e) => e.toJson()).toList()));
  }

  Future<bool> toggleTracked(ComicDetail detail) async {
    final exists = state.tracked.any((t) => t.albumId == detail.albumId);
    if (exists) {
      await untrackComic(detail.albumId);
      return false;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final eps = detail.episodes;
    final record = TrackedComicRecord(
      albumId: detail.albumId,
      title: detail.title,
      coverUrl: detail.coverUrl,
      knownChapterCount: math.max(1, eps.length),
      latestPhotoId: eps.isNotEmpty ? eps.last.photoId : detail.albumId,
      hasUpdate: false,
      lastCheckedAt: now,
      updatedAt: now,
    );
    final trackedTombs = await _readTombstoneList<TrackedComicRecord>(
      _kTrackedTombstones,
      TrackedComicRecord.fromJson,
    );
    if (trackedTombs.any((t) => t.albumId == detail.albumId)) {
      await _writeTombstoneList(
        _kTrackedTombstones,
        trackedTombs.where((t) => t.albumId != detail.albumId).toList(),
        (e) => e.toJson(),
      );
    }
    TrackedComicRecord saved = record;
    if (state.hasLanSync) {
      try {
        saved = await lanSource.trackComic(record);
      } catch (_) {
        if (!state.lanSyncOnly) rethrow;
      }
    }
    final next = [saved, ...state.tracked.where((t) => t.albumId != detail.albumId)];
    state = state.copyWith(tracked: next);
    await _persistTracked(next);
    return true;
  }

  Future<void> untrackComic(String albumId) async {
    final existing = state.tracked.where((t) => t.albumId == albumId).toList();
    final now = DateTime.now().millisecondsSinceEpoch;
    final next = state.tracked.where((t) => t.albumId != albumId).toList();
    state = state.copyWith(tracked: next);
    await _persistTracked(next);
    if (state.hasLanSync) {
      try {
        await lanSource.untrackComic(albumId);
        return;
      } catch (_) {}
    }
    final tombs = await _readTombstoneList<TrackedComicRecord>(
      _kTrackedTombstones,
      TrackedComicRecord.fromJson,
    );
    tombs.removeWhere((t) => t.albumId == albumId);
    tombs.add(
      TrackedComicRecord(
        albumId: albumId,
        title: existing.isNotEmpty ? existing.first.title : '',
        coverUrl: existing.isNotEmpty ? existing.first.coverUrl : '',
        knownChapterCount: existing.isNotEmpty ? existing.first.knownChapterCount : 1,
        latestPhotoId: existing.isNotEmpty ? existing.first.latestPhotoId : '',
        updatedAt: now,
        deleted: true,
      ),
    );
    await _writeTombstoneList(_kTrackedTombstones, tombs, (e) => e.toJson());
  }

  Future<void> ackTrackedUpdate(String albumId, {int? knownChapterCount, String? latestPhotoId}) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (state.hasLanSync) {
      try {
        final updated = await lanSource.ackTrackedUpdate(
          albumId,
          knownChapterCount: knownChapterCount,
          latestPhotoId: latestPhotoId,
        );
        final next = state.tracked.map((t) => t.albumId == albumId ? updated : t).toList();
        state = state.copyWith(tracked: next);
        await _persistTracked(next);
        return;
      } catch (_) {
        if (!state.lanSyncOnly) rethrow;
      }
    }
    final next = state.tracked.map((t) {
      if (t.albumId != albumId) return t;
      return t.copyWith(
        hasUpdate: false,
        knownChapterCount: knownChapterCount ?? (t.remoteChapterCount > 0 ? t.remoteChapterCount : t.knownChapterCount),
        latestPhotoId: latestPhotoId ?? t.latestPhotoId,
        updatedAt: now,
      );
    }).toList();
    state = state.copyWith(tracked: next);
    await _persistTracked(next);
  }

  Future<({int checked, int updates})> checkTrackedUpdates({String? albumId}) async {
    if (state.isFullLanConnected) {
      final res = await lanSource.checkTrackedUpdates(albumId: albumId);
      final merged = albumId == null
          ? res.items
          : state.tracked.map((t) {
              for (final u in res.items) {
                if (u.albumId == t.albumId) return u;
              }
              return t;
            }).toList();
      state = state.copyWith(tracked: merged);
      await _persistTracked(merged);
      return (checked: res.checked, updates: res.updates);
    }

    final targets = albumId == null
        ? state.tracked
        : state.tracked.where((t) => t.albumId == albumId).toList();
    var checked = 0;
    var updates = 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    final updatedById = <String, TrackedComicRecord>{};
    for (final item in targets) {
      try {
        final detail = await activeSource.getAlbumDetail(item.albumId);
        final eps = detail.episodes;
        final latestCount = math.max(1, eps.length);
        final latestPid = eps.isNotEmpty ? eps.last.photoId : item.albumId;
        final hasUpd = item.hasUpdate ||
            latestCount > item.knownChapterCount ||
            (item.latestPhotoId.isNotEmpty && latestPid != item.latestPhotoId);
        if (hasUpd) updates++;
        checked++;
        updatedById[item.albumId] = item.copyWith(
          title: detail.title.isNotEmpty ? detail.title : item.title,
          coverUrl: detail.coverUrl.isNotEmpty ? detail.coverUrl : item.coverUrl,
          knownChapterCount: hasUpd ? item.knownChapterCount : latestCount,
          latestPhotoId: latestPid,
          hasUpdate: hasUpd,
          lastCheckedAt: now,
          updatedAt: now,
          remoteChapterCount: latestCount,
        );
      } catch (_) {}
    }
    if (updatedById.isNotEmpty) {
      final next = state.tracked.map((t) => updatedById[t.albumId] ?? t).toList();
      next.sort((a, b) {
        if (a.hasUpdate != b.hasUpdate) return a.hasUpdate ? -1 : 1;
        return b.updatedAt.compareTo(a.updatedAt);
      });
      state = state.copyWith(tracked: next);
      await _persistTracked(next);
      if (state.hasLanSync) {
        unawaited(lanSource.mergeTracked(next).catchError((_) => next));
      }
    }
    return (checked: checked, updates: updates);
  }

  Future<int> importCloudTrackingToLocal() async {
    if (state.isFullLanConnected) {
      final res = await lanSource.importCloudTracked();
      state = state.copyWith(tracked: res.items);
      await _persistTracked(res.items);
      return res.imported;
    }

    final existingIds = state.tracked.map((e) => e.albumId).toSet();
    final now = DateTime.now().millisecondsSinceEpoch;
    final added = <TrackedComicRecord>[];
    final seen = <String>{};
    var totalCloud = 0;

    for (var p = 1; p <= 5; p++) {
      final res = await directSource.getCloudTrackingList(page: p);
      totalCloud = math.max(totalCloud, res.total);
      if (res.items.isEmpty) break;
      for (final item in res.items) {
        if (!seen.add(item.albumId)) continue;
        if (!existingIds.contains(item.albumId)) {
          added.add(TrackedComicRecord(
            albumId: item.albumId,
            title: item.title,
            coverUrl: item.coverUrl,
            knownChapterCount: 1,
            latestPhotoId: '',
            hasUpdate: false,
            lastCheckedAt: now,
            updatedAt: now,
          ));
          existingIds.add(item.albumId);
        }
      }
      if (seen.length >= totalCloud) break;
    }

    if (added.isNotEmpty) {
      final importedIds = added.map((e) => e.albumId).toSet();
      final tombs = await _readTombstoneList<TrackedComicRecord>(
        _kTrackedTombstones,
        TrackedComicRecord.fromJson,
      );
      if (tombs.any((t) => importedIds.contains(t.albumId))) {
        await _writeTombstoneList(
          _kTrackedTombstones,
          tombs.where((t) => !importedIds.contains(t.albumId)).toList(),
          (e) => e.toJson(),
        );
      }
      final next = [...added, ...state.tracked];
      state = state.copyWith(tracked: next);
      await _persistTracked(next);
      if (state.hasLanSync) {
        unawaited(lanSource.mergeTracked(next).catchError((_) => next));
      }
    }
    return added.length;
  }

  Future<String> getDefaultOfflineDownloadDir() async {
    final cached = _defaultOfflineRootPath;
    if (cached != null && cached.isNotEmpty) {
      return cached;
    }
    final dir = await getApplicationDocumentsDirectory();
    final path = normalizeOfflineStoragePath('${dir.path}${Platform.pathSeparator}offline');
    _defaultOfflineRootPath = path;
    return path;
  }

  Future<String> getEffectiveOfflineDownloadDir() async {
    if (mounted) {
      final custom = normalizeOfflineStoragePath(state.settings.offlineDownloadDir);
      _cachedCustomOfflineDownloadDir = custom;
      if (custom.isNotEmpty) {
        return custom;
      }
    } else if (_cachedCustomOfflineDownloadDir.isNotEmpty) {
      return _cachedCustomOfflineDownloadDir;
    }
    return getDefaultOfflineDownloadDir();
  }

  Future<Directory> _offlineRootDir() async {
    return Directory(await getEffectiveOfflineDownloadDir());
  }

  bool get hasActiveOfflineDownloads =>
      _offlineWorkerRunning ||
      state.offlineTasks.any(
        (t) => t.status == OfflineTaskStatus.running || t.status == OfflineTaskStatus.queued,
      );

  Future<bool> currentOfflineDirHasContent() async {
    return hasOfflineStorageContent(await _offlineRootDir());
  }

  Future<OfflineMigrationResult> configureOfflineDownloadDir({
    required String targetPath,
    required bool migrateExisting,
  }) async {
    return _runOfflineIo(() async {
      if (hasActiveOfflineDownloads) {
        throw const OfflineDirChangeException(
          'active_downloads',
          '当前有正在进行的下载任务，请先暂停或等待完成后再更改目录',
        );
      }

      final oldRoot = await getEffectiveOfflineDownloadDir();
      final isResetToDefault = targetPath.trim().isEmpty;
      final newRoot = isResetToDefault
          ? await getDefaultOfflineDownloadDir()
          : normalizeOfflineStoragePath(targetPath);

      if (newRoot.isEmpty) {
        throw const OfflineDirChangeException(
          'invalid_target',
          '所选目录不可写或无法访问，请更换其他路径',
        );
      }

      if (isSameStoragePath(oldRoot, newRoot)) {
        if (isResetToDefault && state.settings.offlineDownloadDir.isNotEmpty) {
          await updateSettings(state.settings.copyWith(offlineDownloadDir: ''));
        }
        return OfflineMigrationResult(
          movedFiles: 0,
          movedBytes: 0,
          targetPath: newRoot,
        );
      }

      if (migrateExisting &&
          (isNestedStoragePath(oldRoot, newRoot) || isNestedStoragePath(newRoot, oldRoot))) {
        throw const OfflineDirChangeException(
          'nested_path',
          '目标目录不能与当前目录互为父子目录，请选择其他位置',
        );
      }

      try {
        await validateOfflineStorageTarget(newRoot);
      } catch (e) {
        throw OfflineDirChangeException(
          'invalid_target',
          '所选目录不可写或无法访问：$e',
        );
      }

      final persistedValue = isResetToDefault ? '' : newRoot;
      if (migrateExisting && await hasOfflineStorageContent(Directory(oldRoot))) {
        final result = await Isolate.run(
          () => migrateOfflineStorageSync(
            OfflineMigrationArgs(
              sourceRoot: oldRoot,
              targetRoot: newRoot,
            ),
          ),
        );
        await updateSettings(state.settings.copyWith(offlineDownloadDir: persistedValue));
        await refreshOfflineState(normalizeInterruptedTasks: false);
        return result;
      }

      await updateSettings(state.settings.copyWith(offlineDownloadDir: persistedValue));
      await refreshOfflineState(normalizeInterruptedTasks: false);
      return OfflineMigrationResult(
        movedFiles: 0,
        movedBytes: 0,
        targetPath: newRoot,
      );
    });
  }

  Future<bool> openOfflineDownloadDir() async {
    try {
      final dir = await _offlineRootDir();
      await dir.create(recursive: true);
      if (Platform.isWindows) {
        await Process.start(
          'explorer.exe',
          [dir.path.replaceAll('/', r'\')],
          mode: ProcessStartMode.detached,
        );
        return true;
      }
      if (Platform.isMacOS) {
        await Process.start('open', [dir.path], mode: ProcessStartMode.detached);
        return true;
      }
      if (Platform.isLinux) {
        await Process.start('xdg-open', [dir.path], mode: ProcessStartMode.detached);
        return true;
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  static const int maxCustomHiddenCoverBytes = 20 * 1024 * 1024;
  static const List<String> _allowedHiddenCoverExts = [
    '.png',
    '.jpg',
    '.jpeg',
    '.webp',
    '.gif',
    '.bmp',
  ];

  Future<Directory> _customHiddenCoverDir() async {
    final support = await getApplicationSupportDirectory();
    return Directory('${support.path}${Platform.pathSeparator}custom_hidden_cover');
  }

  Future<String> setCustomHiddenCover(String sourcePath) async {
    final cleanSrc = sourcePath.trim();
    if (cleanSrc.isEmpty) {
      throw const FormatException('Empty cover path');
    }
    final srcFile = File(cleanSrc);
    if (!await srcFile.exists()) {
      throw FileSystemException('Selected cover file does not exist', cleanSrc);
    }
    final length = await srcFile.length();
    if (length <= 0 || length > maxCustomHiddenCoverBytes) {
      throw const FormatException('Invalid cover image size');
    }

    final lowerName = cleanSrc.toLowerCase();
    var ext = '.png';
    for (final candidate in _allowedHiddenCoverExts) {
      if (lowerName.endsWith(candidate)) {
        ext = candidate;
        break;
      }
    }

    final dir = await _customHiddenCoverDir();
    await dir.create(recursive: true);
    final destFile = File(
      '${dir.path}${Platform.pathSeparator}cover_${DateTime.now().millisecondsSinceEpoch}$ext',
    );
    await srcFile.copy(destFile.path);

    final prevPath = state.settings.customHiddenCoverPath.trim();
    if (prevPath.isNotEmpty) {
      try {
        PaintingBinding.instance.imageCache.evict(FileImage(File(prevPath)));
      } catch (_) {}
    }

    await updateSettings(state.settings.copyWith(customHiddenCoverPath: destFile.path));

    try {
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        final name = entity.path.split(Platform.pathSeparator).last.split('/').last;
        if (name.startsWith('cover_') && entity.path != destFile.path) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}

    return destFile.path;
  }

  Future<void> clearCustomHiddenCover() async {
    final prevPath = state.settings.customHiddenCoverPath.trim();
    if (prevPath.isNotEmpty) {
      try {
        PaintingBinding.instance.imageCache.evict(FileImage(File(prevPath)));
      } catch (_) {}
    }
    await updateSettings(state.settings.copyWith(customHiddenCoverPath: ''));
    try {
      final dir = await _customHiddenCoverDir();
      if (await dir.exists()) {
        await for (final entity in dir.list()) {
          if (entity is! File) continue;
          final name = entity.path.split(Platform.pathSeparator).last.split('/').last;
          if (name.startsWith('cover_')) {
            try {
              await entity.delete();
            } catch (_) {}
          }
        }
      }
    } catch (_) {}
  }

  Future<File?> getCachedPageFile(String photoId, int index) async {
    final root = await _offlineRootDir();
    final basePath = '${root.path}/$photoId/$index';
    for (final ext in supportedOfflineImageExtensions) {
      final file = File('$basePath$ext');
      if (await file.exists()) return file;
    }
    return null;
  }

  /// Lists all cached offline page paths for [photoId] in a single directory scan,
  /// returning an empty map immediately if the chapter directory does not exist.
  Future<Map<int, String>> listCachedChapterPagePaths(String photoId) async {
    if (photoId.isEmpty) return const <int, String>{};
    final root = await _offlineRootDir();
    final chapterDir = Directory('${root.path}/$photoId');
    if (!await chapterDir.exists()) {
      return const <int, String>{};
    }
    final result = <int, String>{};
    try {
      await for (final entity in chapterDir.list(followLinks: false)) {
        if (entity is! File) continue;
        final idx = parseOfflinePageIndexFromPath(entity.path);
        if (idx == null || idx <= 0) continue;
        result.putIfAbsent(idx, () => entity.path);
      }
    } catch (_) {}
    return result;
  }

  Future<File> _offlineIndexFile() async {
    final root = await _offlineRootDir();
    return File('${root.path}/index.json');
  }

  Future<File> _offlineFoldersFile() async {
    final root = await _offlineRootDir();
    return File('${root.path}/folders.json');
  }

  Future<File> _offlineAlbumsFile() async {
    final root = await _offlineRootDir();
    return File('${root.path}/albums.json');
  }

  Future<File> _offlineTasksFile() async {
    final root = await _offlineRootDir();
    return File('${root.path}/tasks.json');
  }

  Future<Map<String, OfflineChapterMeta>> _readOfflineIndex() async {
    final file = await _offlineIndexFile();
    if (!await file.exists()) return {};
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return {};
      final out = <String, OfflineChapterMeta>{};
      decoded.forEach((k, v) {
        if (v is Map) {
          out['$k'] = OfflineChapterMeta.fromJson(Map<String, dynamic>.from(v));
        }
      });
      return out;
    } catch (_) {
      return {};
    }
  }

  Future<void> _writeOfflineIndex(Map<String, OfflineChapterMeta> index, {bool bumpEpoch = true}) async {
    if (bumpEpoch) _offlineMutationEpoch++;
    final file = await _offlineIndexFile();
    final map = <String, dynamic>{};
    index.forEach((k, v) => map[k] = v.toJson());
    await _atomicWriteText(file, jsonEncode(map));
  }

  Future<List<OfflineFolderModel>> _readOfflineFolders() async {
    final file = await _offlineFoldersFile();
    if (!await file.exists()) return const [];
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map>()
          .map((e) => OfflineFolderModel.fromJson(Map<String, dynamic>.from(e)))
          .where((f) => f.folderId.isNotEmpty && f.name.isNotEmpty)
          .toList()
        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    } catch (_) {
      return const [];
    }
  }

  Future<void> _writeOfflineFolders(List<OfflineFolderModel> folders, {bool bumpEpoch = true}) async {
    if (bumpEpoch) _offlineMutationEpoch++;
    final file = await _offlineFoldersFile();
    await _atomicWriteText(file, jsonEncode(folders.map((f) => f.toJson()).toList()));
  }

  Future<Map<String, OfflineAlbumMeta>> _readOfflineAlbums() async {
    final file = await _offlineAlbumsFile();
    if (!await file.exists()) return {};
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return {};
      final out = <String, OfflineAlbumMeta>{};
      decoded.forEach((k, v) {
        if (v is Map) {
          out['$k'] = OfflineAlbumMeta.fromJson(Map<String, dynamic>.from(v));
        }
      });
      return out;
    } catch (_) {
      return {};
    }
  }

  Future<void> _writeOfflineAlbums(Map<String, OfflineAlbumMeta> albums, {bool bumpEpoch = true}) async {
    if (bumpEpoch) _offlineMutationEpoch++;
    final file = await _offlineAlbumsFile();
    final map = <String, dynamic>{};
    albums.forEach((k, v) => map[k] = v.toJson());
    await _atomicWriteText(file, jsonEncode(map));
  }

  Future<List<OfflineDownloadTask>> _readOfflineTasks() async {
    final file = await _offlineTasksFile();
    if (!await file.exists()) return const [];
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map>()
          .map((e) => OfflineDownloadTask.fromJson(Map<String, dynamic>.from(e)))
          .where((t) => t.taskId.isNotEmpty && t.photoId.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> _writeOfflineTasks(List<OfflineDownloadTask> tasks, {bool force = true, bool bumpEpoch = true}) async {
    final now = DateTime.now();
    if (!force && now.difference(_lastTaskPersistAt).inMilliseconds < 1200) {
      return;
    }
    if (bumpEpoch) _offlineMutationEpoch++;
    _lastTaskPersistAt = now;
    final file = await _offlineTasksFile();
    await _atomicWriteText(file, jsonEncode(tasks.map((t) => t.toJson()).toList()));
  }

  Future<List<OfflineChapterMeta>> listOfflineChapters({List<OfflineDownloadTask>? tasks}) async {
    final offlineDir = await _offlineRootDir();
    if (!await offlineDir.exists()) return const [];
    final idxMap = await _readOfflineIndex();
    final activeTasks = tasks ?? state.offlineTasks;
    final incompletePhotoIds = activeTasks
        .where((t) => t.status.isIncomplete || t.status == OfflineTaskStatus.cancelled)
        .map((t) => t.photoId)
        .toSet();
    final out = <OfflineChapterMeta>[];
    await for (final entity in offlineDir.list()) {
      if (entity is Directory) {
        final name = entity.path.split(Platform.pathSeparator).last;
        if (name == 'covers' || name.startsWith('.')) continue;
        final meta = idxMap[name];
        // 未写入 index.json 且仍处于未完成任务中的临时目录，不作为已完成章节展示
        if (meta == null && incompletePhotoIds.contains(name)) {
          continue;
        }
        if (meta != null && meta.mediaType == OfflineMediaType.novel) {
          final manifest = await OfflineNovelStore.readManifest(entity);
          if (manifest != null && manifest.chapters.isNotEmpty) {
            final bytes = meta.fileSizeBytes > 0
                ? meta.fileSizeBytes
                : await OfflineNovelStore.computeDirectoryBytes(entity);
            out.add(
              meta.copyWith(
                photoId: name,
                pageCount: manifest.chapters.length,
                fileSizeBytes: bytes,
                contentFileName: meta.contentFileName.isNotEmpty
                    ? meta.contentFileName
                    : 'manifest.json',
              ),
            );
          }
          continue;
        }
        if (meta != null && meta.mediaType == OfflineMediaType.video) {
          final fileName = meta.contentFileName.isNotEmpty ? meta.contentFileName : 'video.mp4';
          final videoFile = File('${entity.path}${Platform.pathSeparator}$fileName');
          if (await videoFile.exists()) {
            final len = await videoFile.length();
            if (len > 0) {
              out.add(
                meta.copyWith(
                  photoId: name,
                  pageCount: 1,
                  fileSizeBytes: len,
                  contentFileName: fileName,
                ),
              );
            }
          }
          continue;
        }
        final files = await entity.list().where((e) => e is File && isSupportedOfflineImageName(e.path)).length;
        if (files > 0) {
          out.add(
            meta != null
                ? meta.copyWith(photoId: name, pageCount: files)
                : OfflineChapterMeta(
                    albumId: name,
                    albumTitle: '离线章节 $name',
                    photoId: name,
                    chapterTitle: '章节 $name',
                    pageCount: files,
                    cachedAt: 0,
                  ),
          );
        }
      }
    }
    out.sort((a, b) => b.cachedAt.compareTo(a.cachedAt));
    return out;
  }

  Future<void> refreshOfflineState({bool normalizeInterruptedTasks = false}) async {
    var shouldNormalize = normalizeInterruptedTasks;
    for (var attempt = 0; attempt < 2; attempt++) {
      if (!mounted) return;
      final startEpoch = _offlineMutationEpoch;
      final startFoldersRef = state.offlineFolders;
      final startTasksRef = state.offlineTasks;

      final folders = await _readOfflineFolders();
      if (!mounted) return;
      final albumMetas = await _readOfflineAlbums();
      if (!mounted) return;
      var tasks = await _readOfflineTasks();
      if (!mounted) return;
      if (shouldNormalize) {
        shouldNormalize = false;
        tasks = await _runOfflineIo(() async {
          if (!mounted) return tasks;
          final latest = await _readOfflineTasks();
          var changed = false;
          final normalized = latest.map((t) {
            if (t.status == OfflineTaskStatus.running || t.status == OfflineTaskStatus.queued) {
              changed = true;
              return t.copyWith(
                status: OfflineTaskStatus.paused,
                clearError: true,
                updatedAt: DateTime.now().millisecondsSinceEpoch,
              );
            }
            return t;
          }).toList();
          if (changed) {
            await _writeOfflineTasks(normalized, force: true, bumpEpoch: false);
          }
          return normalized;
        });
      }
      final chapters = await listOfflineChapters(tasks: tasks);
      if (!mounted) return;
      final groups = buildOfflineAlbumGroups(
        chapters: chapters,
        albumMetas: albumMetas,
        tasks: tasks,
        validFolderIds: folders.map((f) => f.folderId).toSet(),
      );
      final resolvedGroups = await _resolveOfflineGroupsWithCoverRecovery(groups);
      if (!mounted) return;
      final mutated = _offlineMutationEpoch != startEpoch ||
          !identical(state.offlineFolders, startFoldersRef) ||
          !identical(state.offlineTasks, startTasksRef);
      if (mutated && attempt == 0) {
        continue;
      }
      final finalFolders =
          !identical(state.offlineFolders, startFoldersRef) ? state.offlineFolders : folders;
      final finalTasks =
          !identical(state.offlineTasks, startTasksRef) ? state.offlineTasks : tasks;
      state = state.copyWith(
        offlineFolders: finalFolders,
        offlineTasks: finalTasks,
        offlineAlbums: resolvedGroups,
        offlineReady: true,
      );
      _scheduleMissingPluginCoverBackfills(resolvedGroups);
      return;
    }
  }

  Future<void> _rebuildGroupsFromCurrentTasks() async {
    if (!mounted) return;
    final folders = state.offlineFolders;
    final albumMetas = await _readOfflineAlbums();
    if (!mounted) return;
    final chapters = await listOfflineChapters(tasks: state.offlineTasks);
    if (!mounted) return;
    final groups = buildOfflineAlbumGroups(
      chapters: chapters,
      albumMetas: albumMetas,
      tasks: state.offlineTasks,
      validFolderIds: folders.map((f) => f.folderId).toSet(),
    );
    final resolvedGroups = await _resolveOfflineGroupsWithCoverRecovery(groups);
    if (!mounted) return;
    state = state.copyWith(offlineAlbums: resolvedGroups);
    _scheduleMissingPluginCoverBackfills(resolvedGroups);
  }

  Future<String> _ensureLocalCover(String albumId, String coverUrl, List<String> fallbacks) async {
    final root = await _offlineRootDir();
    final coverFile = File('${root.path}/covers/$albumId.jpg');
    if (await coverFile.exists() && await coverFile.length() > 0) {
      return coverFile.path;
    }
    final candidates = [
      if (coverUrl.isNotEmpty) coverUrl,
      ...fallbacks.where((u) => u.isNotEmpty),
    ];
    if (candidates.isEmpty) return '';
    final headers = <String, String>{};
    if (state.hasLanSync && state.settings.panelToken.isNotEmpty) {
      headers['X-Panel-Token'] = state.settings.panelToken;
    }
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 6),
        receiveTimeout: const Duration(seconds: 12),
      ),
    );
    try {
      for (final url in candidates) {
        try {
          final resp = await dio.get<List<int>>(
            url,
            options: Options(
              responseType: ResponseType.bytes,
              headers: headers.isEmpty ? null : headers,
            ),
          );
          final data = resp.data;
          if (data != null && data.isNotEmpty) {
            await coverFile.parent.create(recursive: true);
            await coverFile.writeAsBytes(data);
            return coverFile.path;
          }
        } catch (_) {}
      }
    } finally {
      dio.close(force: true);
    }
    return '';
  }

  Future<List<ChapterImageItem>> listOfflineChapterImages(String photoId) async {
    final root = await _offlineRootDir();
    final chapterDir = Directory('${root.path}/$photoId');
    if (!await chapterDir.exists()) return const [];
    final files = await chapterDir
        .list()
        .where((e) => e is File && isSupportedOfflineImageName(e.path))
        .cast<File>()
        .toList();
    final pathByIndex = <int, String>{};
    for (final f in files) {
      final idx = parseOfflinePageIndexFromPath(f.path);
      if (idx != null) {
        pathByIndex.putIfAbsent(idx, () => f.path);
      }
    }
    final sorted = pathByIndex.keys.toList()..sort();
    return sorted
        .map(
          (i) => ChapterImageItem(
            index: i,
            url: 'offline://$photoId/$i',
            scrambleId: 0,
            localPath: pathByIndex[i],
          ),
        )
        .toList();
  }

  Future<List<ComicEpisode>> getOfflineEpisodes(String albumId) async {
    for (final g in state.offlineAlbums) {
      if (g.albumId == albumId && g.chapters.isNotEmpty) {
        return g.chapters
            .asMap()
            .entries
            .map(
              (e) => ComicEpisode(
                photoId: e.value.photoId,
                index: e.value.chapterIndex > 0 ? e.value.chapterIndex : e.key + 1,
                name: e.value.chapterTitle,
              ),
            )
            .toList();
      }
    }
    final idxMap = await _readOfflineIndex();
    final matched = idxMap.values.where((c) => c.albumId == albumId).toList()
      ..sort((a, b) => a.chapterIndex.compareTo(b.chapterIndex));
    return matched
        .asMap()
        .entries
        .map(
          (e) => ComicEpisode(
            photoId: e.value.photoId,
            index: e.value.chapterIndex > 0 ? e.value.chapterIndex : e.key + 1,
            name: e.value.chapterTitle,
          ),
        )
        .toList();
  }

  Future<void> _deleteOfflineAlbumCoverFiles(Directory root, String albumId) async {
    for (final ext in supportedOfflineImageExtensions) {
      final coverFile = File('${root.path}/covers/$albumId$ext');
      if (await coverFile.exists()) {
        await coverFile.delete();
      }
    }
  }

  Future<ImportArchiveResult> importOfflineArchive({
    required String archivePath,
    required String fileName,
    String folderId = '',
  }) async {
    final root = await _offlineRootDir();
    await root.create(recursive: true);
    final albums = await _readOfflineAlbums();
    final idxMap = await _readOfflineIndex();
    final existingAlbumIds = {
      ...albums.keys,
      for (final g in state.offlineAlbums) g.albumId,
    };
    final existingPhotoIds = {
      ...idxMap.keys,
      for (final g in state.offlineAlbums) ...g.chapters.map((c) => c.photoId),
    };
    final normalizedFolderId =
        folderId.isNotEmpty && state.offlineFolders.any((f) => f.folderId == folderId) ? folderId : '';

    final args = ImportArchiveArgs(
      archivePath: archivePath,
      originalFileName: fileName,
      offlineRootPath: root.path,
      folderId: normalizedFolderId,
      existingAlbumIds: existingAlbumIds,
      existingPhotoIds: existingPhotoIds,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );

    final result = await Isolate.run(() => importZipOrCbzSync(args));

    try {
      await _runOfflineIo(() async {
        final latestAlbums = await _readOfflineAlbums();
        latestAlbums[result.albumId] = OfflineAlbumMeta.fromJson(result.albumMetaJson);
        await _writeOfflineAlbums(latestAlbums);

        final latestIdx = await _readOfflineIndex();
        for (final chMap in result.chaptersJson) {
          final meta = OfflineChapterMeta.fromJson(chMap);
          if (meta.photoId.isNotEmpty) {
            latestIdx[meta.photoId] = meta;
          }
        }
        await _writeOfflineIndex(latestIdx);
      });
    } catch (_) {
      // 写索引失败时回滚已解压的章节目录与封面，避免产生孤儿目录
      for (final chMap in result.chaptersJson) {
        try {
          final pid = '${chMap['photo_id'] ?? chMap['photoId'] ?? ''}';
          if (pid.isNotEmpty) {
            final dir = Directory('${root.path}/$pid');
            if (await dir.exists()) await dir.delete(recursive: true);
          }
        } catch (_) {}
      }
      try {
        await _deleteOfflineAlbumCoverFiles(root, result.albumId);
      } catch (_) {}
      rethrow;
    }
    await refreshOfflineState();
    return result;
  }

  Future<({File file, String fileName})> exportOfflineAlbumToTempArchive({
    required String albumId,
    String format = 'cbz',
  }) async {
    final fmt = format.toLowerCase() == 'zip' ? 'zip' : 'cbz';
    OfflineAlbumGroup? target;
    for (final g in state.offlineAlbums) {
      if (g.albumId == albumId) {
        target = g;
        break;
      }
    }
    if (target == null || target.chapters.isEmpty) {
      throw Exception('暂无可导出的已下载章节');
    }

    final root = await _offlineRootDir();
    final tempDir = await getTemporaryDirectory();
    final safeTitle = sanitizeArchiveSegment(target.title, fallback: 'JM${target.albumId}');
    final outFileName = '$safeTitle.$fmt';
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final outPath = '${tempDir.path}/jmlis_export_${target.albumId}_$nowMs.$fmt';

    final chapterInputs = [
      for (var i = 0; i < target.chapters.length; i++)
        ExportChapterInput(
          photoId: target.chapters[i].photoId,
          chapterTitle: target.chapters[i].chapterTitle,
          chapterIndex: target.chapters[i].chapterIndex > 0 ? target.chapters[i].chapterIndex : i + 1,
          chapterDirPath: '${root.path}/${target.chapters[i].photoId}',
        ),
    ];

    final args = ExportArchiveArgs(
      albumId: target.albumId,
      title: target.title,
      author: target.author,
      format: fmt,
      outputFilePath: outPath,
      chapters: chapterInputs,
      exportedAtMs: nowMs,
    );

    final writtenPath = await Isolate.run(() => exportAlbumArchiveSync(args));
    return (file: File(writtenPath), fileName: outFileName);
  }

  Future<OfflineNovelManifest?> readOfflineNovelManifest(String photoId) async {
    final root = await _offlineRootDir();
    final dir = Directory('${root.path}${Platform.pathSeparator}$photoId');
    return OfflineNovelStore.readManifest(dir);
  }

  Future<NovelChapterContentModel> readOfflineNovelChapter(
    String photoId,
    String fileName, {
    String novelId = '',
  }) async {
    final root = await _offlineRootDir();
    final dir = Directory('${root.path}${Platform.pathSeparator}$photoId');
    return OfflineNovelStore.readChapter(dir, fileName, novelId: novelId);
  }

  Future<File?> resolveOfflineVideoFile(
    String photoId, {
    String contentFileName = 'video.mp4',
  }) async {
    final safePhotoId = photoId.trim();
    if (safePhotoId.isEmpty ||
        safePhotoId.contains('..') ||
        safePhotoId.contains('/') ||
        safePhotoId.contains('\\')) {
      return null;
    }
    final rawName = contentFileName.trim().isNotEmpty ? contentFileName.trim() : 'video.mp4';
    if (rawName.contains('..') || rawName.contains('/') || rawName.contains('\\')) {
      return null;
    }
    final root = await _offlineRootDir();
    final file = File('${root.path}${Platform.pathSeparator}$safePhotoId${Platform.pathSeparator}$rawName');
    if (await file.exists() && await file.length() > 0) {
      return file;
    }
    return null;
  }

  Future<({File file, String fileName})> exportOfflineNovelToTempTxt({
    required String albumId,
  }) async {
    OfflineAlbumGroup? target;
    for (final g in state.offlineAlbums) {
      if (g.albumId == albumId) {
        target = g;
        break;
      }
    }
    if (target == null || target.chapters.isEmpty) {
      throw Exception('暂无可导出的已下载章节');
    }
    final root = await _offlineRootDir();
    final tempDir = await getTemporaryDirectory();
    final safeTitle = sanitizeArchiveSegment(target.title, fallback: target.albumId);
    final outFileName = '$safeTitle.txt';
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final outPath = '${tempDir.path}${Platform.pathSeparator}jmlis_export_${target.albumId}_$nowMs.txt';
    final novelDirPath = '${root.path}${Platform.pathSeparator}${target.chapters.first.photoId}';
    final writtenPath = await Isolate.run(
      () => OfflineNovelStore.exportToTxtSync(novelDirPath, outPath),
    );
    return (file: File(writtenPath), fileName: outFileName);
  }

  Future<void> recordOfflineVideoProgress({
    required String albumId,
    required String episodeId,
    required String title,
    required String coverUrl,
    required int positionSeconds,
    required int durationSeconds,
  }) async {
    if (positionSeconds <= 0) return;
    await recordReading(
      HistoryRecord(
        albumId: albumId,
        photoId: episodeId,
        source: 'offline_video',
        title: title,
        coverUrl: coverUrl,
        pageIndex: positionSeconds,
        totalPages: durationSeconds,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  Future<void> deleteOfflineChapter(String photoId) async {
    final runningFutures = <Future<void>>[];
    var hadQueuedOrMatching = false;
    for (final t in state.offlineTasks) {
      if (t.photoId == photoId) {
        if (t.status == OfflineTaskStatus.running) {
          _offlineCancelIntent[t.taskId] = 'cancel';
          _offlineCancelTokens[t.taskId]?.cancel('chapter deleted');
          final f = _activeOfflineTaskFutures[t.taskId];
          if (f != null) runningFutures.add(f);
        }
        if (t.status == OfflineTaskStatus.queued || t.status == OfflineTaskStatus.running) {
          hadQueuedOrMatching = true;
        }
      }
    }
    if (hadQueuedOrMatching) {
      final pruned = state.offlineTasks
          .where((t) => !(t.photoId == photoId && t.status == OfflineTaskStatus.queued))
          .toList();
      state = state.copyWith(offlineTasks: pruned);
    }
    if (runningFutures.isNotEmpty) {
      await Future.wait(runningFutures.map((f) => f.catchError((_) {})));
    }
    final root = await _offlineRootDir();
    final target = Directory('${root.path}/$photoId');
    if (await target.exists()) {
      await target.delete(recursive: true);
    }
    await _runOfflineIo(() async {
      final remainingTasks = state.offlineTasks
          .where((t) => !(t.photoId == photoId && (t.status == OfflineTaskStatus.queued || t.status == OfflineTaskStatus.cancelled)))
          .toList();
      if (remainingTasks.length != state.offlineTasks.length) {
        state = state.copyWith(offlineTasks: remainingTasks);
        await _writeOfflineTasks(remainingTasks, force: true);
      }
      final idxMap = await _readOfflineIndex();
      final removed = idxMap.remove(photoId);
      if (removed != null) {
        await _writeOfflineIndex(idxMap);
        final stillHasChapter = idxMap.values.any((c) => c.albumId == removed.albumId);
        if (!stillHasChapter && !state.offlineTasks.any((t) => t.albumId == removed.albumId && t.status.isIncomplete)) {
          final albums = await _readOfflineAlbums();
          albums.remove(removed.albumId);
          await _writeOfflineAlbums(albums);
          await _deleteOfflineAlbumCoverFiles(root, removed.albumId);
          _pluginCoverFallbacks.remove(removed.albumId);
          _pluginCoverBackfillAttempted.remove(removed.albumId);
        }
      }
    });
    await refreshOfflineState();
  }

  Future<void> deleteOfflineAlbum(String albumId) async {
    final matchingTasks = state.offlineTasks.where((t) => t.albumId == albumId).toList();
    final runningFutures = <Future<void>>[];
    for (final t in matchingTasks) {
      if (t.status == OfflineTaskStatus.running) {
        _offlineCancelIntent[t.taskId] = 'cancel';
        _offlineCancelTokens[t.taskId]?.cancel('album deleted');
        final f = _activeOfflineTaskFutures[t.taskId];
        if (f != null) runningFutures.add(f);
      }
    }
    // 立即先从队列移除 queued 任务，防止等待 running 退出期间队列工人继续领取该专辑任务
    if (matchingTasks.any((t) => t.status == OfflineTaskStatus.queued)) {
      final pruned = state.offlineTasks
          .where((t) => !(t.albumId == albumId && t.status == OfflineTaskStatus.queued))
          .toList();
      state = state.copyWith(offlineTasks: pruned);
    }
    if (runningFutures.isNotEmpty) {
      await Future.wait(runningFutures.map((f) => f.catchError((_) {})));
    }
    final root = await _offlineRootDir();
    await _runOfflineIo(() async {
      final idxMap = await _readOfflineIndex();
      final photoIdsToDelete = <String>{
        for (final entry in idxMap.entries)
          if (entry.value.albumId == albumId || entry.key == albumId) entry.key,
        for (final t in matchingTasks) t.photoId,
      };
      for (final pid in photoIdsToDelete) {
        final dir = Directory('${root.path}/$pid');
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
        idxMap.remove(pid);
      }
      await _writeOfflineIndex(idxMap);

      final albums = await _readOfflineAlbums();
      albums.remove(albumId);
      await _writeOfflineAlbums(albums);

      await _deleteOfflineAlbumCoverFiles(root, albumId);
      _pluginCoverFallbacks.remove(albumId);
      _pluginCoverBackfillAttempted.remove(albumId);

      final nextTasks = state.offlineTasks.where((t) => t.albumId != albumId).toList();
      state = state.copyWith(offlineTasks: nextTasks);
      await _writeOfflineTasks(nextTasks, force: true);
    });
    await refreshOfflineState();
  }

  Future<OfflineFolderModel> createOfflineFolder(String name) async {
    final clean = name.trim();
    if (clean.isEmpty) throw Exception('文件夹名称不能为空');
    final now = DateTime.now().millisecondsSinceEpoch;
    final folder = OfflineFolderModel(
      folderId: 'offline_folder_$now',
      name: clean,
      updatedAt: now,
    );
    await _runOfflineIo(() async {
      final next = [folder, ...state.offlineFolders];
      await _writeOfflineFolders(next);
      state = state.copyWith(offlineFolders: next);
    });
    await _rebuildGroupsFromCurrentTasks();
    return folder;
  }

  Future<void> renameOfflineFolder(String folderId, String name) async {
    final clean = name.trim();
    if (clean.isEmpty) throw Exception('文件夹名称不能为空');
    final now = DateTime.now().millisecondsSinceEpoch;
    await _runOfflineIo(() async {
      final next = state.offlineFolders
          .map((f) => f.folderId == folderId ? f.copyWith(name: clean, updatedAt: now) : f)
          .toList();
      await _writeOfflineFolders(next);
      state = state.copyWith(offlineFolders: next);
    });
    await _rebuildGroupsFromCurrentTasks();
  }

  Future<void> deleteOfflineFolder(String folderId) async {
    await _runOfflineIo(() async {
      final nextFolders = state.offlineFolders.where((f) => f.folderId != folderId).toList();
      await _writeOfflineFolders(nextFolders);

      final albums = await _readOfflineAlbums();
      var albumsChanged = false;
      albums.updateAll((k, v) {
        if (v.folderId == folderId) {
          albumsChanged = true;
          return v.copyWith(folderId: '');
        }
        return v;
      });
      if (albumsChanged) await _writeOfflineAlbums(albums);

      final idxMap = await _readOfflineIndex();
      var idxChanged = false;
      idxMap.updateAll((k, v) {
        if (v.folderId == folderId) {
          idxChanged = true;
          return v.copyWith(folderId: '');
        }
        return v;
      });
      if (idxChanged) await _writeOfflineIndex(idxMap);

      final nextTasks = state.offlineTasks
          .map((t) => t.folderId == folderId ? t.copyWith(folderId: '') : t)
          .toList();
      await _writeOfflineTasks(nextTasks, force: true);

      state = state.copyWith(offlineFolders: nextFolders, offlineTasks: nextTasks);
    });
    await _rebuildGroupsFromCurrentTasks();
  }

  Future<void> moveOfflineAlbumToFolder(String albumId, String folderId) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _runOfflineIo(() async {
      final albums = await _readOfflineAlbums();
      final existing = albums[albumId];
      if (existing != null) {
        albums[albumId] = existing.copyWith(folderId: folderId, updatedAt: now);
      } else {
        OfflineAlbumGroup? groupMatch;
        for (final g in state.offlineAlbums) {
          if (g.albumId == albumId) {
            groupMatch = g;
            break;
          }
        }
        albums[albumId] = OfflineAlbumMeta(
          albumId: albumId,
          title: groupMatch?.title ?? 'JM$albumId',
          author: groupMatch?.author ?? '',
          coverUrl: groupMatch?.coverUrl ?? '',
          localCoverPath: groupMatch?.localCoverPath ?? '',
          folderId: folderId,
          fromJmlis: groupMatch?.fromJmlis,
          updatedAt: now,
        );
      }
      await _writeOfflineAlbums(albums);

      final idxMap = await _readOfflineIndex();
      var idxChanged = false;
      idxMap.updateAll((k, v) {
        if (v.albumId == albumId) {
          idxChanged = true;
          return v.copyWith(folderId: folderId);
        }
        return v;
      });
      if (idxChanged) await _writeOfflineIndex(idxMap);

      final nextTasks = state.offlineTasks
          .map((t) => t.albumId == albumId ? t.copyWith(folderId: folderId) : t)
          .toList();
      state = state.copyWith(offlineTasks: nextTasks);
      await _writeOfflineTasks(nextTasks, force: true);
    });
    await _rebuildGroupsFromCurrentTasks();
  }

  Future<int> enqueueOfflineEpisodes(
    ComicDetail detail,
    List<ComicEpisode> episodes, {
    String? folderId,
  }) async {
    if (episodes.isEmpty) return 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    final addedCount = await _runOfflineIo(() async {
      final albums = await _readOfflineAlbums();
      final prevAlbum = albums[detail.albumId];
      final resolvedFolder = folderId ?? prevAlbum?.folderId ?? '';

      albums[detail.albumId] = OfflineAlbumMeta(
        albumId: detail.albumId,
        title: detail.title.isNotEmpty ? detail.title : (prevAlbum?.title ?? 'JM${detail.albumId}'),
        author: detail.authors.isNotEmpty ? detail.authors.join(', ') : (prevAlbum?.author ?? ''),
        coverUrl: detail.coverUrl.isNotEmpty ? detail.coverUrl : (prevAlbum?.coverUrl ?? ''),
        localCoverPath: prevAlbum?.localCoverPath ?? '',
        folderId: resolvedFolder,
        fromJmlis: true,
        updatedAt: now,
      );
      await _writeOfflineAlbums(albums);

      final nextTasks = List<OfflineDownloadTask>.from(state.offlineTasks);
      var count = 0;
      for (final ep in episodes) {
        final tid = '${detail.albumId}:${ep.photoId}';
        final existingIdx = nextTasks.indexWhere((t) => t.taskId == tid);
        if (existingIdx >= 0 && nextTasks[existingIdx].status.isActive) {
          continue;
        }
        final newTask = OfflineDownloadTask(
          taskId: tid,
          albumId: detail.albumId,
          photoId: ep.photoId,
          albumTitle: detail.title.isNotEmpty ? detail.title : 'JM${detail.albumId}',
          chapterTitle: '第 ${ep.index} 话 ${ep.name}'.trim(),
          chapterIndex: ep.index,
          author: detail.authors.join(', '),
          coverUrl: detail.coverUrl,
          folderId: resolvedFolder,
          status: OfflineTaskStatus.queued,
          completedPages: 0,
          totalPages: existingIdx >= 0 ? nextTasks[existingIdx].totalPages : 0,
          createdAt: existingIdx >= 0 ? nextTasks[existingIdx].createdAt : now,
          updatedAt: now,
        );
        if (existingIdx >= 0) {
          nextTasks[existingIdx] = newTask;
        } else {
          nextTasks.add(newTask);
        }
        count++;
      }

      if (count > 0) {
        state = state.copyWith(offlineTasks: nextTasks);
        await _writeOfflineTasks(nextTasks, force: true);
      }
      return count;
    });

    // 异步缓存封面文件到本地，拿到本地路径后在串行队列内回写 albums.json
    unawaited(
      _ensureLocalCover(detail.albumId, detail.coverUrl, detail.coverFallbacks).then((localPath) async {
        if (localPath.isEmpty) return;
        final updated = await _runOfflineIo(() async {
          final latestAlbums = await _readOfflineAlbums();
          final cur = latestAlbums[detail.albumId];
          if (cur != null && cur.localCoverPath != localPath) {
            latestAlbums[detail.albumId] = cur.copyWith(localCoverPath: localPath);
            await _writeOfflineAlbums(latestAlbums);
            return true;
          }
          return false;
        });
        if (updated) {
          await _rebuildGroupsFromCurrentTasks();
        }
      }),
    );

    if (addedCount > 0) {
      await _rebuildGroupsFromCurrentTasks();
      _kickOfflineWorker();
    }
    return addedCount;
  }

  Future<bool> _isValidNonEmptyFile(String path) async {
    final clean = path.trim();
    if (clean.isEmpty) return false;
    try {
      final f = File(clean);
      return await f.exists() && await f.length() > 0;
    } catch (_) {
      return false;
    }
  }

  Future<String> _findExistingOfflineCoverFile(Directory root, String albumId) async {
    for (final ext in supportedOfflineImageExtensions) {
      final candidate = File('${root.path}${Platform.pathSeparator}covers${Platform.pathSeparator}$albumId$ext');
      try {
        if (await candidate.exists() && await candidate.length() > 0) {
          return candidate.path;
        }
      } catch (_) {}
    }
    return '';
  }

  Future<String> _materializeComicFirstPageCover(
    Directory root,
    String albumId,
    String photoId,
  ) async {
    final firstImages = await listOfflineChapterImages(photoId);
    if (firstImages.isEmpty) return '';
    final sourcePath = firstImages.first.localPath ?? '';
    if (!await _isValidNonEmptyFile(sourcePath)) return '';
    try {
      final sourceFile = File(sourcePath);
      final bytes = await sourceFile.readAsBytes();
      if (bytes.isEmpty || !JmImageDecoder.isSupportedImageBytes(bytes)) {
        return '';
      }
      final ext = detectOfflineImageExtension(bytes);
      final coversDir = Directory('${root.path}${Platform.pathSeparator}covers');
      await coversDir.create(recursive: true);
      final target = File('${coversDir.path}${Platform.pathSeparator}$albumId$ext');
      final stamp = '${DateTime.now().microsecondsSinceEpoch}.${++_coverTmpSeq}';
      final part = File('${target.path}.part.$stamp');
      await part.writeAsBytes(bytes, flush: true);
      try {
        await part.rename(target.path);
      } on FileSystemException {
        final bak = File('${target.path}.bak.$stamp');
        var movedOld = false;
        try {
          if (await target.exists()) {
            await target.rename(bak.path);
            movedOld = true;
          }
          await part.rename(target.path);
          if (movedOld && await bak.exists()) {
            try {
              await bak.delete();
            } catch (_) {}
          }
        } catch (_) {
          if (movedOld && await bak.exists() && !await target.exists()) {
            try {
              await bak.rename(target.path);
            } catch (_) {}
          }
          try {
            if (await part.exists()) await part.delete();
          } catch (_) {}
          rethrow;
        }
      }
      for (final otherExt in supportedOfflineImageExtensions) {
        if (otherExt == ext) continue;
        final stale = File('${coversDir.path}${Platform.pathSeparator}$albumId$otherExt');
        if (await stale.exists()) {
          try {
            await stale.delete();
          } catch (_) {}
        }
      }
      return target.path;
    } catch (_) {
      return '';
    }
  }

  Future<List<OfflineAlbumGroup>> _resolveOfflineGroupsWithCoverRecovery(
    List<OfflineAlbumGroup> groups,
  ) async {
    if (groups.isEmpty || !mounted) return groups;
    final root = await _offlineRootDir();
    if (!mounted) return groups;
    final recovered = <String, String>{};
    final out = <OfflineAlbumGroup>[];

    for (final g in groups) {
      if (await _isValidNonEmptyFile(g.localCoverPath)) {
        out.add(g);
        continue;
      }
      var localPath = await _findExistingOfflineCoverFile(root, g.albumId);
      if (localPath.isEmpty &&
          g.mediaType == OfflineMediaType.comic &&
          g.chapters.isNotEmpty) {
        localPath = await _materializeComicFirstPageCover(
          root,
          g.albumId,
          g.chapters.first.photoId,
        );
      }
      if (localPath.isNotEmpty) {
        recovered[g.albumId] = localPath;
        out.add(
          OfflineAlbumGroup(
            albumId: g.albumId,
            title: g.title,
            author: g.author,
            coverUrl: g.coverUrl,
            localCoverPath: localPath,
            folderId: g.folderId,
            fromJmlis: g.fromJmlis,
            chapters: g.chapters,
            tasks: g.tasks,
            updatedAt: g.updatedAt,
            mediaType: g.mediaType,
            coverAspect: g.coverAspect,
            pluginKey: g.pluginKey,
            pluginWorkId: g.pluginWorkId,
            durationText: g.durationText,
            qualityLabel: g.qualityLabel,
          ),
        );
      } else {
        out.add(
          g.localCoverPath.isNotEmpty
              ? OfflineAlbumGroup(
                  albumId: g.albumId,
                  title: g.title,
                  author: g.author,
                  coverUrl: g.coverUrl,
                  localCoverPath: '',
                  folderId: g.folderId,
                  fromJmlis: g.fromJmlis,
                  chapters: g.chapters,
                  tasks: g.tasks,
                  updatedAt: g.updatedAt,
                  mediaType: g.mediaType,
                  coverAspect: g.coverAspect,
                  pluginKey: g.pluginKey,
                  pluginWorkId: g.pluginWorkId,
                  durationText: g.durationText,
                  qualityLabel: g.qualityLabel,
                )
              : g,
        );
      }
    }

    if (recovered.isNotEmpty) {
      await _runOfflineIo(() async {
        final latestAlbums = await _readOfflineAlbums();
        var albumsChanged = false;
        recovered.forEach((albumId, path) {
          final cur = latestAlbums[albumId];
          if (cur != null && cur.localCoverPath != path) {
            latestAlbums[albumId] = cur.copyWith(localCoverPath: path);
            albumsChanged = true;
          }
        });
        if (albumsChanged) {
          await _writeOfflineAlbums(latestAlbums, bumpEpoch: false);
        }
        final idxMap = await _readOfflineIndex();
        var idxChanged = false;
        idxMap.updateAll((photoId, meta) {
          final path = recovered[meta.albumId];
          if (path != null && meta.localCoverPath != path) {
            idxChanged = true;
            return meta.copyWith(localCoverPath: path);
          }
          return meta;
        });
        if (idxChanged) {
          await _writeOfflineIndex(idxMap, bumpEpoch: false);
        }
      });
    }

    return out;
  }

  void _scheduleMissingPluginCoverBackfills(List<OfflineAlbumGroup> groups) {
    final delegate = _pluginDownloadDelegate;
    if (delegate == null) return;
    for (final g in groups) {
      if (g.localCoverPath.isNotEmpty) continue;
      if (g.pluginKey.isEmpty) continue;
      final fallbacks = _pluginCoverFallbacks[g.albumId] ?? const <String>[];
      final hasAnyUrl = g.coverUrl.trim().isNotEmpty ||
          fallbacks.any((u) => u.trim().isNotEmpty);
      if (!hasAnyUrl) continue;
      if (!_pluginCoverBackfillAttempted.add(g.albumId)) continue;
      unawaited(
        _cachePluginCoverAsync(
          pluginKey: g.pluginKey,
          coverUrl: g.coverUrl,
          fallbackUrls: fallbacks,
          storageAlbumId: g.albumId,
        ),
      );
    }
  }

  Future<String> _ensurePluginOfflineCoverAfterTask(
    OfflineDownloadTask task,
    Directory chapterDir,
  ) async {
    final root = await _offlineRootDir();
    final albums = await _readOfflineAlbums();
    final currentPath = albums[task.albumId]?.localCoverPath ?? '';
    if (await _isValidNonEmptyFile(currentPath)) {
      return currentPath;
    }

    var localPath = await _findExistingOfflineCoverFile(root, task.albumId);
    final fallbacks = _pluginCoverFallbacks[task.albumId] ?? const <String>[];
    final hasAnyUrl = task.coverUrl.trim().isNotEmpty ||
        fallbacks.any((u) => u.trim().isNotEmpty);
    if (localPath.isEmpty && _pluginDownloadDelegate != null && hasAnyUrl) {
      localPath = await _pluginDownloadDelegate!.cachePluginCoverToOffline(
        pluginKey: task.pluginKey,
        coverUrl: task.coverUrl,
        fallbackUrls: fallbacks,
        offlineRoot: root,
        storageAlbumId: task.albumId,
      );
    }
    if (localPath.isEmpty && task.mediaType == OfflineMediaType.comic) {
      localPath = await _materializeComicFirstPageCover(
        root,
        task.albumId,
        task.photoId,
      );
    }
    if (localPath.isNotEmpty) {
      await _runOfflineIo(() async {
        final latestAlbums = await _readOfflineAlbums();
        final cur = latestAlbums[task.albumId];
        if (cur != null && cur.localCoverPath != localPath) {
          latestAlbums[task.albumId] = cur.copyWith(localCoverPath: localPath);
          await _writeOfflineAlbums(latestAlbums);
        }
      });
    }
    return localPath;
  }

  List<String> _normalizeCoverFallbacks(String primaryUrl, List<String> fallbackUrls) {
    final primary = primaryUrl.trim();
    final seen = <String>{if (primary.isNotEmpty) primary};
    final out = <String>[];
    for (final raw in fallbackUrls) {
      final clean = raw.trim();
      if (clean.isEmpty || !seen.add(clean)) continue;
      out.add(clean);
    }
    return out;
  }

  Future<void> _cachePluginCoverAsync({
    required String pluginKey,
    required String coverUrl,
    List<String> fallbackUrls = const [],
    required String storageAlbumId,
  }) async {
    final existing = _inFlightPluginCoverCaches[storageAlbumId];
    if (existing != null) {
      return existing;
    }
    final delegate = _pluginDownloadDelegate;
    final hasAny = coverUrl.trim().isNotEmpty ||
        fallbackUrls.any((u) => u.trim().isNotEmpty);
    if (delegate == null || !hasAny) return;
    final task = () async {
      try {
        if (!mounted) return;
        final root = await _offlineRootDir();
        final localPath = await delegate.cachePluginCoverToOffline(
          pluginKey: pluginKey,
          coverUrl: coverUrl,
          fallbackUrls: fallbackUrls,
          offlineRoot: root,
          storageAlbumId: storageAlbumId,
        );
        if (localPath.isEmpty || !mounted) return;
        final updated = await _runOfflineIo(() async {
          if (!mounted) return false;
          final latestAlbums = await _readOfflineAlbums();
          var changed = false;
          final cur = latestAlbums[storageAlbumId];
          if (cur != null && cur.localCoverPath != localPath) {
            latestAlbums[storageAlbumId] = cur.copyWith(localCoverPath: localPath);
            await _writeOfflineAlbums(latestAlbums);
            changed = true;
          }
          final idxMap = await _readOfflineIndex();
          var idxChanged = false;
          idxMap.updateAll((photoId, meta) {
            if (meta.albumId == storageAlbumId && meta.localCoverPath != localPath) {
              idxChanged = true;
              return meta.copyWith(localCoverPath: localPath);
            }
            return meta;
          });
          if (idxChanged) {
            await _writeOfflineIndex(idxMap);
            changed = true;
          }
          return changed;
        });
        if (updated && mounted) {
          await _rebuildGroupsFromCurrentTasks();
        }
      } catch (_) {}
    }();
    _inFlightPluginCoverCaches[storageAlbumId] = task;
    try {
      await task;
    } finally {
      if (identical(_inFlightPluginCoverCaches[storageAlbumId], task)) {
        _inFlightPluginCoverCaches.remove(storageAlbumId);
      }
    }
  }

  Future<int> enqueuePluginComicOffline({
    required String pluginKey,
    required String workId,
    required String title,
    required String author,
    required String coverUrl,
    List<String> coverFallbackUrls = const [],
    double? coverAspect,
    required List<({String id, String title, int index})> chapters,
    String? folderId,
  }) async {
    if (chapters.isEmpty) return 0;
    final storageAlbumId = pluginOfflineAlbumId(pluginKey, workId);
    final fallbacks = _normalizeCoverFallbacks(coverUrl, coverFallbackUrls);
    if (fallbacks.isNotEmpty) {
      _pluginCoverFallbacks[storageAlbumId] = fallbacks;
    }
    _pluginCoverBackfillAttempted.remove(storageAlbumId);
    final now = DateTime.now().millisecondsSinceEpoch;
    final addedCount = await _runOfflineIo(() async {
      final albums = await _readOfflineAlbums();
      final prevAlbum = albums[storageAlbumId];
      final resolvedFolder = folderId ?? prevAlbum?.folderId ?? '';
      albums[storageAlbumId] = OfflineAlbumMeta(
        albumId: storageAlbumId,
        title: title.isNotEmpty ? title : (prevAlbum?.title ?? workId),
        author: author.isNotEmpty ? author : (prevAlbum?.author ?? ''),
        coverUrl: coverUrl.isNotEmpty ? coverUrl : (prevAlbum?.coverUrl ?? ''),
        localCoverPath: prevAlbum?.localCoverPath ?? '',
        folderId: resolvedFolder,
        fromJmlis: false,
        updatedAt: now,
        mediaType: OfflineMediaType.comic,
        coverAspect: coverAspect ?? prevAlbum?.coverAspect,
        pluginKey: pluginKey,
        pluginWorkId: workId,
      );
      await _writeOfflineAlbums(albums);

      final nextTasks = List<OfflineDownloadTask>.from(state.offlineTasks);
      var count = 0;
      for (final ch in chapters) {
        final storageChapterId = pluginOfflineChapterDirId(pluginKey, workId, ch.id);
        final tid = '$storageAlbumId:$storageChapterId';
        final existingIdx = nextTasks.indexWhere((t) => t.taskId == tid);
        if (existingIdx >= 0 && nextTasks[existingIdx].status.isActive) continue;
        final newTask = OfflineDownloadTask(
          taskId: tid,
          albumId: storageAlbumId,
          photoId: storageChapterId,
          albumTitle: title.isNotEmpty ? title : workId,
          chapterTitle: ch.title.isNotEmpty ? ch.title : '第 ${ch.index} 话',
          chapterIndex: ch.index,
          author: author,
          coverUrl: coverUrl,
          folderId: resolvedFolder,
          status: OfflineTaskStatus.queued,
          completedPages: 0,
          totalPages: existingIdx >= 0 ? nextTasks[existingIdx].totalPages : 0,
          createdAt: existingIdx >= 0 ? nextTasks[existingIdx].createdAt : now,
          updatedAt: now,
          mediaType: OfflineMediaType.comic,
          pluginKey: pluginKey,
          pluginWorkId: workId,
          pluginChapterId: ch.id,
          coverAspect: coverAspect,
        );
        if (existingIdx >= 0) {
          nextTasks[existingIdx] = newTask;
        } else {
          nextTasks.add(newTask);
        }
        count++;
      }
      if (count > 0) {
        state = state.copyWith(offlineTasks: nextTasks);
        await _writeOfflineTasks(nextTasks, force: true);
      }
      return count;
    });

    _pluginCoverBackfillAttempted.add(storageAlbumId);
    unawaited(_cachePluginCoverAsync(
      pluginKey: pluginKey,
      coverUrl: coverUrl,
      fallbackUrls: fallbacks,
      storageAlbumId: storageAlbumId,
    ));

    if (addedCount > 0) {
      await _rebuildGroupsFromCurrentTasks();
      _kickOfflineWorker();
    }
    return addedCount;
  }

  Future<int> enqueuePluginNovelOffline({
    required String pluginKey,
    required String workId,
    required String title,
    required String author,
    required String coverUrl,
    List<String> coverFallbackUrls = const [],
    required List<OfflineNovelChapterSpec> chapters,
    String? folderId,
  }) async {
    if (chapters.isEmpty) return 0;
    final storageAlbumId = pluginOfflineAlbumId(pluginKey, workId);
    final fallbacks = _normalizeCoverFallbacks(coverUrl, coverFallbackUrls);
    if (fallbacks.isNotEmpty) {
      _pluginCoverFallbacks[storageAlbumId] = fallbacks;
    }
    _pluginCoverBackfillAttempted.remove(storageAlbumId);
    final novelDirId = pluginOfflineNovelDirId(pluginKey, workId);
    final now = DateTime.now().millisecondsSinceEpoch;
    final addedCount = await _runOfflineIo(() async {
      final albums = await _readOfflineAlbums();
      final prevAlbum = albums[storageAlbumId];
      final resolvedFolder = folderId ?? prevAlbum?.folderId ?? '';
      albums[storageAlbumId] = OfflineAlbumMeta(
        albumId: storageAlbumId,
        title: title.isNotEmpty ? title : (prevAlbum?.title ?? workId),
        author: author.isNotEmpty ? author : (prevAlbum?.author ?? ''),
        coverUrl: coverUrl.isNotEmpty ? coverUrl : (prevAlbum?.coverUrl ?? ''),
        localCoverPath: prevAlbum?.localCoverPath ?? '',
        folderId: resolvedFolder,
        fromJmlis: false,
        updatedAt: now,
        mediaType: OfflineMediaType.novel,
        pluginKey: pluginKey,
        pluginWorkId: workId,
      );
      await _writeOfflineAlbums(albums);

      final tid = '$storageAlbumId:$novelDirId';
      final nextTasks = List<OfflineDownloadTask>.from(state.offlineTasks);
      final existingIdx = nextTasks.indexWhere((t) => t.taskId == tid);
      if (existingIdx >= 0 && nextTasks[existingIdx].status.isActive) {
        return 0;
      }
      final newTask = OfflineDownloadTask(
        taskId: tid,
        albumId: storageAlbumId,
        photoId: novelDirId,
        albumTitle: title.isNotEmpty ? title : workId,
        chapterTitle: '共 ${chapters.length} 章',
        chapterIndex: 1,
        author: author,
        coverUrl: coverUrl,
        folderId: resolvedFolder,
        status: OfflineTaskStatus.queued,
        completedPages: 0,
        totalPages: chapters.length,
        createdAt: existingIdx >= 0 ? nextTasks[existingIdx].createdAt : now,
        updatedAt: now,
        mediaType: OfflineMediaType.novel,
        pluginKey: pluginKey,
        pluginWorkId: workId,
        novelChapters: chapters,
      );
      if (existingIdx >= 0) {
        nextTasks[existingIdx] = newTask;
      } else {
        nextTasks.add(newTask);
      }
      state = state.copyWith(offlineTasks: nextTasks);
      await _writeOfflineTasks(nextTasks, force: true);
      return 1;
    });

    _pluginCoverBackfillAttempted.add(storageAlbumId);
    unawaited(_cachePluginCoverAsync(
      pluginKey: pluginKey,
      coverUrl: coverUrl,
      fallbackUrls: fallbacks,
      storageAlbumId: storageAlbumId,
    ));

    if (addedCount > 0) {
      await _rebuildGroupsFromCurrentTasks();
      _kickOfflineWorker();
    }
    return addedCount;
  }

  Future<int> enqueuePluginVideoOffline({
    required String pluginKey,
    required String workId,
    required String title,
    required String author,
    required String coverUrl,
    List<String> coverFallbackUrls = const [],
    double? coverAspect,
    String durationText = '',
    required String episodeId,
    required String episodeTitle,
    int episodeIndex = 1,
    required String preferredQuality,
    String? folderId,
  }) async {
    final storageAlbumId = pluginOfflineAlbumId(pluginKey, workId);
    final fallbacks = _normalizeCoverFallbacks(coverUrl, coverFallbackUrls);
    if (fallbacks.isNotEmpty) {
      _pluginCoverFallbacks[storageAlbumId] = fallbacks;
    }
    _pluginCoverBackfillAttempted.remove(storageAlbumId);
    final storageDirId = pluginOfflineChapterDirId(pluginKey, workId, episodeId);
    final now = DateTime.now().millisecondsSinceEpoch;
    final qualityLabel = preferredQuality.isNotEmpty ? '${preferredQuality}P' : 'MP4';
    final addedCount = await _runOfflineIo(() async {
      final albums = await _readOfflineAlbums();
      final prevAlbum = albums[storageAlbumId];
      final resolvedFolder = folderId ?? prevAlbum?.folderId ?? '';
      albums[storageAlbumId] = OfflineAlbumMeta(
        albumId: storageAlbumId,
        title: title.isNotEmpty ? title : (prevAlbum?.title ?? workId),
        author: author.isNotEmpty ? author : (prevAlbum?.author ?? ''),
        coverUrl: coverUrl.isNotEmpty ? coverUrl : (prevAlbum?.coverUrl ?? ''),
        localCoverPath: prevAlbum?.localCoverPath ?? '',
        folderId: resolvedFolder,
        fromJmlis: false,
        updatedAt: now,
        mediaType: OfflineMediaType.video,
        coverAspect: coverAspect ?? prevAlbum?.coverAspect ?? (16 / 9),
        pluginKey: pluginKey,
        pluginWorkId: workId,
        durationText: durationText.isNotEmpty ? durationText : (prevAlbum?.durationText ?? ''),
        qualityLabel: qualityLabel,
      );
      await _writeOfflineAlbums(albums);

      final tid = '$storageAlbumId:$storageDirId';
      final nextTasks = List<OfflineDownloadTask>.from(state.offlineTasks);
      final existingIdx = nextTasks.indexWhere((t) => t.taskId == tid);
      if (existingIdx >= 0 && nextTasks[existingIdx].status.isActive) {
        return 0;
      }
      if (existingIdx >= 0 && nextTasks[existingIdx].preferredQuality != preferredQuality) {
        try {
          final root = await _offlineRootDir();
          final dir = Directory('${root.path}${Platform.pathSeparator}$storageDirId');
          final partFile = File('${dir.path}${Platform.pathSeparator}video.mp4.part');
          final partMeta = File('${partFile.path}.meta');
          if (await partFile.exists()) await partFile.delete();
          if (await partMeta.exists()) await partMeta.delete();
        } catch (_) {}
      }
      final newTask = OfflineDownloadTask(
        taskId: tid,
        albumId: storageAlbumId,
        photoId: storageDirId,
        albumTitle: title.isNotEmpty ? title : workId,
        chapterTitle: episodeTitle.isNotEmpty ? episodeTitle : '视频 ($qualityLabel)',
        chapterIndex: episodeIndex,
        author: author,
        coverUrl: coverUrl,
        folderId: resolvedFolder,
        status: OfflineTaskStatus.queued,
        completedPages: 0,
        totalPages: 0,
        createdAt: existingIdx >= 0 ? nextTasks[existingIdx].createdAt : now,
        updatedAt: now,
        mediaType: OfflineMediaType.video,
        pluginKey: pluginKey,
        pluginWorkId: workId,
        pluginChapterId: episodeId,
        preferredQuality: preferredQuality,
        durationText: durationText,
        coverAspect: coverAspect ?? (16 / 9),
      );
      if (existingIdx >= 0) {
        nextTasks[existingIdx] = newTask;
      } else {
        nextTasks.add(newTask);
      }
      state = state.copyWith(offlineTasks: nextTasks);
      await _writeOfflineTasks(nextTasks, force: true);
      return 1;
    });

    _pluginCoverBackfillAttempted.add(storageAlbumId);
    unawaited(_cachePluginCoverAsync(
      pluginKey: pluginKey,
      coverUrl: coverUrl,
      fallbackUrls: fallbacks,
      storageAlbumId: storageAlbumId,
    ));

    if (addedCount > 0) {
      await _rebuildGroupsFromCurrentTasks();
      _kickOfflineWorker();
    }
    return addedCount;
  }

  Future<int> enqueueJmNovelOffline(
    NovelDetailModel detail,
    List<NovelChapterMetaModel> chapters, {
    String? folderId,
  }) async {
    if (chapters.isEmpty) return 0;
    final storageAlbumId = jmOfflineNovelAlbumId(detail.id);
    final specs = chapters
        .asMap()
        .entries
        .map(
          (e) => OfflineNovelChapterSpec(
            chapterId: e.value.ncid,
            title: e.value.title.trim().isNotEmpty
                ? e.value.title.trim()
                : '第 ${e.key + 1} 章',
          ),
        )
        .toList(growable: false);
    final now = DateTime.now().millisecondsSinceEpoch;
    final addedCount = await _runOfflineIo(() async {
      final albums = await _readOfflineAlbums();
      final prevAlbum = albums[storageAlbumId];
      final resolvedFolder = folderId ?? prevAlbum?.folderId ?? '';
      albums[storageAlbumId] = OfflineAlbumMeta(
        albumId: storageAlbumId,
        title: detail.name.isNotEmpty ? detail.name : (prevAlbum?.title ?? '轻小说 #${detail.id}'),
        author: detail.author.isNotEmpty ? detail.author : (prevAlbum?.author ?? ''),
        coverUrl: detail.coverUrl.isNotEmpty ? detail.coverUrl : (prevAlbum?.coverUrl ?? ''),
        localCoverPath: prevAlbum?.localCoverPath ?? '',
        folderId: resolvedFolder,
        fromJmlis: true,
        updatedAt: now,
        mediaType: OfflineMediaType.novel,
        pluginWorkId: detail.id,
      );
      await _writeOfflineAlbums(albums);

      final tid = '$storageAlbumId:$storageAlbumId';
      final nextTasks = List<OfflineDownloadTask>.from(state.offlineTasks);
      final existingIdx = nextTasks.indexWhere((t) => t.taskId == tid);
      if (existingIdx >= 0 && nextTasks[existingIdx].status.isActive) {
        return 0;
      }
      final newTask = OfflineDownloadTask(
        taskId: tid,
        albumId: storageAlbumId,
        photoId: storageAlbumId,
        albumTitle: detail.name.isNotEmpty ? detail.name : '轻小说 #${detail.id}',
        chapterTitle: '共 ${specs.length} 章',
        chapterIndex: 1,
        author: detail.author,
        coverUrl: detail.coverUrl,
        folderId: resolvedFolder,
        status: OfflineTaskStatus.queued,
        completedPages: 0,
        totalPages: specs.length,
        createdAt: existingIdx >= 0 ? nextTasks[existingIdx].createdAt : now,
        updatedAt: now,
        mediaType: OfflineMediaType.novel,
        pluginWorkId: detail.id,
        novelChapters: specs,
      );
      if (existingIdx >= 0) {
        nextTasks[existingIdx] = newTask;
      } else {
        nextTasks.add(newTask);
      }
      state = state.copyWith(offlineTasks: nextTasks);
      await _writeOfflineTasks(nextTasks, force: true);
      return 1;
    });

    unawaited(
      _ensureLocalCover(storageAlbumId, detail.coverUrl, detail.coverFallbacks).then((localPath) async {
        if (localPath.isEmpty) return;
        final updated = await _runOfflineIo(() async {
          final latestAlbums = await _readOfflineAlbums();
          final cur = latestAlbums[storageAlbumId];
          if (cur != null && cur.localCoverPath != localPath) {
            latestAlbums[storageAlbumId] = cur.copyWith(localCoverPath: localPath);
            await _writeOfflineAlbums(latestAlbums);
            return true;
          }
          return false;
        });
        if (updated) {
          await _rebuildGroupsFromCurrentTasks();
        }
      }),
    );

    if (addedCount > 0) {
      await _rebuildGroupsFromCurrentTasks();
      _kickOfflineWorker();
    }
    return addedCount;
  }
  Future<int> enqueueLanLibraryOffline(
    LocalLibraryItem item, {
    String? folderId,
  }) async {
    if (!state.hasLanLibrary) {
      throw Exception('请先连接局域网服务端后再缓存局域网书库');
    }
    if (item.format == 'pdf') {
      throw Exception('暂不支持将 PDF 缓存为图片章节');
    }
    final episodes = await lanSource.getLocalEpisodes(item.albumId);
    if (episodes.isEmpty) {
      throw Exception('未获取到该作品的本地章节');
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    final addedCount = await _runOfflineIo(() async {
      final albums = await _readOfflineAlbums();
      final prevAlbum = albums[item.albumId];
      final resolvedFolder = folderId ?? prevAlbum?.folderId ?? '';

      albums[item.albumId] = OfflineAlbumMeta(
        albumId: item.albumId,
        title: item.title.isNotEmpty ? item.title : (prevAlbum?.title ?? 'JM${item.albumId}'),
        author: item.author.isNotEmpty ? item.author : (prevAlbum?.author ?? ''),
        coverUrl: item.coverUrl.isNotEmpty ? item.coverUrl : (prevAlbum?.coverUrl ?? ''),
        localCoverPath: prevAlbum?.localCoverPath ?? '',
        folderId: resolvedFolder,
        fromJmlis: item.fromJmlis,
        updatedAt: now,
      );
      await _writeOfflineAlbums(albums);

      final nextTasks = List<OfflineDownloadTask>.from(state.offlineTasks);
      var count = 0;
      for (final ep in episodes) {
        final storagePhotoId = 'local_${item.albumId}__${ep.photoId}';
        final tid = '${item.albumId}:$storagePhotoId';
        final existingIdx = nextTasks.indexWhere((t) => t.taskId == tid);
        if (existingIdx >= 0 && nextTasks[existingIdx].status.isActive) {
          continue;
        }
        final chapterTitle = ep.name.isNotEmpty ? ep.name : '第 ${ep.index} 话';
        final newTask = OfflineDownloadTask(
          taskId: tid,
          albumId: item.albumId,
          photoId: storagePhotoId,
          sourceChapterId: ep.photoId,
          fromLanLibrary: true,
          albumTitle: item.title.isNotEmpty ? item.title : 'JM${item.albumId}',
          chapterTitle: chapterTitle,
          chapterIndex: ep.index,
          author: item.author,
          coverUrl: item.coverUrl,
          folderId: resolvedFolder,
          status: OfflineTaskStatus.queued,
          completedPages: 0,
          totalPages: existingIdx >= 0 ? nextTasks[existingIdx].totalPages : 0,
          createdAt: existingIdx >= 0 ? nextTasks[existingIdx].createdAt : now,
          updatedAt: now,
        );
        if (existingIdx >= 0) {
          nextTasks[existingIdx] = newTask;
        } else {
          nextTasks.add(newTask);
        }
        count++;
      }

      if (count > 0) {
        state = state.copyWith(offlineTasks: nextTasks);
        await _writeOfflineTasks(nextTasks, force: true);
      }
      return count;
    });

    unawaited(
      _ensureLocalCover(item.albumId, item.coverUrl, const []).then((localPath) async {
        if (localPath.isEmpty) return;
        final updated = await _runOfflineIo(() async {
          final latestAlbums = await _readOfflineAlbums();
          final cur = latestAlbums[item.albumId];
          if (cur != null && cur.localCoverPath != localPath) {
            latestAlbums[item.albumId] = cur.copyWith(localCoverPath: localPath);
            await _writeOfflineAlbums(latestAlbums);
            return true;
          }
          return false;
        });
        if (updated) {
          await _rebuildGroupsFromCurrentTasks();
        }
      }),
    );

    if (addedCount > 0) {
      await _rebuildGroupsFromCurrentTasks();
      _kickOfflineWorker();
    }
    return addedCount;
  }

  void _updateTaskInState(
    String taskId,
    OfflineDownloadTask Function(OfflineDownloadTask cur) transform, {
    bool persist = false,
    bool forcePersist = false,
  }) {
    if (!mounted) return;
    final list = List<OfflineDownloadTask>.from(state.offlineTasks);
    final idx = list.indexWhere((t) => t.taskId == taskId);
    if (idx < 0) return;
    list[idx] = transform(list[idx]);
    state = state.copyWith(offlineTasks: list);
    if (persist) {
      unawaited(
        _runOfflineIo(() async {
          if (!mounted) return;
          await _writeOfflineTasks(list, force: forcePersist);
        }).catchError((_) {}),
      );
    }
  }

  void _kickOfflineWorker() {
    if (_offlineWorkerRunning) return;
    _offlineWorkerRunning = true;
    unawaited(_processOfflineQueue());
  }

  Future<void> _processOfflineQueue() async {
    try {
      while (true) {
        if (!mounted) break;
        OfflineDownloadTask? next;
        for (final t in state.offlineTasks) {
          if (t.status == OfflineTaskStatus.queued) {
            next = t;
            break;
          }
        }
        if (next == null) break;

        final taskId = next.taskId;
        final cancelToken = CancelToken();
        _offlineCancelTokens[taskId] = cancelToken;
        _offlineCancelIntent.remove(taskId);

        _updateTaskInState(
          taskId,
          (cur) => cur.copyWith(
            status: OfflineTaskStatus.running,
            clearError: true,
            updatedAt: DateTime.now().millisecondsSinceEpoch,
          ),
          persist: true,
          forcePersist: true,
        );
        await _rebuildGroupsFromCurrentTasks();
        if (!mounted) break;

        final stillAlive = state.offlineTasks.any((t) => t.taskId == taskId && t.status == OfflineTaskStatus.running);
        if (!stillAlive || cancelToken.isCancelled) {
          _offlineCancelTokens.remove(taskId);
          _offlineCancelIntent.remove(taskId);
          continue;
        }

        final taskFuture = _runSingleOfflineTask(next, cancelToken);
        _activeOfflineTaskFutures[taskId] = taskFuture;
        try {
          await taskFuture;
        } finally {
          _activeOfflineTaskFutures.remove(taskId);
        }

        _offlineCancelTokens.remove(taskId);
        _offlineCancelIntent.remove(taskId);
        if (!mounted) break;
        await _rebuildGroupsFromCurrentTasks();
      }
    } finally {
      _offlineWorkerRunning = false;
    }
  }

  Future<void> _writeOfflineChapterIndexEntry(
    OfflineDownloadTask task, {
    required int pageCount,
    String contentFileName = '',
    int fileSizeBytes = 0,
    String qualityLabel = '',
  }) async {
    await _runOfflineIo(() async {
      final albums = await _readOfflineAlbums();
      final albumMeta = albums[task.albumId];
      final localCoverPath = albumMeta?.localCoverPath ?? '';
      final folderId = albumMeta?.folderId ?? task.folderId;
      final idxMap = await _readOfflineIndex();
      idxMap[task.photoId] = OfflineChapterMeta(
        albumId: task.albumId,
        albumTitle: task.albumTitle,
        photoId: task.photoId,
        chapterTitle: task.chapterTitle,
        chapterIndex: task.chapterIndex,
        author: task.author,
        coverUrl: task.coverUrl,
        localCoverPath: localCoverPath,
        folderId: folderId,
        pageCount: pageCount,
        cachedAt: DateTime.now().millisecondsSinceEpoch,
        mediaType: task.mediaType,
        contentFileName: contentFileName,
        fileSizeBytes: fileSizeBytes,
        durationText: task.durationText,
        qualityLabel: qualityLabel,
      );
      await _writeOfflineIndex(idxMap);
    });
  }

  Future<({int downloadedChapters, int totalBytes})> _runJmNovelOfflineTask(
    OfflineDownloadTask task,
    Directory novelDir,
    CancelToken cancelToken,
  ) async {
    final specs = task.novelChapters;
    if (specs.isEmpty) {
      throw Exception('待下载章节列表为空');
    }
    await novelDir.create(recursive: true);
    final existingManifest = await OfflineNovelStore.readManifest(novelDir);
    final entriesById = <String, OfflineNovelChapterEntry>{
      if (existingManifest != null)
        for (final entry in existingManifest.chapters) entry.chapterId: entry,
    };

    final usedFiles = <String>{
      for (final entry in entriesById.values) entry.fileName,
    };
    var nextFreeIdx = entriesById.values.fold<int>(
      0,
      (m, e) => math.max(m, e.index),
    );
    String fileNameForIdx(int idx) => 'ch_${idx.toString().padLeft(4, '0')}.json';

    final pending = <({int idx, OfflineNovelChapterSpec spec})>[];
    for (var i = 0; i < specs.length; i++) {
      final spec = specs[i];
      final existing = entriesById[spec.chapterId];
      if (existing != null) {
        final f = File('${novelDir.path}${Platform.pathSeparator}${existing.fileName}');
        if (await f.exists() && await f.length() > 0) continue;
        pending.add((idx: existing.index, spec: spec));
        continue;
      }
      var desiredIdx = i + 1;
      if (usedFiles.contains(fileNameForIdx(desiredIdx))) {
        nextFreeIdx++;
        while (usedFiles.contains(fileNameForIdx(nextFreeIdx))) {
          nextFreeIdx++;
        }
        desiredIdx = nextFreeIdx;
      } else if (desiredIdx > nextFreeIdx) {
        nextFreeIdx = desiredIdx;
      }
      usedFiles.add(fileNameForIdx(desiredIdx));
      pending.add((idx: desiredIdx, spec: spec));
    }

    var doneCount = specs.length - pending.length;
    _updateTaskInState(
      task.taskId,
      (cur) => cur.copyWith(
        completedPages: doneCount,
        totalPages: specs.length,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
      persist: true,
    );

    Future<void> persistManifest() async {
      final sorted = entriesById.values.toList()
        ..sort((a, b) => a.index.compareTo(b.index));
      await OfflineNovelStore.writeManifestAtomic(
        novelDir,
        OfflineNovelManifest(
          albumId: task.albumId,
          title: task.albumTitle,
          author: task.author,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
          chapters: sorted,
        ),
      );
    }

    final src = activeSource;
    var cursor = 0;
    var writeTail = Future<void>.value();
    Object? workerError;
    Future<void> runWorker() async {
      while (true) {
        if (cancelToken.isCancelled || workerError != null || cursor >= pending.length) return;
        final item = pending[cursor++];
        try {
          final content = await src.getNovelChapter(item.spec.chapterId);
          if (cancelToken.isCancelled || workerError != null) return;
          final paras = content.paragraphs.isNotEmpty
              ? content.paragraphs
              : content.contentText
                  .split(RegExp(r'\r?\n+'))
                  .map((e) => e.trim())
                  .where((e) => e.isNotEmpty)
                  .toList(growable: false);
          final title = content.title.trim().isNotEmpty ? content.title.trim() : item.spec.title;
          final entry = await OfflineNovelStore.writeChapterAtomic(
            novelDir,
            index: item.idx,
            chapterId: item.spec.chapterId,
            title: title,
            paragraphs: paras,
          );
          entriesById[item.spec.chapterId] = entry;
          doneCount++;
          writeTail = writeTail.then((_) => persistManifest());
          await writeTail;
          _updateTaskInState(
            task.taskId,
            (cur) => cur.copyWith(
              completedPages: doneCount,
              totalPages: specs.length,
              updatedAt: DateTime.now().millisecondsSinceEpoch,
            ),
            persist: true,
          );
          if (cursor < pending.length && !cancelToken.isCancelled && workerError == null) {
            await Future<void>.delayed(const Duration(milliseconds: 120));
          }
        } catch (e) {
          workerError ??= e;
          rethrow;
        }
      }
    }

    final workerCount = math.min(2, pending.length);
    if (workerCount > 0) {
      await Future.wait(List.generate(workerCount, (_) => runWorker()));
    }
    await writeTail;
    await persistManifest();

    if (cancelToken.isCancelled) {
      throw DioException.requestCancelled(
        requestOptions: RequestOptions(path: task.photoId),
        reason: 'cancelled',
      );
    }
    final bytes = await OfflineNovelStore.computeDirectoryBytes(novelDir);
    return (downloadedChapters: entriesById.length, totalBytes: bytes);
  }

  Future<void> _runSingleOfflineTask(OfflineDownloadTask task, CancelToken cancelToken) async {
    if (!mounted) return;
    final root = await _offlineRootDir();
    final chapterDir = Directory('${root.path}/${task.photoId}');
    try {
      if (task.mediaType == OfflineMediaType.novel && task.pluginKey.isEmpty) {
        final res = await _runJmNovelOfflineTask(task, chapterDir, cancelToken);
        await _writeOfflineChapterIndexEntry(
          task,
          pageCount: res.downloadedChapters,
          contentFileName: 'manifest.json',
          fileSizeBytes: res.totalBytes,
        );
        _updateTaskInState(
          task.taskId,
          (cur) => cur.copyWith(
            status: OfflineTaskStatus.completed,
            completedPages: res.downloadedChapters,
            totalPages: task.novelChapters.length,
            completedBytes: res.totalBytes,
            totalBytes: res.totalBytes,
            clearError: true,
            updatedAt: DateTime.now().millisecondsSinceEpoch,
          ),
          persist: true,
          forcePersist: true,
        );
        return;
      }

      if (task.pluginKey.isNotEmpty) {
        final delegate = _pluginDownloadDelegate;
        if (delegate == null) {
          throw Exception('插件下载服务未就绪');
        }
        if (task.mediaType == OfflineMediaType.comic) {
          final pageCount = await delegate.downloadPluginComicChapter(
            task: task,
            chapterDir: chapterDir,
            cancelToken: cancelToken,
            onProgress: (done, total) {
              _updateTaskInState(
                task.taskId,
                (cur) => cur.copyWith(
                  completedPages: done,
                  totalPages: total,
                  updatedAt: DateTime.now().millisecondsSinceEpoch,
                ),
                persist: true,
              );
            },
          );
          if (cancelToken.isCancelled) {
            throw DioException.requestCancelled(requestOptions: RequestOptions(path: task.photoId), reason: 'cancelled');
          }
          await _ensurePluginOfflineCoverAfterTask(task, chapterDir);
          await _writeOfflineChapterIndexEntry(task, pageCount: pageCount);
          _updateTaskInState(
            task.taskId,
            (cur) => cur.copyWith(
              status: OfflineTaskStatus.completed,
              completedPages: pageCount,
              totalPages: pageCount,
              clearError: true,
              updatedAt: DateTime.now().millisecondsSinceEpoch,
            ),
            persist: true,
            forcePersist: true,
          );
          return;
        }
        if (task.mediaType == OfflineMediaType.novel) {
          final res = await delegate.downloadPluginNovelWork(
            task: task,
            novelDir: chapterDir,
            cancelToken: cancelToken,
            onProgress: (done, total) {
              _updateTaskInState(
                task.taskId,
                (cur) => cur.copyWith(
                  completedPages: done,
                  totalPages: total,
                  updatedAt: DateTime.now().millisecondsSinceEpoch,
                ),
                persist: true,
              );
            },
          );
          if (cancelToken.isCancelled) {
            throw DioException.requestCancelled(requestOptions: RequestOptions(path: task.photoId), reason: 'cancelled');
          }
          await _ensurePluginOfflineCoverAfterTask(task, chapterDir);
          await _writeOfflineChapterIndexEntry(
            task,
            pageCount: res.downloadedChapters,
            contentFileName: 'manifest.json',
            fileSizeBytes: res.totalBytes,
          );
          _updateTaskInState(
            task.taskId,
            (cur) => cur.copyWith(
              status: OfflineTaskStatus.completed,
              completedPages: res.downloadedChapters,
              totalPages: task.novelChapters.length,
              completedBytes: res.totalBytes,
              totalBytes: res.totalBytes,
              clearError: true,
              updatedAt: DateTime.now().millisecondsSinceEpoch,
            ),
            persist: true,
            forcePersist: true,
          );
          return;
        }
        if (task.mediaType == OfflineMediaType.video) {
          final res = await delegate.downloadPluginVideoEpisode(
            task: task,
            videoDir: chapterDir,
            cancelToken: cancelToken,
            onProgress: (doneBytes, totalBytes) {
              _updateTaskInState(
                task.taskId,
                (cur) => cur.copyWith(
                  completedBytes: doneBytes,
                  totalBytes: totalBytes,
                  updatedAt: DateTime.now().millisecondsSinceEpoch,
                ),
                persist: true,
              );
            },
          );
          if (cancelToken.isCancelled) {
            throw DioException.requestCancelled(requestOptions: RequestOptions(path: task.photoId), reason: 'cancelled');
          }
          await _ensurePluginOfflineCoverAfterTask(task, chapterDir);
          await _writeOfflineChapterIndexEntry(
            task,
            pageCount: 1,
            contentFileName: res.fileName,
            fileSizeBytes: res.fileSizeBytes,
            qualityLabel: res.qualityLabel,
          );
          _updateTaskInState(
            task.taskId,
            (cur) => cur.copyWith(
              status: OfflineTaskStatus.completed,
              completedPages: 1,
              totalPages: 1,
              completedBytes: res.fileSizeBytes,
              totalBytes: res.fileSizeBytes,
              clearError: true,
              updatedAt: DateTime.now().millisecondsSinceEpoch,
            ),
            persist: true,
            forcePersist: true,
          );
          return;
        }
      }

      final ComicDataSource src;
      final List<ChapterImageItem> items;
      if (task.fromLanLibrary) {
        if (!state.hasLanLibrary) {
          throw Exception('请先连接局域网服务端后再缓存局域网书库');
        }
        final lan = lanSource;
        src = lan;
        final chId = task.sourceChapterId.isNotEmpty ? task.sourceChapterId : task.photoId;
        items = await lan.getLocalChapterImages(task.albumId, chId);
      } else {
        src = activeSource;
        items = await src.getChapterImages(task.photoId);
      }
      if (cancelToken.isCancelled) {
        throw DioException.requestCancelled(requestOptions: RequestOptions(path: task.photoId), reason: 'cancelled');
      }
      if (items.isEmpty) {
        throw Exception('章节暂无可下载图片');
      }

      await chapterDir.create(recursive: true);

      // 统计已存在的完整页，支持断点续传跳过已下载页（单次目录扫描替代 5×N 串行 exists）
      final existingPagePaths = await listCachedChapterPagePaths(task.photoId);
      final pendingItems = <ChapterImageItem>[];
      var doneCount = 0;
      for (final item in items) {
        final existingPath = existingPagePaths[item.index];
        if (existingPath != null) {
          try {
            if (await File(existingPath).length() > 0) {
              doneCount++;
              continue;
            }
          } catch (_) {}
        }
        pendingItems.add(item);
      }

      _updateTaskInState(
        task.taskId,
        (cur) => cur.copyWith(
          completedPages: doneCount,
          totalPages: items.length,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        ),
        persist: true,
      );

      var cursor = 0;
      var lastProgressPushMs = 0;
      final maxConc = isDesktopPlatform ? 5 : 4;
      final workerCount = math.min(maxConc, pendingItems.length);
      Future<void> runWorker() async {
        while (true) {
          if (cancelToken.isCancelled) return;
          if (cursor >= pendingItems.length) return;
          final item = pendingItems[cursor++];
          final bytes = await src.fetchChapterImageBytes(item, cancelToken: cancelToken);
          if (cancelToken.isCancelled) return;
          if (bytes.isEmpty) {
            throw Exception('第 ${item.index} 页图片数据为空');
          }
          final ext = detectOfflineImageExtension(bytes);
          final targetFile = File('${chapterDir.path}/${item.index}$ext');
          final partFile = File('${chapterDir.path}/${item.index}$ext.part');
          await partFile.writeAsBytes(bytes);
          if (await targetFile.exists()) {
            await targetFile.delete();
          }
          await partFile.rename(targetFile.path);
          doneCount++;
          final nowMs = DateTime.now().millisecondsSinceEpoch;
          if (doneCount >= items.length ||
              doneCount == 1 ||
              (nowMs - lastProgressPushMs) >= 250) {
            lastProgressPushMs = nowMs;
            _updateTaskInState(
              task.taskId,
              (cur) => cur.copyWith(
                completedPages: doneCount,
                totalPages: items.length,
                updatedAt: nowMs,
              ),
              persist: true,
            );
          }
        }
      }

      if (workerCount > 0) {
        await Future.wait(List.generate(workerCount, (_) => runWorker()));
      }

      if (cancelToken.isCancelled) {
        throw DioException.requestCancelled(requestOptions: RequestOptions(path: task.photoId), reason: 'cancelled');
      }

      await _runOfflineIo(() async {
        if (cancelToken.isCancelled) {
          throw DioException.requestCancelled(requestOptions: RequestOptions(path: task.photoId), reason: 'cancelled');
        }
        final albums = await _readOfflineAlbums();
        final albumMeta = albums[task.albumId];
        final localCoverPath = albumMeta?.localCoverPath ?? '';
        final folderId = albumMeta?.folderId ?? task.folderId;

        final idxMap = await _readOfflineIndex();
        idxMap[task.photoId] = OfflineChapterMeta(
          albumId: task.albumId,
          albumTitle: task.albumTitle,
          photoId: task.photoId,
          chapterTitle: task.chapterTitle,
          chapterIndex: task.chapterIndex,
          author: task.author,
          coverUrl: task.coverUrl,
          localCoverPath: localCoverPath,
          folderId: folderId,
          pageCount: items.length,
          cachedAt: DateTime.now().millisecondsSinceEpoch,
        );
        await _writeOfflineIndex(idxMap);
      });

      _updateTaskInState(
        task.taskId,
        (cur) => cur.copyWith(
          status: OfflineTaskStatus.completed,
          completedPages: items.length,
          totalPages: items.length,
          clearError: true,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        ),
        persist: true,
        forcePersist: true,
      );
    } on DioException catch (e) {
      if (CancelToken.isCancel(e) || cancelToken.isCancelled) {
        final intent = _offlineCancelIntent[task.taskId] ?? 'cancel';
        if (intent == 'pause') {
          if (task.mediaType == OfflineMediaType.novel) {
            final manifest = await OfflineNovelStore.readManifest(chapterDir);
            if (manifest != null && manifest.chapters.isNotEmpty) {
              final bytes = await OfflineNovelStore.computeDirectoryBytes(chapterDir);
              await _writeOfflineChapterIndexEntry(
                task,
                pageCount: manifest.chapters.length,
                contentFileName: 'manifest.json',
                fileSizeBytes: bytes,
              );
            }
          }
          _updateTaskInState(
            task.taskId,
            (cur) => cur.copyWith(
              status: OfflineTaskStatus.paused,
              clearError: true,
              updatedAt: DateTime.now().millisecondsSinceEpoch,
            ),
            persist: true,
            forcePersist: true,
          );
        } else {
          await _cleanupPartialChapterIfNotIndexed(task.photoId);
          _updateTaskInState(
            task.taskId,
            (cur) => cur.copyWith(
              status: OfflineTaskStatus.cancelled,
              clearError: true,
              updatedAt: DateTime.now().millisecondsSinceEpoch,
            ),
            persist: true,
            forcePersist: true,
          );
        }
        return;
      }
      _updateTaskInState(
        task.taskId,
        (cur) => cur.copyWith(
          status: OfflineTaskStatus.failed,
          error: '$e'.replaceFirst('Exception: ', ''),
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        ),
        persist: true,
        forcePersist: true,
      );
    } catch (e) {
      if (cancelToken.isCancelled) {
        final intent = _offlineCancelIntent[task.taskId] ?? 'cancel';
        if (intent == 'pause') {
          if (task.mediaType == OfflineMediaType.novel) {
            final manifest = await OfflineNovelStore.readManifest(chapterDir);
            if (manifest != null && manifest.chapters.isNotEmpty) {
              final bytes = await OfflineNovelStore.computeDirectoryBytes(chapterDir);
              await _writeOfflineChapterIndexEntry(
                task,
                pageCount: manifest.chapters.length,
                contentFileName: 'manifest.json',
                fileSizeBytes: bytes,
              );
            }
          }
          _updateTaskInState(
            task.taskId,
            (cur) => cur.copyWith(
              status: OfflineTaskStatus.paused,
              clearError: true,
              updatedAt: DateTime.now().millisecondsSinceEpoch,
            ),
            persist: true,
            forcePersist: true,
          );
          return;
        } else {
          await _cleanupPartialChapterIfNotIndexed(task.photoId);
          _updateTaskInState(
            task.taskId,
            (cur) => cur.copyWith(
              status: OfflineTaskStatus.cancelled,
              clearError: true,
              updatedAt: DateTime.now().millisecondsSinceEpoch,
            ),
            persist: true,
            forcePersist: true,
          );
          return;
        }
      }
      _updateTaskInState(
        task.taskId,
        (cur) => cur.copyWith(
          status: OfflineTaskStatus.failed,
          error: '$e'.replaceFirst('Exception: ', ''),
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        ),
        persist: true,
        forcePersist: true,
      );
    }
  }

  Future<void> _cleanupPartialChapterIfNotIndexed(String photoId) async {
    final idxMap = await _readOfflineIndex();
    if (idxMap.containsKey(photoId)) return;
    final root = await _offlineRootDir();
    final target = Directory('${root.path}/$photoId');
    if (await target.exists()) {
      await target.delete(recursive: true);
    }
  }

  Future<void> pauseOfflineTask(String taskId) async {
    final idx = state.offlineTasks.indexWhere((t) => t.taskId == taskId);
    if (idx < 0) return;
    final task = state.offlineTasks[idx];
    if (task.status == OfflineTaskStatus.queued) {
      _updateTaskInState(
        taskId,
        (cur) => cur.copyWith(
          status: OfflineTaskStatus.paused,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        ),
        persist: true,
        forcePersist: true,
      );
      await _rebuildGroupsFromCurrentTasks();
    } else if (task.status == OfflineTaskStatus.running) {
      _offlineCancelIntent[taskId] = 'pause';
      _offlineCancelTokens[taskId]?.cancel('paused');
    }
  }

  Future<void> resumeOfflineTask(String taskId) async {
    final idx = state.offlineTasks.indexWhere((t) => t.taskId == taskId);
    if (idx < 0) return;
    _updateTaskInState(
      taskId,
      (cur) => cur.copyWith(
        status: OfflineTaskStatus.queued,
        clearError: true,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
      persist: true,
      forcePersist: true,
    );
    await _rebuildGroupsFromCurrentTasks();
    _kickOfflineWorker();
  }

  Future<void> cancelOfflineTask(String taskId) async {
    final idx = state.offlineTasks.indexWhere((t) => t.taskId == taskId);
    if (idx < 0) return;
    final task = state.offlineTasks[idx];
    if (task.status == OfflineTaskStatus.running) {
      _offlineCancelIntent[taskId] = 'cancel';
      _offlineCancelTokens[taskId]?.cancel('cancelled');
      return;
    }
    await _cleanupPartialChapterIfNotIndexed(task.photoId);
    _updateTaskInState(
      taskId,
      (cur) => cur.copyWith(
        status: OfflineTaskStatus.cancelled,
        clearError: true,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
      persist: true,
      forcePersist: true,
    );
    await _rebuildGroupsFromCurrentTasks();
  }

  Future<void> clearFinishedOfflineTasks() async {
    final next = state.offlineTasks
        .where((t) => t.status != OfflineTaskStatus.completed && t.status != OfflineTaskStatus.cancelled)
        .toList();
    state = state.copyWith(offlineTasks: next);
    await _writeOfflineTasks(next);
  }

  // ---------- 本地收藏夹 / 书单（支持局域网与直连离线双向工作） ----------

  Future<List<LocalShelfModel>> _readDeviceShelves() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kLocalShelves);
    if (raw == null || raw.isEmpty) return [];
    try {
      final list = jsonDecode(raw) as List;
      return list.map((e) => LocalShelfModel.fromJson(Map<String, dynamic>.from(e as Map))).toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> _writeDeviceShelves(List<LocalShelfModel> shelves) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kLocalShelves, jsonEncode(shelves.map((s) => s.toJson()).toList()));
  }

  Future<Map<String, List<LocalShelfItemModel>>> _readDeviceShelfItemsMap() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kLocalShelfItems);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw) as Map;
      final out = <String, List<LocalShelfItemModel>>{};
      decoded.forEach((k, v) {
        if (v is List) {
          out['$k'] = v.map((e) => LocalShelfItemModel.fromJson(Map<String, dynamic>.from(e as Map))).toList();
        }
      });
      return out;
    } catch (_) {
      return {};
    }
  }

  Future<void> _writeDeviceShelfItemsMap(Map<String, List<LocalShelfItemModel>> map) async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = <String, dynamic>{};
    map.forEach((k, v) => encoded[k] = v.map((e) => e.toJson()).toList());
    await prefs.setString(_kLocalShelfItems, jsonEncode(encoded));
  }

  Future<List<LocalShelfModel>> listShelves() async {
    if (state.hasLanSync) {
      try {
        return await lanSource.listShelves();
      } catch (_) {
        if (!state.lanSyncOnly) rethrow;
      }
    }
    final shelves = await _readDeviceShelves();
    final itemsMap = await _readDeviceShelfItemsMap();
    return shelves
        .map(
          (s) => LocalShelfModel(
            shelfId: s.shelfId,
            name: s.name,
            description: s.description,
            itemCount: itemsMap[s.shelfId]?.length ?? 0,
            updatedAt: s.updatedAt,
          ),
        )
        .toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  }

  static const String defaultLocalFavShelfId = 'default_local_fav';

  static bool isDefaultLocalFavShelf(LocalShelfModel shelf) {
    if (shelf.shelfId == defaultLocalFavShelfId) return true;
    final clean = shelf.name.trim().toLowerCase();
    return clean == '本地收藏' || clean == '本機收藏' || clean == 'local favorites';
  }

  Future<LocalShelfModel> saveShelf(String name, {String? shelfId}) async {
    final clean = name.trim();
    if (clean.isEmpty) throw Exception('书单名称不能为空');
    if (state.hasLanSync) {
      try {
        return await lanSource.saveShelf(clean, shelfId: shelfId);
      } catch (_) {
        if (!state.lanSyncOnly) rethrow;
      }
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final shelves = await _readDeviceShelves();
    final itemsMap = await _readDeviceShelfItemsMap();
    final id = (shelfId != null && shelfId.isNotEmpty) ? shelfId : 'local_shelf_$now';
    final existingIdx = shelves.indexWhere((s) => s.shelfId == id);
    final updated = LocalShelfModel(
      shelfId: id,
      name: clean,
      description: existingIdx >= 0 ? shelves[existingIdx].description : '',
      itemCount: itemsMap[id]?.length ?? 0,
      updatedAt: now,
    );
    if (existingIdx >= 0) {
      shelves[existingIdx] = updated;
    } else {
      shelves.insert(0, updated);
    }
    await _writeDeviceShelves(shelves);
    final delShelves = await _readTombstoneList<LocalShelfModel>(_kDeletedShelves, LocalShelfModel.fromJson);
    if (delShelves.any((s) => s.shelfId == id)) {
      await _writeTombstoneList(
        _kDeletedShelves,
        delShelves.where((s) => s.shelfId != id).toList(),
        (e) => e.toJson(),
      );
    }
    return updated;
  }

  Future<void> deleteShelf(String shelfId) async {
    if (state.hasLanSync) {
      try {
        await lanSource.deleteShelf(shelfId);
        return;
      } catch (_) {
        if (!state.lanSyncOnly) rethrow;
      }
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final shelves = await _readDeviceShelves();
    final removed = shelves.where((s) => s.shelfId == shelfId).toList();
    shelves.removeWhere((s) => s.shelfId == shelfId);
    await _writeDeviceShelves(shelves);
    final itemsMap = await _readDeviceShelfItemsMap();
    itemsMap.remove(shelfId);
    await _writeDeviceShelfItemsMap(itemsMap);

    final delShelves = await _readTombstoneList<LocalShelfModel>(_kDeletedShelves, LocalShelfModel.fromJson);
    delShelves.removeWhere((s) => s.shelfId == shelfId);
    delShelves.add(
      LocalShelfModel(
        shelfId: shelfId,
        name: removed.isNotEmpty ? removed.first.name : '已删除书单',
        updatedAt: now,
        deleted: true,
      ),
    );
    await _writeTombstoneList(_kDeletedShelves, delShelves, (e) => e.toJson());
  }

  Future<List<String>> listAlbumShelves(String albumId) async {
    if (state.hasLanSync) {
      try {
        return await lanSource.listAlbumShelves(albumId);
      } catch (_) {
        if (!state.lanSyncOnly) rethrow;
      }
    }
    final itemsMap = await _readDeviceShelfItemsMap();
    final out = <String>[];
    itemsMap.forEach((sid, list) {
      if (list.any((it) => it.albumId == albumId)) {
        out.add(sid);
      }
    });
    return out;
  }

  Future<List<LocalShelfItemModel>> listShelfItems(String shelfId) async {
    if (state.hasLanSync) {
      try {
        return await lanSource.listShelfItems(shelfId);
      } catch (_) {
        if (!state.lanSyncOnly) rethrow;
      }
    }
    final itemsMap = await _readDeviceShelfItemsMap();
    return itemsMap[shelfId] ?? const [];
  }

  Future<void> addShelfItem(
    String shelfId, {
    required String albumId,
    required String title,
    String author = '',
    String coverUrl = '',
    List<String> tags = const [],
  }) async {
    if (state.hasLanSync) {
      try {
        await lanSource.addShelfItem(
          shelfId,
          albumId: albumId,
          title: title,
          author: author,
          coverUrl: coverUrl,
          tags: tags,
        );
        return;
      } catch (_) {
        if (!state.lanSyncOnly) rethrow;
      }
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final itemsMap = await _readDeviceShelfItemsMap();
    final current = List<LocalShelfItemModel>.from(itemsMap[shelfId] ?? const []);
    current.removeWhere((it) => it.albumId == albumId);
    current.insert(
      0,
      LocalShelfItemModel(
        shelfId: shelfId,
        albumId: albumId,
        title: title,
        author: author,
        coverUrl: coverUrl,
        tags: tags,
        updatedAt: now,
      ),
    );
    itemsMap[shelfId] = current;
    await _writeDeviceShelfItemsMap(itemsMap);

    final delItems = await _readTombstoneList<LocalShelfItemModel>(
      _kDeletedShelfItems,
      LocalShelfItemModel.fromJson,
    );
    if (delItems.any((it) => it.shelfId == shelfId && it.albumId == albumId)) {
      await _writeTombstoneList(
        _kDeletedShelfItems,
        delItems.where((it) => !(it.shelfId == shelfId && it.albumId == albumId)).toList(),
        (e) => e.toJson(),
      );
    }

    final shelves = await _readDeviceShelves();
    final idx = shelves.indexWhere((s) => s.shelfId == shelfId);
    if (idx >= 0) {
      final old = shelves[idx];
      shelves[idx] = LocalShelfModel(
        shelfId: old.shelfId,
        name: old.name,
        description: old.description,
        itemCount: current.length,
        updatedAt: now,
      );
      await _writeDeviceShelves(shelves);
    }
  }

  Future<void> removeShelfItem(String shelfId, String albumId) async {
    if (state.hasLanSync) {
      try {
        await lanSource.removeShelfItem(shelfId, albumId);
        return;
      } catch (_) {
        if (!state.lanSyncOnly) rethrow;
      }
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final itemsMap = await _readDeviceShelfItemsMap();
    final current = List<LocalShelfItemModel>.from(itemsMap[shelfId] ?? const []);
    current.removeWhere((it) => it.albumId == albumId);
    itemsMap[shelfId] = current;
    await _writeDeviceShelfItemsMap(itemsMap);

    final delItems = await _readTombstoneList<LocalShelfItemModel>(
      _kDeletedShelfItems,
      LocalShelfItemModel.fromJson,
    );
    delItems.removeWhere((it) => it.shelfId == shelfId && it.albumId == albumId);
    delItems.add(
      LocalShelfItemModel(
        shelfId: shelfId,
        albumId: albumId,
        title: '',
        updatedAt: now,
        deleted: true,
      ),
    );
    await _writeTombstoneList(_kDeletedShelfItems, delItems, (e) => e.toJson());
  }

  /// Toggles an album inside the default "Local Favorites" shelf (`default_local_fav`),
  /// creating that shelf on first use when adding.
  Future<({bool added, LocalShelfModel shelf, List<String> shelfIds})> toggleDefaultLocalFavorite({
    required String albumId,
    required String title,
    String author = '',
    String coverUrl = '',
    List<String> tags = const [],
    required String defaultShelfName,
  }) async {
    final shelves = await listShelves();
    final joined = (await listAlbumShelves(albumId)).toSet();
    LocalShelfModel? targetShelf;
    for (final s in shelves) {
      if (isDefaultLocalFavShelf(s)) {
        targetShelf = s;
        break;
      }
    }

    bool added;
    if (targetShelf != null && joined.contains(targetShelf.shelfId)) {
      await removeShelfItem(targetShelf.shelfId, albumId);
      added = false;
    } else {
      targetShelf ??= await saveShelf(defaultShelfName, shelfId: defaultLocalFavShelfId);
      await addShelfItem(
        targetShelf.shelfId,
        albumId: albumId,
        title: title,
        author: author,
        coverUrl: coverUrl,
        tags: tags,
      );
      added = true;
    }

    final updatedShelfIds = await listAlbumShelves(albumId);
    return (added: added, shelf: targetShelf, shelfIds: updatedShelfIds);
  }

  // ---------- DesktopLanSyncDelegate (内置纯 Dart 局域网主机服务端实现) ----------

  @override
  Future<List<HistoryRecord>> handleLanMergeHistory(List<HistoryRecord> incoming) =>
      _runSerial(() => _syncLanTail, (f) => _syncLanTail = f, () async {
        final prefs = await SharedPreferences.getInstance();
        final tombs = await _readTombstoneList<HistoryRecord>(_kHistoryTombstones, HistoryRecord.fromJson);
        final byId = <String, HistoryRecord>{};

        void consider(HistoryRecord rec) {
          final id = rec.albumId.trim();
          if (id.isEmpty) return;
          final cur = byId[id];
          if (cur == null ||
              rec.updatedAt > cur.updatedAt ||
              (rec.updatedAt == cur.updatedAt && rec.deleted && !cur.deleted)) {
            byId[id] = rec;
          }
        }

        for (final h in state.history) {
          consider(h);
        }
        for (final t in tombs) {
          consider(t);
        }
        for (final h in incoming) {
          consider(h);
        }

        final alive = byId.values.where((h) => !h.deleted).toList()
          ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
        final kept = alive.take(100).toList();
        final nextTombs = byId.values.where((h) => h.deleted).toList();

        state = state.copyWith(history: kept);
        await prefs.setString(_kHistory, jsonEncode(kept.map((e) => e.toJson()).toList()));
        await _writeTombstoneList(_kHistoryTombstones, nextTombs, (e) => e.toJson());
        return kept;
      });

  @override
  Future<void> handleLanDeleteHistoryItem(String albumId) =>
      _runSerial(() => _syncLanTail, (f) => _syncLanTail = f, () async {
        final existing = state.history.where((h) => h.albumId == albumId).toList();
        final now = DateTime.now().millisecondsSinceEpoch;
        final next = state.history.where((h) => h.albumId != albumId).toList();
        state = state.copyWith(history: next);
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_kHistory, jsonEncode(next.map((e) => e.toJson()).toList()));
        final tombs = await _readTombstoneList<HistoryRecord>(_kHistoryTombstones, HistoryRecord.fromJson);
        tombs.removeWhere((t) => t.albumId == albumId);
        tombs.add(
          HistoryRecord(
            albumId: albumId,
            photoId: existing.isNotEmpty ? existing.first.photoId : '0',
            source: existing.isNotEmpty ? existing.first.source : 'online',
            title: existing.isNotEmpty ? existing.first.title : '',
            pageIndex: 0,
            totalPages: 0,
            updatedAt: now,
            deleted: true,
          ),
        );
        await _writeTombstoneList(_kHistoryTombstones, tombs, (e) => e.toJson());
      });

  @override
  Future<void> handleLanClearHistory() =>
      _runSerial(() => _syncLanTail, (f) => _syncLanTail = f, () async {
        final prev = List<HistoryRecord>.from(state.history);
        final now = DateTime.now().millisecondsSinceEpoch;
        state = state.copyWith(history: const []);
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_kHistory, '[]');
        final tombs = await _readTombstoneList<HistoryRecord>(_kHistoryTombstones, HistoryRecord.fromJson);
        for (final h in prev) {
          tombs.removeWhere((t) => t.albumId == h.albumId);
          tombs.add(
            HistoryRecord(
              albumId: h.albumId,
              photoId: h.photoId,
              source: h.source,
              title: h.title,
              pageIndex: 0,
              totalPages: 0,
              updatedAt: now,
              deleted: true,
            ),
          );
        }
        await _writeTombstoneList(_kHistoryTombstones, tombs, (e) => e.toJson());
      });

  @override
  Future<List<BookmarkRecord>> handleLanMergeBookmarks(List<BookmarkRecord> incoming) =>
      _runSerial(() => _syncLanTail, (f) => _syncLanTail = f, () async {
        final prefs = await SharedPreferences.getInstance();
        final tombs = await _readTombstoneList<BookmarkRecord>(_kBookmarkTombstones, BookmarkRecord.fromJson);
        final byId = <String, BookmarkRecord>{};

        void consider(BookmarkRecord rec) {
          final id = rec.bookmarkId.trim();
          if (id.isEmpty) return;
          final cur = byId[id];
          if (cur == null ||
              rec.updatedAt > cur.updatedAt ||
              (rec.updatedAt == cur.updatedAt && rec.deleted && !cur.deleted)) {
            byId[id] = rec;
          }
        }

        for (final b in state.bookmarks) {
          consider(b);
        }
        for (final t in tombs) {
          consider(t);
        }
        for (final b in incoming) {
          consider(b);
        }

        final alive = byId.values.where((b) => !b.deleted).toList()
          ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
        final nextTombs = byId.values.where((b) => b.deleted).toList();

        state = state.copyWith(bookmarks: alive);
        await prefs.setString(_kBookmarks, jsonEncode(alive.map((e) => e.toJson()).toList()));
        await _writeTombstoneList(_kBookmarkTombstones, nextTombs, (e) => e.toJson());
        return alive;
      });

  @override
  Future<void> handleLanDeleteBookmark(String bookmarkId) =>
      _runSerial(() => _syncLanTail, (f) => _syncLanTail = f, () async {
        final existing = state.bookmarks.where((b) => b.bookmarkId == bookmarkId).toList();
        final now = DateTime.now().millisecondsSinceEpoch;
        final next = state.bookmarks.where((b) => b.bookmarkId != bookmarkId).toList();
        state = state.copyWith(bookmarks: next);
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_kBookmarks, jsonEncode(next.map((e) => e.toJson()).toList()));
        final tombs = await _readTombstoneList<BookmarkRecord>(_kBookmarkTombstones, BookmarkRecord.fromJson);
        tombs.removeWhere((t) => t.bookmarkId == bookmarkId);
        tombs.add(
          BookmarkRecord(
            bookmarkId: bookmarkId,
            albumId: existing.isNotEmpty ? existing.first.albumId : '',
            photoId: existing.isNotEmpty ? existing.first.photoId : '',
            source: existing.isNotEmpty ? existing.first.source : 'online',
            title: existing.isNotEmpty ? existing.first.title : '',
            pageIndex: existing.isNotEmpty ? existing.first.pageIndex : 0,
            createdAt: existing.isNotEmpty ? existing.first.createdAt : now,
            updatedAt: now,
            deleted: true,
          ),
        );
        await _writeTombstoneList(_kBookmarkTombstones, tombs, (e) => e.toJson());
      });

  @override
  Future<List<TrackedComicRecord>> handleLanListTracked() async => state.tracked;

  @override
  Future<List<TrackedComicRecord>> handleLanMergeTracked(List<TrackedComicRecord> incoming) =>
      _runSerial(() => _syncLanTail, (f) => _syncLanTail = f, () async {
        final tombs = await _readTombstoneList<TrackedComicRecord>(
          _kTrackedTombstones,
          TrackedComicRecord.fromJson,
        );
        final byId = <String, TrackedComicRecord>{};

        void consider(TrackedComicRecord rec) {
          final id = rec.albumId.trim();
          if (id.isEmpty) return;
          final cur = byId[id];
          if (cur == null ||
              rec.updatedAt > cur.updatedAt ||
              (rec.updatedAt == cur.updatedAt && rec.deleted && !cur.deleted)) {
            byId[id] = rec;
          }
        }

        for (final t in state.tracked) {
          consider(t);
        }
        for (final t in tombs) {
          consider(t);
        }
        for (final t in incoming) {
          consider(t);
        }

        final alive = byId.values.where((t) => !t.deleted).toList()
          ..sort((a, b) {
            if (a.hasUpdate != b.hasUpdate) return a.hasUpdate ? -1 : 1;
            return b.updatedAt.compareTo(a.updatedAt);
          });
        final nextTombs = byId.values.where((t) => t.deleted).toList();

        state = state.copyWith(tracked: alive);
        await _persistTracked(alive);
        await _writeTombstoneList(_kTrackedTombstones, nextTombs, (e) => e.toJson());
        return alive;
      });

  @override
  Future<TrackedComicRecord> handleLanUpsertTracked(TrackedComicRecord item) async {
    final merged = await handleLanMergeTracked([item]);
    return merged.firstWhere(
      (t) => t.albumId == item.albumId,
      orElse: () => item,
    );
  }

  @override
  Future<void> handleLanUntrackComic(String albumId) =>
      _runSerial(() => _syncLanTail, (f) => _syncLanTail = f, () async {
        final existing = state.tracked.where((t) => t.albumId == albumId).toList();
        final now = DateTime.now().millisecondsSinceEpoch;
        final next = state.tracked.where((t) => t.albumId != albumId).toList();
        state = state.copyWith(tracked: next);
        await _persistTracked(next);
        final tombs = await _readTombstoneList<TrackedComicRecord>(
          _kTrackedTombstones,
          TrackedComicRecord.fromJson,
        );
        tombs.removeWhere((t) => t.albumId == albumId);
        tombs.add(
          TrackedComicRecord(
            albumId: albumId,
            title: existing.isNotEmpty ? existing.first.title : '',
            coverUrl: existing.isNotEmpty ? existing.first.coverUrl : '',
            knownChapterCount: existing.isNotEmpty ? existing.first.knownChapterCount : 1,
            latestPhotoId: existing.isNotEmpty ? existing.first.latestPhotoId : '',
            updatedAt: now,
            deleted: true,
          ),
        );
        await _writeTombstoneList(_kTrackedTombstones, tombs, (e) => e.toJson());
      });

  @override
  Future<TrackedComicRecord> handleLanAckTracked(
    String albumId, {
    int? knownChapterCount,
    String? latestPhotoId,
  }) =>
      _runSerial(() => _syncLanTail, (f) => _syncLanTail = f, () async {
        final now = DateTime.now().millisecondsSinceEpoch;
        TrackedComicRecord? updated;
        final next = state.tracked.map((t) {
          if (t.albumId != albumId) return t;
          updated = t.copyWith(
            hasUpdate: false,
            knownChapterCount: knownChapterCount ??
                (t.remoteChapterCount > 0 ? t.remoteChapterCount : t.knownChapterCount),
            latestPhotoId: (latestPhotoId != null && latestPhotoId.isNotEmpty)
                ? latestPhotoId
                : t.latestPhotoId,
            updatedAt: now,
          );
          return updated!;
        }).toList();
        state = state.copyWith(tracked: next);
        await _persistTracked(next);
        return updated ??
            TrackedComicRecord(
              albumId: albumId,
              knownChapterCount: knownChapterCount ?? 1,
              latestPhotoId: latestPhotoId ?? '',
              updatedAt: now,
            );
      });

  @override
  Future<SyncPreferencesResult> handleLanGetPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    return SyncPreferencesResult(
      blockedTags: state.settings.blockedTags,
      blockedTagsUpdatedAt: prefs.getInt(_kBlockedTagsUpdatedAt) ?? 0,
      localFavoriteTags: state.settings.localFavoriteTags,
      localFavoriteTagsUpdatedAt: prefs.getInt(_kLocalFavoriteTagsUpdatedAt) ?? 0,
    );
  }

  @override
  Future<SyncPreferencesResult> handleLanUpdatePreferences({
    List<String>? blockedTags,
    int? blockedTagsUpdatedAt,
    List<String>? localFavoriteTags,
    int? localFavoriteTagsUpdatedAt,
    bool merge = false,
  }) =>
      _runSerial(() => _syncLanTail, (f) => _syncLanTail = f, () async {
        final prefs = await SharedPreferences.getInstance();
        final now = DateTime.now().millisecondsSinceEpoch;
        var nextBlocked = state.settings.blockedTags;
        var nextBlockedTs = prefs.getInt(_kBlockedTagsUpdatedAt) ?? 0;
        var nextFav = state.settings.localFavoriteTags;
        var nextFavTs = prefs.getInt(_kLocalFavoriteTagsUpdatedAt) ?? 0;

        if (blockedTags != null) {
          final incomingTs = blockedTagsUpdatedAt ?? now;
          if (merge) {
            final seen = <String>{for (final t in nextBlocked) t.trim().toLowerCase()};
            final combined = <String>[...nextBlocked];
            for (final t in blockedTags) {
              final clean = t.trim();
              if (clean.isNotEmpty && seen.add(clean.toLowerCase())) {
                combined.add(clean);
              }
            }
            nextBlocked = combined;
            nextBlockedTs = math.max(nextBlockedTs, incomingTs);
          } else if (incomingTs >= nextBlockedTs) {
            nextBlocked = blockedTags;
            nextBlockedTs = incomingTs;
          }
          await prefs.setStringList(_kBlockedTags, nextBlocked);
          await prefs.setInt(_kBlockedTagsUpdatedAt, nextBlockedTs);
        }

        if (localFavoriteTags != null) {
          final incomingTs = localFavoriteTagsUpdatedAt ?? now;
          if (merge) {
            final seen = <String>{for (final t in nextFav) t.trim().toLowerCase()};
            final combined = <String>[...nextFav];
            for (final t in localFavoriteTags) {
              final clean = t.trim();
              if (clean.isNotEmpty && seen.add(clean.toLowerCase())) {
                combined.add(clean);
              }
            }
            nextFav = combined;
            nextFavTs = math.max(nextFavTs, incomingTs);
          } else if (incomingTs >= nextFavTs) {
            nextFav = localFavoriteTags;
            nextFavTs = incomingTs;
          }
          await prefs.setStringList(_kLocalFavoriteTags, nextFav);
          await prefs.setInt(_kLocalFavoriteTagsUpdatedAt, nextFavTs);
        }

        state = state.copyWith(
          settings: state.settings.copyWith(
            blockedTags: nextBlocked,
            localFavoriteTags: nextFav,
          ),
        );
        return SyncPreferencesResult(
          blockedTags: nextBlocked,
          blockedTagsUpdatedAt: nextBlockedTs,
          localFavoriteTags: nextFav,
          localFavoriteTagsUpdatedAt: nextFavTs,
        );
      });

  @override
  Future<List<LocalShelfModel>> handleLanListShelves() async {
    final shelves = await _readDeviceShelves();
    final itemsMap = await _readDeviceShelfItemsMap();
    return shelves
        .map(
          (s) => LocalShelfModel(
            shelfId: s.shelfId,
            name: s.name,
            description: s.description,
            itemCount: itemsMap[s.shelfId]?.length ?? 0,
            updatedAt: s.updatedAt,
          ),
        )
        .toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  }

  @override
  Future<LocalShelfModel> handleLanSaveShelf(String name, {String? shelfId}) =>
      _runSerial(() => _syncLanTail, (f) => _syncLanTail = f, () async {
        final now = DateTime.now().millisecondsSinceEpoch;
        final shelves = await _readDeviceShelves();
        final itemsMap = await _readDeviceShelfItemsMap();
        final id = (shelfId != null && shelfId.isNotEmpty) ? shelfId : 'local_shelf_$now';
        final existingIdx = shelves.indexWhere((s) => s.shelfId == id);
        final updated = LocalShelfModel(
          shelfId: id,
          name: name.trim(),
          description: existingIdx >= 0 ? shelves[existingIdx].description : '',
          itemCount: itemsMap[id]?.length ?? 0,
          updatedAt: now,
        );
        if (existingIdx >= 0) {
          shelves[existingIdx] = updated;
        } else {
          shelves.insert(0, updated);
        }
        await _writeDeviceShelves(shelves);
        final delShelves = await _readTombstoneList<LocalShelfModel>(_kDeletedShelves, LocalShelfModel.fromJson);
        if (delShelves.any((s) => s.shelfId == id)) {
          await _writeTombstoneList(
            _kDeletedShelves,
            delShelves.where((s) => s.shelfId != id).toList(),
            (e) => e.toJson(),
          );
        }
        return updated;
      });

  @override
  Future<void> handleLanDeleteShelf(String shelfId) =>
      _runSerial(() => _syncLanTail, (f) => _syncLanTail = f, () async {
        final now = DateTime.now().millisecondsSinceEpoch;
        final shelves = await _readDeviceShelves();
        final removed = shelves.where((s) => s.shelfId == shelfId).toList();
        shelves.removeWhere((s) => s.shelfId == shelfId);
        await _writeDeviceShelves(shelves);
        final itemsMap = await _readDeviceShelfItemsMap();
        itemsMap.remove(shelfId);
        await _writeDeviceShelfItemsMap(itemsMap);

        final delShelves = await _readTombstoneList<LocalShelfModel>(_kDeletedShelves, LocalShelfModel.fromJson);
        delShelves.removeWhere((s) => s.shelfId == shelfId);
        delShelves.add(
          LocalShelfModel(
            shelfId: shelfId,
            name: removed.isNotEmpty ? removed.first.name : '已删除书单',
            updatedAt: now,
            deleted: true,
          ),
        );
        await _writeTombstoneList(_kDeletedShelves, delShelves, (e) => e.toJson());
      });

  @override
  Future<List<String>> handleLanListAlbumShelves(String albumId) async {
    final itemsMap = await _readDeviceShelfItemsMap();
    final out = <String>[];
    itemsMap.forEach((sid, list) {
      if (list.any((it) => it.albumId == albumId)) {
        out.add(sid);
      }
    });
    return out;
  }

  @override
  Future<List<LocalShelfItemModel>> handleLanListShelfItems(String shelfId) async {
    final itemsMap = await _readDeviceShelfItemsMap();
    return itemsMap[shelfId] ?? const [];
  }

  @override
  Future<void> handleLanAddShelfItem(String shelfId, LocalShelfItemModel item) =>
      _runSerial(() => _syncLanTail, (f) => _syncLanTail = f, () async {
        final now = DateTime.now().millisecondsSinceEpoch;
        final itemsMap = await _readDeviceShelfItemsMap();
        final current = List<LocalShelfItemModel>.from(itemsMap[shelfId] ?? const []);
        current.removeWhere((it) => it.albumId == item.albumId);
        current.insert(
          0,
          LocalShelfItemModel(
            shelfId: shelfId,
            albumId: item.albumId,
            title: item.title,
            author: item.author,
            coverUrl: item.coverUrl,
            tags: item.tags,
            updatedAt: item.updatedAt > 0 ? item.updatedAt : now,
          ),
        );
        itemsMap[shelfId] = current;
        await _writeDeviceShelfItemsMap(itemsMap);

        final delItems = await _readTombstoneList<LocalShelfItemModel>(
          _kDeletedShelfItems,
          LocalShelfItemModel.fromJson,
        );
        if (delItems.any((it) => it.shelfId == shelfId && it.albumId == item.albumId)) {
          await _writeTombstoneList(
            _kDeletedShelfItems,
            delItems.where((it) => !(it.shelfId == shelfId && it.albumId == item.albumId)).toList(),
            (e) => e.toJson(),
          );
        }
        final shelves = await _readDeviceShelves();
        final idx = shelves.indexWhere((s) => s.shelfId == shelfId);
        if (idx >= 0) {
          final old = shelves[idx];
          shelves[idx] = LocalShelfModel(
            shelfId: old.shelfId,
            name: old.name,
            description: old.description,
            itemCount: current.length,
            updatedAt: now,
          );
          await _writeDeviceShelves(shelves);
        }
      });

  @override
  Future<void> handleLanRemoveShelfItem(String shelfId, String albumId) =>
      _runSerial(() => _syncLanTail, (f) => _syncLanTail = f, () async {
        final now = DateTime.now().millisecondsSinceEpoch;
        final itemsMap = await _readDeviceShelfItemsMap();
        final current = List<LocalShelfItemModel>.from(itemsMap[shelfId] ?? const []);
        current.removeWhere((it) => it.albumId == albumId);
        itemsMap[shelfId] = current;
        await _writeDeviceShelfItemsMap(itemsMap);

        final delItems = await _readTombstoneList<LocalShelfItemModel>(
          _kDeletedShelfItems,
          LocalShelfItemModel.fromJson,
        );
        delItems.removeWhere((it) => it.shelfId == shelfId && it.albumId == albumId);
        delItems.add(
          LocalShelfItemModel(
            shelfId: shelfId,
            albumId: albumId,
            title: '',
            updatedAt: now,
            deleted: true,
          ),
        );
        await _writeTombstoneList(_kDeletedShelfItems, delItems, (e) => e.toJson());
      });

  @override
  Future<List<({LocalShelfModel shelf, List<LocalShelfItemModel> items})>> handleLanMergeShelves({
    required List<LocalShelfModel> shelves,
    required List<LocalShelfItemModel> items,
  }) =>
      _runSerial(() => _syncLanTail, (f) => _syncLanTail = f, () async {
        final localShelves = await _readDeviceShelves();
        final delShelves = await _readTombstoneList<LocalShelfModel>(
          _kDeletedShelves,
          LocalShelfModel.fromJson,
        );
        final shelfById = <String, LocalShelfModel>{};

        void considerShelf(LocalShelfModel s) {
          final id = s.shelfId.trim();
          if (id.isEmpty) return;
          final cur = shelfById[id];
          if (cur == null ||
              s.updatedAt > cur.updatedAt ||
              (s.updatedAt == cur.updatedAt && s.deleted && !cur.deleted)) {
            shelfById[id] = s;
          }
        }

        for (final s in localShelves) {
          considerShelf(s);
        }
        for (final s in delShelves) {
          considerShelf(s);
        }
        for (final s in shelves) {
          considerShelf(s);
        }

        final aliveShelves = shelfById.values.where((s) => !s.deleted).toList()
          ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
        final validShelfIds = aliveShelves.map((s) => s.shelfId).toSet();
        final nextDelShelves = shelfById.values.where((s) => s.deleted).toList();

        final localItemsMap = await _readDeviceShelfItemsMap();
        final delItems = await _readTombstoneList<LocalShelfItemModel>(
          _kDeletedShelfItems,
          LocalShelfItemModel.fromJson,
        );
        final itemByKey = <String, LocalShelfItemModel>{};

        void considerItem(LocalShelfItemModel it) {
          final key = '${it.shelfId}|${it.albumId}';
          if (it.shelfId.isEmpty || it.albumId.isEmpty) return;
          final cur = itemByKey[key];
          if (cur == null ||
              it.updatedAt > cur.updatedAt ||
              (it.updatedAt == cur.updatedAt && it.deleted && !cur.deleted)) {
            itemByKey[key] = it;
          }
        }

        for (final list in localItemsMap.values) {
          for (final it in list) {
            considerItem(it);
          }
        }
        for (final it in delItems) {
          considerItem(it);
        }
        for (final it in items) {
          considerItem(it);
        }

        final nextItemsMap = <String, List<LocalShelfItemModel>>{
          for (final s in aliveShelves) s.shelfId: <LocalShelfItemModel>[],
        };
        final nextDelItems = <LocalShelfItemModel>[];
        for (final it in itemByKey.values) {
          if (it.deleted) {
            nextDelItems.add(it);
          } else if (validShelfIds.contains(it.shelfId)) {
            nextItemsMap.putIfAbsent(it.shelfId, () => <LocalShelfItemModel>[]).add(it);
          }
        }
        for (final list in nextItemsMap.values) {
          list.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
        }

        final normalizedShelves = aliveShelves
            .map(
              (s) => LocalShelfModel(
                shelfId: s.shelfId,
                name: s.name,
                description: s.description,
                itemCount: nextItemsMap[s.shelfId]?.length ?? 0,
                updatedAt: s.updatedAt,
              ),
            )
            .toList();

        await _writeDeviceShelves(normalizedShelves);
        await _writeDeviceShelfItemsMap(nextItemsMap);
        await _writeTombstoneList(_kDeletedShelves, nextDelShelves, (e) => e.toJson());
        await _writeTombstoneList(_kDeletedShelfItems, nextDelItems, (e) => e.toJson());

        return [
          for (final s in normalizedShelves)
            (shelf: s, items: nextItemsMap[s.shelfId] ?? const <LocalShelfItemModel>[]),
        ];
      });

  @override
  Future<List<({LocalShelfModel shelf, List<LocalShelfItemModel> items})>> handleLanGetShelvesSnapshot() async {
    final shelves = await handleLanListShelves();
    final itemsMap = await _readDeviceShelfItemsMap();
    return [
      for (final s in shelves)
        (shelf: s, items: itemsMap[s.shelfId] ?? const <LocalShelfItemModel>[]),
    ];
  }

  Future<void> _ensureOfflineReadyForHost({bool rescan = false}) async {
    if (!state.offlineReady || rescan) {
      await refreshOfflineState();
    }
  }

  OfflineAlbumGroup? _findOfflineAlbumGroup(String albumId) {
    for (final g in state.offlineAlbums) {
      if (g.albumId == albumId) return g;
    }
    return null;
  }

  Future<int> _computeChapterDirBytes(String photoId) async {
    final root = await _offlineRootDir();
    final dir = Directory('${root.path}/$photoId');
    if (!await dir.exists()) return 0;
    var total = 0;
    try {
      await for (final entity in dir.list()) {
        if (entity is File && isSupportedOfflineImageName(entity.path)) {
          try {
            total += await entity.length();
          } catch (_) {}
        }
      }
    } catch (_) {}
    return total;
  }

  @override
  Future<List<LocalLibraryItem>> handleLanListLibrary({bool rescan = false}) async {
    await _ensureOfflineReadyForHost(rescan: rescan);
    final out = <LocalLibraryItem>[];
    for (final g in state.offlineAlbums) {
      if (g.mediaType != OfflineMediaType.comic) continue;
      if (g.chapters.isEmpty) continue;
      var sizeBytes = 0;
      for (final ch in g.chapters) {
        sizeBytes += await _computeChapterDirBytes(ch.photoId);
      }
      out.add(
        LocalLibraryItem(
          albumId: g.albumId,
          title: g.title,
          author: g.author,
          format: 'folder',
          chapterCount: g.chapters.length,
          pageCount: g.totalPages,
          sizeBytes: sizeBytes,
          coverUrl: '/api/v2/library/${Uri.encodeComponent(g.albumId)}/cover',
          fromJmlis: g.isJmSource,
        ),
      );
    }
    return out;
  }

  @override
  Future<List<ComicEpisode>?> handleLanGetLibraryAlbum(String albumId) async {
    await _ensureOfflineReadyForHost();
    final group = _findOfflineAlbumGroup(albumId);
    if (group == null || group.chapters.isEmpty) return null;
    return group.chapters
        .asMap()
        .entries
        .map(
          (e) => ComicEpisode(
            photoId: e.value.photoId,
            index: e.value.chapterIndex > 0 ? e.value.chapterIndex : e.key + 1,
            name: e.value.chapterTitle,
          ),
        )
        .toList();
  }

  @override
  Future<List<({int index, String fileName})>?> handleLanGetLibraryChapterPages(
    String albumId,
    String chapterId,
  ) async {
    await _ensureOfflineReadyForHost();
    final group = _findOfflineAlbumGroup(albumId);
    if (group == null || !group.chapters.any((c) => c.photoId == chapterId)) {
      return null;
    }
    final images = await listOfflineChapterImages(chapterId);
    return [
      for (final img in images)
        (
          index: img.index,
          fileName: img.localPath != null
              ? img.localPath!.split(Platform.pathSeparator).last.split('/').last
              : '${img.index}.jpg',
        ),
    ];
  }

  @override
  Future<File?> handleLanGetLibraryCoverFile(String albumId) async {
    await _ensureOfflineReadyForHost();
    final group = _findOfflineAlbumGroup(albumId);
    if (group == null) return null;
    if (group.localCoverPath.isNotEmpty) {
      final f = File(group.localCoverPath);
      if (await f.exists() && await f.length() > 0) return f;
    }
    if (group.chapters.isNotEmpty) {
      final firstImages = await listOfflineChapterImages(group.chapters.first.photoId);
      if (firstImages.isNotEmpty && firstImages.first.localPath != null) {
        final f = File(firstImages.first.localPath!);
        if (await f.exists()) return f;
      }
    }
    return null;
  }

  @override
  Future<File?> handleLanGetLibraryPageFile(
    String albumId,
    String chapterId,
    int pageIndex,
  ) async {
    await _ensureOfflineReadyForHost();
    final group = _findOfflineAlbumGroup(albumId);
    if (group == null || !group.chapters.any((c) => c.photoId == chapterId)) {
      return null;
    }
    return getCachedPageFile(chapterId, pageIndex);
  }
}

final hybridControllerProvider = StateNotifierProvider<HybridController, HybridState>((ref) {
  return HybridController();
});
