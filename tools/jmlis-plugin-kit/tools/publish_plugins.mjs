#!/usr/bin/env node
/**
 * JMlis Plugin Kit Validator & Index Publisher (apiVersion: 1)
 *
 * Flags:
 *   --dry-run          Validate without writing index.json
 *   --strict           Promote contract lint warnings to hard errors
 *   --plugin <key>     Validate a single plugin key (with --dry-run)
 */
import fs from 'node:fs';
import net from 'node:net';
import path from 'node:path';
import crypto from 'node:crypto';
import vm from 'node:vm';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const kitRoot = path.resolve(__dirname, '..');
const pluginsDir = path.join(kitRoot, 'plugins');
const runtimePath = path.join(__dirname, 'jmlis_runtime.js');
const appRuntimePath = path.resolve(kitRoot, '..', '..', 'mobile', 'assets', 'plugins', 'jmlis_runtime.js');
const indexPath = path.join(kitRoot, 'index.json');

const argv = process.argv.slice(2);
const dryRun = argv.includes('--dry-run');
const strictMode = argv.includes('--strict');

let pluginFilter = null;
for (let i = 0; i < argv.length; i++) {
  if (argv[i] === '--plugin' && argv[i + 1]) {
    pluginFilter = argv[i + 1].trim();
    i++;
  } else if (argv[i].startsWith('--plugin=')) {
    pluginFilter = argv[i].slice('--plugin='.length).trim();
  }
}

const KEY_RE = /^[a-z0-9][a-z0-9_-]{1,31}$/;
const SEMVER_RE = /^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$/;
const CONCRETE_TYPES = new Set(['comic', 'novel', 'video']);
const VALID_TYPES = new Set(['comic', 'novel', 'video', 'mixed']);
const VALID_CATEGORIES = new Set([
  'doujin', 'gallery', 'illustration', 'novel', 'anime', 'jav', 'adult',
  'shortvideo', 'aiDrama', 'recording', 'live', 'asmr', 'feed', 'other',
]);
const VALID_NETWORK_MODES = new Set(['native', 'auto', 'browser']);
const VALID_SETTING_TYPES = new Set(['select', 'switch', 'text']);
const RESERVED_KEYS = new Set([
  'jm', 'local', 'system', 'builtin', 'default',
  'con', 'prn', 'aux', 'nul',
  'com1', 'com2', 'com3', 'com4', 'com5', 'com6', 'com7', 'com8', 'com9',
  'lpt1', 'lpt2', 'lpt3', 'lpt4', 'lpt5', 'lpt6', 'lpt7', 'lpt8', 'lpt9',
]);
const SECRET_PATTERN = /(?:cf_clearance|ipb_pass_hash|bearer\s+[A-Za-z0-9._-]{20,}|ghp_[A-Za-z0-9]{20,})/i;
const BASE64_RE = /^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/;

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

function isPrivateOrBadDomain(domain) {
  const d = String(domain || '').trim().toLowerCase();
  if (!d || !d.includes('.') || d.includes('/') || d.includes(':') || d.includes(' ')) return true;
  if (
    d === 'localhost' ||
    d.endsWith('.localhost') ||
    d.endsWith('.local') ||
    d.endsWith('.internal') ||
    d.endsWith('.home.arpa')
  ) {
    return true;
  }
  if (net.isIP(d) !== 0) return true;
  if (/^\d{1,3}(?:\.\d{1,3}){3}$/.test(d)) return true;
  return false;
}

function validatePublicHttpsDomainUrl(rawUrl, domains, fieldLabel) {
  let u;
  try {
    u = new URL(String(rawUrl || '').trim());
  } catch {
    return `${fieldLabel} is not a valid URL: "${rawUrl}"`;
  }
  if (u.protocol !== 'https:') return `${fieldLabel} must use https://: "${rawUrl}"`;
  if (u.username || u.password) return `${fieldLabel} must not contain credentials: "${rawUrl}"`;
  if (u.port && u.port !== '443') return `${fieldLabel} must use standard port 443: "${rawUrl}"`;
  if (isPrivateOrBadDomain(u.hostname)) return `${fieldLabel} uses invalid/private host: "${u.hostname}"`;
  if (Array.isArray(domains) && domains.length > 0 && !matchesDomain(u.hostname, domains)) {
    return `${fieldLabel} host "${u.hostname}" is not covered by domains [${domains.join(', ')}]`;
  }
  return null;
}

function decodeStrictBase64(raw) {
  const s = String(raw || '').trim().replace(/\s+/g, '');
  if (!s || !BASE64_RE.test(s)) return null;
  try {
    return Buffer.from(s, 'base64');
  } catch {
    return null;
  }
}

