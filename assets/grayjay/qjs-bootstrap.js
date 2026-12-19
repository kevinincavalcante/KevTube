// KevTube — QuickJS bootstrap for quickjs-kt on Android.
// Defines host globals + polyfills before evaluating host-bridge.js and YoutubeScript.js.
'use strict';

// ---------- console ----------
var console = {
  log: (...a) => __hostLog(a.map(String).join(' ')),
  warn: (...a) => __hostLog('[warn] ' + a.map(String).join(' ')),
  error: (...a) => __hostLog('[error] ' + a.map(String).join(' ')),
  debug: () => {}, info: () => {}, clear: () => {}, dir: () => {},
  trace: () => {}, table: () => {}, assert: () => {},
};
function log(...a) { console.log(...a); }
var IS_TESTING = false;
var window = globalThis;
var source = {};

// ---------- timers (backed by quickjs-kt asyncFunction __hostDelay) ----------
var __kevNextTimerId = 1;
var __kevTimers = new Set();
function setTimeout(fn, ms, ...args) {
  if (typeof fn !== 'function') return 0;
  const id = __kevNextTimerId++;
  __kevTimers.add(id);
  const delay = Math.max(0, Number(ms) || 0);
  __hostDelay(delay).then(() => {
    if (__kevTimers.has(id)) {
      __kevTimers.delete(id);
      fn.apply(globalThis, args);
    }
  });
  return id;
}
function clearTimeout(id) { __kevTimers.delete(id); }
function setInterval(fn, ms, ...args) {
  if (typeof fn !== 'function') return 0;
  const id = __kevNextTimerId++;
  __kevTimers.add(id);
  const delay = Math.max(10, Number(ms) || 10);
  function loop() {
    __hostDelay(delay).then(() => {
      if (!__kevTimers.has(id)) return;
      fn.apply(globalThis, args);
      if (__kevTimers.has(id)) loop();
    });
  }
  loop();
  return id;
}
function clearInterval(id) { __kevTimers.delete(id); }
var queueMicrotask = (fn) => Promise.resolve().then(fn);

// ---------- atob / btoa ----------
function atob(s) {
  const chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  let str = String(s).replace(/=+$/, '');
  let out = '';
  for (let bc = 0, bs, buffer, idx = 0; (buffer = str.charAt(idx++)); ) {
    if (~chars.indexOf(buffer)) {
      bs = bc % 4 ? bs * 64 + buffer : buffer;
      while (bc++ % 4) out += String.fromCharCode(255 & (bs >> ((-2 * bc) & 6)));
    }
  }
  return out;
}
function btoa(s) {
  let str;
  if (typeof s === 'string') {
    str = s;
  } else if (s && typeof s.length === 'number') {
    str = '';
    for (let k = 0; k < s.length; k++) str += String.fromCharCode(s[k] & 0xFF);
  } else {
    str = String(s);
  }
  const chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  let block, i = 0, out = '';
  for (; i < str.length; i += 3) {
    block = str.charCodeAt(i) << 16 | (str.charCodeAt(i + 1) || 0) << 8 | (str.charCodeAt(i + 2) || 0);
    for (let j = 0; j < 4; j++) {
      if (i * 8 + j * 6 > str.length * 8) out += '=';
      else out += chars.charAt(block >> 6 * (3 - j) & 0x3F);
    }
  }
  return out;
}

