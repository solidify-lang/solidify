/* WebAssembly WAF loader: writes the request into WASM memory, reads the verdict. */
(() => {
'use strict';

const CATEGORIES = {
  1: 'SQLI', 2: 'XSS', 4: 'TRAVERSAL', 8: 'COMMAND_INJECTION', 16: 'SSRF',
  32: 'HEADER_INJECTION', 64: 'PROTO_POLLUTION', 128: 'XXE', 256: 'DESERIALIZATION',
  512: 'ENCODING_EVASION', 1024: 'SIZE',
};

const SLOTS = {
  method: { off: 1024, cap: 3072 },
  url: { off: 4096, cap: 16384 },
  headers: { off: 20480, cap: 16384 },
  body: { off: 36864, cap: 65536 },
};

async function loadWaf(bytes) {
  const { instance } = await WebAssembly.instantiate(bytes, {});
  const mem = instance.exports.memory;
  const checkFn = instance.exports.waf_check;
  if (!mem || !checkFn) throw new Error('waf.wasm is missing memory or waf_check export');
  const enc = new TextEncoder();

  function put(slot, text) {
    const data = enc.encode(text ?? '');
    const view = new Uint8Array(mem.buffer);
    view.set(data.subarray(0, SLOTS[slot].cap), SLOTS[slot].off);
    return data.length;
  }

  return {
    check(req) {
      const m = put('method', req.method || 'GET');
      const u = put('url', req.url || '/');
      const h = put('headers', req.headers || '');
      const b = put('body', req.body || '');
      const packed = checkFn(
        SLOTS.method.off, m,
        SLOTS.url.off, u,
        SLOTS.headers.off, h,
        SLOTS.body.off, b);
      const score = packed & 0xffff;
      const cats = packed >>> 16;
      const names = Object.keys(CATEGORIES)
        .map(Number)
        .filter((bit) => (cats & bit) !== 0)
        .map((bit) => CATEGORIES[bit]);
      return {
        score,
        categories: names,
        verdict: score >= 60 ? 'block' : score >= 30 ? 'flag' : 'allow',
      };
    },
  };
}

class RateLimiter {
  constructor({ ratePerSec = 20, burst = 40 } = {}) {
    this.rate = ratePerSec;
    this.burst = burst;
    this.buckets = new Map();
  }
  allow(key) {
    const now = Date.now();
    let b = this.buckets.get(key);
    if (!b) {
      b = { tokens: this.burst, last: now };
      this.buckets.set(key, b);
    }
    const elapsed = Math.max(0, now - b.last);
    b.tokens = Math.min(this.burst, b.tokens + (elapsed / 1000) * this.rate);
    b.last = now;
    if (b.tokens < 1) return false;
    b.tokens -= 1;
    return true;
  }
}

const api = { loadWaf, RateLimiter, CATEGORIES };
if (typeof module !== 'undefined' && module.exports) module.exports = api;
if (typeof window !== 'undefined') window.SolidifyWaf = api;
})();