function sha256Hex(content) {
  return crypto.createHash('sha256').update(content, 'utf8').digest('hex').toLowerCase();
}

function probePlugin(runtimeCode, scriptCode, fileLabel) {
  const sandbox = {
    console: { log() {}, warn() {}, error() {} },
    Jmlis: {
      __native: {
        request() { throw new Error('Network blocked during manifest probe'); },
        html() { throw new Error('HTML blocked during manifest probe'); },
        crypto() { throw new Error('Crypto blocked during manifest probe'); },
        cookies() { throw new Error('Cookies blocked during manifest probe'); },
        store() { throw new Error('Store blocked during manifest probe'); },
        log() {},
      },
    },
  };
  sandbox.globalThis = sandbox;
  const ctx = vm.createContext(sandbox);
  vm.runInContext(runtimeCode, ctx, { filename: 'jmlis_runtime.js', timeout: 2000 });
  vm.runInContext(scriptCode, ctx, { filename: fileLabel, timeout: 2000 });
  const raw = vm.runInContext('Jmlis.__inspectManifest()', ctx, { filename: 'inspect.js', timeout: 1000 });
  return JSON.parse(raw);
}

function hasCapabilityForMediaType(mediaType, caps) {
  const c = caps || {};
  if (mediaType === 'comic') return Boolean(c.chapter);
  if (mediaType === 'novel') return Boolean(c.textChapter);
  if (mediaType === 'video') return Boolean(c.videos || c.webVideo);
  return false;
}

