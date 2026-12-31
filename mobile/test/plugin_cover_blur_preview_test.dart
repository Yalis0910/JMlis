import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/data/repositories/hybrid_controller.dart';
import 'package:jmlis/data/sources/comic_data_source.dart';
import 'package:jmlis/plugins/models/plugin_models.dart';
import 'package:jmlis/plugins/providers/plugin_controller.dart';
import 'package:jmlis/plugins/repository/plugin_repository_manager.dart';
import 'package:jmlis/plugins/runtime/plugin_runtime_pool.dart';
import 'package:jmlis/presentation/plugins/plugin_browse_screen.dart';
import 'package:jmlis/presentation/plugins/plugin_detail_screen.dart';
import 'package:jmlis/presentation/plugins/plugin_widgets.dart';
import 'package:jmlis/presentation/theme/liquid_glass_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Valid 1x1 transparent PNG.
const _kOneByOnePngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=';

class _StubHybridController extends HybridController {
  _StubHybridController({CoverPrivacyMode privacy = CoverPrivacyMode.blur}) {
    state = HybridState(
      settings: HybridSettings(coverPrivacyMode: privacy),
      activeMode: ActiveMode.directJm,
    );
  }

  void setPrivacy(CoverPrivacyMode mode) {
    state = state.copyWith(settings: state.settings.copyWith(coverPrivacyMode: mode));
  }
}

class _StubPluginController extends PluginController {
  final InstalledPluginRecord plugin;
  final File coverFile;
  final Future<PluginWorkPage> Function()? onFetchFeed;
  final Future<PluginWorkDetail> Function(String workId)? onFetchDetail;
  final Future<PluginCommentPage> Function(String workId)? onFetchComments;

  _StubPluginController._({
    required this.plugin,
    required this.coverFile,
    required super.runtimePool,
    this.onFetchFeed,
    this.onFetchDetail,
    this.onFetchComments,
  }) : super.forTesting(
          repoManager: PluginRepositoryManager(runtimePool: runtimePool),
          initialState: PluginState(initialized: true, plugins: [plugin]),
        );

  factory _StubPluginController({
    required InstalledPluginRecord plugin,
    required File coverFile,
    Future<PluginWorkPage> Function()? onFetchFeed,
    Future<PluginWorkDetail> Function(String workId)? onFetchDetail,
    Future<PluginCommentPage> Function(String workId)? onFetchComments,
  }) {
    return _StubPluginController._(
      plugin: plugin,
      coverFile: coverFile,
      runtimePool: PluginRuntimePool(),
      onFetchFeed: onFetchFeed,
      onFetchDetail: onFetchDetail,
      onFetchComments: onFetchComments,
    );
  }

  @override
  InstalledPluginRecord? pluginByKey(String key) => key == plugin.key ? plugin : null;

  @override
  File? peekCachedCoverSync({
    required String pluginKey,
    required String coverUrl,
    List<String> fallbackUrls = const [],
  }) {
    final hasAny = coverUrl.trim().isNotEmpty || fallbackUrls.any((u) => u.trim().isNotEmpty);
    return hasAny ? coverFile : null;
  }

  @override
  Future<File?> fetchCoverFile({
    required String pluginKey,
    required String coverUrl,
    List<String> fallbackUrls = const [],
  }) async {
    final hasAny = coverUrl.trim().isNotEmpty || fallbackUrls.any((u) => u.trim().isNotEmpty);
    return hasAny ? coverFile : null;
  }

  @override
  Future<PluginWorkPage> fetchFeed(
    String pluginKey, {
    required String feedKey,
    int page = 1,
    String? cursor,
    Map<String, String> options = const {},
    CancelToken? cancelToken,
  }) {
    if (onFetchFeed != null) return onFetchFeed!();
    return Future.value(PluginWorkPage(items: const [], page: page, hasNext: false));
  }

  @override
  Future<PluginWorkDetail> fetchDetail(
    String pluginKey,
    String workId, {
    CancelToken? cancelToken,
  }) {
    if (onFetchDetail != null) return onFetchDetail!(workId);
    return Future.value(PluginWorkDetail(id: workId, title: '详情', mediaKind: 'comic'));
  }

