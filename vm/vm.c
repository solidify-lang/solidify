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
static char includedNames[64][48];
static int nIncluded;

static const char *curFile = "?";
static void loadFile(const char *path) {
  curFile = path;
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
static void expandUses(void) {
  expCap = slen + 70000;
  expWork = malloc((size_t)expCap);
  expOut = malloc((size_t)expCap);
  if (!expWork || !expOut) die("out of memory");
  memcpy(expWork, src, slen + 1);
  for (int pass = 0; pass < 16; pass++) {
    char *p = strstr(expWork, "use \"std/");
    if (!p) break;
    char *q1 = strchr(p, '"');
    char *q2 = q1 ? strchr(q1 + 1, '"') : NULL;
    if (!q1 || !q2) die("malformed use statement");
    char pathbuf[96];
    size_t plen = (size_t)(q2 - q1 - 1);
    if (plen >= sizeof(pathbuf)) die("use path too long");
    memcpy(pathbuf, q1 + 1, plen); pathbuf[plen] = 0;
    const char *name = pathbuf + 4;
    char modname[48];
    size_t nlen = strlen(name);
    if (nlen >= sizeof(modname)) die("module name too long");
    strcpy(modname, name);
    char *dot = strstr(modname, ".sld");
    if (dot) *dot = 0;
    char *semi = strchr(q2, ';');
    if (!semi) die("malformed use statement");
    const char *repl = "";
    char replbuf[8192];
    if (!alreadyIncluded(modname)) {
      if (nIncluded >= 64) die("too many modules");
      strcpy(includedNames[nIncluded++], modname);
      const char *content = findStdSource(modname);
      if (!content) die("unknown std module in use statement");
      size_t clen = strlen(content);
      if (clen >= sizeof(replbuf)) die("std module too large");
      memcpy(replbuf, content, clen + 1);
      repl = replbuf;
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
      long long v = 0;
      while (i < slen && (isdigit((unsigned char)src[i]) || src[i] == '_')) {
        if (src[i] != '_') v = v * 10 + (src[i] - '0');
        i++;
      }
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
  N_STRUCTLIT, N_MATCH, N_MATCHARM, N_STATIC, N_ASSIGNFIELD, N_ASSIGNPTR } NodeKind;

typedef struct Node Node;
struct Node {
  NodeKind k;
  char s[200];
  long long n;
  Node *a, *b, *c;
  Node *kids[512];
  int nkids;
};

static Node *newnode(NodeKind k) {
  Node *p = calloc(1, sizeof(Node)); p->k = k; return p;
}
static void addkid(Node *p, Node *k) { if (p->nkids >= 512) die("too many child nodes"); p->kids[p->nkids++] = k; }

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
      if (eat(":")) { while (!at("=") && cur()->k != TK_EOF) tp++; }
      expect("="); s->a = expr(); expect(";");
    } else if (eat("return")) {
      s = newnode(N_RET);
      if (!at(";")) s->a = expr();
      expect(";");
    } else if (eat("if")) {
      s = parseIfRest();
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

typedef struct { char *name; char **fields; int nfields; } TypeInfo;
static TypeInfo typeReg[256];
static int nTypeReg;
typedef struct { char *name; char *owner; int id; int arity; } TagInfo;
static TagInfo tagReg[512];
static int nTagReg;

static int findTypeIdx(const char *n) {
  for (int i = 0; i < nTypeReg; i++) if (!strcmp(typeReg[i].name, n)) return i;
  return -1;
}
static void regType(const char *name, char **fields, int nf) {
  if (findTypeIdx(name) >= 0 || nTypeReg >= 256) return;
  TypeInfo *t = &typeReg[nTypeReg++];
  t->name = strdup(name);
  t->nfields = nf;
  t->fields = malloc(sizeof(char *) * (size_t)(nf > 0 ? nf : 1));
  if (!t->fields) die("out of memory");
  for (int i = 0; i < nf; i++) t->fields[i] = fields[i];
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
static void regTag(const char *name, const char *owner, int arity) {
  if (nTagReg >= 512) die("too many enum variants");
  int id = 0;
  for (int i = 0; i < nTagReg; i++) if (!strcmp(tagReg[i].owner, owner)) id++;
  TagInfo *t = &tagReg[nTagReg++];
  t->name = strdup(name);
  t->owner = strdup(owner);
  t->id = id;
  t->arity = arity;
}
static void skipTypeUntil(const char *a, const char *b) {
  int depth = 0;
  while (cur()->k != TK_EOF) {
    if (depth == 0 && (!strcmp(cur()->s, a) || (b && !strcmp(cur()->s, b)))) break;
    if (at("[") || at("(")) depth++;
    else if (at("]") || at(")")) { if (!depth) break; depth--; }
    tp++;
  }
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
    if (eat(":")) skipTypeUntil(",", ")");
    addkid(f, par);
    if (!eat(",")) break;
  }
  expect(")");
  if (eat("->")) { while (!at("{") && !at(";") && cur()->k != TK_EOF) tp++; }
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
    char *fields[64]; int nf = 0;
    while (!at("}") && cur()->k != TK_EOF) {
      eat("export");
      char fname[200]; strcpy(fname, cur()->s); tp++;
      expect(":");
      skipTypeUntil(",", "}");
      if (nf < 64) fields[nf++] = strdup(fname);
      if (!eat(",")) break;
    }
    expect("}");
    eat(";");
    regType(tname, fields, nf);
  } else if (eat("enum")) {
    regType(tname, NULL, 0);
    expect("{");
    while (!at("}") && cur()->k != TK_EOF) {
      char tag[200]; strcpy(tag, cur()->s); tp++;
      int arity = 0;
      if (eat("(")) {
        while (!at(")") && cur()->k != TK_EOF) {
          tp++;
          expect(":");
          skipTypeUntil(",", ")");
          arity++;
          if (!eat(",")) break;
        }
        expect(")");
      }
      regTag(tag, tname, arity);
      if (!eat(",")) break;
    }
    expect("}");
    eat(";");
  } else {
    while (!at(";") && cur()->k != TK_EOF) tp++;
    eat(";");
    regType(tname, NULL, 0);
  }
}
static void parseClassDecl(Node *prog) {
  tp++;
  char cname[200]; strcpy(cname, cur()->s); tp++;
  expect("{");
  char *fields[64]; int nf = 0;
  while (!at("}") && cur()->k != TK_EOF) {
    if (at("func")) { tp++; addkid(prog, parseFuncRest(cname)); continue; }
    eat("export");
    char fname[200]; strcpy(fname, cur()->s); tp++;
    expect(":");
    skipTypeUntil(";", ",");
    if (nf < 64) fields[nf++] = strdup(fname);
    eat(";"); eat(",");
  }
  expect("}");
  eat(";");
  regType(cname, fields, nf);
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
  if (eat(":")) skipTypeUntil("=", NULL);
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
  OP_LOADG, OP_STOREG, OP_NOT
};

typedef struct { int op; int a; int b; } Ins;
typedef struct { Ins *code; int n; int cap; char *params[64]; int nparams; } Func;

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
  growCode(f); f->code[f->n].op = op; f->code[f->n].a = a; f->code[f->n].b = 0; f->n++; }
static void emit2(Func *f, int op, int a, int b) {
  growCode(f); f->code[f->n].op = op; f->code[f->n].a = a; f->code[f->n].b = b; f->n++; }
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
static void emitLoadVar(Func *f, const char *n) {
  if (isLocalNameC(n)) emit(f, OP_LOAD, nameidx(n));
  else if (isGlobalName(n)) emit(f, OP_LOADG, gIdxOf(n));
  else emit(f, OP_LOAD, nameidx(n));
}
static void emitStoreVar(Func *f, const char *n) {
  if (isLocalNameC(n)) emit(f, OP_STORE, nameidx(n));
  else if (isGlobalName(n)) emit(f, OP_STOREG, gIdxOf(n));
  else emit(f, OP_STORE, nameidx(n));
}

static void genexpr(Func *f, Node *n) {
  if (!n) { emit(f, OP_PUSH, constidx(mkint(0))); return; }
  switch (n->k) {
    case N_NUM: emit(f, OP_PUSH, constidx(mkint(n->n))); return;
    case N_STR: emit(f, OP_PUSH, constidx(mkstr(n->s))); return;
    case N_VAR: {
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
          else emit(f, OP_ADDR, nameidx(n->a->s));
          return;
        }
        if (n->a->k == N_MEMBER) { genexpr(f, n->a->a); emit(f, OP_ADDRFIELD, nameidx(n->a->s)); return; }
        if (n->a->k == N_INDEX) { genexpr(f, n->a->a); genexpr(f, n->a->b); emit(f, OP_ADDRIDX, 0); return; }
        die("address-of requires a variable, field, or index");
      }
      if (!strcmp(n->s, "not")) { genexpr(f, n->a); emit(f, OP_NOT, 0); return; }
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
static void gencode(Func *f, Node *n) {
  switch (n->k) {
    case N_BLOCK:
      for (int i = 0; i < n->nkids; i++) gencode(f, n->kids[i]);
      return;
    case N_LET: genexpr(f, n->a); emit(f, OP_STORE, nameidx(n->s)); addLocalName(n->s); return;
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
        int ta = nameidx("__ixarr"), ti = nameidx("__ixidx");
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
      int it = nameidx("__it");
      int svB = vmNBrk, svC = vmNCont;
      genexpr(f, n->a); emit(f, OP_ITSTART, 0); emit(f, OP_STORE, it);
      int start = f->n;
      emit(f, OP_LOAD, it);
      int j;
      if (n->c) {
        emit(f, OP_ITNEXTIDX, 0); j = emitj(f, OP_JZ);
        emit(f, OP_STORE, nameidx(n->c->s));
        emit(f, OP_STORE, nameidx(n->s));
      } else {
        emit(f, OP_ITNEXT, 0); j = emitj(f, OP_JZ);
        emit(f, OP_STORE, nameidx(n->s));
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
      int tmp = nameidx(buf);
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
          emit(f, OP_STORE, nameidx(arm->a->s));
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
        int ta = nameidx("__ixarr");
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
static int itlo[256], ithi[256], itidx[256], nit;
static Value *itArr[256];
static unsigned char itUsed[256];

static void push(Value v) { if (!stack) { stack = malloc(sizeof(Value) * 65536); if (!stack) die("out of memory"); } if (sp >= 65536) die("stack overflow"); stack[sp++] = v; }
static Value pop(void) { if (sp <= 0) die("stack underflow"); return stack[--sp]; }
static long long asint(Value v) { return v.k == V_INT ? v.i : (long long)(intptr_t)v.s; }
static unsigned char *vmMem;
static size_t vmBump;
static unsigned char *vmAlloc(long long n) {
  if (!vmMem) { vmMem = malloc(1 << 24); if (!vmMem) die("out of memory"); }
  if (n < 0) die("negative allocation size");
  size_t need = ((size_t)n + 15) & ~(size_t)15;
  if (vmBump + need > sizeof(vmMem)) die("out of memory");
  unsigned char *p = vmMem + vmBump;
  vmBump += need;
  return p;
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
  Frame *fr = &frames[nf++];
  fr->f = f; fr->ip = 0; fr->base = sp; sp += 512;
  for (int i = 0; i < argc; i++) push(args[i]);
  int locals[512]; int nlocals = 0;
  if (f->nparams > 512) die("too many parameters");
  for (int i = 0; i < f->nparams && i < 64; i++) { locals[nlocals] = nameidx(f->params[i]); stack[fr->base + nlocals] = i < argc ? args[i] : mkint(0); nlocals++; }
  while (1) {
    Ins in = f->code[fr->ip++];
    switch (in.op) {
      case OP_PUSH: push(consts[in.a]); break;
      case OP_LOAD: {
        int found = 0;
        for (int i = nlocals - 1; i >= 0; i--) if (locals[i] == in.a) { push(stack[fr->base + i]); found = 1; break; }
        if (!found) push(mkint(0));
        break;
      }
      case OP_STORE: {
        int found = 0;
        for (int i = 0; i < nlocals; i++) if (locals[i] == in.a) { stack[fr->base + i] = pop(); found = 1; break; }
        if (!found) { if (nlocals >= 512) die("too many locals"); locals[nlocals++] = in.a; stack[fr->base + nlocals - 1] = pop(); }
        break;
      }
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
      case OP_ADDR: {
        int slot = -1;
        for (int i = 0; i < nlocals; i++) if (locals[i] == in.a) slot = i;
        if (slot < 0) die("address of unknown local");
        push(mkint((long long)(intptr_t)&stack[fr->base + slot]));
        break;
      }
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
  for (int i = 0; i < prog->nkids; i++)
    if (prog->kids[i]->k == N_STATIC) gIdxOf(prog->kids[i]->s);
  for (int i = 0; i < prog->nkids; i++) {
    Node *f = prog->kids[i];
    if (f->k != N_FUNC) continue;
    int exists = -1;
    for (int j = 0; j < nfunc; j++) if (!strcmp(funcnames[j], f->s)) exists = j;
    if (exists >= 0) {
      if (!f->a) continue;
      nLocalNames = 0;
      for (int j = 0; j < f->nkids; j++) addLocalName(f->kids[j]->s);
      gencode(&funcs[exists], f->a);
      emit(&funcs[exists], OP_PUSH, constidx(mkint(0)));
      emit(&funcs[exists], OP_RET, 0);
      continue;
    }
    int idx = nfunc++;
    funcnames[idx] = strdup(f->s);
    for (int j = 0; j < f->nkids; j++) funcs[idx].params[funcs[idx].nparams++] = strdup(f->kids[j]->s);
    nLocalNames = 0;
    for (int j = 0; j < f->nkids; j++) addLocalName(f->kids[j]->s);
    if (f->a) gencode(&funcs[idx], f->a);
    emit(&funcs[idx], OP_PUSH, constidx(mkint(0)));
    emit(&funcs[idx], OP_RET, 0);
  }
  int initidx = -1;
  if (nGNAMES > 0) {
    initidx = nfunc++;
    funcnames[initidx] = strdup("__init");
    nLocalNames = 0;
    Func *inf = &funcs[initidx];
    for (int i = 0; i < prog->nkids; i++) {
      Node *st = prog->kids[i];
      if (st->k != N_STATIC) continue;
      genexpr(inf, st->a);
      emit(inf, OP_STOREG, gIdxOf(st->s));
    }
    emit(inf, OP_PUSH, constidx(mkint(0)));
    emit(inf, OP_RET, 0);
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
