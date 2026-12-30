#!/usr/bin/env node
/**
 * JMlis Plugin Host-Equivalent CLI Simulator & Schema Validator (apiVersion: 1)
 *
 * Mirrors the Flutter host contract:
 * - mobile/lib/plugins/security/plugin_url_guard.dart
 * - mobile/lib/plugins/runtime/plugin_host_bridge.dart
 * - mobile/lib/plugins/models/plugin_models.dart
 * - mobile/assets/plugins/jmlis_runtime.js
 *
 * Usage:
 *   node tools/test_plugin.mjs <pluginKey | path/to/file.js> [--no-domain-guard] [--dry-validate]
 */
import fs from 'node:fs';
import net from 'node:net';
import path from 'node:path';
import crypto from 'node:crypto';
import vm from 'node:vm';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const repoRoot = path.resolve(__dirname, '..');

const args = process.argv.slice(2);
const flags = new Set(args.filter((a) => a.startsWith('--')));
const positional = args.filter((a) => !a.startsWith('--'));
const targetArg = positional[0];
const noDomainGuard = flags.has('--no-domain-guard');
const dryValidate = flags.has('--dry-validate');

if (!targetArg) {
  console.error('Usage: node tools/test_plugin.mjs <pluginKey | path/to/main.js> [--no-domain-guard] [--dry-validate]');
  process.exit(1);
}

const runtimePath = path.join(__dirname, 'jmlis_runtime.js');
let pluginPath;
let pluginLabel;
if (targetArg.endsWith('.js') || targetArg.includes('/') || targetArg.includes('\\')) {
  pluginPath = path.resolve(process.cwd(), targetArg);
  pluginLabel = path.relative(repoRoot, pluginPath).replace(/\\/g, '/');
} else {
  pluginPath = path.join(repoRoot, 'plugins', targetArg, 'main.js');
  pluginLabel = `${targetArg}/main.js`;
}

if (!fs.existsSync(pluginPath)) {
  console.error(`Plugin not found: ${pluginPath}`);
  process.exit(1);
}

// ===== 1. PluginUrlGuard (mirrors plugin_url_guard.dart) =====

const NUMERIC_IP_LIKE = /^(?:\d+|0x[0-9a-f]+)$/i;
const DOTTED_NUMERIC_IP_LIKE = /^[0-9.xXa-fA-F]+$/;

function matchesDomain(host, allowedDomains) {
  const h = String(host || '').trim().toLowerCase();
  if (!h || !Array.isArray(allowedDomains)) return false;
  for (const raw of allowedDomains) {
    const d = String(raw || '').trim().toLowerCase().replace(/^\.+/, '');
    if (!d) continue;
    if (h === d || h.endsWith(`.${d}`)) return true;
  }
  return false;
}

function isIpLiteralHost(host) {
  const clean = host.startsWith('[') && host.endsWith(']')
    ? host.slice(1, -1)
    : host;
  if (net.isIP(clean) !== 0) return true;
  if (NUMERIC_IP_LIKE.test(clean)) return true;
  const parts = clean.split('.');
  if (parts.length >= 2 && parts.length <= 4 && DOTTED_NUMERIC_IP_LIKE.test(clean)) {
    if (parts.every((p) => NUMERIC_IP_LIKE.test(p))) return true;
  }
  return false;
}

function isBlockedHostname(host) {
  const h = String(host || '').trim().toLowerCase().replace(/\.+$/, '');
  if (!h || !h.includes('.')) return true;
  if (
    h === 'localhost' ||
    h.endsWith('.localhost') ||
    h.endsWith('.local') ||
    h.endsWith('.internal') ||
    h.endsWith('.home.arpa')
  ) {
    return true;
  }
  if (isIpLiteralHost(h)) return true;
  return false;
}

function effectivePort(u) {
  if (u.port) return Number(u.port);
  return u.protocol === 'https:' ? 443 : 80;
}

function isSameOrigin(a, b) {
  return (
    a.protocol.toLowerCase() === b.protocol.toLowerCase() &&
    a.hostname.toLowerCase() === b.hostname.toLowerCase() &&
    effectivePort(a) === effectivePort(b)
  );
}

function validateUrl(rawUrl, { allowHttp = false, allowedDomains = null } = {}) {
  let u;
  try {
    u = rawUrl instanceof URL ? rawUrl : new URL(String(rawUrl || '').trim());
  } catch {
    throw makeHostError('CONFIG', `无效 URL: ${rawUrl}`);
  }
  const scheme = u.protocol.replace(/:$/, '').toLowerCase();
  if (scheme !== 'https' && !(allowHttp && scheme === 'http')) {
    throw makeHostError('CONFIG', `禁止访问非安全协议: ${scheme} (${u.href})`);
  }
  if (u.username || u.password) {
    throw makeHostError('CONFIG', `禁止访问包含认证信息的 URL: ${u.href}`);
  }
  if (u.port) {
    const p = Number(u.port);
    const allowed = p === 443 || (allowHttp && p === 80);
    if (!allowed) {
      throw makeHostError('CONFIG', `禁止访问非标准端口: ${p} (${u.href})`);
    }
  }
  const host = u.hostname.trim().toLowerCase();
  if (isBlockedHostname(host)) {
    throw makeHostError('CONFIG', `禁止访问本机、内网或 IP 直连地址: ${host}`);
  }
  if (Array.isArray(allowedDomains) && allowedDomains.length > 0) {
    if (!matchesDomain(host, allowedDomains)) {
      throw makeHostError('CONFIG', `目标域名不在插件声明白名单内: ${host}`);
    }
  }
  return u;
}

