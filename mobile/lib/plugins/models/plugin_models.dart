import 'dart:convert';

import 'package:flutter/foundation.dart';

enum PluginMediaType {
  comic,
  novel,
  video,
  mixed;

  bool get isConcrete => this != PluginMediaType.mixed;

  static PluginMediaType parse(String? raw) {
    return switch ((raw ?? '').trim().toLowerCase()) {
      'novel' => PluginMediaType.novel,
      'video' => PluginMediaType.video,
      'mixed' => PluginMediaType.mixed,
      _ => PluginMediaType.comic,
    };
  }

  static PluginMediaType? tryParseConcrete(String? raw) {
    return switch ((raw ?? '').trim().toLowerCase()) {
      'comic' => PluginMediaType.comic,
      'novel' => PluginMediaType.novel,
      'video' => PluginMediaType.video,
      _ => null,
    };
  }

  static PluginMediaType parseConcrete(
    String? raw, {
    PluginMediaType fallback = PluginMediaType.comic,
  }) {
    final safeFallback = fallback.isConcrete ? fallback : PluginMediaType.comic;
    return tryParseConcrete(raw) ?? safeFallback;
  }
}

List<PluginMediaType> _parseConcreteMediaTypesList(dynamic raw) {
  if (raw is! List) return const [];
  final out = <PluginMediaType>[];
  for (final e in raw) {
    final parsed = PluginMediaType.tryParseConcrete(e?.toString());
    if (parsed != null && !out.contains(parsed)) {
      out.add(parsed);
    }
  }
  return List.unmodifiable(out);
}

List<PluginMediaType> _inferMediaTypesFromCapabilities(PluginCapabilities caps) {
  final out = <PluginMediaType>[];
  if (caps.chapter) out.add(PluginMediaType.comic);
  if (caps.textChapter) out.add(PluginMediaType.novel);
  if (caps.videos || caps.webVideo) out.add(PluginMediaType.video);
  return List.unmodifiable(out);
}

PluginMediaType resolvePluginWorkMediaType({
  required PluginManifest manifest,
  PluginWorkDetail? detail,
  PluginWorkItem? preview,
  PluginChapter? chapter,
  PluginFeedDef? feed,
}) {
  final chType = chapter?.mediaType;
  if (chType != null && chType.isConcrete) return chType;
  final detailType = detail?.mediaType;
  if (detailType != null && detailType.isConcrete) return detailType;
  final previewType = preview?.mediaType;
  if (previewType != null && previewType.isConcrete) return previewType;
  final feedType = feed?.mediaType;
  if (feedType != null && feedType.isConcrete) return feedType;
  return manifest.defaultConcreteMediaType;
}

enum PluginNetworkMode {
  native,
  auto,
  browser;

  static PluginNetworkMode parse(String? raw) {
    return switch ((raw ?? '').trim().toLowerCase()) {
      'auto' => PluginNetworkMode.auto,
      'browser' => PluginNetworkMode.browser,
      _ => PluginNetworkMode.native,
    };
  }
}

enum PluginAccountType {
  cookies,
  password;

  static PluginAccountType? tryParse(String? raw) {
    return switch ((raw ?? '').trim().toLowerCase()) {
      'cookies' => PluginAccountType.cookies,
      'password' => PluginAccountType.password,
      _ => null,
    };
  }
}

enum PluginErrorCode {
  cloudflare,
  confirmRequired,
  loginRequired,
  notFound,
  blocked,
  network,
  timeout,
  http,
  parse,
  config,
  unsupported,
  internal;

  static PluginErrorCode fromWireName(String? raw) {
    return switch ((raw ?? '').trim().toUpperCase()) {
      'CLOUDFLARE' => PluginErrorCode.cloudflare,
      'CONFIRM_REQUIRED' => PluginErrorCode.confirmRequired,
      'LOGIN_REQUIRED' => PluginErrorCode.loginRequired,
      'NOT_FOUND' => PluginErrorCode.notFound,
      'BLOCKED' => PluginErrorCode.blocked,
      'NETWORK' => PluginErrorCode.network,
      'TIMEOUT' => PluginErrorCode.timeout,
      'HTTP' => PluginErrorCode.http,
      'PARSE' => PluginErrorCode.parse,
      'CONFIG' => PluginErrorCode.config,
      'UNSUPPORTED' => PluginErrorCode.unsupported,
      _ => PluginErrorCode.internal,
    };
  }

  String get wireName => switch (this) {
        PluginErrorCode.cloudflare => 'CLOUDFLARE',
        PluginErrorCode.confirmRequired => 'CONFIRM_REQUIRED',
        PluginErrorCode.loginRequired => 'LOGIN_REQUIRED',
        PluginErrorCode.notFound => 'NOT_FOUND',
        PluginErrorCode.blocked => 'BLOCKED',
        PluginErrorCode.network => 'NETWORK',
        PluginErrorCode.timeout => 'TIMEOUT',
        PluginErrorCode.http => 'HTTP',
        PluginErrorCode.parse => 'PARSE',
        PluginErrorCode.config => 'CONFIG',
        PluginErrorCode.unsupported => 'UNSUPPORTED',
        PluginErrorCode.internal => 'INTERNAL',
      };
}

enum PluginCompatStatus {
  compatible,
  incompatibleAppVersion,
  incompatibleApiVersion,
  disabled,
}

class PluginException implements Exception {
  final PluginErrorCode code;
  final String message;
  final int? statusCode;
  final Object? extra;

  const PluginException(
    this.code,
    this.message, {
    this.statusCode,
    this.extra,
  });

  factory PluginException.fromJson(Map<String, dynamic> json) {
    return PluginException(
      PluginErrorCode.fromWireName(json['code']?.toString()),
      json['message']?.toString() ?? '插件请求失败',
      statusCode: (json['statusCode'] as num?)?.toInt(),
      extra: json['extra'],
    );
  }

  @override
  String toString() => 'PluginException(${code.wireName}): $message';
}

class PluginOptionChoice {
  final String value;
  final String label;

  const PluginOptionChoice({required this.value, required this.label});

  factory PluginOptionChoice.fromJson(Map<String, dynamic> json) {
    return PluginOptionChoice(
      value: json['value']?.toString() ?? '',
      label: json['label']?.toString() ?? json['value']?.toString() ?? '',
    );
  }

  Map<String, dynamic> toJson() => {'value': value, 'label': label};
}

class PluginSettingDef {
  final String key;
  final String type; // 'select' | 'switch' | 'text'
  final String label;
  final String description;
  final dynamic defaultValue;
  final List<PluginOptionChoice> options;
  final bool secret;

  const PluginSettingDef({
    required this.key,
    required this.type,
    required this.label,
    this.description = '',
    this.defaultValue,
    this.options = const [],
    this.secret = false,
  });

