import 'dart:io';

import '../models/plugin_models.dart';

/// Security guard enforcing lowercase-only plugin keys, HTTPS public URLs,
/// domain scoping, SSRF protection, and Clash/mihomo TUN Fake-IP exceptions.
class PluginUrlGuard {
  PluginUrlGuard._();

  static final RegExp validKeyRegex = RegExp(r'^[a-z0-9][a-z0-9_-]{1,31}$');
  static final RegExp _numericIpLike = RegExp(r'^(?:\d+|0x[0-9a-f]+)$', caseSensitive: false);
  static final RegExp _dottedNumericIpLike = RegExp(r'^[0-9.xXa-fA-F]+$');

  static const Set<String> reservedKeys = {
    'jm',
    'local',
    'system',
    'builtin',
    'default',
    'con',
    'prn',
    'aux',
    'nul',
    'com1',
    'com2',
    'com3',
    'com4',
    'com5',
    'com6',
    'com7',
    'com8',
    'com9',
    'lpt1',
    'lpt2',
    'lpt3',
    'lpt4',
    'lpt5',
    'lpt6',
    'lpt7',
    'lpt8',
    'lpt9',
  };

  static String validatePluginKey(String key) {
    final trimmed = key.trim();
    if (!validKeyRegex.hasMatch(trimmed) || reservedKeys.contains(trimmed.toLowerCase())) {
      throw PluginException(
        PluginErrorCode.config,
        '非法插件标识: "$key"（仅允许小写字母、数字、短横线、下划线，长度 2–32 且不得为保留名）',
      );
    }
    return trimmed;
  }

  static bool isValidPluginKey(String key) {
    final trimmed = key.trim();
    return validKeyRegex.hasMatch(trimmed) && !reservedKeys.contains(trimmed.toLowerCase());
  }

  static int effectivePort(Uri uri) {
    if (uri.hasPort) return uri.port;
    return uri.scheme.toLowerCase() == 'https' ? 443 : 80;
  }

  static bool isSameOrigin(Uri a, Uri b) {
    return a.scheme.toLowerCase() == b.scheme.toLowerCase() &&
        a.host.toLowerCase() == b.host.toLowerCase() &&
        effectivePort(a) == effectivePort(b);
  }

  static bool matchesDomain(String host, List<String> allowedDomains) {
    final h = host.trim().toLowerCase();
    for (final raw in allowedDomains) {
      final d = raw.trim().toLowerCase().replaceFirst(RegExp(r'^\.+'), '');
      if (d.isEmpty) continue;
      if (h == d || h.endsWith('.$d')) return true;
    }
    return false;
  }

  static bool _isIpLiteralHost(String host) {
    final clean = host.startsWith('[') && host.endsWith(']')
        ? host.substring(1, host.length - 1)
        : host;
    if (InternetAddress.tryParse(clean) != null) return true;
    if (_numericIpLike.hasMatch(clean)) return true;
    final parts = clean.split('.');
    if (parts.length >= 2 && parts.length <= 4 && _dottedNumericIpLike.hasMatch(clean)) {
      if (parts.every((p) => _numericIpLike.hasMatch(p))) {
        return true;
      }
    }
    return false;
  }

  static bool _isBlockedHostname(String host) {
    final h = host.toLowerCase().replaceAll(RegExp(r'\.+$'), '');
    if (h.isEmpty || !h.contains('.')) return true;
    if (h == 'localhost' ||
        h.endsWith('.localhost') ||
        h.endsWith('.local') ||
        h.endsWith('.internal') ||
        h.endsWith('.home.arpa')) {
      return true;
    }
    if (_isIpLiteralHost(h)) return true;
    return false;
  }