function validateManifest(manifest, label, expectedKey, errors, warnings) {
  if (manifest.apiVersion !== 1) errors.push(`[${label}] apiVersion must be 1`);
  if (!KEY_RE.test(manifest.key) || RESERVED_KEYS.has(manifest.key)) {
    errors.push(`[${label}] invalid plugin key "${manifest.key}"`);
  }
  if (expectedKey && manifest.key !== expectedKey) {
    errors.push(`[${label}] key "${manifest.key}" must match directory name "${expectedKey}"`);
  }
  if (!SEMVER_RE.test(manifest.version)) errors.push(`[${label}] invalid semver version "${manifest.version}"`);
  if (!SEMVER_RE.test(manifest.minAppVersion)) errors.push(`[${label}] invalid minAppVersion "${manifest.minAppVersion}"`);
  if (manifest.maxAppVersion && !SEMVER_RE.test(manifest.maxAppVersion)) {
    errors.push(`[${label}] invalid maxAppVersion "${manifest.maxAppVersion}"`);
  }
  if (!VALID_TYPES.has(manifest.type)) {
    errors.push(`[${label}] invalid type "${manifest.type}"`);
  } else if (manifest.type === 'mixed') {
    if (!Array.isArray(manifest.mediaTypes) || manifest.mediaTypes.length === 0) {
      errors.push(`[${label}] mixed plugin must declare non-empty mediaTypes`);
    } else {
      for (const mt of manifest.mediaTypes) {
        if (!CONCRETE_TYPES.has(mt)) {
          errors.push(`[${label}] invalid mediaType "${mt}" in mediaTypes`);
        } else if (!hasCapabilityForMediaType(mt, manifest.capabilities)) {
          errors.push(`[${label}] mixed plugin declares "${mt}" without required capability`);
        }
      }
    }
  }
  if (!Array.isArray(manifest.domains) || manifest.domains.length === 0) {
    errors.push(`[${label}] must declare at least one public domain`);
  } else {
    for (const dom of manifest.domains) {
      if (isPrivateOrBadDomain(dom)) {
        errors.push(`[${label}] invalid/private domain "${dom}"`);
      }
    }
  }

  if (manifest.homepage) {
    const hpErr = validatePublicHttpsDomainUrl(manifest.homepage, manifest.domains, 'homepage');
    if (hpErr) errors.push(`[${label}] ${hpErr}`);
  }
  if (manifest.category && !VALID_CATEGORIES.has(manifest.category)) {
    errors.push(`[${label}] unrecognized category "${manifest.category}" (allowed: ${[...VALID_CATEGORIES].join(', ')})`);
  }
  if (manifest.network && manifest.network.mode !== undefined && manifest.network.mode !== null) {
    const nm = String(manifest.network.mode).trim().toLowerCase();
    if (!VALID_NETWORK_MODES.has(nm)) {
      errors.push(`[${label}] invalid network.mode "${manifest.network.mode}" (allowed: native, auto, browser)`);
    }
  }
  if (manifest.account) {
    const accType = String(manifest.account.type || '').trim().toLowerCase();
    if (accType !== 'cookies' && accType !== 'password') {
      errors.push(`[${label}] invalid account.type "${manifest.account.type}" (allowed: cookies, password)`);
    }
    if (manifest.account.loginUrl) {
      const loginErr = validatePublicHttpsDomainUrl(manifest.account.loginUrl, manifest.domains, 'account.loginUrl');
      if (loginErr) errors.push(`[${label}] ${loginErr}`);
    }
    if (Array.isArray(manifest.account.fields) && manifest.account.fields.some((f) => typeof f !== 'string')) {
      warnings.push(`[${label}] account.fields contains non-string elements (client UI always passes { username, password })`);
    }
  }
  if (manifest.imageDecrypt) {
    const dt = String(manifest.imageDecrypt.type || '').trim().toLowerCase();
    if (dt !== 'xor' && dt !== 'aes-cbc') {
      errors.push(`[${label}] invalid imageDecrypt.type "${manifest.imageDecrypt.type}" (allowed: xor, aes-cbc)`);
    } else {
      const keyBytes = decodeStrictBase64(manifest.imageDecrypt.keyBase64);
      if (!keyBytes || keyBytes.length === 0) {
        errors.push(`[${label}] imageDecrypt.keyBase64 must be valid non-empty Base64`);
      } else if (dt === 'aes-cbc') {
        if (![16, 24, 32].includes(keyBytes.length)) {
          errors.push(`[${label}] imageDecrypt.keyBase64 for aes-cbc must decode to 16/24/32 bytes (got ${keyBytes.length})`);
        }
        const ivBytes = decodeStrictBase64(manifest.imageDecrypt.ivBase64);
        if (!ivBytes || ivBytes.length !== 16) {
          errors.push(`[${label}] imageDecrypt.ivBase64 for aes-cbc must decode to 16 bytes`);
        }
      }
    }
  }
  if (Array.isArray(manifest.settings)) {
    for (let i = 0; i < manifest.settings.length; i++) {
      const s = manifest.settings[i];
      if (!s || typeof s !== 'object') {
        errors.push(`[${label}] settings[${i}] must be an object`);
        continue;
      }
      if (!String(s.key || '').trim()) errors.push(`[${label}] settings[${i}].key is required`);
      if (!String(s.label || '').trim()) errors.push(`[${label}] settings[${i}].label is required`);
      if (!VALID_SETTING_TYPES.has(String(s.type || ''))) {
        errors.push(`[${label}] settings[${i}].type "${s.type}" must be select | switch | text`);
      }
    }
  }

  const checkFilterList = (list, scopeLabel) => {
    if (!Array.isArray(list)) return;
    for (const fl of list) {
      if (!fl || typeof fl !== 'object') continue;
      if (fl.type !== undefined && fl.type !== null && String(fl.type).trim() !== '' && String(fl.type).trim() !== 'select') {
        warnings.push(`[${label}] ${scopeLabel} "${fl.key}" uses unsupported type "${fl.type}" (client only renders discrete options)`);
      }
      const hasStaticOpts = (Array.isArray(fl.options) && fl.options.length > 0) || (Array.isArray(fl.values) && fl.values.length > 0);
      if (!fl.dynamic && !hasStaticOpts) {
        warnings.push(`[${label}] ${scopeLabel} "${fl.key}" has empty options and is not marked dynamic: true`);
      }
    }
  };
  checkFilterList(manifest.searchFilters, 'searchFilters');
  if (Array.isArray(manifest.feeds)) {
    for (const feed of manifest.feeds) {
      if (feed && typeof feed === 'object') {
        checkFilterList(feed.options, `feeds[${feed.key}].options`);
      }
    }
  }
}

