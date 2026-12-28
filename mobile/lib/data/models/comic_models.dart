import '../../core/utils/opencc_converter.dart';

String sanitizePersistCoverUrl(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '';
  final uri = Uri.tryParse(trimmed);
  if (uri == null) return trimmed;
  final path = uri.path;
  if (!path.startsWith('/api/v2/media/') && !path.startsWith('/api/v2/library/')) {
    return trimmed;
  }
  if (!uri.hasQuery) return path;
  final filtered = Map<String, String>.from(uri.queryParameters)..remove('token');
  if (filtered.isEmpty) return path;
  return Uri(path: path, queryParameters: filtered).toString();
}

class ComicSummary {
  final String albumId;
  final String title;
  final String author;
  final String category;
  final List<String> tags;
  final String coverUrl;
  final List<String> coverFallbacks;
  final Map<String, String> coverHeaders;

  const ComicSummary({
    required this.albumId,
    required this.title,
    this.author = '',
    this.category = '',
    this.tags = const [],
    required this.coverUrl,
    this.coverFallbacks = const [],
    this.coverHeaders = const {},
  });

  ComicSummary copyWith({List<String>? tags}) => ComicSummary(
        albumId: albumId,
        title: title,
        author: author,
        category: category,
        tags: tags ?? this.tags,
        coverUrl: coverUrl,
        coverFallbacks: coverFallbacks,
        coverHeaders: coverHeaders,
      );
}

enum BlockRuleScope { all, tag, author, title }

class BlockRuleVariant {
  final String lower;
  final RegExp? wordRegex;

  const BlockRuleVariant({required this.lower, this.wordRegex});
}

class ParsedBlockRule {
  final String raw;
  final BlockRuleScope scope;
  final bool exact;
  final String term;
  final List<BlockRuleVariant> variants;

  const ParsedBlockRule({
    required this.raw,
    required this.scope,
    required this.exact,
    required this.term,
    required this.variants,
  });
}

final RegExp _kScopePrefixRe = RegExp(
  r'^(?:(tag|tags|标签|標籤)\s*[:：]|(author|作者)\s*[:：]|(title|标题|標題|作品)\s*[:：])',
  caseSensitive: false,
);
final RegExp _kShortAsciiRe = RegExp(r'^[a-z0-9]{1,3}$');
final RegExp _kMultiSpaceRe = RegExp(r'\s+');
final RegExp _kLeadingHashRe = RegExp(r'^[#＃]+\s*');
final RegExp _kAuthorSplitRe = RegExp(r'[,，、/]+');

String normalizeHalfWidth(String text) {
  if (text.isEmpty) return '';
  final buf = StringBuffer();
  var changed = false;
  for (var i = 0; i < text.length; i++) {
    final code = text.codeUnitAt(i);
    if (code == 0x3000) {
      buf.writeCharCode(0x20);
      changed = true;
    } else if (code >= 0xFF01 && code <= 0xFF5E) {
      buf.writeCharCode(code - 0xFEE0);
      changed = true;
    } else {
      buf.writeCharCode(code);
    }
  }
  final base = changed ? buf.toString() : text;
  return base.replaceAll(_kMultiSpaceRe, ' ').trim();
}

String stripLeadingHashes(String text) {
  return normalizeHalfWidth(text).replaceFirst(_kLeadingHashRe, '').trim();
}

List<String> _buildBlockTextVariants(String text) {
  final norm = normalizeHalfWidth(text);
  if (norm.isEmpty) return const [];
  final rawLower = norm.toLowerCase();
  final convLower = normalizeHalfWidth(OpenCcManager.instance.convert(norm)).toLowerCase();
  if (convLower.isEmpty || convLower == rawLower) return [rawLower];
  return [rawLower, convLower];
}

bool isSameCanonicalTag(String a, String b) {
  final va = _buildBlockTextVariants(stripLeadingHashes(a));
  final vb = _buildBlockTextVariants(stripLeadingHashes(b));
  if (va.isEmpty || vb.isEmpty) return false;
  final setB = vb.toSet();
  return va.any(setB.contains);
}

String? findMatchingBlockRule(
  List<String> blockedTags,
  String term,
  BlockRuleScope scope,
) {
  final termVariants = _buildBlockTextVariants(stripLeadingHashes(term));
  if (termVariants.isEmpty) return null;
  final termSet = termVariants.toSet();
  for (final raw in blockedTags) {
    final parsed = parseBlockRule(raw);
    if (parsed == null) continue;
    if (parsed.scope != BlockRuleScope.all && parsed.scope != scope) continue;
    if (parsed.variants.any((v) => termSet.contains(v.lower))) {
      return raw;
    }
  }
  return null;
}

ParsedBlockRule? parseBlockRule(String rawInput) {
  var work = normalizeHalfWidth(rawInput);
  if (work.isEmpty) return null;

  var exact = false;
  var scope = BlockRuleScope.all;

  if (work.startsWith('=')) {
    exact = true;
    work = work.substring(1).trim();
  }

  final scopeMatch = _kScopePrefixRe.firstMatch(work);
  if (scopeMatch != null) {
    if (scopeMatch.group(1) != null) {
      scope = BlockRuleScope.tag;
    } else if (scopeMatch.group(2) != null) {
      scope = BlockRuleScope.author;
    } else if (scopeMatch.group(3) != null) {
      scope = BlockRuleScope.title;
    }
    work = work.substring(scopeMatch.end).trim();
  }

  if (work.startsWith('=')) {
    exact = true;
    work = work.substring(1).trim();
  }

  work = stripLeadingHashes(work);
  if (work.isEmpty) return null;

  final variants = _buildBlockTextVariants(work).map((lower) {
    RegExp? wordRe;
    if (!exact && _kShortAsciiRe.hasMatch(lower)) {
      wordRe = RegExp('(?:^|[^a-z0-9])${RegExp.escape(lower)}(?:\$|[^a-z0-9])', caseSensitive: false);
    }
    return BlockRuleVariant(lower: lower, wordRegex: wordRe);
  }).toList(growable: false);

  if (variants.isEmpty) return null;
  return ParsedBlockRule(
    raw: rawInput.trim(),
    scope: scope,
    exact: exact,
    term: work,
    variants: variants,
  );
}

String formatScopedBlockRule(
  String rawInput, {
  BlockRuleScope scope = BlockRuleScope.all,
  bool exact = false,
}) {
  final parsed = parseBlockRule(rawInput);
  if (parsed == null) return '';
  final finalScope = parsed.scope != BlockRuleScope.all ? parsed.scope : scope;
  final finalExact = exact || parsed.exact;
  final prefix = switch (finalScope) {
    BlockRuleScope.all => '',
    BlockRuleScope.tag => 'tag:',
    BlockRuleScope.author => 'author:',
    BlockRuleScope.title => 'title:',
  };
  return '$prefix${finalExact ? '=' : ''}${parsed.term}';
}

List<ParsedBlockRule> compileBlockRules(List<String> blockedTags) {
  if (blockedTags.isEmpty) return const [];
  final rules = <ParsedBlockRule>[];
  for (final raw in blockedTags) {
    final parsed = parseBlockRule(raw);
    if (parsed != null) rules.add(parsed);
  }
  return rules;
}

bool _fieldMatchesRule(List<String> values, ParsedBlockRule rule, {required bool isTokenList}) {
  if (values.isEmpty) return false;
  for (final rawVal in values) {
    final candidates = _buildBlockTextVariants(rawVal);
    if (candidates.isEmpty) continue;
    for (final rv in rule.variants) {
      for (final cv in candidates) {
        if (rule.exact) {
          if (cv == rv.lower) return true;
        } else if (rv.wordRegex != null) {
          if (isTokenList ? (cv == rv.lower || rv.wordRegex!.hasMatch(cv)) : rv.wordRegex!.hasMatch(cv)) {
            return true;
          }
        } else if (cv.contains(rv.lower)) {
          return true;
        }
      }
    }
  }
  return false;
}

ParsedBlockRule? matchComicWithCompiledRules({
  required String title,
  required List<String> authors,
  required List<String> tags,
  required String category,
  required List<ParsedBlockRule> rules,
}) {
  if (rules.isEmpty) return null;
  final titleValues = title.trim().isNotEmpty ? [title] : const <String>[];
  final authorValues = <String>[];
  for (final a in authors) {
    final clean = a.trim();
    if (clean.isEmpty) continue;
    for (final part in clean.split(_kAuthorSplitRe)) {
      final p = part.trim();
      if (p.isNotEmpty) authorValues.add(p);
    }
    authorValues.add(clean);
  }
  final tagValues = tags.map(stripLeadingHashes).where((t) => t.isNotEmpty).toList(growable: false);
  final categoryValues = category.trim().isNotEmpty ? [category.trim()] : const <String>[];

  for (final rule in rules) {
    switch (rule.scope) {
      case BlockRuleScope.title:
        if (_fieldMatchesRule(titleValues, rule, isTokenList: false)) return rule;
        break;
      case BlockRuleScope.author:
        if (_fieldMatchesRule(authorValues, rule, isTokenList: true)) return rule;
        break;
      case BlockRuleScope.tag:
        if (_fieldMatchesRule(tagValues, rule, isTokenList: true)) return rule;
        break;
      case BlockRuleScope.all:
        if (_fieldMatchesRule(tagValues, rule, isTokenList: true) ||
            _fieldMatchesRule(titleValues, rule, isTokenList: false) ||
            _fieldMatchesRule(authorValues, rule, isTokenList: true) ||
            _fieldMatchesRule(categoryValues, rule, isTokenList: true)) {
          return rule;
        }
        break;
    }
  }
  return null;
}

ParsedBlockRule? matchBlockedComic(ComicSummary album, List<String> blockedTags) {
  final rules = compileBlockRules(blockedTags);
  if (rules.isEmpty) return null;
  return matchComicWithCompiledRules(
    title: album.title,
    authors: album.author.isNotEmpty ? [album.author] : const [],
    tags: album.tags,
    category: album.category,
    rules: rules,
  );
}

