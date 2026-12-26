// Office-format conversion for the import: proprietary document formats become
// OpenDocument before they land in the drive; a conversion that fails is
// skipped and recorded, never silently stored under a wrong name.
const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawn } = require('node:child_process');

const ODT = { ext: 'odt', mime: 'application/vnd.oasis.opendocument.text' };
const ODS = { ext: 'ods', mime: 'application/vnd.oasis.opendocument.spreadsheet' };
const ODP = { ext: 'odp', mime: 'application/vnd.oasis.opendocument.presentation' };

const BY_EXTENSION = {
  doc: ODT,
  docx: ODT,
  dot: ODT,
  dotx: ODT,
  rtf: ODT,
  xls: ODS,
  xlsx: ODS,
  xlsm: ODS,
  xlt: ODS,
  xltx: ODS,
  ppt: ODP,
  pptx: ODP,
  pps: ODP,
  ppsx: ODP,
};

const BY_MIME = {
  'application/msword': ODT,
  'application/vnd.openxmlformats-officedocument.wordprocessingml.document': ODT,
  'application/rtf': ODT,
  'text/rtf': ODT,
  'application/vnd.ms-excel': ODS,
  'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet': ODS,
  'application/vnd.ms-powerpoint': ODP,
  'application/vnd.openxmlformats-officedocument.presentationml.presentation': ODP,
};

// The open formats the drive already holds a file in are left alone.
const OPEN_EXTENSIONS = new Set(['odt', 'ods', 'odp', 'pdf', 'txt', 'md', 'csv', 'json', 'png', 'jpg', 'jpeg', 'gif', 'webp', 'svg', 'mp4', 'zip', 'tar', 'gz']);

function extensionOf(filename) {
  const name = String(filename || '');
  const at = name.lastIndexOf('.');
  return at > 0 ? name.slice(at + 1).toLowerCase() : '';
}

function conversionFor(filename, mimeType = '') {
  const ext = extensionOf(filename);
  if (OPEN_EXTENSIONS.has(ext)) return null;
  return BY_EXTENSION[ext] || BY_MIME[String(mimeType || '').toLowerCase()] || null;
}

function targetName(filename, target) {
  const base = String(filename).replace(/\.[^.]+$/, '');
  return `${base}.${target.ext}`;
}

function runOnce(command, args, { spawnImpl = spawn, timeoutMs = 120000 } = {}) {
  return new Promise((resolve) => {
    let child;
    try {
      child = spawnImpl(command, args, { stdio: ['ignore', 'pipe', 'pipe'] });
    } catch (error) {
      resolve({ code: -1, stderr: String(error && error.message) });
      return;
    }
    let stderr = '';
    let settled = false;
    const done = (result) => {
      if (settled) return;
      settled = true;
      resolve(result);
    };
    const timer = setTimeout(() => {
      try {
        child.kill('SIGKILL');
      } catch {
        // Already gone.
      }
      done({ code: -1, stderr: 'conversion timed out' });
    }, timeoutMs);
    if (child.stderr && child.stderr.on) child.stderr.on('data', (chunk) => (stderr += chunk));
    child.on('error', (error) => {
      clearTimeout(timer);
      done({ code: -1, stderr: String(error && error.message) });
    });
    child.on('close', (code) => {
      clearTimeout(timer);
      done({ code: code === null ? -1 : code, stderr });
    });
  });
}

/**
 * Converts one office document to its OpenDocument target. Returns the bytes
 * and new name on success, the unchanged input when no conversion applies, and
 * `{ ok: false, error }` when LibreOffice could not convert it (the caller
 * skips the file and records it in the report).
 */