function lintSourceCode(source, label, warnings) {
  if (/select(?:First)?\s*\(\s*['"][^'"]*script[^'"]*['"]\s*\)[\s\S]{0,200}\.(?:rawText|text)\s*\(/i.test(source)) {
    warnings.push(`[${label}] calls .text()/.rawText() on a <script> DOM node (jmlis_runtime.js always returns ""; regex raw HTML res.body instead)`);
  }
  if (/fallbackHosts\s*:\s*\{/.test(source)) {
    warnings.push(`[${label}] fallbackHosts appears to be an object literal (contract requires string[])`);
  }
  if (/(?<![.\w$])fetch\s*\(/.test(source)) {
    warnings.push(`[${label}] unqualified global fetch() detected (unavailable in QuickJS; use this.http.*)`);
  }
  const storeRe = /this\.store\.set\s*\(\s*(['"`])([^'"`]+)\1/g;
  let m;
  while ((m = storeRe.exec(source))) {
    const k = m[2];
    if (!k.startsWith('__auth_') && /(?:token|cookie|password|passwd|secret|session)/i.test(k)) {
      warnings.push(`[${label}] this.store.set("${k}", ...) stores auth-like data outside __auth_* encrypted storage`);
    }
  }
}

function main() {
  const runtimeCode = fs.readFileSync(runtimePath, 'utf8');
  if (fs.existsSync(appRuntimePath)) {
    const appRuntimeCode = fs.readFileSync(appRuntimePath, 'utf8');
    if (sha256Hex(runtimeCode) !== sha256Hex(appRuntimeCode)) {
      throw new Error('Runtime drift detected: tools/jmlis_runtime.js differs from mobile/assets/plugins/jmlis_runtime.js');
    }
  }

  const dirs = fs.readdirSync(pluginsDir, { withFileTypes: true })
    .filter((d) => d.isDirectory())
    .map((d) => d.name)
    .sort();

  if (pluginFilter && !dirs.includes(pluginFilter)) {
    console.error(`Plugin not found: ${pluginFilter}`);
    process.exit(1);
  }

  const entries = [];
  const errors = [];
  const warnings = [];

  for (const dirName of dirs) {
    if (pluginFilter && dirName !== pluginFilter) continue;
    const mainFile = path.join(pluginsDir, dirName, 'main.js');
    if (!fs.existsSync(mainFile)) {
      errors.push(`[${dirName}] missing main.js`);
      continue;
    }
    const rawSource = fs.readFileSync(mainFile, 'utf8');
    if (/\r\n/.test(rawSource)) {
      errors.push(`[${dirName}] main.js must use LF line endings (found CRLF)`);
      continue;
    }
    const source = rawSource;
    if (SECRET_PATTERN.test(source)) {
      errors.push(`[${dirName}] possible hardcoded credential/token detected`);
      continue;
    }
    let manifest;
    try {
      manifest = probePlugin(runtimeCode, source, `${dirName}/main.js`);
    } catch (err) {
      errors.push(`[${dirName}] probe failed: ${err.message}`);
      continue;
    }

    const pluginWarnings = [];
    validateManifest(manifest, dirName, dirName, errors, pluginWarnings);
    lintSourceCode(source, dirName, pluginWarnings);
    if (strictMode) {
      errors.push(...pluginWarnings);
    } else {
      warnings.push(...pluginWarnings);
    }

    entries.push({
      key: manifest.key,
      name: manifest.name,
      version: manifest.version,
      minAppVersion: manifest.minAppVersion,
      maxAppVersion: manifest.maxAppVersion || null,
      type: manifest.type,
      ...(manifest.type === 'mixed' ? { mediaTypes: manifest.mediaTypes } : {}),
      category: manifest.category || 'other',
      language: manifest.language || 'multi',
      description: manifest.description || '',
      file: `plugins/${dirName}/main.js`,
      sha256: sha256Hex(source),
      domains: manifest.domains,
      networkMode: (manifest.network && manifest.network.mode) || 'native',
      vpnHint: Boolean(manifest.network && manifest.network.vpnHint),
      accountType: (manifest.account && manifest.account.type) || null,
    });
  }

  if (warnings.length > 0) {
    console.warn(`Contract lint WARNINGS (${warnings.length}):`);
    for (const w of warnings) console.warn(`  ! ${w}`);
  }

  if (errors.length > 0) {
    console.error('Plugin validation FAILED:');
    for (const err of errors) console.error('  - ' + err);
    process.exit(1);
  }

  if (pluginFilter) {
    if (!dryRun) {
      console.error('Cannot combine --plugin with index write; pass --dry-run.');
      process.exit(1);
    }
    console.log(`DRY-RUN OK: validated plugin ${entries.map((e) => `${e.key}@${e.version}`).join(', ')}`);
    return;
  }

  const indexObj = {
    apiVersion: 1,
    repoId: 'jmlis-official-plugins',
    name: 'JMlis 扩展源仓库',
    description: 'JMlis 漫画、小说与视频扩展插件集合',
    homepage: 'https://github.com/owner/jmlis-plugins',
    updatedAt: new Date().toISOString(),
    plugins: entries,
  };

  if (dryRun) {
    console.log(`DRY-RUN OK: validated ${entries.length} plugin(s): ${entries.map((e) => `${e.key}@${e.version}`).join(', ')}`);
  } else {
    fs.writeFileSync(indexPath, JSON.stringify(indexObj, null, 2) + '\n', 'utf8');
    console.log(`Wrote ${indexPath} with ${entries.length} plugin(s).`);
  }
}

main();