function makeHostError(code, message, extra) {
  const err = new Error(message);
  err.code = code;
  if (extra !== undefined) err.extra = extra;
  return err;
}

// ===== 2. HTML Parser & Paragraph Extractor (mirrors package:html + plugin_host_bridge.dart) =====

function decodeEntities(s) {
  return String(s || '')
    .replace(/&amp;/g, '&')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&#39;|&apos;/g, "'")
    .replace(/&#x([0-9a-fA-F]+);/g, (_, hex) => String.fromCodePoint(parseInt(hex, 16)))
    .replace(/&#(\d+);/g, (_, n) => String.fromCodePoint(Number(n)))
    .replace(/&nbsp;/g, ' ');
}

function parseMiniHtml(html) {
  const VOID = new Set(['area', 'base', 'br', 'col', 'embed', 'hr', 'img', 'input', 'link', 'meta', 'param', 'source', 'track', 'wbr']);
  const root = { t: '#root', c: [] };
  const stack = [root];
  const src = String(html || '');
  const re = /<!--[\s\S]*?-->|<\/([a-zA-Z0-9_-]+)\s*>|<([a-zA-Z0-9_-]+)((?:\s+[^<>]*?)?)(\/?)>|([^<]+)/g;
  let m;
  while ((m = re.exec(src))) {
    if (m[1]) {
      const tag = m[1].toLowerCase();
      for (let i = stack.length - 1; i > 0; i--) {
        if (stack[i].t === tag) {
          stack.length = i;
          break;
        }
      }
    } else if (m[2]) {
      const tag = m[2].toLowerCase();
      const attrs = {};
      const attrRe = /([a-zA-Z0-9_:-]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+)))?/g;
      let am;
      while ((am = attrRe.exec(m[3] || ''))) {
        attrs[am[1].toLowerCase()] = decodeEntities(am[2] ?? am[3] ?? am[4] ?? '');
      }
      const node = { t: tag, a: attrs, c: [] };
      stack[stack.length - 1].c.push(node);
      if (!m[4] && (tag === 'script' || tag === 'style')) {
        const closeRe = new RegExp(`</${tag}\\s*>`, 'ig');
        closeRe.lastIndex = re.lastIndex;
        const closeMatch = closeRe.exec(src);
        if (closeMatch) {
          const rawText = src.slice(re.lastIndex, closeMatch.index);
          if (rawText) node.c.push(rawText);
          re.lastIndex = closeRe.lastIndex;
        }
      } else if (!m[4] && !VOID.has(tag)) {
        stack.push(node);
      }
    } else if (m[5]) {
      const txt = decodeEntities(m[5]);
      if (txt) stack[stack.length - 1].c.push(txt);
    }
  }
  return root;
}

function extractParagraphsFromAst(root) {
  const BLOCK = new Set(['p', 'div', 'section', 'article', 'li', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'blockquote', 'pre', 'tr']);
  const SKIP = new Set(['script', 'style', 'noscript', 'template', 'svg']);
  const paras = [];
  let buf = '';
  const flush = () => {
    const text = buf.replace(/\s+/g, ' ').trim();
    buf = '';
    if (text) paras.push(text);
  };
  const walk = (n) => {
    if (typeof n === 'string') {
      buf += n;
      return;
    }
    if (!n || !n.t) return;
    if (n.t === '#root') {
      for (const c of n.c || []) walk(c);
      return;
    }
    if (SKIP.has(n.t)) return;
    if (n.t === 'br') {
      flush();
      return;
    }
    const isBlock = BLOCK.has(n.t);
    if (isBlock) flush();
    for (const c of n.c || []) walk(c);
    if (isBlock) flush();
  };
  walk(root);
  flush();
  return paras;
}

// ===== 3. Host Primitives (mirrors plugin_host_bridge.dart) =====

const MAX_STORE_BYTES = 2 * 1024 * 1024;
const MAX_SECURE_VALUE_BYTES = 64 * 1024;
const MAX_TEXT_RESPONSE_BYTES = 10 * 1024 * 1024;
const MAX_REDIRECTS = 5;
const SECURE_KEY_RE = /^__auth_[A-Za-z0-9_-]{1,64}$/;

function stripSensitiveHeaders(headers) {
  const out = {};
  for (const [k, v] of Object.entries(headers || {})) {
    const lk = k.toLowerCase();
    if (lk === 'authorization' || lk === 'cookie' || lk === 'proxy-authorization') continue;
    out[k] = v;
  }
  return out;
}

function setHeaderIgnoreCase(target, key, value) {
  const lower = key.toLowerCase();
  for (const k of Object.keys(target)) {
    if (k.toLowerCase() === lower) delete target[k];
  }
  target[key] = value;
}

function hasHeaderIgnoreCase(target, lowerName) {
  return Object.keys(target).some((k) => k.toLowerCase() === lowerName);
}

function looksLikeCloudflareChallenge(status, headers, body) {
  if (status !== 403 && status !== 503 && status !== 429) return false;
  const mitigated = String(headers['cf-mitigated'] || '').toLowerCase();
  if (mitigated.includes('challenge')) return true;
  const sample = String(body || '').slice(0, 8192).toLowerCase();
  return (
    sample.includes('challenges.cloudflare.com') ||
    (sample.includes('just a moment') && sample.includes('cf-browser-verification')) ||
    sample.includes('_cf_chl_opt')
  );
}