async function convertFile(bytes, filename, { mimeType = '', soffice = process.env.SOFFICE || 'soffice', spawnImpl = spawn, tmpdir = os.tmpdir(), maxBytes = 0 } = {}) {
  const target = conversionFor(filename, mimeType);
  if (!target) return { ok: true, converted: false, bytes, name: filename };
  const work = fs.mkdtempSync(path.join(tmpdir, 'talos-import-convert-'));
  try {
    const input = path.join(work, `input.${extensionOf(filename) || target.ext}`);
    const outdir = path.join(work, 'out');
    fs.mkdirSync(outdir);
    fs.writeFileSync(input, bytes);
    const result = await runOnce(
      soffice,
      ['--headless', '--norestore', '--convert-to', target.ext, '--outdir', outdir, input],
      { spawnImpl },
    );
    if (result.code !== 0) {
      return { ok: false, error: (result.stderr || 'conversion failed').trim().slice(0, 200) };
    }
    const produced = path.join(outdir, `input.${target.ext}`);
    if (!fs.existsSync(produced)) {
      return { ok: false, error: 'no converted output' };
    }
    // A converter can expand a document: cap the output before reading it.
    if (maxBytes > 0 && fs.statSync(produced).size > maxBytes) {
      return { ok: false, error: 'file too large' };
    }
    const converted = fs.readFileSync(produced);
    return { ok: true, converted: true, bytes: converted, name: targetName(filename, target), mimeType: target.mime };
  } catch (error) {
    return { ok: false, error: String((error && error.message) || error).slice(0, 200) };
  } finally {
    fs.rmSync(work, { recursive: true, force: true });
  }
}

// Runs the conversion through the sidecar that holds no Kubernetes
// credentials: the input is written to the shared scratch dir, the sidecar
// converts it there and returns the output path, and the worker reads it back
// under the same byte cap.
async function convertViaService(bytes, filename, {
  url,
  mimeType = '',
  maxBytes = 0,
  sharedDir = path.join(os.tmpdir(), 'import-convert'),
  fetchImpl = fetch,
} = {}) {
  if (!url) return { ok: false, error: 'the converter is not configured' };
  fs.mkdirSync(sharedDir, { recursive: true });
  const suffix = path.extname(String(filename || '')) || '';
  const input = path.join(
    sharedDir,
    `in-${process.pid}-${crypto.randomBytes(6).toString('hex')}${suffix}`,
  );
  fs.writeFileSync(input, bytes);
  const output = `${input}.out`;
  try {
    const answer = await fetchImpl(url, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ input, name: filename, mimeType, maxBytes }),
    });
    if (!answer.ok) return { ok: false, error: `converter answered ${answer.status}` };
    const result = await answer.json();
    if (!result || !result.ok) {
      return { ok: false, error: (result && result.error) || 'conversion failed' };
    }
    if (!result.converted) return { ok: true, converted: false, bytes, name: filename };
    if (String(result.output || '') !== output) {
      return { ok: false, error: 'converter returned an unexpected path' };
    }
    // A compromised converter could leave a symlink at the output path to make
    // the worker read another file: open it without following links and accept
    // only a regular file within the byte cap.
    let handle;
    try {
      const noFollow = fs.constants.O_NOFOLLOW || 0;
      handle = fs.openSync(output, fs.constants.O_RDONLY | noFollow);
      const stats = fs.fstatSync(handle);
      if (!stats.isFile()) return { ok: false, error: 'converted output is not a regular file' };
      if (maxBytes > 0 && stats.size > maxBytes) return { ok: false, error: 'file too large' };
      const converted = fs.readFileSync(handle);
      return {
        ok: true,
        converted: true,
        bytes: converted,
        name: result.name || filename,
        mimeType: result.mimeType || mimeType,
      };
    } catch {
      return { ok: false, error: 'no converted output' };
    } finally {
      if (handle !== undefined) {
        try {
          fs.closeSync(handle);
        } catch {
          // Already closed or never opened.
        }
      }
    }
  } catch (error) {
    return { ok: false, error: String((error && error.message) || error).slice(0, 200) };
  } finally {
    fs.rmSync(input, { force: true });
    fs.rmSync(output, { force: true });
  }
}

module.exports = {
  conversionFor,
  targetName,
  convertFile,
  convertViaService,
  extensionOf,
  ODT,
  ODS,
  ODP,
  OPEN_EXTENSIONS,
};
