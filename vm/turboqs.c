#ifndef _GNU_SOURCE
#define _GNU_SOURCE 1
#endif
#ifndef _POSIX_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#endif
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <ctype.h>
#include <errno.h>

typedef struct { int k; long long n; char s[256]; int pos; } Tok;
enum { TID, TNUM, TSTR, TSYM, TEOF };

static Tok *toks; static int tokCap; static int nt, tp; static char *src; static int slen;
static const char *curFile = "?";

static void lex(void) {
  tokCap = slen + 2;
  toks = malloc(sizeof(Tok) * (size_t)tokCap);
  if (!toks) { fprintf(stderr, "turboQS: out of memory\n"); exit(1); }
  int i = 0;
  nt = 0;
  while (i < slen) {
    char c = src[i];
    if (isspace((unsigned char)c)) { i++; continue; }
    if (c == '#') { while (i < slen && src[i] != '\n') i++; continue; }
      if (c == '/' && i + 1 < slen && src[i + 1] == '*') {
      i += 2;
      while (i + 1 < slen && !(src[i] == '*' && src[i + 1] == '/')) i++;
      i += 2;
      continue;
    }
    int tokStart = i;
    Tok t; memset(&t, 0, sizeof(t));
    if (isalpha((unsigned char)c) || c == '_' || c == '$') {
      int j = i;
      while (j < slen && (isalnum((unsigned char)src[j]) || src[j] == '_' || src[j] == '$')) j++;
      int len = j - i; if (len > 255) len = 255;
      t.k = TID; memcpy(t.s, src + i, len); t.s[len] = 0;
      i = j;
    } else if (isdigit((unsigned char)c)) {
      long long v = 0;
      while (i < slen && (isdigit((unsigned char)src[i]) || src[i] == '_')) {
        if (src[i] != '_') v = v * 10 + (src[i] - '0');
        i++;
      }
      t.k = TNUM; t.n = v;
    } else if (c == '"') {
      int j = i + 1, len = 0;
      while (j < slen && src[j] != '"') {
        if (src[j] == '\\' && j + 1 < slen) {
          char e = src[j + 1];
          t.s[len++] = e == 'n' ? '\n' : e == 't' ? '\t' : e == 'r' ? '\r' : e;
          j += 2;
        } else {
          if (len < 255) t.s[len++] = src[j];
          j++;
        }
      }
      if (j < slen) j++;
      t.s[len] = 0; t.k = TSTR; i = j;
    } else {
      t.k = TSYM; t.s[0] = c; t.s[1] = 0; i++;
    }
    if (nt >= tokCap) { fprintf(stderr, "turboQS: too many tokens\n"); exit(1); }
    t.pos = tokStart;
    toks[nt++] = t;
  }
  Tok e; memset(&e, 0, sizeof(e)); e.k = TEOF; e.pos = slen; toks[nt++] = e;
  tp = 0;
}

static Tok *cur(void) { return &toks[tp]; }
static int at(const char *s) { return strcmp(cur()->s, s) == 0; }
static int eat(const char *s) { if (at(s)) { tp++; return 1; } return 0; }
static void tokLineCol(int pos, int *line, int *col) {
  *line = 1; *col = 1;
  for (int i = 0; i < pos && i < slen; i++) {
    if (src[i] == '\n') { (*line)++; *col = 1; } else (*col)++;
  }
}
static void expect(const char *s) {
  if (!eat(s)) {
    int ln, cl; tokLineCol(cur()->pos, &ln, &cl);
    fprintf(stderr, "turboQS: %s:%d:%d: expected '%s' near '%s'\n", curFile, ln, cl, s, cur()->s);
    exit(1);
  }
}

enum { IR_CONST, IR_ADD, IR_SUB, IR_MUL, IR_RET, IR_WRITE, IR_NEG };
typedef struct { int op; long long a, b, c; int x, y, z; } Ir;
static Ir ir[4096]; static int nir;
static char strings[4096]; static int nstr;
static int newstr(const char *s) {
  int at = nstr;
  int len = strlen(s);
  if (nstr + len + 1 > 4096) { fprintf(stderr, "turboQS: string pool full\n"); exit(1); }
  memcpy(strings + nstr, s, len); nstr += len;
  strings[nstr++] = 0;
  return at;
}
static int emit(int op, int x, int y) {
  ir[nir].op = op; ir[nir].x = x; ir[nir].y = y; ir[nir].z = nir;
  return nir++;
}
static int emitc(long long v) { ir[nir].op = IR_CONST; ir[nir].a = v; ir[nir].z = nir; return nir++; }

