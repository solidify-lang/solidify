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
#include "stdlib_data.h"

static void die(const char *s);

typedef enum { TK_ID, TK_NUM, TK_STR, TK_SYM, TK_EOF } TokKind;
typedef struct { TokKind k; long long n; char s[200]; int pos; } Tok;

static char *src;
static int slen, tp;
static Tok *toks;
static int tokCap;
static int nt;

static char *expWork;
static char *expOut;
static int expCap;
static char includedNames[64][256];
static int nIncluded;
static char srcDir[512] = ".";

static const char *curFile = "?";
static void loadFile(const char *path) {
  curFile = path;
  {
    const char *slash = NULL;
    for (const char *q = path; *q; q++) if (*q == '/' || *q == '\\') slash = q;
    if (slash) {
      size_t d = (size_t)(slash - path);
      if (d >= sizeof(srcDir)) d = sizeof(srcDir) - 1;
      memcpy(srcDir, path, d); srcDir[d] = 0;
    } else strcpy(srcDir, ".");
  }
  FILE *f = fopen(path, "rb");
  if (!f) { perror(path); exit(1); }
  if (fseek(f, 0, SEEK_END) != 0) { fclose(f); die("cannot size input file"); }
  long sz = ftell(f);
  if (sz < 0) sz = 1 << 20;
  if (fseek(f, 0, SEEK_SET) != 0) { fclose(f); die("cannot size input file"); }
  src = malloc((size_t)sz + 1);
  if (!src) die("out of memory");
  slen = (int)fread(src, 1, (size_t)sz, f);
  fclose(f);
  src[slen] = 0;
}

static const char *findStdSource(const char *name) {
  for (unsigned i = 0; i < sizeof(STD_SOURCES) / sizeof(STD_SOURCES[0]); i++)
    if (!strcmp(STD_SOURCES[i].name, name)) return STD_SOURCES[i].src;
  return NULL;
}
static int alreadyIncluded(const char *name) {
  for (int i = 0; i < nIncluded; i++) if (!strcmp(includedNames[i], name)) return 1;
  return 0;
}
static char *readWholeFile(const char *path) {
  FILE *f = fopen(path, "rb");
  if (!f) return NULL;
  if (fseek(f, 0, SEEK_END) != 0) { fclose(f); return NULL; }
  long sz = ftell(f);
  if (sz < 0 || sz > 4194304) { fclose(f); return NULL; }
  if (fseek(f, 0, SEEK_SET) != 0) { fclose(f); return NULL; }
  char *buf = malloc((size_t)sz + 1);
  if (!buf) { fclose(f); return NULL; }
  size_t rd = fread(buf, 1, (size_t)sz, f);
  fclose(f);
  buf[rd] = 0;
  return buf;
}
static void expandUses(void) {
  expCap = slen + 131072;
  expWork = malloc((size_t)expCap);
  expOut = malloc((size_t)expCap);
  if (!expWork || !expOut) die("out of memory");
  memcpy(expWork, src, slen + 1);
  for (int pass = 0; pass < 16; pass++) {
    char *p = strstr(expWork, "use \"");
    if (!p) break;
    char *q1 = strchr(p, '"');
    char *q2 = q1 ? strchr(q1 + 1, '"') : NULL;
    if (!q1 || !q2) die("malformed use statement");
    char pathbuf[256];
    size_t plen = (size_t)(q2 - q1 - 1);
    if (plen >= sizeof(pathbuf)) die("use path too long");
    memcpy(pathbuf, q1 + 1, plen); pathbuf[plen] = 0;
    char *semi = strchr(q2, ';');
    if (!semi) die("malformed use statement");
    const char *repl = "";
    char *heapbuf = NULL;
    if (!strncmp(pathbuf, "std/", 4)) {
      const char *name = pathbuf + 4;
      char modname[64];
      size_t nlen = strlen(name);
      if (nlen >= sizeof(modname)) die("module name too long");
      strcpy(modname, name);
      char *dot = strstr(modname, ".sld");
      if (dot) *dot = 0;
      if (!alreadyIncluded(modname)) {
        if (nIncluded >= 64) die("too many modules");
        strcpy(includedNames[nIncluded++], modname);
        const char *content = findStdSource(modname);
        if (!content) die("unknown std module in use statement");
        size_t clen = strlen(content);
        if (clen >= 65536) die("std module too large");
        heapbuf = malloc(clen + 1);
        if (!heapbuf) die("out of memory");
        memcpy(heapbuf, content, clen + 1);
        repl = heapbuf;
      }
    } else {
      char modname[256];
      if (pathbuf[0] == '/') {
        if (strlen(pathbuf) >= sizeof(modname)) die("module path too long");
        strcpy(modname, pathbuf);
      } else {
        int wr = snprintf(modname, sizeof(modname), "%s/%s", srcDir, pathbuf);
        if (wr < 0 || wr >= (int)sizeof(modname)) die("module path too long");
      }
      if (!alreadyIncluded(modname)) {
        if (nIncluded >= 64) die("too many modules");
        strcpy(includedNames[nIncluded++], modname);
        char *content = readWholeFile(modname);
        if (!content) { fprintf(stderr, "%s: module not found or too large: %s\n", curFile, modname); exit(1); }
        repl = content; heapbuf = content;
      }
    }
    size_t preLen = (size_t)(p - expWork);
    size_t postOff = (size_t)(semi + 1 - expWork);
    size_t replLen = strlen(repl);
    size_t workLen = strlen(expWork);
    if (preLen + replLen + (workLen - postOff) + 1 > (size_t)expCap) die("source too large after use expansion");
    memcpy(expOut, expWork, preLen);
    memcpy(expOut + preLen, repl, replLen);
    strcpy(expOut + preLen + replLen, expWork + postOff);
    strcpy(expWork, expOut);
    free(heapbuf);
  }
  size_t len = strlen(expWork);
  char *grown = realloc(src, len + 1);
  if (!grown) die("out of memory");
  src = grown;
  memcpy(src, expWork, len + 1);
  slen = (int)len;
}

static void lex(void) {
  expandUses();
  tokCap = slen + 2;
  toks = malloc(sizeof(Tok) * (size_t)tokCap);
  if (!toks) die("out of memory");
  int i = 0; nt = 0;
  while (i < slen) {
    char c = src[i];
    if (isspace((unsigned char)c)) { i++; continue; }
    if (c == '#') { while (i < slen && src[i] != '\n') i++; continue; }
    if (c == '/' && i + 1 < slen && src[i + 1] == '*') {
      i += 2;
      while (i + 1 < slen && !(src[i] == '*' && src[i + 1] == '/')) i++;
      if (i + 1 < slen) i += 2;
      continue;
    }
    int tokStart = i;
    Tok t; memset(&t, 0, sizeof(t));
    if (isalpha((unsigned char)c) || c == '_' || c == '$') {
      int j = i;
      while (j < slen && (isalnum((unsigned char)src[j]) || src[j] == '_' || src[j] == '$')) j++;
      int len = j - i; if (len > 199) len = 199;
      t.k = TK_ID; memcpy(t.s, src + i, len); i = j;
    } else if (isdigit((unsigned char)c)) {
      long long v = 0; int digits = 0;
      if (c == '0' && i + 1 < slen && (src[i + 1] == 'x' || src[i + 1] == 'X')) {
        i += 2;
        while (i < slen && (isxdigit((unsigned char)src[i]) || src[i] == '_')) {
          if (src[i] != '_') {
            v = v * 16 + (isdigit((unsigned char)src[i]) ? src[i] - '0' : (tolower((unsigned char)src[i]) - 'a' + 10));
            digits = 1;
          }
          i++;
        }
        if (!digits) die("malformed hex literal");
      } else {
        while (i < slen && (isdigit((unsigned char)src[i]) || src[i] == '_')) {
          if (src[i] != '_') v = v * 10 + (src[i] - '0');
          digits = 1;
          i++;
        }
      }
      t.k = TK_NUM; t.n = v;
    } else if (c == '\'') {
      i++;
      long long v = 0;
      if (i < slen && src[i] == '\\') {
        i++;
        if (i >= slen) die("unterminated character literal");
        char e = src[i++];
        if (e == 'n') v = '\n';
        else if (e == 't') v = '\t';
        else if (e == 'r') v = '\r';
        else if (e == '0') v = 0;
        else if (e == 'x') {
          int hd = 0;
          while (i < slen && isxdigit((unsigned char)src[i])) {
            v = v * 16 + (isdigit((unsigned char)src[i]) ? src[i] - '0' : (tolower((unsigned char)src[i]) - 'a' + 10));
            hd = 1; i++;
          }
          if (!hd) die("malformed hex escape");
        } else v = (unsigned char)e;
      } else {
        if (i >= slen) die("unterminated character literal");
        v = (unsigned char)src[i++];
      }
      if (i >= slen || src[i] != '\'') die("unterminated character literal");
      i++;
      t.k = TK_NUM; t.n = v;
    } else if (c == '"') {
      int j = i + 1, len = 0;
      while (j < slen && src[j] != '"') {
        if (src[j] == '\\' && j + 1 < slen) {
          char e = src[j + 1];
          t.s[len++] = e == 'n' ? '\n' : e == 't' ? '\t' : e == 'r' ? '\r' : e;
          j += 2;
        } else {
          if (len < 199) t.s[len++] = src[j];
          j++;
        }
      }
      if (j < slen) j++;
      t.k = TK_STR; i = j;
    } else {
      t.k = TK_SYM; t.s[0] = c; i++;
      if (c == '-' && i < slen && src[i] == '>') { t.s[1] = '>'; i++; }
      if (c == '=' && i < slen && src[i] == '>') { t.s[1] = '>'; i++; }
      if (c == '.' && i < slen && src[i] == '.') { t.s[1] = '.'; i++; }
      if ((c == '=' || c == '!' || c == '<' || c == '>') && i < slen && src[i] == '=') { t.s[1] = '='; i++; }
      if ((c == '&' || c == '|') && i < slen && src[i] == c) { t.s[1] = c; i++; }
      if ((c == '<' || c == '>') && i < slen && src[i] == c) { t.s[1] = c; i++; }
    }
    if (nt >= tokCap) die("too many tokens");
    t.pos = tokStart;
    toks[nt++] = t;
  }
  Tok e; memset(&e, 0, sizeof(e)); e.k = TK_EOF; e.pos = slen; toks[nt++] = e;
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
    fprintf(stderr, "vm: %s:%d:%d: expected '%s' near '%s'\n", curFile, ln, cl, s, cur()->s);
    exit(1);
  }
}
static void die(const char *s) { fprintf(stderr, "vm: %s\n", s); exit(1); }

typedef enum { N_PROG, N_FUNC, N_BLOCK, N_LET, N_RET, N_IF, N_WHILE, N_FOR,
  N_EXPRSTMT, N_CALL, N_BIN, N_UN, N_NUM, N_STR, N_VAR, N_RANGE,
  N_ASSIGN, N_DO, N_BREAK, N_CONTINUE,
  N_ARRAYLIT, N_INDEX, N_MEMBER, N_ASSIGNIDX,
  N_STRUCTLIT, N_MATCH, N_MATCHARM, N_STATIC, N_ASSIGNFIELD, N_ASSIGNPTR, N_LOOP } NodeKind;

typedef enum {
  TY_NONE = 0, TY_INT, TY_FLOAT, TY_STR, TY_VOID,
  TY_ARRAY, TY_PTR, TY_RECORD, TY_ENUM, TY_ANY
} TyKind;
typedef struct Type Type;
struct Type {
  TyKind kind;
  char name[64];
  Type *elem;
};

typedef struct Node Node;
struct Node {
  NodeKind k;
  char s[200];
  long long n;
  Node *a, *b, *c;
  Node **kids;
  int nkids;
  int kcap;
  Type *type;
  int pos;
};

static Node *newnode(NodeKind k) {
  Node *p = calloc(1, sizeof(Node)); p->k = k;
  p->pos = tp > 0 ? toks[tp - 1].pos : 0;
  return p;
}
static void addkid(Node *p, Node *k) {
  if (p->nkids >= p->kcap) {
    int nc = p->kcap ? p->kcap * 2 : 8;
    Node **nk = realloc(p->kids, sizeof(Node *) * (size_t)nc);
    if (!nk) die("out of memory");
    p->kids = nk; p->kcap = nc;
  }
  p->kids[p->nkids++] = k;
}

static Node *expr(void);

static Node *primary(void);
static Node *primaryAtom(void) {
  Tok *t = cur();
  if (t->k == TK_NUM) { tp++; Node *p = newnode(N_NUM); p->n = t->n; return p; }
  if (t->k == TK_STR) { tp++; Node *p = newnode(N_STR); strcpy(p->s, t->s); return p; }
  if (eat("(")) { Node *p = expr(); expect(")"); return p; }
  if (eat("-")) { Node *p = newnode(N_UN); strcpy(p->s, "-"); p->a = primary(); return p; }
  if (eat("*")) { Node *p = newnode(N_UN); strcpy(p->s, "*"); p->a = primary(); return p; }
  if (eat("&")) { Node *p = newnode(N_UN); strcpy(p->s, "&"); p->a = primary(); return p; }
  if (eat("not")) { Node *p = newnode(N_UN); strcpy(p->s, "not"); p->a = primary(); return p; }
  if (eat("~")) { Node *p = newnode(N_UN); strcpy(p->s, "~"); p->a = primary(); return p; }
  if (eat("[")) {
    Node *p = newnode(N_ARRAYLIT);
    while (!at("]") && cur()->k != TK_EOF) {
      addkid(p, expr());
      if (!eat(",")) break;
    }
    expect("]");
    return p;
  }
  if (t->k == TK_ID) {
    tp++;
    if (isupper((unsigned char)t->s[0]) && at("{")) {
      Node *p = newnode(N_STRUCTLIT);
      strcpy(p->s, t->s);
      tp++;
      while (!at("}") && cur()->k != TK_EOF) {
        Node *fi = newnode(N_VAR); strcpy(fi->s, cur()->s); tp++;
        expect(":");
        fi->a = expr();
        addkid(p, fi);
        if (!eat(",")) break;
      }
      expect("}");
      return p;
    }
    if (at("(")) {
      tp++;
      Node *p = newnode(N_CALL); strcpy(p->s, t->s);
      while (!at(")") && cur()->k != TK_EOF) {
        addkid(p, expr());
        if (!eat(",")) break;
      }
      expect(")");
      return p;
    }
    Node *p = newnode(N_VAR); strcpy(p->s, t->s); return p;
  }
  { int ln, cl; tokLineCol(cur()->pos, &ln, &cl);
    fprintf(stderr, "vm: %s:%d:%d: bad expression near '%s'\n", curFile, ln, cl, cur()->s); exit(1); }
  return NULL;
}

static Node *primary(void) {
  Node *e = primaryAtom();
  for (;;) {
    if (at("(") && e->k == N_MEMBER) {
      tp++;
      Node *call = newnode(N_CALL);
      strcpy(call->s, e->s);
      call->a = e;
      while (!at(")") && cur()->k != TK_EOF) {
        addkid(call, expr());
        if (!eat(",")) break;
      }
      expect(")");
      e = call;
      continue;
    }
    if (at("[")) {
      tp++;
      Node *idx = expr();
      expect("]");
      Node *p = newnode(N_INDEX);
      p->a = e; p->b = idx; e = p;
      continue;
    }
    if (cur()->k == TK_SYM && !strcmp(cur()->s, ".")) {
      tp++;
      if (cur()->k != TK_ID) die("expected member name after '.'");
      Node *p = newnode(N_MEMBER);
      strcpy(p->s, cur()->s); tp++;
      p->a = e; e = p;
      continue;
    }
    break;
  }
  return e;
}

