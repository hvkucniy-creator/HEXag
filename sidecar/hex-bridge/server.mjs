/**
 * Local loopback bridge between HEXag (Hex fork) and Google Antigravity.
 *
 * Runs as an official Antigravity sidecar (~/.gemini/config/sidecars/hex-bridge).
 * Antigravity injects ANTIGRAVITY_LS_ADDRESS, ANTIGRAVITY_CSRF_TOKEN,
 * ANTIGRAVITY_AGENTAPI_EXE, and optionally ANTIGRAVITY_PROJECT_ID.
 *
 * Exposes a localhost-only Bearer-authenticated HTTP API and writes its
 * discovery file to ~/.local/state/antigravity-hex/service.json (or
 * $XDG_STATE_HOME/antigravity-hex/service.json).
 */

import { execFile } from 'node:child_process';
import { randomBytes, timingSafeEqual } from 'node:crypto';
import {
  existsSync,
  mkdirSync,
  readFileSync,
  renameSync,
  unlinkSync,
  writeFileSync,
} from 'node:fs';
import { createServer } from 'node:http';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { promisify } from 'node:util';

const execFileAsync = promisify(execFile);

const VERSION = '1.0.0';
const BIND_HOST = '127.0.0.1';
const MAX_BODY_BYTES = 2 * 1024 * 1024;
const MAX_CLI_PROMPT_CHARS = 28_000;
const CONVERSATION_ID_RE = /^[a-zA-Z0-9_-]{8,128}$/;

const lsAddress = (process.env.ANTIGRAVITY_LS_ADDRESS || '').trim();
const csrfToken = (process.env.ANTIGRAVITY_CSRF_TOKEN || '').trim();
const agentApiExe = (process.env.ANTIGRAVITY_AGENTAPI_EXE || '').trim();
const defaultProjectId = (process.env.ANTIGRAVITY_PROJECT_ID || '').trim();

if (!lsAddress || !csrfToken) {
  console.error(
    '[hex-bridge] Missing ANTIGRAVITY_LS_ADDRESS or ANTIGRAVITY_CSRF_TOKEN. ' +
      'This script must run as an Antigravity sidecar.',
  );
  process.exit(1);
}

const token = randomBytes(32).toString('hex');
const tokenBuf = Buffer.from(token, 'utf8');

function resolveStateDir() {
  if (process.env.HEX_ANTIGRAVITY_STATE_DIR) {
    return process.env.HEX_ANTIGRAVITY_STATE_DIR;
  }
  const xdg = (process.env.XDG_STATE_HOME || '').trim();
  const base = xdg || join(homedir(), '.local', 'state');
  return join(base, 'antigravity-hex');
}

const stateDir = resolveStateDir();
const serviceFile = join(stateDir, 'service.json');

function writeRegistration(port) {
  mkdirSync(stateDir, { recursive: true });
  const payload = JSON.stringify(
    {
      url: `http://${BIND_HOST}:${port}`,
      pid: process.pid,
      token,
      version: VERSION,
      provider: 'antigravity',
    },
    null,
    2,
  );
  const tmpFile = join(stateDir, `service.json.tmp.${process.pid}`);
  writeFileSync(tmpFile, payload, { encoding: 'utf8', mode: 0o600 });
  renameSync(tmpFile, serviceFile);
}

function removeRegistration() {
  try {
    if (!existsSync(serviceFile)) return;
    const raw = JSON.parse(readFileSync(serviceFile, 'utf8'));
    if (raw && raw.pid === process.pid) {
      unlinkSync(serviceFile);
    }
  } catch {
    // Ignore cleanup errors during shutdown.
  }
}

function isAuthorized(req) {
  const header = req.headers.authorization;
  if (!header || !header.startsWith('Bearer ')) return false;
  const candidate = Buffer.from(header.slice(7).trim(), 'utf8');
  if (candidate.length !== tokenBuf.length) return false;
  return timingSafeEqual(candidate, tokenBuf);
}

