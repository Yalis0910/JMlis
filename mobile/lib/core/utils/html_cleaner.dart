/// 将禁漫评论/简介接口返回的 HTML 片段清洗为纯文本。
String cleanCommentHtml(String? raw) {
  if (raw == null || raw.isEmpty) return '';
  var text = raw;
  if (!text.contains('<') && !text.contains('&')) {
    return text.trim();
  }

  text = text
      .replaceAll(RegExp(r'<script[^>]*>[\s\S]*?</script>', caseSensitive: false), '')
      .replaceAll(RegExp(r'<style[^>]*>[\s\S]*?</style>', caseSensitive: false), '')
      .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'</(div|p|li|blockquote|tr|h[1-6])>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'<[^>]+>'), '');

  text = _decodeHtmlEntities(text);

  final lines = text
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .replaceAll('\u00A0', ' ')
      .split('\n')
      .map((line) => line.replaceAll(RegExp(r'[ \t]+'), ' ').trim())
      .toList();

  return lines.join('\n').replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
}

const Map<String, String> _namedHtmlEntities = <String, String>{
  'nbsp': ' ',
  'ensp': ' ',
  'emsp': ' ',
  'thinsp': ' ',
  'lt': '<',
  'gt': '>',
  'quot': '"',
  'apos': "'",
  'hellip': '…',
  'mdash': '—',
  'ndash': '–',
  'ldquo': '“',
  'rdquo': '”',
  'lsquo': '‘',
  'rsquo': '’',
  'sbquo': '‚',
  'bdquo': '„',
  'laquo': '«',
  'raquo': '»',
  'middot': '·',
  'bull': '•',
  'times': '×',
  'divide': '÷',
  'plusmn': '±',
  'deg': '°',
  'permil': '‰',
  'copy': '©',
  'reg': '®',
  'trade': '™',
  'frac12': '½',
  'frac14': '¼',
  'frac34': '¾',
  'larr': '←',
  'rarr': '→',
  'uarr': '↑',
  'darr': '↓',
  'harr': '↔',
};

final RegExp _entityPattern = RegExp(r'&(#x[0-9a-fA-F]+|#\d+|[a-zA-Z][a-zA-Z0-9]+);');

String _decodeHtmlEntitiesOnce(String input) {
  if (!input.contains('&')) return input;
  return input.replaceAllMapped(_entityPattern, (m) {
    final token = m.group(1)!;
    if (token == 'amp') return '&';
    if (token.startsWith('#x') || token.startsWith('#X')) {
      final code = int.tryParse(token.substring(2), radix: 16);
      return code != null ? String.fromCharCode(code) : m.group(0)!;
    }
    if (token.startsWith('#')) {
      final code = int.tryParse(token.substring(1));
      return code != null ? String.fromCharCode(code) : m.group(0)!;
    }
    return _namedHtmlEntities[token.toLowerCase()] ?? m.group(0)!;
  });
}

String _decodeHtmlEntities(String input) {
  var out = _decodeHtmlEntitiesOnce(input);
  // 处理双重转义实体（如 &amp;hellip; -> &hellip; -> …）
  if (out != input && out.contains('&')) {
    out = _decodeHtmlEntitiesOnce(out);
  }
  return out;
}