ParsedBlockRule? matchBlockedDetail(ComicDetail detail, List<String> blockedTags) {
  final rules = compileBlockRules(blockedTags);
  if (rules.isEmpty) return null;
  return matchComicWithCompiledRules(
    title: detail.title,
    authors: detail.authors,
    tags: detail.tags,
    category: '',
    rules: rules,
  );
}

bool matchesBlockedTags(ComicSummary album, List<String> blockedTags) {
  return matchBlockedComic(album, blockedTags) != null;
}

final RegExp _kCommentNonWordRe = RegExp(r'[^\p{L}\p{N}]+', unicode: true);
final RegExp _kCommentUserPrefixRe = RegExp(
  r'^(?:user|用户|用戶)\s*[:：]\s*',
  caseSensitive: false,
);
final RegExp _kLeadingEqualsRe = RegExp(r'^[=＝]+');
const int _kCommentRuleMaxRunes = 120;
const int _kSpamCompactMinLen = 6;
const int _kSpamFuzzyRuleMinLen = 12;
const int _kSpamFuzzyCandMinLen = 10;
const double _kSpamFuzzyMinLenRatio = 0.65;
const double _kSpamFuzzyDiceThreshold = 0.72;

String _takeRunes(String text, int maxRunes) {
  if (maxRunes <= 0 || text.isEmpty) return '';
  final runes = text.runes;
  if (runes.length <= maxRunes) return text;
  return String.fromCharCodes(runes.take(maxRunes));
}

String compactCommentText(String text) {
  if (text.isEmpty) return '';
  return text.replaceAll(_kCommentNonWordRe, '');
}

double commentBigramDiceSimilarity(String a, String b) {
  final ra = a.runes.toList(growable: false);
  final rb = b.runes.toList(growable: false);
  if (ra.length < 2 || rb.length < 2) return 0.0;
  final counts = <String, int>{};
  for (var i = 0; i < ra.length - 1; i++) {
    final key = '${ra[i]}:${ra[i + 1]}';
    counts[key] = (counts[key] ?? 0) + 1;
  }
  var intersection = 0;
  for (var i = 0; i < rb.length - 1; i++) {
    final key = '${rb[i]}:${rb[i + 1]}';
    final left = counts[key];
    if (left != null && left > 0) {
      intersection++;
      counts[key] = left - 1;
    }
  }
  return (2.0 * intersection) / ((ra.length - 1) + (rb.length - 1));
}

String buildCommentContentBlockRule(String rawContent) {
  final norm = normalizeHalfWidth(rawContent);
  if (norm.isEmpty) return '';
  final capped = _takeRunes(norm, _kCommentRuleMaxRunes).trim();
  if (capped.isEmpty) return '';
  final compactLen = compactCommentText(capped.toLowerCase()).runes.length;
  if (compactLen < 4) {
    return '=$capped';
  }
  if (_kLeadingEqualsRe.hasMatch(capped)) {
    final stripped = capped.replaceFirst(_kLeadingEqualsRe, '').trim();
    if (compactCommentText(stripped.toLowerCase()).runes.length >= 4) {
      return stripped;
    }
    return '=$capped';
  }
  if (_kCommentUserPrefixRe.hasMatch(capped)) {
    final stripped = capped.replaceFirst(_kCommentUserPrefixRe, '').trim();
    if (compactCommentText(stripped.toLowerCase()).runes.length >= 4) {
      return stripped;
    }
    return '=$capped';
  }
  return capped;
}

String buildCommentUserBlockRule(String rawUsername) {
  final clean = normalizeHalfWidth(rawUsername);
  return clean.isEmpty ? '' : 'user:$clean';
}

String formatCommentBlockRuleLabel(String rule, {int maxChars = 24}) {
  final clean = normalizeHalfWidth(rule);
  if (clean.isEmpty) return '';
  String prefix = '';
  String body = clean;
  if (clean.startsWith('=')) {
    body = clean.substring(1).trim();
  } else if (_kCommentUserPrefixRe.hasMatch(clean)) {
    prefix = '@';
    body = clean.replaceFirst(_kCommentUserPrefixRe, '').trim();
  }
  final display = '$prefix$body';
  if (display.runes.length > maxChars) {
    return '${_takeRunes(display, maxChars)}…';
  }
  return display;
}

/// Returns the first matching comment-block rule (case-insensitive,
/// half-width normalized, OpenCC Traditional<->Simplified tolerant,
/// plus anti-obfuscation compact match and near-duplicate spam detection),
/// or null.
String? matchCommentBlockedKeyword(
  String content,
  List<String> keywords, {
  String username = '',
}) {
  if (keywords.isEmpty) return null;
  final contentVariants = _buildBlockTextVariants(content);
  final userVariants =
      username.trim().isNotEmpty ? _buildBlockTextVariants(username) : const <String>[];
  if (contentVariants.isEmpty && userVariants.isEmpty) return null;

  final contentCompacts = contentVariants
      .map(compactCommentText)
      .where((s) => s.isNotEmpty)
      .toSet()
      .toList(growable: false);
  final userCompacts = userVariants
      .map(compactCommentText)
      .where((s) => s.isNotEmpty)
      .toSet()
      .toList(growable: false);

  for (final raw in keywords) {
    final clean = normalizeHalfWidth(raw);
    if (clean.isEmpty) continue;

    // Case 1: Exact content rule (=term)
    if (clean.startsWith('=')) {
      final term = clean.substring(1).trim();
      if (term.isEmpty || contentVariants.isEmpty) continue;
      final kwVariants = _buildBlockTextVariants(term);
      final kwCompacts = kwVariants
          .map(compactCommentText)
          .where((s) => s.isNotEmpty)
          .toSet()
          .toList(growable: false);
      if (contentVariants.any((cv) => kwVariants.contains(cv)) ||
          (kwCompacts.isNotEmpty &&
              contentCompacts.any((cc) => kwCompacts.contains(cc)))) {
        return clean;
      }
      continue;
    }

    // Case 2: Exact username rule (user:name)
    if (_kCommentUserPrefixRe.hasMatch(clean)) {
      final targetUser = clean.replaceFirst(_kCommentUserPrefixRe, '').trim();
      if (targetUser.isEmpty || userVariants.isEmpty) continue;
      final kwVariants = _buildBlockTextVariants(targetUser);
      if (userVariants.any((uv) => kwVariants.contains(uv))) {
        return clean;
      }
      continue;
    }

    // Case 3: Plain keyword / spam content rule
    final kwVariants = _buildBlockTextVariants(clean);
    // Layer 1: direct substring on content or username
    for (final kv in kwVariants) {
      if (contentVariants.any((c) => c.contains(kv)) ||
          userVariants.any((u) => u.contains(kv))) {
        return clean;
      }
    }

    // Layer 2: anti-obfuscation compact substring (strips punctuation/spaces/zero-width)
    final kwCompacts = kwVariants
        .map(compactCommentText)
        .where((s) => s.runes.length >= _kSpamCompactMinLen)
        .toSet()
        .toList(growable: false);
    if (kwCompacts.isEmpty) continue;

    for (final kc in kwCompacts) {
      if (contentCompacts.any((cc) => cc.contains(kc)) ||
          userCompacts.any((uc) => uc.contains(kc))) {
        return clean;
      }
    }

    // Layer 3: near-duplicate spam clone detection (bigram Dice similarity on content)
    for (final kc in kwCompacts) {
      final kcLen = kc.runes.length;
      if (kcLen < _kSpamFuzzyRuleMinLen) continue;
      for (final cc in contentCompacts) {
        final ccLen = cc.runes.length;
        if (ccLen < _kSpamFuzzyCandMinLen) continue;
        final minLen = kcLen < ccLen ? kcLen : ccLen;
        final maxLen = kcLen > ccLen ? kcLen : ccLen;
        if (minLen / maxLen < _kSpamFuzzyMinLenRatio) continue;
        if (commentBigramDiceSimilarity(cc, kc) >= _kSpamFuzzyDiceThreshold) {
          return clean;
        }
      }
    }
  }
  return null;
}

List<ComicSummary> filterBlockedComics(List<ComicSummary> albums, List<String> blockedTags) {
  if (blockedTags.isEmpty || albums.isEmpty) return albums;
  final rules = compileBlockRules(blockedTags);
  if (rules.isEmpty) return albums;
  return albums
      .where(
        (a) =>
            matchComicWithCompiledRules(
              title: a.title,
              authors: a.author.isNotEmpty ? [a.author] : const [],
              tags: a.tags,
              category: a.category,
              rules: rules,
            ) ==
            null,
      )
      .toList();
}

List<NovelSummaryModel> filterBlockedNovels(List<NovelSummaryModel> novels, List<String> blockedTags) {
  if (blockedTags.isEmpty || novels.isEmpty) return novels;
  final rules = compileBlockRules(blockedTags);
  if (rules.isEmpty) return novels;
  return novels
      .where(
        (n) =>
            matchComicWithCompiledRules(
              title: n.name,
              authors: n.author.isNotEmpty ? [n.author] : const [],
              tags: const [],
              category: '',
              rules: rules,
            ) ==
            null,
      )
      .toList();
}

class ComicEpisode {
  final String photoId;
  final int index;
  final String name;

  const ComicEpisode({
    required this.photoId,
    required this.index,
    required this.name,
  });
}

class ComicDetail {
  final String albumId;
  final String title;
  final List<String> authors;
  final List<String> works;
  final List<String> actors;
  final List<String> tags;
  final String description;
  final String views;
  final String likes;
  final int commentCount;
  final int pageCount;
  final String pubDate;
  final String updateDate;
  final String coverUrl;
  final List<String> coverFallbacks;
  final List<ComicEpisode> episodes;
  final List<ComicSummary> related;
  final bool isFavorite;
  final bool liked;

  const ComicDetail({
    required this.albumId,
    required this.title,
    this.authors = const [],
    this.works = const [],
    this.actors = const [],
    this.tags = const [],
    this.description = '',
    this.views = '0',
    this.likes = '0',
    this.commentCount = 0,
    this.pageCount = 0,
    this.pubDate = '',
    this.updateDate = '',
    required this.coverUrl,
    this.coverFallbacks = const [],
    this.episodes = const [],
    this.related = const [],
    this.isFavorite = false,
    this.liked = false,
  });
}