// ---------- TextEncoder / TextDecoder (as global properties to avoid lexical collision) ----------
function __KevTextEncode(str) {
  const bytes = [];
  for (let i = 0; i < str.length; i++) {
    let cp = str.codePointAt(i);
    if (cp > 0xFFFF) i++;
    if (cp < 0x80) bytes.push(cp);
    else if (cp < 0x800) bytes.push(0xC0 | cp >> 6, 0x80 | cp & 0x3F);
    else if (cp < 0x10000) bytes.push(0xE0 | cp >> 12, 0x80 | cp >> 6 & 0x3F, 0x80 | cp & 0x3F);
    else bytes.push(0xF0 | cp >> 18, 0x80 | cp >> 12 & 0x3F, 0x80 | cp >> 6 & 0x3F, 0x80 | cp & 0x3F);
  }
  return new Uint8Array(bytes);
}
function __KevTextDecode(buf) {
  const bytes = new Uint8Array(buf.buffer || buf);
  let out = '';
  let i = 0;
  while (i < bytes.length) {
    const b = bytes[i];
    if (b < 0x80) { out += String.fromCharCode(b); i++; }
    else if (b < 0xE0) {
      out += String.fromCharCode((b & 0x1F) << 6 | bytes[i + 1] & 0x3F); i += 2;
    } else if (b < 0xF0) {
      out += String.fromCharCode((b & 0x0F) << 12 | (bytes[i + 1] & 0x3F) << 6 | (bytes[i + 2] & 0x3F)); i += 3;
    } else {
      const cp = (b & 0x07) << 18 | (bytes[i + 1] & 0x3F) << 12 | (bytes[i + 2] & 0x3F) << 6 | (bytes[i + 3] & 0x3F);
      out += String.fromCodePoint(cp); i += 4;
    }
  }
  return out;
}
globalThis.TextEncoder = function TextEncoder() {};
globalThis.TextEncoder.prototype.encode = __KevTextEncode;
globalThis.TextDecoder = function TextDecoder() {};
globalThis.TextDecoder.prototype.decode = __KevTextDecode;

function structuredClone(o) { return JSON.parse(JSON.stringify(o)); }