async function callConversationService(method, body) {
  const url = `http://${lsAddress}/product.v1.ConversationService/${method}`;
  const res = await fetch(url, {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      'Connect-Protocol-Version': '1',
      'x-antigravity-csrf-token': csrfToken,
    },
    body: JSON.stringify(body),
    signal: AbortSignal.timeout(10_000),
  });
  const text = await res.text();
  let json = null;
  try {
    json = text ? JSON.parse(text) : {};
  } catch {
    // Leave json null for error formatting below.
  }
  if (!res.ok) {
    const err = new Error(
      `ConversationService/${method} failed (${res.status}): ${json?.message || text || res.statusText}`,
    );
    err.status = res.status;
    throw err;
  }
  return json ?? {};
}

function cleanLabel(conv) {
  const title = (conv?.annotations?.title || '').trim();
  if (title) return title;
  const summary = (conv?.state?.summary || '').trim();
  if (summary) {
    const firstLine = summary.split(/\r?\n/)[0].trim();
    if (firstLine.length > 80) {
      return `${firstLine.slice(0, 79).trimEnd()}…`;
    }
    if (firstLine) return firstLine;
  }
  return 'Untitled Antigravity chat';
}

function mapConversation(conv) {
  const updateTime = conv?.state?.updateTime || conv?.metadata?.createTime || '';
  const parsedMs = updateTime ? Date.parse(updateTime) : NaN;
  return {
    id: String(conv?.id || ''),
    title: cleanLabel(conv),
    summary: String(conv?.state?.summary || ''),
    runState: String(conv?.state?.runState || 'RUN_STATE_IDLE'),
    projectId: String(conv?.metadata?.projectId || ''),
    updateTime,
    updatedMs: Number.isFinite(parsedMs) ? parsedMs : 0,
    pinned: Boolean(conv?.annotations?.pinned),
    starred: Boolean(conv?.annotations?.starred),
    archived: Boolean(conv?.annotations?.archived),
  };
}

async function listConversations({ pageSize = 50, includeArchived = false } = {}) {
  const clamped = Math.max(1, Math.min(100, Number(pageSize) || 50));
  const data = await callConversationService('ListConversations', {
    pageSize: clamped,
    includeArchived: Boolean(includeArchived),
  });
  const list = Array.isArray(data.conversations) ? data.conversations : [];
  return list.map(mapConversation).filter((c) => c.id);
}

async function sendMessageAsUser(conversationId, text, { model } = {}) {
  if (!CONVERSATION_ID_RE.test(conversationId)) {
    const err = new Error('Invalid Antigravity conversation ID');
    err.status = 400;
    throw err;
  }
  let prompt = String(text || '').trim();
  if (!prompt) {
    const err = new Error('Prompt text cannot be empty');
    err.status = 400;
    throw err;
  }
  if (prompt.length > MAX_CLI_PROMPT_CHARS) {
    prompt =
      prompt.slice(0, MAX_CLI_PROMPT_CHARS - 120) +
      '\n\n[Truncated to fit CLI limit; read full summary.md in the capture folder above.]';
  }

  const exe = agentApiExe || 'agentapi';
  const args = [];
  if (agentApiExe) args.push('agentapi');
  args.push('send-message', '--as-user');
  if (model && /^[a-zA-Z0-9._-]{1,64}$/.test(model)) {
    args.push(`--model=${model}`);
  }
  args.push('--', conversationId, prompt);

  const { stdout } = await execFileAsync(exe, args, {
    encoding: 'utf8',
    timeout: 30_000,
    maxBuffer: 2 * 1024 * 1024,
    windowsHide: true,
  });
  return {
    ok: true,
    conversationId,
    raw: stdout.trim(),
  };
}

async function createConversation(text, { title, model, projectId } = {}) {
  const prompt = String(text || '').trim();
  if (!prompt) {
    const err = new Error('Prompt text cannot be empty');
    err.status = 400;
    throw err;
  }
  const body = {
    prompt: [{ text: prompt }],
  };
  const resolvedProject = (projectId || defaultProjectId || '').trim();
  if (resolvedProject) body.projectId = resolvedProject;
  if (title && String(title).trim()) body.title = String(title).trim().slice(0, 120);
  if (model && /^[a-zA-Z0-9._-]{1,64}$/.test(model)) body.model = model;

  const data = await callConversationService('CreateConversation', body);
  const conv = data.conversation ? mapConversation(data.conversation) : null;
  return {
    ok: true,
    conversationId: conv?.id || '',
    conversation: conv,
  };
}