class ChapterImageItem {
  final int index;
  final String url;
  final int scrambleId;
  final String? localPath;

  const ChapterImageItem({
    required this.index,
    required this.url,
    this.scrambleId = 0,
    this.localPath,
  });
}

class CommentReplyModel {
  final String cid;
  final String username;
  final String content;
  final String addtime;

  const CommentReplyModel({
    required this.cid,
    required this.username,
    required this.content,
    required this.addtime,
  });
}

class CommentItemModel {
  final String cid;
  final String albumId;
  final String username;
  final String levelName;
  final String content;
  final String likes;
  final String addtime;
  final bool spoiler;
  final List<CommentReplyModel> replies;

  const CommentItemModel({
    required this.cid,
    this.albumId = '',
    required this.username,
    this.levelName = '',
    required this.content,
    this.likes = '0',
    required this.addtime,
    this.spoiler = false,
    this.replies = const [],
  });
}

/// Safely converts dynamic JSON values (int, double, or numeric String) to [int].
int parseJsonInt(dynamic value, [int fallback = 0]) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return fallback;
    return int.tryParse(trimmed) ?? double.tryParse(trimmed)?.toInt() ?? fallback;
  }
  return fallback;
}

/// Safely converts dynamic JSON values (int, double, or numeric String) to [double].
double parseJsonDouble(dynamic value, [double fallback = 0]) {
  if (value is num) return value.toDouble();
  if (value is String) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return fallback;
    return double.tryParse(trimmed) ?? fallback;
  }
  return fallback;
}

class UserAccountStatus {
  final bool isLoggedIn;
  final String uid;
  final String username;
  final String levelName;
  final int level;
  final int coin;
  final String exp;
  final double expPercent;
  final int favoritesCount;
  final int favoritesMax;

  const UserAccountStatus({
    this.isLoggedIn = false,
    this.uid = '',
    this.username = '',
    this.levelName = '',
    this.level = 1,
    this.coin = 0,
    this.exp = '0',
    this.expPercent = 0,
    this.favoritesCount = 0,
    this.favoritesMax = 0,
  });

  static const empty = UserAccountStatus();

  Map<String, dynamic> toJson() => {
        'is_logged_in': isLoggedIn,
        'uid': uid,
        'username': username,
        'level_name': levelName,
        'level': level,
        'coin': coin,
        'exp': exp,
        'exp_percent': expPercent,
        'album_favorites': favoritesCount,
        'album_favorites_max': favoritesMax,
      };

  factory UserAccountStatus.fromJson(Map<String, dynamic> json) => UserAccountStatus(
        isLoggedIn: json['is_logged_in'] == true || '${json['username'] ?? ''}'.isNotEmpty,
        uid: '${json['uid'] ?? ''}',
        username: '${json['username'] ?? ''}',
        levelName: '${json['level_name'] ?? ''}',
        level: parseJsonInt(json['level'], 1),
        coin: parseJsonInt(json['coin']),
        exp: '${json['exp'] ?? '0'}',
        expPercent: parseJsonDouble(json['exp_percent'] ?? json['expPercent']),
        favoritesCount: parseJsonInt(json['album_favorites']),
        favoritesMax: parseJsonInt(json['album_favorites_max']),
      );
}

class FavoriteFolder {
  final String folderId;
  final String name;

  const FavoriteFolder({required this.folderId, required this.name});
}

class FavoriteTagItem {
  final String tag;
  final String updatedAt;

  const FavoriteTagItem({
    required this.tag,
    this.updatedAt = '',
  });

  factory FavoriteTagItem.fromJson(Map<String, dynamic> json) => FavoriteTagItem(
        tag: '${json['tag'] ?? ''}'.trim(),
        updatedAt: '${json['updated_at'] ?? json['updatedAt'] ?? ''}'.trim(),
      );

  Map<String, dynamic> toJson() => {
        'tag': tag,
        'updated_at': updatedAt,
      };
}

class SyncPreferencesResult {
  final List<String> blockedTags;
  final int blockedTagsUpdatedAt;
  final List<String> localFavoriteTags;
  final int localFavoriteTagsUpdatedAt;

  const SyncPreferencesResult({
    this.blockedTags = const [],
    this.blockedTagsUpdatedAt = 0,
    this.localFavoriteTags = const [],
    this.localFavoriteTagsUpdatedAt = 0,
  });
}

class FavoritePageResult {
  final List<ComicSummary> albums;
  final List<FavoriteFolder> folders;
  final int total;
  final int pageCount;

  const FavoritePageResult({
    this.albums = const [],
    this.folders = const [],
    this.total = 0,
    this.pageCount = 1,
  });
}

class CheckinResult {
  final bool alreadyCheckedIn;
  final String message;

  const CheckinResult({
    required this.alreadyCheckedIn,
    required this.message,
  });
}

class CategoryOptionItem {
  final String value;
  final String label;
  final String totalAlbums;

  const CategoryOptionItem({
    required this.value,
    required this.label,
    this.totalAlbums = '',
  });
}

class SubCategoryOptionItem {
  final String cid;
  final String slug;
  final String name;

  const SubCategoryOptionItem({
    this.cid = '',
    required this.slug,
    required this.name,
  });
}

class CategoryBlockItem {
  final String title;
  final List<String> tags;

  const CategoryBlockItem({
    this.title = '',
    this.tags = const [],
  });
}

class CategoryMetaResult {
  final List<CategoryOptionItem> categories;
  final List<String> hotTags;
  final Map<String, List<SubCategoryOptionItem>> subCategories;
  final List<CategoryBlockItem> blocks;

  const CategoryMetaResult({
    this.categories = const [],
    this.hotTags = const [],
    this.subCategories = const {},
    this.blocks = const [],
  });

  static const allowedSearchCategorySlugs = <String>{
    'another_cosplay',
    '3D',
    '禁漫漢化組',
  };

  static const fallbackCategories = [
    CategoryOptionItem(value: '0', label: '全部'),
    CategoryOptionItem(value: 'doujin', label: '同人'),
    CategoryOptionItem(value: 'single', label: '单行本'),
    CategoryOptionItem(value: 'short', label: '短篇'),
    CategoryOptionItem(value: 'hanman', label: '韩漫'),
    CategoryOptionItem(value: 'meiman', label: 'English / 美漫'),
    CategoryOptionItem(value: 'another', label: '其他'),
    CategoryOptionItem(value: 'another_cosplay', label: 'Cosplay'),
    CategoryOptionItem(value: '3D', label: '3D'),
    CategoryOptionItem(value: '禁漫漢化組', label: '禁漫汉化组'),
  ];

  static const fallbackSubCategories = <String, List<SubCategoryOptionItem>>{
    'doujin': [
      SubCategoryOptionItem(slug: 'chinese', name: '汉化'),
      SubCategoryOptionItem(slug: 'japanese', name: '日语'),
      SubCategoryOptionItem(slug: 'CG', name: 'CG'),
      SubCategoryOptionItem(slug: 'no_mosaic', name: '去码'),
      SubCategoryOptionItem(slug: 'coloring', name: '上色'),
    ],
    'single': [
      SubCategoryOptionItem(slug: 'chinese', name: '汉化'),
      SubCategoryOptionItem(slug: 'japanese', name: '日语'),
      SubCategoryOptionItem(slug: 'youth', name: '青年'),
      SubCategoryOptionItem(slug: 'no_mosaic', name: '去码'),
      SubCategoryOptionItem(slug: 'coloring', name: '上色'),
    ],
    'short': [
      SubCategoryOptionItem(slug: 'chinese', name: '汉化'),
      SubCategoryOptionItem(slug: 'japanese', name: '日语'),
      SubCategoryOptionItem(slug: 'no_mosaic', name: '去码'),
      SubCategoryOptionItem(slug: 'coloring', name: '上色'),
    ],
    'another': [
      SubCategoryOptionItem(slug: 'other', name: '其他'),
      SubCategoryOptionItem(slug: '3d', name: '3D'),
      SubCategoryOptionItem(slug: 'cosplay', name: 'Cosplay'),
    ],
    'hanman': [
      SubCategoryOptionItem(slug: 'chinese', name: '汉化'),
    ],
    'meiman': [
      SubCategoryOptionItem(slug: 'irodori', name: 'IRODORI'),
      SubCategoryOptionItem(slug: 'fakku', name: 'FAKKU'),
      SubCategoryOptionItem(slug: '18scan', name: '18scan'),
      SubCategoryOptionItem(slug: 'manhwa', name: 'Manhwa'),
      SubCategoryOptionItem(slug: 'comic', name: 'Comic'),
      SubCategoryOptionItem(slug: 'other', name: 'Other'),
    ],
  };
}

class WeekCategoryOption {
  final String id;
  final String title;
  final String time;

  const WeekCategoryOption({required this.id, required this.title, this.time = ''});
}

class WeekTypeOption {
  final String id;
  final String title;

  const WeekTypeOption({required this.id, required this.title});
}

class WeekMetaResult {
  final List<WeekCategoryOption> categories;
  final List<WeekTypeOption> types;

  const WeekMetaResult({this.categories = const [], this.types = const []});
}

class PagedComicsResult {
  final List<ComicSummary> albums;
  final int total;
  final int pageCount;
  final int pageSize;

  const PagedComicsResult({
    this.albums = const [],
    this.total = 0,
    this.pageCount = 1,
    this.pageSize = 40,
  });
}

class PromoteSection {
  final String id;
  final String title;
  final String slug;
  final String type;
  final String filterVal;
  final List<ComicSummary> albums;

  const PromoteSection({
    this.id = '',
    required this.title,
    this.slug = '',
    this.type = '',
    this.filterVal = '',
    this.albums = const [],
  });