  factory PluginSettingDef.fromJson(Map<String, dynamic> json) {
    final rawOpts = json['options'];
    return PluginSettingDef(
      key: json['key']?.toString() ?? '',
      type: json['type']?.toString() ?? 'text',
      label: json['label']?.toString() ?? json['key']?.toString() ?? '',
      description: json['description']?.toString() ?? '',
      defaultValue: json['default'],
      options: rawOpts is List
          ? rawOpts
              .whereType<Map>()
              .map((e) => PluginOptionChoice.fromJson(Map<String, dynamic>.from(e)))
              .toList(growable: false)
          : const [],
      secret: json['secret'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
        'key': key,
        'type': type,
        'label': label,
        'description': description,
        if (defaultValue != null) 'default': defaultValue,
        if (options.isNotEmpty) 'options': options.map((e) => e.toJson()).toList(),
        if (secret) 'secret': true,
      };
}

class PluginFilterDef {
  final String key;
  final String label;
  final String defaultValue;
  final bool isDynamic;
  final List<String> dependsOn;
  final List<PluginOptionChoice> options;

  const PluginFilterDef({
    required this.key,
    required this.label,
    this.defaultValue = '',
    this.isDynamic = false,
    this.dependsOn = const [],
    this.options = const [],
  });

  factory PluginFilterDef.fromJson(Map<String, dynamic> json) {
    final rawOpts = json['options'] ?? json['values'];
    final opts = <PluginOptionChoice>[];
    if (rawOpts is List) {
      for (final e in rawOpts) {
        if (e is Map) {
          opts.add(PluginOptionChoice.fromJson(Map<String, dynamic>.from(e)));
        } else if (e != null) {
          final s = e.toString();
          opts.add(PluginOptionChoice(value: s, label: s));
        }
      }
    }
    final rawDeps = json['dependsOn'];
    final dependsOn = rawDeps is List
        ? rawDeps
            .map((e) => e?.toString().trim() ?? '')
            .where((e) => e.isNotEmpty)
            .toList(growable: false)
        : const <String>[];
    return PluginFilterDef(
      key: json['key']?.toString() ?? '',
      label: json['label']?.toString() ?? json['key']?.toString() ?? '',
      defaultValue: json['default']?.toString() ?? (opts.isNotEmpty ? opts.first.value : ''),
      isDynamic: json['dynamic'] == true,
      dependsOn: dependsOn,
      options: opts,
    );
  }

  Map<String, dynamic> toJson() => {
        'key': key,
        'label': label,
        'default': defaultValue,
        if (isDynamic) 'dynamic': true,
        if (dependsOn.isNotEmpty) 'dependsOn': dependsOn,
        'options': options.map((e) => e.toJson()).toList(),
      };
}

class PluginFeedDef {
  final String key;
  final String label;
  final PluginMediaType? mediaType;
  final String? layout; // 'grid' | 'list'
  final List<PluginFilterDef> options;

  const PluginFeedDef({
    required this.key,
    required this.label,
    this.mediaType,
    this.layout,
    this.options = const [],
  });

  factory PluginFeedDef.fromJson(Map<String, dynamic> json) {
    final rawOpts = json['options'];
    final rawLayout = (json['layout']?.toString() ?? '').trim().toLowerCase();
    return PluginFeedDef(
      key: json['key']?.toString() ?? '',
      label: json['label']?.toString() ?? json['key']?.toString() ?? '',
      mediaType: PluginMediaType.tryParseConcrete(
        (json['mediaType'] ?? json['mediaKind'])?.toString(),
      ),
      layout: (rawLayout == 'grid' || rawLayout == 'list') ? rawLayout : null,
      options: rawOpts is List
          ? rawOpts
              .whereType<Map>()
              .map((e) => PluginFilterDef.fromJson(Map<String, dynamic>.from(e)))
              .toList(growable: false)
          : const [],
    );
  }

  Map<String, dynamic> toJson() => {
        'key': key,
        'label': label,
        if (mediaType != null && mediaType!.isConcrete) 'mediaType': mediaType!.name,
        if (layout != null) 'layout': layout,
        if (options.isNotEmpty) 'options': options.map((e) => e.toJson()).toList(),
      };
}

class PluginAccountConfig {
  final PluginAccountType type;
  final String loginUrl;
  final String cookieUrl;
  final List<String> requiredCookies;
  final List<String> fields;

  const PluginAccountConfig({
    required this.type,
    this.loginUrl = '',
    this.cookieUrl = '',
    this.requiredCookies = const [],
    this.fields = const ['username', 'password'],
  });

  static PluginAccountConfig? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final type = PluginAccountType.tryParse(map['type']?.toString());
    if (type == null) return null;
    final rawCookies = map['requiredCookies'];
    final requiredCookies = rawCookies is List
        ? rawCookies
            .map((e) => e?.toString().trim() ?? '')
            .where((e) => e.isNotEmpty)
            .toList(growable: false)
        : const <String>[];
    final rawFields = map['fields'];
    final parsedFields = <String>[];
    if (rawFields is List) {
      for (final entry in rawFields) {
        if (entry is String) {
          final s = entry.trim();
          if (s.isNotEmpty) parsedFields.add(s);
        } else if (entry is Map) {
          final key = entry['key']?.toString().trim() ?? '';
          if (key.isNotEmpty) parsedFields.add(key);
        } else if (entry != null) {
          final s = entry.toString().trim();
          if (s.isNotEmpty) parsedFields.add(s);
        }
      }
    }
    return PluginAccountConfig(
      type: type,
      loginUrl: map['loginUrl']?.toString() ?? '',
      cookieUrl: map['cookieUrl']?.toString() ?? '',
      requiredCookies: requiredCookies,
      fields: parsedFields.isNotEmpty
          ? List<String>.unmodifiable(parsedFields)
          : const ['username', 'password'],
    );
  }

  Map<String, dynamic> toJson() => {
        'type': type.name,
        if (loginUrl.isNotEmpty) 'loginUrl': loginUrl,
        if (cookieUrl.isNotEmpty) 'cookieUrl': cookieUrl,
        if (requiredCookies.isNotEmpty) 'requiredCookies': requiredCookies,
        if (fields.isNotEmpty) 'fields': fields,
      };
}

class PluginCapabilities {
  final bool feed;
  final bool search;
  final bool filterOptions;
  final bool searchSuggestions;
  final bool detail;
  final bool comments;
  final bool related;
  final bool chapter;
  final bool resolveImage;
  final bool textChapter;
  final bool videos;
  final bool webVideo;
  final bool login;
  final bool logout;
  final bool checkAccount;
  final bool favorites;
  final bool favoriteFolders;
  final bool interaction;
  final bool onSettingsChanged;

  const PluginCapabilities({
    this.feed = false,
    this.search = false,
    this.filterOptions = false,
    this.searchSuggestions = false,
    this.detail = false,
    this.comments = false,
    this.related = false,
    this.chapter = false,
    this.resolveImage = false,
    this.textChapter = false,
    this.videos = false,
    this.webVideo = false,
    this.login = false,
    this.logout = false,
    this.checkAccount = false,
    this.favorites = false,
    this.favoriteFolders = false,
    this.interaction = false,
    this.onSettingsChanged = false,
  });