function createHostBridge(getManifest) {
  const memStore = new Map();
  const secureStore = new Map();
  // domain -> Map(name -> value)
  const cookieJar = new Map();

  const allowedDomains = () => {
    const m = getManifest();
    return Array.isArray(m && m.domains) ? m.domains : [];
  };

  const defaultNetworkHeaders = () => {
    const m = getManifest();
    return (m && m.network && typeof m.network.headers === 'object' && m.network.headers) || {};
  };

  function buildCookieHeaderForHost(host) {
    const h = String(host || '').toLowerCase();
    const matched = [...cookieJar.keys()]
      .filter((d) => h === d || h.endsWith(`.${d}`))
      .sort((a, b) => a.length - b.length);
    const merged = new Map();
    for (const d of matched) {
      for (const [k, v] of cookieJar.get(d).entries()) {
        merged.set(k, v);
      }
    }
    return [...merged.entries()].map(([k, v]) => `${k}=${v}`).join('; ');
  }

  function captureSetCookies(uri, setCookieValues) {
    if (!Array.isArray(setCookieValues) || setCookieValues.length === 0) return;
    const domains = allowedDomains();
    if (domains.length === 0 || !matchesDomain(uri.hostname, domains)) return;
    const defaultDomain = uri.hostname.toLowerCase();

    for (const header of setCookieValues) {
      const parts = String(header || '').split(';');
      if (!parts.length) continue;
      const kv = parts[0].trim();
      const eq = kv.indexOf('=');
      if (eq <= 0) continue;
      const name = kv.slice(0, eq).trim();
      const value = kv.slice(eq + 1).trim();
      let domain = defaultDomain;
      let rejectedDomain = false;
      let expired = false;
      for (let i = 1; i < parts.length; i++) {
        const attr = parts[i].trim();
        const lower = attr.toLowerCase();
        if (lower.startsWith('domain=')) {
          const rawDomain = attr.slice(7).trim().toLowerCase().replace(/^\.+/, '');
          const hostMatches = defaultDomain === rawDomain || defaultDomain.endsWith(`.${rawDomain}`);
          if (!rawDomain || !hostMatches || !matchesDomain(rawDomain, domains)) {
            rejectedDomain = true;
            break;
          }
          domain = rawDomain;
        } else if (lower.startsWith('max-age=')) {
          const secs = Number(attr.slice(8).trim());
          if (Number.isFinite(secs) && secs <= 0) expired = true;
        } else if (lower.startsWith('expires=')) {
          const ts = Date.parse(attr.slice(8).trim());
          if (Number.isFinite(ts) && ts <= Date.now()) expired = true;
        }
      }
      if (rejectedDomain) continue;
      if (expired || !value) {
        const bucket = cookieJar.get(domain);
        if (bucket) {
          bucket.delete(name);
          if (bucket.size === 0) cookieJar.delete(domain);
        }
      } else {
        if (!cookieJar.has(domain)) cookieJar.set(domain, new Map());
        cookieJar.get(domain).set(name, value);
      }
    }
  }

  function prepareHeaders(uri, explicitHeaders) {
    const out = {};
    for (const [k, v] of Object.entries(defaultNetworkHeaders())) {
      if (v != null) setHeaderIgnoreCase(out, k, String(v));
    }
    for (const [k, v] of Object.entries(explicitHeaders || {})) {
      if (v != null) setHeaderIgnoreCase(out, k, String(v));
    }
    const domains = allowedDomains();
    if (domains.length > 0 && matchesDomain(uri.hostname, domains)) {
      if (!hasHeaderIgnoreCase(out, 'cookie')) {
        const cookieHeader = buildCookieHeaderForHost(uri.hostname);
        if (cookieHeader) out['Cookie'] = cookieHeader;
      }
    }
    return out;
  }

  function handleCrypto(op, a) {
    switch (op) {
      case 'md5':
        return crypto.createHash('md5').update(String(a.input || ''), 'utf8').digest('hex');
      case 'sha256':
        return crypto.createHash('sha256').update(String(a.input || ''), 'utf8').digest('hex');
      case 'hmacSha256':
        return crypto.createHmac('sha256', String(a.key || '')).update(String(a.input || ''), 'utf8').digest('hex');
      case 'base64Encode':
        return Buffer.from(String(a.input || ''), 'utf8').toString('base64');
      case 'base64Decode':
        return Buffer.from(String(a.input || ''), 'base64').toString('utf8');
      case 'xor': {
        const data = Buffer.from(String(a.dataBase64 || ''), 'base64');
        const key = Buffer.from(String(a.keyBase64 || ''), 'base64');
        if (key.length === 0) throw makeHostError('CONFIG', 'XOR key 不能为空');
        const out = Buffer.alloc(data.length);
        for (let i = 0; i < data.length; i++) out[i] = data[i] ^ key[i % key.length];
        return out.toString('base64');
      }
      case 'aesEcbDecrypt': {
        const data = Buffer.from(String(a.dataBase64 || ''), 'base64');
        const key = Buffer.from(String(a.keyBase64 || ''), 'base64');
        const algo = `aes-${key.length * 8}-ecb`;
        const decipher = crypto.createDecipheriv(algo, key, null);
        return Buffer.concat([decipher.update(data), decipher.final()]).toString('base64');
      }
      case 'aesCbcDecrypt': {
        const data = Buffer.from(String(a.dataBase64 || ''), 'base64');
        const key = Buffer.from(String(a.keyBase64 || ''), 'base64');
        const iv = Buffer.from(String(a.ivBase64 || ''), 'base64');
        const algo = `aes-${key.length * 8}-cbc`;
        const decipher = crypto.createDecipheriv(algo, key, iv);
        return Buffer.concat([decipher.update(data), decipher.final()]).toString('base64');
      }
      case 'aesCbcEncrypt': {
        const data = Buffer.from(String(a.dataBase64 || ''), 'base64');
        const key = Buffer.from(String(a.keyBase64 || ''), 'base64');
        const iv = Buffer.from(String(a.ivBase64 || ''), 'base64');
        const algo = `aes-${key.length * 8}-cbc`;
        const cipher = crypto.createCipheriv(algo, key, iv);
        return Buffer.concat([cipher.update(data), cipher.final()]).toString('base64');
      }
      default:
        throw makeHostError('UNSUPPORTED', `不支持的加密操作: ${op}`);
    }
  }

  return {
    async request(opts) {
      let currentUri;
      try {
        currentUri = new URL(String((opts && opts.url) || '').trim());
      } catch {
        throw makeHostError('CONFIG', `无效 URL: ${opts && opts.url}`);
      }
      let currentMethod = String((opts && opts.method) || 'GET').toUpperCase();
      let currentHeaders = { ...((opts && opts.headers) || {}) };
      let currentBody = opts && opts.body !== undefined ? opts.body : null;
      const followRedirects = !(opts && opts.followRedirects === false);
      const timeoutMs = Math.min(30000, Math.max(1000, Number((opts && opts.timeout) || 15000)));
      const domains = noDomainGuard ? null : allowedDomains();

      for (let hop = 0; hop <= MAX_REDIRECTS; hop++) {
        validateUrl(currentUri, { allowHttp: false, allowedDomains: domains && domains.length > 0 ? domains : null });
        const reqHeaders = prepareHeaders(currentUri, currentHeaders);
        const controller = new AbortController();
        const timer = setTimeout(() => controller.abort(), timeoutMs);
        let res;
        let bodyText;
        try {
          res = await fetch(currentUri.href, {
            method: currentMethod,
            headers: reqHeaders,
            body: currentMethod === 'GET' || currentMethod === 'HEAD' ? undefined : (currentBody ?? undefined),
            redirect: 'manual',
            signal: controller.signal,
          });
          const cl = Number(res.headers.get('content-length') || 0);
          if (cl > MAX_TEXT_RESPONSE_BYTES) {
            throw makeHostError('BLOCKED', `响应体超出大小上限 (10 MiB): ${currentUri.href}`);
          }
          bodyText = await res.text();
        } catch (err) {
          if (err && err.code) throw err;
          if (err && err.name === 'AbortError') {
            throw makeHostError('TIMEOUT', `请求超时: ${currentUri.href}`);
          }
          throw makeHostError('NETWORK', `网络错误: ${err && err.message ? err.message : err}`);
        } finally {
          clearTimeout(timer);
        }

        const setCookies = typeof res.headers.getSetCookie === 'function'
          ? res.headers.getSetCookie()
          : (res.headers.get('set-cookie') ? [res.headers.get('set-cookie')] : []);
        captureSetCookies(currentUri, setCookies);

        const status = res.status;
        if (followRedirects && [301, 302, 303, 307, 308].includes(status)) {
          const loc = res.headers.get('location');
          if (loc && loc.trim()) {
            if (hop === MAX_REDIRECTS) {
              throw makeHostError('HTTP', '重定向次数超过上限');
            }
            const nextUri = new URL(loc.trim(), currentUri);
            if (!isSameOrigin(currentUri, nextUri)) {
              currentHeaders = stripSensitiveHeaders(currentHeaders);
            }
            if (status === 303 || ((status === 301 || status === 302) && currentMethod === 'POST')) {
              currentMethod = 'GET';
              currentBody = null;
            }
            currentUri = nextUri;
            continue;
          }
        }

        if (Buffer.byteLength(bodyText, 'utf8') > MAX_TEXT_RESPONSE_BYTES) {
          throw makeHostError('BLOCKED', `响应体超出大小上限 (10 MiB): ${currentUri.href}`);
        }

        const outHeaders = {};
        res.headers.forEach((v, k) => { outHeaders[k.toLowerCase()] = v; });

        if (looksLikeCloudflareChallenge(status, outHeaders, bodyText)) {
          throw makeHostError('CLOUDFLARE', '站点触发 Cloudflare 安全验证，请完成验证后重试', { url: currentUri.href });
        }

        return { status, headers: outHeaders, body: bodyText, url: currentUri.href };
      }
      throw makeHostError('HTTP', '重定向次数超过上限');
    },

    async html(op, a) {
      const payload = a || {};
      if (op === 'parse') return parseMiniHtml(payload.html);
      if (op === 'paragraphs') {
        const doc = parseMiniHtml(payload.html);
        if (payload.selector) {
          return extractParagraphsFromAst(doc);
        }
        return extractParagraphsFromAst(doc);
      }
      throw makeHostError('UNSUPPORTED', `不支持的 HTML 操作: ${op}`);
    },

    async crypto(op, a) {
      return handleCrypto(op, a || {});
    },

    async cookies(op, a) {
      const payload = a || {};
      const domains = allowedDomains();
      switch (op) {
        case 'get': {
          let uri;
          try { uri = new URL(String(payload.url || '')); } catch { return ''; }
          if (!matchesDomain(uri.hostname, domains)) return '';
          return buildCookieHeaderForHost(uri.hostname);
        }
        case 'set': {
          let uri;
          try { uri = new URL(String(payload.url || '')); } catch {
            throw makeHostError('CONFIG', 'Cookie 域名不在白名单内');
          }
          if (!matchesDomain(uri.hostname, domains)) {
            throw makeHostError('CONFIG', `Cookie 域名不在白名单内: ${uri.hostname}`);
          }
          captureSetCookies(uri, [String(payload.cookie || '')]);
          return true;
        }
        case 'remove': {
          let uri;
          try { uri = new URL(String(payload.url || '')); } catch { return true; }
          const name = String(payload.name || '');
          const bucket = cookieJar.get(uri.hostname.toLowerCase());
          if (bucket && name) {
            bucket.delete(name);
            if (bucket.size === 0) cookieJar.delete(uri.hostname.toLowerCase());
          }
          return true;
        }
        case 'clear':
          cookieJar.clear();
          return true;
        default:
          throw makeHostError('UNSUPPORTED', `不支持的 Cookie 操作: ${op}`);
      }
    },

    async store(op, a) {
      const payload = a || {};
      const key = String(payload.key || '');
      if (key.startsWith('__auth_')) {
        if (!SECURE_KEY_RE.test(key)) {
          throw makeHostError('CONFIG', `非法安全存储键: ${key}`);
        }
        if (op === 'get') return secureStore.has(key) ? secureStore.get(key) : null;
        if (op === 'set') {
          const enc = JSON.stringify(payload.value);
          if (Buffer.byteLength(enc, 'utf8') > MAX_SECURE_VALUE_BYTES) {
            throw makeHostError('CONFIG', '安全存储值超出 64 KiB 上限');
          }
          secureStore.set(key, payload.value);
          return true;
        }
        if (op === 'remove') {
          secureStore.delete(key);
          return true;
        }
        if (op === 'flush') return true;
        throw makeHostError('UNSUPPORTED', `不支持的存储操作: ${op}`);
      }
      if (op === 'get') return memStore.has(key) ? memStore.get(key) : null;
      if (op === 'set') {
        if (!key || key.includes('..') || key.includes('/') || key.includes('\\')) {
          throw makeHostError('CONFIG', `非法存储键: ${key}`);
        }
        const prevExists = memStore.has(key);
        const prevVal = memStore.get(key);
        memStore.set(key, payload.value);
        const obj = Object.fromEntries(memStore.entries());
        if (Buffer.byteLength(JSON.stringify(obj), 'utf8') > MAX_STORE_BYTES) {
          if (prevExists) memStore.set(key, prevVal);
          else memStore.delete(key);
          throw makeHostError('CONFIG', '插件存储超出 2 MiB 配额限制');
        }
        return true;
      }
      if (op === 'remove') {
        memStore.delete(key);
        return true;
      }
      if (op === 'flush') return true;
      throw makeHostError('UNSUPPORTED', `不支持的存储操作: ${op}`);
    },

    log(level, payload) {
      console.log(`[${level}]`, payload);
    },
  };
}