static int noRange;
static Node *binexpr(int min) {
  Node *l = primary();
  while (1) {
    char op[4]; int prec = 0;
    const char *s = cur()->s;
    if (!strcmp(s, "..")) prec = noRange ? 0 : 1;
    else if (!strcmp(s, "||") || !strcmp(s, "or")) prec = 1;
    else if (!strcmp(s, "&&") || !strcmp(s, "and")) prec = 2;
    else if (!strcmp(s, "==") || !strcmp(s, "!=")) prec = 3;
    else if (!strcmp(s, "<") || !strcmp(s, "<=") || !strcmp(s, ">") || !strcmp(s, ">=")) prec = 4;
    else if (!strcmp(s, "+") || !strcmp(s, "-") || !strcmp(s, "&") || !strcmp(s, "|") || !strcmp(s, "^") || !strcmp(s, "<<") || !strcmp(s, ">>")) prec = 5;
    else if (!strcmp(s, "*") || !strcmp(s, "/") || !strcmp(s, "%")) prec = 6;
    if (prec == 0 || prec < min) break;
    strcpy(op, s); tp++;
    if (!strcmp(op, "and")) strcpy(op, "&&");
    if (!strcmp(op, "or")) strcpy(op, "||");
    Node *p = newnode(N_BIN); strcpy(p->s, op); p->a = l; p->b = binexpr(prec + 1); l = p;
  }
  return l;
}
static Node *expr(void) { return binexpr(1); }

static int assignOpAhead(int *advOut) {
  if (tp >= nt) return -1;
  Tok *t1 = &toks[tp];
  if (t1->k == TK_SYM && !strcmp(t1->s, "=")) { *advOut = 1; return 0; }
  if (tp + 1 < nt) {
    Tok *t2 = &toks[tp + 1];
    if (t1->k == TK_SYM && t2->k == TK_SYM && !strcmp(t2->s, "=")) {
      if (!strcmp(t1->s, "+")) { *advOut = 2; return 1; }
      if (!strcmp(t1->s, "-")) { *advOut = 2; return 2; }
      if (!strcmp(t1->s, "*")) { *advOut = 2; return 3; }
      if (!strcmp(t1->s, "/")) { *advOut = 2; return 4; }
      if (!strcmp(t1->s, "%")) { *advOut = 2; return 5; }
      if (!strcmp(t1->s, "&")) { *advOut = 2; return 6; }
      if (!strcmp(t1->s, "|")) { *advOut = 2; return 7; }
      if (!strcmp(t1->s, "^")) { *advOut = 2; return 8; }
    }
  }
  if (tp + 2 < nt) {
    Tok *t2 = &toks[tp + 1];
    Tok *t3 = &toks[tp + 2];
    if (t1->k == TK_SYM && t2->k == TK_SYM && t3->k == TK_SYM && !strcmp(t3->s, "=")) {
      if (!strcmp(t1->s, "<") && !strcmp(t2->s, "<")) { *advOut = 3; return 9; }
      if (!strcmp(t1->s, ">") && !strcmp(t2->s, ">")) { *advOut = 3; return 10; }
    }
  }
  return -1;
}
static Node *tryAssign(void) {
  int save = tp;
  Node *lhs = primary();
  int adv = 0;
  int code = assignOpAhead(&adv);
  int targetOk = lhs->k == N_VAR || lhs->k == N_INDEX || lhs->k == N_MEMBER ||
                   (lhs->k == N_UN && !strcmp(lhs->s, "*"));
  if (code < 0 || !targetOk) { tp = save; return NULL; }
  tp += adv;
  Node *p = newnode(lhs->k == N_VAR ? N_ASSIGN :
                     lhs->k == N_INDEX ? N_ASSIGNIDX :
                     lhs->k == N_MEMBER ? N_ASSIGNFIELD : N_ASSIGNPTR);
  p->n = code;
  p->a = lhs;
  p->b = expr();
  return p;
}

static Type *typeNew(TyKind k) { Type *t = calloc(1, sizeof(Type)); if (!t) die("out of memory"); t->kind = k; return t; }
static TyKind scalarKindOf(const char *n) {
  if (!strcmp(n, "str")) return TY_STR;
  if (!strcmp(n, "void")) return TY_VOID;
  if (!strcmp(n, "f32") || !strcmp(n, "f64")) return TY_FLOAT;
  static const char *ints[] = {"int","uint","u8","u16","u32","u64","u128","usize","i8","i16","i32","i64","i128","isize","bool","byte","char",NULL};
  for (int i = 0; ints[i]; i++) if (!strcmp(n, ints[i])) return TY_INT;
  return TY_NONE;
}
static Type *parseType(void) {
  if (eat("const")) { /* qualifier consumed */ }
  if (at("*")) {
    tp++;
    Type *t = typeNew(TY_PTR);
    if (eat("const")) {}
    t->elem = parseType();
    return t;
  }
  if (at("[")) {
    tp++;
    if (eat("]")) {
      Type *t = typeNew(TY_ARRAY);
      if (eat("const")) {}
      t->elem = parseType();
      return t;
    }
    while (!at("]") && cur()->k != TK_EOF) tp++;
    expect("]");
    if (eat("const")) {}
    Type *t = typeNew(TY_ARRAY);
    t->elem = parseType();
    return t;
  }
  if (eat("any")) {
    Type *t = typeNew(TY_ANY);
    if (cur()->k == TK_ID) tp++;
    return t;
  }
  if (cur()->k == TK_ID) {
    int len = (int)strlen(cur()->s); if (len > 63) len = 63;
    Type *t = typeNew(TY_RECORD);
    if (len) { memcpy(t->name, cur()->s, len); t->name[len] = 0; }
    TyKind sk = scalarKindOf(t->name);
    if (sk != TY_NONE) t->kind = sk;
    tp++;
    return t;
  }
  return typeNew(TY_NONE);
}

static Node *block(void);
static Node *parseIfRest(void) {
  Node *s = newnode(N_IF);
  s->a = expr();
  s->b = block();
  if (eat("else")) {
    if (at("if")) { tp++; s->c = parseIfRest(); }
    else s->c = block();
  }
  return s;
}

static Node *block(void) {
  expect("{");
  Node *p = newnode(N_BLOCK);
  while (!at("}") && cur()->k != TK_EOF) {
    Node *s = NULL;
    if (eat("let")) {
      eat("mut");
      s = newnode(N_LET); strcpy(s->s, cur()->s); tp++;
      if (eat(":")) s->type = parseType();
      expect("="); s->a = expr(); expect(";");
    } else if (eat("return")) {
      s = newnode(N_RET);
      if (!at(";")) s->a = expr();
      expect(";");
    } else if (eat("if")) {
      s = parseIfRest();
    } else if (eat("loop")) {
      s = newnode(N_LOOP);
      s->b = block();
    } else if (eat("while")) {
      s = newnode(N_WHILE); s->a = expr();
      if (eat(":")) {
        expect("(");
        s->c = tryAssign();
        if (!s->c) die("expected assignment in while step");
        expect(")");
      }
      s->b = block();
    } else if (eat("do")) {
      s = newnode(N_DO);
      s->b = block();
      expect("while");
      s->a = expr();
      expect(";");
    } else if (eat("break")) {
      s = newnode(N_BREAK);
      expect(";");
    } else if (eat("continue")) {
      s = newnode(N_CONTINUE);
      expect(";");
    } else if (eat("for")) {
      s = newnode(N_FOR); strcpy(s->s, cur()->s); tp++;
      if (eat(",")) {
        Node *v = newnode(N_VAR); strcpy(v->s, cur()->s); tp++;
        s->c = v;
      }
      expect("in");
      noRange = 1; Node *it = expr(); noRange = 0;
      if (eat("..")) {
        Node *hi = expr();
        Node *r = newnode(N_RANGE); r->a = it; r->b = hi; s->a = r;
      } else s->a = it;
      s->b = block();
    } else if (eat("match")) {
      s = newnode(N_MATCH);
      s->a = expr();
      expect("{");
      while (!at("}") && cur()->k != TK_EOF) {
        Node *arm = newnode(N_MATCHARM);
        if (eat("otherwise")) strcpy(arm->s, "otherwise");
        else if (cur()->k == TK_NUM) { snprintf(arm->s, sizeof(arm->s), "#%lld", cur()->n); arm->n = cur()->n; tp++; }
        else if (cur()->k == TK_ID && (!strcmp(cur()->s, "true") || !strcmp(cur()->s, "false"))) {
          arm->n = !strcmp(cur()->s, "true") ? 1 : 0;
          strcpy(arm->s, arm->n ? "#1" : "#0");
          tp++;
        } else {
          strcpy(arm->s, cur()->s); tp++;
          if (eat("(")) {
            Node *bind = newnode(N_VAR); strcpy(bind->s, cur()->s); tp++;
            arm->a = bind;
            expect(")");
          }
        }
        expect("=>");
        if (at("{")) arm->b = block();
        else { Node *es = newnode(N_EXPRSTMT); es->a = expr(); arm->b = es; }
        addkid(s, arm);
        eat(",");
      }
      expect("}");
    } else {
      Node *as = tryAssign();
      if (as) { s = as; expect(";"); }
      else { s = newnode(N_EXPRSTMT); s->a = expr(); expect(";"); }
    }
    addkid(p, s);
  }
  expect("}");
  return p;
}

static long long evalBinConst(const char *op, long long a, long long b, int *ok) {
  *ok = 1;
  if (!strcmp(op, "+")) return (long long)((unsigned long long)a + (unsigned long long)b);
  if (!strcmp(op, "-")) return (long long)((unsigned long long)a - (unsigned long long)b);
  if (!strcmp(op, "*")) return (long long)((unsigned long long)a * (unsigned long long)b);
  if (!strcmp(op, "/")) { if (!b) { *ok = 0; return 0; } return a / b; }
  if (!strcmp(op, "%")) { if (!b) { *ok = 0; return 0; } return a % b; }
  if (!strcmp(op, "==")) return a == b;
  if (!strcmp(op, "!=")) return a != b;
  if (!strcmp(op, "<")) return a < b;
  if (!strcmp(op, "<=")) return a <= b;
  if (!strcmp(op, ">")) return a > b;
  if (!strcmp(op, ">=")) return a >= b;
  if (!strcmp(op, "&")) return a & b;
  if (!strcmp(op, "|")) return a | b;
  if (!strcmp(op, "^")) return a ^ b;
  if (!strcmp(op, "<<")) return (long long)((unsigned long long)a << (b & 63));
  if (!strcmp(op, ">>")) return a >> (b & 63);
  *ok = 0;
  return 0;
}
static Node *foldExpr(Node *n) {
  if (!n) return n;
  n->a = foldExpr(n->a);
  n->b = foldExpr(n->b);
  n->c = foldExpr(n->c);
  for (int i = 0; i < n->nkids; i++) n->kids[i] = foldExpr(n->kids[i]);
  if (n->k == N_BIN && n->a && n->b && n->a->k == N_NUM && n->b->k == N_NUM &&
      strcmp(n->s, "..") && strcmp(n->s, "&&") && strcmp(n->s, "||")) {
    int ok;
    long long v = evalBinConst(n->s, n->a->n, n->b->n, &ok);
    if (ok) { Node *r = newnode(N_NUM); r->n = v; return r; }
  }
  if (n->k == N_UN && n->a && n->a->k == N_NUM && !strcmp(n->s, "-")) {
    Node *r = newnode(N_NUM); r->n = -n->a->n; return r;
  }
  if (n->k == N_BIN && n->a && n->b && n->b->k == N_NUM) {
    long long v = n->b->n;
    if (((!strcmp(n->s, "+") || !strcmp(n->s, "-") || !strcmp(n->s, "|") ||
          !strcmp(n->s, "<<") || !strcmp(n->s, ">>")) && v == 0) ||
        (!strcmp(n->s, "*") && v == 1) || (!strcmp(n->s, "/") && v == 1) ||
        (!strcmp(n->s, "&") && v == -1)) return n->a;
  }
  if (n->k == N_BIN && n->a && n->b && n->a->k == N_NUM) {
    long long v = n->a->n;
    if (((!strcmp(n->s, "+") || !strcmp(n->s, "|")) && v == 0) ||
        (!strcmp(n->s, "*") && v == 1) || (!strcmp(n->s, "&") && v == -1)) return n->b;
  }
  return n;
}

typedef struct { char *name; char **fields; Type **fieldTypes; int nfields; } TypeInfo;
static TypeInfo typeReg[256];
static int nTypeReg;
typedef struct { char *name; char *owner; int id; int arity; Type **payloadTypes; } TagInfo;
static TagInfo tagReg[512];
static int nTagReg;