  factory PluginCapabilities.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const PluginCapabilities();
    return PluginCapabilities(
      feed: json['feed'] == true,
      search: json['search'] == true,
      filterOptions: json['filterOptions'] == true,
      searchSuggestions: json['searchSuggestions'] == true,
      detail: json['detail'] == true,
      comments: json['comments'] == true,
      related: json['related'] == true,
      chapter: json['chapter'] == true,
      resolveImage: json['resolveImage'] == true,
      textChapter: json['textChapter'] == true,
      videos: json['videos'] == true,
      webVideo: json['webVideo'] == true,
      login: json['login'] == true,
      logout: json['logout'] == true,
      checkAccount: json['checkAccount'] == true,
      favorites: json['favorites'] == true,
      favoriteFolders: json['favoriteFolders'] == true,
      interaction: json['interaction'] == true,
      onSettingsChanged: json['onSettingsChanged'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
        'feed': feed,
        'search': search,
        'filterOptions': filterOptions,
        'searchSuggestions': searchSuggestions,
        'detail': detail,
        'comments': comments,
        'related': related,
        'chapter': chapter,
        'resolveImage': resolveImage,
        'textChapter': textChapter,
        'videos': videos,
        'webVideo': webVideo,
        'login': login,
        'logout': logout,
        'checkAccount': checkAccount,
        'favorites': favorites,
        'favoriteFolders': favoriteFolders,
        'interaction': interaction,
        'onSettingsChanged': onSettingsChanged,
      };
}

class PluginManifest {
  final int apiVersion;
  final String key;
  final String name;
  final String version;
  final String minAppVersion;
  final String? maxAppVersion;
  final PluginMediaType type;
  final List<PluginMediaType> mediaTypes;
  final String category;
  final String description;
  final String language;
  final String color;
  final String homepage;
  final List<String> domains;
  final PluginNetworkMode networkMode;
  final bool vpnHint;
  final Map<String, String> networkHeaders;
  final Map<String, String> imageHeaders;
  final PluginImageDecrypt? imageDecrypt;
  final PluginAccountConfig? account;
  final List<PluginSettingDef> settings;
  final String defaultFeed;
  final List<PluginFeedDef> feeds;
  final String searchHint;
  final List<PluginFilterDef> searchFilters;
  final String browseLayout; // 'grid' | 'list'
  final List<String> linkPatterns;
  final String idPattern;
  final PluginCapabilities capabilities;

  const PluginManifest({
    required this.apiVersion,
    required this.key,
    required this.name,
    required this.version,
    required this.minAppVersion,
    this.maxAppVersion,
    required this.type,
    this.mediaTypes = const [],
    this.category = 'other',
    this.description = '',
    this.language = 'multi',
    this.color = '#2F585C',
    this.homepage = '',
    this.domains = const [],
    this.networkMode = PluginNetworkMode.native,
    this.vpnHint = false,
    this.networkHeaders = const {},
    this.imageHeaders = const {},
    this.imageDecrypt,
    this.account,
    this.settings = const [],
    this.defaultFeed = '',
    this.feeds = const [],
    this.searchHint = '',
    this.searchFilters = const [],
    this.browseLayout = 'grid',
    this.linkPatterns = const [],
    this.idPattern = '',
    this.capabilities = const PluginCapabilities(),
  });

  List<PluginMediaType> get effectiveMediaTypes {
    if (type.isConcrete) return [type];
    final concrete = mediaTypes.where((e) => e.isConcrete).toList(growable: false);
    if (concrete.isNotEmpty) return concrete;
    final inferred = _inferMediaTypesFromCapabilities(capabilities);
    if (inferred.isNotEmpty) return inferred;
    return const [PluginMediaType.comic, PluginMediaType.novel, PluginMediaType.video];
  }

  bool supportsMediaType(PluginMediaType target) {
    if (target == PluginMediaType.mixed) return type == PluginMediaType.mixed;
    return effectiveMediaTypes.contains(target);
  }

  bool matchesFilter(String filter) {
    if (filter == 'all' || filter.isEmpty) return true;
    final target = PluginMediaType.tryParseConcrete(filter);
    return target != null && supportsMediaType(target);
  }

  PluginMediaType get defaultConcreteMediaType =>
      type.isConcrete ? type : effectiveMediaTypes.first;

  factory PluginManifest.fromJson(Map<String, dynamic> json) {
    final netMap = json['network'] is Map
        ? Map<String, dynamic>.from(json['network'] as Map)
        : const <String, dynamic>{};
    final netHeaders = <String, String>{};
    if (netMap['headers'] is Map) {
      (netMap['headers'] as Map).forEach((k, v) {
        if (k != null && v != null) netHeaders[k.toString()] = v.toString();
      });
    }
    final imgHeaders = <String, String>{};
    if (json['imageHeaders'] is Map) {
      (json['imageHeaders'] as Map).forEach((k, v) {
        if (k != null && v != null) imgHeaders[k.toString()] = v.toString();
      });
    }
    final type = PluginMediaType.parse(json['type']?.toString());
    final capabilities = json['capabilities'] is Map
        ? PluginCapabilities.fromJson(
            Map<String, dynamic>.from(json['capabilities'] as Map))
        : const PluginCapabilities();
    final declaredMediaTypes = _parseConcreteMediaTypesList(json['mediaTypes']);
    final mediaTypes = type.isConcrete
        ? <PluginMediaType>[type]
        : (declaredMediaTypes.isNotEmpty
            ? declaredMediaTypes
            : (_inferMediaTypesFromCapabilities(capabilities).isNotEmpty
                ? _inferMediaTypesFromCapabilities(capabilities)
                : const <PluginMediaType>[
                    PluginMediaType.comic,
                    PluginMediaType.novel,
                    PluginMediaType.video,
                  ]));
    final feeds = (json['feeds'] as List?)
            ?.whereType<Map>()
            .map((e) => PluginFeedDef.fromJson(Map<String, dynamic>.from(e)))
            .toList(growable: false) ??
        const <PluginFeedDef>[];
    final layoutRaw = json['browseLayout']?.toString();
    final browseLayout = (layoutRaw == 'list' || layoutRaw == 'grid')
        ? layoutRaw!
        : (type == PluginMediaType.novel ? 'list' : 'grid');

    return PluginManifest(
      apiVersion: (json['apiVersion'] as num?)?.toInt() ?? 0,
      key: json['key']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      version: json['version']?.toString() ?? '',
      minAppVersion: json['minAppVersion']?.toString() ?? '',
      maxAppVersion: json['maxAppVersion']?.toString().isNotEmpty == true
          ? json['maxAppVersion'].toString()
          : null,
      type: type,
      mediaTypes: mediaTypes,
      category: json['category']?.toString() ?? 'other',
      description: json['description']?.toString() ?? '',
      language: json['language']?.toString() ?? 'multi',
      color: json['color']?.toString() ?? '#2F585C',
      homepage: json['homepage']?.toString() ?? '',
      domains: (json['domains'] as List?)
              ?.map((e) => e.toString().trim().toLowerCase())
              .where((e) => e.isNotEmpty)
              .toList(growable: false) ??
          const [],
      networkMode: PluginNetworkMode.parse(netMap['mode']?.toString()),
      vpnHint: netMap['vpnHint'] == true,
      networkHeaders: netHeaders,
      imageHeaders: imgHeaders,
      imageDecrypt: PluginImageDecrypt.fromJson(json['imageDecrypt']),
      account: PluginAccountConfig.fromJson(json['account']),
      settings: (json['settings'] as List?)
              ?.whereType<Map>()
              .map((e) => PluginSettingDef.fromJson(Map<String, dynamic>.from(e)))
              .toList(growable: false) ??
          const [],
      defaultFeed: json['defaultFeed']?.toString() ??
          (feeds.isNotEmpty ? feeds.first.key : ''),
      feeds: feeds,
      searchHint: json['searchHint']?.toString() ?? '',
      searchFilters: (json['searchFilters'] as List?)
              ?.whereType<Map>()
              .map((e) => PluginFilterDef.fromJson(Map<String, dynamic>.from(e)))
              .toList(growable: false) ??
          const [],
      browseLayout: browseLayout,
      linkPatterns: (json['linkPatterns'] as List?)
              ?.map((e) => e.toString())
              .where((e) => e.isNotEmpty)
              .toList(growable: false) ??
          const [],
      idPattern: json['idPattern']?.toString() ?? '',
      capabilities: capabilities,
    );
  }

