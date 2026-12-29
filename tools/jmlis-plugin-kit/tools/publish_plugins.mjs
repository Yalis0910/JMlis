#!/usr/bin/env node
import fs from 'node:fs';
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
const dryRun = process.argv.includes('--dry-run');

const KEY_RE = /^[a-z0-9][a-z0-9_-]{1,31}$/;
const SEMVER_RE = /^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$/;
const CONCRETE_TYPES = new Set(['comic', 'novel', 'video']);
const VALID_TYPES = new Set(['comic', 'novel', 'video', 'mixed']);
const RESERVED_KEYS = new Set([
  'jm', 'local', 'system', 'builtin', 'default',
  'con', 'prn', 'aux', 'nul',
  'com1', 'com2', 'com3', 'com4', 'com5', 'com6', 'com7', 'com8', 'com9',
  'lpt1', 'lpt2', 'lpt3', 'lpt4', 'lpt5', 'lpt6', 'lpt7', 'lpt8', 'lpt9',
]);
const SECRET_PATTERN = /(?:cf_clearance|ipb_pass_hash|bearer\s+[A-Za-z0-9._-]{20,}|ghp_[A-Za-z0-9]{20,})/i;

function isPrivateOrBadDomain(domain) {
  const d = String(domain || '').trim().toLowerCase();
  if (!d || !d.includes('.') || d.includes('/') || d.includes(':') || d.includes(' ')) return true;
  if (d === 'localhost' || d.endsWith('.localhost') || d.endsWith('.local') || d.endsWith('.internal')) return true;
  if (/^\d{1,3}(?:\.\d{1,3}){3}$/.test(d)) return true;
  return false;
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

  const entries = [];
  const errors = [];

  for (const dirName of dirs) {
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

    if (manifest.apiVersion !== 1) errors.push(`[${dirName}] apiVersion must be 1`);
    if (!KEY_RE.test(manifest.key) || RESERVED_KEYS.has(manifest.key)) {
      errors.push(`[${dirName}] invalid plugin key "${manifest.key}"`);
    }
    if (manifest.key !== dirName) {
      errors.push(`[${dirName}] key "${manifest.key}" must match directory name "${dirName}"`);
    }
    if (!SEMVER_RE.test(manifest.version)) errors.push(`[${dirName}] invalid semver version "${manifest.version}"`);
    if (!SEMVER_RE.test(manifest.minAppVersion)) errors.push(`[${dirName}] invalid minAppVersion "${manifest.minAppVersion}"`);
    if (manifest.maxAppVersion && !SEMVER_RE.test(manifest.maxAppVersion)) {
      errors.push(`[${dirName}] invalid maxAppVersion "${manifest.maxAppVersion}"`);
    }
    if (!VALID_TYPES.has(manifest.type)) {
      errors.push(`[${dirName}] invalid type "${manifest.type}"`);
    } else if (manifest.type === 'mixed') {
      if (!Array.isArray(manifest.mediaTypes) || manifest.mediaTypes.length === 0) {
        errors.push(`[${dirName}] mixed plugin must declare non-empty mediaTypes`);
      } else {
        for (const mt of manifest.mediaTypes) {
          if (!CONCRETE_TYPES.has(mt)) {
            errors.push(`[${dirName}] invalid mediaType "${mt}" in mediaTypes`);
          } else if (!hasCapabilityForMediaType(mt, manifest.capabilities)) {
            errors.push(`[${dirName}] mixed plugin declares "${mt}" without required capability`);
          }
        }
      }
    }
    if (!Array.isArray(manifest.domains) || manifest.domains.length === 0) {
      errors.push(`[${dirName}] must declare at least one public domain`);
    } else {
      for (const dom of manifest.domains) {
        if (isPrivateOrBadDomain(dom)) {
          errors.push(`[${dirName}] invalid/private domain "${dom}"`);
        }
      }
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

  if (errors.length > 0) {
    console.error('Plugin validation FAILED:');
    for (const err of errors) console.error('  - ' + err);
    process.exit(1);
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