  bool get supportsMore =>
      (type == 'promote' && id.isNotEmpty) ||
      (type == 'category_id' && (slug.isNotEmpty || filterVal.isNotEmpty)) ||
      (type == 'not_in_category_id' && (slug.isNotEmpty || title.isNotEmpty));
}

class DailyDayStatus {
  final int day;
  final String label;
  final bool? signed;
  final bool bonus;

  const DailyDayStatus({
    required this.day,
    required this.label,
    this.signed,
    this.bonus = false,
  });

  factory DailyDayStatus.fromJson(Map<String, dynamic> json) => DailyDayStatus(
        day: parseJsonInt(json['day']),
        label: '${json['label'] ?? json['date'] ?? ''}',
        signed: json['signed'] is bool ? json['signed'] as bool : null,
        bonus: json['bonus'] == true,
      );
}

class DailyCheckinInfo {
  final String dailyId;
  final String eventName;
  final String progressText;
  final int streakDays;
  final bool checkedInToday;
  final String threeDaysCoin;
  final String threeDaysExp;
  final String sevenDaysCoin;
  final String sevenDaysExp;
  final List<DailyDayStatus> days;

  const DailyCheckinInfo({
    this.dailyId = '',
    this.eventName = '每日签到',
    this.progressText = '',
    this.streakDays = 0,
    this.checkedInToday = false,
    this.threeDaysCoin = '',
    this.threeDaysExp = '',
    this.sevenDaysCoin = '',
    this.sevenDaysExp = '',
    this.days = const [],
  });

  factory DailyCheckinInfo.fromJson(Map<String, dynamic> json) {
    final rewards = json['rewards'] is Map
        ? Map<String, dynamic>.from(json['rewards'] as Map)
        : const <String, dynamic>{};
    final rawDays = (json['days'] as List?) ?? const [];
    return DailyCheckinInfo(
      dailyId: '${json['daily_id'] ?? ''}',
      eventName: '${json['event_name'] ?? '每日签到'}',
      progressText: '${json['progress_text'] ?? ''}',
      streakDays: parseJsonInt(json['streak_days']),
      checkedInToday: json['checked_in_today'] == true,
      threeDaysCoin: '${rewards['three_days_coin'] ?? ''}',
      threeDaysExp: '${rewards['three_days_exp'] ?? ''}',
      sevenDaysCoin: '${rewards['seven_days_coin'] ?? ''}',
      sevenDaysExp: '${rewards['seven_days_exp'] ?? ''}',
      days: rawDays
          .whereType<Map>()
          .map((d) => DailyDayStatus.fromJson(Map<String, dynamic>.from(d)))
          .toList(),
    );
  }
}

class HistoryRecord {
  final String albumId;
  final String photoId;
  final String source;
  final String title;
  final String chapterTitle;
  final String coverUrl;
  final int pageIndex;
  final int totalPages;
  final double scrollRatio;
  final int updatedAt;
  final bool deleted;
  final bool? fromJmlis;
  final String localFormat;

  const HistoryRecord({
    required this.albumId,
    required this.photoId,
    this.source = 'online',
    required this.title,
    this.chapterTitle = '',
    this.coverUrl = '',
    required this.pageIndex,
    required this.totalPages,
    this.scrollRatio = 0.0,
    required this.updatedAt,
    this.deleted = false,
    this.fromJmlis,
    this.localFormat = '',
  });

  Map<String, dynamic> toJson() => {
        'album_id': albumId,
        'photo_id': photoId,
        'source': source,
        'title': title,
        'chapter_title': chapterTitle,
        'cover_url': sanitizePersistCoverUrl(coverUrl),
        'page_index': pageIndex,
        'total_pages': totalPages,
        'scroll_ratio': scrollRatio.isFinite ? scrollRatio.clamp(0.0, 1.0) : 0.0,
        'updated_at': updatedAt,
        'deleted': deleted,
        if (fromJmlis != null) 'from_jmlis': fromJmlis,
        if (localFormat.isNotEmpty) 'local_format': localFormat,
      };

  factory HistoryRecord.fromJson(Map<String, dynamic> json) => HistoryRecord(
        albumId: '${json['album_id'] ?? ''}',
        photoId: '${json['photo_id'] ?? ''}',
        source: '${json['source'] ?? 'online'}'.isEmpty ? 'online' : '${json['source'] ?? 'online'}',
        title: '${json['title'] ?? ''}',
        chapterTitle: '${json['chapter_title'] ?? ''}',
        coverUrl: '${json['cover_url'] ?? ''}',
        pageIndex: parseJsonInt(json['page_index']),
        totalPages: parseJsonInt(json['total_pages']),
        scrollRatio: () {
          final v = parseJsonDouble(json['scroll_ratio']);
          return v.isFinite ? v.clamp(0.0, 1.0).toDouble() : 0.0;
        }(),
        updatedAt: parseJsonInt(json['updated_at']),
        deleted: json['deleted'] == true || parseJsonInt(json['deleted']) == 1,
        fromJmlis: json['from_jmlis'] is bool ? json['from_jmlis'] as bool : null,
        localFormat: '${json['local_format'] ?? ''}',
      );
}

class BookmarkRecord {
  final String bookmarkId;
  final String albumId;
  final String photoId;
  final String source;
  final String title;
  final String chapterTitle;
  final String coverUrl;
  final int pageIndex;
  final String note;
  final int createdAt;
  final int updatedAt;
  final bool deleted;

  const BookmarkRecord({
    required this.bookmarkId,
    required this.albumId,
    required this.photoId,
    this.source = 'online',
    required this.title,
    this.chapterTitle = '',
    this.coverUrl = '',
    required this.pageIndex,
    this.note = '',
    required this.createdAt,
    required this.updatedAt,
    this.deleted = false,
  });

  Map<String, dynamic> toJson() => {
        'bookmark_id': bookmarkId,
        'album_id': albumId,
        'photo_id': photoId,
        'source': source,
        'title': title,
        'chapter_title': chapterTitle,
        'cover_url': sanitizePersistCoverUrl(coverUrl),
        'page_index': pageIndex,
        'note': note,
        'created_at': createdAt,
        'updated_at': updatedAt,
        'deleted': deleted,
      };

  factory BookmarkRecord.fromJson(Map<String, dynamic> json) => BookmarkRecord(
        bookmarkId: '${json['bookmark_id'] ?? ''}',
        albumId: '${json['album_id'] ?? ''}',
        photoId: '${json['photo_id'] ?? ''}',
        source: '${json['source'] ?? 'online'}',
        title: '${json['title'] ?? ''}',
        chapterTitle: '${json['chapter_title'] ?? ''}',
        coverUrl: '${json['cover_url'] ?? ''}',
        pageIndex: parseJsonInt(json['page_index']),
        note: '${json['note'] ?? ''}',
        createdAt: parseJsonInt(json['created_at']),
        updatedAt: parseJsonInt(json['updated_at']),
        deleted: json['deleted'] == true || parseJsonInt(json['deleted']) == 1,
      );
}

class LocalShelfModel {
  final String shelfId;
  final String name;
  final String description;
  final int itemCount;
  final int updatedAt;
  final bool deleted;

  const LocalShelfModel({
    required this.shelfId,
    required this.name,
    this.description = '',
    this.itemCount = 0,
    this.updatedAt = 0,
    this.deleted = false,
  });

  Map<String, dynamic> toJson() => {
        'shelf_id': shelfId,
        'name': name,
        'description': description,
        'item_count': itemCount,
        'updated_at': updatedAt,
        'deleted': deleted,
      };

  factory LocalShelfModel.fromJson(Map<String, dynamic> json) => LocalShelfModel(
        shelfId: '${json['shelf_id'] ?? ''}',
        name: '${json['name'] ?? ''}',
        description: '${json['description'] ?? ''}',
        itemCount: parseJsonInt(json['item_count']),
        updatedAt: parseJsonInt(json['updated_at']),
        deleted: json['deleted'] == true || parseJsonInt(json['deleted']) == 1,
      );
}

class LocalShelfItemModel {
  final String shelfId;
  final String albumId;
  final String title;
  final String author;
  final String coverUrl;
  final List<String> tags;
  final int updatedAt;
  final bool deleted;

  const LocalShelfItemModel({
    required this.shelfId,
    required this.albumId,
    required this.title,
    this.author = '',
    this.coverUrl = '',
    this.tags = const [],
    this.updatedAt = 0,
    this.deleted = false,
  });

  Map<String, dynamic> toJson() => {
        'shelf_id': shelfId,
        'album_id': albumId,
        'title': title,
        'author': author,
        'cover_url': sanitizePersistCoverUrl(coverUrl),
        'tags': tags,
        'updated_at': updatedAt,
        'deleted': deleted,
      };

  factory LocalShelfItemModel.fromJson(Map<String, dynamic> json) => LocalShelfItemModel(
        shelfId: '${json['shelf_id'] ?? ''}',
        albumId: '${json['album_id'] ?? ''}',
        title: '${json['title'] ?? ''}',
        author: '${json['author'] ?? ''}',
        coverUrl: '${json['cover_url'] ?? ''}',
        tags: (json['tags'] as List?)?.map((e) => '$e').toList() ?? const [],
        updatedAt: parseJsonInt(json['updated_at']),
        deleted: json['deleted'] == true || parseJsonInt(json['deleted']) == 1,
      );
}

enum OfflineMediaType {
  comic,
  novel,
  video;

  static OfflineMediaType parse(String? raw) {
    return switch ((raw ?? '').trim().toLowerCase()) {
      'novel' => OfflineMediaType.novel,
      'video' => OfflineMediaType.video,
      _ => OfflineMediaType.comic,
    };
  }
}

class OfflineNovelChapterSpec {
  final String chapterId;
  final String title;

  const OfflineNovelChapterSpec({
    required this.chapterId,
    required this.title,
  });

  Map<String, dynamic> toJson() => {
        'id': chapterId,
        'title': title,
      };

  factory OfflineNovelChapterSpec.fromJson(Map<String, dynamic> json) =>
      OfflineNovelChapterSpec(
        chapterId: '${json['id'] ?? json['chapter_id'] ?? ''}',
        title: '${json['title'] ?? ''}',
      );
}