static int findTypeIdx(const char *n) {
  for (int i = 0; i < nTypeReg; i++) if (!strcmp(typeReg[i].name, n)) return i;
  return -1;
}
static void regType(const char *name, char **fields, Type **fieldTypes, int nf) {
  if (findTypeIdx(name) >= 0 || nTypeReg >= 256) return;
  TypeInfo *t = &typeReg[nTypeReg++];
  t->name = strdup(name);
  t->nfields = nf;
  t->fields = malloc(sizeof(char *) * (size_t)(nf > 0 ? nf : 1));
  t->fieldTypes = malloc(sizeof(Type *) * (size_t)(nf > 0 ? nf : 1));
  if (!t->fields || !t->fieldTypes) die("out of memory");
  for (int i = 0; i < nf; i++) { t->fields[i] = fields[i]; t->fieldTypes[i] = fieldTypes ? fieldTypes[i] : NULL; }
}
static int findTagIdx(const char *n) {
  for (int i = 0; i < nTagReg; i++) if (!strcmp(tagReg[i].name, n)) return i;
  return -1;
}
static int findTagInType(const char *owner, const char *n) {
  for (int i = 0; i < nTagReg; i++)
    if (!strcmp(tagReg[i].name, n) && !strcmp(tagReg[i].owner, owner)) return i;
  return -1;
}
static void regTag(const char *name, const char *owner, int arity, Type **payloadTypes) {
  if (nTagReg >= 512) die("too many enum variants");
  int id = 0;
  for (int i = 0; i < nTagReg; i++) if (!strcmp(tagReg[i].owner, owner)) id++;
  TagInfo *t = &tagReg[nTagReg++];
  t->name = strdup(name);
  t->owner = strdup(owner);
  t->id = id;
  t->arity = arity;
  t->payloadTypes = malloc(sizeof(Type *) * (size_t)(arity > 0 ? arity : 1));
  if (!t->payloadTypes) die("out of memory");
  for (int i = 0; i < arity; i++) t->payloadTypes[i] = payloadTypes ? payloadTypes[i] : NULL;
}
static void skipBraces(void) {
  expect("{");
  int depth = 1;
  while (cur()->k != TK_EOF && depth > 0) {
    if (at("{")) depth++;
    else if (at("}")) depth--;
    tp++;
  }
}
static Node *parseFuncRest(const char *prefix) {
  Node *f = newnode(N_FUNC);
  char fname[200];
  strcpy(fname, cur()->s); tp++;
  if (prefix) {
    char buf[400];
    snprintf(buf, sizeof(buf), "%s.%s", prefix, fname);
    strcpy(f->s, buf);
  } else strcpy(f->s, fname);
  if (at("[")) { while (!at("]") && cur()->k != TK_EOF) tp++; expect("]"); }
  expect("(");
  while (!at(")") && cur()->k != TK_EOF) {
    Node *par = newnode(N_VAR); strcpy(par->s, cur()->s); tp++;
    if (eat(":")) par->type = parseType();
    addkid(f, par);
    if (!eat(",")) break;
  }
  expect(")");
  if (eat("->")) f->type = parseType();
  if (eat(";")) f->a = NULL;
  else f->a = block();
  return f;
}
static void parseTypeDecl(void) {
  char tname[200];
  strcpy(tname, cur()->s); tp++;
  if (at("[")) { while (!at("]") && cur()->k != TK_EOF) tp++; expect("]"); }
  expect("=");
  if (at("{")) {
    tp++;
    char *fields[64]; Type *ftypes[64]; int nf = 0;
    while (!at("}") && cur()->k != TK_EOF) {
      eat("export");
      char fname[200]; strcpy(fname, cur()->s); tp++;
      expect(":");
      Type *ft = parseType();
      if (nf < 64) { fields[nf] = strdup(fname); ftypes[nf] = ft; nf++; }
      if (!eat(",")) break;
    }
    expect("}");
    eat(";");
    regType(tname, fields, ftypes, nf);
  } else if (eat("enum")) {
    regType(tname, NULL, NULL, 0);
    expect("{");
    while (!at("}") && cur()->k != TK_EOF) {
      char tag[200]; strcpy(tag, cur()->s); tp++;
      int arity = 0;
      Type *ptypes[16];
      if (eat("(")) {
        while (!at(")") && cur()->k != TK_EOF) {
          tp++;
          expect(":");
          Type *pt = parseType();
          if (arity < 16) ptypes[arity] = pt;
          arity++;
          if (!eat(",")) break;
        }
        expect(")");
      }
      regTag(tag, tname, arity, ptypes);
      if (!eat(",")) break;
    }
    expect("}");
    eat(";");
  } else {
    while (!at(";") && cur()->k != TK_EOF) tp++;
    eat(";");
    regType(tname, NULL, NULL, 0);
  }
}
static void parseClassDecl(Node *prog) {
  tp++;
  char cname[200]; strcpy(cname, cur()->s); tp++;
  expect("{");
  char *fields[64]; Type *ftypes[64]; int nf = 0;
  while (!at("}") && cur()->k != TK_EOF) {
    if (at("func")) { tp++; addkid(prog, parseFuncRest(cname)); continue; }
    eat("export");
    char fname[200]; strcpy(fname, cur()->s); tp++;
    expect(":");
    Type *ft = parseType();
    if (nf < 64) { fields[nf] = strdup(fname); ftypes[nf] = ft; nf++; }
    eat(";"); eat(",");
  }
  expect("}");
  eat(";");
  regType(cname, fields, ftypes, nf);
}
static void parseImplDecl(Node *prog) {
  tp++;
  char owner[200]; strcpy(owner, cur()->s); tp++;
  if (eat("for")) { strcpy(owner, cur()->s); tp++; }
  expect("{");
  while (!at("}") && cur()->k != TK_EOF) {
    if (!eat("func")) die("expected func in impl block");
    addkid(prog, parseFuncRest(owner));
  }
  expect("}");
  eat(";");
}
static void parseStaticDecl(Node *prog) {
  tp++;
  eat("mut");
  Node *st = newnode(N_STATIC);
  strcpy(st->s, cur()->s); tp++;
  if (eat(":")) st->type = parseType();
  expect("=");
  st->a = expr();
  expect(";");
  addkid(prog, st);
}

static Node *program(void) {
  Node *p = newnode(N_PROG);
  while (cur()->k != TK_EOF) {
    int save = tp;
    eat("export"); eat("extern");
    if (at("use")) { while (!at(";") && cur()->k != TK_EOF) tp++; eat(";"); continue; }
    if (at("type")) { tp++; parseTypeDecl(); continue; }
    if (at("class")) { parseClassDecl(p); continue; }
    if (at("impl")) { parseImplDecl(p); continue; }
    if (at("interface")) {
      tp++;
      if (cur()->k == TK_ID) tp++;
      if (at("{")) skipBraces();
      eat(";");
      continue;
    }
    if (at("errors")) { while (!at(";") && cur()->k != TK_EOF) tp++; eat(";"); continue; }
    if (at("static")) { parseStaticDecl(p); continue; }
    if (eat("func")) { addkid(p, parseFuncRest(NULL)); continue; }
    tp = save; tp++;
  }
  foldExpr(p);
  return p;
}

/* ---- strong type checker ------------------------------------------------ */

typedef struct { const char *name; Type *ty; } CB;
#define TCHK_SCOPE 64
static CB *tscope[TCHK_SCOPE];
static int tscopeCap[TCHK_SCOPE];
static int tscopeN[TCHK_SCOPE];
static int tdepth;

typedef struct { Type **params; int nparams; Type *ret; } CSig;
typedef struct { char *name; CSig sig; } CFunc;
static CFunc tfuncs[1024];
static int ntfuncs;
typedef struct { char *name; Type *ty; } CGlob;
static CGlob tglobs[256];
static int ntglobs;

static int nTypeErr;
static Type *curRetType;

static void pushScope(void) {
  if (tdepth >= TCHK_SCOPE) return;
  tscopeN[tdepth] = 0;
  if (!tscope[tdepth]) {
    tscope[tdepth] = malloc(sizeof(CB) * 32);
    tscopeCap[tdepth] = tscope[tdepth] ? 32 : 0;
  }
  tdepth++;
}
static void popScope(void) { if (tdepth > 0) tdepth--; }
static void bindVar(const char *name, Type *ty) {
  if (tdepth <= 0) return;
  CB *sc = tscope[tdepth - 1];
  if (!sc) return;
  if (tscopeN[tdepth - 1] >= tscopeCap[tdepth - 1]) {
    int nc = tscopeCap[tdepth - 1] * 2;
    CB *ns = realloc(sc, sizeof(CB) * (size_t)nc);
    if (!ns) return;
    tscope[tdepth - 1] = ns; tscopeCap[tdepth - 1] = nc; sc = ns;
  }
  sc[tscopeN[tdepth - 1]].name = name;
  sc[tscopeN[tdepth - 1]].ty = ty;
  tscopeN[tdepth - 1]++;
}
static Type *lookupVar(const char *name) {
  for (int i = tdepth - 1; i >= 0; i--)
    for (int j = 0; j < tscopeN[i]; j++)
      if (tscope[i] && !strcmp(tscope[i][j].name, name)) return tscope[i][j].ty;
  for (int i = 0; i < ntglobs; i++) if (!strcmp(tglobs[i].name, name)) return tglobs[i].ty;
  return NULL;
}
static Type *lookupFuncRet(const char *name, int *nparams, Type ***params, int *found) {
  for (int i = 0; i < ntfuncs; i++) if (!strcmp(tfuncs[i].name, name)) {
    if (nparams) *nparams = tfuncs[i].sig.nparams;
    if (params) *params = tfuncs[i].sig.params;
    if (found) *found = 1;
    return tfuncs[i].sig.ret;
  }
  if (found) *found = 0;
  return NULL;
}

static int tyIsDyn(Type *t) { return !t || t->kind == TY_NONE || t->kind == TY_ANY; }
static int tyIsInt(Type *t) { return t && t->kind == TY_INT; }
static int tyIsFloat(Type *t) { return t && t->kind == TY_FLOAT; }
static int tyIsStr(Type *t) { return t && t->kind == TY_STR; }
static int tyIsNumeric(Type *t) { return tyIsInt(t) || tyIsFloat(t); }
static TyKind resolveKind(Type *t) {
  if (!t) return TY_NONE;
  if (t->kind == TY_RECORD) {
    for (int i = 0; i < nTagReg; i++) if (!strcmp(tagReg[i].owner, t->name)) return TY_ENUM;
    if (findTypeIdx(t->name) >= 0) return TY_RECORD;
    return TY_NONE;
  }
  return t->kind;
}
static const char *tyName(Type *t) {
  if (!t) return "unknown";
  if (t->name[0]) return t->name;
  switch (t->kind) {
    case TY_INT: return "int"; case TY_FLOAT: return "float"; case TY_STR: return "str";
    case TY_VOID: return "void"; case TY_ARRAY: return "array"; case TY_PTR: return "pointer";
    case TY_RECORD: case TY_ENUM: return "record"; case TY_ANY: return "any";
    default: return "unknown";
  }
}
static int tyAssignable(Type *dst, Type *src, Node *srcNode) {
  if (tyIsDyn(dst) || tyIsDyn(src)) return 1;
  TyKind dk = resolveKind(dst), sk = resolveKind(src);
  if (dk == sk) {
    if (dk == TY_ARRAY || dk == TY_PTR) {
      if (tyIsDyn(dst->elem) || tyIsDyn(src->elem)) return 1;
      return tyAssignable(dst->elem, src->elem, srcNode);
    }
    if (dk == TY_RECORD || dk == TY_ENUM) return !strcmp(dst->name, src->name);
    return 1;
  }
  if (dk == TY_ARRAY && sk == TY_STR) return tyIsDyn(dst->elem) || tyIsInt(dst->elem);
  if (dk == TY_STR && sk == TY_ARRAY) return tyIsDyn(src->elem) || tyIsInt(src->elem);
  if (dk == TY_PTR && sk == TY_STR) return tyIsDyn(dst->elem) || tyIsInt(dst->elem);
  if (dk == TY_PTR && sk == TY_ARRAY && (tyIsDyn(dst->elem) || tyIsInt(dst->elem))) return 1;
  if (dk == TY_ARRAY && sk == TY_PTR && (tyIsDyn(src->elem) || tyIsInt(src->elem))) return 1;
  if (dk == TY_PTR && sk == TY_RECORD && dst->elem &&
      (resolveKind(dst->elem) == TY_RECORD || resolveKind(dst->elem) == TY_ENUM) &&
      dst->elem->name[0] && src->name[0] && !strcmp(dst->elem->name, src->name)) return 1;
  if (dk == TY_PTR && sk == TY_INT && srcNode && srcNode->k == N_NUM && srcNode->n == 0) return 1;
  return 0;
}
static void typeErr(Node *n, const char *msg) {
  nTypeErr++;
  int ln, cl;
  if (n) tokLineCol(n->pos, &ln, &cl); else { ln = 1; cl = 1; }
  fprintf(stderr, "%s:%d:%d: type error: %s\n", curFile, ln, cl, msg);
}
static void typeErr2(Node *n, const char *what, Type *got, const char *want) {
  nTypeErr++;
  int ln, cl;
  if (n) tokLineCol(n->pos, &ln, &cl); else { ln = 1; cl = 1; }
  fprintf(stderr, "%s:%d:%d: type error: %s has type %s, %s required\n", curFile, ln, cl, what, tyName(got), want);
}

static Type *checkExpr(Node *n);
static void checkStmt(Node *n);

static Type *enumTypeOf(const char *owner) {
  Type *et = typeNew(TY_ENUM);
  int ol = (int)strlen(owner); if (ol > 63) ol = 63;
  if (ol) { memcpy(et->name, owner, ol); et->name[ol] = 0; }
  return et;
}
static Type *namedType(TyKind k, const char *nm) {
  Type *t = typeNew(k);
  int ol = (int)strlen(nm); if (ol > 63) ol = 63;
  if (ol) { memcpy(t->name, nm, ol); t->name[ol] = 0; }
  return t;
}
static void checkArgsAgainst(Node *n, Type **pars, int npar, int offset) {
  for (int i = 0; i < n->nkids; i++) {
    Type *at = checkExpr(n->kids[i]);
    int pi = i + offset;
    if (pars && pi >= 0 && pi < npar && !tyIsDyn(pars[pi]) && !tyAssignable(pars[pi], at, n->kids[i]))
      typeErr2(n->kids[i], "argument", at, tyName(pars[pi]));
  }
}
static Type *checkCall(Node *n) {
  const char *nm = n->s;
  if (nm[0] == '$') return typeNew(TY_NONE);
  if (n->a && n->a->k == N_MEMBER && n->a->a) {
    Node *recv = n->a->a;
    const char *owner = (recv->k == N_VAR) ? recv->s : NULL;
    const char *mname = n->a->s;
    if (owner) {
      int tg = findTagInType(owner, mname);
      if (tg >= 0) {
        if (tagReg[tg].arity != n->nkids) {
          char buf[160];
          snprintf(buf, sizeof(buf), "enum %s.%s expects %d payload(s), got %d", owner, mname, tagReg[tg].arity, n->nkids);
          typeErr(n, buf);
        }
        for (int i = 0; i < n->nkids; i++) {
          Type *at = checkExpr(n->kids[i]);
          if (tagReg[tg].payloadTypes && i < tagReg[tg].arity &&
              !tyIsDyn(tagReg[tg].payloadTypes[i]) && !tyAssignable(tagReg[tg].payloadTypes[i], at, n->kids[i]))
            typeErr2(n->kids[i], "payload", at, tyName(tagReg[tg].payloadTypes[i]));
        }
        return enumTypeOf(owner);
      }
    }
    Type *rt = checkExpr(recv);
    const char *rname = (resolveKind(rt) == TY_RECORD) ? rt->name : owner;
    char full[400];
    if (resolveKind(rt) == TY_RECORD) snprintf(full, sizeof(full), "%s.%s", rt->name, mname);
    else snprintf(full, sizeof(full), "%s", mname);
    int npar = 0, found = 0; Type **pars = NULL;
    Type *ret = lookupFuncRet(full, &npar, &pars, &found);
    if (!found) {
      for (int i = 0; i < n->nkids; i++) checkExpr(n->kids[i]);
      return typeNew(TY_NONE);
    }
    int hasSelf = 0;
    if (npar > 0 && pars && pars[0] && (pars[0]->kind == TY_PTR || pars[0]->kind == TY_RECORD)) {
      Type *p0 = pars[0];
      const char *en = (p0->kind == TY_PTR && p0->elem) ? p0->elem->name : p0->name;
      if (en[0] && rname && !strcmp(en, rname)) hasSelf = 1;
    }
    int want = hasSelf ? npar - 1 : npar;
    if (n->nkids != want) {
      char buf[160];
      snprintf(buf, sizeof(buf), "method %s expects %d argument(s), got %d", mname, want, n->nkids);
      typeErr(n, buf);
    }
    checkArgsAgainst(n, pars, npar, hasSelf ? 1 : 0);
    return ret ? ret : typeNew(TY_NONE);
  }
  int npar = 0, found = 0; Type **pars = NULL;
  Type *ret = lookupFuncRet(nm, &npar, &pars, &found);
  if (!found) {
    int tg = findTagIdx(nm);
    if (tg >= 0) {
      if (tagReg[tg].arity != n->nkids) {
        char buf[160];
        snprintf(buf, sizeof(buf), "enum variant %s expects %d payload(s), got %d", nm, tagReg[tg].arity, n->nkids);
        typeErr(n, buf);
      }
      for (int i = 0; i < n->nkids; i++) {
        Type *at = checkExpr(n->kids[i]);
        if (tagReg[tg].payloadTypes && i < tagReg[tg].arity &&
            !tyIsDyn(tagReg[tg].payloadTypes[i]) && !tyAssignable(tagReg[tg].payloadTypes[i], at, n->kids[i]))
          typeErr2(n->kids[i], "payload", at, tyName(tagReg[tg].payloadTypes[i]));
      }
      return enumTypeOf(tagReg[tg].owner);
    }
    for (int i = 0; i < n->nkids; i++) checkExpr(n->kids[i]);
    return typeNew(TY_NONE);
  }
  if (n->nkids != npar) {
    char buf[160];
    snprintf(buf, sizeof(buf), "function %s expects %d argument(s), got %d", nm, npar, n->nkids);
    typeErr(n, buf);
  }
  checkArgsAgainst(n, pars, npar, 0);
  return ret ? ret : typeNew(TY_NONE);
}