static int expr(void);

static int primary(void) {
  Tok *t = cur();
  if (t->k == TNUM) { tp++; return emitc(t->n); }
  if (t->k == TSTR) { tp++; return emitc(0x80000000LL | newstr(t->s)); }
  if (eat("(")) { int v = expr(); expect(")"); return v; }
  if (eat("-")) { int v = primary(); return emit(IR_NEG, v, 0); }
  if (t->k == TID) {
    tp++;
    if (at("(")) {
      tp++;
      if (strcmp(t->s, "$write") == 0 || strcmp(t->s, "$print") == 0) {
        expr(); expect(",");
        int s = expr(); expect(",");
        int n = expr(); expect(")");
        return emit(IR_WRITE, s, n);
      }
      while (!at(")") && cur()->k != TEOF) tp++;
      expect(")");
      return emitc(0);
    }
    fprintf(stderr, "turboQS: unknown name '%s'\n", t->s); exit(1);
  }
  { int ln, cl; tokLineCol(t->pos, &ln, &cl);
    fprintf(stderr, "turboQS: %s:%d:%d: unexpected token '%s' in expression\n", curFile, ln, cl, t->s); exit(1); }
}

static int expr(void) {
  int v = primary();
  while (at("+") || at("-") || at("*")) {
    char op = cur()->s[0]; tp++;
    int r = primary();
    if (op == '+') v = emit(IR_ADD, v, r);
    else if (op == '-') v = emit(IR_SUB, v, r);
    else v = emit(IR_MUL, v, r);
  }
  return v;
}

static void parse(void) {
  while (cur()->k != TEOF) {
    if (eat("export") || eat("extern") || eat("func") || eat("use") || eat("type") || eat("static")) {
      if (at("use") || at("func")) { tp++; continue; }
      continue;
    }
    if (cur()->k == TID && cur()->s[strlen(cur()->s) - 1] != ';') {
      if (strcmp(cur()->s, "main") == 0) {
        tp++;
        while (!at("{") && cur()->k != TEOF) tp++;
        expect("{");
        int last = 0;
        while (!at("}") && cur()->k != TEOF) {
          if (eat("return")) { last = expr(); expect(";"); continue; }
          if (eat("let")) {
            eat("mut");
            tp++;
            if (eat(":")) { while (!at("=") && cur()->k != TEOF) tp++; }
            expect("=");
            expr(); expect(";");
            continue;
          }
          if (cur()->k == TSTR) { expr(); expect(";"); continue; }
          if (at("$") || (cur()->k == TID && cur()->s[0] == '$')) { expr(); expect(";"); continue; }
          if (cur()->k == TID) { tp++; if (eat("(")) { while (!at(")") && cur()->k != TEOF) tp++; expect(")"); } }
          expect(";");
        }
        expect("}");
        if (!last) last = emitc(0);
        emit(IR_RET, last, 0);
        continue;
      }
      tp++;
      continue;
    }
    tp++;
  }
}

static void u8(unsigned char *b, int *p, unsigned char v) { b[(*p)++] = v; }
static void u16(unsigned char *b, int *p, uint16_t v) {
  b[(*p)++] = v & 255; b[(*p)++] = (v >> 8) & 255;
}
static void u32(unsigned char *b, int *p, uint32_t v) {
  b[(*p)++] = v & 255; b[(*p)++] = (v >> 8) & 255; b[(*p)++] = (v >> 16) & 255; b[(*p)++] = (v >> 24) & 255;
}
static void u64(unsigned char *b, int *p, uint64_t v) { u32(b, p, (uint32_t)v); u32(b, p, (uint32_t)(v >> 32)); }

static unsigned char code[16384];
static int nc;
static int patchPos[256], patchStr[256], patchLea[256], npatch;