  /// Validates request URL against protocol, port, credential, hostname, and domain allowlist.
  static void validateUrl(
    Uri uri, {
    bool allowHttp = false,
    List<String>? allowedDomains,
  }) {
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'https' && !(allowHttp && scheme == 'http')) {
      throw PluginException(
        PluginErrorCode.config,
        '禁止访问非安全协议: $scheme',
      );
    }
    if (uri.userInfo.isNotEmpty) {
      throw const PluginException(
        PluginErrorCode.config,
        '禁止访问包含认证信息的 URL',
      );
    }
    if (uri.hasPort) {
      final p = uri.port;
      final allowed = p == 443 || (allowHttp && p == 80);
      if (!allowed) {
        throw PluginException(
          PluginErrorCode.config,
          '禁止访问非标准端口: $p',
        );
      }
    }
    final host = uri.host.trim().toLowerCase();
    if (_isBlockedHostname(host)) {
      throw PluginException(
        PluginErrorCode.config,
        '禁止访问本机、内网或 IP 直连地址: $host',
      );
    }
    if (allowedDomains != null && allowedDomains.isNotEmpty) {
      if (!matchesDomain(host, allowedDomains)) {
        throw PluginException(
          PluginErrorCode.config,
          '目标域名不在插件声明白名单内: $host',
        );
      }
    }
  }

  static bool _isBlockedIpv4Bytes(int a, int b, int c, int d, {required bool allowFakeIp}) {
    if (a == 0) return true; // 0.0.0.0/8
    if (a == 10) return true; // RFC1918
    if (a == 100 && b >= 64 && b <= 127) return true; // CGNAT 100.64.0.0/10
    if (a == 127) return true; // Loopback 127.0.0.0/8
    if (a == 169 && b == 254) return true; // Link-local
    if (a == 172 && b >= 16 && b <= 31) return true; // RFC1918
    if (a == 192 && b == 168) return true; // RFC1918
    if (a == 192 && b == 0 && c == 0) return true; // IETF protocol assignments
    if (a == 192 && b == 0 && c == 2) return true; // TEST-NET-1
    if (a == 198 && (b == 18 || b == 19)) {
      // Benchmarking / Clash/mihomo TUN Fake-IP range
      return !allowFakeIp;
    }
    if (a == 198 && b == 51 && c == 100) return true; // TEST-NET-2
    if (a == 203 && b == 0 && c == 113) return true; // TEST-NET-3
    if (a >= 224) return true; // Multicast & reserved
    return false;
  }

  static bool _isBlockedAddress(InternetAddress addr, {required bool allowFakeIp}) {
    final bytes = addr.rawAddress;
    if (addr.type == InternetAddressType.IPv4 && bytes.length == 4) {
      return _isBlockedIpv4Bytes(
        bytes[0],
        bytes[1],
        bytes[2],
        bytes[3],
        allowFakeIp: allowFakeIp,
      );
    }
    if (addr.type == InternetAddressType.IPv6 && bytes.length == 16) {
      if (addr.isLoopback || addr.isLinkLocal || addr.isMulticast) return true;
      // Unspecified ::
      if (bytes.every((b) => b == 0)) return true;
      // ULA fc00::/7
      if ((bytes[0] & 0xfe) == 0xfc) return true;
      // Link-local fe80::/10
      if (bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80) return true;
      // Deprecated site-local fec0::/10
      if (bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0xc0) return true;
      // Discard-Only 100::/64
      if (bytes[0] == 0x01 &&
          bytes[1] == 0x00 &&
          bytes[2] == 0 &&
          bytes[3] == 0 &&
          bytes[4] == 0 &&
          bytes[5] == 0 &&
          bytes[6] == 0 &&
          bytes[7] == 0) {
        return true;
      }
      // 6to4 2002::/16 (embeds IPv4)
      if (bytes[0] == 0x20 && bytes[1] == 0x02) return true;
      // Teredo 2001::/32 (embeds obfuscated IPv4)
      if (bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x00 && bytes[3] == 0x00) {
        return true;
      }
      // Documentation 2001:db8::/32
      if (bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x0d && bytes[3] == 0xb8) {
        return true;
      }
      // Local-use NAT64 64:ff9b:1::/48
      if (bytes[0] == 0x00 &&
          bytes[1] == 0x64 &&
          bytes[2] == 0xff &&
          bytes[3] == 0x9b &&
          bytes[4] == 0x00 &&
          bytes[5] == 0x01) {
        return true;
      }
      // Well-known NAT64 64:ff9b::/96 (embeds IPv4 in last 4 bytes)
      final isNat64 = bytes[0] == 0x00 &&
          bytes[1] == 0x64 &&
          bytes[2] == 0xff &&
          bytes[3] == 0x9b &&
          bytes[4] == 0 &&
          bytes[5] == 0 &&
          bytes[6] == 0 &&
          bytes[7] == 0 &&
          bytes[8] == 0 &&
          bytes[9] == 0 &&
          bytes[10] == 0 &&
          bytes[11] == 0;
      if (isNat64) {
        return _isBlockedIpv4Bytes(
          bytes[12],
          bytes[13],
          bytes[14],
          bytes[15],
          allowFakeIp: allowFakeIp,
        );
      }
      // Deprecated IPv4-compatible ::0:0/96
      final isV4Compatible = bytes[0] == 0 &&
          bytes[1] == 0 &&
          bytes[2] == 0 &&
          bytes[3] == 0 &&
          bytes[4] == 0 &&
          bytes[5] == 0 &&
          bytes[6] == 0 &&
          bytes[7] == 0 &&
          bytes[8] == 0 &&
          bytes[9] == 0 &&
          bytes[10] == 0 &&
          bytes[11] == 0;
      if (isV4Compatible) return true;
      // IPv4-translated ::ffff:0:0:0/96
      final isV4Translated = bytes[0] == 0 &&
          bytes[1] == 0 &&
          bytes[2] == 0 &&
          bytes[3] == 0 &&
          bytes[4] == 0 &&
          bytes[5] == 0 &&
          bytes[6] == 0 &&
          bytes[7] == 0 &&
          bytes[8] == 0xff &&
          bytes[9] == 0xff &&
          bytes[10] == 0 &&
          bytes[11] == 0;
      if (isV4Translated) return true;
      // IPv4-mapped IPv6 ::ffff:0:0/96
      final isV4Mapped = bytes[0] == 0 &&
          bytes[1] == 0 &&
          bytes[2] == 0 &&
          bytes[3] == 0 &&
          bytes[4] == 0 &&
          bytes[5] == 0 &&
          bytes[6] == 0 &&
          bytes[7] == 0 &&
          bytes[8] == 0 &&
          bytes[9] == 0 &&
          bytes[10] == 0xff &&
          bytes[11] == 0xff;
      if (isV4Mapped) {
        return _isBlockedIpv4Bytes(
          bytes[12],
          bytes[13],
          bytes[14],
          bytes[15],
          allowFakeIp: allowFakeIp,
        );
      }
      return false;
    }
    return true;
  }

  /// Validates resolved DNS addresses against SSRF ranges.
  /// Allows Clash/mihomo TUN Fake-IP (198.18.0.0/15) ONLY when no explicit app
  /// proxy is active AND the target host is a domain name (never an IP literal).
  static void validateResolvedAddresses(
    String host,
    List<InternetAddress> addresses, {
    required bool isExplicitProxyActive,
  }) {
    if (addresses.isEmpty) {
      throw PluginException(PluginErrorCode.network, 'DNS 解析结果为空: $host');
    }
    final cleanHost = host.trim().toLowerCase();
    final isDomainName = !_isIpLiteralHost(cleanHost) && !_isBlockedHostname(cleanHost);
    final allowFakeIp = !isExplicitProxyActive && isDomainName;
    for (final addr in addresses) {
      if (_isBlockedAddress(addr, allowFakeIp: allowFakeIp)) {
        throw PluginException(
          PluginErrorCode.blocked,
          'SSRF 防护已拦截私网或受限解析地址: $host -> ${addr.address}',
        );
      }
    }
  }
}