static Type *checkExpr(Node *n) {
  if (!n) return typeNew(TY_NONE);
  switch (n->k) {
    case N_NUM: { Type *t = typeNew(TY_INT); memcpy(t->name, "int", 4); return t; }
    case N_STR: { Type *t = typeNew(TY_STR); memcpy(t->name, "str", 4); return t; }
    case N_VAR: {
      if (!strcmp(n->s, "true") || !strcmp(n->s, "false")) { Type *t = typeNew(TY_INT); memcpy(t->name, "bool", 5); return t; }
      Type *v = lookupVar(n->s);
      if (v) return v;
      int tg = findTagIdx(n->s);
      if (tg >= 0) {
        Type *et = typeNew(TY_ENUM);
        int ol = (int)strlen(tagReg[tg].owner); if (ol > 63) ol = 63;
        memcpy(et->name, tagReg[tg].owner, ol); et->name[ol] = 0;
        return et;
      }
      if (findTypeIdx(n->s) >= 0) return namedType(TY_RECORD, n->s);
      for (int gi = 0; gi < nTagReg; gi++) if (!strcmp(tagReg[gi].owner, n->s)) return enumTypeOf(n->s);
      { char buf[220]; snprintf(buf, sizeof(buf), "undefined value '%s'", n->s); typeErr(n, buf); }
      return typeNew(TY_NONE);
    }
    case N_BIN: {
      const char *op = n->s;
      Type *l = checkExpr(n->a), *r = checkExpr(n->b);
      if (!strcmp(op, "&&") || !strcmp(op, "||")) {
        if (!tyIsDyn(l) && !tyIsInt(l) && !tyIsFloat(l)) typeErr2(n->a, "operand", l, "int");
        if (!tyIsDyn(r) && !tyIsInt(r) && !tyIsFloat(r)) typeErr2(n->b, "operand", r, "int");
        Type *t = typeNew(TY_INT); memcpy(t->name, "bool", 5); return t;
      }
      if (!strcmp(op, "==") || !strcmp(op, "!=") || !strcmp(op, "<") || !strcmp(op, "<=") || !strcmp(op, ">") || !strcmp(op, ">=")) {
        TyKind lk = resolveKind(l), rk = resolveKind(r);
        int ok = tyIsDyn(l) || tyIsDyn(r) || lk == rk || (tyIsNumeric(l) && tyIsNumeric(r));
        if (!ok) { char buf[120]; snprintf(buf, sizeof(buf), "cannot compare %s with %s", tyName(l), tyName(r)); typeErr(n, buf); }
        Type *t = typeNew(TY_INT); memcpy(t->name, "bool", 5); return t;
      }
      if (!strcmp(op, "+") && tyIsStr(l) && tyIsStr(r)) { Type *t = typeNew(TY_STR); memcpy(t->name, "str", 4); return t; }
      if (!strcmp(op, "+") || !strcmp(op, "-")) {
        if ((resolveKind(l) == TY_PTR || resolveKind(l) == TY_ARRAY) && tyIsInt(r)) return l;
        if (tyIsInt(l) && (resolveKind(r) == TY_PTR || resolveKind(r) == TY_ARRAY)) return r;
      }
      if (!tyIsDyn(l) && !tyIsNumeric(l)) typeErr2(n->a, "operand", l, "number");
      if (!tyIsDyn(r) && !tyIsNumeric(r)) typeErr2(n->b, "operand", r, "number");
      Type *t = typeNew((tyIsFloat(l) || tyIsFloat(r)) ? TY_FLOAT : TY_INT);
      return t;
    }
    case N_UN: {
      Type *v = checkExpr(n->a);
      if (!strcmp(n->s, "*")) {
        if (resolveKind(v) == TY_PTR) return v->elem ? v->elem : typeNew(TY_NONE);
        if (!tyIsDyn(v)) typeErr2(n->a, "operand", v, "pointer");
        return typeNew(TY_NONE);
      }
      if (!strcmp(n->s, "&")) { Type *t = typeNew(TY_PTR); t->elem = v; return t; }
      if (!strcmp(n->s, "~")) {
        if (!tyIsDyn(v) && !tyIsInt(v)) typeErr2(n->a, "operand", v, "int");
        return v ? v : typeNew(TY_INT);
      }
      if (!strcmp(n->s, "not")) {
        if (!tyIsDyn(v) && !tyIsInt(v)) typeErr2(n->a, "operand", v, "int");
        Type *bt = typeNew(TY_INT); memcpy(bt->name, "bool", 5); return bt;
      }
      if (!tyIsDyn(v) && !tyIsNumeric(v))
        typeErr2(n->a, "operand", v, "number");
      return v ? v : typeNew(TY_NONE);
    }
    case N_CALL: return checkCall(n);
    case N_MEMBER: {
      Type *base = checkExpr(n->a);
      if (!strcmp(n->s, "len")) {
        TyKind bk = resolveKind(base);
        if (bk == TY_ARRAY || bk == TY_STR || bk == TY_PTR || tyIsDyn(base)) { Type *t = typeNew(TY_INT); memcpy(t->name, "int", 4); return t; }
        typeErr2(n->a, "operand", base, "array, string, or pointer");
        return typeNew(TY_INT);
      }
      if (resolveKind(base) == TY_PTR && base->elem) base = base->elem;
      if (resolveKind(base) == TY_ENUM) { typeErr2(n->a, "operand", base, "record (enums have no fields)"); return typeNew(TY_NONE); }
      if (resolveKind(base) != TY_RECORD) {
        if (!tyIsDyn(base)) typeErr2(n->a, "operand", base, "record");
        return typeNew(TY_NONE);
      }
      int ti = findTypeIdx(base->name);
      if (ti >= 0) {
        for (int i = 0; i < typeReg[ti].nfields; i++)
          if (!strcmp(typeReg[ti].fields[i], n->s))
            return typeReg[ti].fieldTypes[i] ? typeReg[ti].fieldTypes[i] : typeNew(TY_NONE);
        typeErr(n, "unknown field");
      }
      return typeNew(TY_NONE);
    }
    case N_INDEX: {
      Type *base = checkExpr(n->a);
      if (n->b && n->b->k == N_BIN && !strcmp(n->b->s, "..")) {
        Type *lo = checkExpr(n->b->a), *hi = checkExpr(n->b->b);
        if (!tyIsDyn(lo) && !tyIsInt(lo)) typeErr2(n->b->a, "slice bound", lo, "int");
        if (!tyIsDyn(hi) && !tyIsInt(hi)) typeErr2(n->b->b, "slice bound", hi, "int");
        TyKind bk = resolveKind(base);
        if (bk == TY_STR) { Type *t = typeNew(TY_STR); memcpy(t->name, "str", 4); return t; }
        if (bk == TY_ARRAY || bk == TY_PTR || tyIsDyn(base)) {
          Type *t = typeNew(TY_ARRAY);
          t->elem = (bk == TY_ARRAY || bk == TY_PTR) && base->elem ? base->elem : typeNew(TY_NONE);
          return t;
        }
        typeErr2(n->a, "operand", base, "array or string");
        return typeNew(TY_NONE);
      }
      Type *idx = checkExpr(n->b);
      if (!tyIsDyn(idx) && !tyIsInt(idx)) typeErr2(n->b, "index", idx, "int");
      TyKind bk = resolveKind(base);
      if (bk == TY_ARRAY) return base->elem ? base->elem : typeNew(TY_NONE);
      if (bk == TY_STR) { Type *t = typeNew(TY_INT); memcpy(t->name, "byte", 5); return t; }
      if (bk == TY_PTR) return base->elem ? base->elem : typeNew(TY_NONE);
      if (!tyIsDyn(base)) typeErr2(n->a, "operand", base, "array, string, or pointer");
      return typeNew(TY_NONE);
    }
    case N_ARRAYLIT: {
      Type *et = NULL;
      for (int i = 0; i < n->nkids; i++) {
        Type *kt = checkExpr(n->kids[i]);
        if (!et) et = kt;
        else if (!tyIsDyn(et) && !tyIsDyn(kt) && resolveKind(et) != resolveKind(kt))
          typeErr2(n->kids[i], "element", kt, tyName(et));
      }
      Type *t = typeNew(TY_ARRAY);
      t->elem = et ? et : typeNew(TY_NONE);
      return t;
    }
    case N_STRUCTLIT: {
      int ti = findTypeIdx(n->s);
      if (ti < 0) {
        for (int i = 0; i < nTagReg; i++) if (!strcmp(tagReg[i].owner, n->s)) { typeErr(n, "cannot use struct literal on enum"); return typeNew(TY_NONE); }
        typeErr(n, "unknown type");
        return typeNew(TY_NONE);
      }
      for (int i = 0; i < n->nkids; i++) {
        Node *fi = n->kids[i];
        Type *vt = checkExpr(fi->a);
        int found = 0;
        for (int j = 0; j < typeReg[ti].nfields; j++) {
          if (!strcmp(typeReg[ti].fields[j], fi->s)) {
            found = 1;
            if (!tyIsDyn(typeReg[ti].fieldTypes[j]) && !tyAssignable(typeReg[ti].fieldTypes[j], vt, fi->a))
              typeErr2(fi->a, "field", vt, tyName(typeReg[ti].fieldTypes[j]));
            break;
          }
        }
        if (!found) typeErr(fi, "unknown field");
      }
      Type *t = typeNew(TY_RECORD);
      int ol = (int)strlen(n->s); if (ol > 63) ol = 63;
      memcpy(t->name, n->s, ol); t->name[ol] = 0;
      return t;
    }
    case N_RANGE: {
      Type *lo = checkExpr(n->a), *hi = checkExpr(n->b);
      if (!tyIsDyn(lo) && !tyIsInt(lo)) typeErr2(n->a, "range bound", lo, "int");
      if (!tyIsDyn(hi) && !tyIsInt(hi)) typeErr2(n->b, "range bound", hi, "int");
      return typeNew(TY_NONE);
    }
    case N_EXPRSTMT: return checkExpr(n->a);
    default:
      if (n->a) checkExpr(n->a);
      for (int i = 0; i < n->nkids; i++) checkExpr(n->kids[i]);
      return typeNew(TY_NONE);
  }
}

static void checkStmt(Node *n) {
  if (!n) return;
  switch (n->k) {
    case N_BLOCK: {
      pushScope();
      for (int i = 0; i < n->nkids; i++) checkStmt(n->kids[i]);
      popScope();
      return;
    }
    case N_LET: {
      Type *vt = checkExpr(n->a);
      if (n->type && !tyAssignable(n->type, vt, n->a))
        typeErr2(n->a, "initializer", vt, tyName(n->type));
      bindVar(n->s, n->type ? n->type : vt);
      return;
    }
    case N_STATIC: return;
    case N_RET: {
      if (n->a) {
        Type *vt = checkExpr(n->a);
        if (curRetType && !tyIsDyn(curRetType) && !tyAssignable(curRetType, vt, n->a))
          typeErr2(n->a, "return value", vt, tyName(curRetType));
      }
      return;
    }
    case N_IF: {
      Type *c = checkExpr(n->a);
      if (!tyIsDyn(c) && !tyIsInt(c) && !tyIsFloat(c)) typeErr2(n->a, "condition", c, "int");
      checkStmt(n->b);
      if (n->c) checkStmt(n->c);
      return;
    }
    case N_LOOP: {
      checkStmt(n->b);
      return;
    }
    case N_WHILE: {
      Type *c = checkExpr(n->a);
      if (!tyIsDyn(c) && !tyIsInt(c) && !tyIsFloat(c)) typeErr2(n->a, "condition", c, "int");
      checkStmt(n->b);
      if (n->c) checkStmt(n->c);
      return;
    }
    case N_DO: {
      checkStmt(n->b);
      Type *c = checkExpr(n->a);
      if (!tyIsDyn(c) && !tyIsInt(c) && !tyIsFloat(c)) typeErr2(n->a, "condition", c, "int");
      return;
    }
    case N_FOR: {
      Type *it = checkExpr(n->a);
      pushScope();
      if (n->a && n->a->k == N_RANGE) {
        bindVar(n->s, typeNew(TY_INT));
        if (n->c) bindVar(n->c->s, typeNew(TY_INT));
      } else {
        TyKind ik = resolveKind(it);
        Type *elem = (ik == TY_ARRAY && it->elem) ? it->elem : (ik == TY_STR ? typeNew(TY_INT) : typeNew(TY_NONE));
        if (n->c) { bindVar(n->s, typeNew(TY_INT)); bindVar(n->c->s, elem); }
        else bindVar(n->s, elem);
      }
      checkStmt(n->b);
      popScope();
      return;
    }
    case N_EXPRSTMT: checkExpr(n->a); return;
    case N_ASSIGN: {
      Type *rt = checkExpr(n->b);
      Node *lhs = n->a;
      Type *lt = NULL;
      if (lhs->k == N_VAR) lt = lookupVar(lhs->s);
      else lt = checkExpr(lhs);
      if (lt && !tyIsDyn(lt) && !tyAssignable(lt, rt, n->b))
        typeErr2(n->b, "assigned value", rt, tyName(lt));
      return;
    }
    case N_ASSIGNIDX: {
      Type *base = checkExpr(n->a->a);
      Type *idx = checkExpr(n->a->b);
      Type *vt = checkExpr(n->b);
      if (!tyIsDyn(idx) && !tyIsInt(idx)) typeErr2(n->a->b, "index", idx, "int");
      if (resolveKind(base) == TY_ARRAY && base->elem) {
        if (!tyIsDyn(base->elem) && !tyAssignable(base->elem, vt, n->b))
          typeErr2(n->b, "assigned value", vt, tyName(base->elem));
      } else if (resolveKind(base) == TY_STR) {
        if (!tyIsDyn(vt) && !tyIsInt(vt)) typeErr2(n->b, "assigned value", vt, "int");
      }
      return;
    }
    case N_ASSIGNFIELD: {
      Type *base = checkExpr(n->a->a);
      Type *vt = checkExpr(n->b);
      if (resolveKind(base) == TY_PTR && base->elem) base = base->elem;
      if (resolveKind(base) == TY_RECORD) {
        int ti = findTypeIdx(base->name);
        if (ti >= 0) for (int i = 0; i < typeReg[ti].nfields; i++)
          if (!strcmp(typeReg[ti].fields[i], n->a->s)) {
            if (!tyIsDyn(typeReg[ti].fieldTypes[i]) && !tyAssignable(typeReg[ti].fieldTypes[i], vt, n->b))
              typeErr2(n->b, "assigned value", vt, tyName(typeReg[ti].fieldTypes[i]));
            break;
          }
      }
      return;
    }
    case N_ASSIGNPTR: {
      Type *ptr = checkExpr(n->a->a);
      Type *vt = checkExpr(n->b);
      if (resolveKind(ptr) == TY_PTR && ptr->elem) {
        if (!tyIsDyn(ptr->elem) && !tyAssignable(ptr->elem, vt, n->b))
          typeErr2(n->b, "assigned value", vt, tyName(ptr->elem));
      }
      return;
    }
    case N_MATCH: {
      Type *subj = checkExpr(n->a);
      TyKind sk = resolveKind(subj);
      for (int i = 0; i < n->nkids; i++) {
        Node *arm = n->kids[i];
        if (strcmp(arm->s, "otherwise")) {
          if (arm->s[0] == '#' || !strcmp(arm->s, "#1") || !strcmp(arm->s, "#0")) {
            if (sk == TY_ENUM) typeErr(arm, "numeric pattern cannot match an enum");
          } else {
            if (sk == TY_ENUM) {
              if (findTagInType(subj->name, arm->s) < 0) {
                char buf[160]; snprintf(buf, sizeof(buf), "unknown enum variant '%s' for %s", arm->s, subj->name);
                typeErr(arm, buf);
              }
            } else if (sk != TY_NONE && sk != TY_INT) {
              typeErr(arm, "pattern requires an enum or integer subject");
            }
          }
        }
        pushScope();
        if (arm->a && sk == TY_ENUM) {
          int tg = findTagInType(subj->name, arm->s);
          Type *pt = (tg >= 0 && tagReg[tg].payloadTypes && tagReg[tg].payloadTypes[0]) ? tagReg[tg].payloadTypes[0] : typeNew(TY_NONE);
          bindVar(arm->a->s, pt);
        }
        checkStmt(arm->b);
        popScope();
      }
      return;
    }
    case N_BREAK: case N_CONTINUE: return;
    default:
      if (n->a) checkExpr(n->a);
      for (int i = 0; i < n->nkids; i++) checkStmt(n->kids[i]);
      return;
  }
}