// ---------- URL & URLSearchParams ----------
class __URLSearchParams {
  constructor(init) {
    this._params = [];
    if (typeof init === 'string') {
      init.replace(/^\?/, '').split('&').forEach((kv) => {
        if (!kv) return;
        const [k, v = ''] = kv.split('=');
        this._params.push([decodeURIComponent(k), decodeURIComponent(v.replace(/\+/g, ' '))]);
      });
    }
  }
  get(k) { const hit = this._params.find((p) => p[0] === k); return hit ? hit[1] : null; }
  set(k, v) { const idx = this._params.findIndex((p) => p[0] === k); if (idx >= 0) this._params[idx][1] = String(v); else this._params.push([k, String(v)]); }
  delete(k) { this._params = this._params.filter((p) => p[0] !== k); }
  has(k) { return this._params.some((p) => p[0] === k); }
  toString() { return this._params.map((p) => encodeURIComponent(p[0]) + '=' + encodeURIComponent(p[1])).join('&'); }
}
class URL {
  constructor(url, base) {
    url = String(url);
    if (base !== undefined && !/^[a-z][a-z0-9+.-]*:/i.test(url)) {
      const b = base instanceof URL ? base : new URL(String(base));
      if (url.startsWith('//')) url = b.protocol + url;
      else if (url.startsWith('/')) url = (b.origin !== 'null' ? b.origin : b.protocol + '//') + url;
      else if (url.startsWith('?')) url = b.origin + b.pathname + url;
      else if (url.startsWith('#')) url = b.href.split('#')[0] + url;
      else url = b.href.replace(/[#?].*$/, '').replace(/\/[^/]*$/, '/') + url;
    }
    const authMatch = /^([a-z][a-z0-9+.-]*):\/\/([^/?#]*)([^?#]*)(\?[^#]*)?(#.*)?$/i.exec(url);
    if (authMatch) {
      this.protocol = authMatch[1].toLowerCase() + ':';
      this.host = authMatch[2];
      this.pathname = authMatch[3] || '/';
      this.origin = this.protocol + '//' + this.host;
      this.hostname = this.host.split(':')[0];
      this.port = this.host.includes(':') ? this.host.split(':')[1] : '';
      this.search = authMatch[4] || '';
      this.hash = authMatch[5] || '';
      this.searchParams = new __URLSearchParams(this.search);
      const q = this.searchParams.toString();
      this.href = this.origin + this.pathname + (q ? '?' + q : '') + this.hash;
    } else {
      const opaqueMatch = /^([a-z][a-z0-9+.-]*):([^?#]*)(\?[^#]*)?(#.*)?$/i.exec(url);
      if (!opaqueMatch) throw new TypeError('Invalid URL: ' + url);
      this.protocol = opaqueMatch[1].toLowerCase() + ':';
      this.host = '';
      this.hostname = '';
      this.port = '';
      this.origin = 'null';
      this.pathname = opaqueMatch[2] || '';
      this.search = opaqueMatch[3] || '';
      this.hash = opaqueMatch[4] || '';
      this.searchParams = new __URLSearchParams(this.search);
      this.href = this.protocol + this.pathname + this.search + this.hash;
    }
  }
  toString() { return this.href; }
}
var URLSearchParams = __URLSearchParams;

// ---------- http (sync, delegated to Kotlin OkHttp host) ----------
function __httpCall(ops) {
  return JSON.parse(__hostHttp(JSON.stringify(ops)));
}
var http = {
  GET: (url, headers, useAuth) => __httpCall([{ url, headers: headers || {}, useAuth: !!useAuth, method: 'GET' }])[0],
  POST: (url, body, headers, useAuth) => __httpCall([{ url, body, headers: headers || {}, useAuth: !!useAuth, method: 'POST' }])[0],
  HEAD: (url, headers, useAuth) => __httpCall([{ url, headers: headers || {}, useAuth: !!useAuth, method: 'HEAD' }])[0],
  request: (method, url, headers, useAuth) => __httpCall([{ url, headers: headers || {}, useAuth: !!useAuth, method }])[0],
  requestWithBody: (method, url, body, headers, useAuth) => __httpCall([{ url, body, headers: headers || {}, useAuth: !!useAuth, method }])[0],
  batch: () => {
    const ops = [];
    const builder = {
      DUMMY: () => { ops.push({ method: 'DUMMY' }); return builder; },
      GET: (url, headers, useAuth) => { ops.push({ url, headers: headers || {}, useAuth: !!useAuth, method: 'GET' }); return builder; },
      POST: (url, body, headers, useAuth) => { ops.push({ url, body, headers: headers || {}, useAuth: !!useAuth, method: 'POST' }); return builder; },
      HEAD: (url, headers, useAuth) => { ops.push({ url, headers: headers || {}, useAuth: !!useAuth, method: 'HEAD' }); return builder; },
      request: (method, url, headers, useAuth) => { ops.push({ url, headers: headers || {}, useAuth: !!useAuth, method }); return builder; },
      requestWithBody: (method, url, body, headers, useAuth) => { ops.push({ url, body, headers: headers || {}, useAuth: !!useAuth, method }); return builder; },
      clientGET: (client, url, headers, useAuth) => { ops.push({ clientId: client.clientId, url, headers: headers || {}, useAuth: !!(useAuth ?? client.useAuth), method: 'GET' }); return builder; },
      clientPOST: (client, url, body, headers, useAuth) => { ops.push({ clientId: client.clientId, url, body, headers: headers || {}, useAuth: !!(useAuth ?? client.useAuth), method: 'POST' }); return builder; },
      execute: () => __httpCall(ops),
    };
    return builder;
  },
  newClient: (useAuth) => ({
    clientId: 'qjs-client-' + Math.floor(Math.random() * 1e9),
    useAuth: !!useAuth,
    defaultHeaders: {},
    GET(url, headers) { return __httpCall([{ clientId: this.clientId, url, headers: { ...this.defaultHeaders, ...(headers || {}) }, useAuth: this.useAuth, method: 'GET' }])[0]; },
    POST(url, body, headers) { return __httpCall([{ clientId: this.clientId, url, body, headers: { ...this.defaultHeaders, ...(headers || {}) }, useAuth: this.useAuth, method: 'POST' }])[0]; },
    request(method, url, headers) { return __httpCall([{ clientId: this.clientId, url, headers: { ...this.defaultHeaders, ...(headers || {}) }, useAuth: this.useAuth, method }])[0]; },
    requestWithBody(method, url, body, headers) { return __httpCall([{ clientId: this.clientId, url, body, headers: { ...this.defaultHeaders, ...(headers || {}) }, useAuth: this.useAuth, method }])[0]; },
    setDefaultHeaders(h) { this.defaultHeaders = h || {}; return this; },
    setDoApplyCookies() { return this; },
    setDoUpdateCookies() { return this; },
    setDoAllowNewCookies() { return this; },
  }),
  renewAuth: () => __hostRenewAuth(),
};

// ---------- bridge ----------
var bridge = {
  buildPlatform: 'desktop',
  buildVersion: 999,
  buildSpecVersion: 2,
  isLoggedIn: () => __hostIsLoggedIn(),
  toast: (msg) => __hostLog('[toast] ' + msg),
  devSubmit: (title, body) => __hostLog('[devSubmit] ' + title),
  log: (...a) => __hostLog('[bridge] ' + a.join(' ')),
  renewAuth: () => __hostRenewAuth(),
  hasPackage: (name) => ['Http', 'DOMParser', 'Utilities'].includes(name),
  getHardwareCodecs: () => [],
  supportedFeatures: () => [],
  sleep: (ms) => __hostSleep(ms),
};

// ---------- crypto ----------
var crypto = {
  getRandomValues(arr) {
    if (!arr || typeof arr.length !== 'number') throw new TypeError('Expected TypedArray');
    const byteLen = arr.byteLength;
    const raw = JSON.parse(__hostRandomBytes(byteLen));
    const view = new Uint8Array(arr.buffer, arr.byteOffset, byteLen);
    for (let i = 0; i < byteLen; i++) view[i] = raw[i];
    return arr;
  },
  randomUUID() {
    const b = new Uint8Array(16);
    crypto.getRandomValues(b);
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    const hex = Array.from(b, (x) => x.toString(16).padStart(2, '0')).join('');
    return hex.slice(0, 8) + '-' + hex.slice(8, 12) + '-' + hex.slice(12, 16) + '-' + hex.slice(16, 20) + '-' + hex.slice(20);
  },
};

// ---------- domParser ----------
var domParser = {
  parseFromString(str) {
    if (typeof JSDOM === 'undefined') throw new Error('JSDOM not available');
    return new JSDOM(str).window.document;
  },
};

// ---------- utility (pure-JS MD5 + base64) ----------
function __kevMd5(str) {
  const bytes = __KevTextEncode(String(str));
  const len = bytes.length;
  const wordCount = (((len + 8) >>> 6) + 1) * 16;
  const words = new Uint32Array(wordCount);
  for (let i = 0; i < len; i++) words[i >>> 2] |= bytes[i] << ((i % 4) * 8);
  words[len >>> 2] |= 0x80 << ((len % 4) * 8);
  const bitLen = len * 8;
  words[wordCount - 2] = bitLen >>> 0;
  words[wordCount - 1] = Math.floor(bitLen / 0x100000000) >>> 0;

  const S = [
    7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
    5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
    4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
    6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
  ];
  const K = new Uint32Array(64);
  for (let i = 0; i < 64; i++) K[i] = Math.floor(Math.abs(Math.sin(i + 1)) * 0x100000000) >>> 0;

  let a0 = 0x67452301, b0 = 0xefcdab89, c0 = 0x98badcfe, d0 = 0x10325476;
  for (let offset = 0; offset < wordCount; offset += 16) {
    let A = a0, B = b0, C = c0, D = d0;
    for (let i = 0; i < 64; i++) {
      let F, g;
      if (i < 16) { F = (B & C) | ((~B) & D); g = i; }
      else if (i < 32) { F = (D & B) | ((~D) & C); g = (5 * i + 1) % 16; }
      else if (i < 48) { F = B ^ C ^ D; g = (3 * i + 5) % 16; }
      else { F = C ^ (B | (~D)); g = (7 * i) % 16; }
      const tmp = D;
      D = C;
      C = B;
      const sum = (A + F + K[i] + words[offset + g]) >>> 0;
      const rot = (sum << S[i]) | (sum >>> (32 - S[i]));
      B = (B + rot) >>> 0;
      A = tmp;
    }
    a0 = (a0 + A) >>> 0;
    b0 = (b0 + B) >>> 0;
    c0 = (c0 + C) >>> 0;
    d0 = (d0 + D) >>> 0;
  }
  const out = [a0, b0, c0, d0];
  let hex = '';
  for (let i = 0; i < 4; i++) {
    const w = out[i];
    for (let j = 0; j < 4; j++) hex += ((w >>> (j * 8)) & 0xff).toString(16).padStart(2, '0');
  }
  return hex;
}
var utility = { md5String: __kevMd5, toBase64: btoa };