class OfflineChapterMeta {
  final String albumId;
  final String albumTitle;
  final String photoId;
  final String chapterTitle;
  final int chapterIndex;
  final String author;
  final String coverUrl;
  final String localCoverPath;
  final String folderId;
  final int pageCount;
  final int cachedAt;
  final OfflineMediaType mediaType;
  final String contentFileName;
  final int fileSizeBytes;
  final String durationText;
  final String qualityLabel;

  const OfflineChapterMeta({
    required this.albumId,
    required this.albumTitle,
    required this.photoId,
    required this.chapterTitle,
    this.chapterIndex = 0,
    this.author = '',
    this.coverUrl = '',
    this.localCoverPath = '',
    this.folderId = '',
    required this.pageCount,
    required this.cachedAt,
    this.mediaType = OfflineMediaType.comic,
    this.contentFileName = '',
    this.fileSizeBytes = 0,
    this.durationText = '',
    this.qualityLabel = '',
  });

  OfflineChapterMeta copyWith({
    String? albumId,
    String? albumTitle,
    String? photoId,
    String? chapterTitle,
    int? chapterIndex,
    String? author,
    String? coverUrl,
    String? localCoverPath,
    String? folderId,
    int? pageCount,
    int? cachedAt,
    OfflineMediaType? mediaType,
    String? contentFileName,
    int? fileSizeBytes,
    String? durationText,
    String? qualityLabel,
  }) =>
      OfflineChapterMeta(
        albumId: albumId ?? this.albumId,
        albumTitle: albumTitle ?? this.albumTitle,
        photoId: photoId ?? this.photoId,
        chapterTitle: chapterTitle ?? this.chapterTitle,
        chapterIndex: chapterIndex ?? this.chapterIndex,
        author: author ?? this.author,
        coverUrl: coverUrl ?? this.coverUrl,
        localCoverPath: localCoverPath ?? this.localCoverPath,
        folderId: folderId ?? this.folderId,
        pageCount: pageCount ?? this.pageCount,
        cachedAt: cachedAt ?? this.cachedAt,
        mediaType: mediaType ?? this.mediaType,
        contentFileName: contentFileName ?? this.contentFileName,
        fileSizeBytes: fileSizeBytes ?? this.fileSizeBytes,
        durationText: durationText ?? this.durationText,
        qualityLabel: qualityLabel ?? this.qualityLabel,
      );

  Map<String, dynamic> toJson() => {
        'album_id': albumId,
        'album_title': albumTitle,
        'photo_id': photoId,
        'chapter_title': chapterTitle,
        'chapter_index': chapterIndex,
        'author': author,
        'cover_url': coverUrl,
        'local_cover_path': localCoverPath,
        'folder_id': folderId,
        'page_count': pageCount,
        'cached_at': cachedAt,
        if (mediaType != OfflineMediaType.comic) 'media_type': mediaType.name,
        if (contentFileName.isNotEmpty) 'content_file': contentFileName,
        if (fileSizeBytes > 0) 'file_size_bytes': fileSizeBytes,
        if (durationText.isNotEmpty) 'duration_text': durationText,
        if (qualityLabel.isNotEmpty) 'quality_label': qualityLabel,
      };

  factory OfflineChapterMeta.fromJson(Map<String, dynamic> json) => OfflineChapterMeta(
        albumId: '${json['album_id'] ?? ''}',
        albumTitle: '${json['album_title'] ?? ''}',
        photoId: '${json['photo_id'] ?? ''}',
        chapterTitle: '${json['chapter_title'] ?? ''}',
        chapterIndex: parseJsonInt(json['chapter_index']),
        author: '${json['author'] ?? ''}',
        coverUrl: '${json['cover_url'] ?? ''}',
        localCoverPath: '${json['local_cover_path'] ?? ''}',
        folderId: '${json['folder_id'] ?? ''}',
        pageCount: parseJsonInt(json['page_count']),
        cachedAt: parseJsonInt(json['cached_at']),
        mediaType: OfflineMediaType.parse(json['media_type']?.toString()),
        contentFileName: '${json['content_file'] ?? ''}',
        fileSizeBytes: parseJsonInt(json['file_size_bytes']),
        durationText: '${json['duration_text'] ?? ''}',
        qualityLabel: '${json['quality_label'] ?? ''}',
      );
}

class OfflineFolderModel {
  final String folderId;
  final String name;
  final int updatedAt;

  const OfflineFolderModel({
    required this.folderId,
    required this.name,
    this.updatedAt = 0,
  });

  OfflineFolderModel copyWith({String? folderId, String? name, int? updatedAt}) => OfflineFolderModel(
        folderId: folderId ?? this.folderId,
        name: name ?? this.name,
        updatedAt: updatedAt ?? this.updatedAt,
      );

  Map<String, dynamic> toJson() => {
        'folder_id': folderId,
        'name': name,
        'updated_at': updatedAt,
      };

  factory OfflineFolderModel.fromJson(Map<String, dynamic> json) => OfflineFolderModel(
        folderId: '${json['folder_id'] ?? ''}',
        name: '${json['name'] ?? ''}',
        updatedAt: parseJsonInt(json['updated_at']),
      );
}

class OfflineAlbumMeta {
  final String albumId;
  final String title;
  final String author;
  final String coverUrl;
  final String localCoverPath;
  final String folderId;
  final bool? fromJmlis;
  final int updatedAt;
  final OfflineMediaType mediaType;
  final double? coverAspect;
  final String pluginKey;
  final String pluginWorkId;
  final String durationText;
  final String qualityLabel;

  const OfflineAlbumMeta({
    required this.albumId,
    required this.title,
    this.author = '',
    this.coverUrl = '',
    this.localCoverPath = '',
    this.folderId = '',
    this.fromJmlis,
    this.updatedAt = 0,
    this.mediaType = OfflineMediaType.comic,
    this.coverAspect,
    this.pluginKey = '',
    this.pluginWorkId = '',
    this.durationText = '',
    this.qualityLabel = '',
  });

  OfflineAlbumMeta copyWith({
    String? albumId,
    String? title,
    String? author,
    String? coverUrl,
    String? localCoverPath,
    String? folderId,
    bool? fromJmlis,
    int? updatedAt,
    OfflineMediaType? mediaType,
    double? coverAspect,
    String? pluginKey,
    String? pluginWorkId,
    String? durationText,
    String? qualityLabel,
  }) =>
      OfflineAlbumMeta(
        albumId: albumId ?? this.albumId,
        title: title ?? this.title,
        author: author ?? this.author,
        coverUrl: coverUrl ?? this.coverUrl,
        localCoverPath: localCoverPath ?? this.localCoverPath,
        folderId: folderId ?? this.folderId,
        fromJmlis: fromJmlis ?? this.fromJmlis,
        updatedAt: updatedAt ?? this.updatedAt,
        mediaType: mediaType ?? this.mediaType,
        coverAspect: coverAspect ?? this.coverAspect,
        pluginKey: pluginKey ?? this.pluginKey,
        pluginWorkId: pluginWorkId ?? this.pluginWorkId,
        durationText: durationText ?? this.durationText,
        qualityLabel: qualityLabel ?? this.qualityLabel,
      );

  Map<String, dynamic> toJson() => {
        'album_id': albumId,
        'title': title,
        'author': author,
        'cover_url': coverUrl,
        'local_cover_path': localCoverPath,
        'folder_id': folderId,
        if (fromJmlis != null) 'from_jmlis': fromJmlis,
        'updated_at': updatedAt,
        if (mediaType != OfflineMediaType.comic) 'media_type': mediaType.name,
        if (coverAspect != null && coverAspect!.isFinite && coverAspect! > 0)
          'cover_aspect': coverAspect,
        if (pluginKey.isNotEmpty) 'plugin_key': pluginKey,
        if (pluginWorkId.isNotEmpty) 'plugin_work_id': pluginWorkId,
        if (durationText.isNotEmpty) 'duration_text': durationText,
        if (qualityLabel.isNotEmpty) 'quality_label': qualityLabel,
      };

  factory OfflineAlbumMeta.fromJson(Map<String, dynamic> json) {
    final rawAspect = json['cover_aspect'];
    final aspect = rawAspect is num ? rawAspect.toDouble() : null;
    return OfflineAlbumMeta(
      albumId: '${json['album_id'] ?? ''}',
      title: '${json['title'] ?? ''}',
      author: '${json['author'] ?? ''}',
      coverUrl: '${json['cover_url'] ?? ''}',
      localCoverPath: '${json['local_cover_path'] ?? ''}',
      folderId: '${json['folder_id'] ?? ''}',
      fromJmlis: json['from_jmlis'] is bool ? json['from_jmlis'] as bool : null,
      updatedAt: parseJsonInt(json['updated_at']),
      mediaType: OfflineMediaType.parse(json['media_type']?.toString()),
      coverAspect: (aspect != null && aspect.isFinite && aspect > 0.2 && aspect < 5.0)
          ? aspect
          : null,
      pluginKey: '${json['plugin_key'] ?? ''}',
      pluginWorkId: '${json['plugin_work_id'] ?? ''}',
      durationText: '${json['duration_text'] ?? ''}',
      qualityLabel: '${json['quality_label'] ?? ''}',
    );
  }
}

enum OfflineTaskStatus {
  queued,
  running,
  paused,
  completed,
  failed,
  cancelled;

  bool get isActive => this == queued || this == running;
  bool get isIncomplete => this == queued || this == running || this == paused || this == failed;

  static OfflineTaskStatus fromName(String raw) {
    for (final v in values) {
      if (v.name == raw) return v;
    }
    return OfflineTaskStatus.queued;
  }
}

class OfflineDownloadTask {
  final String taskId;
  final String albumId;
  final String photoId;
  final String sourceChapterId;
  final bool fromLanLibrary;
  final String albumTitle;
  final String chapterTitle;
  final int chapterIndex;
  final String author;
  final String coverUrl;
  final String folderId;
  final OfflineTaskStatus status;
  final int completedPages;
  final int totalPages;
  final String? error;
  final int createdAt;
  final int updatedAt;
  final OfflineMediaType mediaType;
  final String pluginKey;
  final String pluginWorkId;
  final String pluginChapterId;
  final String preferredQuality;
  final String durationText;
  final double? coverAspect;
  final int completedBytes;
  final int totalBytes;
  final List<OfflineNovelChapterSpec> novelChapters;