static void buildFuncTable(Node *prog) {
  for (int i = 0; i < prog->nkids; i++) {
    Node *f = prog->kids[i];
    if (f->k != N_FUNC) continue;
    int slot = -1;
    for (int j = 0; j < ntfuncs; j++) if (!strcmp(tfuncs[j].name, f->s)) slot = j;
    if (slot < 0) { if (ntfuncs >= 1024) continue; slot = ntfuncs++; }
    tfuncs[slot].name = f->s;
    int np = f->nkids;
    tfuncs[slot].sig.nparams = np;
    tfuncs[slot].sig.params = np ? calloc((size_t)np, sizeof(Type *)) : NULL;
    for (int k = 0; k < np; k++) tfuncs[slot].sig.params[k] = f->kids[k]->type;
    tfuncs[slot].sig.ret = f->type;
  }
}
static void buildGlobTable(Node *prog) {
  for (int i = 0; i < prog->nkids; i++) {
    Node *st = prog->kids[i];
    if (st->k != N_STATIC) continue;
    int slot = -1;
    for (int j = 0; j < ntglobs; j++) if (!strcmp(tglobs[j].name, st->s)) slot = j;
    if (slot < 0) { if (ntglobs >= 256) continue; slot = ntglobs++; }
    tglobs[slot].name = st->s;
    tglobs[slot].ty = st->type;
  }
}

static void checkProgram(Node *prog) {
  nTypeErr = 0;
  buildFuncTable(prog);
  buildGlobTable(prog);
  for (int i = 0; i < prog->nkids; i++) {
    Node *st = prog->kids[i];
    if (st->k == N_STATIC) {
      Type *vt = checkExpr(st->a);
      if (st->type && !tyAssignable(st->type, vt, st->a))
        typeErr2(st->a, "static initializer", vt, tyName(st->type));
    }
  }
  for (int i = 0; i < prog->nkids; i++) {
    Node *f = prog->kids[i];
    if (f->k != N_FUNC) continue;
    curRetType = f->type;
    pushScope();
    for (int k = 0; k < f->nkids; k++) bindVar(f->kids[k]->s, f->kids[k]->type);
    if (f->a) checkStmt(f->a);
    popScope();
    curRetType = NULL;
  }
  if (nTypeErr) {
    fprintf(stderr, "%s: %d type error(s)\n", curFile, nTypeErr);
    exit(1);
  }
}

typedef enum { V_INT, V_STR, V_ARR, V_REC, V_ENUM } VKind;
typedef struct { VKind k; long long i; char *s; } Value;
typedef struct { int len; int cap; Value *elems; } VArray;
static Value mkint(long long v) { Value x; x.k = V_INT; x.i = v; x.s = NULL; return x; }
static Value mkstr(const char *s) { Value x; x.k = V_STR; x.i = 0; x.s = strdup(s); return x; }
static Value mkarrOf(VArray *a) { Value x; x.k = V_ARR; x.i = a ? a->len : 0; x.s = (char *)a; return x; }
typedef struct { char *type; int len; int cap; Value *elems; } VRec;
typedef struct { char *type; int tag; int n; Value *vals; } VEnum;
static Value mkrecOf(VRec *r) { Value x; x.k = V_REC; x.i = r ? r->len : 0; x.s = (char *)r; return x; }
static Value mkenumOf(VEnum *e) { Value x; x.k = V_ENUM; x.i = e ? e->tag : 0; x.s = (char *)e; return x; }
static VArray *arrNew(int cap) {
  VArray *a = malloc(sizeof(VArray));
  if (!a) die("out of memory");
  a->len = 0; a->cap = cap > 0 ? cap : 4;
  a->elems = malloc(sizeof(Value) * (size_t)a->cap);
  if (!a->elems) die("out of memory");
  return a;
}
static void arrPush(VArray *a, Value v) {
  if (a->len >= a->cap) {
    a->cap *= 2;
    Value *ne = realloc(a->elems, sizeof(Value) * (size_t)a->cap);
    if (!ne) die("out of memory");
    a->elems = ne;
  }
  a->elems[a->len++] = v;
}

enum {
  OP_PUSH, OP_LOAD, OP_STORE, OP_ADD, OP_SUB, OP_MUL, OP_DIV, OP_MOD,
  OP_EQ, OP_NE, OP_LT, OP_LE, OP_GT, OP_GE, OP_NEG, OP_JMP, OP_JZ,
  OP_CALL, OP_RET, OP_PRINT, OP_PRINTLN, OP_PRINTINT, OP_HALT,
  OP_ITSTART, OP_ITNEXT, OP_PAUSE,
  OP_BAND, OP_BOR, OP_BXOR, OP_SHL, OP_SHR,
  OP_PEEK8, OP_POKE8, OP_PEEK32, OP_POKE32, OP_PEEK64, OP_POKE64,
  OP_ALLOC, OP_COPY, OP_LEN, OP_EXIT, OP_WRITE,
  OP_WADD, OP_WSUB, OP_WMUL, OP_POP,
  OP_ARRLIT, OP_IDXGET, OP_IDXSET, OP_SLICE, OP_DUP, OP_SWAP, OP_ROT3, OP_ITNEXTIDX, OP_ITEND,
  OP_RECLIT, OP_FIELD, OP_FIELDSET, OP_ENUM, OP_TAGEQ, OP_PAYLOAD, OP_CALLM,
  OP_DEREF, OP_DEREFSET, OP_ADDR, OP_ADDRG, OP_ADDRFIELD, OP_ADDRIDX,
  OP_LOADG, OP_STOREG, OP_NOT, OP_BNOT, OP_ARREXTEND,
  OP_LOADJZ,
  OP_JEQC, OP_JNEC, OP_JLTC, OP_JLEC, OP_JGTC, OP_JGEC,
  OP_JEQL, OP_JNEL, OP_JLTL, OP_JLEL, OP_JGTL, OP_JGEL,
  OP_STOREC, OP_LOADIT, OP_LOADITX, OP_BINLOAD, OP_BINCONST
};

typedef struct { int op; int a; int b; int c; } Ins;
typedef struct { Ins *code; int n; int cap; char *params[64]; int nparams; int nlocals; } Func;

static Func funcs[256];
static int nfunc;
static char *names[4096];
static int nnames;
static Value consts[4096];
char *funcnames[256];
static int nconst;

static int nameidx(const char *s) {
  if (nnames >= 4096) die("too many names");
  for (int i = 0; i < nnames; i++) if (!strcmp(names[i], s)) return i;
  names[nnames] = strdup(s); return nnames++;
}
static int constidx(Value v) {
  if (nconst >= 4096) die("too many constants");
  for (int i = 0; i < nconst; i++) {
    if (v.k == V_INT && consts[i].k == V_INT && consts[i].i == v.i) return i;
    if (v.k == V_STR && consts[i].k == V_STR && !strcmp(consts[i].s, v.s)) return i;
  }
  consts[nconst] = v; return nconst++;
}
static void growCode(Func *f) {
  if (f->n < f->cap) return;
  int ncap = f->cap ? f->cap * 2 : 1024;
  Ins *nc = realloc(f->code, sizeof(Ins) * (size_t)ncap);
  if (!nc) die("out of memory");
  f->code = nc; f->cap = ncap;
}
static void emit(Func *f, int op, int a) {
  growCode(f); f->code[f->n].op = op; f->code[f->n].a = a; f->code[f->n].b = 0; f->code[f->n].c = 0; f->n++; }
static void emit2(Func *f, int op, int a, int b) {
  growCode(f); f->code[f->n].op = op; f->code[f->n].a = a; f->code[f->n].b = b; f->code[f->n].c = 0; f->n++; }
static int emitj(Func *f, int op) { emit(f, op, 0); return f->n - 1; }
static void patch(Func *f, int at, int to) { f->code[at].a = to; }

static void gencode(Func *f, Node *n);

static char *gNames[256];
static int nGNAMES;
static Value globalsArr[256];
static char *localNames[512];
static int nLocalNames;
static int gIdxOf(const char *n) {
  for (int i = 0; i < nGNAMES; i++) if (!strcmp(gNames[i], n)) return i;
  if (nGNAMES >= 256) die("too many globals");
  gNames[nGNAMES] = strdup(n);
  return nGNAMES++;
}
static int isGlobalName(const char *n) {
  for (int i = 0; i < nGNAMES; i++) if (!strcmp(gNames[i], n)) return 1;
  return 0;
}
static int isLocalNameC(const char *n) {
  for (int i = 0; i < nLocalNames; i++) if (!strcmp(localNames[i], n)) return 1;
  return 0;
}
static void addLocalName(const char *n) {
  if (nLocalNames < 512) localNames[nLocalNames++] = strdup(n);
}
static int fslots[4096];
static int fslotN;
static int slotFor(const char *n) {
  int ni = nameidx(n);
  if (fslots[ni] < 0) {
    if (fslotN >= 512) die("too many locals");
    fslots[ni] = fslotN++;
  }
  return fslots[ni];
}
static void resetFuncLocals(void) {
  nLocalNames = 0;
  fslotN = 0;
  memset(fslots, 0xff, sizeof(fslots));
}
static void emitLoadVar(Func *f, const char *n) {
  if (isLocalNameC(n)) emit(f, OP_LOAD, slotFor(n));
  else if (isGlobalName(n)) emit(f, OP_LOADG, gIdxOf(n));
  else emit(f, OP_LOAD, slotFor(n));
}
static void emitStoreVar(Func *f, const char *n) {
  if (isLocalNameC(n)) emit(f, OP_STORE, slotFor(n));
  else if (isGlobalName(n)) emit(f, OP_STOREG, gIdxOf(n));
  else emit(f, OP_STORE, slotFor(n));
}