  Map<String, dynamic> toJson() => {
        'apiVersion': apiVersion,
        'key': key,
        'name': name,
        'version': version,
        'minAppVersion': minAppVersion,
        'maxAppVersion': maxAppVersion,
        'type': type.name,
        if (type == PluginMediaType.mixed || mediaTypes.isNotEmpty)
          'mediaTypes': effectiveMediaTypes.map((e) => e.name).toList(),
        'category': category,
        'description': description,
        'language': language,
        'color': color,
        'homepage': homepage,
        'domains': domains,
        'network': {
          'mode': networkMode.name,
          'vpnHint': vpnHint,
          if (networkHeaders.isNotEmpty) 'headers': networkHeaders,
        },
        if (imageHeaders.isNotEmpty) 'imageHeaders': imageHeaders,
        if (imageDecrypt != null) 'imageDecrypt': imageDecrypt!.toJson(),
        if (account != null) 'account': account!.toJson(),
        if (settings.isNotEmpty)
          'settings': settings.map((e) => e.toJson()).toList(),
        'defaultFeed': defaultFeed,
        if (feeds.isNotEmpty) 'feeds': feeds.map((e) => e.toJson()).toList(),
        if (searchHint.isNotEmpty) 'searchHint': searchHint,
        if (searchFilters.isNotEmpty)
          'searchFilters': searchFilters.map((e) => e.toJson()).toList(),
        'browseLayout': browseLayout,
        if (linkPatterns.isNotEmpty) 'linkPatterns': linkPatterns,
        if (idPattern.isNotEmpty) 'idPattern': idPattern,
        'capabilities': capabilities.toJson(),
      };
}

class PluginRepoSubscription {
  final String normalizedUrl;
  final String name;
  final String repoId;
  final String description;
  final int updatedAtMs;
  final PluginRepoIndex? lastIndex;

  const PluginRepoSubscription({
    required this.normalizedUrl,
    this.name = '',
    this.repoId = '',
    this.description = '',
    this.updatedAtMs = 0,
    this.lastIndex,
  });

  factory PluginRepoSubscription.fromJson(Map<String, dynamic> json) {
    return PluginRepoSubscription(
      normalizedUrl: json['normalizedUrl']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      repoId: json['repoId']?.toString() ?? '',
      description: json['description']?.toString() ?? '',
      updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ?? 0,
      lastIndex: json['lastIndex'] is Map
          ? PluginRepoIndex.fromJson(
              Map<String, dynamic>.from(json['lastIndex'] as Map))
          : null,
    );
  }

  Map<String, dynamic> toJson({bool includeIndex = true}) => {
        'normalizedUrl': normalizedUrl,
        'name': name,
        'repoId': repoId,
        'description': description,
        'updatedAtMs': updatedAtMs,
        if (includeIndex && lastIndex != null) 'lastIndex': lastIndex!.toJson(),
      };
}

class PluginRepoEntry {
  final String key;
  final String name;
  final String version;
  final String minAppVersion;
  final String? maxAppVersion;
  final PluginMediaType type;
  final List<PluginMediaType> mediaTypes;
  final String category;
  final String language;
  final String description;
  final String file;
  final String sha256;
  final List<String> domains;
  final PluginNetworkMode networkMode;
  final bool vpnHint;
  final PluginAccountType? accountType;

  const PluginRepoEntry({
    required this.key,
    required this.name,
    required this.version,
    required this.minAppVersion,
    this.maxAppVersion,
    required this.type,
    this.mediaTypes = const [],
    this.category = 'other',
    this.language = 'multi',
    this.description = '',
    required this.file,
    required this.sha256,
    this.domains = const [],
    this.networkMode = PluginNetworkMode.native,
    this.vpnHint = false,
    this.accountType,
  });

  List<PluginMediaType> get effectiveMediaTypes {
    if (type.isConcrete) return [type];
    final concrete = mediaTypes.where((e) => e.isConcrete).toList(growable: false);
    if (concrete.isNotEmpty) return concrete;
    return const [PluginMediaType.comic, PluginMediaType.novel, PluginMediaType.video];
  }

  bool supportsMediaType(PluginMediaType target) {
    if (target == PluginMediaType.mixed) return type == PluginMediaType.mixed;
    return effectiveMediaTypes.contains(target);
  }

  bool matchesFilter(String filter) {
    if (filter == 'all' || filter.isEmpty) return true;
    final target = PluginMediaType.tryParseConcrete(filter);
    return target != null && supportsMediaType(target);
  }

  factory PluginRepoEntry.fromJson(Map<String, dynamic> json) {
    return PluginRepoEntry(
      key: json['key']?.toString() ?? '',
      name: json['name']?.toString() ?? json['key']?.toString() ?? '',
      version: json['version']?.toString() ?? '0.0.0',
      minAppVersion: json['minAppVersion']?.toString() ?? '0.0.0',
      maxAppVersion: json['maxAppVersion']?.toString().isNotEmpty == true
          ? json['maxAppVersion'].toString()
          : null,
      type: PluginMediaType.parse(json['type']?.toString()),
      mediaTypes: _parseConcreteMediaTypesList(json['mediaTypes']),
      category: json['category']?.toString() ?? 'other',
      language: json['language']?.toString() ?? 'multi',
      description: json['description']?.toString() ?? '',
      file: json['file']?.toString() ?? '',
      sha256: (json['sha256']?.toString() ?? '').toLowerCase(),
      domains: (json['domains'] as List?)
              ?.map((e) => e.toString().trim().toLowerCase())
              .where((e) => e.isNotEmpty)
              .toList(growable: false) ??
          const [],
      networkMode: PluginNetworkMode.parse(json['networkMode']?.toString()),
      vpnHint: json['vpnHint'] == true,
      accountType: PluginAccountType.tryParse(json['accountType']?.toString()),
    );
  }