  const OfflineDownloadTask({
    required this.taskId,
    required this.albumId,
    required this.photoId,
    this.sourceChapterId = '',
    this.fromLanLibrary = false,
    required this.albumTitle,
    required this.chapterTitle,
    this.chapterIndex = 0,
    this.author = '',
    this.coverUrl = '',
    this.folderId = '',
    this.status = OfflineTaskStatus.queued,
    this.completedPages = 0,
    this.totalPages = 0,
    this.error,
    this.createdAt = 0,
    this.updatedAt = 0,
    this.mediaType = OfflineMediaType.comic,
    this.pluginKey = '',
    this.pluginWorkId = '',
    this.pluginChapterId = '',
    this.preferredQuality = '',
    this.durationText = '',
    this.coverAspect,
    this.completedBytes = 0,
    this.totalBytes = 0,
    this.novelChapters = const [],
  });

  double get progress {
    if (mediaType == OfflineMediaType.video && totalBytes > 0) {
      return (completedBytes / totalBytes).clamp(0.0, 1.0);
    }
    return totalPages > 0 ? (completedPages / totalPages).clamp(0.0, 1.0) : 0.0;
  }

  int get progressPercent => (progress * 100).round().clamp(0, 100);

  OfflineDownloadTask copyWith({
    String? taskId,
    String? albumId,
    String? photoId,
    String? sourceChapterId,
    bool? fromLanLibrary,
    String? albumTitle,
    String? chapterTitle,
    int? chapterIndex,
    String? author,
    String? coverUrl,
    String? folderId,
    OfflineTaskStatus? status,
    int? completedPages,
    int? totalPages,
    String? error,
    bool clearError = false,
    int? createdAt,
    int? updatedAt,
    OfflineMediaType? mediaType,
    String? pluginKey,
    String? pluginWorkId,
    String? pluginChapterId,
    String? preferredQuality,
    String? durationText,
    double? coverAspect,
    int? completedBytes,
    int? totalBytes,
    List<OfflineNovelChapterSpec>? novelChapters,
  }) =>
      OfflineDownloadTask(
        taskId: taskId ?? this.taskId,
        albumId: albumId ?? this.albumId,
        photoId: photoId ?? this.photoId,
        sourceChapterId: sourceChapterId ?? this.sourceChapterId,
        fromLanLibrary: fromLanLibrary ?? this.fromLanLibrary,
        albumTitle: albumTitle ?? this.albumTitle,
        chapterTitle: chapterTitle ?? this.chapterTitle,
        chapterIndex: chapterIndex ?? this.chapterIndex,
        author: author ?? this.author,
        coverUrl: coverUrl ?? this.coverUrl,
        folderId: folderId ?? this.folderId,
        status: status ?? this.status,
        completedPages: completedPages ?? this.completedPages,
        totalPages: totalPages ?? this.totalPages,
        error: clearError ? null : (error ?? this.error),
        createdAt: createdAt ?? this.createdAt,
        updatedAt: updatedAt ?? this.updatedAt,
        mediaType: mediaType ?? this.mediaType,
        pluginKey: pluginKey ?? this.pluginKey,
        pluginWorkId: pluginWorkId ?? this.pluginWorkId,
        pluginChapterId: pluginChapterId ?? this.pluginChapterId,
        preferredQuality: preferredQuality ?? this.preferredQuality,
        durationText: durationText ?? this.durationText,
        coverAspect: coverAspect ?? this.coverAspect,
        completedBytes: completedBytes ?? this.completedBytes,
        totalBytes: totalBytes ?? this.totalBytes,
        novelChapters: novelChapters ?? this.novelChapters,
      );

  Map<String, dynamic> toJson() => {
        'task_id': taskId,
        'album_id': albumId,
        'photo_id': photoId,
        'source_chapter_id': sourceChapterId,
        'from_lan_library': fromLanLibrary,
        'album_title': albumTitle,
        'chapter_title': chapterTitle,
        'chapter_index': chapterIndex,
        'author': author,
        'cover_url': coverUrl,
        'folder_id': folderId,
        'status': status.name,
        'completed_pages': completedPages,
        'total_pages': totalPages,
        'error': error,
        'created_at': createdAt,
        'updated_at': updatedAt,
        if (mediaType != OfflineMediaType.comic) 'media_type': mediaType.name,
        if (pluginKey.isNotEmpty) 'plugin_key': pluginKey,
        if (pluginWorkId.isNotEmpty) 'plugin_work_id': pluginWorkId,
        if (pluginChapterId.isNotEmpty) 'plugin_chapter_id': pluginChapterId,
        if (preferredQuality.isNotEmpty) 'preferred_quality': preferredQuality,
        if (durationText.isNotEmpty) 'duration_text': durationText,
        if (coverAspect != null && coverAspect!.isFinite && coverAspect! > 0)
          'cover_aspect': coverAspect,
        if (completedBytes > 0) 'completed_bytes': completedBytes,
        if (totalBytes > 0) 'total_bytes': totalBytes,
        if (novelChapters.isNotEmpty)
          'novel_chapters': novelChapters.map((c) => c.toJson()).toList(),
      };

  factory OfflineDownloadTask.fromJson(Map<String, dynamic> json) {
    final rawAspect = json['cover_aspect'];
    final aspect = rawAspect is num ? rawAspect.toDouble() : null;
    final rawNovelChapters = json['novel_chapters'];
    return OfflineDownloadTask(
      taskId: '${json['task_id'] ?? ''}',
      albumId: '${json['album_id'] ?? ''}',
      photoId: '${json['photo_id'] ?? ''}',
      sourceChapterId: '${json['source_chapter_id'] ?? ''}',
      fromLanLibrary: json['from_lan_library'] == true,
      albumTitle: '${json['album_title'] ?? ''}',
      chapterTitle: '${json['chapter_title'] ?? ''}',
      chapterIndex: parseJsonInt(json['chapter_index']),
      author: '${json['author'] ?? ''}',
      coverUrl: '${json['cover_url'] ?? ''}',
      folderId: '${json['folder_id'] ?? ''}',
      status: OfflineTaskStatus.fromName('${json['status'] ?? 'queued'}'),
      completedPages: parseJsonInt(json['completed_pages']),
      totalPages: parseJsonInt(json['total_pages']),
      error: json['error']?.toString(),
      createdAt: parseJsonInt(json['created_at']),
      updatedAt: parseJsonInt(json['updated_at']),
      mediaType: OfflineMediaType.parse(json['media_type']?.toString()),
      pluginKey: '${json['plugin_key'] ?? ''}',
      pluginWorkId: '${json['plugin_work_id'] ?? ''}',
      pluginChapterId: '${json['plugin_chapter_id'] ?? ''}',
      preferredQuality: '${json['preferred_quality'] ?? ''}',
      durationText: '${json['duration_text'] ?? ''}',
      coverAspect: (aspect != null && aspect.isFinite && aspect > 0.2 && aspect < 5.0)
          ? aspect
          : null,
      completedBytes: parseJsonInt(json['completed_bytes']),
      totalBytes: parseJsonInt(json['total_bytes']),
      novelChapters: rawNovelChapters is List
          ? rawNovelChapters
              .whereType<Map>()
              .map((e) => OfflineNovelChapterSpec.fromJson(Map<String, dynamic>.from(e)))
              .where((c) => c.chapterId.isNotEmpty)
              .toList(growable: false)
          : const [],
    );
  }
}

class OfflineAlbumGroup {
  final String albumId;
  final String title;
  final String author;
  final String coverUrl;
  final String localCoverPath;
  final String folderId;
  final bool? fromJmlis;
  final List<OfflineChapterMeta> chapters;
  final List<OfflineDownloadTask> tasks;
  final int updatedAt;
  final OfflineMediaType mediaType;
  final double? coverAspect;
  final String pluginKey;
  final String pluginWorkId;
  final String durationText;
  final String qualityLabel;

  const OfflineAlbumGroup({
    required this.albumId,
    required this.title,
    this.author = '',
    this.coverUrl = '',
    this.localCoverPath = '',
    this.folderId = '',
    this.fromJmlis,
    this.chapters = const [],
    this.tasks = const [],
    this.updatedAt = 0,
    this.mediaType = OfflineMediaType.comic,
    this.coverAspect,
    this.pluginKey = '',
    this.pluginWorkId = '',
    this.durationText = '',
    this.qualityLabel = '',
  });

  bool get isJmSource =>
      fromJmlis ??
      (pluginKey.isEmpty &&
          mediaType == OfflineMediaType.comic &&
          RegExp(r'^\d+$').hasMatch(albumId) &&
          !coverUrl.startsWith('file://'));

  int get totalPages => chapters.fold(0, (sum, c) => sum + c.pageCount);
  int get totalBytes => chapters.fold(0, (sum, c) => sum + c.fileSizeBytes);
  bool get hasActiveDownload => tasks.any((t) => t.status.isActive);
  bool get hasFailedTask => !hasActiveDownload && tasks.any((t) => t.status == OfflineTaskStatus.failed);
  bool get hasPausedTask => !hasActiveDownload && tasks.any((t) => t.status == OfflineTaskStatus.paused);

  double get activeProgress {
    final relevant = tasks.where((t) => t.status.isIncomplete).toList();
    if (relevant.isEmpty) return 1.0;
    if (mediaType == OfflineMediaType.video) {
      final tBytes = relevant.fold<int>(0, (s, t) => s + t.totalBytes);
      if (tBytes > 0) {
        final dBytes = relevant.fold<int>(0, (s, t) => s + t.completedBytes);
        return (dBytes / tBytes).clamp(0.0, 1.0);
      }
    }
    final total = relevant.fold<int>(0, (s, t) => s + t.totalPages);
    if (total <= 0) return 0.0;
    final done = relevant.fold<int>(0, (s, t) => s + t.completedPages);
    return (done / total).clamp(0.0, 1.0);
  }