static void genexpr(Func *f, Node *n) {
  if (!n) { emit(f, OP_PUSH, constidx(mkint(0))); return; }
  switch (n->k) {
    case N_NUM: emit(f, OP_PUSH, constidx(mkint(n->n))); return;
    case N_STR: emit(f, OP_PUSH, constidx(mkstr(n->s))); return;
    case N_VAR: {
      if (!strcmp(n->s, "true")) { emit(f, OP_PUSH, constidx(mkint(1))); return; }
      if (!strcmp(n->s, "false")) { emit(f, OP_PUSH, constidx(mkint(0))); return; }
      int tg = findTagIdx(n->s);
      if (tg >= 0 && tagReg[tg].arity == 0) { emit2(f, OP_ENUM, tg, 0); return; }
      emitLoadVar(f, n->s);
      return;
    }
    case N_UN:
      if (!strcmp(n->s, "*")) { genexpr(f, n->a); emit(f, OP_DEREF, 0); return; }
      if (!strcmp(n->s, "&")) {
        if (n->a->k == N_VAR) {
          if (isGlobalName(n->a->s) && !isLocalNameC(n->a->s)) emit(f, OP_ADDRG, gIdxOf(n->a->s));
          else emit(f, OP_ADDR, slotFor(n->a->s));
          return;
        }
        if (n->a->k == N_MEMBER) { genexpr(f, n->a->a); emit(f, OP_ADDRFIELD, nameidx(n->a->s)); return; }
        if (n->a->k == N_INDEX) { genexpr(f, n->a->a); genexpr(f, n->a->b); emit(f, OP_ADDRIDX, 0); return; }
        die("address-of requires a variable, field, or index");
      }
      if (!strcmp(n->s, "not")) { genexpr(f, n->a); emit(f, OP_NOT, 0); return; }
      if (!strcmp(n->s, "~")) { genexpr(f, n->a); emit(f, OP_BNOT, 0); return; }
      genexpr(f, n->a); emit(f, OP_NEG, 0); return;
    case N_BIN:
      if (!strcmp(n->s, "&&")) {
        genexpr(f, n->a); int j = emitj(f, OP_JZ);
        genexpr(f, n->b); int e = emitj(f, OP_JMP);
        patch(f, j, f->n); emit(f, OP_PUSH, constidx(mkint(0))); patch(f, e, f->n);
        return;
      }
      if (!strcmp(n->s, "||")) {
        genexpr(f, n->a); int j = emitj(f, OP_JZ);
        emit(f, OP_PUSH, constidx(mkint(1))); int e = emitj(f, OP_JMP);
        patch(f, j, f->n); genexpr(f, n->b); patch(f, e, f->n);
        return;
      }
      genexpr(f, n->a); genexpr(f, n->b);
      if (!strcmp(n->s, "+")) emit(f, OP_ADD, 0);
      else if (!strcmp(n->s, "-")) emit(f, OP_SUB, 0);
      else if (!strcmp(n->s, "*")) emit(f, OP_MUL, 0);
      else if (!strcmp(n->s, "/")) emit(f, OP_DIV, 0);
      else if (!strcmp(n->s, "%")) emit(f, OP_MOD, 0);
      else if (!strcmp(n->s, "==")) emit(f, OP_EQ, 0);
      else if (!strcmp(n->s, "!=")) emit(f, OP_NE, 0);
      else if (!strcmp(n->s, "<")) emit(f, OP_LT, 0);
      else if (!strcmp(n->s, "<=")) emit(f, OP_LE, 0);
      else if (!strcmp(n->s, ">")) emit(f, OP_GT, 0);
      else if (!strcmp(n->s, ">=")) emit(f, OP_GE, 0);
      else if (!strcmp(n->s, "&")) emit(f, OP_BAND, 0);
      else if (!strcmp(n->s, "|")) emit(f, OP_BOR, 0);
      else if (!strcmp(n->s, "^")) emit(f, OP_BXOR, 0);
      else if (!strcmp(n->s, "<<")) emit(f, OP_SHL, 0);
      else if (!strcmp(n->s, ">>")) emit(f, OP_SHR, 0);
      else die("bad binary operator");
      return;
    case N_ARRAYLIT:
      for (int i = 0; i < n->nkids; i++) genexpr(f, n->kids[i]);
      emit(f, OP_ARRLIT, n->nkids);
      return;
    case N_INDEX:
      genexpr(f, n->a);
      if (n->b->k == N_BIN && !strcmp(n->b->s, "..")) {
        genexpr(f, n->b->a); genexpr(f, n->b->b);
        emit(f, OP_SLICE, 0);
      } else {
        genexpr(f, n->b);
        emit(f, OP_IDXGET, 0);
      }
      return;
    case N_STRUCTLIT: {
      int ti = findTypeIdx(n->s);
      if (ti < 0) { fprintf(stderr, "vm: unknown type '%s'\n", n->s); exit(1); }
      for (int fi = 0; fi < typeReg[ti].nfields; fi++) {
        Node *found = NULL;
        for (int k = 0; k < n->nkids; k++) if (!strcmp(n->kids[k]->s, typeReg[ti].fields[fi])) found = n->kids[k];
        if (found) genexpr(f, found->a);
        else emit(f, OP_PUSH, constidx(mkint(0)));
      }
      emit2(f, OP_RECLIT, ti, typeReg[ti].nfields);
      return;
    }
    case N_MEMBER:
      if (!strcmp(n->s, "len")) { genexpr(f, n->a); emit(f, OP_LEN, 0); return; }
      genexpr(f, n->a);
      emit(f, OP_FIELD, nameidx(n->s));
      return;
    case N_RANGE:
      genexpr(f, n->a); genexpr(f, n->b); return;
    case N_CALL: {
      int idx = -1;
      for (int i = 0; i < nfunc; i++) if (!strcmp(funcnames[i], n->s)) idx = i;
      if (!strcmp(n->s, "$print") || !strcmp(n->s, "print")) {
        genexpr(f, n->kids[0]); emit(f, OP_PRINT, 0); return;
      }
      if (!strcmp(n->s, "$println") || !strcmp(n->s, "println")) {
        genexpr(f, n->kids[0]); emit(f, OP_PRINTLN, 0); return;
      }
      if (!strcmp(n->s, "print_int")) {
        genexpr(f, n->kids[0]); emit(f, OP_PRINTINT, 0); return;
      }
      if (!strcmp(n->s, "$write")) {
        genexpr(f, n->kids[1]); genexpr(f, n->kids[2]); emit(f, OP_WRITE, 0); return;
      }
      if (!strcmp(n->s, "$peek8")) { genexpr(f, n->kids[0]); emit(f, OP_PEEK8, 0); return; }
      if (!strcmp(n->s, "$poke8")) { genexpr(f, n->kids[0]); genexpr(f, n->kids[1]); emit(f, OP_POKE8, 0); return; }
      if (!strcmp(n->s, "$peek32")) { genexpr(f, n->kids[0]); emit(f, OP_PEEK32, 0); return; }
      if (!strcmp(n->s, "$poke32")) { genexpr(f, n->kids[0]); genexpr(f, n->kids[1]); emit(f, OP_POKE32, 0); return; }
      if (!strcmp(n->s, "$peek64")) { genexpr(f, n->kids[0]); emit(f, OP_PEEK64, 0); return; }
      if (!strcmp(n->s, "$poke64")) { genexpr(f, n->kids[0]); genexpr(f, n->kids[1]); emit(f, OP_POKE64, 0); return; }
      if (!strcmp(n->s, "$alloc")) { genexpr(f, n->kids[0]); emit(f, OP_ALLOC, 0); return; }
      if (!strcmp(n->s, "$push")) { genexpr(f, n->kids[0]); genexpr(f, n->kids[1]); emit(f, OP_ARREXTEND, 0); return; }
      if (!strcmp(n->s, "$copy")) { genexpr(f, n->kids[0]); genexpr(f, n->kids[1]); genexpr(f, n->kids[2]); emit(f, OP_COPY, 0); return; }
      if (!strcmp(n->s, "$len")) { genexpr(f, n->kids[0]); emit(f, OP_LEN, 0); return; }
      if (!strcmp(n->s, "$exit")) { genexpr(f, n->kids[0]); emit(f, OP_EXIT, 0); return; }
      if (!strcmp(n->s, "$open")) { genexpr(f, n->kids[0]); genexpr(f, n->kids[1]); genexpr(f, n->kids[2]); emit(f, OP_POP, 0); emit(f, OP_POP, 0); emit(f, OP_POP, 0); emit(f, OP_PUSH, constidx(mkint(-1))); return; }
      if (!strcmp(n->s, "$close")) { genexpr(f, n->kids[0]); emit(f, OP_POP, 0); emit(f, OP_PUSH, constidx(mkint(0))); return; }
      if (!strcmp(n->s, "$read")) { genexpr(f, n->kids[0]); genexpr(f, n->kids[1]); genexpr(f, n->kids[2]); emit(f, OP_POP, 0); emit(f, OP_POP, 0); emit(f, OP_POP, 0); emit(f, OP_PUSH, constidx(mkint(-1))); return; }
      if (!strcmp(n->s, "$add_wrap")) { genexpr(f, n->kids[0]); genexpr(f, n->kids[1]); emit(f, OP_WADD, 0); return; }
      if (!strcmp(n->s, "$sub_wrap")) { genexpr(f, n->kids[0]); genexpr(f, n->kids[1]); emit(f, OP_WSUB, 0); return; }
      if (!strcmp(n->s, "$mul_wrap")) { genexpr(f, n->kids[0]); genexpr(f, n->kids[1]); emit(f, OP_WMUL, 0); return; }
      if (n->a && n->a->k == N_MEMBER && n->a->a && n->a->a->k == N_VAR) {
        int tg = findTagInType(n->a->a->s, n->s);
        if (tg >= 0) {
          for (int i = 0; i < n->nkids; i++) genexpr(f, n->kids[i]);
          emit2(f, OP_ENUM, tg, n->nkids);
          return;
        }
        const char *owner = n->a->a->s;
        int isType = findTypeIdx(owner) >= 0;
        if (!isType) for (int gi = 0; gi < nTagReg; gi++) if (!strcmp(tagReg[gi].owner, owner)) { isType = 1; break; }
        if (isType) {
          char full[400];
          snprintf(full, sizeof(full), "%s.%s", owner, n->s);
          int fidx = -1;
          for (int j = 0; j < nfunc; j++) if (!strcmp(funcnames[j], full)) { fidx = j; break; }
          if (fidx >= 0) {
            if (funcs[fidx].nparams > 0 && !strcmp(funcs[fidx].params[0], "self"))
              die("method call on a type name needs an instance receiver");
            for (int i = 0; i < n->nkids; i++) genexpr(f, n->kids[i]);
            emit2(f, OP_CALL, fidx, n->nkids);
            return;
          }
        }
        genexpr(f, n->a->a);
        for (int i = 0; i < n->nkids; i++) genexpr(f, n->kids[i]);
        emit2(f, OP_CALLM, nameidx(n->s), n->nkids);
        return;
      }
      if (!n->a) {
        int tg = findTagIdx(n->s);
        if (tg >= 0) {
          for (int i = 0; i < n->nkids; i++) genexpr(f, n->kids[i]);
          emit2(f, OP_ENUM, tg, n->nkids);
          return;
        }
      }
      if (idx < 0) die("unknown function in call");
      for (int i = 0; i < n->nkids; i++) genexpr(f, n->kids[i]);
      emit2(f, OP_CALL, idx, n->nkids); return;
    }
    default: die("bad expression node");
  }
}

static int vmBrkList[4096], vmContList[4096];
static int vmNBrk, vmNCont;

static int matchCtr;
static int forCtr;
static void gencode(Func *f, Node *n) {
  switch (n->k) {
    case N_BLOCK:
      for (int i = 0; i < n->nkids; i++) gencode(f, n->kids[i]);
      return;
    case N_LET: genexpr(f, n->a); emit(f, OP_STORE, slotFor(n->s)); addLocalName(n->s); return;
    case N_EXPRSTMT: genexpr(f, n->a); return;
    case N_RET: genexpr(f, n->a); emit(f, OP_RET, 0); return;
    case N_IF: {
      genexpr(f, n->a); int j = emitj(f, OP_JZ);
      gencode(f, n->b);
      if (n->c) { int e = emitj(f, OP_JMP); patch(f, j, f->n); gencode(f, n->c); patch(f, e, f->n); }
      else patch(f, j, f->n);
      return;
    }
    case N_WHILE: {
      int start = f->n;
      int svB = vmNBrk, svC = vmNCont;
      genexpr(f, n->a); int j = emitj(f, OP_JZ);
      gencode(f, n->b);
      for (int i = svC; i < vmNCont; i++) patch(f, vmContList[i], f->n);
      if (n->c) gencode(f, n->c);
      emit(f, OP_JMP, start);
      patch(f, j, f->n);
      for (int i = svB; i < vmNBrk; i++) patch(f, vmBrkList[i], f->n);
      vmNBrk = svB; vmNCont = svC;
      return;
    }
    case N_LOOP: {
      int svB = vmNBrk, svC = vmNCont;
      int start = f->n;
      gencode(f, n->b);
      for (int i = svC; i < vmNCont; i++) patch(f, vmContList[i], f->n);
      emit(f, OP_JMP, start);
      for (int i = svB; i < vmNBrk; i++) patch(f, vmBrkList[i], f->n);
      vmNBrk = svB; vmNCont = svC;
      return;
    }
    case N_DO: {
      int start = f->n;
      int svB = vmNBrk, svC = vmNCont;
      gencode(f, n->b);
      for (int i = svC; i < vmNCont; i++) patch(f, vmContList[i], f->n);
      genexpr(f, n->a); int j = emitj(f, OP_JZ);
      emit(f, OP_JMP, start);
      patch(f, j, f->n);
      for (int i = svB; i < vmNBrk; i++) patch(f, vmBrkList[i], f->n);
      vmNBrk = svB; vmNCont = svC;
      return;
    }
    case N_BREAK:
      if (vmNBrk >= 4096) die("too many breaks");
      vmBrkList[vmNBrk++] = emitj(f, OP_JMP);
      return;
    case N_CONTINUE:
      if (vmNCont >= 4096) die("too many continues");
      vmContList[vmNCont++] = emitj(f, OP_JMP);
      return;
    case N_ASSIGN: {
      static const int assignOps[] = {0, OP_ADD, OP_SUB, OP_MUL, OP_DIV, OP_MOD, OP_BAND, OP_BOR, OP_BXOR, OP_SHL, OP_SHR};
      if (n->n == 0) genexpr(f, n->b);
      else { emitLoadVar(f, n->a->s); genexpr(f, n->b); emit(f, assignOps[n->n], 0); }
      emitStoreVar(f, n->a->s);
      return;
    }
    case N_ASSIGNIDX: {
      static const int assignOps2[] = {0, OP_ADD, OP_SUB, OP_MUL, OP_DIV, OP_MOD, OP_BAND, OP_BOR, OP_BXOR, OP_SHL, OP_SHR};
      if (n->n == 0) {
        genexpr(f, n->a->a); genexpr(f, n->a->b); genexpr(f, n->b);
        emit(f, OP_IDXSET, 0);
      } else {
        int ta = slotFor("__ixarr"), ti = slotFor("__ixidx");
        genexpr(f, n->a->a); emit(f, OP_STORE, ta);
        genexpr(f, n->a->b); emit(f, OP_STORE, ti);
        emit(f, OP_LOAD, ta); emit(f, OP_LOAD, ti); emit(f, OP_IDXGET, 0);
        genexpr(f, n->b); emit(f, assignOps2[n->n], 0);
        emit(f, OP_LOAD, ta); emit(f, OP_LOAD, ti);
        emit(f, OP_ROT3, 0); emit(f, OP_IDXSET, 0);
      }
      return;
    }
    case N_FOR: {
      char itbuf[32];
      snprintf(itbuf, sizeof(itbuf), "__it%d", forCtr++);
      int it = slotFor(itbuf);
      int svB = vmNBrk, svC = vmNCont;
      genexpr(f, n->a); emit(f, OP_ITSTART, 0); emit(f, OP_STORE, it);
      int start = f->n;
      emit(f, OP_LOAD, it);
      int j;
      if (n->c) {
        emit(f, OP_ITNEXTIDX, 0); j = emitj(f, OP_JZ);
        emit(f, OP_STORE, slotFor(n->c->s)); addLocalName(n->c->s);
        emit(f, OP_STORE, slotFor(n->s)); addLocalName(n->s);
      } else {
        emit(f, OP_ITNEXT, 0); j = emitj(f, OP_JZ);
        emit(f, OP_STORE, slotFor(n->s)); addLocalName(n->s);
      }
      gencode(f, n->b);
      for (int i = svC; i < vmNCont; i++) patch(f, vmContList[i], start);
      emit(f, OP_JMP, start);
      { int exitPos = f->n; emit(f, OP_LOAD, it); emit(f, OP_ITEND, 0);
        patch(f, j, exitPos);
        for (int i = svB; i < vmNBrk; i++) patch(f, vmBrkList[i], exitPos); }
      vmNBrk = svB; vmNCont = svC;
      return;
    }
    case N_MATCH: {
      char buf[32];
      snprintf(buf, sizeof(buf), "__match%d", matchCtr++);
      int tmp = slotFor(buf);
      genexpr(f, n->a);
      emit(f, OP_STORE, tmp);
      int ends[512]; int nends = 0;
      for (int ai = 0; ai < n->nkids; ai++) {
        Node *arm = n->kids[ai];
        int jz = -1;
        if (strcmp(arm->s, "otherwise")) {
          emit(f, OP_LOAD, tmp);
          if (arm->s[0] == '#') {
            emit(f, OP_PUSH, constidx(mkint(arm->n)));
            emit(f, OP_EQ, 0);
          } else {
            int tg = findTagIdx(arm->s);
            if (tg < 0) { fprintf(stderr, "vm: unknown match pattern '%s'\n", arm->s); exit(1); }
            emit(f, OP_TAGEQ, tg);
          }
          jz = emitj(f, OP_JZ);
        }
        if (arm->a) {
          emit(f, OP_LOAD, tmp);
          emit(f, OP_PAYLOAD, 0);
          emit(f, OP_STORE, slotFor(arm->a->s));
          addLocalName(arm->a->s);
        }
        gencode(f, arm->b);
        if (nends < 512) ends[nends++] = emitj(f, OP_JMP);
        if (jz >= 0) patch(f, jz, f->n);
      }
      for (int i = 0; i < nends; i++) patch(f, ends[i], f->n);
      return;
    }
    case N_ASSIGNFIELD: {
      static const int assignOps3[] = {0, OP_ADD, OP_SUB, OP_MUL, OP_DIV, OP_MOD, OP_BAND, OP_BOR, OP_BXOR, OP_SHL, OP_SHR};
      if (n->n == 0) {
        genexpr(f, n->a->a); genexpr(f, n->b);
        emit(f, OP_FIELDSET, nameidx(n->a->s));
      } else {
        int ta = slotFor("__ixarr");
        genexpr(f, n->a->a); emit(f, OP_STORE, ta);
        emit(f, OP_LOAD, ta); emit(f, OP_FIELD, nameidx(n->a->s));
        genexpr(f, n->b); emit(f, assignOps3[n->n], 0);
        emit(f, OP_LOAD, ta); emit(f, OP_SWAP, 0);
        emit(f, OP_FIELDSET, nameidx(n->a->s));
      }
      return;
    }
    case N_ASSIGNPTR: {
      static const int assignOps4[] = {0, OP_ADD, OP_SUB, OP_MUL, OP_DIV, OP_MOD, OP_BAND, OP_BOR, OP_BXOR, OP_SHL, OP_SHR};
      genexpr(f, n->a->a);
      if (n->n != 0) {
        emit(f, OP_DUP, 0); emit(f, OP_DEREF, 0);
        genexpr(f, n->b); emit(f, assignOps4[n->n], 0);
      } else genexpr(f, n->b);
      emit(f, OP_DEREFSET, 0);
      return;
    }
    case N_STATIC:
      return;
    default: die("bad statement node");
  }
}

