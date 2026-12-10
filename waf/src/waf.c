/* WAF inspection core. Freestanding C, compiled to WebAssembly. */
#include <stddef.h>
#include <stdint.h>

void *memcpy(void *dst, const void *src, size_t n) {
    unsigned char *d = (unsigned char *)dst;
    const unsigned char *s = (const unsigned char *)src;
    for (size_t i = 0; i < n; i++) d[i] = s[i];
    return dst;
}
void *memset(void *dst, int v, size_t n) {
    unsigned char *d = (unsigned char *)dst;
    for (size_t i = 0; i < n; i++) d[i] = (unsigned char)v;
    return dst;
}

#define CAP_URL 16384
#define CAP_HDR 16384
#define CAP_BODY 65536
#define SCORES_CAP 1000

static unsigned char buf_url[CAP_URL];
static unsigned char buf_url2[CAP_URL];
static unsigned char buf_hdr[CAP_HDR];
static unsigned char buf_body[CAP_BODY];
static unsigned char buf_dec[8192];

enum {
    CAT_SQLI = 1, CAT_XSS = 2, CAT_TRAV = 4, CAT_CMDI = 8, CAT_SSRF = 16,
    CAT_HDRINJ = 32, CAT_PROTO = 64, CAT_XXE = 128, CAT_DESER = 256,
    CAT_ENCODE = 512, CAT_SIZE = 1024
};

typedef struct {
    const char *pat;
    int cat;
    int pts;
} Rule;

static const Rule RULES[] = {
    /* SQL injection */
    {"union select", CAT_SQLI, 60}, {"union all", CAT_SQLI, 50},
    {"information_schema", CAT_SQLI, 60}, {"sleep(", CAT_SQLI, 55},
    {"benchmark(", CAT_SQLI, 55}, {"pg_sleep", CAT_SQLI, 55},
    {"waitfor delay", CAT_SQLI, 60}, {"xp_cmdshell", CAT_SQLI, 80},
    {"load_file", CAT_SQLI, 60}, {"into outfile", CAT_SQLI, 70},
    {"into dumpfile", CAT_SQLI, 70}, {"@@version", CAT_SQLI, 45},
    {"or 1=1", CAT_SQLI, 55}, {"or '1'='1", CAT_SQLI, 55},
    {"and 1=1", CAT_SQLI, 45}, {"' or '", CAT_SQLI, 45},
    {"'; drop", CAT_SQLI, 60}, {"drop table", CAT_SQLI, 65},
    {"cast(", CAT_SQLI, 20}, {"concat(", CAT_SQLI, 25},
    {"union/**", CAT_SQLI, 55}, {"select/**", CAT_SQLI, 40},
    {"'--", CAT_SQLI, 50},
    {"select ", CAT_SQLI, 30}, {"insert into", CAT_SQLI, 40},
    {"delete from", CAT_SQLI, 45}, {"update ", CAT_SQLI, 15},
    /* XSS */
    {"<script", CAT_XSS, 70}, {"</script", CAT_XSS, 60},
    {"onerror", CAT_XSS, 55}, {"onload", CAT_XSS, 45},
    {"onclick", CAT_XSS, 35}, {"onfocus", CAT_XSS, 40},
    {"onmouseover", CAT_XSS, 40}, {"onanimationend", CAT_XSS, 50},
    {"javascript:", CAT_XSS, 60}, {"vbscript:", CAT_XSS, 60},
    {"data:text/html", CAT_XSS, 55}, {"<svg", CAT_XSS, 55},
    {"<iframe", CAT_XSS, 55}, {"<img", CAT_XSS, 30},
    {"document.cookie", CAT_XSS, 65}, {"document.write", CAT_XSS, 55},
    {"eval(", CAT_XSS, 45}, {"alert(", CAT_XSS, 40},
    {"innerhtml", CAT_XSS, 45}, {"<math", CAT_XSS, 45},
    {"<body", CAT_XSS, 35}, {"onbegin", CAT_XSS, 50},
    /* traversal */
    {"../", CAT_TRAV, 55}, {"..\\", CAT_TRAV, 55},
    {"/etc/passwd", CAT_TRAV, 65}, {"/etc/shadow", CAT_TRAV, 70},
    {"boot.ini", CAT_TRAV, 50}, {"web.config", CAT_TRAV, 50},
    {"/proc/self", CAT_TRAV, 55}, {"wp-config", CAT_TRAV, 50},
    {".env", CAT_TRAV, 55}, {"..;", CAT_TRAV, 60},
    /* command injection */
    {"/bin/sh", CAT_CMDI, 70}, {"/bin/bash", CAT_CMDI, 70},
    {"cmd.exe", CAT_CMDI, 65}, {"powershell", CAT_CMDI, 60},
    {"&& wget", CAT_CMDI, 60}, {"&& curl", CAT_CMDI, 55},
    {"$( ", CAT_CMDI, 45}, {"`", CAT_CMDI, 25},
    {";rm ", CAT_CMDI, 65}, {"| cat ", CAT_CMDI, 55},
    {"|| id", CAT_CMDI, 60}, {"/dev/tcp/", CAT_CMDI, 75},
    {"nc -e", CAT_CMDI, 70}, {"chmod +x", CAT_CMDI, 50},
    {"popen(", CAT_CMDI, 55}, {"system(", CAT_CMDI, 50},
    /* SSRF */
    {"169.254.169.254", CAT_SSRF, 80}, {"metadata.google", CAT_SSRF, 70},
    {"127.0.0.1", CAT_SSRF, 60}, {"localhost", CAT_SSRF, 50},
    {"0.0.0.0", CAT_SSRF, 55}, {"file://", CAT_SSRF, 55},
    {"gopher://", CAT_SSRF, 60}, {"dict://", CAT_SSRF, 60},
    {"192.168.", CAT_SSRF, 45}, {"10.0.", CAT_SSRF, 30},
    /* xxe / deserialization / proto pollution */
    {"<!entity", CAT_XXE, 75}, {"<!doctype", CAT_XXE, 45},
    {"system \"", CAT_XXE, 55}, {"__proto__", CAT_PROTO, 65},
    {"constructor.prototype", CAT_PROTO, 65}, {"__definegetter__", CAT_PROTO, 60},
    {"__class__", CAT_DESER, 55}, {"os.system", CAT_DESER, 60},
    {"pickle", CAT_DESER, 40}, {"ro0ab", CAT_DESER, 50},
};