  String get badgeText {
    if (hasActiveDownload) {
      final relevant = tasks.where((t) => t.status.isIncomplete);
      final totalBytes = relevant.fold<int>(0, (s, t) => s + t.totalBytes);
      final total = relevant.fold<int>(0, (s, t) => s + t.totalPages);
      if (totalBytes <= 0 && total <= 0) return '准备中';
      return '下载 ${(activeProgress * 100).round()}%';
    }
    if (hasFailedTask) return '下载失败';
    if (hasPausedTask) return '已暂停';
    if (mediaType == OfflineMediaType.video) {
      return qualityLabel.isNotEmpty ? '视频 · $qualityLabel' : '视频';
    }
    if (mediaType == OfflineMediaType.novel) {
      return '小说 · ${totalPages}章';
    }
    if (chapters.length > 1) return '${chapters.length}话 · ${totalPages}P';
    return '${totalPages}P';
  }
}

/// 将离线章节、作品元数据与活跃任务按 `albumId` 聚合并规范化文件夹归属。
List<OfflineAlbumGroup> buildOfflineAlbumGroups({
  required List<OfflineChapterMeta> chapters,
  required Map<String, OfflineAlbumMeta> albumMetas,
  required List<OfflineDownloadTask> tasks,
  required Set<String> validFolderIds,
}) {
  final byAlbumChapters = <String, List<OfflineChapterMeta>>{};
  for (final ch in chapters) {
    final aid = ch.albumId.isNotEmpty ? ch.albumId : ch.photoId;
    byAlbumChapters.putIfAbsent(aid, () => []).add(ch);
  }

  final byAlbumTasks = <String, List<OfflineDownloadTask>>{};
  for (final t in tasks) {
    if (t.status == OfflineTaskStatus.cancelled || t.status == OfflineTaskStatus.completed) continue;
    final aid = t.albumId.isNotEmpty ? t.albumId : t.photoId;
    byAlbumTasks.putIfAbsent(aid, () => []).add(t);
  }

  final allIds = <String>{...byAlbumChapters.keys, ...byAlbumTasks.keys};
  final groups = <OfflineAlbumGroup>[];

  for (final aid in allIds) {
    final chList = List<OfflineChapterMeta>.from(byAlbumChapters[aid] ?? const []);
    chList.sort((a, b) {
      if (a.chapterIndex != 0 && b.chapterIndex != 0 && a.chapterIndex != b.chapterIndex) {
        return a.chapterIndex.compareTo(b.chapterIndex);
      }
      return a.cachedAt.compareTo(b.cachedAt);
    });
    final tList = List<OfflineDownloadTask>.from(byAlbumTasks[aid] ?? const []);
    final meta = albumMetas[aid];

    final firstCh = chList.isNotEmpty ? chList.first : null;
    final firstTask = tList.isNotEmpty ? tList.first : null;

    final rawTitle = (meta?.title.isNotEmpty ?? false)
        ? meta!.title
        : (firstCh?.albumTitle.isNotEmpty ?? false)
            ? firstCh!.albumTitle
            : (firstTask?.albumTitle.isNotEmpty ?? false)
                ? firstTask!.albumTitle
                : 'JM$aid';
    final rawAuthor = (meta?.author.isNotEmpty ?? false)
        ? meta!.author
        : (firstCh?.author.isNotEmpty ?? false)
            ? firstCh!.author
            : (firstTask?.author ?? '');
    final rawCover = (meta?.coverUrl.isNotEmpty ?? false)
        ? meta!.coverUrl
        : (firstCh?.coverUrl.isNotEmpty ?? false)
            ? firstCh!.coverUrl
            : (firstTask?.coverUrl ?? '');
    final rawLocalCover = (meta?.localCoverPath.isNotEmpty ?? false)
        ? meta!.localCoverPath
        : (firstCh?.localCoverPath ?? '');
    final rawFolder = (meta != null && meta.folderId.isNotEmpty)
        ? meta.folderId
        : (firstCh?.folderId.isNotEmpty ?? false)
            ? firstCh!.folderId
            : (firstTask?.folderId ?? '');
    final resolvedFolder = validFolderIds.contains(rawFolder) ? rawFolder : '';

    var latest = meta?.updatedAt ?? 0;
    for (final c in chList) {
      if (c.cachedAt > latest) latest = c.cachedAt;
    }
    for (final t in tList) {
      if (t.updatedAt > latest) latest = t.updatedAt;
    }

    final mediaType = meta?.mediaType ?? firstCh?.mediaType ?? firstTask?.mediaType ?? OfflineMediaType.comic;
    final pluginKey = (meta?.pluginKey.isNotEmpty ?? false)
        ? meta!.pluginKey
        : (firstTask?.pluginKey ?? '');
    final pluginWorkId = (meta?.pluginWorkId.isNotEmpty ?? false)
        ? meta!.pluginWorkId
        : (firstTask?.pluginWorkId ?? '');
    final coverAspect = meta?.coverAspect ?? firstTask?.coverAspect;
    final durationText = (meta?.durationText.isNotEmpty ?? false)
        ? meta!.durationText
        : (firstCh?.durationText.isNotEmpty ?? false)
            ? firstCh!.durationText
            : (firstTask?.durationText ?? '');
    final qualityLabel = (firstCh?.qualityLabel.isNotEmpty ?? false)
        ? firstCh!.qualityLabel
        : (meta?.qualityLabel.isNotEmpty ?? false)
            ? meta!.qualityLabel
            : (firstTask?.preferredQuality.isNotEmpty ?? false)
                ? '${firstTask!.preferredQuality}P'
                : '';

    groups.add(
      OfflineAlbumGroup(
        albumId: aid,
        title: rawTitle,
        author: rawAuthor,
        coverUrl: rawCover,
        localCoverPath: rawLocalCover,
        folderId: resolvedFolder,
        fromJmlis: meta?.fromJmlis,
        chapters: chList,
        tasks: tList,
        updatedAt: latest,
        mediaType: mediaType,
        coverAspect: coverAspect,
        pluginKey: pluginKey,
        pluginWorkId: pluginWorkId,
        durationText: durationText,
        qualityLabel: qualityLabel,
      ),
    );
  }

  groups.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  return groups;
}

class LocalLibraryItem {
  final String albumId;
  final String title;
  final String author;
  final List<String> tags;
  final String format;
  final int chapterCount;
  final int pageCount;
  final int sizeBytes;
  final String coverUrl;
  final bool fromJmlis;

  const LocalLibraryItem({
    required this.albumId,
    required this.title,
    this.author = '',
    this.tags = const [],
    this.format = 'folder',
    this.chapterCount = 1,
    this.pageCount = 0,
    this.sizeBytes = 0,
    this.coverUrl = '',
    this.fromJmlis = false,
  });
}

class HistoryNavDecision {
  final bool openReaderDirectly;
  final bool showResumeButton;
  final bool isPdf;
  final bool isNovel;
  final String readerSource;

  const HistoryNavDecision({
    required this.openReaderDirectly,
    required this.showResumeButton,
    this.isPdf = false,
    this.isNovel = false,
    required this.readerSource,
  });
}

bool isNovelHistoryId(String albumId) => albumId.startsWith('novel:');

String novelIdFromHistoryId(String albumId) =>
    albumId.startsWith('novel:') ? albumId.substring('novel:'.length) : albumId;

/// 判定阅读历史条目的跳转行为：
/// 轻小说（`novel:<id>`）进入小说详情页并显示「续读」按钮直达上次章节；
/// 仅在线漫画或 JMLis 下载（已验证 JM 来源）的本地/离线漫画进入详情页并显示「续读」按钮；
/// 外部导入的非 JM 漫画直接进入阅读器（或 PDF 提示）并隐藏「续读」按钮。
HistoryNavDecision resolveHistoryNavigation(
  HistoryRecord h, {
  List<OfflineAlbumGroup> offlineAlbums = const [],
  List<LocalLibraryItem> lanLibrary = const [],
}) {
  if (isNovelHistoryId(h.albumId)) {
    return HistoryNavDecision(
      openReaderDirectly: false,
      showResumeButton: h.photoId.isNotEmpty,
      isNovel: true,
      readerSource: 'online',
    );
  }
  final isNumericId = RegExp(r'^\d+$').hasMatch(h.albumId);
  if (h.source == 'offline') {
    OfflineAlbumGroup? group;
    for (final g in offlineAlbums) {
      if (g.albumId == h.albumId) {
        group = g;
        break;
      }
    }
    final isJm = group != null
        ? group.isJmSource
        : (h.fromJmlis ?? (isNumericId && !h.coverUrl.startsWith('file://')));
    if (!isJm) {
      return const HistoryNavDecision(
        openReaderDirectly: true,
        showResumeButton: false,
        readerSource: 'offline',
      );
    }
    return const HistoryNavDecision(
      openReaderDirectly: false,
      showResumeButton: true,
      readerSource: 'offline',
    );
  }
  if (h.source == 'local') {
    LocalLibraryItem? libItem;
    for (final item in lanLibrary) {
      if (item.albumId == h.albumId) {
        libItem = item;
        break;
      }
    }
    final fmt = libItem?.format ?? h.localFormat;
    final isPdf = fmt == 'pdf';
    final isJm = libItem != null
        ? libItem.fromJmlis
        : (h.fromJmlis ?? isNumericId);
    if (!isJm) {
      return HistoryNavDecision(
        openReaderDirectly: true,
        showResumeButton: false,
        isPdf: isPdf,
        readerSource: 'local',
      );
    }
    return const HistoryNavDecision(
      openReaderDirectly: false,
      showResumeButton: true,
      readerSource: 'local',
    );
  }
  return HistoryNavDecision(
    openReaderDirectly: false,
    showResumeButton: true,
    readerSource: h.source.isNotEmpty ? h.source : 'online',
  );
}