typedef struct { int name; Value v; } Local;
typedef struct { Func *f; int ip; int base; int retbase; } Frame;
static Frame frames[128];
static int nf;
static Value *stack;
static int sp;
static int stackCap;
static void stackGrow(int need) {
  if (sp + need <= stackCap) return;
  int nc = stackCap ? stackCap : 512;
  while (nc < sp + need) nc *= 2;
  if (nc > 65536) nc = 65536;
  if (sp + need > nc) die("stack overflow");
  Value *ns = realloc(stack, sizeof(Value) * (size_t)nc);
  if (!ns) die("out of memory");
  stack = ns; stackCap = nc;
}
static int itlo[256], ithi[256], itidx[256], nit;
static Value *itArr[256];
static unsigned char itUsed[256];

static void push(Value v) { stackGrow(1); stack[sp++] = v; }
static Value pop(void) { if (sp <= 0) die("stack underflow"); return stack[--sp]; }
static long long asint(Value v) { return v.k == V_INT ? v.i : (long long)(intptr_t)v.s; }
static unsigned char *vmMem;
static size_t vmBump, vmMemCap;
static unsigned char *vmAlloc(long long n) {
  if (!vmMem) { vmMemCap = (size_t)1 << 24; vmMem = malloc(vmMemCap); if (!vmMem) die("out of memory"); }
  if (n < 0) die("negative allocation size");
  size_t need = ((size_t)n + 15) & ~(size_t)15;
  if (vmBump + need > vmMemCap) die("out of memory");
  unsigned char *p = vmMem + vmBump;
  vmBump += need;
  return p;
}

static int supcmpkind(int op) {
  switch (op) {
    case OP_EQ: return 0;
    case OP_NE: return 1;
    case OP_LT: return 2;
    case OP_LE: return 3;
    case OP_GT: return 4;
    case OP_GE: return 5;
    default: return -1;
  }
}
static int binkind(int op) {
  switch (op) {
    case OP_ADD: return 0;
    case OP_SUB: return 1;
    case OP_MUL: return 2;
    case OP_DIV: return 3;
    case OP_MOD: return 4;
    case OP_BAND: return 5;
    case OP_BOR: return 6;
    case OP_BXOR: return 7;
    case OP_SHL: return 8;
    case OP_SHR: return 9;
    default: return -1;
  }
}
static int cmpfalse(int k, Value x, Value y) {
  switch (k) {
    case 0: return !(x.k == V_STR && y.k == V_STR ? !strcmp(x.s, y.s) : asint(x) == asint(y));
    case 1: return !(x.k == V_STR && y.k == V_STR ? !strcmp(x.s, y.s) : asint(x) != asint(y));
    case 2: return !(asint(x) < asint(y));
    case 3: return !(asint(x) <= asint(y));
    case 4: return !(asint(x) > asint(y));
    default: return !(asint(x) >= asint(y));
  }
}
static Value binval(int k, Value x, Value y) {
  switch (k) {
    case 0:
      if (x.k == V_STR && y.k == V_STR) {
        size_t lx = strlen(x.s), ly = strlen(y.s);
        char *nb = malloc(lx + ly + 1);
        if (!nb) die("out of memory");
        memcpy(nb, x.s, lx); memcpy(nb + lx, y.s, ly + 1);
        return mkstr(nb);
      }
      return mkint(asint(x) + asint(y));
    case 1: return mkint(asint(x) - asint(y));
    case 2: return mkint(asint(x) * asint(y));
    case 3: { long long b = asint(y); if (!b) die("division by zero"); return mkint(asint(x) / b); }
    case 4: { long long b = asint(y); if (!b) die("division by zero"); return mkint(asint(x) % b); }
    case 5: return mkint(asint(x) & asint(y));
    case 6: return mkint(asint(x) | asint(y));
    case 7: return mkint(asint(x) ^ asint(y));
    case 8: return mkint(asint(x) << (asint(y) & 63));
    default: return mkint(asint(x) >> (asint(y) & 63));
  }
}
static void superopt(Func *f) {
  int n = f->n;
  if (n < 2) return;
  char *istgt = calloc((size_t)n + 1, 1);
  if (!istgt) die("out of memory");
  for (int i = 0; i < n; i++)
    if (f->code[i].op == OP_JMP || f->code[i].op == OP_JZ) {
      int t = f->code[i].a;
      if (t >= 0 && t <= n) istgt[t] = 1;
    }
  Ins *out = malloc(sizeof(Ins) * (size_t)(n + 1));
  int *map = malloc(sizeof(int) * (size_t)(n + 1));
  if (!out || !map) die("out of memory");
  int no = 0, i = 0;
  while (i < n) {
    Ins *c = f->code;
    int glen = 0, gop = -1, ga = 0, gb = 0, gc = 0;
    if (c[i].op == OP_LOAD && i + 2 < n && c[i + 1].op == OP_ITNEXT && c[i + 2].op == OP_JZ) {
      gop = OP_LOADIT; ga = c[i].a; gc = c[i + 2].a; glen = 3;
    } else if (c[i].op == OP_LOAD && i + 2 < n && c[i + 1].op == OP_ITNEXTIDX && c[i + 2].op == OP_JZ) {
      gop = OP_LOADITX; ga = c[i].a; gc = c[i + 2].a; glen = 3;
    } else if (c[i].op == OP_LOAD && i + 1 < n && c[i + 1].op == OP_JZ) {
      gop = OP_LOADJZ; ga = c[i].a; gb = c[i + 1].a; glen = 2;
    } else if (c[i].op == OP_LOAD && i + 3 < n && c[i + 1].op == OP_PUSH && c[i + 3].op == OP_JZ) {
      int k = supcmpkind(c[i + 2].op);
      if (k >= 0) { gop = OP_JEQC + k; ga = c[i].a; gb = c[i + 1].a; gc = c[i + 3].a; glen = 4; }
    } else if (c[i].op == OP_LOAD && i + 3 < n && c[i + 1].op == OP_LOAD && c[i + 3].op == OP_JZ) {
      int k = supcmpkind(c[i + 2].op);
      if (k >= 0) { gop = OP_JEQL + k; ga = c[i].a; gb = c[i + 1].a; gc = c[i + 3].a; glen = 4; }
    } else if (c[i].op == OP_LOAD && i + 3 < n && c[i + 1].op == OP_LOAD && c[i + 3].op == OP_STORE && c[i + 3].a == c[i].a) {
      int k = binkind(c[i + 2].op);
      if (k >= 0) { gop = OP_BINLOAD; ga = c[i].a; gb = c[i + 1].a; gc = k; glen = 4; }
    } else if (c[i].op == OP_LOAD && i + 3 < n && c[i + 1].op == OP_PUSH && c[i + 3].op == OP_STORE && c[i + 3].a == c[i].a) {
      int k = binkind(c[i + 2].op);
      if (k >= 0) { gop = OP_BINCONST; ga = c[i].a; gb = c[i + 1].a; gc = k; glen = 4; }
    } else if (c[i].op == OP_PUSH && i + 1 < n && c[i + 1].op == OP_STORE) {
      gop = OP_STOREC; ga = c[i + 1].a; gb = c[i].a; glen = 2;
    }
    if (glen > 1)
      for (int t = i + 1; t < i + glen; t++) if (istgt[t]) { glen = 0; break; }
    if (glen > 1) {
      out[no].op = gop; out[no].a = ga; out[no].b = gb; out[no].c = gc;
      for (int t = i; t < i + glen; t++) map[t] = no;
      no++; i += glen;
    } else {
      out[no] = c[i]; map[i] = no; no++; i++;
    }
  }
  map[n] = no;
  for (int j = 0; j < no; j++) {
    int op = out[j].op;
    if (op == OP_JMP || op == OP_JZ) out[j].a = map[out[j].a];
    else if (op == OP_LOADJZ) out[j].b = map[out[j].b];
    else if (op == OP_LOADIT || op == OP_LOADITX) out[j].c = map[out[j].c];
    else if ((op >= OP_JEQC && op <= OP_JGEC) || (op >= OP_JEQL && op <= OP_JGEL)) out[j].c = map[out[j].c];
  }
  f->n = no;
  free(f->code);
  f->code = out;
  f->cap = no;
  free(map);
  free(istgt);
}

static void builtin_print(Value v, int nl) {
  if (v.k == V_STR) fputs(v.s, stdout);
  else printf("%lld", v.i);
  if (nl) putchar('\n');
}