  Map<String, dynamic> toJson() => {
        'key': key,
        'name': name,
        'version': version,
        'minAppVersion': minAppVersion,
        'maxAppVersion': maxAppVersion,
        'type': type.name,
        if (type == PluginMediaType.mixed && mediaTypes.isNotEmpty)
          'mediaTypes': effectiveMediaTypes.map((e) => e.name).toList(),
        'category': category,
        'language': language,
        'description': description,
        'file': file,
        'sha256': sha256,
        'domains': domains,
        'networkMode': networkMode.name,
        'vpnHint': vpnHint,
        'accountType': accountType?.name,
      };
}

class PluginRepoIndex {
  final int apiVersion;
  final String repoId;
  final String name;
  final String description;
  final String homepage;
  final String updatedAt;
  final List<PluginRepoEntry> plugins;

  const PluginRepoIndex({
    required this.apiVersion,
    required this.repoId,
    required this.name,
    this.description = '',
    this.homepage = '',
    this.updatedAt = '',
    this.plugins = const [],
  });

  factory PluginRepoIndex.fromJson(Map<String, dynamic> json) {
    return PluginRepoIndex(
      apiVersion: (json['apiVersion'] as num?)?.toInt() ?? 0,
      repoId: json['repoId']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      description: json['description']?.toString() ?? '',
      homepage: json['homepage']?.toString() ?? '',
      updatedAt: json['updatedAt']?.toString() ?? '',
      plugins: (json['plugins'] as List?)
              ?.whereType<Map>()
              .map((e) => PluginRepoEntry.fromJson(Map<String, dynamic>.from(e)))
              .toList(growable: false) ??
          const [],
    );
  }

  Map<String, dynamic> toJson() => {
        'apiVersion': apiVersion,
        'repoId': repoId,
        'name': name,
        'description': description,
        'homepage': homepage,
        'updatedAt': updatedAt,
        'plugins': plugins.map((e) => e.toJson()).toList(),
      };
}

class InstalledPluginRecord {
  final String key;
  final String version;
  final String originRepoUrl;
  final bool enabled;
  final String sha256;
  final String? localDevDir;
  final int installedAtMs;
  final int updatedAtMs;
  final PluginManifest manifest;
  final PluginCompatStatus compatStatus;

  const InstalledPluginRecord({
    required this.key,
    required this.version,
    required this.originRepoUrl,
    required this.enabled,
    required this.sha256,
    this.localDevDir,
    required this.installedAtMs,
    required this.updatedAtMs,
    required this.manifest,
    this.compatStatus = PluginCompatStatus.compatible,
  });

  bool get isRunnable =>
      enabled && compatStatus == PluginCompatStatus.compatible;

  InstalledPluginRecord copyWith({
    String? version,
    String? originRepoUrl,
    bool? enabled,
    String? sha256,
    String? localDevDir,
    int? updatedAtMs,
    PluginManifest? manifest,
    PluginCompatStatus? compatStatus,
  }) {
    return InstalledPluginRecord(
      key: key,
      version: version ?? this.version,
      originRepoUrl: originRepoUrl ?? this.originRepoUrl,
      enabled: enabled ?? this.enabled,
      sha256: sha256 ?? this.sha256,
      localDevDir: localDevDir ?? this.localDevDir,
      installedAtMs: installedAtMs,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
      manifest: manifest ?? this.manifest,
      compatStatus: compatStatus ?? this.compatStatus,
    );
  }

  factory InstalledPluginRecord.fromJson(Map<String, dynamic> json) {
    return InstalledPluginRecord(
      key: json['key']?.toString() ?? '',
      version: json['version']?.toString() ?? '0.0.0',
      originRepoUrl: json['originRepoUrl']?.toString() ?? '',
      enabled: json['enabled'] != false,
      sha256: json['sha256']?.toString() ?? '',
      localDevDir: json['localDevDir']?.toString(),
      installedAtMs: (json['installedAtMs'] as num?)?.toInt() ?? 0,
      updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ?? 0,
      manifest: PluginManifest.fromJson(
        Map<String, dynamic>.from(json['manifest'] as Map? ?? const {}),
      ),
    );
  }

  Map<String, dynamic> toJson() => {
        'key': key,
        'version': version,
        'originRepoUrl': originRepoUrl,
        'enabled': enabled,
        'sha256': sha256,
        if (localDevDir != null) 'localDevDir': localDevDir,
        'installedAtMs': installedAtMs,
        'updatedAtMs': updatedAtMs,
        'manifest': manifest.toJson(),
      };
}

class PluginSearchTarget {
  final String keyword;
  final Map<String, dynamic> filters;

  const PluginSearchTarget({
    this.keyword = '',
    this.filters = const {},
  });

  static PluginSearchTarget? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final keyword = map['keyword']?.toString() ?? '';
    final filters = map['filters'] is Map
        ? Map<String, dynamic>.from(map['filters'] as Map)
        : const <String, dynamic>{};
    if (keyword.isEmpty && filters.isEmpty) return null;
    return PluginSearchTarget(keyword: keyword, filters: filters);
  }
}

class PluginWorkItem {
  final String id;
  final String title;
  final String subtitle;
  final String cover;
  final double? coverAspect;
  final List<String> authors;
  final List<String> tags;
  final int? pages;
  final String uploaded;
  final String category;
  final String language;
  final String badge;
  final String duration;
  final String mediaKind;
  final PluginMediaType? mediaType;
  final int? views;
  final String likes;

  const PluginWorkItem({
    required this.id,
    required this.title,
    this.subtitle = '',
    this.cover = '',
    this.coverAspect,
    this.authors = const [],
    this.tags = const [],
    this.pages,
    this.uploaded = '',
    this.category = '',
    this.language = '',
    this.badge = '',
    this.duration = '',
    this.mediaKind = '',
    this.mediaType,
    this.views,
    this.likes = '',
  });

  PluginWorkItem withMediaType(PluginMediaType nextType) {
    final safeType = nextType.isConcrete ? nextType : null;
    if (safeType == null || mediaType == safeType) return this;
    return PluginWorkItem(
      id: id,
      title: title,
      subtitle: subtitle,
      cover: cover,
      coverAspect: coverAspect,
      authors: authors,
      tags: tags,
      pages: pages,
      uploaded: uploaded,
      category: category,
      language: language,
      badge: badge,
      duration: duration,
      mediaKind: mediaKind,
      mediaType: safeType,
      views: views,
      likes: likes,
    );
  }