class ServerDownloadTask {
  final String taskId;
  final String albumId;
  final String title;
  final String status;
  final String downloadType;
  final int progress;
  final int completedCount;
  final int totalCount;
  final String? error;

  const ServerDownloadTask({
    required this.taskId,
    required this.albumId,
    required this.title,
    required this.status,
    required this.downloadType,
    required this.progress,
    required this.completedCount,
    required this.totalCount,
    this.error,
  });

  factory ServerDownloadTask.fromJson(Map<String, dynamic> json) => ServerDownloadTask(
        taskId: '${json['task_id'] ?? ''}',
        albumId: '${json['album_id'] ?? ''}',
        title: '${json['title'] ?? ''}',
        status: '${json['status'] ?? 'pending'}',
        downloadType: '${json['download_type'] ?? 'folder'}',
        progress: parseJsonInt(json['progress']),
        completedCount: parseJsonInt(json['completed_count']),
        totalCount: parseJsonInt(json['total_count']),
        error: json['error']?.toString(),
      );
}

class TrackedComicRecord {
  final String albumId;
  final String title;
  final String coverUrl;
  final int knownChapterCount;
  final String latestPhotoId;
  final bool hasUpdate;
  final int lastCheckedAt;
  final int updatedAt;
  final int remoteChapterCount;
  final bool deleted;

  const TrackedComicRecord({
    required this.albumId,
    this.title = '',
    this.coverUrl = '',
    this.knownChapterCount = 1,
    this.latestPhotoId = '',
    this.hasUpdate = false,
    this.lastCheckedAt = 0,
    this.updatedAt = 0,
    this.remoteChapterCount = 0,
    this.deleted = false,
  });

  TrackedComicRecord copyWith({
    String? albumId,
    String? title,
    String? coverUrl,
    int? knownChapterCount,
    String? latestPhotoId,
    bool? hasUpdate,
    int? lastCheckedAt,
    int? updatedAt,
    int? remoteChapterCount,
    bool? deleted,
  }) =>
      TrackedComicRecord(
        albumId: albumId ?? this.albumId,
        title: title ?? this.title,
        coverUrl: coverUrl ?? this.coverUrl,
        knownChapterCount: knownChapterCount ?? this.knownChapterCount,
        latestPhotoId: latestPhotoId ?? this.latestPhotoId,
        hasUpdate: hasUpdate ?? this.hasUpdate,
        lastCheckedAt: lastCheckedAt ?? this.lastCheckedAt,
        updatedAt: updatedAt ?? this.updatedAt,
        remoteChapterCount: remoteChapterCount ?? this.remoteChapterCount,
        deleted: deleted ?? this.deleted,
      );

  Map<String, dynamic> toJson() => {
        'album_id': albumId,
        'title': title,
        'cover_url': sanitizePersistCoverUrl(coverUrl),
        'known_chapter_count': knownChapterCount,
        'latest_photo_id': latestPhotoId,
        'has_update': hasUpdate,
        'last_checked_at': lastCheckedAt,
        'updated_at': updatedAt,
        'deleted': deleted,
        if (remoteChapterCount > 0) 'remote_chapter_count': remoteChapterCount,
      };

  factory TrackedComicRecord.fromJson(Map<String, dynamic> json) => TrackedComicRecord(
        albumId: '${json['album_id'] ?? ''}',
        title: '${json['title'] ?? ''}',
        coverUrl: '${json['cover_url'] ?? ''}',
        knownChapterCount: parseJsonInt(json['known_chapter_count'], 1),
        latestPhotoId: '${json['latest_photo_id'] ?? ''}',
        hasUpdate: json['has_update'] == true || parseJsonInt(json['has_update']) == 1,
        lastCheckedAt: parseJsonInt(json['last_checked_at']),
        updatedAt: parseJsonInt(json['updated_at']),
        remoteChapterCount: parseJsonInt(json['remote_chapter_count']),
        deleted: json['deleted'] == true || parseJsonInt(json['deleted']) == 1,
      );
}

class CloudTrackingItemModel {
  final String albumId;
  final String title;
  final String coverUrl;
  final String updateAt;
  final List<String> coverFallbacks;
  final Map<String, String> coverHeaders;

  const CloudTrackingItemModel({
    required this.albumId,
    this.title = '',
    this.coverUrl = '',
    this.updateAt = '',
    this.coverFallbacks = const [],
    this.coverHeaders = const {},
  });
}

class CloudTrackingPageResult {
  final int total;
  final int page;
  final List<CloudTrackingItemModel> items;

  const CloudTrackingPageResult({
    this.total = 0,
    this.page = 1,
    this.items = const [],
  });
}

class NovelSummaryModel {
  final String id;
  final String name;
  final String author;
  final String coverUrl;
  final List<String> coverFallbacks;
  final Map<String, String> coverHeaders;
  final bool liked;
  final bool? isFavorite;
  final String updateAt;
  final String likes;
  final String lastChapterIndex;
  final String lastChapterTitle;

  const NovelSummaryModel({
    required this.id,
    this.name = '',
    this.author = '',
    this.coverUrl = '',
    this.coverFallbacks = const [],
    this.coverHeaders = const {},
    this.liked = false,
    this.isFavorite,
    this.updateAt = '',
    this.likes = '0',
    this.lastChapterIndex = '',
    this.lastChapterTitle = '',
  });
}

class NovelChapterMetaModel {
  final String ncid;
  final String title;
  final String sort;
  final String createdAt;
  final bool isNeedBuyNc;
  final bool isNeedLogin;
  final bool isNew;
  final bool purchased;

  const NovelChapterMetaModel({
    required this.ncid,
    this.title = '',
    this.sort = '',
    this.createdAt = '',
    this.isNeedBuyNc = false,
    this.isNeedLogin = false,
    this.isNew = false,
    this.purchased = false,
  });
}

class NovelDetailModel {
  final String id;
  final String name;
  final String coverUrl;
  final List<String> coverFallbacks;
  final Map<String, String> coverHeaders;
  final String description;
  final String totalViews;
  final String likes;
  final bool isEnd;
  final String serialStatus;
  final String author;
  final List<String> tags;
  final bool liked;
  final bool? isFavorite;
  final List<NovelChapterMetaModel> chapters;
  final List<NovelSummaryModel> related;
  final List<CommentItemModel> comments;

  const NovelDetailModel({
    required this.id,
    this.name = '',
    this.coverUrl = '',
    this.coverFallbacks = const [],
    this.coverHeaders = const {},
    this.description = '',
    this.totalViews = '0',
    this.likes = '0',
    this.isEnd = false,
    this.serialStatus = '',
    this.author = '',
    this.tags = const [],
    this.liked = false,
    this.isFavorite,
    this.chapters = const [],
    this.related = const [],
    this.comments = const [],
  });
}

class NovelChapterContentModel {
  final String ncid;
  final String nid;
  final String name;
  final String title;
  final String contentText;
  final List<String> paragraphs;
  final String adddt;

  const NovelChapterContentModel({
    required this.ncid,
    this.nid = '',
    this.name = '',
    this.title = '',
    this.contentText = '',
    this.paragraphs = const [],
    this.adddt = '',
  });
}

class NovelFavoritesPageResult {
  final List<NovelSummaryModel> novels;
  final List<FavoriteFolder> folders;
  final int total;
  final int page;

  const NovelFavoritesPageResult({
    this.novels = const [],
    this.folders = const [],
    this.total = 0,
    this.page = 1,
  });
}

class CreatorAuthorMetaModel {
  final String id;
  final String name;
  final String avatarUrl;
  final String backgroundUrl;
  final Map<String, String> headers;
  final String updateDate;

  const CreatorAuthorMetaModel({
    required this.id,
    this.name = '',
    this.avatarUrl = '',
    this.backgroundUrl = '',
    this.headers = const {},
    this.updateDate = '',
  });
}

class CreatorWorkMetaModel {
  final String id;
  final String name;
  final String coverUrl;
  final Map<String, String> headers;
  final String platformName;
  final String workDate;
  final String authorName;
  final String authorId;

  const CreatorWorkMetaModel({
    required this.id,
    this.name = '',
    this.coverUrl = '',
    this.headers = const {},
    this.platformName = '',
    this.workDate = '',
    this.authorName = '',
    this.authorId = '',
  });
}

class CreatorSponsorModel {
  final String platformUrl;
  final String platformName;

  const CreatorSponsorModel({
    this.platformUrl = '',
    this.platformName = '',
  });
}

class CreatorAuthorWorksPageResult {
  final String creatorId;
  final String workTitle;
  final String authorName;
  final String workDate;
  final String avatarUrl;
  final String backgroundUrl;
  final Map<String, String> headers;
  final List<CreatorSponsorModel> sponsors;
  final List<CreatorWorkMetaModel> works;
  final Map<String, dynamic> filters;
  final String error;

  const CreatorAuthorWorksPageResult({
    required this.creatorId,
    this.workTitle = '',
    this.authorName = '',
    this.workDate = '',
    this.avatarUrl = '',
    this.backgroundUrl = '',
    this.headers = const {},
    this.sponsors = const [],
    this.works = const [],
    this.filters = const {},
    this.error = '',
  });
}

class CreatorWorkInfoModel {
  final String workId;
  final String workDate;
  final String authorName;
  final String workTitle;
  final List<CreatorWorkMetaModel> relatedWorks;

  const CreatorWorkInfoModel({
    required this.workId,
    this.workDate = '',
    this.authorName = '',
    this.workTitle = '',
    this.relatedWorks = const [],
  });
}

class CreatorWorkImageItem {
  final int page;
  final String url;
  final Map<String, String> headers;

  const CreatorWorkImageItem({
    required this.page,
    required this.url,
    this.headers = const {},
  });
}

class CreatorWorkDetailModel {
  final String id;
  final String name;
  final int totalPage;
  final List<CreatorWorkImageItem> images;
  final String content;
  final String adddt;

  const CreatorWorkDetailModel({
    required this.id,
    this.name = '',
    this.totalPage = 0,
    this.images = const [],
    this.content = '',
    this.adddt = '',
  });
}