static void runfunc(int idx, int argc, Value *args) {
  if (idx < 0 || idx >= nfunc) die("bad function index");
  Func *f = &funcs[idx];
  if (nf >= 128) die("call depth exceeded");
  stackGrow(512);
  Frame *fr = &frames[nf++];
  fr->f = f; fr->ip = 0; fr->base = sp; sp += 512;
  if (f->nparams > 512) die("too many parameters");
  int nb = f->nparams < 64 ? f->nparams : 64;
  for (int i = 0; i < nb; i++) stack[fr->base + i] = i < argc ? args[i] : mkint(0);
  for (int i = nb; i < f->nlocals; i++) stack[fr->base + i] = mkint(0);
  while (1) {
    Ins in = f->code[fr->ip++];
    switch (in.op) {
      case OP_PUSH: push(consts[in.a]); break;
      case OP_LOAD: push(stack[fr->base + in.a]); break;
      case OP_STORE: stack[fr->base + in.a] = pop(); break;
      case OP_ADD: {
        Value y = pop(), x = pop();
        if (x.k == V_STR && y.k == V_STR) {
          size_t lx = strlen(x.s), ly = strlen(y.s);
          char *nb = malloc(lx + ly + 1);
          if (!nb) die("out of memory");
          memcpy(nb, x.s, lx); memcpy(nb + lx, y.s, ly + 1);
          push(mkstr(nb));
        } else push(mkint(asint(x) + asint(y)));
        break;
      }
      case OP_SUB: { long long b = asint(pop()), a = asint(pop()); push(mkint(a - b)); break; }
      case OP_MUL: { long long b = asint(pop()), a = asint(pop()); push(mkint(a * b)); break; }
      case OP_DIV: { long long b = asint(pop()), a = asint(pop()); if (!b) die("division by zero"); push(mkint(a / b)); break; }
      case OP_MOD: { long long b = asint(pop()), a = asint(pop()); if (!b) die("division by zero"); push(mkint(a % b)); break; }
      case OP_EQ: { Value y = pop(), x = pop(); push(mkint(x.k == V_STR && y.k == V_STR ? !strcmp(x.s, y.s) : asint(x) == asint(y))); break; }
      case OP_NE: { Value y = pop(), x = pop(); push(mkint(x.k == V_STR && y.k == V_STR ? strcmp(x.s, y.s) : asint(x) != asint(y))); break; }
      case OP_LT: { long long b = asint(pop()), a = asint(pop()); push(mkint(a < b)); break; }
      case OP_LE: { long long b = asint(pop()), a = asint(pop()); push(mkint(a <= b)); break; }
      case OP_GT: { long long b = asint(pop()), a = asint(pop()); push(mkint(a > b)); break; }
      case OP_GE: { long long b = asint(pop()), a = asint(pop()); push(mkint(a >= b)); break; }
      case OP_NEG: push(mkint(-asint(pop()))); break;
      case OP_JMP: fr->ip = in.a; break;
      case OP_JZ: if (!asint(pop())) fr->ip = in.a; break;
      case OP_CALL: {
        Value argv[64]; int n = in.b;
        for (int i = 0; i < n; i++) argv[i] = mkint(0);
        for (int i = n - 1; i >= 0; i--) argv[i] = pop();
        runfunc(in.a, n, argv);
        break;
      }
      case OP_PRINT: builtin_print(pop(), 0); break;
      case OP_PRINTLN: builtin_print(pop(), 1); break;
      case OP_PRINTINT: builtin_print(pop(), 0); break;
      case OP_ITSTART: {
        int id = -1;
        for (int i = 0; i < 256; i++) if (!itUsed[i]) { id = i; break; }
        if (id < 0) die("too many iterators");
        itUsed[id] = 1;
        if (sp > 0 && stack[sp - 1].k == V_ARR) {
          Value arr = pop();
          VArray *a = (VArray *)arr.s;
          itArr[id] = a->elems; itlo[id] = 0; ithi[id] = a->len; itidx[id] = 0;
        } else {
          long long hi = asint(pop()), lo = asint(pop());
          itArr[id] = NULL;
          itlo[id] = (int)lo; ithi[id] = (int)hi; itidx[id] = (int)lo;
        }
        if (id >= nit) nit = id + 1;
        push(mkint(id));
        break;
      }
      case OP_ITEND: {
        int id = (int)asint(pop());
        if (id >= 0 && id < 256) { itUsed[id] = 0; itArr[id] = NULL; }
        break;
      }
      case OP_ITNEXT: {
        int id = (int)asint(pop());
        if (itidx[id] >= ithi[id]) { push(mkint(0)); break; }
        if (itArr[id]) push(itArr[id][itidx[id]++]);
        else push(mkint(itidx[id]++));
        push(mkint(1));
        break;
      }
      case OP_ITNEXTIDX: {
        int id = (int)asint(pop());
        if (itidx[id] >= ithi[id]) { push(mkint(0)); push(mkint(0)); push(mkint(0)); break; }
        int cur = itidx[id]++;
        push(mkint(cur));
        if (itArr[id]) push(itArr[id][cur]);
        else push(mkint(cur));
        push(mkint(1));
        break;
      }
      case OP_RET: {
        Value r = pop(); sp = fr->base; nf--; push(r); return;
      }
      case OP_HALT: return;
      case OP_BAND: { long long b = asint(pop()), a = asint(pop()); push(mkint(a & b)); break; }
      case OP_BOR: { long long b = asint(pop()), a = asint(pop()); push(mkint(a | b)); break; }
      case OP_BXOR: { long long b = asint(pop()), a = asint(pop()); push(mkint(a ^ b)); break; }
      case OP_SHL: { long long b = asint(pop()), a = asint(pop()); push(mkint(a << (b & 63))); break; }
      case OP_SHR: { long long b = asint(pop()), a = asint(pop()); push(mkint(a >> (b & 63))); break; }
      case OP_WADD: { unsigned long long b = (unsigned long long)asint(pop()), a = (unsigned long long)asint(pop()); push(mkint((long long)(a + b))); break; }
      case OP_WSUB: { unsigned long long b = (unsigned long long)asint(pop()), a = (unsigned long long)asint(pop()); push(mkint((long long)(a - b))); break; }
      case OP_WMUL: { unsigned long long b = (unsigned long long)asint(pop()), a = (unsigned long long)asint(pop()); push(mkint((long long)(a * b))); break; }
      case OP_PEEK8: push(mkint(*(unsigned char *)(uintptr_t)asint(pop()))); break;
      case OP_POKE8: { long long v = asint(pop()), p = asint(pop()); *(unsigned char *)(uintptr_t)p = (unsigned char)(v & 255); push(mkint(0)); break; }
      case OP_PEEK32: { uint32_t x; memcpy(&x, (void *)(uintptr_t)asint(pop()), 4); push(mkint((long long)x)); break; }
      case OP_POKE32: { long long v = asint(pop()), p = asint(pop()); uint32_t x = (uint32_t)v; memcpy((void *)(uintptr_t)p, &x, 4); push(mkint(0)); break; }
      case OP_PEEK64: { int64_t x; memcpy(&x, (void *)(uintptr_t)asint(pop()), 8); push(mkint((long long)x)); break; }
      case OP_POKE64: { long long v = asint(pop()), p = asint(pop()); int64_t x = (int64_t)v; memcpy((void *)(uintptr_t)p, &x, 8); push(mkint(0)); break; }
      case OP_ALLOC: push(mkint((long long)(intptr_t)vmAlloc(asint(pop())))); break;
      case OP_COPY: { long long n = asint(pop()), src = asint(pop()), dst = asint(pop()); memmove((void *)(uintptr_t)dst, (void *)(uintptr_t)src, (size_t)n); push(mkint(n)); break; }
      case OP_LEN: { Value v = pop(); push(mkint(v.k == V_STR ? (long long)strlen(v.s) : v.k == V_ARR ? ((VArray *)v.s)->len : v.k == V_REC ? ((VRec *)v.s)->len : v.k == V_ENUM ? ((VEnum *)v.s)->n : 0)); break; }
      case OP_EXIT: exit((int)asint(pop()));
      case OP_WRITE: {
        long long n = asint(pop()); Value buf = pop();
        if (buf.k == V_STR) fwrite(buf.s, 1, (size_t)n, stdout);
        else fwrite((void *)(uintptr_t)asint(buf), 1, (size_t)n, stdout);
        push(mkint(n));
        break;
      }
      case OP_ARRLIT: {
        VArray *a = arrNew(in.a > 0 ? in.a : 1);
        a->len = in.a;
        for (int i = in.a - 1; i >= 0; i--) a->elems[i] = pop();
        push(mkarrOf(a));
        break;
      }
      case OP_IDXGET: {
        long long idx = asint(pop()); Value base = pop();
        if (base.k == V_ARR) {
          VArray *a = (VArray *)base.s;
          if (idx < 0 || idx >= a->len) die("index out of range");
          push(a->elems[idx]);
        } else if (base.k == V_STR) {
          long long len = (long long)strlen(base.s);
          if (idx < 0 || idx >= len) die("string index out of range");
          push(mkint((unsigned char)base.s[idx]));
        } else die("indexing requires an array or string");
        break;
      }
      case OP_IDXSET: {
        Value val = pop(); long long idx = asint(pop()); Value base = pop();
        if (base.k == V_ARR) {
          VArray *a = (VArray *)base.s;
          if (idx < 0 || idx >= a->len) die("index out of range");
          a->elems[idx] = val;
        } else if (base.k == V_STR) {
          long long len = (long long)strlen(base.s);
          if (idx < 0 || idx >= len) die("string index out of range");
          base.s[idx] = (char)(asint(val) & 255);
        } else die("indexed assignment requires an array or string");
        push(mkint(0));
        break;
      }
      case OP_SLICE: {
        long long hi = asint(pop()), lo = asint(pop()); Value base = pop();
        if (base.k == V_ARR) {
          VArray *a = (VArray *)base.s;
          if (lo < 0 || hi < lo || hi > a->len) die("slice out of range");
          VArray *na = arrNew((int)(hi - lo) > 0 ? (int)(hi - lo) : 1);
          for (long long i = lo; i < hi; i++) arrPush(na, a->elems[i]);
          push(mkarrOf(na));
        } else if (base.k == V_STR) {
          long long len = (long long)strlen(base.s);
          if (lo < 0 || hi < lo || hi > len) die("slice out of range");
          char *nb = malloc((size_t)(hi - lo) + 1);
          if (!nb) die("out of memory");
          memcpy(nb, base.s + lo, (size_t)(hi - lo));
          nb[hi - lo] = 0;
          push(mkstr(nb));
        } else die("slicing requires an array or string");
        break;
      }
      case OP_DUP: { Value v = stack[sp - 1]; push(v); break; }
      case OP_SWAP: { Value t = stack[sp - 1]; stack[sp - 1] = stack[sp - 2]; stack[sp - 2] = t; break; }
      case OP_ROT3: { Value c = pop(), b = pop(), a = pop(); push(b); push(c); push(a); break; }
      case OP_RECLIT: {
        VRec *r = malloc(sizeof(VRec));
        if (!r) die("out of memory");
        r->type = typeReg[in.a].name;
        r->len = in.b;
        r->cap = in.b;
        r->elems = malloc(sizeof(Value) * (size_t)(in.b > 0 ? in.b : 1));
        if (!r->elems) die("out of memory");
        for (int i = in.b - 1; i >= 0; i--) r->elems[i] = pop();
        push(mkrecOf(r));
        break;
      }
      case OP_FIELD: {
        Value base = pop();
        if (base.k != V_REC) die("field access on a non-record value");
        VRec *r = (VRec *)base.s;
        int fi = -1;
        int ti = findTypeIdx(r->type);
        if (ti >= 0) for (int i = 0; i < typeReg[ti].nfields; i++)
          if (!strcmp(typeReg[ti].fields[i], names[in.a])) fi = i;
        if (fi < 0 || fi >= r->len) die("unknown field");
        push(r->elems[fi]);
        break;
      }
      case OP_FIELDSET: {
        Value val = pop(); Value base = pop();
        if (base.k != V_REC) die("field assignment on a non-record value");
        VRec *r = (VRec *)base.s;
        int fi = -1;
        int ti = findTypeIdx(r->type);
        if (ti >= 0) for (int i = 0; i < typeReg[ti].nfields; i++)
          if (!strcmp(typeReg[ti].fields[i], names[in.a])) fi = i;
        if (fi < 0 || fi >= r->len) die("unknown field");
        r->elems[fi] = val;
        push(mkint(0));
        break;
      }
      case OP_ENUM: {
        VEnum *e = malloc(sizeof(VEnum));
        if (!e) die("out of memory");
        e->type = tagReg[in.a].owner;
        e->tag = in.a;
        e->n = in.b;
        e->vals = malloc(sizeof(Value) * (size_t)(in.b > 0 ? in.b : 1));
        if (!e->vals) die("out of memory");
        for (int i = in.b - 1; i >= 0; i--) e->vals[i] = pop();
        push(mkenumOf(e));
        break;
      }
      case OP_TAGEQ: { Value v = pop(); push(mkint(v.k == V_ENUM && v.i == in.a)); break; }
      case OP_PAYLOAD: {
        Value v = pop();
        if (v.k == V_ENUM && ((VEnum *)v.s)->n > 0) push(((VEnum *)v.s)->vals[0]);
        else push(mkint(0));
        break;
      }
      case OP_CALLM: {
        Value argv[65]; int n = in.b;
        if (n + 1 > 64) die("too many arguments");
        for (int i = n; i >= 1; i--) argv[i] = pop();
        argv[0] = pop();
        const char *ty = NULL;
        if (argv[0].k == V_REC) ty = ((VRec *)argv[0].s)->type;
        else if (argv[0].k == V_ENUM) ty = ((VEnum *)argv[0].s)->type;
        else die("method call on a non-record value");
        char full[400];
        snprintf(full, sizeof(full), "%s.%s", ty, names[in.a]);
        int idx = -1;
        for (int i = 0; i < nfunc; i++) if (!strcmp(funcnames[i], full)) idx = i;
        if (idx < 0) die("unknown method");
        runfunc(idx, n + 1, argv);
        break;
      }
      case OP_DEREF: { Value *p = (Value *)(uintptr_t)asint(pop()); push(*p); break; }
      case OP_DEREFSET: { Value v = pop(); Value *p = (Value *)(uintptr_t)asint(pop()); *p = v; push(mkint(0)); break; }
      case OP_ADDR: push(mkint((long long)(intptr_t)&stack[fr->base + in.a])); break;
      case OP_ADDRG: push(mkint((long long)(intptr_t)&globalsArr[in.a])); break;
      case OP_ADDRFIELD: {
        Value base = pop();
        if (base.k != V_REC) die("field address on a non-record value");
        VRec *r = (VRec *)base.s;
        int fi = -1;
        int ti = findTypeIdx(r->type);
        if (ti >= 0) for (int i = 0; i < typeReg[ti].nfields; i++)
          if (!strcmp(typeReg[ti].fields[i], names[in.a])) fi = i;
        if (fi < 0 || fi >= r->len) die("unknown field");
        push(mkint((long long)(intptr_t)&r->elems[fi]));
        break;
      }
      case OP_ADDRIDX: {
        long long idx = asint(pop()); Value base = pop();
        if (base.k == V_ARR) {
          VArray *a = (VArray *)base.s;
          if (idx < 0 || idx >= a->len) die("index out of range");
          push(mkint((long long)(intptr_t)&a->elems[idx]));
        } else if (base.k == V_STR) {
          if (idx < 0 || idx >= (long long)strlen(base.s)) die("string index out of range");
          push(mkint((long long)(intptr_t)&base.s[idx]));
        } else die("address-of index requires an array or string");
        break;
      }
      case OP_LOADG: push(globalsArr[in.a]); break;
      case OP_STOREG: globalsArr[in.a] = pop(); break;
      case OP_NOT: push(mkint(asint(pop()) ? 0 : 1)); break;
      case OP_BNOT: push(mkint(~asint(pop()))); break;
      case OP_ARREXTEND: {
        Value val = pop(); Value arr = pop();
        if (arr.k != V_ARR) die("$push requires an array");
        VArray *a = (VArray *)arr.s;
        VArray *na = arrNew(a->cap > a->len ? a->cap : (a->cap ? a->cap * 2 : 4));
        for (int i = 0; i < a->len; i++) na->elems[i] = a->elems[i];
        na->len = a->len + 1;
        na->elems[a->len] = val;
        push(mkarrOf(na));
        break;
      }
      case OP_LOADJZ:
        if (!asint(stack[fr->base + in.a])) fr->ip = in.b;
        break;
      case OP_JEQC: if (cmpfalse(0, stack[fr->base + in.a], consts[in.b])) fr->ip = in.c; break;
      case OP_JNEC: if (cmpfalse(1, stack[fr->base + in.a], consts[in.b])) fr->ip = in.c; break;
      case OP_JLTC: if (cmpfalse(2, stack[fr->base + in.a], consts[in.b])) fr->ip = in.c; break;
      case OP_JLEC: if (cmpfalse(3, stack[fr->base + in.a], consts[in.b])) fr->ip = in.c; break;
      case OP_JGTC: if (cmpfalse(4, stack[fr->base + in.a], consts[in.b])) fr->ip = in.c; break;
      case OP_JGEC: if (cmpfalse(5, stack[fr->base + in.a], consts[in.b])) fr->ip = in.c; break;
      case OP_JEQL: if (cmpfalse(0, stack[fr->base + in.a], stack[fr->base + in.b])) fr->ip = in.c; break;
      case OP_JNEL: if (cmpfalse(1, stack[fr->base + in.a], stack[fr->base + in.b])) fr->ip = in.c; break;
      case OP_JLTL: if (cmpfalse(2, stack[fr->base + in.a], stack[fr->base + in.b])) fr->ip = in.c; break;
      case OP_JLEL: if (cmpfalse(3, stack[fr->base + in.a], stack[fr->base + in.b])) fr->ip = in.c; break;
      case OP_JGTL: if (cmpfalse(4, stack[fr->base + in.a], stack[fr->base + in.b])) fr->ip = in.c; break;
      case OP_JGEL: if (cmpfalse(5, stack[fr->base + in.a], stack[fr->base + in.b])) fr->ip = in.c; break;
      case OP_STOREC:
        stack[fr->base + in.a] = consts[in.b];
        break;
      case OP_LOADIT: {
        int id = (int)asint(stack[fr->base + in.a]);
        if (itidx[id] >= ithi[id]) { fr->ip = in.c; break; }
        if (itArr[id]) push(itArr[id][itidx[id]++]);
        else push(mkint(itidx[id]++));
        break;
      }
      case OP_LOADITX: {
        int id = (int)asint(stack[fr->base + in.a]);
        if (itidx[id] >= ithi[id]) { push(mkint(0)); push(mkint(0)); fr->ip = in.c; break; }
        int cur = itidx[id]++;
        push(mkint(cur));
        if (itArr[id]) push(itArr[id][cur]);
        else push(mkint(cur));
        break;
      }
      case OP_BINLOAD:
        stack[fr->base + in.a] = binval(in.c, stack[fr->base + in.a], stack[fr->base + in.b]);
        break;
      case OP_BINCONST:
        stack[fr->base + in.a] = binval(in.c, stack[fr->base + in.a], consts[in.b]);
        break;
      case OP_POP: pop(); break;
      default: die("bad opcode");
    }
  }
}

int main(int argc, char **argv) {
  if (argc < 2) { fprintf(stderr, "turboQS VM: usage: turboqs_vm <file.sld>\n"); return 1; }
  loadFile(argv[1]);
  lex();
  Node *prog = program();
  checkProgram(prog);
  for (int i = 0; i < prog->nkids; i++)
    if (prog->kids[i]->k == N_STATIC) gIdxOf(prog->kids[i]->s);
  for (int i = 0; i < prog->nkids; i++) {
    Node *f = prog->kids[i];
    if (f->k != N_FUNC) continue;
    int found = 0;
    for (int j = 0; j < nfunc; j++) if (!strcmp(funcnames[j], f->s)) { found = 1; break; }
    if (found) continue;
    int idx = nfunc++;
    funcnames[idx] = strdup(f->s);
    for (int j = 0; j < f->nkids && funcs[idx].nparams < 64; j++)
      funcs[idx].params[funcs[idx].nparams++] = strdup(f->kids[j]->s);
  }
  for (int i = 0; i < prog->nkids; i++) {
    Node *f = prog->kids[i];
    if (f->k != N_FUNC) continue;
    int idx = -1;
    for (int j = 0; j < nfunc; j++) if (!strcmp(funcnames[j], f->s)) { idx = j; break; }
    resetFuncLocals();
    for (int j = 0; j < f->nkids; j++) { addLocalName(f->kids[j]->s); slotFor(f->kids[j]->s); }
    if (f->a) gencode(&funcs[idx], f->a);
    funcs[idx].nlocals = fslotN;
    emit(&funcs[idx], OP_PUSH, constidx(mkint(0)));
    emit(&funcs[idx], OP_RET, 0);
    superopt(&funcs[idx]);
  }
  int initidx = -1;
  if (nGNAMES > 0) {
    initidx = nfunc++;
    funcnames[initidx] = strdup("__init");
    resetFuncLocals();
    Func *inf = &funcs[initidx];
    for (int i = 0; i < prog->nkids; i++) {
      Node *st = prog->kids[i];
      if (st->k != N_STATIC) continue;
      genexpr(inf, st->a);
      emit(inf, OP_STOREG, gIdxOf(st->s));
    }
    inf->nlocals = fslotN;
    emit(inf, OP_PUSH, constidx(mkint(0)));
    emit(inf, OP_RET, 0);
    superopt(inf);
  }
  int mainidx = -1;
  for (int i = 0; i < nfunc; i++) if (!strcmp(funcnames[i], "main")) mainidx = i;
  if (mainidx < 0) die("no main function");
  Value args[1];
  if (initidx >= 0) runfunc(initidx, 0, args);
  runfunc(mainidx, 0, args);
  printf("\nexit 0\n");
  return 0;
}