  factory PluginWorkItem.fromJson(Map<String, dynamic> json) {
    final rawTags = json['tags'];
    final parsedTags = <String>[];
    if (rawTags is List) {
      for (final e in rawTags) {
        final s = e is Map ? (e['name']?.toString() ?? '') : (e?.toString() ?? '');
        final trimmed = s.trim();
        if (trimmed.isNotEmpty) parsedTags.add(trimmed);
      }
    }
    final rawAspect = json['coverAspect'];
    final aspectVal = rawAspect is num ? rawAspect.toDouble() : null;
    final coverAspect =
        (aspectVal != null && aspectVal.isFinite && aspectVal > 0.2 && aspectVal < 5.0)
            ? aspectVal
            : null;
    final rawViews = (json['views'] as num?)?.toInt();
    final views = (rawViews != null && rawViews >= 0) ? rawViews : null;
    return PluginWorkItem(
      id: json['id']?.toString() ?? '',
      title: json['title']?.toString() ?? '',
      subtitle: json['subtitle']?.toString() ?? '',
      cover: json['cover']?.toString() ?? '',
      coverAspect: coverAspect,
      authors: (json['authors'] as List?)
              ?.map((e) => e.toString())
              .where((e) => e.isNotEmpty)
              .toList(growable: false) ??
          const [],
      tags: List.unmodifiable(parsedTags),
      pages: (json['pages'] as num?)?.toInt(),
      uploaded: json['uploaded']?.toString() ?? '',
      category: json['category']?.toString() ?? '',
      language: json['language']?.toString() ?? '',
      badge: json['badge']?.toString() ?? '',
      duration: json['duration']?.toString() ?? '',
      mediaKind: json['mediaKind']?.toString() ?? '',
      mediaType: PluginMediaType.tryParseConcrete(
        (json['mediaType'] ?? json['mediaKind'])?.toString(),
      ),
      views: views,
      likes: json['likes']?.toString() ?? '',
    );
  }
}

class PluginWorkPage {
  final List<PluginWorkItem> items;
  final int page;
  final int? totalPages;
  final bool hasNext;
  final String? cursor;

  const PluginWorkPage({
    required this.items,
    required this.page,
    this.totalPages,
    required this.hasNext,
    this.cursor,
  });

  factory PluginWorkPage.fromJson(
    Map<String, dynamic> json, {
    int fallbackPage = 1,
  }) {
    final rawPage = json['page'];
    final parsedPage = rawPage is num ? rawPage.toInt() : null;
    final page = (parsedPage != null && parsedPage > 0) ? parsedPage : fallbackPage;
    final rawTotalPages = json['totalPages'] ?? json['pageCount'] ?? json['maxPage'];
    final parsedTotalPages = rawTotalPages is num ? rawTotalPages.toInt() : null;
    final totalPages =
        (parsedTotalPages != null && parsedTotalPages > 0) ? parsedTotalPages : null;
    return PluginWorkPage(
      items: (json['items'] as List?)
              ?.whereType<Map>()
              .map((e) => PluginWorkItem.fromJson(Map<String, dynamic>.from(e)))
              .toList(growable: false) ??
          const [],
      page: page,
      totalPages: totalPages,
      hasNext: json['hasNext'] == true,
      cursor: json['cursor']?.toString().isNotEmpty == true
          ? json['cursor'].toString()
          : null,
    );
  }
}

class PluginTagItem {
  final String name;
  final String keyword;
  final String? searchTerm;
  final Map<String, dynamic> filters;

  const PluginTagItem({
    required this.name,
    required this.keyword,
    this.searchTerm,
    this.filters = const {},
  });

  factory PluginTagItem.fromJson(Map<String, dynamic> json) {
    final name = json['name']?.toString() ?? '';
    final rawFilters = json['filters'] is Map
        ? Map<String, dynamic>.from(json['filters'] as Map)
        : const <String, dynamic>{};
    final hasExplicitKeyword =
        json.containsKey('keyword') && json['keyword'] != null;
    final keyword = hasExplicitKeyword
        ? json['keyword'].toString()
        : (rawFilters.isNotEmpty ? '' : name);
    return PluginTagItem(
      name: name,
      keyword: keyword,
      searchTerm: json['searchTerm']?.toString(),
      filters: rawFilters,
    );
  }
}

class PluginTagGroup {
  final String namespace;
  final String label;
  final List<PluginTagItem> tags;

  const PluginTagGroup({
    required this.namespace,
    required this.label,
    required this.tags,
  });

  factory PluginTagGroup.fromJson(Map<String, dynamic> json) {
    return PluginTagGroup(
      namespace: json['namespace']?.toString() ?? 'tag',
      label: json['label']?.toString() ?? '标签',
      tags: (json['tags'] as List?)
              ?.whereType<Map>()
              .map((e) => PluginTagItem.fromJson(Map<String, dynamic>.from(e)))
              .toList(growable: false) ??
          const [],
    );
  }
}

class PluginChapter {
  final String id;
  final String title;
  final PluginMediaType? mediaType;

  const PluginChapter({
    required this.id,
    required this.title,
    this.mediaType,
  });

  factory PluginChapter.fromJson(Map<String, dynamic> json) {
    return PluginChapter(
      id: json['id']?.toString() ?? '',
      title: json['title']?.toString() ?? '',
      mediaType: PluginMediaType.tryParseConcrete(
        (json['mediaType'] ?? json['mediaKind'])?.toString(),
      ),
    );
  }
}

class PluginComment {
  final String id;
  final String authorName;
  final String authorAvatar;
  final String body;
  final String date;
  final int likes;
  final int replyCount;
  final bool repliesAvailable;
  final List<PluginComment> replies;

  const PluginComment({
    required this.id,
    required this.authorName,
    this.authorAvatar = '',
    required this.body,
    this.date = '',
    this.likes = 0,
    this.replyCount = 0,
    this.repliesAvailable = false,
    this.replies = const [],
  });

  factory PluginComment.fromJson(Map<String, dynamic> json) {
    final author = json['author'] is Map
        ? Map<String, dynamic>.from(json['author'] as Map)
        : const <String, dynamic>{};
    return PluginComment(
      id: json['id']?.toString() ?? '',
      authorName: author['name']?.toString() ?? '匿名',
      authorAvatar: author['avatar']?.toString() ?? '',
      body: json['body']?.toString() ?? '',
      date: json['date']?.toString() ?? '',
      likes: (json['likes'] as num?)?.toInt() ?? 0,
      replyCount: (json['replyCount'] as num?)?.toInt() ?? 0,
      repliesAvailable: json['repliesAvailable'] == true,
      replies: (json['replies'] as List?)
              ?.whereType<Map>()
              .map((e) => PluginComment.fromJson(Map<String, dynamic>.from(e)))
              .toList(growable: false) ??
          const [],
    );
  }
}

class PluginCommentPage {
  final List<PluginComment> items;
  final bool hasNext;

  const PluginCommentPage({required this.items, required this.hasNext});

  factory PluginCommentPage.fromJson(Map<String, dynamic> json) {
    return PluginCommentPage(
      items: (json['items'] as List?)
              ?.whereType<Map>()
              .map((e) => PluginComment.fromJson(Map<String, dynamic>.from(e)))
              .toList(growable: false) ??
          const [],
      hasNext: json['hasNext'] == true,
    );
  }
}

class PluginFavoriteFolder {
  final String id;
  final String name;
  final int? count;

  const PluginFavoriteFolder({
    required this.id,
    required this.name,
    this.count,
  });

  factory PluginFavoriteFolder.fromJson(Map<String, dynamic> json) {
    final rawId = json['id'] ?? json['key'] ?? json['value'];
    final id = rawId?.toString() ?? '';
    final rawName = json['name'] ?? json['label'] ?? json['title'];
    final name = (rawName?.toString().trim().isNotEmpty == true)
        ? rawName.toString().trim()
        : id;
    final rawCount = json['count'];
    final count = rawCount is num ? rawCount.toInt() : null;
    return PluginFavoriteFolder(id: id, name: name, count: count);
  }
}

class PluginInteractionResult {
  final bool ok;
  final bool? favorited;
  final bool? subscribed;
  final String message;

