/// Parsed LAN pairing configuration from a `jmlis://connect?...` QR/URI payload
/// or direct `http(s)://...` server address.
class PairingConfig {
  final String serverUrl;
  final String panelToken;

  const PairingConfig({
    required this.serverUrl,
    this.panelToken = '',
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PairingConfig &&
          other.serverUrl == serverUrl &&
          other.panelToken == panelToken;

  @override
  int get hashCode => Object.hash(serverUrl, panelToken);
}

String? _normalizeServerUrl(String raw) {
  final trimmed = raw.trim().replaceAll(RegExp(r'/+$'), '');
  if (trimmed.isEmpty) return null;
  final uri = Uri.tryParse(trimmed);
  if (uri == null) return null;
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return null;
  if (uri.host.trim().isEmpty) return null;
  if (uri.hasPort && (uri.port < 1 || uri.port > 65535)) return null;
  return trimmed;
}

/// Parses a scanned QR code or pasted pairing string into a [PairingConfig].
///
/// Supports:
/// - `jmlis://connect?url=http%3A%2F%2F192.168.1.10%3A8800&token=...`
/// - Direct `http://192.168.1.10:8800` or `https://...` addresses
///
/// Returns `null` if [raw] is empty or does not contain a valid server URL.
PairingConfig? parsePairingPayload(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;

  final uri = Uri.tryParse(trimmed);
  if (uri == null) return null;

  final scheme = uri.scheme.toLowerCase();
  if (scheme == 'jmlis') {
    final host = uri.host.toLowerCase();
    if (host.isNotEmpty && host != 'connect') return null;
    final url = _normalizeServerUrl(uri.queryParameters['url'] ?? '');
    if (url == null) return null;
    final token = (uri.queryParameters['token'] ?? '').trim();
    return PairingConfig(serverUrl: url, panelToken: token);
  }

  final directUrl = _normalizeServerUrl(trimmed);
  if (directUrl == null) return null;
  return PairingConfig(serverUrl: directUrl);
}