static int slen(const char *s) {
    int n = 0;
    while (s[n]) n++;
    return n;
}

static unsigned char lower(unsigned char c) {
    return (c >= 'A' && c <= 'Z') ? (unsigned char)(c + 32) : c;
}

static void to_lower(unsigned char *b, int n) {
    for (int i = 0; i < n; i++) b[i] = lower(b[i]);
}

static int copy_lower(unsigned char *dst, const char *src, int n, int cap) {
    int m = n < cap ? n : cap;
    for (int i = 0; i < m; i++) dst[i] = lower((unsigned char)src[i]);
    return m;
}

static int find_sub(const unsigned char *h, int hn, const char *needle) {
    int nn = slen(needle);
    if (nn == 0 || nn > hn) return 0;
    for (int i = 0; i + nn <= hn; i++) {
        int ok = 1;
        for (int j = 0; j < nn; j++) {
            if (h[i + j] != (unsigned char)needle[j]) { ok = 0; break; }
        }
        if (ok) return 1;
    }
    return 0;
}

static int hexval(unsigned char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

/* Percent-decode in place style: src -> dst, returns new length. */
static int url_decode(const unsigned char *src, int n, unsigned char *dst, int cap) {
    int o = 0;
    for (int i = 0; i < n && o < cap; i++) {
        if (src[i] == '%' && i + 2 < n && hexval(src[i + 1]) >= 0 && hexval(src[i + 2]) >= 0) {
            dst[o++] = (unsigned char)(hexval(src[i + 1]) * 16 + hexval(src[i + 2]));
            i += 2;
        } else if (src[i] == '+') {
            dst[o++] = ' ';
        } else {
            dst[o++] = src[i];
        }
    }
    return o;
}

/* Fold fullwidth forms and overlong encodings down to ASCII, compacting. */
static int fold_fullwidth(unsigned char *b, int n) {
    int o = 0;
    for (int i = 0; i < n;) {
        if (i + 2 < n && b[i] == 0xEF && b[i + 1] >= 0xBC && b[i + 1] <= 0xBD) {
            unsigned int cp = ((unsigned int)(b[i] & 0x0F) << 12) |
                              ((unsigned int)(b[i + 1] & 0x3F) << 6) |
                              (unsigned int)(b[i + 2] & 0x3F);
            if (cp >= 0xFF01 && cp <= 0xFF5E) {
                b[o++] = (unsigned char)(cp - 0xFEE0);
                i += 3;
                continue;
            }
        }
        if (i + 1 < n && (b[i] == 0xC0 || b[i] == 0xC1) && b[i + 1] >= 0x80 && b[i + 1] <= 0xBF) {
            b[o++] = (unsigned char)(((b[i] & 0x1F) << 6) | (b[i + 1] & 0x3F));
            i += 2;
            continue;
        }
        b[o++] = b[i++];
    }
    return o;
}

typedef struct {
    int score;
    int cats;
    int catScore[16];
} Acc;

static void add_score(Acc *a, int cat, int pts) {
    int idx = 0;
    int c = cat;
    while (c > 1) { c >>= 1; idx++; }
    a->catScore[idx] += pts;
    a->cats |= cat;
}

static void scan_text(Acc *a, const unsigned char *buf, int n, int scalePct) {
    int nrules = (int)(sizeof(RULES) / sizeof(RULES[0]));
    for (int i = 0; i < nrules; i++) {
        if (find_sub(buf, n, RULES[i].pat)) {
            add_score(a, RULES[i].cat, RULES[i].pts * scalePct / 100);
        }
    }
    /* Overlong traversal bytes surviving decode: C0 AE = '.', C0 AF = '/'. */
    for (int i = 0; i + 1 < n; i++) {
        if (buf[i] == 0xC0 && (buf[i + 1] == 0xAE || buf[i + 1] == 0xAF)) {
            add_score(a, CAT_TRAV, 40);
            break;
        }
    }
    /* Null bytes and raw control bytes in URL text are hostile. */
    for (int i = 0; i < n; i++) {
        if (buf[i] == 0) { add_score(a, CAT_HDRINJ, 30); break; }
    }
}

static int b64val(unsigned char c) {
    if (c >= 'A' && c <= 'Z') return c - 'A';
    if (c >= 'a' && c <= 'z') return c - 'a' + 26;
    if (c >= '0' && c <= '9') return c - '0' + 52;
    if (c == '+') return 62;
    if (c == '/') return 63;
    return -1;
}

/* Find long base64 runs, decode, rescan. Returns decoded bytes scanned. */
static void scan_base64(Acc *a, const unsigned char *buf, int n) {
    int i = 0;
    int budget = 4;
    while (i < n && budget > 0) {
        int j = i;
        while (j < n && b64val(buf[j]) >= 0) j++;
        int run = j - i;
        if (run >= 24) {
            int o = 0;
            int acc = 0;
            int bits = 0;
            for (int k = i; k < j && o < (int)sizeof(buf_dec); k++) {
                acc = (acc << 6) | b64val(buf[k]);
                bits += 6;
                if (bits >= 8) {
                    bits -= 8;
                    buf_dec[o++] = (unsigned char)((acc >> bits) & 0xFF);
                }
            }
            if (o > 0) {
                to_lower(buf_dec, o);
                scan_text(a, buf_dec, o, 90);
                budget--;
            }
            i = j;
        } else {
            i = j + 1;
        }
    }
}

static void scan_url_layers(Acc *a, const unsigned char *url, int ulen) {
    int cur = copy_lower(buf_url, (const char *)url, ulen, CAP_URL);
    cur = fold_fullwidth(buf_url, cur);
    scan_text(a, buf_url, cur, 100);
    unsigned char *src = buf_url;
    unsigned char *dst = buf_url2;
    int sl = cur;
    for (int layer = 1; layer <= 3; layer++) {
        int dl = url_decode(src, sl, dst, CAP_URL);
        if (dl == sl) {
            int same = 1;
            for (int i = 0; i < sl; i++) if (src[i] != dst[i]) { same = 0; break; }
            if (same) break;
        }
        for (int i = 0; i < dl; i++) if (dst[i] == '\t') dst[i] = ' ';
        dl = fold_fullwidth(dst, dl);
        for (int i = 0; i < dl; i++) {
            unsigned char c = dst[i];
            if (c < 32 && c != '\t') { add_score(a, CAT_HDRINJ, 60); break; }
            if (c == 127) { add_score(a, CAT_HDRINJ, 40); break; }
        }
        int catsBefore = a->cats;
        scan_text(a, dst, dl, 100);
        if ((a->cats & ~catsBefore) != 0) add_score(a, CAT_ENCODE, 15);
        unsigned char *tmp = src;
        src = dst;
        dst = tmp;
        sl = dl;
    }
}

static void scan_headers(Acc *a, const unsigned char *hdr, int n) {
    scan_text(a, hdr, n, 100);
    /* Duplicate singleton headers suggest smuggling. */
    const char *singles[] = {"host:", "content-length:", "content-type:", "transfer-encoding:"};
    for (int s = 0; s < 4; s++) {
        const char *pat = singles[s];
        int nn = slen(pat);
        int count = 0;
        for (int i = 0; i + nn <= n; i++) {
            int ok = 1;
            for (int j = 0; j < nn; j++) {
                if (hdr[i + j] != (unsigned char)pat[j]) { ok = 0; break; }
            }
            if (ok && (i == 0 || hdr[i - 1] == '\n')) count++;
        }
        if (count > 1) add_score(a, CAT_HDRINJ, 45);
    }
    /* Folded lines and bare CR are smuggling markers. */
    for (int i = 0; i < n; i++) {
        if (hdr[i] == '\r' && (i + 1 >= n || hdr[i + 1] != '\n')) {
            add_score(a, CAT_HDRINJ, 35);
            break;
        }
    }
}

/* Returns score | (categoryMask << 16). */
int waf_check(const char *method, int mlen,
              const char *url, int ulen,
              const char *hdrs, int hlen,
              const char *body, int blen) {
    (void)method; (void)mlen;
    Acc a;
    a.score = 0;
    a.cats = 0;
    for (int i = 0; i < 16; i++) a.catScore[i] = 0;

    if (ulen > CAP_URL) add_score(&a, CAT_SIZE, 40);
    if (hlen > CAP_HDR) add_score(&a, CAT_SIZE, 30);
    if (blen > CAP_BODY) add_score(&a, CAT_SIZE, 40);

    if (ulen > 0) scan_url_layers(&a, (const unsigned char *)url, ulen);

    if (hlen > 0) {
        int hl = copy_lower(buf_hdr, hdrs, hlen, CAP_HDR);
        scan_headers(&a, buf_hdr, hl);
    }

    if (blen > 0) {
        int bl = copy_lower(buf_body, body, blen, CAP_BODY);
        bl = fold_fullwidth(buf_body, bl);
        scan_text(&a, buf_body, bl, 100);
        scan_base64(&a, (const unsigned char *)body, blen < CAP_BODY ? blen : CAP_BODY);
        /* One decode pass over the body too (form-encoded attacks). */
        int dl = url_decode(buf_body, bl, buf_dec, (int)sizeof(buf_dec));
        for (int i = 0; i < dl; i++) if (buf_dec[i] == '\t') buf_dec[i] = ' ';
        to_lower(buf_dec, dl);
        scan_text(&a, buf_dec, dl, 95);
    }

    int total = 0;
    for (int i = 0; i < 16; i++) {
        int s = a.catScore[i];
        if (s > 100) s = 100;
        total += s;
    }
    if (total > SCORES_CAP) total = SCORES_CAP;
    a.score = total;
    return total | (a.cats << 16);
}