  const PluginInteractionResult({
    this.ok = true,
    this.favorited,
    this.subscribed,
    this.message = '',
  });

  factory PluginInteractionResult.fromJson(Map<String, dynamic> json) {
    final rawFav =
        json.containsKey('favorited') ? json['favorited'] : json['isFavorited'];
    final rawSub =
        json.containsKey('subscribed') ? json['subscribed'] : json['isSubscribed'];
    return PluginInteractionResult(
      ok: json['ok'] != false,
      favorited: rawFav is bool ? rawFav : null,
      subscribed: rawSub is bool ? rawSub : null,
      message: json['message']?.toString() ?? '',
    );
  }
}

class PluginWorkDetail {
  final String id;
  final String title;
  final String subtitle;
  final String url;
  final String cover;
  final double? coverAspect;
  final List<String> authors;
  final String uploader;
  final String description;
  final String category;
  final String language;
  final int? pages;
  final int? views;
  final String uploaded;
  final String likes;
  final String mediaKind;
  final PluginMediaType? mediaType;
  final List<PluginChapter>? chapters;
  final String? singleChapterId;
  final List<PluginTagGroup> tags;
  final PluginSearchTarget? authorSearch;
  final String seriesTitle;
  final List<PluginWorkItem> series;
  final List<PluginWorkItem> related;
  final bool? isFavorited;
  final String? favoriteFolderId;
  final bool? isSubscribed;

  const PluginWorkDetail({
    required this.id,
    required this.title,
    this.subtitle = '',
    this.url = '',
    this.cover = '',
    this.coverAspect,
    this.authors = const [],
    this.uploader = '',
    this.description = '',
    this.category = '',
    this.language = '',
    this.pages,
    this.views,
    this.uploaded = '',
    this.likes = '',
    this.mediaKind = '',
    this.mediaType,
    this.chapters,
    this.singleChapterId,
    this.tags = const [],
    this.authorSearch,
    this.seriesTitle = '',
    this.series = const [],
    this.related = const [],
    this.isFavorited,
    this.favoriteFolderId,
    this.isSubscribed,
  });

  List<PluginChapter> get effectiveChapters {
    if (chapters != null && chapters!.isNotEmpty) return chapters!;
    final cid = singleChapterId ?? id;
    if (cid.isEmpty) return const [];
    return [PluginChapter(id: cid, title: '正文 / 全集')];
  }

  factory PluginWorkDetail.fromJson(Map<String, dynamic> json) {
    final rawTags = json['tags'];
    final tagGroups = <PluginTagGroup>[];
    if (rawTags is List) {
      final flat = <PluginTagItem>[];
      for (final e in rawTags) {
        if (e is Map && e.containsKey('tags')) {
          tagGroups.add(PluginTagGroup.fromJson(Map<String, dynamic>.from(e)));
        } else if (e is String && e.trim().isNotEmpty) {
          flat.add(PluginTagItem(name: e.trim(), keyword: e.trim()));
        } else if (e is Map) {
          flat.add(PluginTagItem.fromJson(Map<String, dynamic>.from(e)));
        }
      }
      if (flat.isNotEmpty) {
        tagGroups.add(PluginTagGroup(namespace: 'tag', label: '标签', tags: flat));
      }
    }
    final rawFavorited = json.containsKey('isFavorited')
        ? json['isFavorited']
        : json['favorited'];
    final rawSubscribed = json.containsKey('isSubscribed')
        ? json['isSubscribed']
        : json['subscribed'];
    final rawFolderId = json['favoriteFolderId'] ?? json['folderId'];
    final folderIdStr = rawFolderId?.toString().trim() ?? '';
    final rawAspect = json['coverAspect'];
    final aspectVal = rawAspect is num ? rawAspect.toDouble() : null;
    final coverAspect =
        (aspectVal != null && aspectVal.isFinite && aspectVal > 0.2 && aspectVal < 5.0)
            ? aspectVal
            : null;
    return PluginWorkDetail(
      id: json['id']?.toString() ?? '',
      title: json['title']?.toString() ?? '',
      subtitle: json['subtitle']?.toString() ?? '',
      url: json['url']?.toString() ?? '',
      cover: json['cover']?.toString() ?? '',
      coverAspect: coverAspect,
      authors: (json['authors'] as List?)
              ?.map((e) => e.toString())
              .where((e) => e.isNotEmpty)
              .toList(growable: false) ??
          const [],
      uploader: json['uploader']?.toString() ?? '',
      description: json['description']?.toString() ?? '',
      category: json['category']?.toString() ?? '',
      language: json['language']?.toString() ?? '',
      pages: (json['pages'] as num?)?.toInt(),
      views: (json['views'] as num?)?.toInt(),
      uploaded: json['uploaded']?.toString() ?? '',
      likes: json['likes']?.toString() ?? '',
      mediaKind: json['mediaKind']?.toString() ?? '',
      mediaType: PluginMediaType.tryParseConcrete(
        (json['mediaType'] ?? json['mediaKind'])?.toString(),
      ),
      chapters: json['chapters'] is List
          ? (json['chapters'] as List)
              .whereType<Map>()
              .map((e) => PluginChapter.fromJson(Map<String, dynamic>.from(e)))
              .toList(growable: false)
          : null,
      singleChapterId: json['singleChapterId']?.toString(),
      tags: tagGroups,
      authorSearch: PluginSearchTarget.fromJson(json['authorSearch']),
      seriesTitle: json['seriesTitle']?.toString() ?? '',
      series: json['series'] is List
          ? (json['series'] as List)
              .whereType<Map>()
              .map((e) => PluginWorkItem.fromJson(Map<String, dynamic>.from(e)))
              .where((it) => it.id.isNotEmpty)
              .toList(growable: false)
          : const [],
      related: json['related'] is List
          ? (json['related'] as List)
              .whereType<Map>()
              .map((e) => PluginWorkItem.fromJson(Map<String, dynamic>.from(e)))
              .where((it) => it.id.isNotEmpty)
              .toList(growable: false)
          : const [],
      isFavorited: rawFavorited is bool ? rawFavorited : null,
      favoriteFolderId: folderIdStr.isNotEmpty ? folderIdStr : null,
      isSubscribed: rawSubscribed is bool ? rawSubscribed : null,
    );
  }
}

class PluginImageTransform {
  final String type; // 'unscramble-strips'
  final int segments;

  const PluginImageTransform({required this.type, required this.segments});

  static PluginImageTransform? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final type = map['type']?.toString() ?? '';
    final segments = (map['segments'] as num?)?.toInt() ?? 0;
    if (type.isEmpty || segments <= 0) return null;
    return PluginImageTransform(type: type, segments: segments);
  }
}

class PluginImageDecrypt {
  final String type; // 'aes-cbc' | 'xor'
  final String keyBase64;
  final String ivBase64;
  final int offset;
  final int maxBytes;