// ===== 4. Strict Flutter-Aligned Schema Validators =====

const CONCRETE_TYPES = new Set(['comic', 'novel', 'video']);

function normalizeImageUrl(raw, { fallbackOrigin = '', upgradeHttpToHttps = false } = {}) {
  let out = String(raw == null ? '' : raw).trim();
  if (!out) return '';
  if (out.startsWith('//')) {
    const stripped = out.replace(/^\/+/, '');
    if (!stripped || stripped.startsWith('?') || stripped.startsWith('#')) return '';
    out = `https://${stripped}`;
  } else if (/^(https?):\/{3,}[^/?#]/i.test(out)) {
    out = out.replace(/^(https?):\/+/i, (_, s) => `${s.toLowerCase()}://`);
  } else if (out.startsWith('/') && fallbackOrigin && fallbackOrigin.trim()) {
    try {
      const base = new URL(fallbackOrigin.trim());
      if (base.protocol === 'https:' || base.protocol === 'http:') {
        out = new URL(out.replace(/ /g, '%20'), base).href;
      }
    } catch {
      return '';
    }
  }
  if (upgradeHttpToHttps && out.toLowerCase().startsWith('http://')) {
    out = `https://${out.slice(7)}`;
  }
  if (out.includes(' ')) out = out.replace(/ /g, '%20');
  return out;
}

function tryConcrete(raw) {
  const norm = String(raw == null ? '' : raw).trim().toLowerCase();
  return CONCRETE_TYPES.has(norm) ? norm : '';
}

function assertPublicHttpsUrl(raw, ctxLabel, { allowedDomains = null } = {}) {
  try {
    validateUrl(raw, { allowHttp: false, allowedDomains });
  } catch (err) {
    throw new Error(`[Schema] ${ctxLabel}: ${err.message}`);
  }
}

function validateFallbackHost(host, ctxLabel) {
  if (typeof host !== 'string') {
    throw new Error(`[Schema] ${ctxLabel}: fallbackHosts element must be a string, got ${typeof host}`);
  }
  const h = host.trim().toLowerCase();
  if (!h || h.includes('/') || h.includes('\\') || h.includes('?') || h.includes('#') || h.includes('@') || h.includes(':') || h.includes(' ')) {
    throw new Error(`[Schema] ${ctxLabel}: invalid fallbackHost "${host}" (hostname only, no scheme/port/path)`);
  }
  assertPublicHttpsUrl(`https://${h}/`, ctxLabel);
}

function validateWorkItem(item, label, manifest) {
  if (!item || typeof item !== 'object' || Array.isArray(item)) {
    throw new Error(`[Schema] ${label}: item must be an object`);
  }
  if (typeof item.id !== 'string' && typeof item.id !== 'number') {
    throw new Error(`[Schema] ${label}: missing id`);
  }
  if (!String(item.id).trim()) throw new Error(`[Schema] ${label}: empty id`);
  if (typeof item.title !== 'string' || !item.title.trim()) {
    throw new Error(`[Schema] ${label}: missing/empty title`);
  }
  const mt = item.mediaType ?? item.mediaKind;
  if (mt !== undefined && mt !== null && String(mt).trim() !== '' && !tryConcrete(mt)) {
    throw new Error(`[Schema] ${label}: invalid mediaType "${mt}"`);
  }
  if (item.cover) {
    const norm = normalizeImageUrl(item.cover, {
      fallbackOrigin: manifest.homepage || '',
      upgradeHttpToHttps: true,
    });
    if (norm) assertPublicHttpsUrl(norm, `${label}.cover`);
  }
}

function validateWorkPage(page, label, manifest) {
  if (!page || typeof page !== 'object' || Array.isArray(page)) {
    throw new Error(`[Schema] ${label}: expected object WorkPage`);
  }
  if (!Array.isArray(page.items)) {
    throw new Error(`[Schema] ${label}: items must be an Array`);
  }
  for (let i = 0; i < page.items.length; i++) {
    validateWorkItem(page.items[i], `${label}.items[${i}]`, manifest);
  }
}

function validateWorkDetail(detail, manifest) {
  if (!detail || typeof detail !== 'object' || Array.isArray(detail)) {
    throw new Error('[Schema] detail: expected object WorkDetail');
  }
  if (detail.id == null || !String(detail.id).trim()) {
    throw new Error('[Schema] detail: missing/empty id');
  }
  if (typeof detail.title !== 'string' || !detail.title.trim()) {
    throw new Error('[Schema] detail: missing/empty title');
  }
  if (detail.cover) {
    const norm = normalizeImageUrl(detail.cover, {
      fallbackOrigin: manifest.homepage || '',
      upgradeHttpToHttps: true,
    });
    if (norm) assertPublicHttpsUrl(norm, 'detail.cover');
  }
  if (detail.chapters !== undefined && detail.chapters !== null) {
    if (!Array.isArray(detail.chapters)) {
      throw new Error('[Schema] detail.chapters must be an Array or null');
    }
    for (let i = 0; i < detail.chapters.length; i++) {
      const ch = detail.chapters[i];
      if (!ch || typeof ch !== 'object') throw new Error(`[Schema] detail.chapters[${i}] must be an object`);
      if (ch.id == null || !String(ch.id).trim()) throw new Error(`[Schema] detail.chapters[${i}].id missing`);
    }
  }
  if (detail.tags !== undefined && detail.tags !== null) {
    if (!Array.isArray(detail.tags)) {
      throw new Error('[Schema] detail.tags must be an Array');
    }
    for (let i = 0; i < detail.tags.length; i++) {
      const t = detail.tags[i];
      if (typeof t === 'string') continue;
      if (!t || typeof t !== 'object') throw new Error(`[Schema] detail.tags[${i}] must be string or object`);
      if (Object.prototype.hasOwnProperty.call(t, 'tags')) {
        if (!Array.isArray(t.tags)) throw new Error(`[Schema] detail.tags[${i}].tags must be an Array`);
      } else if (typeof t.name !== 'string') {
        throw new Error(`[Schema] detail.tags[${i}].name must be a string`);
      }
    }
  }
}

function validateChapterPages(ch, label) {
  if (!ch || typeof ch !== 'object' || !Array.isArray(ch.pages)) {
    throw new Error(`[Schema] ${label}: expected { pages: Array }`);
  }
  for (let i = 0; i < ch.pages.length; i++) {
    const p = ch.pages[i];
    if (!p || typeof p !== 'object') throw new Error(`[Schema] ${label}.pages[${i}] must be an object`);
    const hasUrl = typeof p.url === 'string' && p.url.trim().length > 0;
    const hasToken = typeof p.token === 'string' && p.token.trim().length > 0;
    if (!hasUrl && !hasToken) {
      throw new Error(`[Schema] ${label}.pages[${i}]: must have url or token`);
    }
    if (hasUrl) {
      // Chapter images do NOT upgrade http:// -> https:// in Flutter fetchAndCacheImage!
      const norm = normalizeImageUrl(p.url, { upgradeHttpToHttps: false });
      assertPublicHttpsUrl(norm, `${label}.pages[${i}].url`);
    }
  }
}

function validateTextChapter(tc, label) {
  if (!tc || typeof tc !== 'object' || !Array.isArray(tc.paragraphs)) {
    throw new Error(`[Schema] ${label}: expected { title, paragraphs: string[] }`);
  }
  for (let i = 0; i < tc.paragraphs.length; i++) {
    if (typeof tc.paragraphs[i] !== 'string') {
      throw new Error(`[Schema] ${label}.paragraphs[${i}] must be a string`);
    }
  }
}

function validateHlsEnvelope(hls, ctxLabel) {
  if (!hls || typeof hls !== 'object' || Array.isArray(hls)) {
    throw new Error(`[Schema] ${ctxLabel}.hls must be an object`);
  }
  if (typeof hls.manifest !== 'string' || !hls.manifest.trimStart().startsWith('#EXTM3U')) {
    throw new Error(`[Schema] ${ctxLabel}.hls.manifest must be a string starting with #EXTM3U`);
  }
  if (Buffer.byteLength(hls.manifest, 'utf8') > 4 * 1024 * 1024) {
    throw new Error(`[Schema] ${ctxLabel}.hls.manifest exceeds 4 MiB`);
  }
  if (hls.keys !== undefined && hls.keys !== null) {
    if (typeof hls.keys !== 'object' || Array.isArray(hls.keys)) {
      throw new Error(`[Schema] ${ctxLabel}.hls.keys must be a plain object`);
    }
    const entries = Object.entries(hls.keys);
    if (entries.length > 64) {
      throw new Error(`[Schema] ${ctxLabel}.hls.keys exceeds max 64 entries`);
    }
    for (const [k, v] of entries) {
      if (!k || typeof v !== 'string' || !v.trim()) {
        throw new Error(`[Schema] ${ctxLabel}.hls.keys["${k}"] must be a non-empty base64 string`);
      }
      if (Buffer.byteLength(v.trim(), 'utf8') > 4096) {
        throw new Error(`[Schema] ${ctxLabel}.hls.keys["${k}"] exceeds 4 KiB`);
      }
    }
  }
}

function validateVideoSources(sources, label) {
  if (!Array.isArray(sources)) {
    throw new Error(`[Schema] ${label}: expected Array of VideoSource`);
  }
  for (let i = 0; i < sources.length; i++) {
    const s = sources[i];
    const ctx = `${label}[${i}]`;
    if (!s || typeof s !== 'object' || Array.isArray(s)) {
      throw new Error(`[Schema] ${ctx} must be an object`);
    }
    if (typeof s.url !== 'string' || !s.url.trim()) {
      throw new Error(`[Schema] ${ctx}.url is required`);
    }
    assertPublicHttpsUrl(s.url, `${ctx}.url`);
    if (s.fallbackHosts !== undefined && s.fallbackHosts !== null) {
      if (!Array.isArray(s.fallbackHosts)) {
        throw new Error(`[Schema] ${ctx}.fallbackHosts must be string[] (got ${typeof s.fallbackHosts}; do NOT pass an object map)`);
      }
      for (let j = 0; j < s.fallbackHosts.length; j++) {
        validateFallbackHost(s.fallbackHosts[j], `${ctx}.fallbackHosts[${j}]`);
      }
    }
    if (s.hls !== undefined && s.hls !== null) {
      validateHlsEnvelope(s.hls, ctx);
    }
  }
}

function validateWebVideo(wv, label) {
  if (wv === null || wv === undefined) return;
  if (typeof wv !== 'object' || Array.isArray(wv)) {
    throw new Error(`[Schema] ${label}: expected object { url, navigationDomains? }`);
  }
  if (typeof wv.url !== 'string' || !wv.url.trim()) {
    throw new Error(`[Schema] ${label}.url is required`);
  }
  const navDomains = Array.isArray(wv.navigationDomains)
    ? wv.navigationDomains.map((d) => String(d || '').trim().toLowerCase()).filter(Boolean)
    : [];
  assertPublicHttpsUrl(wv.url, `${label}.url`, {
    allowedDomains: navDomains.length > 0 ? navDomains : null,
  });
}

// ===== 5. Main Runner (QuickJS-Faithful Sandbox: NO global fetch / URL / URLSearchParams) =====

async function run() {
  const runtimeCode = fs.readFileSync(runtimePath, 'utf8');
  const pluginCode = fs.readFileSync(pluginPath, 'utf8');

  let manifest = null;
  const hostBridge = createHostBridge(() => manifest);
  const sandbox = {
    console,
    Jmlis: { __native: hostBridge },
  };
  sandbox.globalThis = sandbox;
  const ctx = vm.createContext(sandbox);
  vm.runInContext(runtimeCode, ctx, { filename: 'jmlis_runtime.js' });
  vm.runInContext(pluginCode, ctx, { filename: pluginLabel });
  manifest = JSON.parse(vm.runInContext('Jmlis.__inspectManifest()', ctx));

  async function call(method, callArgs = []) {
    const raw = await vm.runInContext(
      `Jmlis.__invoke('cli', ${JSON.stringify(method)}, ${JSON.stringify(JSON.stringify(callArgs))}, '{}')`,
      ctx,
    );
    const env = JSON.parse(raw);
    if (!env.ok) {
      const err = new Error(`${env.error.code}: ${env.error.message}`);
      err.code = env.error.code;
      throw err;
    }
    return env.data;
  }

  function resolveConcreteType(detail, item, feed) {
    return (
      tryConcrete(detail && (detail.mediaType || detail.mediaKind)) ||
      tryConcrete(item && (item.mediaType || item.mediaKind)) ||
      tryConcrete(feed && (feed.mediaType || feed.mediaKind)) ||
      tryConcrete(manifest.type) ||
      (Array.isArray(manifest.mediaTypes) ? manifest.mediaTypes.map(tryConcrete).find(Boolean) : '') ||
      'comic'
    );
  }

  async function smokeTestContent(detail, item, feed, labelPrefix = '') {
    const chapId = (detail.chapters && detail.chapters[0]?.id) || detail.singleChapterId || detail.id;
    const chapType = tryConcrete(
      detail.chapters && detail.chapters[0] && (detail.chapters[0].mediaType || detail.chapters[0].mediaKind),
    );
    const concreteType = chapType || resolveConcreteType(detail, item, feed);

    if (concreteType === 'comic' && manifest.capabilities.chapter) {
      const ch = await call('chapter', [detail.id, chapId]);
      validateChapterPages(ch, `${labelPrefix}chapter:comic`);
      console.log(`  [${labelPrefix}chapter:comic] pages=${ch.pages.length}`);
      if (ch.pages.length > 0 && !ch.pages[0].url && ch.pages[0].token && manifest.capabilities.resolveImage) {
        const resolved = await call('resolveImage', [{
          workId: detail.id,
          chapterId: chapId,
          index: 0,
          token: ch.pages[0].token,
        }]);
        if (!resolved || typeof resolved.url !== 'string' || !resolved.url.trim()) {
          throw new Error(`[Schema] ${labelPrefix}resolveImage: missing url`);
        }
        assertPublicHttpsUrl(normalizeImageUrl(resolved.url, { upgradeHttpToHttps: false }), `${labelPrefix}resolveImage.url`);
        console.log(`  [${labelPrefix}resolveImage] url=ok`);
      }
    } else if (concreteType === 'novel' && manifest.capabilities.textChapter) {
      const tc = await call('textChapter', [detail.id, chapId]);
      validateTextChapter(tc, `${labelPrefix}textChapter:novel`);
      console.log(`  [${labelPrefix}textChapter:novel] paragraphs=${tc.paragraphs.length}`);
    } else if (concreteType === 'video' && manifest.capabilities.videos) {
      let vs = null;
      let fallbackToWeb = false;
      try {
        vs = await call('videos', [detail.id, chapId]);
        validateVideoSources(vs, `${labelPrefix}videos:video`);
        console.log(`  [${labelPrefix}videos:video] sources=${vs.length}`);
        if (vs.length === 0) fallbackToWeb = true;
      } catch (err) {
        if (err.code === 'UNSUPPORTED' && manifest.capabilities.webVideo) {
          fallbackToWeb = true;
        } else {
          throw err;
        }
      }
      if (fallbackToWeb && manifest.capabilities.webVideo) {
        const wv = await call('webVideo', [detail.id, chapId]);
        validateWebVideo(wv, `${labelPrefix}webVideo:video`);
        console.log(`  [${labelPrefix}webVideo:video] url=${Boolean(wv && wv.url)}`);
      }
    } else if (concreteType === 'video' && manifest.capabilities.webVideo) {
      const wv = await call('webVideo', [detail.id, chapId]);
      validateWebVideo(wv, `${labelPrefix}webVideo:video`);
      console.log(`  [${labelPrefix}webVideo:video] url=${Boolean(wv && wv.url)}`);
    } else {
      console.log(`  [${labelPrefix}content:${concreteType}] skipped (capability unavailable)`);
    }
    return concreteType;
  }

  console.log(`Testing plugin: ${manifest.name} (${manifest.key}@${manifest.version}, ${manifest.type})`);
  console.log(`  [guard] domains=${JSON.stringify(manifest.domains)}, domainGuard=${!noDomainGuard}`);
  if (dryValidate) {
    console.log('DRY-VALIDATE OK');
    return;
  }

  if (manifest.capabilities.feed) {
    try { await call('init'); } catch (_) {}
    const defaultFeedObj = Array.isArray(manifest.feeds)
      ? manifest.feeds.find((f) => f.key === manifest.defaultFeed)
      : null;
    const p1 = await call('feed', [manifest.defaultFeed, { page: 1, options: {} }]);
    validateWorkPage(p1, 'feed p1', manifest);
    console.log(`  [feed p1] items=${p1.items.length}, hasNext=${p1.hasNext}`);
    if (p1.items.length === 0) throw new Error('defaultFeed returned 0 items');
    const first = p1.items[0];
    if (p1.hasNext) {
      const p2 = await call('feed', [manifest.defaultFeed, { page: 2, cursor: p1.cursor, options: {} }]);
      validateWorkPage(p2, 'feed p2', manifest);
      console.log(`  [feed p2] items=${p2.items.length}`);
    }
    if (manifest.capabilities.search) {
      const sr = await call('search', [{ keyword: first.title.slice(0, 2), page: 1, filters: {} }]);
      validateWorkPage(sr, 'search', manifest);
      console.log(`  [search] items=${sr.items.length}`);
    }
    const testedTypes = new Set();
    if (manifest.capabilities.detail) {
      // Flutter calls detail(workId) with a SINGLE argument (never passes preview)
      const detail = await call('detail', [first.id]);
      validateWorkDetail(detail, manifest);
      console.log(`  [detail] title="${detail.title}", chapters=${detail.chapters ? detail.chapters.length : 1}`);
      testedTypes.add(await smokeTestContent(detail, first, defaultFeedObj));

      if (manifest.type === 'mixed' && Array.isArray(manifest.feeds)) {
        for (const f of manifest.feeds) {
          if (!f || !f.mediaType || testedTypes.has(f.mediaType) || f.key === manifest.defaultFeed) continue;
          const fp = await call('feed', [f.key, { page: 1, options: {} }]);
          validateWorkPage(fp, `feed:${f.key}`, manifest);
          console.log(`  [feed:${f.key}] items=${fp.items.length}`);
          if (fp.items.length > 0) {
            const fd = await call('detail', [fp.items[0].id]);
            validateWorkDetail(fd, manifest);
            testedTypes.add(await smokeTestContent(fd, fp.items[0], f, `${f.key}/`));
          }
        }
      }
    }
  }
  console.log('ALL CHECKS PASSED');
}

run().catch((err) => {
  console.error('TEST FAILED:', err.message);
  process.exit(1);
});
