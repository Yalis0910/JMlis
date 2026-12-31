/*
 * JMlis Plugin Runtime v1 (shared between Flutter QuickJS and Node.js CLI)
 *
 * Host must inject `globalThis.Jmlis.__native` with 6 primitives:
 *   request(opts)       -> Promise<{ status, headers, body, bodyBase64?, url }>
 *   html(op, args)      -> Promise<any>
 *   crypto(op, args)    -> Promise<any>
 *   cookies(op, args)   -> Promise<any>
 *   store(op, args)     -> Promise<any>
 *   log(level, payload) -> void
 */
(function (root) {
  'use strict';

  function makeLookup(keys) {
    var map = Object.create(null);
    for (var i = 0; i < keys.length; i++) map[keys[i]] = true;
    return map;
  }

  var API_VERSION = 1;
  var CONCRETE_TYPES = makeLookup(['comic', 'novel', 'video']);
  var VALID_TYPES = makeLookup(['comic', 'novel', 'video', 'mixed']);
  var VALID_LAYOUTS = {
    grid: 'grid',
    list: 'list',
    timeline: 'timeline',
    shortvideo: 'shortVideo',
    masonry: 'masonry'
  };
  var VALID_PAGINATIONS = makeLookup(['paged', 'infinite']);
  var VALID_DETAIL_LAYOUTS = makeLookup(['standard', 'post', 'gallery', 'article']);
  var KEY_RE = /^[a-z0-9][a-z0-9_-]{1,31}$/;
  var RESERVED_KEYS = makeLookup([
    'jm', 'local', 'system', 'builtin', 'default',
    'con', 'prn', 'aux', 'nul',
    'com1', 'com2', 'com3', 'com4', 'com5', 'com6', 'com7', 'com8', 'com9',
    'lpt1', 'lpt2', 'lpt3', 'lpt4', 'lpt5', 'lpt6', 'lpt7', 'lpt8', 'lpt9'
  ]);
  var STANDARD_ERRORS = {
    CLOUDFLARE: true,
    CONFIRM_REQUIRED: true,
    LOGIN_REQUIRED: true,
    NOT_FOUND: true,
    BLOCKED: true,
    NETWORK: true,
    TIMEOUT: true,
    HTTP: true,
    PARSE: true,
    CONFIG: true,
    UNSUPPORTED: true,
    INTERNAL: true
  };
  var VOID_TAGS = {
    area: true, base: true, br: true, col: true, embed: true, hr: true,
    img: true, input: true, link: true, meta: true, param: true,
    source: true, track: true, wbr: true
  };
  var BLOCK_TAGS = {
    p: true, div: true, section: true, article: true, li: true,
    h1: true, h2: true, h3: true, h4: true, h5: true, h6: true,
    blockquote: true, pre: true, tr: true
  };
  var SKIP_TEXT_TAGS = {
    script: true, style: true, noscript: true, template: true, svg: true
  };

  function makeError(code, message, extra) {
    var normalized = String(code || 'INTERNAL').toUpperCase();
    if (!STANDARD_ERRORS[normalized]) normalized = 'INTERNAL';
    var err = new Error(String(message || normalized));
    err.name = 'PluginError';
    err.code = normalized;
    if (extra !== undefined) {
      err.extra = extra;
      if (extra && typeof extra === 'object' && extra.statusCode !== undefined && Number.isFinite(Number(extra.statusCode))) {
        err.statusCode = Number(extra.statusCode);
      }
    }
    return err;
  }

  function normalizeError(err) {
    if (!err) return { code: 'INTERNAL', message: 'Unknown error' };
    if (typeof err === 'string') return { code: 'INTERNAL', message: err };
    var code = err.code ? String(err.code).toUpperCase() : 'INTERNAL';
    if (!STANDARD_ERRORS[code]) code = 'INTERNAL';
    var out = {
      code: code,
      message: err.message ? String(err.message) : String(err)
    };
    if (err.statusCode !== undefined) out.statusCode = Number(err.statusCode);
    if (err.extra !== undefined) out.extra = err.extra;
    return out;
  }

  function collapseWhitespace(text) {
    return String(text == null ? '' : text).replace(/\s+/g, ' ').trim();
  }

  function parseCount(text) {
    if (typeof text === 'number') return Number.isFinite(text) ? Math.floor(text) : 0;
    var s = String(text || '').replace(/,/g, '').trim();
    if (!s) return 0;
    var m = s.match(/(\d+(?:\.\d+)?)\s*([kKmMwW萬万億亿]?)/);
    if (!m) return 0;
    var num = parseFloat(m[1]);
    var unit = m[2];
    if (unit === 'k' || unit === 'K') num *= 1e3;
    else if (unit === 'w' || unit === 'W' || unit === '万' || unit === '萬') num *= 1e4;
    else if (unit === 'm' || unit === 'M') num *= 1e6;
    else if (unit === '亿' || unit === '億') num *= 1e8;
    return Math.round(num);
  }

  function lruMap(maxSize) {
    var limit = Math.max(1, Number(maxSize) || 32);
    var map = new Map();
    return {
      get: function (k) {
        if (!map.has(k)) return undefined;
        var v = map.get(k);
        map.delete(k);
        map.set(k, v);
        return v;
      },
      set: function (k, v) {
        if (map.has(k)) map.delete(k);
        map.set(k, v);
        while (map.size > limit) {
          var first = map.keys().next().value;
          map.delete(first);
        }
        return v;
      },
      has: function (k) { return map.has(k); },
      delete: function (k) { return map.delete(k); },
      clear: function () { map.clear(); },
      get size() { return map.size; }
    };
  }

  function mapLimit(items, limit, fn) {
    var arr = Array.isArray(items) ? items : [];
    var conc = Math.max(1, Number(limit) || 1);
    var results = new Array(arr.length);
    var nextIdx = 0;
    function worker() {
      if (nextIdx >= arr.length) return Promise.resolve();
      var idx = nextIdx++;
      return Promise.resolve()
        .then(function () { return fn(arr[idx], idx); })
        .then(function (val) {
          results[idx] = val;
          return worker();
        });
    }
    var workers = [];
    for (var i = 0; i < Math.min(conc, arr.length); i++) {
      workers.push(worker());
    }
    return Promise.all(workers).then(function () { return results; });
  }

  // ===== Minimal RFC3986 URL / URLSearchParams polyfill (for QuickJS) =====
  function MiniURLSearchParams(init) {
    this._pairs = [];
    this._onMutate = null;
    if (!init) return;
    if (typeof init === 'string') {
      var s = init.charAt(0) === '?' ? init.slice(1) : init;
      if (!s) return;
      var parts = s.split('&');
      for (var i = 0; i < parts.length; i++) {
        if (!parts[i]) continue;
        var eq = parts[i].indexOf('=');
        var k = eq >= 0 ? parts[i].slice(0, eq) : parts[i];
        var v = eq >= 0 ? parts[i].slice(eq + 1) : '';
        try { k = decodeURIComponent(k.replace(/\+/g, ' ')); } catch (_) {}
        try { v = decodeURIComponent(v.replace(/\+/g, ' ')); } catch (_) {}
        this._pairs.push([k, v]);
      }
    } else if (typeof init === 'object') {
      var keys = Object.keys(init);
      for (var j = 0; j < keys.length; j++) {
        var key = keys[j];
        var val = init[key];
        if (val !== undefined && val !== null) {
          this._pairs.push([String(key), String(val)]);
        }
      }
    }
  }
  MiniURLSearchParams.prototype.get = function (k) {
    for (var i = 0; i < this._pairs.length; i++) {
      if (this._pairs[i][0] === k) return this._pairs[i][1];
    }
    return null;
  };
  MiniURLSearchParams.prototype.set = function (k, v) {
    var key = String(k);
    var val = String(v);
    var replaced = false;
    var next = [];
    for (var i = 0; i < this._pairs.length; i++) {
      if (this._pairs[i][0] === key) {
        if (!replaced) {
          next.push([key, val]);
          replaced = true;
        }
      } else {
        next.push(this._pairs[i]);
      }
    }
    if (!replaced) next.push([key, val]);
    this._pairs = next;
    if (typeof this._onMutate === 'function') this._onMutate();
  };
  MiniURLSearchParams.prototype.append = function (k, v) {
    this._pairs.push([String(k), String(v)]);
    if (typeof this._onMutate === 'function') this._onMutate();
  };
  MiniURLSearchParams.prototype.delete = function (k) {
    var key = String(k);
    var before = this._pairs.length;
    this._pairs = this._pairs.filter(function (p) { return p[0] !== key; });
    if (this._pairs.length !== before && typeof this._onMutate === 'function') this._onMutate();
  };
  MiniURLSearchParams.prototype.has = function (k) {
    return this.get(k) !== null;
  };
  MiniURLSearchParams.prototype.toString = function () {
    var out = [];
    for (var i = 0; i < this._pairs.length; i++) {
      out.push(encodeURIComponent(this._pairs[i][0]) + '=' + encodeURIComponent(this._pairs[i][1]));
    }
    return out.join('&');
  };

  function resolvePath(basePath, relPath) {
    var combined;
    if (relPath.charAt(0) === '/') {
      combined = relPath;
    } else {
      var slash = basePath.lastIndexOf('/');
      combined = (slash >= 0 ? basePath.slice(0, slash + 1) : '/') + relPath;
    }
    var segs = combined.split('/');
    var out = [];
    for (var i = 0; i < segs.length; i++) {
      var seg = segs[i];
      if (seg === '.') {
        if (i === segs.length - 1) out.push('');
        continue;
      }
      if (seg === '..') {
        if (out.length > 1) out.pop();
        if (i === segs.length - 1 && out[out.length - 1] !== '') out.push('');
        continue;
      }
      out.push(seg);
    }
    var joined = out.join('/');
    return joined.charAt(0) === '/' ? joined : '/' + joined;
  }

  function MiniURL(raw, base) {
    var input = String(raw == null ? '' : raw).trim();
    if (!input) throw new TypeError('Invalid URL');
    var parsedBase = null;
    if (base !== undefined && base !== null && String(base) !== '') {
      parsedBase = base instanceof MiniURL ? base : new MiniURL(String(base));
    }
    var normalizedInput = input;
    if (/^(?:https?|wss?|ftp):\/{3,}[^/?#]/i.test(normalizedInput)) {
      normalizedInput = normalizedInput.replace(/^(https?|wss?|ftp):\/+/i, '$1://');
    } else if (normalizedInput.slice(0, 2) === '//') {
      var stripped = normalizedInput.replace(/^\/+/, '');
      normalizedInput = stripped ? ('//' + stripped) : normalizedInput;
    }
    var absRe = /^([a-zA-Z][a-zA-Z0-9+.-]*):\/\/([^/?#]*)([^?#]*)(\?[^#]*)?(#.*)?$/;
    var m = normalizedInput.match(absRe);
    if (!m && normalizedInput.slice(0, 2) === '//') {
      if (!parsedBase) throw new TypeError('Invalid URL: ' + input);
      m = (parsedBase.protocol + normalizedInput).match(absRe);
    }
    if (m) {
      this.protocol = m[1].toLowerCase() + ':';
      var auth = m[2];
      var atIdx = auth.lastIndexOf('@');
      var hostPort = atIdx >= 0 ? auth.slice(atIdx + 1) : auth;
      if (atIdx >= 0) {
        var userInfo = auth.slice(0, atIdx);
        var uSep = userInfo.indexOf(':');
        this.username = uSep >= 0 ? userInfo.slice(0, uSep) : userInfo;
        this.password = uSep >= 0 ? userInfo.slice(uSep + 1) : '';
      } else {
        this.username = '';
        this.password = '';
      }
      if (hostPort.charAt(0) === '[') {
        var rb = hostPort.indexOf(']');
        if (rb < 0) throw new TypeError('Invalid IPv6 URL: ' + input);
        this.hostname = hostPort.slice(0, rb + 1).toLowerCase();
        var rest = hostPort.slice(rb + 1);
        this.port = rest.charAt(0) === ':' ? rest.slice(1) : '';
      } else {
        var cIdx = hostPort.lastIndexOf(':');
        if (cIdx >= 0) {
          this.hostname = hostPort.slice(0, cIdx).toLowerCase();
          this.port = hostPort.slice(cIdx + 1);
        } else {
          this.hostname = hostPort.toLowerCase();
          this.port = '';
        }
      }
      if ((this.protocol === 'https:' && this.port === '443') ||
          (this.protocol === 'http:' && this.port === '80')) {
        this.port = '';
      }
      this.host = this.port ? (this.hostname + ':' + this.port) : this.hostname;
      this.origin = this.protocol + '//' + this.host;
      this.pathname = m[3] ? resolvePath('/', m[3]) : '/';
      this._rawSearch = (m[4] && m[4] !== '?') ? m[4] : '';
      this._paramsDirty = false;
      this._searchParams = new MiniURLSearchParams(this._rawSearch);
      var selfAbs = this;
      this._searchParams._onMutate = function () { selfAbs._paramsDirty = true; };
      this.hash = m[5] && m[5] !== '#' ? m[5] : '';
    } else if (parsedBase) {
      var rm = input.match(/^([^?#]*)(\?[^#]*)?(#.*)?$/);
      if (!rm) throw new TypeError('Invalid URL: ' + input);
      this.protocol = parsedBase.protocol;
      this.username = parsedBase.username;
      this.password = parsedBase.password;
      this.hostname = parsedBase.hostname;
      this.port = parsedBase.port;
      this.host = parsedBase.host;
      this.origin = parsedBase.origin;
      var relPath = rm[1] || '';
      if (!relPath) {
        this.pathname = parsedBase.pathname;
        this._rawSearch = rm[2] !== undefined ? (rm[2] === '?' ? '' : rm[2]) : parsedBase.search;
      } else {
        this.pathname = resolvePath(parsedBase.pathname, relPath);
        this._rawSearch = (rm[2] && rm[2] !== '?') ? rm[2] : '';
      }
      this._paramsDirty = false;
      this._searchParams = new MiniURLSearchParams(this._rawSearch);
      var selfRel = this;
      this._searchParams._onMutate = function () { selfRel._paramsDirty = true; };
      this.hash = rm[3] && rm[3] !== '#' ? rm[3] : '';
    } else {
      throw new TypeError('Invalid URL: ' + input);
    }
  }
  Object.defineProperty(MiniURL.prototype, 'searchParams', {
    get: function () { return this._searchParams; },
    set: function (v) {
      this._searchParams = v instanceof MiniURLSearchParams ? v : new MiniURLSearchParams(v);
      var self = this;
      this._searchParams._onMutate = function () { self._paramsDirty = true; };
      this._paramsDirty = true;
    },
    enumerable: true
  });
  Object.defineProperty(MiniURL.prototype, 'search', {
    get: function () {
      if (!this._paramsDirty) {
        return this._rawSearch || '';
      }
      var q = this._searchParams ? this._searchParams.toString() : '';
      return q ? ('?' + q) : '';
    },
    set: function (v) {
      var s = String(v == null ? '' : v);
      this._rawSearch = (!s || s === '?') ? '' : (s.charAt(0) === '?' ? s : ('?' + s));
      this._paramsDirty = false;
      this._searchParams = new MiniURLSearchParams(this._rawSearch);
      var self = this;
      this._searchParams._onMutate = function () { self._paramsDirty = true; };
    },
    enumerable: true
  });
  MiniURL.prototype.toString = function () {
    var search = this.search;
    var auth = this.username ? (this.username + (this.password ? ':' + this.password : '') + '@') : '';
    return this.protocol + '//' + auth + this.host + this.pathname + search + (this.hash || '');
  };
  Object.defineProperty(MiniURL.prototype, 'href', {
    get: function () { return this.toString(); },
    enumerable: true
  });

  if (typeof root.URL === 'undefined') root.URL = MiniURL;
  if (typeof root.URLSearchParams === 'undefined') root.URLSearchParams = MiniURLSearchParams;

  // ===== Lightweight AST wrapper + CSS selector engine =====
  function escapeHtml(text) {
    return String(text == null ? '' : text)
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;');
  }

  function escapeAttr(text) {
    return escapeHtml(text).replace(/"/g, '&quot;');
  }

  function nodeText(node, out) {
    if (!node) return;
    if (typeof node === 'string') {
      out.push(node);
      return;
    }
    if (node.t && SKIP_TEXT_TAGS[node.t]) return;
    var ch = node.c;
    if (!ch) return;
    for (var i = 0; i < ch.length; i++) {
      nodeText(ch[i], out);
    }
  }

  function nodeInnerHtml(node) {
    if (!node || typeof node === 'string') return '';
    var ch = node.c;
    if (!ch || !ch.length) return '';
    var parts = [];
    for (var i = 0; i < ch.length; i++) {
      var child = ch[i];
      if (typeof child === 'string') {
        parts.push(escapeHtml(child));
      } else {
        var tag = child.t || '';
        if (!tag || tag === '#root') {
          parts.push(nodeInnerHtml(child));
          continue;
        }
        var attrs = child.a || {};
        var attrStr = '';
        var keys = Object.keys(attrs);
        for (var j = 0; j < keys.length; j++) {
          attrStr += ' ' + keys[j] + '="' + escapeAttr(attrs[keys[j]]) + '"';
        }
        if (VOID_TAGS[tag]) {
          parts.push('<' + tag + attrStr + '>');
        } else {
          parts.push('<' + tag + attrStr + '>' + nodeInnerHtml(child) + '</' + tag + '>');
        }
      }
    }
    return parts.join('');
  }

  function splitSelectorList(selector) {
    var parts = [];
    var buf = '';
    var paren = 0;
    var bracket = 0;
    var quote = '';
    for (var i = 0; i < selector.length; i++) {
      var c = selector.charAt(i);
      if (quote) {
        buf += c;
        if (c === quote && selector.charAt(i - 1) !== '\\') quote = '';
        continue;
      }
      if (c === '"' || c === "'") { quote = c; buf += c; continue; }
      if (c === '(') paren++;
      else if (c === ')') paren = Math.max(0, paren - 1);
      else if (c === '[') bracket++;
      else if (c === ']') bracket = Math.max(0, bracket - 1);
      if (c === ',' && paren === 0 && bracket === 0) {
        if (buf.trim()) parts.push(buf.trim());
        buf = '';
      } else {
        buf += c;
      }
    }
    if (buf.trim()) parts.push(buf.trim());
    return parts;
  }

  function parseCombinators(selector) {
    var tokens = [];
    var buf = '';
    var paren = 0;
    var bracket = 0;
    var quote = '';
    var nextComb = ' ';
    function flush() {
      var s = buf.trim();
      if (s) {
        tokens.push({ comb: tokens.length === 0 ? '' : nextComb, sel: s });
      }
      buf = '';
    }
    for (var i = 0; i < selector.length; i++) {
      var c = selector.charAt(i);
      if (quote) {
        buf += c;
        if (c === quote && selector.charAt(i - 1) !== '\\') quote = '';
        continue;
      }
      if (c === '"' || c === "'") { quote = c; buf += c; continue; }
      if (c === '(') { paren++; buf += c; continue; }
      if (c === ')') { paren = Math.max(0, paren - 1); buf += c; continue; }
      if (c === '[') { bracket++; buf += c; continue; }
      if (c === ']') { bracket = Math.max(0, bracket - 1); buf += c; continue; }
      if (paren === 0 && bracket === 0) {
        if (c === '>') {
          flush();
          nextComb = '>';
          continue;
        }
        if (/\s/.test(c)) {
          if (buf.trim()) {
            flush();
            nextComb = ' ';
          }
          continue;
        }
      }
      buf += c;
    }
    flush();
    return tokens;
  }

  function parseSimpleSelector(sel) {
    var res = { tag: '', id: '', classes: [], attrs: [], nots: [], pseudos: [] };
    var i = 0;
    while (i < sel.length) {
      var c = sel.charAt(i);
      if (c === '#') {
        i++;
        var idStart = i;
        while (i < sel.length && /[a-zA-Z0-9_-]/.test(sel.charAt(i))) i++;
        res.id = sel.slice(idStart, i);
      } else if (c === '.') {
        i++;
        var clStart = i;
        while (i < sel.length && /[a-zA-Z0-9_-]/.test(sel.charAt(i))) i++;
        res.classes.push(sel.slice(clStart, i));
      } else if (c === '[') {
        var rb = -1;
        var inQ = '';
        for (var q = i + 1; q < sel.length; q++) {
          var ch = sel.charAt(q);
          if (inQ) {
            if (ch === inQ && sel.charAt(q - 1) !== '\\') inQ = '';
          } else if (ch === '"' || ch === "'") {
            inQ = ch;
          } else if (ch === ']') {
            rb = q;
            break;
          }
        }
        if (rb < 0) break;
        var inside = sel.slice(i + 1, rb).trim();
        var am = inside.match(/^([a-zA-Z0-9_:-]+)(?:\s*([*^$|~]?=)\s*(?:"([^"]*)"|'([^']*)'|([^\]]*)))?$/);
        if (am) {
          res.attrs.push({
            name: am[1].toLowerCase(),
            op: am[2] || '',
            val: am[3] !== undefined ? am[3] : (am[4] !== undefined ? am[4] : (am[5] || '').trim())
          });
        }
        i = rb + 1;
      } else if (c === ':') {
        if (sel.slice(i, i + 5) === ':not(') {
          var depth = 1;
          var j = i + 5;
          while (j < sel.length && depth > 0) {
            if (sel.charAt(j) === '(') depth++;
            else if (sel.charAt(j) === ')') depth--;
            j++;
          }
          res.nots.push(sel.slice(i + 5, j - 1).trim());
          i = j;
        } else {
          var pStart = i + 1;
          i++;
          while (i < sel.length && /[a-zA-Z0-9_-]/.test(sel.charAt(i))) i++;
          var pName = sel.slice(pStart, i).toLowerCase();
          var pArg = '';
          if (sel.charAt(i) === '(') {
            var d = 1;
            var aStart = i + 1;
            i++;
            while (i < sel.length && d > 0) {
              if (sel.charAt(i) === '(') d++;
              else if (sel.charAt(i) === ')') d--;
              i++;
            }
            pArg = sel.slice(aStart, i - 1).trim();
          }
          res.pseudos.push({ name: pName, arg: pArg });
        }
      } else if (c === '*') {
        res.tag = '*';
        i++;
      } else {
        var tStart = i;
        while (i < sel.length && /[a-zA-Z0-9_-]/.test(sel.charAt(i))) i++;
        if (i > tStart) {
          res.tag = sel.slice(tStart, i).toLowerCase();
        } else {
          i++;
        }
      }
    }
    return res;
  }

  function matchNth(idx, total, arg) {
    var s = String(arg || '').replace(/\s+/g, '').toLowerCase();
    if (s === 'odd') return idx % 2 === 1;
    if (s === 'even') return idx % 2 === 0;
    if (/^\d+$/.test(s)) return idx === Number(s);
    var m = s.match(/^([+-]?\d*)n([+-]\d+)?$/);
    if (!m) return false;
    var a = m[1] === '' || m[1] === '+' ? 1 : (m[1] === '-' ? -1 : Number(m[1]));
    var b = m[2] ? Number(m[2]) : 0;
    if (a === 0) return idx === b;
    var diff = idx - b;
    if (diff % a !== 0) return false;
    return diff / a >= 0;
  }

  function matchesSimple(node, parsed, parentNode) {
    if (!node || typeof node === 'string' || !node.t || node.t === '#root') return false;
    if (parsed.tag && parsed.tag !== '*' && node.t !== parsed.tag) return false;
    var attrs = node.a || {};
    if (parsed.id && attrs.id !== parsed.id) return false;
    if (parsed.classes.length) {
      var clsList = (' ' + String(attrs['class'] || '').replace(/\s+/g, ' ').trim() + ' ');
      for (var i = 0; i < parsed.classes.length; i++) {
        if (clsList.indexOf(' ' + parsed.classes[i] + ' ') < 0) return false;
      }
    }
    for (var j = 0; j < parsed.attrs.length; j++) {
      var rule = parsed.attrs[j];
      var has = Object.prototype.hasOwnProperty.call(attrs, rule.name);
      if (!rule.op) {
        if (!has) return false;
        continue;
      }
      if (!has) return false;
      var actual = String(attrs[rule.name]);
      var expected = rule.val;
      if (rule.op === '=') { if (actual !== expected) return false; }
      else if (rule.op === '*=') { if (actual.indexOf(expected) < 0) return false; }
      else if (rule.op === '^=') { if (actual.indexOf(expected) !== 0) return false; }
      else if (rule.op === '$=') {
        if (expected.length > actual.length || actual.slice(actual.length - expected.length) !== expected) return false;
      } else if (rule.op === '~=') {
        if ((' ' + actual.replace(/\s+/g, ' ').trim() + ' ').indexOf(' ' + expected + ' ') < 0) return false;
      } else if (rule.op === '|=') {
        if (actual !== expected && actual.indexOf(expected + '-') !== 0) return false;
      }
    }
    if (parsed.pseudos && parsed.pseudos.length) {
      var elemSibs = null;
      var elemIdx = -1;
      function ensureSibs() {
        if (elemSibs !== null) return;
        elemSibs = [];
        var list = (parentNode && parentNode.c) ? parentNode.c : [];
        for (var si = 0; si < list.length; si++) {
          var cand = list[si];
          if (cand && typeof cand !== 'string' && cand.t && cand.t !== '#root') {
            if (cand === node) elemIdx = elemSibs.length + 1;
            elemSibs.push(cand);
          }
        }
      }
      for (var p = 0; p < parsed.pseudos.length; p++) {
        var ps = parsed.pseudos[p];
        if (ps.name === 'first-child') {
          ensureSibs();
          if (elemIdx !== 1) return false;
        } else if (ps.name === 'last-child') {
          ensureSibs();
          if (elemIdx !== elemSibs.length || elemIdx < 1) return false;
        } else if (ps.name === 'nth-child') {
          ensureSibs();
          if (elemIdx < 1 || !matchNth(elemIdx, elemSibs.length, ps.arg)) return false;
        } else if (ps.name === 'empty') {
          if (node.c && node.c.length > 0) return false;
        } else if (ps.name === 'checked' || ps.name === 'disabled' || ps.name === 'selected') {
          if (!Object.prototype.hasOwnProperty.call(attrs, ps.name)) return false;
        } else {
          return false;
        }
      }
    }
    for (var k = 0; k < parsed.nots.length; k++) {
      if (matchesSimple(node, parseSimpleSelector(parsed.nots[k]), parentNode)) return false;
    }
    return true;
  }

  function matchChain(node, parents, chain) {
    if (!chain.length) return false;
    var idx = chain.length - 1;
    var pIdx = parents.length - 1;
    if (!matchesSimple(node, parseSimpleSelector(chain[idx].sel), pIdx >= 0 ? parents[pIdx] : null)) return false;
    while (idx > 0) {
      var comb = chain[idx].comb;
      var target = parseSimpleSelector(chain[idx - 1].sel);
      if (comb === '>') {
        if (pIdx < 0 || !matchesSimple(parents[pIdx], target, pIdx >= 1 ? parents[pIdx - 1] : null)) return false;
        pIdx--;
      } else {
        var found = false;
        while (pIdx >= 0) {
          if (matchesSimple(parents[pIdx], target, pIdx >= 1 ? parents[pIdx - 1] : null)) {
            found = true;
            pIdx--;
            break;
          }
          pIdx--;
        }
        if (!found) return false;
      }
      idx--;
    }
    return true;
  }

  function collectMatches(rootNode, selector, firstOnly) {
    var groups = splitSelectorList(String(selector || '')).map(parseCombinators).filter(function (g) { return g.length > 0; });
    if (!groups.length) return [];
    var results = [];
    var parents = [];
    function walk(node, skipSelf) {
      if (firstOnly && results.length > 0) return;
      if (!node || typeof node === 'string') return;
      if (!skipSelf && node.t && node.t !== '#root') {
        for (var g = 0; g < groups.length; g++) {
          if (matchChain(node, parents, groups[g])) {
            results.push(wrapNode(node));
            if (firstOnly) return;
            break;
          }
        }
      }
      var ch = node.c;
      if (!ch || !ch.length) return;
      if (!skipSelf && node.t && node.t !== '#root') parents.push(node);
      for (var i = 0; i < ch.length; i++) {
        walk(ch[i], false);
        if (firstOnly && results.length > 0) break;
      }
      if (!skipSelf && node.t && node.t !== '#root') parents.pop();
    }
    walk(rootNode, true);
    return results;
  }

  function wrapNode(raw) {
    return {
      __raw: raw,
      tag: raw && raw.t ? raw.t : '',
      attr: function (name) {
        if (!raw || !raw.a) return '';
        var key = String(name || '').toLowerCase();
        return Object.prototype.hasOwnProperty.call(raw.a, key) ? String(raw.a[key]) : '';
      },
      text: function () {
        var out = [];
        nodeText(raw, out);
        return collapseWhitespace(out.join(''));
      },
      rawText: function () {
        var out = [];
        nodeText(raw, out);
        return out.join('');
      },
      innerHtml: function () {
        return nodeInnerHtml(raw);
      },
      get innerHTML() {
        return nodeInnerHtml(raw);
      },
      select: function (selector) {
        return collectMatches(raw, selector, false);
      },
      selectFirst: function (selector) {
        var list = collectMatches(raw, selector, true);
        return list.length ? list[0] : null;
      }
    };
  }

  function extractParagraphsFromNode(node) {
    var paras = [];
    var current = [];
    function flush() {
      var line = collapseWhitespace(current.join(''));
      if (line) paras.push(line);
      current = [];
    }
    function walk(n, inPre) {
      if (!n) return;
      if (typeof n === 'string') {
        if (inPre && n.indexOf('\n') >= 0) {
          var lines = n.split(/\r?\n/);
          for (var li = 0; li < lines.length; li++) {
            if (lines[li]) current.push(lines[li]);
            if (li < lines.length - 1) flush();
          }
        } else {
          current.push(n);
        }
        return;
      }
      var tag = n.t || '';
      if (SKIP_TEXT_TAGS[tag]) return;
      if (tag === 'br') {
        flush();
        return;
      }
      var isBlock = Boolean(BLOCK_TAGS[tag]);
      var nextInPre = inPre || tag === 'pre';
      if (isBlock) flush();
      var ch = n.c || [];
      for (var i = 0; i < ch.length; i++) walk(ch[i], nextInPre);
      if (isBlock) flush();
    }
    walk(node, false);
    flush();
    return paras;
  }

  // ===== Plugin registry & invocation host =====
  var _registered = null;
  var _pluginMeta = null;

  var Jmlis = root.Jmlis || {};
  Jmlis.API_VERSION = API_VERSION;
  Jmlis.error = makeError;

  Jmlis.url = {
    parse: function (raw, base) {
      try { return new root.URL(raw, base); } catch (_) { return null; }
    },
    resolve: function (base, rel) {
      try { return new root.URL(rel, base).href; } catch (_) { return ''; }
    },
    buildQuery: function (params) {
      if (!params || typeof params !== 'object') return '';
      var sp = new MiniURLSearchParams(params);
      return sp.toString();
    }
  };

  Jmlis.utils = {
    lruMap: lruMap,
    mapLimit: mapLimit,
    parseCount: parseCount,
    collapseWhitespace: collapseWhitespace
  };

  Jmlis.html = {
    parse: function (htmlString) {
      return Promise.resolve(Jmlis.__native.html('parse', { html: String(htmlString || '') }))
        .then(function (ast) { return wrapNode(ast || { t: '#root', c: [] }); });
    },
    paragraphs: function (docOrHtml, selector) {
      if (docOrHtml && typeof docOrHtml === 'object' && docOrHtml.__raw) {
        var target = selector ? docOrHtml.selectFirst(selector) : docOrHtml;
        return target ? extractParagraphsFromNode(target.__raw) : [];
      }
      return Promise.resolve(
        Jmlis.__native.html('paragraphs', {
          html: String(docOrHtml || ''),
          selector: selector ? String(selector) : ''
        })
      );
    }
  };

  Jmlis.crypto = {
    md5: function (input) { return Jmlis.__native.crypto('md5', { input: String(input || '') }); },
    sha256: function (input) { return Jmlis.__native.crypto('sha256', { input: String(input || '') }); },
    hmacSha256: function (input, key) {
      return Jmlis.__native.crypto('hmacSha256', { input: String(input || ''), key: String(key || '') });
    },
    aesEcbDecrypt: function (dataBase64, keyBase64) {
      return Jmlis.__native.crypto('aesEcbDecrypt', { dataBase64: dataBase64, keyBase64: keyBase64 });
    },
    aesCbcDecrypt: function (dataBase64, keyBase64, ivBase64) {
      return Jmlis.__native.crypto('aesCbcDecrypt', { dataBase64: dataBase64, keyBase64: keyBase64, ivBase64: ivBase64 });
    },
    aesCbcEncrypt: function (dataBase64, keyBase64, ivBase64) {
      return Jmlis.__native.crypto('aesCbcEncrypt', { dataBase64: dataBase64, keyBase64: keyBase64, ivBase64: ivBase64 });
    },
    xor: function (dataBase64, keyBase64) {
      return Jmlis.__native.crypto('xor', { dataBase64: dataBase64, keyBase64: keyBase64 });
    },
    base64Encode: function (input) { return Jmlis.__native.crypto('base64Encode', { input: String(input || '') }); },
    base64Decode: function (input) { return Jmlis.__native.crypto('base64Decode', { input: String(input || '') }); }
  };

  function deriveCapabilities(def) {
    function hasFn(name) { return typeof def[name] === 'function'; }
    return {
      feed: hasFn('feed'),
      search: hasFn('search'),
      filterOptions: hasFn('filterOptions'),
      searchSuggestions: hasFn('searchSuggestions'),
      detail: hasFn('detail'),
      comments: hasFn('comments'),
      related: hasFn('related'),
      chapter: hasFn('chapter'),
      resolveImage: hasFn('resolveImage'),
      textChapter: hasFn('textChapter'),
      videos: hasFn('videos'),
      webVideo: hasFn('webVideo'),
      login: hasFn('login'),
      logout: hasFn('logout'),
      checkAccount: hasFn('checkAccount'),
      favorites: hasFn('favorites'),
      favoriteFolders: hasFn('favoriteFolders'),
      interaction: hasFn('interaction'),
      onSettingsChanged: hasFn('onSettingsChanged')
    };
  }

  function hasCapabilityForMediaType(mediaType, caps) {
    if (mediaType === 'comic') return Boolean(caps.chapter);
    if (mediaType === 'novel') return Boolean(caps.textChapter);
    if (mediaType === 'video') return Boolean(caps.videos || caps.webVideo);
    return false;
  }

  function resolveRegisteredMediaTypes(def, type, caps) {
    if (type !== 'mixed') return [type];
    var seen = {};
    var out = [];
    if (Array.isArray(def.mediaTypes)) {
      for (var i = 0; i < def.mediaTypes.length; i++) {
        var raw = def.mediaTypes[i];
        var norm = String(raw == null ? '' : raw).trim().toLowerCase();
        if (!CONCRETE_TYPES[norm]) {
          throw makeError('CONFIG', 'Invalid mediaType in mediaTypes: ' + raw);
        }
        if (!seen[norm]) {
          seen[norm] = true;
          out.push(norm);
        }
      }
      if (!out.length) {
        throw makeError('CONFIG', 'Mixed plugin mediaTypes must not be empty');
      }
      for (var j = 0; j < out.length; j++) {
        if (!hasCapabilityForMediaType(out[j], caps)) {
          throw makeError(
            'CONFIG',
            'Mixed plugin declares mediaType "' + out[j] + '" without implementing required method'
          );
        }
      }
      return out;
    }
    var candidates = ['comic', 'novel', 'video'];
    for (var k = 0; k < candidates.length; k++) {
      if (hasCapabilityForMediaType(candidates[k], caps)) {
        out.push(candidates[k]);
      }
    }
    if (!out.length) {
      throw makeError(
        'CONFIG',
        'Mixed plugin must implement at least one of chapter, textChapter, videos, or webVideo'
      );
    }
    return out;
  }

  function normalizeLayout(raw) {
    if (raw === undefined || raw === null) return null;
    var key = String(raw).trim().toLowerCase();
    return Object.prototype.hasOwnProperty.call(VALID_LAYOUTS, key) ? VALID_LAYOUTS[key] : null;
  }

  function normalizePagination(raw) {
    if (raw === undefined || raw === null) return null;
    var key = String(raw).trim().toLowerCase();
    return VALID_PAGINATIONS[key] ? key : null;
  }

  function normalizeDetailLayout(raw) {
    if (raw === undefined || raw === null) return null;
    var key = String(raw).trim().toLowerCase();
    return VALID_DETAIL_LAYOUTS[key] ? key : null;
  }

  function normalizeRegisteredFeeds(feeds) {
    if (!Array.isArray(feeds)) return [];
    var rawList = JSON.parse(JSON.stringify(feeds));
    return rawList.map(function (f) {
      if (!f || typeof f !== 'object') return f;
      var mtRaw = f.mediaType !== undefined ? f.mediaType : f.mediaKind;
      if (mtRaw !== undefined && mtRaw !== null && String(mtRaw).trim() !== '') {
        var mt = String(mtRaw).trim().toLowerCase();
        if (CONCRETE_TYPES[mt]) f.mediaType = mt;
        else delete f.mediaType;
      }
      if (f.layout !== undefined && f.layout !== null) {
        var ly = normalizeLayout(f.layout);
        if (ly) f.layout = ly;
        else delete f.layout;
      }
      if (f.pagination !== undefined && f.pagination !== null) {
        var pg = normalizePagination(f.pagination);
        if (pg) f.pagination = pg;
        else delete f.pagination;
      }
      if (f.detailLayout !== undefined && f.detailLayout !== null) {
        var dl = normalizeDetailLayout(f.detailLayout);
        if (dl) f.detailLayout = dl;
        else delete f.detailLayout;
      }
      return f;
    });
  }

  Jmlis.register = function (def) {
    if (!def || typeof def !== 'object') {
      throw makeError('CONFIG', 'Plugin definition must be an object');
    }
    var apiVersion = Number(def.apiVersion);
    if (apiVersion !== API_VERSION) {
      throw makeError('CONFIG', 'Unsupported apiVersion: ' + def.apiVersion);
    }
    var key = String(def.key || '');
    if (!KEY_RE.test(key) || RESERVED_KEYS[key]) {
      throw makeError('CONFIG', 'Invalid plugin key: ' + key);
    }
    var type = String(def.type || '');
    if (!VALID_TYPES[type]) {
      throw makeError('CONFIG', 'Unsupported plugin type: ' + type);
    }
    if (!def.name || !def.version || !def.minAppVersion) {
      throw makeError('CONFIG', 'Missing required fields: name, version, or minAppVersion');
    }

    var caps = deriveCapabilities(def);
    var mediaTypes = resolveRegisteredMediaTypes(def, type, caps);
    var normalizedFeeds = normalizeRegisteredFeeds(def.feeds);
    var explicitLayout = normalizeLayout(def.layout);
    var normalizedBrowseLayout = normalizeLayout(def.browseLayout);
    var pagination = normalizePagination(def.pagination);
    var detailLayout = normalizeDetailLayout(def.detailLayout);

    _registered = def;
    _pluginMeta = {
      apiVersion: apiVersion,
      key: key,
      name: String(def.name),
      version: String(def.version),
      minAppVersion: String(def.minAppVersion),
      maxAppVersion: def.maxAppVersion ? String(def.maxAppVersion) : null,
      type: type,
      mediaTypes: mediaTypes,
      category: String(def.category || 'other'),
      description: String(def.description || ''),
      language: String(def.language || 'multi'),
      color: String(def.color || '#2F585C'),
      homepage: String(def.homepage || ''),
      domains: Array.isArray(def.domains) ? def.domains.map(String) : [],
      network: def.network && typeof def.network === 'object' ? JSON.parse(JSON.stringify(def.network)) : { mode: 'native', vpnHint: false },
      imageHeaders: def.imageHeaders && typeof def.imageHeaders === 'object' ? JSON.parse(JSON.stringify(def.imageHeaders)) : {},
      imageDecrypt: def.imageDecrypt && typeof def.imageDecrypt === 'object' ? JSON.parse(JSON.stringify(def.imageDecrypt)) : null,
      media: def.media && typeof def.media === 'object' ? JSON.parse(JSON.stringify(def.media)) : null,
      account: def.account && typeof def.account === 'object' ? JSON.parse(JSON.stringify(def.account)) : null,
      settings: Array.isArray(def.settings) ? JSON.parse(JSON.stringify(def.settings)) : [],
      defaultFeed: String(def.defaultFeed || (normalizedFeeds[0] ? normalizedFeeds[0].key : '')),
      feeds: normalizedFeeds,
      searchHint: String(def.searchHint || ''),
      searchFilters: Array.isArray(def.searchFilters) ? JSON.parse(JSON.stringify(def.searchFilters)) : [],
      layout: explicitLayout,
      pagination: pagination,
      detailLayout: detailLayout,
      browseLayout: normalizedBrowseLayout || (type === 'novel' ? 'list' : 'grid'),
      linkPatterns: Array.isArray(def.linkPatterns) ? def.linkPatterns.map(String) : [],
      idPattern: String(def.idPattern || ''),
      capabilities: caps
    };
    return _pluginMeta;
  };

  var _inspectManifestFn = function () {
    if (!_pluginMeta) {
      throw makeError('CONFIG', 'Plugin did not call Jmlis.register()');
    }
    return JSON.stringify(_pluginMeta);
  };
  try {
    Object.defineProperty(Jmlis, '__inspectManifest', {
      value: _inspectManifestFn,
      writable: false,
      configurable: false,
      enumerable: false
    });
  } catch (_) {
    Jmlis.__inspectManifest = _inspectManifestFn;
  }

  function createHttpClient(invocationId) {
    function send(method, url, opts) {
      var o = opts && typeof opts === 'object' ? opts : {};
      var targetUrl = String(url || '');
      if (o.params && typeof o.params === 'object') {
        var qs = Jmlis.url.buildQuery(o.params);
        if (qs) {
          targetUrl += (targetUrl.indexOf('?') >= 0 ? '&' : '?') + qs;
        }
      }
      var reqPayload = {
        invocationId: invocationId,
        method: method,
        url: targetUrl,
        headers: o.headers || {},
        body: o.body !== undefined ? o.body : null,
        timeout: Number(o.timeout) || 15000,
        followRedirects: o.followRedirects !== false
      };
      if (o.retries !== undefined && Number.isFinite(Number(o.retries))) {
        reqPayload.retries = Number(o.retries);
      }
      return Promise.resolve(Jmlis.__native.request(reqPayload));
    }

    function ensureOk(res) {
      if (!res || typeof res.status !== 'number') {
        throw makeError('NETWORK', 'Empty HTTP response');
      }
      if (res.status === 404) throw makeError('NOT_FOUND', 'HTTP 404', { statusCode: 404 });
      if (res.status < 200 || res.status >= 300) {
        throw makeError('HTTP', 'HTTP ' + res.status, { statusCode: res.status });
      }
      return res;
    }

    return {
      get: function (url, opts) { return send('GET', url, opts); },
      post: function (url, opts) { return send('POST', url, opts); },
      put: function (url, opts) { return send('PUT', url, opts); },
      patch: function (url, opts) { return send('PATCH', url, opts); },
      delete: function (url, opts) { return send('DELETE', url, opts); },
      del: function (url, opts) { return send('DELETE', url, opts); },
      head: function (url, opts) { return send('HEAD', url, opts); },
      text: function (url, opts) {
        return send('GET', url, opts).then(ensureOk).then(function (res) { return String(res.body || ''); });
      },
      json: function (url, opts) {
        return send('GET', url, opts).then(ensureOk).then(function (res) {
          try { return JSON.parse(String(res.body || '')); }
          catch (_) { throw makeError('PARSE', 'Invalid JSON response'); }
        });
      },
      ensureOk: ensureOk
    };
  }

  function createInvocationProxy(def, invocationId, settingsSnapshot) {
    var bound = {
      invocationId: invocationId,
      http: createHttpClient(invocationId),
      settings: settingsSnapshot && typeof settingsSnapshot === 'object' ? settingsSnapshot : {},
      store: {
        get: function (k) { return Jmlis.__native.store('get', { key: String(k) }); },
        set: function (k, v) { return Jmlis.__native.store('set', { key: String(k), value: v }); },
        remove: function (k) { return Jmlis.__native.store('remove', { key: String(k) }); },
        flush: function () { return Jmlis.__native.store('flush', {}); }
      },
      cookies: {
        get: function (url) { return Jmlis.__native.cookies('get', { url: String(url || '') }); },
        set: function (url, cookie) { return Jmlis.__native.cookies('set', { url: String(url || ''), cookie: String(cookie || '') }); },
        remove: function (url, name) { return Jmlis.__native.cookies('remove', { url: String(url || ''), name: String(name || '') }); },
        clear: function () { return Jmlis.__native.cookies('clear', {}); }
      },
      log: function (level, payload) {
        if (Jmlis.__native && typeof Jmlis.__native.log === 'function') {
          Jmlis.__native.log(String(level || 'info'), payload);
        }
      }
    };

    return new Proxy(def, {
      get: function (target, prop, receiver) {
        if (Object.prototype.hasOwnProperty.call(bound, prop)) {
          return bound[prop];
        }
        return Reflect.get(target, prop, receiver);
      },
      set: function (target, prop, value) {
        if (Object.prototype.hasOwnProperty.call(bound, prop)) {
          bound[prop] = value;
          return true;
        }
        target[prop] = value;
        return true;
      }
    });
  }

  var _invokeFn = function (invocationId, method, argsJson, settingsJson) {
    return Promise.resolve().then(function () {
      if (!_registered) {
        throw makeError('CONFIG', 'Plugin not registered');
      }
      var fn = _registered[method];
      if (typeof fn !== 'function') {
        throw makeError('UNSUPPORTED', 'Plugin does not implement method: ' + method);
      }
      var args = typeof argsJson === 'string' ? JSON.parse(argsJson) : (Array.isArray(argsJson) ? argsJson : []);
      var settings = typeof settingsJson === 'string' ? JSON.parse(settingsJson) : (settingsJson || {});
      var proxy = createInvocationProxy(_registered, String(invocationId || ''), settings);
      return fn.apply(proxy, args);
    }).then(
      function (data) {
        return JSON.stringify({ ok: true, data: data === undefined ? null : data });
      },
      function (err) {
        return JSON.stringify({ ok: false, error: normalizeError(err) });
      }
    );
  };
  try {
    Object.defineProperty(Jmlis, '__invoke', {
      value: _invokeFn,
      writable: false,
      configurable: false,
      enumerable: false
    });
  } catch (_) {
    Jmlis.__invoke = _invokeFn;
  }

  root.Jmlis = Jmlis;
})(typeof globalThis !== 'undefined' ? globalThis : this);