  const PluginImageDecrypt({
    required this.type,
    this.keyBase64 = '',
    this.ivBase64 = '',
    this.offset = 0,
    this.maxBytes = 0,
  });

  static PluginImageDecrypt? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final type = (map['type']?.toString() ?? '').toLowerCase();
    if (type != 'aes-cbc' && type != 'xor') return null;
    final rawOffset = (map['offset'] as num?)?.toInt() ?? 0;
    final rawMaxBytes = (map['maxBytes'] as num?)?.toInt() ?? 0;
    return PluginImageDecrypt(
      type: type,
      keyBase64: map['keyBase64']?.toString() ?? map['key']?.toString() ?? '',
      ivBase64: map['ivBase64']?.toString() ?? map['iv']?.toString() ?? '',
      offset: rawOffset < 0 ? 0 : rawOffset,
      maxBytes: rawMaxBytes < 0 ? 0 : rawMaxBytes,
    );
  }

  Map<String, dynamic> toJson() => {
        'type': type,
        if (keyBase64.isNotEmpty) 'keyBase64': keyBase64,
        if (ivBase64.isNotEmpty) 'ivBase64': ivBase64,
        if (offset != 0) 'offset': offset,
        if (maxBytes > 0) 'maxBytes': maxBytes,
      };
}

class PluginPageImage {
  final String url;
  final String token;
  final Map<String, String> headers;
  final int? width;
  final int? height;
  final String cacheKey;
  final PluginImageTransform? transform;
  final PluginImageDecrypt? decrypt;

  const PluginPageImage({
    this.url = '',
    this.token = '',
    this.headers = const {},
    this.width,
    this.height,
    this.cacheKey = '',
    this.transform,
    this.decrypt,
  });

  factory PluginPageImage.fromJson(Map<String, dynamic> json) {
    final headers = <String, String>{};
    if (json['headers'] is Map) {
      (json['headers'] as Map).forEach((k, v) {
        if (k != null && v != null) headers[k.toString()] = v.toString();
      });
    }
    return PluginPageImage(
      url: json['url']?.toString() ?? '',
      token: json['token']?.toString() ?? '',
      headers: headers,
      width: (json['width'] as num?)?.toInt(),
      height: (json['height'] as num?)?.toInt(),
      cacheKey: json['cacheKey']?.toString() ?? '',
      transform: PluginImageTransform.fromJson(json['transform']),
      decrypt: PluginImageDecrypt.fromJson(json['decrypt']),
    );
  }
}

class PluginTextChapter {
  final String title;
  final List<String> paragraphs;

  const PluginTextChapter({
    required this.title,
    required this.paragraphs,
  });

  factory PluginTextChapter.fromJson(Map<String, dynamic> json) {
    return PluginTextChapter(
      title: json['title']?.toString() ?? '',
      paragraphs: (json['paragraphs'] as List?)
              ?.map((e) => e.toString())
              .where((e) => e.trim().isNotEmpty)
              .toList(growable: false) ??
          const [],
    );
  }
}

@immutable
class PluginHlsEnvelope {
  static const int maxManifestBytes = 4 * 1024 * 1024;
  static const int maxKeys = 64;
  static const int maxKeyValueBytes = 4 * 1024;

  final String manifest;
  final Map<String, String> keys;

  const PluginHlsEnvelope({
    required this.manifest,
    this.keys = const {},
  });

  static PluginHlsEnvelope? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final manifest = raw['manifest'];
    if (manifest is! String || manifest.isEmpty) return null;
    if (!manifest.trimLeft().startsWith('#EXTM3U')) return null;
    if (utf8.encode(manifest).length > maxManifestBytes) return null;

    final parsedKeys = <String, String>{};
    final rawKeys = raw['keys'];
    if (rawKeys is Map) {
      for (final entry in rawKeys.entries) {
        if (parsedKeys.length >= maxKeys) break;
        final k = entry.key;
        final v = entry.value;
        if (k is String &&
            v is String &&
            k.isNotEmpty &&
            v.trim().isNotEmpty &&
            utf8.encode(v.trim()).length <= maxKeyValueBytes) {
          parsedKeys[k] = v;
        }
      }
    }
    return PluginHlsEnvelope(
      manifest: manifest,
      keys: Map<String, String>.unmodifiable(parsedKeys),
    );
  }

  Map<String, dynamic> toJson() => {
        'manifest': manifest,
        if (keys.isNotEmpty) 'keys': keys,
      };
}

class PluginVideoSource {
  final String quality;
  final String label;
  final String url;
  final String format; // 'mp4' | 'hls'
  final Map<String, String> headers;
  final List<String> fallbackHosts;
  final bool preferred;
  final PluginHlsEnvelope? hls;

  const PluginVideoSource({
    required this.quality,
    required this.label,
    required this.url,
    required this.format,
    this.headers = const {},
    this.fallbackHosts = const [],
    this.preferred = false,
    this.hls,
  });

  bool get isAudioOnly =>
      const {'mp3', 'm4a', 'wav', 'flac', 'ogg', 'aac'}.contains(format.toLowerCase());

  static List<String> _parseFallbackHosts(dynamic raw, String sourceUrl) {
    if (raw is List) {
      return raw
          .map((e) => e?.toString().trim() ?? '')
          .where((e) => e.isNotEmpty)
          .toList(growable: false);
    }
    if (raw is Map) {
      final sourceHost = Uri.tryParse(sourceUrl.trim())?.host.toLowerCase() ?? '';
      if (sourceHost.isEmpty) return const [];
      for (final entry in raw.entries) {
        final key = entry.key?.toString().trim().toLowerCase() ?? '';
        if (key != sourceHost) continue;
        final value = entry.value;
        if (value is List) {
          return value
              .map((e) => e?.toString().trim() ?? '')
              .where((e) => e.isNotEmpty)
              .toList(growable: false);
        }
        return const [];
      }
      return const [];
    }
    return const [];
  }

  factory PluginVideoSource.fromJson(Map<String, dynamic> json) {
    final headers = <String, String>{};
    if (json['headers'] is Map) {
      (json['headers'] as Map).forEach((k, v) {
        if (k != null && v != null) headers[k.toString()] = v.toString();
      });
    }
    final url = json['url']?.toString() ?? '';
    return PluginVideoSource(
      quality: json['quality']?.toString() ?? '',
      label: json['label']?.toString() ?? json['quality']?.toString() ?? '',
      url: url,
      format: (json['format']?.toString() ?? 'mp4').toLowerCase(),
      headers: headers,
      fallbackHosts: _parseFallbackHosts(json['fallbackHosts'], url),
      preferred: json['preferred'] == true,
      hls: PluginHlsEnvelope.fromJson(json['hls']),
    );
  }
}

class PluginAccountStatus {
  final bool loggedIn;
  final String username;
  final int checkedAtMs;

  const PluginAccountStatus({
    required this.loggedIn,
    this.username = '',
    this.checkedAtMs = 0,
  });
}

@immutable
class PluginLogEntry {
  final DateTime timestamp;
  final String level;
  final String message;

  const PluginLogEntry({
    required this.timestamp,
    required this.level,
    required this.message,
  });
}