  @override
  Future<PluginCommentPage> fetchComments(
    String pluginKey,
    String workId, {
    int page = 1,
    String? cursor,
    String? parentId,
    CancelToken? cancelToken,
  }) {
    if (onFetchComments != null) return onFetchComments!(workId);
    return Future.value(const PluginCommentPage(items: [], hasNext: false));
  }
}

InstalledPluginRecord _makeComicPlugin({bool comments = true}) {
  return InstalledPluginRecord(
    key: 'wnacg_test',
    version: '1.0.0',
    originRepoUrl: 'https://example.com/index.json',
    enabled: true,
    sha256: 'abc',
    installedAtMs: 0,
    updatedAtMs: 0,
    manifest: PluginManifest(
      apiVersion: 1,
      key: 'wnacg_test',
      name: '绅士漫画测试',
      version: '1.0.0',
      minAppVersion: '3.0.0',
      type: PluginMediaType.comic,
      browseLayout: 'grid',
      defaultFeed: 'ranking',
      feeds: const [PluginFeedDef(key: 'ranking', label: '排行榜')],
      capabilities: PluginCapabilities(
        search: true,
        comments: comments,
      ),
    ),
  );
}

Widget _wrapApp({
  required _StubHybridController hybridCtrl,
  required _StubPluginController pluginCtrl,
  required Widget child,
}) {
  return ProviderScope(
    overrides: [
      hybridControllerProvider.overrideWith((_) => hybridCtrl),
      pluginControllerProvider.overrideWith((_) => pluginCtrl),
    ],
    child: CupertinoApp(
      theme: CupertinoThemeData(
        textTheme: LiquidTokens.buildTextTheme(dark: false),
      ),
      localizationsDelegates: const [
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        DefaultCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [
        Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans', countryCode: 'CN'),
        Locale('en', 'US'),
      ],
      home: child,
    ),
  );
}

void main() {
  late Directory tempDir;
  late File pngFile;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('plugin_cover_blur_test_');
    pngFile = File('${tempDir.path}/cover.png');
    await pngFile.writeAsBytes(base64Decode(_kOneByOnePngBase64), flush: true);
  });

  tearDownAll(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  setUp(() {
    // Seed SharedPreferences so HybridController._init() keeps blur mode
    // instead of asynchronously overwriting _StubHybridController state with show.
    SharedPreferences.setMockInitialValues({
      'hybrid_cover_privacy': CoverPrivacyMode.blur.index,
    });
  });

  testWidgets('PluginCoverImage shows eye toggle in blur mode and toggles blur', (tester) async {
    final hybrid = _StubHybridController(privacy: CoverPrivacyMode.blur);
    final plugin = _StubPluginController(plugin: _makeComicPlugin(), coverFile: pngFile);

    await tester.pumpWidget(
      _wrapApp(
        hybridCtrl: hybrid,
        pluginCtrl: plugin,
        child: const Center(
          child: PluginCoverImage(
            pluginKey: 'wnacg_test',
            url: 'https://example.com/1.jpg',
            width: 140,
            height: 200,
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(ImageFiltered), findsOneWidget);
    expect(find.byIcon(CupertinoIcons.eye), findsOneWidget);
    expect(find.byIcon(CupertinoIcons.eye_slash), findsNothing);

    await tester.tap(find.byIcon(CupertinoIcons.eye));
    await tester.pump();

    expect(find.byType(ImageFiltered), findsNothing);
    expect(find.byIcon(CupertinoIcons.eye), findsNothing);
    expect(find.byIcon(CupertinoIcons.eye_slash), findsOneWidget);

    await tester.tap(find.byIcon(CupertinoIcons.eye_slash));
    await tester.pump();

    expect(find.byType(ImageFiltered), findsOneWidget);
    expect(find.byIcon(CupertinoIcons.eye), findsOneWidget);
  });

  testWidgets('PluginCoverImage with tapToPreview toggles when tapping cover body', (tester) async {
    final hybrid = _StubHybridController(privacy: CoverPrivacyMode.blur);
    final plugin = _StubPluginController(plugin: _makeComicPlugin(), coverFile: pngFile);

    await tester.pumpWidget(
      _wrapApp(
        hybridCtrl: hybrid,
        pluginCtrl: plugin,
        child: const Center(
          child: PluginCoverImage(
            pluginKey: 'wnacg_test',
            url: 'https://example.com/1.jpg',
            width: 140,
            height: 200,
            tapToPreview: true,
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(ImageFiltered), findsOneWidget);

    await tester.tap(find.byType(PluginCoverImage));
    await tester.pump();

    expect(find.byType(ImageFiltered), findsNothing);
    expect(find.byIcon(CupertinoIcons.eye_slash), findsOneWidget);

    await tester.tap(find.byType(PluginCoverImage));
    await tester.pump();

    expect(find.byType(ImageFiltered), findsOneWidget);
    expect(find.byIcon(CupertinoIcons.eye), findsOneWidget);
  });

  testWidgets('PluginCoverImage hides eye toggle when allowPreview is false or width < 72', (tester) async {
    final hybrid = _StubHybridController(privacy: CoverPrivacyMode.blur);
    final plugin = _StubPluginController(plugin: _makeComicPlugin(), coverFile: pngFile);

    await tester.pumpWidget(
      _wrapApp(
        hybridCtrl: hybrid,
        pluginCtrl: plugin,
        child: const Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              PluginCoverImage(
                pluginKey: 'wnacg_test',
                url: 'https://example.com/1.jpg',
                width: 140,
                height: 200,
                allowPreview: false,
              ),
              PluginCoverImage(
                pluginKey: 'wnacg_test',
                url: 'https://example.com/2.jpg',
                width: 26,
                height: 26,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(ImageFiltered), findsNWidgets(2));
    expect(find.byIcon(CupertinoIcons.eye), findsNothing);
    expect(find.byIcon(CupertinoIcons.eye_slash), findsNothing);
  });

  testWidgets('PluginCoverImage resets temporary reveal on privacy mode change and URL change', (tester) async {
    final hybrid = _StubHybridController(privacy: CoverPrivacyMode.blur);
    final plugin = _StubPluginController(plugin: _makeComicPlugin(), coverFile: pngFile);
    final urlNotifier = ValueNotifier<String>('https://example.com/1.jpg');
    addTearDown(urlNotifier.dispose);

    await tester.pumpWidget(
      _wrapApp(
        hybridCtrl: hybrid,
        pluginCtrl: plugin,
        child: Center(
          child: ValueListenableBuilder<String>(
            valueListenable: urlNotifier,
            builder: (_, url, __) => PluginCoverImage(
              pluginKey: 'wnacg_test',
              url: url,
              width: 140,
              height: 200,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // Reveal first.
    await tester.tap(find.byIcon(CupertinoIcons.eye));
    await tester.pump();
    expect(find.byType(ImageFiltered), findsNothing);

    // blur -> show -> blur resets reveal.
    hybrid.setPrivacy(CoverPrivacyMode.show);
    await tester.pumpAndSettle();
    hybrid.setPrivacy(CoverPrivacyMode.blur);
    await tester.pumpAndSettle();
    expect(find.byType(ImageFiltered), findsOneWidget);
    expect(find.byIcon(CupertinoIcons.eye), findsOneWidget);

    // Reveal again, then blur -> hide -> blur resets reveal.
    await tester.tap(find.byIcon(CupertinoIcons.eye));
    await tester.pump();
    expect(find.byType(ImageFiltered), findsNothing);

    hybrid.setPrivacy(CoverPrivacyMode.hide);
    await tester.pumpAndSettle();
    hybrid.setPrivacy(CoverPrivacyMode.blur);
    await tester.pumpAndSettle();
    expect(find.byType(ImageFiltered), findsOneWidget);
    expect(find.byIcon(CupertinoIcons.eye), findsOneWidget);

    // Reveal again, then change URL resets reveal.
    await tester.tap(find.byIcon(CupertinoIcons.eye));
    await tester.pump();
    expect(find.byType(ImageFiltered), findsNothing);

    urlNotifier.value = 'https://example.com/2.jpg';
    await tester.pump();
    expect(find.byType(ImageFiltered), findsOneWidget);
    expect(find.byIcon(CupertinoIcons.eye), findsOneWidget);
  });

  testWidgets('PluginBrowseScreen eye button toggles cover without navigating to detail', (tester) async {
    tester.view.physicalSize = const Size(430, 932);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final hybrid = _StubHybridController(privacy: CoverPrivacyMode.blur);
    final plugin = _StubPluginController(
      plugin: _makeComicPlugin(),
      coverFile: pngFile,
      onFetchFeed: () async => const PluginWorkPage(
        page: 1,
        hasNext: false,
        items: [
          PluginWorkItem(
            id: 'work_1',
            title: '测试作品一',
            cover: 'https://example.com/work_1.jpg',
            pages: 94,
          ),
        ],
      ),
    );

    await tester.pumpWidget(
      _wrapApp(
        hybridCtrl: hybrid,
        pluginCtrl: plugin,
        child: const PluginBrowseScreen(pluginKey: 'wnacg_test'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(PluginBrowseScreen), findsOneWidget);
    expect(find.byType(PluginDetailScreen), findsNothing);

    final eyeInCover = find.descendant(
      of: find.byType(PluginCoverImage),
      matching: find.byIcon(CupertinoIcons.eye),
    );
    expect(eyeInCover, findsOneWidget);

    await tester.tap(eyeInCover);
    await tester.pumpAndSettle();

    expect(find.byType(PluginDetailScreen), findsNothing);
    expect(
      find.descendant(
        of: find.byType(PluginCoverImage),
        matching: find.byIcon(CupertinoIcons.eye_slash),
      ),
      findsOneWidget,
    );
  });

  testWidgets('PluginDetailScreen hero cover toggles blur on eye and body tap, comment avatar has no eye', (tester) async {
    tester.view.physicalSize = const Size(430, 932);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final hybrid = _StubHybridController(privacy: CoverPrivacyMode.blur);
    final plugin = _StubPluginController(
      plugin: _makeComicPlugin(comments: true),
      coverFile: pngFile,
      onFetchDetail: (id) async => PluginWorkDetail(
        id: id,
        title: '测试作品详情',
        mediaKind: 'comic',
        cover: 'https://example.com/detail_cover.jpg',
        chapters: const [PluginChapter(id: 'c1', title: '第1话')],
      ),
      onFetchComments: (_) async => const PluginCommentPage(
        hasNext: false,
        items: [
          PluginComment(
            id: 'cm1',
            authorName: '读者A',
            authorAvatar: 'https://example.com/avatar.jpg',
            body: '不错',
          ),
        ],
      ),
    );

    await tester.pumpWidget(
      _wrapApp(
        hybridCtrl: hybrid,
        pluginCtrl: plugin,
        child: const PluginDetailScreen(
          pluginKey: 'wnacg_test',
          workId: 'work_1',
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Only the hero cover has the eye button; the comment avatar does not.
    expect(find.byIcon(CupertinoIcons.eye), findsOneWidget);

    final heroCover = find.byWidgetPredicate(
      (w) => w is PluginCoverImage && w.url == 'https://example.com/detail_cover.jpg',
    );
    final avatarCover = find.byWidgetPredicate(
      (w) => w is PluginCoverImage && w.url == 'https://example.com/avatar.jpg',
    );
    expect(heroCover, findsOneWidget);
    expect(avatarCover, findsOneWidget);
    expect(
      find.descendant(of: avatarCover, matching: find.byIcon(CupertinoIcons.eye)),
      findsNothing,
    );

    // Tapping hero cover body reveals it (tapToPreview: true).
    await tester.tap(heroCover);
    await tester.pump();
    expect(
      find.descendant(of: heroCover, matching: find.byType(ImageFiltered)),
      findsNothing,
    );
    expect(
      find.descendant(of: heroCover, matching: find.byIcon(CupertinoIcons.eye_slash)),
      findsOneWidget,
    );

    // Tapping the eye_slash button restores blur.
    await tester.tap(
      find.descendant(of: heroCover, matching: find.byIcon(CupertinoIcons.eye_slash)),
    );
    await tester.pump();
    expect(
      find.descendant(of: heroCover, matching: find.byType(ImageFiltered)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: heroCover, matching: find.byIcon(CupertinoIcons.eye)),
      findsOneWidget,
    );
  });
}