static void emit_code(int mac) {
  nc = 0;
  u8(code, &nc, 0x55);
  u8(code, &nc, 0x48); u8(code, &nc, 0x89); u8(code, &nc, 0xe5);
  int slots = nir + 1;
  int frame = ((slots * 8 + 15) / 16) * 16;
  u8(code, &nc, 0x48); u8(code, &nc, 0x83); u8(code, &nc, 0xec); u8(code, &nc, (unsigned char)frame);

  for (int i = 0; i < nir; i++) {
    Ir *q = &ir[i];
    int off = -8 * (q->z + 1);
    if (nc + 32 >= 16384) { fprintf(stderr, "turboQS: code full\n"); exit(1); }
    if (q->op == IR_CONST) {
      u8(code, &nc, 0x48); u8(code, &nc, 0xb8); u64(code, &nc, (uint64_t)q->a);
      u8(code, &nc, 0x48); u8(code, &nc, 0x89); u8(code, &nc, 0x45); u8(code, &nc, (unsigned char)off);
    } else if (q->op == IR_NEG) {
      u8(code, &nc, 0x48); u8(code, &nc, 0x8b); u8(code, &nc, 0x45); u8(code, &nc, (unsigned char)(-8 * (q->x + 1)));
      u8(code, &nc, 0x48); u8(code, &nc, 0xf7); u8(code, &nc, 0xd8);
      u8(code, &nc, 0x48); u8(code, &nc, 0x89); u8(code, &nc, 0x45); u8(code, &nc, (unsigned char)off);
    } else if (q->op == IR_ADD || q->op == IR_SUB || q->op == IR_MUL) {
      u8(code, &nc, 0x48); u8(code, &nc, 0x8b); u8(code, &nc, 0x45); u8(code, &nc, (unsigned char)(-8 * (q->x + 1)));
      u8(code, &nc, 0x48); u8(code, &nc, 0x8b); u8(code, &nc, 0x4d); u8(code, &nc, (unsigned char)(-8 * (q->y + 1)));
      if (q->op == IR_ADD) { u8(code, &nc, 0x48); u8(code, &nc, 0x01); u8(code, &nc, 0xc8); }
      else if (q->op == IR_SUB) { u8(code, &nc, 0x48); u8(code, &nc, 0x29); u8(code, &nc, 0xc8); }
      else { u8(code, &nc, 0x48); u8(code, &nc, 0x0f); u8(code, &nc, 0xaf); u8(code, &nc, 0xc1); }
      u8(code, &nc, 0x48); u8(code, &nc, 0x89); u8(code, &nc, 0x45); u8(code, &nc, (unsigned char)off);
    } else if (q->op == IR_WRITE && mac) {
      if (nc + 32 >= 16384 || npatch >= 256) { fprintf(stderr, "turboQS: code full\n"); exit(1); }
          long long sv = ir[q->x].a;
      int so = (int)(sv & 0x7fffffff);

      u8(code, &nc, 0xbf); u32(code, &nc, 1);
      int leaPos = nc;
      u8(code, &nc, 0x48); u8(code, &nc, 0x8d); u8(code, &nc, 0x35);
      int patch = nc; u32(code, &nc, 0);
      u8(code, &nc, 0xba); u32(code, &nc, (uint32_t)(strlen(strings + so)));
      u8(code, &nc, 0xb8); u32(code, &nc, 0x2000004);
      u8(code, &nc, 0x0f); u8(code, &nc, 0x05);
      patchPos[npatch] = patch; patchStr[npatch] = so; patchLea[npatch] = leaPos; npatch++;
    } else if (q->op == IR_RET) {
      u8(code, &nc, 0x48); u8(code, &nc, 0x8b); u8(code, &nc, 0x45); u8(code, &nc, (unsigned char)(-8 * (q->x + 1)));
      if (mac) {
        u8(code, &nc, 0x89); u8(code, &nc, 0xc7);
        u8(code, &nc, 0xb8); u32(code, &nc, 0x2000001);
        u8(code, &nc, 0x0f); u8(code, &nc, 0x05);
      } else {
        u8(code, &nc, 0x89); u8(code, &nc, 0xc1);
        u8(code, &nc, 0x48); u8(code, &nc, 0xb8); u64(code, &nc, 0xfffffffffffffffeULL);
        u8(code, &nc, 0xff); u8(code, &nc, 0xd0);
      }
    }
  }
  if (mac) {
    int textsize = (nc + 15) / 16 * 16;
    for (int i = 0; i < npatch; i++) {
      int p = patchPos[i];
      uint32_t disp = (uint32_t)(textsize + patchStr[i] - patchLea[i] - 7);
      u32(code, &p, disp);
    }
  }
}