function readJsonBody(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let total = 0;
    req.on('data', (chunk) => {
      total += chunk.length;
      if (total > MAX_BODY_BYTES) {
        const err = new Error('Request body too large');
        err.status = 413;
        reject(err);
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', () => {
      const raw = Buffer.concat(chunks).toString('utf8').trim();
      if (!raw) {
        resolve({});
        return;
      }
      try {
        resolve(JSON.parse(raw));
      } catch {
        const err = new Error('Invalid JSON body');
        err.status = 400;
        reject(err);
      }
    });
    req.on('error', reject);
  });
}

function sendJson(res, status, data) {
  const body = JSON.stringify(data);
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': Buffer.byteLength(body),
  });
  res.end(body);
}

const server = createServer(async (req, res) => {
  try {
    if (!isAuthorized(req)) {
      sendJson(res, 401, { error: 'Unauthorized' });
      return;
    }

    const url = new URL(req.url || '/', `http://${BIND_HOST}`);
    const pathname = url.pathname;
    const method = (req.method || 'GET').toUpperCase();

    if (method === 'GET' && pathname === '/api/info') {
      sendJson(res, 200, {
        pid: process.pid,
        version: VERSION,
        provider: 'antigravity',
      });
      return;
    }

    if (method === 'GET' && pathname === '/api/conversations') {
      const limit = url.searchParams.get('limit') || '50';
      const includeArchived = url.searchParams.get('includeArchived') === 'true';
      const conversations = await listConversations({
        pageSize: Number(limit),
        includeArchived,
      });
      sendJson(res, 200, { conversations });
      return;
    }

    if (method === 'GET' && pathname === '/api/conversations/active') {
      const conversations = await listConversations({ pageSize: 50 });
      const active = {};
      for (const conv of conversations) {
        if (conv.runState === 'RUN_STATE_RUNNING') {
          active[conv.id] = true;
        }
      }
      sendJson(res, 200, { active });
      return;
    }

    if (method === 'POST' && pathname === '/api/conversations') {
      const body = await readJsonBody(req);
      const result = await createConversation(body.text, {
        title: body.title,
        model: body.model,
        projectId: body.projectId,
      });
      sendJson(res, 200, result);
      return;
    }

    const promptMatch = pathname.match(/^\/api\/conversations\/([^/]+)\/prompt$/);
    if (method === 'POST' && promptMatch) {
      const id = decodeURIComponent(promptMatch[1]);
      const body = await readJsonBody(req);
      const result = await sendMessageAsUser(id, body.text, {
        model: body.model,
      });
      sendJson(res, 200, result);
      return;
    }

    const getMatch = pathname.match(/^\/api\/conversations\/([^/]+)$/);
    if (method === 'GET' && getMatch) {
      const id = decodeURIComponent(getMatch[1]);
      if (!CONVERSATION_ID_RE.test(id)) {
        sendJson(res, 400, { error: 'Invalid Antigravity conversation ID' });
        return;
      }
      const data = await callConversationService('GetConversation', {
        conversationId: id,
      });
      sendJson(res, 200, mapConversation(data));
      return;
    }

    sendJson(res, 404, { error: 'Not found' });
  } catch (err) {
    const status = Number.isInteger(err?.status) ? err.status : 500;
    console.error('[hex-bridge] request error:', err?.message || err);
    sendJson(res, status, { error: err?.message || 'Internal error' });
  }
});

server.listen(0, BIND_HOST, () => {
  const addr = server.address();
  const port = typeof addr === 'object' && addr ? addr.port : 0;
  writeRegistration(port);
  console.log(`[hex-bridge] listening on http://${BIND_HOST}:${port} (pid=${process.pid})`);
});

for (const signal of ['SIGINT', 'SIGTERM']) {
  process.on(signal, () => {
    removeRegistration();
    server.close(() => process.exit(0));
    setTimeout(() => process.exit(0), 500).unref();
  });
}

process.on('exit', () => {
  removeRegistration();
});