static void write_macho(const char *path) {
  FILE *f = fopen(path, "wb");
  if (!f) { perror(path); exit(1); }
  unsigned char h[512]; int p = 0;
  u32(h, &p, 0xfeedfacf); u32(h, &p, 0x01000007); u32(h, &p, 3); u32(h, &p, 2);
  u32(h, &p, 2); u32(h, &p, 72 + 160); u32(h, &p, 0); u32(h, &p, 0);
  int textsize = (nc + 15) / 16 * 16;
  int datasize = (nstr + 15) / 16 * 16;
  int dataoff = 0x1000 + textsize;
  u32(h, &p, 0x19); u32(h, &p, 72 + 160);
  memset(h + p, 0, 16); memcpy(h + p, "__TEXT", 6); p += 16;
  u64(h, &p, 0x100000000); u64(h, &p, 0x1000 + textsize + datasize);
  u32(h, &p, 0); u32(h, &p, 0x1000 + textsize + datasize);
  u32(h, &p, 5); u32(h, &p, 5); u32(h, &p, 2); u32(h, &p, 0);
  memset(h + p, 0, 80); memcpy(h + p, "__text", 6); memcpy(h + p + 16, "__TEXT", 6); p += 80;
  u64(h, &p, 0x100000000); u64(h, &p, nc); u32(h, &p, 0); u32(h, &p, 0);
  u32(h, &p, 0); u32(h, &p, 0); u32(h, &p, 0); u64(h, &p, 0); u64(h, &p, 0); u64(h, &p, 0);
  memset(h + p, 0, 80); memcpy(h + p, "__data", 6); memcpy(h + p + 16, "__TEXT", 6); p += 80;
  u64(h, &p, 0x100000000 + textsize); u64(h, &p, nstr);
  u32(h, &p, dataoff); u32(h, &p, 0); u32(h, &p, 0); u32(h, &p, 0);
  u32(h, &p, 0); u64(h, &p, 0); u64(h, &p, 0); u64(h, &p, 0);
  u32(h, &p, 0x80000028); u32(h, &p, 24); u64(h, &p, 0); u64(h, &p, 0);
  fwrite(h, 1, p, f);
  unsigned char pad[16] = {0};
  fwrite(code, 1, nc, f); fwrite(pad, 1, textsize - nc, f);
  fwrite(strings, 1, nstr, f); fwrite(pad, 1, datasize - nstr, f);
  fclose(f);
}

static void write_pe(const char *path) {
  FILE *f = fopen(path, "wb");
  if (!f) { perror(path); exit(1); }
  unsigned char b[65536]; memset(b, 0, sizeof(b));
  int p = 0;
  b[0] = 'M'; b[1] = 'Z';
  p = 0x3c; u32(b, &p, 0x80);
  p = 0x80;
  u32(b, &p, 0x00004550);
  b[p++] = 0x64; b[p++] = 0x86;
  b[p++] = 1; b[p++] = 0;
  u32(b, &p, 0); u32(b, &p, 0); u32(b, &p, 0);
  b[p++] = 0xf0; b[p++] = 0; b[p++] = 0x22; b[p++] = 0;
  u16(b, &p, 0x20b);
  b[p++] = 14; b[p++] = 0;
  u32(b, &p, (uint32_t)nc);
  u32(b, &p, 0x1000);
  u32(b, &p, 0);
  u32(b, &p, 0x1000);
  u32(b, &p, 0x1000);
  u64(b, &p, 0x140000000);
  u32(b, &p, 0x1000); u32(b, &p, 0x200);
  u16(b, &p, 6); u16(b, &p, 0); u16(b, &p, 0); u16(b, &p, 0);
  u16(b, &p, 6); u16(b, &p, 0);
  u32(b, &p, 0);
  u32(b, &p, 0x3000); u32(b, &p, 0x200);
  u32(b, &p, 0);
  u16(b, &p, 3); u16(b, &p, 0);
  u64(b, &p, 0x100000); u64(b, &p, 0x1000);
  u64(b, &p, 0x100000); u64(b, &p, 0x1000);
  u32(b, &p, 0);
  u32(b, &p, 16);
  for (int i = 0; i < 16; i++) { u32(b, &p, 0); u32(b, &p, 0); }
  p = 0x188;
  memcpy(b + p, ".text", 5); p += 8;
  u32(b, &p, (uint32_t)nc);
  u32(b, &p, 0x1000);
  u32(b, &p, ((nc + 511) / 512) * 512);
  u32(b, &p, 0x200);
  u32(b, &p, 0); u32(b, &p, 0);
  u16(b, &p, 0); u16(b, &p, 0);
  u32(b, &p, 0x60000020);
  int imp = (0x1000 + nc + 15) / 16 * 16;
  int idt = imp;
  int hintaddr = imp + 20;
  int nameaddr = imp + 40;
  int iataddr = imp + 64;
  unsigned char *h32 = b + 0x200 + (imp - 0x1000);
  int q = 0;
  u32(h32, &q, hintaddr - 0x1000);
  u32(h32, &q, 0);
  u32(h32, &q, 0);
  u32(h32, &q, nameaddr - 0x1000);
  u32(h32, &q, iataddr - 0x1000);
  h32 = b + 0x200 + (hintaddr - 0x1000); q = 0;
  u16(h32, &q, 0);
  memcpy(b + 0x200 + (nameaddr - 0x1000), "ExitProcess", 12);
  unsigned char *h64 = b + 0x200 + (iataddr - 0x1000); q = 0;
  u64(h64, &q, nameaddr - 0x1000);
  unsigned char *dir = b + 0x10c;
  q = 0; u32(dir, &q, idt - 0x1000);
  q = 4; u32(dir, &q, 20);

  fwrite(b, 1, 0x200, f);
  fwrite(code, 1, nc, f);
  int raw = ((nc + 511) / 512) * 512;
  unsigned char pad[512] = {0};
  fwrite(pad, 1, raw - nc, f);
  fclose(f);
}

static void usage(void) {
  fprintf(stderr, "turboQS — Solidify compiler with quantum intrinsics\n");
  fprintf(stderr, "usage: turboqs <file.sld> -o <out.exe|out.out>\n");
  fprintf(stderr, "  .out  macOS x86-64 Mach-O executable\n");
  fprintf(stderr, "  .exe  Windows x86-64 PE executable\n");
  exit(1);
}

int main(int argc, char **argv) {
  if (argc < 4) usage();
  const char *in = argv[1];
  const char *out = NULL;
  for (int i = 2; i < argc; i++) if (strcmp(argv[i], "-o") == 0 && i + 1 < argc) out = argv[++i];
  if (!out) usage();
  FILE *f = fopen(in, "rb");
  if (!f) { perror(in); return 1; }
  if (fseek(f, 0, SEEK_END) != 0) { fclose(f); fprintf(stderr, "turboQS: cannot size input\n"); return 1; }
  long fsz = ftell(f);
  if (fsz < 0) fsz = 1 << 20;
  if (fseek(f, 0, SEEK_SET) != 0) { fclose(f); fprintf(stderr, "turboQS: cannot size input\n"); return 1; }
  src = malloc((size_t)fsz + 1);
  if (!src) { fclose(f); fprintf(stderr, "turboQS: out of memory\n"); return 1; }
  slen = (int)fread(src, 1, (size_t)fsz, f);
  fclose(f); src[slen] = 0;
 curFile = in;
 lex(); parse();
  int ismac = strstr(out, ".out") != NULL;
 emit_code(ismac);
  int strbaseoff = 0;
  (void)strbaseoff;
  if (ismac) write_macho(out); else write_pe(out);
  printf("turboQS: %s -> %s (%d IR ops, %d code bytes)\n", in, out, nir, nc);
  return 0;
}
