#define _GNU_SOURCE
#include <inttypes.h>
#include <pthread.h>
#include <unistd.h>
#include <stdatomic.h>
#include <time.h>
#include <sched.h>
#define main vm_interpreter_main_unused
#include "vm.c"
#undef main

#define NREGS 256

enum {
  R_MOV = 1, R_MOVI, R_STR, R_ADD, R_SUB, R_MUL, R_DIV, R_MOD,
  R_EQ, R_NE, R_LT, R_LE, R_GT, R_GE,
  R_BAND, R_BOR, R_BXOR, R_SHL, R_SHR,
  R_NEG, R_NOT, R_BNOT,
  R_JMP, R_JZ, R_JNZ,
  R_CALL, R_RET, R_HALT,
  R_PRINT, R_PRINTLN, R_PRINTINT,
  R_ITSTART, R_ITNEXT,
  R_LOADG, R_STOREG,
  R_ADDI, R_SUBI, R_MULI,
  R_CMPJMP, R_CMPJMI,
  R_CALLADJ, R_RETOP,
  R_PEEK8, R_POKE8, R_PEEK32, R_POKE32, R_PEEK64, R_POKE64,
  R_ALLOC, R_COPY, R_LEN, R_EXIT, R_WRITE,
  R_ARRNEW, R_ARRPUSH, R_ARREXTEND, R_IDXGET, R_IDXSET, R_SLICE, R_ITSTARTA, R_ITNEXTA,
  R_BANDI, R_BORI, R_BXORI, R_SHLI, R_SHRI,
  R_ITEND,
  R_RECNEW, R_RECPUSH, R_FIELD, R_FIELDSET, R_ENUM, R_TAGEQ, R_PAYLOAD, R_CALLM,
  R_DEREF, R_DEREFSET, R_ADDR, R_ADDRFIELD, R_ADDRIDX
};

typedef struct { uint8_t op, a, b, c; uint32_t x; int64_t imm; } RIns;
typedef struct { RIns *code; int n; int cap; char *name; int argc; } RFunc;

static RFunc rf[256];
static int nrf;
static char *rstr[512];
static int nrstr;
static _Atomic int64_t globals[256];
static char *gNamesR[256];
static int nGNamesR;

typedef struct { char *name; int reg; int global; } RBind;
static RBind rb[512];
static int nrb;
static int nextReg;
static int matchCtrR, forCtrR;
static int curFn;
static int breakPatch[8192], nBreak, contPatch[8192], nCont;

static void rdie(const char *s) { fprintf(stderr, "rvm: %s\n", s); exit(1); }
static int rstridx(const char *s) {
  for (int i = 0; i < nrstr; i++) if (!strcmp(rstr[i], s)) return i;
  if (nrstr >= 512) rdie("too many strings");
  rstr[nrstr] = strdup(s);
  return nrstr++;
}
static int freeFlag[NREGS], freeList[NREGS], nfree;
static int allocLog[8192], nAllocLog;
static int regIsBound(int r) {
  for (int i = 0; i < nrb; i++) if (!rb[i].global && rb[i].reg == r) return 1;
  return 0;
}
static void sweepRegs(void) {
  for (int i = 0; i < nAllocLog; i++) {
    int r = allocLog[i];
    if (r > 0 && r < NREGS && !freeFlag[r] && !regIsBound(r)) { freeFlag[r] = 1; freeList[nfree++] = r; }
  }
  nAllocLog = 0;
}
static void freeReg(int r) {
  if (r > 0 && r < NREGS && !freeFlag[r] && !regIsBound(r)) { freeFlag[r] = 1; freeList[nfree++] = r; }
}
static int newreg(void) {
  if (nfree > 0) {
    int r = freeList[--nfree]; freeFlag[r] = 0;
    if (nAllocLog < 8192) allocLog[nAllocLog++] = r;
    return r;
  }
  if (nextReg >= NREGS) rdie("register pressure: spill not implemented");
  int r = nextReg++;
  if (nAllocLog < 8192) allocLog[nAllocLog++] = r;
  return r;
}
static int findbind(const char *name) {
  for (int i = nrb - 1; i >= 0; i--) if (!strcmp(rb[i].name, name)) return i;
  return -1;
}
static int bindreg(const char *name, int reg) {
  if (nrb >= 512) rdie("too many bindings");
  rb[nrb].name = strdup(name);
  rb[nrb].reg = reg;
  rb[nrb].global = 0;
  return nrb++;
}
static void rem(int op, int a, int b, int c, uint32_t x, int64_t imm) {
  RFunc *f = &rf[curFn];
  if (f->n >= f->cap) {
    int ncap = f->cap ? f->cap * 2 : 1024;
    RIns *nc = realloc(f->code, sizeof(RIns) * (size_t)ncap);
    if (!nc) rdie("out of memory");
    f->code = nc; f->cap = ncap;
  }
  RIns *p = &f->code[f->n++];
  p->op = op; p->a = a; p->b = b; p->c = c; p->x = x; p->imm = imm;
}
static int remj(int op, int a) { rem(op, a, 0, 0, 0, 0); return rf[curFn].n - 1; }
static void rpatch(int at, int target) { rf[curFn].code[at].x = (uint32_t)target; }

static int rexpr(Node *);

static int cmpkind(const char *s) {
  if (!strcmp(s, "==")) return 0;
  if (!strcmp(s, "!=")) return 1;
  if (!strcmp(s, "<")) return 2;
  if (!strcmp(s, "<=")) return 3;
  if (!strcmp(s, ">")) return 4;
  if (!strcmp(s, ">=")) return 5;
  return -1;
}
static int immopfor(const char *s) {
  if (!strcmp(s, "+")) return R_ADDI;
  if (!strcmp(s, "-")) return R_SUBI;
  if (!strcmp(s, "*")) return R_MULI;
  if (!strcmp(s, "&")) return R_BANDI;
  if (!strcmp(s, "|")) return R_BORI;
  if (!strcmp(s, "^")) return R_BXORI;
  return 0;
}
static int log2pow2(long long v) {
  if (v <= 0) return -1;
  int l = 0;
  while (((v >> l) & 1) == 0) l++;
  return (v >> l) == 1 ? l : -1;
}
/* Emit a fused compare-and-jump-if-false for a comparison condition.
   Returns instruction index to patch, or -1 if not fusable. */
static int fusedCondJump(Node *cond) {
  if (!cond || cond->k != N_BIN) return -1;
  int kind = cmpkind(cond->s);
  if (kind < 0) return -1;
  if (cond->b && cond->b->k == N_NUM) {
    int l = rexpr(cond->a);
    rem(R_CMPJMI, l, 0, kind + 16, 0, cond->b->n);
    return rf[curFn].n - 1;
  }
  int l = rexpr(cond->a);
  int r = rexpr(cond->b);
  rem(R_CMPJMP, l, r, kind + 16, 0, 0);
  return rf[curFn].n - 1;
}



static int globalFor(const char *name) {
  int bi = findbind(name);
  if (bi >= 0 && rb[bi].global) return rb[bi].reg;
  for (int i = 0; i < nGNamesR; i++) if (!strcmp(gNamesR[i], name)) {
    if (bi < 0) { bindreg(name, i); rb[nrb - 1].global = 1; }
    return i;
  }
  if (nGNamesR >= 256) rdie("too many globals");
  int g = nGNamesR++;
  gNamesR[g] = strdup(name);
  if (bi < 0) { bindreg(name, g); rb[nrb - 1].global = 1; }
  return g;
}

static int revalName(const char *name) {
  int bi = findbind(name);
  if (bi >= 0) {
    if (rb[bi].global) { int r = newreg(); rem(R_LOADG, r, 0, 0, (uint32_t)rb[bi].reg, 0); return r; }
    return rb[bi].reg;
  }
  for (int i = 0; i < nGNamesR; i++) if (!strcmp(gNamesR[i], name)) {
    int r = newreg(); rem(R_LOADG, r, 0, 0, (uint32_t)i, 0); return r;
  }
  int r = newreg(); rem(R_MOVI, r, 0, 0, 0, 0); return r;
}

static void rstoreName(const char *name, int src) {
  int bi = findbind(name);
  if (bi >= 0) {
    if (rb[bi].global) rem(R_STOREG, src, 0, 0, (uint32_t)rb[bi].reg, 0);
    else rem(R_MOV, rb[bi].reg, src, 0, 0, 0);
    return;
  }
  int g = globalFor(name);
  rem(R_STOREG, src, 0, 0, (uint32_t)g, 0);
}

static int rbinop(const char *s) {
  if (!strcmp(s, "+")) return R_ADD;
  if (!strcmp(s, "-")) return R_SUB;
  if (!strcmp(s, "*")) return R_MUL;
  if (!strcmp(s, "/")) return R_DIV;
  if (!strcmp(s, "%")) return R_MOD;
  if (!strcmp(s, "==")) return R_EQ;
  if (!strcmp(s, "!=")) return R_NE;
  if (!strcmp(s, "<")) return R_LT;
  if (!strcmp(s, "<=")) return R_LE;
  if (!strcmp(s, ">")) return R_GT;
  if (!strcmp(s, ">=")) return R_GE;
  if (!strcmp(s, "&")) return R_BAND;
  if (!strcmp(s, "|")) return R_BOR;
  if (!strcmp(s, "^")) return R_BXOR;
  if (!strcmp(s, "<<")) return R_SHL;
  if (!strcmp(s, ">>")) return R_SHR;
  return 0;
}

static int rexpr(Node *n) {
  if (!n) { int r = newreg(); rem(R_MOVI, r, 0, 0, 0, 0); return r; }
  switch (n->k) {
    case N_NUM: { int r = newreg(); rem(R_MOVI, r, 0, 0, 0, n->n); return r; }
    case N_STR: { int r = newreg(); rem(R_STR, r, 0, 0, (uint32_t)rstridx(n->s), 0); return r; }
    case N_VAR: {
      if (!strcmp(n->s, "true") || !strcmp(n->s, "false")) {
        int dst = newreg();
        rem(R_MOVI, dst, 0, 0, 0, !strcmp(n->s, "true") ? 1 : 0);
        return dst;
      }
      int tg = findTagIdx(n->s);
      if (tg >= 0 && tagReg[tg].arity == 0) { int dst = newreg(); rem(R_ENUM, dst, 0, 0, tg, 0); return dst; }
      return revalName(n->s);
    }
    case N_UN: {
      if (!strcmp(n->s, "*")) {
        int v = rexpr(n->a);
        int r = newreg();
        rem(R_DEREF, r, v, 0, 0, 0);
        return r;
      }
      if (!strcmp(n->s, "&")) {
        if (n->a->k == N_VAR) {
          int bi = findbind(n->a->s);
          if (bi >= 0 && rb[bi].global) rdie("address of a global is not supported in register VM");
          int src = bi >= 0 ? rb[bi].reg : revalName(n->a->s);
          int dst = newreg();
          rem(R_ADDR, dst, src, 0, 0, 0);
          return dst;
        }
        if (n->a->k == N_MEMBER) {
          int base = rexpr(n->a->a);
          int dst = newreg();
          rem(R_ADDRFIELD, dst, base, 0, nameidx(n->a->s), 0);
          return dst;
        }
        if (n->a->k == N_INDEX) {
          int base = rexpr(n->a->a);
          int idx = rexpr(n->a->b);
          int dst = newreg();
          rem(R_ADDRIDX, dst, base, idx, 0, 0);
          return dst;
        }
        rdie("address-of requires a variable, field, or index");
      }
      int v = rexpr(n->a);
      int r = newreg();
      if (!strcmp(n->s, "-")) rem(R_NEG, r, v, 0, 0, 0);
      else if (!strcmp(n->s, "not")) rem(R_NOT, r, v, 0, 0, 0);
      else rem(R_BNOT, r, v, 0, 0, 0);
      return r;
    }
    case N_BIN: {
      if (!strcmp(n->s, "and") || !strcmp(n->s, "&&")) {
        int out = newreg();
        int l = rexpr(n->a);
        int j = remj(R_JZ, l);
        int rr = rexpr(n->b);
        rem(R_MOV, out, rr, 0, 0, 0);
        int end = remj(R_JMP, 0);
        rpatch(j, rf[curFn].n);
        rem(R_MOVI, out, 0, 0, 0, 0);
        rpatch(end, rf[curFn].n);
        return out;
      }
      if (!strcmp(n->s, "or") || !strcmp(n->s, "||")) {
        int out = newreg();
        int l = rexpr(n->a);
        int j = remj(R_JNZ, l);
        int rr = rexpr(n->b);
        rem(R_MOV, out, rr, 0, 0, 0);
        int end = remj(R_JMP, 0);
        rpatch(j, rf[curFn].n);
        rem(R_MOVI, out, 0, 0, 0, 1);
        rpatch(end, rf[curFn].n);
        return out;
      }
      if (!strcmp(n->s, "..")) {
        rdie("rvm: range value outside for-loop is not supported");
      }
      int iop = immopfor(n->s);
      if (n->b && n->b->k == N_NUM && !strcmp(n->s, "*")) {
        int lg = log2pow2(n->b->n);
        if (lg >= 0) {
          int l = rexpr(n->a);
          int out = newreg();
          rem(R_SHLI, out, l, 0, 0, lg);
          return out;
        }
      }
      if (n->b && n->b->k == N_NUM && !strcmp(n->s, "<<")) {
        int l = rexpr(n->a);
        int out = newreg();
        rem(R_SHLI, out, l, 0, 0, n->b->n);
        return out;
      }
      if (n->b && n->b->k == N_NUM && !strcmp(n->s, ">>")) {
        int l = rexpr(n->a);
        int out = newreg();
        rem(R_SHRI, out, l, 0, 0, n->b->n);
        return out;
      }
      if (iop && n->b && n->b->k == N_NUM) {
        int l = rexpr(n->a);
        int out = newreg();
        rem(iop, out, l, 0, 0, n->b->n);
        return out;
      }
      if (iop && n->a && n->a->k == N_NUM &&
          (!strcmp(n->s, "+") || !strcmp(n->s, "*") || !strcmp(n->s, "&") ||
           !strcmp(n->s, "|") || !strcmp(n->s, "^"))) {
        int r = rexpr(n->b);
        int out = newreg();
        rem(iop, out, r, 0, 0, n->a->n);
        return out;
      }
      int op = rbinop(n->s);
      if (!op) rdie("bad operator");
      int l = rexpr(n->a), rgt = rexpr(n->b);
      int out = newreg();
      rem(op, out, l, rgt, 0, 0);
      return out;
    }
    case N_CALL: {
      const char *nm = n->s;
      if (!strcmp(nm, "$print") || !strcmp(nm, "print")) {
        int v = rexpr(n->kids[0]); rem(R_PRINT, v, 0, 0, 0, 0);
        int zero = newreg(); rem(R_MOVI, zero, 0, 0, 0, 0); return zero;
      }
      if (!strcmp(nm, "$println") || !strcmp(nm, "println")) {
        int v = rexpr(n->kids[0]); rem(R_PRINTLN, v, 0, 0, 0, 0);
        int zero = newreg(); rem(R_MOVI, zero, 0, 0, 0, 0); return zero;
      }
      if (!strcmp(nm, "print_int")) {
        int v = rexpr(n->kids[0]); rem(R_PRINTINT, v, 0, 0, 0, 0);
        int zero = newreg(); rem(R_MOVI, zero, 0, 0, 0, 0); return zero;
      }
      if (!strcmp(nm, "$add_wrap")) {
        int a = rexpr(n->kids[0]), b = rexpr(n->kids[1]); int r = newreg(); rem(R_ADD, r, a, b, 0, 0); return r;
      }
      if (!strcmp(nm, "$sub_wrap")) {
        int a = rexpr(n->kids[0]), b = rexpr(n->kids[1]); int r = newreg(); rem(R_SUB, r, a, b, 0, 0); return r;
      }
      if (!strcmp(nm, "$mul_wrap")) {
        int a = rexpr(n->kids[0]), b = rexpr(n->kids[1]); int r = newreg(); rem(R_MUL, r, a, b, 0, 0); return r;
      }
      if (!strcmp(nm, "$write")) {
        int buf = rexpr(n->kids[1]); int cnt = rexpr(n->kids[2]); rem(R_WRITE, buf, cnt, 0, 0, 0);
        int zero = newreg(); rem(R_MOVI, zero, 0, 0, 0, 0); return zero;
      }
      if (!strcmp(nm, "$peek8")) { int p = rexpr(n->kids[0]); int r = newreg(); rem(R_PEEK8, r, p, 0, 0, 0); return r; }
      if (!strcmp(nm, "$poke8")) { int p = rexpr(n->kids[0]); int v = rexpr(n->kids[1]); rem(R_POKE8, p, v, 0, 0, 0); int zero = newreg(); rem(R_MOVI, zero, 0, 0, 0, 0); return zero; }
      if (!strcmp(nm, "$peek32")) { int p = rexpr(n->kids[0]); int r = newreg(); rem(R_PEEK32, r, p, 0, 0, 0); return r; }
      if (!strcmp(nm, "$poke32")) { int p = rexpr(n->kids[0]); int v = rexpr(n->kids[1]); rem(R_POKE32, p, v, 0, 0, 0); int zero = newreg(); rem(R_MOVI, zero, 0, 0, 0, 0); return zero; }
      if (!strcmp(nm, "$peek64")) { int p = rexpr(n->kids[0]); int r = newreg(); rem(R_PEEK64, r, p, 0, 0, 0); return r; }
      if (!strcmp(nm, "$poke64")) { int p = rexpr(n->kids[0]); int v = rexpr(n->kids[1]); rem(R_POKE64, p, v, 0, 0, 0); int zero = newreg(); rem(R_MOVI, zero, 0, 0, 0, 0); return zero; }
      if (!strcmp(nm, "$alloc")) { int sz = rexpr(n->kids[0]); int r = newreg(); rem(R_ALLOC, r, sz, 0, 0, 0); return r; }
      if (!strcmp(nm, "$push")) {
        int arr = rexpr(n->kids[0]); int v = rexpr(n->kids[1]);
        int out = newreg();
        rem(R_ARREXTEND, out, arr, v, 0, 0);
        return out;
      }
      if (!strcmp(nm, "$copy")) { int d = rexpr(n->kids[0]); int src = rexpr(n->kids[1]); int cnt = rexpr(n->kids[2]); rem(R_COPY, d, src, cnt, 0, 0); int zero = newreg(); rem(R_MOVI, zero, 0, 0, 0, 0); return zero; }
      if (!strcmp(nm, "$len")) { int v = rexpr(n->kids[0]); int r = newreg(); rem(R_LEN, r, v, 0, 0, 0); return r; }
      if (!strcmp(nm, "$exit")) { int v = rexpr(n->kids[0]); rem(R_EXIT, v, 0, 0, 0, 0); int zero = newreg(); rem(R_MOVI, zero, 0, 0, 0, 0); return zero; }
      if (!strcmp(nm, "$open")) { rexpr(n->kids[0]); rexpr(n->kids[1]); rexpr(n->kids[2]); int r = newreg(); rem(R_MOVI, r, 0, 0, 0, -1); return r; }
      if (!strcmp(nm, "$close")) { rexpr(n->kids[0]); int r = newreg(); rem(R_MOVI, r, 0, 0, 0, 0); return r; }
      if (!strcmp(nm, "$read")) { rexpr(n->kids[0]); rexpr(n->kids[1]); rexpr(n->kids[2]); int r = newreg(); rem(R_MOVI, r, 0, 0, 0, -1); return r; }
      if (n->a && n->a->k == N_MEMBER && n->a->a && n->a->a->k == N_VAR) {
        int tg = findTagInType(n->a->a->s, n->s);
        if (tg >= 0) {
          int argc2 = n->nkids;
          if (argc2 > 8) rdie("too many enum payloads");
          uint64_t pk = 0;
          for (int i = 0; i < argc2; i++) {
            int v = rexpr(n->kids[i]);
            pk |= ((uint64_t)(v & 255)) << (8 * i);
          }
          int dst = newreg();
          rem(R_ENUM, dst, argc2, 0, tg, (int64_t)pk);
          return dst;
        }
        const char *owner = n->a->a->s;
        int isType = findTypeIdx(owner) >= 0;
        if (!isType) for (int gi = 0; gi < nTagReg; gi++) if (!strcmp(tagReg[gi].owner, owner)) { isType = 1; break; }
        if (isType) {
          char full[400];
          snprintf(full, sizeof(full), "%s.%s", owner, n->s);
          int fidx = -1;
          for (int j = 0; j < nrf; j++) if (!strcmp(rf[j].name, full)) { fidx = j; break; }
          if (fidx >= 0) {
            int npar = 0, fnd = 0; Type **pars = NULL;
            lookupFuncRet(full, &npar, &pars, &fnd);
            int hasSelf = 0;
            if (fnd && npar > 0 && pars && pars[0] &&
                (pars[0]->kind == TY_PTR || pars[0]->kind == TY_RECORD)) {
              const char *en = (pars[0]->kind == TY_PTR && pars[0]->elem) ? pars[0]->elem->name : pars[0]->name;
              if (en[0] && !strcmp(en, owner)) hasSelf = 1;
            }
            if (!hasSelf) {
              int argc2 = n->nkids;
              if (argc2 > 12) rdie("too many arguments");
              int temps2[12];
              for (int i = 0; i < argc2; i++) temps2[i] = rexpr(n->kids[i]);
              int dest = newreg();
              uint32_t pkx = 0;
              uint64_t pk2 = 0;
              for (int i = 0; i < argc2; i++) {
                if (i < 4) pkx |= ((uint32_t)(temps2[i] & 255)) << (8 * i);
                else pk2 |= ((uint64_t)(temps2[i] & 255)) << (8 * (i - 4));
              }
              rem(R_CALL, fidx, argc2, dest, pkx, (int64_t)pk2);
              return dest;
            }
            rdie("method call on a type name needs an instance receiver");
          }
        }
        int base = rexpr(n->a->a);
        int argc2 = n->nkids;
        if (argc2 > 11) rdie("method calls support at most 11 arguments (receiver shares the call encoding)");
        int temps2[12];
        for (int i = 0; i < argc2; i++) temps2[i] = rexpr(n->kids[i]);
        int dest = newreg();
        uint32_t pkx = 0;
        uint64_t pk2 = ((uint64_t)(base & 255)) << 56;
        for (int i = 0; i < argc2; i++) {
          if (i < 4) pkx |= ((uint32_t)(temps2[i] & 255)) << (8 * i);
          else pk2 |= ((uint64_t)(temps2[i] & 255)) << (8 * (i - 4));
        }
        rem(R_CALLM, nameidx(n->s), argc2, dest, pkx, (int64_t)pk2);
        return dest;
      }
      if (!n->a) {
        int tg = findTagIdx(n->s);
        if (tg >= 0) {
          int argc2 = n->nkids;
          if (argc2 > 8) rdie("too many enum payloads");
          uint64_t pk = 0;
          for (int i = 0; i < argc2; i++) {
            int v = rexpr(n->kids[i]);
            pk |= ((uint64_t)(v & 255)) << (8 * i);
          }
          int dst = newreg();
          rem(R_ENUM, dst, argc2, 0, tg, (int64_t)pk);
          return dst;
        }
      }
      int idx = -1;
      for (int i = 0; i < nrf; i++) if (!strcmp(rf[i].name, nm)) idx = i;
      if (idx < 0) rdie("undefined function");
      int argc = n->nkids;
      if (argc > 12) rdie("too many arguments");
      if (argc == 1 && n->kids[0]->k == N_BIN && n->kids[0]->b && n->kids[0]->b->k == N_NUM &&
          (!strcmp(n->kids[0]->s, "+") || !strcmp(n->kids[0]->s, "-"))) {
        Node *arg = n->kids[0];
        int src = rexpr(arg->a);
        int dest = newreg();
        int64_t delta = arg->b->n;
        if (!strcmp(arg->s, "+")) delta = -delta;
        rem(R_CALLADJ, idx, src, dest, 0, delta);
        return dest;
      }
      int temps[12];
      for (int i = 0; i < argc; i++) temps[i] = rexpr(n->kids[i]);
      int dest = newreg();
      uint32_t packed = 0;
      uint64_t packed2 = 0;
      for (int i = 0; i < argc; i++) {
        if (i < 4) packed |= ((uint32_t)(temps[i] & 255)) << (8 * i);
        else packed2 |= ((uint64_t)(temps[i] & 255)) << (8 * (i - 4));
      }
      rem(R_CALL, idx, argc, dest, packed, (int64_t)packed2);
      return dest;
    }
    case N_ARRAYLIT: {
      int arr = newreg();
      rem(R_ARRNEW, arr, 0, 0, 0, 0);
      for (int i = 0; i < n->nkids; i++) {
        int saved = nextReg;
        int v = rexpr(n->kids[i]);
        rem(R_ARRPUSH, arr, v, 0, 0, 0);
        (void)v;
        for (int r = saved; r < nextReg; r++) freeReg(r);
      }
      return arr;
    }
    case N_INDEX: {
      int base = rexpr(n->a);
      if (n->b->k == N_BIN && !strcmp(n->b->s, "..")) {
        int lo = rexpr(n->b->a), hi = rexpr(n->b->b);
        int dst = newreg();
        rem(R_SLICE, dst, base, lo, hi, 0);
        return dst;
      }
      int idx = rexpr(n->b);
      int dst = newreg();
      rem(R_IDXGET, dst, base, idx, 0, 0);
      return dst;
    }
    case N_MEMBER: {
      int base = rexpr(n->a);
      int dst = newreg();
      if (!strcmp(n->s, "len")) rem(R_LEN, dst, base, 0, 0, 0);
      else rem(R_FIELD, dst, base, 0, nameidx(n->s), 0);
      return dst;
    }
    case N_STRUCTLIT: {
      int ti = findTypeIdx(n->s);
      if (ti < 0) { fprintf(stderr, "rvm: unknown type '%s'\n", n->s); exit(1); }
      int rec = newreg();
      rem(R_RECNEW, rec, ti, 0, 0, 0);
      for (int fi = 0; fi < typeReg[ti].nfields; fi++) {
        Node *found = NULL;
        for (int k = 0; k < n->nkids; k++) if (!strcmp(n->kids[k]->s, typeReg[ti].fields[fi])) found = n->kids[k];
        int saved = nextReg;
        int v;
        if (found) v = rexpr(found->a);
        else { v = newreg(); rem(R_MOVI, v, 0, 0, 0, 0); }
        rem(R_RECPUSH, rec, v, 0, 0, 0);
        (void)v;
        for (int r = saved; r < nextReg; r++) freeReg(r);
      }
      return rec;
    }
    default: rdie("unsupported expression");
  }
  return 0;
}

static void rstmt(Node *n) {
  if (!n) return;
  switch (n->k) {
    case N_BLOCK:
      for (int i = 0; i < n->nkids; i++) { rstmt(n->kids[i]); sweepRegs(); }
      return;
    case N_LET: {
      int v = rexpr(n->a);
      int vr = newreg();
      rem(R_MOV, vr, v, 0, 0, 0);
      bindreg(n->s, vr);
      return;
    }
    case N_EXPRSTMT: rexpr(n->a); return;
    case N_RET: {
      if (n->a && n->a->k == N_BIN && strcmp(n->a->s, "and") && strcmp(n->a->s, "or") && strcmp(n->a->s, "..")) {
        int bop = rbinop(n->a->s);
        if (bop) {
          int l = rexpr(n->a->a);
          int r = rexpr(n->a->b);
          rem(R_RETOP, l, r, bop, 0, 0);
          return;
        }
      }
      int v = rexpr(n->a);
      rem(R_RET, v, 0, 0, 0, 0);
      return;
    }
    case N_IF: {
      int jz = fusedCondJump(n->a);
      if (jz < 0) { int c = rexpr(n->a); jz = remj(R_JZ, c); }
      rstmt(n->b);
      if (n->c) {
        int jend = remj(R_JMP, 0);
        rpatch(jz, rf[curFn].n);
        rstmt(n->c);
        rpatch(jend, rf[curFn].n);
      } else rpatch(jz, rf[curFn].n);
      return;
    }
    case N_LOOP: {
      int start = rf[curFn].n;
      int saveB = nBreak, saveC = nCont;
      rstmt(n->b);
      for (int i = saveC; i < nCont; i++) rpatch(contPatch[i], rf[curFn].n);
      rem(R_JMP, 0, 0, 0, (uint32_t)start, 0);
      for (int i = saveB; i < nBreak; i++) rpatch(breakPatch[i], rf[curFn].n);
      nBreak = saveB; nCont = saveC;
      return;
    }
    case N_WHILE: {
      int start = rf[curFn].n;
      int saveB = nBreak, saveC = nCont;
      int jz = fusedCondJump(n->a);
      if (jz < 0) { int c = rexpr(n->a); jz = remj(R_JZ, c); }
      rstmt(n->b);
      for (int i = saveC; i < nCont; i++) rpatch(contPatch[i], rf[curFn].n);
      if (n->c) rstmt(n->c);
      rem(R_JMP, 0, 0, 0, (uint32_t)start, 0);
      rpatch(jz, rf[curFn].n);
      for (int i = saveB; i < nBreak; i++) rpatch(breakPatch[i], rf[curFn].n);
      nBreak = saveB; nCont = saveC;
      return;
    }
    case N_FOR: {
      int saveB = nBreak, saveC = nCont;
      int lo = 0, hi = 0;
      if (n->a && n->a->k == N_RANGE) { lo = rexpr(n->a->a); hi = rexpr(n->a->b); }
      else {
        int base = rexpr(n->a);
        int state = newreg(), idxR = newreg(), valR = newreg(), contR = newreg();
        { char fb[24]; snprintf(fb, sizeof(fb), "__f%d", forCtrR++); bindreg(fb, state); }
        rem(R_ITSTARTA, base, state, 0, 0, 0);
        int astart = rf[curFn].n;
        rem(R_ITNEXTA, state, idxR, valR, contR, 0);
        int ajz = remj(R_JZ, contR);
        if (n->c) { bindreg(n->s, idxR); bindreg(n->c->s, valR); }
        else bindreg(n->s, valR);
        rstmt(n->b);
        for (int i = saveC; i < nCont; i++) rpatch(contPatch[i], rf[curFn].n);
        rem(R_JMP, 0, 0, 0, (uint32_t)astart, 0);
        { int exitPos = rf[curFn].n; rem(R_ITEND, state, 0, 0, 0, 0);
          rpatch(ajz, exitPos);
          for (int i = saveB; i < nBreak; i++) rpatch(breakPatch[i], exitPos); }
        nBreak = saveB; nCont = saveC;
        return;
      }
      int state = newreg(), idx = newreg(), val = newreg(), cont = newreg();
      { char fb[24]; snprintf(fb, sizeof(fb), "__f%d", forCtrR++); bindreg(fb, state); }
      rem(R_ITSTART, lo, hi, state, 0, 0);
      int start = rf[curFn].n;
      rem(R_ITNEXT, state, idx, val, cont, 0);
      int jz = remj(R_JZ, cont);
      if (n->c) bindreg(n->s, idx), bindreg(n->c->s, val);
      else bindreg(n->s, val);
      rstmt(n->b);
      for (int i = saveC; i < nCont; i++) rpatch(contPatch[i], rf[curFn].n);
      rem(R_JMP, 0, 0, 0, (uint32_t)start, 0);
      { int exitPos = rf[curFn].n; rem(R_ITEND, state, 0, 0, 0, 0);
        rpatch(jz, exitPos);
        for (int i = saveB; i < nBreak; i++) rpatch(breakPatch[i], exitPos); }
      nBreak = saveB; nCont = saveC;
      return;
    }
    case N_DO: {
      int start = rf[curFn].n;
      int saveB = nBreak, saveC = nCont;
      rstmt(n->b);
      for (int i = saveC; i < nCont; i++) rpatch(contPatch[i], rf[curFn].n);
      int jz = fusedCondJump(n->a);
      if (jz < 0) { int c = rexpr(n->a); jz = remj(R_JZ, c); }
      rem(R_JMP, 0, 0, 0, (uint32_t)start, 0);
      rpatch(jz, rf[curFn].n);
      for (int i = saveB; i < nBreak; i++) rpatch(breakPatch[i], rf[curFn].n);
      nBreak = saveB; nCont = saveC;
      return;
    }
    case N_BREAK:
      if (nBreak >= 8192) rdie("too many breaks");
      breakPatch[nBreak++] = remj(R_JMP, 0);
      return;
    case N_CONTINUE:
      if (nCont >= 8192) rdie("too many continues");
      contPatch[nCont++] = remj(R_JMP, 0);
      return;
    case N_ASSIGN: {
      static const int assignROps[] = {0, R_ADD, R_SUB, R_MUL, R_DIV, R_MOD, R_BAND, R_BOR, R_BXOR, R_SHL, R_SHR};
      if (n->n == 0) {
        int v = rexpr(n->b);
        rstoreName(n->a->s, v);
      } else {
        int cur = revalName(n->a->s);
        int rhs = rexpr(n->b);
        int out = newreg();
        rem(assignROps[n->n], out, cur, rhs, 0, 0);
        rstoreName(n->a->s, out);
      }
      return;
    }
    case N_ASSIGNIDX: {
      static const int assignROps2[] = {0, R_ADD, R_SUB, R_MUL, R_DIV, R_MOD, R_BAND, R_BOR, R_BXOR, R_SHL, R_SHR};
      int base = rexpr(n->a->a);
      int idx = rexpr(n->a->b);
      if (n->n == 0) {
        int v = rexpr(n->b);
        rem(R_IDXSET, base, idx, v, 0, 0);
      } else {
        int old = newreg();
        rem(R_IDXGET, old, base, idx, 0, 0);
        int rhs = rexpr(n->b);
        int out = newreg();
        rem(assignROps2[n->n], out, old, rhs, 0, 0);
        rem(R_IDXSET, base, idx, out, 0, 0);
      }
      return;
    }
    case N_MATCH: {
      int subj = rexpr(n->a);
      { char mb[24]; snprintf(mb, sizeof(mb), "__m%d", matchCtrR++); bindreg(mb, subj); }
      int ends[512]; int nends = 0;
      for (int ai = 0; ai < n->nkids; ai++) {
        Node *arm = n->kids[ai];
        int jz = -1;
        if (strcmp(arm->s, "otherwise")) {
          int t = newreg();
          if (arm->s[0] == '#') {
            rem(R_MOVI, t, 0, 0, 0, arm->n);
            int e = newreg();
            rem(R_EQ, e, subj, t, 0, 0);
            jz = remj(R_JZ, e);
          } else {
            int tg = findTagIdx(arm->s);
            if (tg < 0) rdie("unknown match pattern");
            rem(R_TAGEQ, t, subj, 0, tg, 0);
            jz = remj(R_JZ, t);
          }
        }
        if (arm->a) {
          int pl = newreg();
          rem(R_PAYLOAD, pl, subj, 0, 0, 0);
          bindreg(arm->a->s, pl);
        }
        rstmt(arm->b);
        if (nends < 512) ends[nends++] = remj(R_JMP, 0);
        if (jz >= 0) rpatch(jz, rf[curFn].n);
      }
      for (int i = 0; i < nends; i++) rpatch(ends[i], rf[curFn].n);
      return;
    }
    case N_ASSIGNFIELD: {
      static const int assignROps3[] = {0, R_ADD, R_SUB, R_MUL, R_DIV, R_MOD, R_BAND, R_BOR, R_BXOR, R_SHL, R_SHR};
      int base = rexpr(n->a->a);
      if (n->n == 0) {
        int v = rexpr(n->b);
        rem(R_FIELDSET, base, v, 0, nameidx(n->a->s), 0);
      } else {
        int old = newreg();
        rem(R_FIELD, old, base, 0, nameidx(n->a->s), 0);
        int rhs = rexpr(n->b);
        int out = newreg();
        rem(assignROps3[n->n], out, old, rhs, 0, 0);
        rem(R_FIELDSET, base, out, 0, nameidx(n->a->s), 0);
      }
      return;
    }
    case N_ASSIGNPTR: {
      static const int assignROps4[] = {0, R_ADD, R_SUB, R_MUL, R_DIV, R_MOD, R_BAND, R_BOR, R_BXOR, R_SHL, R_SHR};
      int ptr = rexpr(n->a->a);
      if (n->n == 0) {
        int v = rexpr(n->b);
        rem(R_DEREFSET, ptr, v, 0, 0, 0);
      } else {
        int old = newreg();
        rem(R_DEREF, old, ptr, 0, 0, 0);
        int rhs = rexpr(n->b);
        int out = newreg();
        rem(assignROps4[n->n], out, old, rhs, 0, 0);
        rem(R_DEREFSET, ptr, out, 0, 0, 0);
      }
      return;
    }
    default: rdie("unsupported statement");
  }
}

static void compileFunc(Node *f) {
  curFn = -1;
  for (int i = 0; i < nrf; i++) if (!strcmp(rf[i].name, f->s)) { curFn = i; break; }
  if (curFn < 0) { curFn = nrf++; rf[curFn].name = strdup(f->s); }
  rf[curFn].argc = f->nkids;
  nextReg = 1 + f->nkids;
  nrb = 0;
  nfree = 0; nAllocLog = 0;
  memset(freeFlag, 0, sizeof(freeFlag));
  matchCtrR = 0; forCtrR = 0;
  for (int i = 0; i < f->nkids; i++) bindreg(f->kids[i]->s, i + 1);
  for (int gi = 0; gi < nGNamesR; gi++) { int bi = bindreg(gNamesR[gi], gi); rb[bi].global = 1; }
  rstmt(f->a);
  rem(R_MOVI, 1, 0, 0, 0, 0);
  rem(R_RET, 1, 0, 0, 0, 0);
  rem(R_HALT, 0, 0, 0, 0, 0);
}

typedef struct { int64_t len, idx, data; Value *elems; int used; } RIState;
static _Thread_local RIState rist[256];
typedef struct { int64_t regs[NREGS]; uint8_t type[NREGS]; } RFrame;
static _Thread_local RFrame rframes[128];
static _Thread_local int rnf;
static _Thread_local int running;
static _Thread_local uint8_t lastRetType;

static int64_t rv(int r) { return rframes[rnf - 1].regs[r & 255]; }
static void setrv(int r, int64_t v) { int rr = r & 255; if (rr) { rframes[rnf - 1].regs[rr] = v; rframes[rnf - 1].type[rr] = 0; } }
static void setrvstr(int r, int64_t v) { int rr = r & 255; if (rr) { rframes[rnf - 1].regs[rr] = v; rframes[rnf - 1].type[rr] = 1; } }
static void setrvarr(int r, int64_t v) { int rr = r & 255; if (rr) { rframes[rnf - 1].regs[rr] = v; rframes[rnf - 1].type[rr] = 2; } }
static void setrvrec(int r, int64_t v) { int rr = r & 255; if (rr) { rframes[rnf - 1].regs[rr] = v; rframes[rnf - 1].type[rr] = 3; } }
static void setrvenum(int r, int64_t v) { int rr = r & 255; if (rr) { rframes[rnf - 1].regs[rr] = v; rframes[rnf - 1].type[rr] = 4; } }
static void setrvTyped(int r, int64_t v) {
  switch (lastRetType) {
    case 1: setrvstr(r, v); break;
    case 2: setrvarr(r, v); break;
    case 3: setrvrec(r, v); break;
    case 4: setrvenum(r, v); break;
    default: setrv(r, v); break;
  }
}
static Value regValue(int r) {
  int t = rframes[rnf - 1].type[r & 255];
  int64_t v = rframes[rnf - 1].regs[r & 255];
  Value x;
  if (t == 1) { x.k = V_STR; x.i = 0; x.s = (char *)(uintptr_t)v; }
  else if (t == 2) { x.k = V_ARR; x.i = ((VArray *)(uintptr_t)v)->len; x.s = (char *)(uintptr_t)v; }
  else if (t == 3) { x.k = V_REC; x.i = ((VRec *)(uintptr_t)v)->len; x.s = (char *)(uintptr_t)v; }
  else if (t == 4) { x.k = V_ENUM; x.i = ((VEnum *)(uintptr_t)v)->tag; x.s = (char *)(uintptr_t)v; }
  else { x.k = V_INT; x.i = v; x.s = NULL; }
  return x;
}
static void setRegValue(int r, Value v) {
  if (v.k == V_STR) setrvstr(r, (int64_t)(intptr_t)v.s);
  else if (v.k == V_ARR) setrvarr(r, (int64_t)(intptr_t)v.s);
  else if (v.k == V_REC) setrvrec(r, (int64_t)(intptr_t)v.s);
  else if (v.k == V_ENUM) setrvenum(r, (int64_t)(intptr_t)v.s);
  else setrv(r, v.i);
}

static pthread_mutex_t printMutex = PTHREAD_MUTEX_INITIALIZER;
static void printValueLocked(Value v) {
  if (v.k == V_STR) fputs(v.s, stdout);
  else if (v.k == V_ARR) {
    VArray *a = (VArray *)v.s;
    putchar('[');
    for (int i = 0; i < a->len; i++) {
      if (i) fputs(", ", stdout);
      printValueLocked(a->elems[i]);
    }
    putchar(']');
  } else if (v.k == V_REC) {
    VRec *r = (VRec *)v.s;
    int ti = findTypeIdx(r->type);
    printf("%s{", r->type);
    for (int i = 0; i < r->len; i++) {
      if (i) fputs(", ", stdout);
      if (ti >= 0) printf("%s=", typeReg[ti].fields[i]);
      printValueLocked(r->elems[i]);
    }
    putchar('}');
  } else if (v.k == V_ENUM) {
    VEnum *e = (VEnum *)v.s;
    printf("%s", tagReg[e->tag].name);
    if (e->n > 0) {
      putchar('(');
      for (int i = 0; i < e->n; i++) {
        if (i) fputs(", ", stdout);
        printValueLocked(e->vals[i]);
      }
      putchar(')');
    }
  } else printf("%" PRId64, (int64_t)v.i);
}
static void rprint(int64_t v, int nl, int type) {
  pthread_mutex_lock(&printMutex);
  if (type == 1) fputs((char *)(intptr_t)v, stdout);
  else if (type == 2) {
    Value x; x.k = V_ARR; x.i = ((VArray *)(uintptr_t)v)->len; x.s = (char *)(uintptr_t)v;
    printValueLocked(x);
  } else if (type == 3) {
    Value x; x.k = V_REC; x.i = ((VRec *)(uintptr_t)v)->len; x.s = (char *)(uintptr_t)v;
    printValueLocked(x);
  } else if (type == 4) {
    Value x; x.k = V_ENUM; x.i = ((VEnum *)(uintptr_t)v)->tag; x.s = (char *)(uintptr_t)v;
    printValueLocked(x);
  }
  else printf("%" PRId64, v);
  if (nl) putchar('\n');
  pthread_mutex_unlock(&printMutex);
}

static int64_t binopval(int op, int64_t a, int64_t b) {
  switch (op) {
    case R_ADD: return a + b;
    case R_SUB: return a - b;
    case R_MUL: return a * b;
    case R_DIV: if (!b) rdie("division by zero"); return a / b;
    case R_MOD: if (!b) rdie("division by zero"); return a % b;
    case R_EQ: return a == b; case R_NE: return a != b;
    case R_LT: return a < b; case R_LE: return a <= b;
    case R_GT: return a > b; case R_GE: return a >= b;
    case R_BAND: return a & b; case R_BOR: return a | b; case R_BXOR: return a ^ b;
    case R_SHL: return a << (b & 63); case R_SHR: return a >> (b & 63);
    default: rdie("bad return-op kind"); return 0;
  }
}


typedef struct Task {
  int func, argc;
  int64_t args[4];
  uint8_t types[4];
  int64_t result;
  uint8_t retType;
  _Atomic int done;
  pthread_t owner;
  struct Task *next;
  struct Task *regNext;
} Task;

static _Atomic(Task *) stackTop;
static pthread_mutex_t qMutex = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t qCond = PTHREAD_COND_INITIALIZER;
static pthread_cond_t qDone = PTHREAD_COND_INITIALIZER;
static _Atomic(Task *) allTasks;
static _Atomic int stopFlag;
static int poolOn;
static pthread_t workers[16];
static int nworkers;
static _Atomic long nSpawn, nHelp;
static long parMin = 28;

static int64_t runRFunc(int idx, int argc, int64_t *args, uint8_t *types);

static void taskPush(Task *t) {
  Task *old = atomic_load(&stackTop);
  do { t->next = old; } while (!atomic_compare_exchange_weak(&stackTop, &old, t));
}
static Task *taskPop(void) {
  Task *t = atomic_load(&stackTop);
  while (t) {
    Task *nx = t->next;
    if (atomic_compare_exchange_weak(&stackTop, &t, nx)) { t->next = NULL; return t; }
  }
  return NULL;
}
static void completeTask(Task *t, int64_t v, uint8_t ty) {
  t->result = v;
  t->retType = ty;
  atomic_store_explicit(&t->done, 1, memory_order_release);
  pthread_mutex_lock(&qMutex);
  pthread_cond_broadcast(&qDone);
  pthread_mutex_unlock(&qMutex);
}
static void *workerMain(void *arg) {
  (void)arg;
  for (;;) {
    Task *t = taskPop();
    if (t) {
      int64_t v = runRFunc(t->func, t->argc, t->args, t->types);
      completeTask(t, v, lastRetType);
      continue;
    }
    pthread_mutex_lock(&qMutex);
    t = taskPop();
    if (!t && !atomic_load(&stopFlag)) pthread_cond_wait(&qCond, &qMutex);
    pthread_mutex_unlock(&qMutex);
    if (!t) {
      if (atomic_load(&stopFlag)) return NULL;
      continue;
    }
    int64_t v = runRFunc(t->func, t->argc, t->args, t->types);
    completeTask(t, v, lastRetType);
  }
}
static Task *submitTask(int func, int argc, int64_t *args, uint8_t *types) {
  Task *t = calloc(1, sizeof(Task));
  if (!t) rdie("out of memory");
  t->func = func; t->argc = argc; t->owner = pthread_self();
  for (int i = 0; i < argc && i < 4; i++) { t->args[i] = args[i]; t->types[i] = types ? types[i] : 0; }
  atomic_fetch_add(&nSpawn, 1);
  Task *old = atomic_load(&allTasks);
  do { t->regNext = old; } while (!atomic_compare_exchange_weak(&allTasks, &old, t));
  taskPush(t);
  pthread_mutex_lock(&qMutex);
  pthread_cond_signal(&qCond);
  pthread_mutex_unlock(&qMutex);
  return t;
}
static int64_t waitTask(Task *t) {
  long spin = 0;
  for (;;) {
    if (atomic_load_explicit(&t->done, memory_order_acquire)) { lastRetType = t->retType; return t->result; }
    if (spin < 400) { sched_yield(); spin++; continue; }
    Task *mine = taskPop();
    if (mine) {
      atomic_fetch_add(&nHelp, 1);
      int64_t v = runRFunc(mine->func, mine->argc, mine->args, mine->types);
      completeTask(mine, v, lastRetType);
      continue;
    }
    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);
    ts.tv_nsec += 1000000;
    if (ts.tv_nsec >= 1000000000) { ts.tv_sec++; ts.tv_nsec -= 1000000000; }
    pthread_mutex_lock(&qMutex);
    if (!atomic_load(&t->done)) pthread_cond_timedwait(&qDone, &qMutex, &ts);
    pthread_mutex_unlock(&qMutex);
  }
}
static long poolWant;
static int poolState;
static void poolConfigure(void) {
  poolState = 1;
  const char *pm = getenv("RVM_PAR_MIN");
  if (pm) { long v = atol(pm); if (v >= 0) parMin = v; }
  const char *e = getenv("RVM_THREADS");
  long want = 0;
  if (e) {
    want = atol(e);
    if (want <= 1) { poolState = 2; return; }
  } else {
#ifdef __linux__
    cpu_set_t set;
    if (sched_getaffinity(0, sizeof(set), &set) == 0) {
      int c = CPU_COUNT(&set);
      if (c > 0) want = c - 1;
    }
#endif
    if (want < 1) {
#ifdef _SC_NPROCESSORS_ONLN
      want = sysconf(_SC_NPROCESSORS_ONLN) - 1;
#else
      want = 0;
#endif
    }
  }
  if (want < 1) { poolState = 2; return; }
  if (want > 8) want = 8;
  poolWant = want;
}
static void poolSpawn(void) {
  poolOn = 1; nworkers = 0;
  for (long i = 0; i < poolWant; i++)
    if (pthread_create(&workers[nworkers], NULL, workerMain, NULL) == 0) nworkers++;
  if (!nworkers) poolOn = 0;
}
static pthread_once_t poolOnce = PTHREAD_ONCE_INIT;
static void poolInit(void) { if (poolState == 1) poolSpawn(); else poolOn = 0; }

static int shouldSpawn(int64_t v) {
  if (v >= parMin && v < 1000000000LL) {
    pthread_once(&poolOnce, poolInit);
    return poolOn;
  }
  return 0;
}
static void poolStop(void) {
  if (!poolOn) return;
  atomic_store(&stopFlag, 1);
  pthread_mutex_lock(&qMutex);
  pthread_cond_broadcast(&qCond);
  pthread_mutex_unlock(&qMutex);
  for (int i = 0; i < nworkers; i++) pthread_join(workers[i], NULL);
  Task *t = atomic_load(&allTasks);
  while (t) { Task *nx = t->regNext; free(t); t = nx; }
  poolOn = 0;
}

static int64_t runRFunc(int idx, int argc, int64_t *args, uint8_t *types) {
  RFunc *f = &rf[idx];
  if (rnf >= 128) rdie("call depth exceeded");
  RFrame *fr = &rframes[rnf++];
  for (int i = 0; i < argc && i < 12; i++) { fr->regs[i + 1] = args[i]; fr->type[i + 1] = types ? types[i] : 0; }
  int ip = 0;
  while (1) {
    RIns *in = &f->code[ip++];
    int64_t a, b;
    switch (in->op) {
      case R_MOV: setrv(in->a, rv(in->b)); rframes[rnf - 1].type[in->a & 255] = rframes[rnf - 1].type[in->b & 255]; break;
      case R_MOVI: setrv(in->a, in->imm); break;
      case R_STR: setrvstr(in->a, (int64_t)(intptr_t)rstr[in->x]); break;
      case R_ADD: {
        if (rframes[rnf - 1].type[in->b & 255] == 1 && rframes[rnf - 1].type[in->c & 255] == 1) {
          char *x = (char *)(uintptr_t)rv(in->b), *y = (char *)(uintptr_t)rv(in->c);
          size_t lx = strlen(x), ly = strlen(y);
          char *nb = malloc(lx + ly + 1);
          if (!nb) rdie("out of memory");
          memcpy(nb, x, lx); memcpy(nb + lx, y, ly + 1);
          setrvstr(in->a, (int64_t)(intptr_t)nb);
        } else { a = rv(in->b); b = rv(in->c); setrv(in->a, a + b); }
        break;
      }
      case R_SUB: a = rv(in->b); b = rv(in->c); setrv(in->a, a - b); break;
      case R_MUL: a = rv(in->b); b = rv(in->c); setrv(in->a, a * b); break;
      case R_DIV: a = rv(in->b); b = rv(in->c); if (!b) rdie("division by zero"); setrv(in->a, a / b); break;
      case R_MOD: a = rv(in->b); b = rv(in->c); if (!b) rdie("division by zero"); setrv(in->a, a % b); break;
      case R_EQ: setrv(in->a, rv(in->b) == rv(in->c)); break;
      case R_NE: setrv(in->a, rv(in->b) != rv(in->c)); break;
      case R_LT: setrv(in->a, rv(in->b) < rv(in->c)); break;
      case R_LE: setrv(in->a, rv(in->b) <= rv(in->c)); break;
      case R_GT: setrv(in->a, rv(in->b) > rv(in->c)); break;
      case R_GE: setrv(in->a, rv(in->b) >= rv(in->c)); break;
      case R_BAND: setrv(in->a, rv(in->b) & rv(in->c)); break;
      case R_BOR: setrv(in->a, rv(in->b) | rv(in->c)); break;
      case R_BXOR: setrv(in->a, rv(in->b) ^ rv(in->c)); break;
      case R_SHL: setrv(in->a, rv(in->b) << (rv(in->c) & 63)); break;
      case R_SHR: setrv(in->a, rv(in->b) >> (rv(in->c) & 63)); break;
      case R_NEG: setrv(in->a, -rv(in->b)); break;
      case R_NOT: setrv(in->a, !rv(in->b)); break;
      case R_BNOT: setrv(in->a, ~rv(in->b)); break;
      case R_JMP: ip = in->x; break;
      case R_JZ: if (!rv(in->a)) ip = in->x; break;
      case R_JNZ: if (rv(in->a)) ip = in->x; break;
      case R_CALL: {
        int64_t args[12];
        uint8_t atypes[12];
        for (int i = 0; i < in->b && i < 12; i++) {
          int sr = i < 4 ? ((in->x >> (8 * i)) & 255) : (int)(((uint64_t)in->imm >> (8 * (i - 4))) & 255);
          args[i] = rv(sr);
          atypes[i] = rframes[rnf - 1].type[sr & 255];
        }
        int64_t result;
        if (in->b >= 1 && in->b <= 4 && shouldSpawn(args[0]) && rnf < 90) {
          Task *t = submitTask(in->a, in->b, args, atypes);
          result = waitTask(t);
        } else result = runRFunc(in->a, in->b, args, atypes);
        setrvTyped(in->c, result);
        break;
      }
      case R_RET: {
        int64_t v = rv(in->a);
        lastRetType = rframes[rnf - 1].type[in->a & 255];
        rnf--; return v;
      }
      case R_HALT: rnf--; return 0;
      case R_PRINT: rprint(rv(in->a), 0, rframes[rnf - 1].type[in->a & 255]); break;
      case R_PRINTLN: rprint(rv(in->a), 1, rframes[rnf - 1].type[in->a & 255]); break;
      case R_PRINTINT: { pthread_mutex_lock(&printMutex); printf("%" PRId64, rv(in->a)); pthread_mutex_unlock(&printMutex); break; }
      case R_ITSTART: {
        int id = -1;
        for (int i = 0; i < 256; i++) if (!rist[i].used) { id = i; break; }
        if (id < 0) rdie("too many iterators");
        RIState *st = &rist[id];
        st->used = 1; st->elems = NULL;
        st->idx = rv(in->a); st->len = rv(in->b); st->data = 0;
        setrv(in->c, id);
        break;
      }
      case R_ITEND: {
        int id = (int)rv(in->a);
        if (id >= 0 && id < 256) { rist[id].used = 0; rist[id].elems = NULL; }
        break;
      }
      case R_ITNEXT: {
        RIState *st = &rist[rv(in->a)];
        if (st->idx >= st->len) { setrv(in->x, 0); break; }
        setrv(in->b, st->idx);
        setrv(in->c, st->idx);
        st->idx++;
        setrv(in->x, 1);
        break;
      }
      case R_ADDI: setrv(in->a, rv(in->b) + in->imm); break;
      case R_SUBI: setrv(in->a, rv(in->b) - in->imm); break;
      case R_MULI: setrv(in->a, rv(in->b) * in->imm); break;
      case R_CMPJMP: {
        int64_t x = rv(in->a), y = rv(in->b); int k = in->c & 15; int t = 0;
        switch (k) { case 0: t = x == y; break; case 1: t = x != y; break; case 2: t = x < y; break; case 3: t = x <= y; break; case 4: t = x > y; break; default: t = x >= y; break; }
        if (in->c & 16) t = !t;
        if (t) ip = in->x;
        break;
      }
      case R_CMPJMI: {
        int64_t x = rv(in->a), y = in->imm; int k = in->c & 15; int t = 0;
        switch (k) { case 0: t = x == y; break; case 1: t = x != y; break; case 2: t = x < y; break; case 3: t = x <= y; break; case 4: t = x > y; break; default: t = x >= y; break; }
        if (in->c & 16) t = !t;
        if (t) ip = in->x;
        break;
      }
      case R_CALLADJ: {
        int64_t cargs[1];
        cargs[0] = rv(in->b) - in->imm;
        int64_t result;
        uint8_t atypes1[1];
        atypes1[0] = rframes[rnf - 1].type[in->b & 255];
        if (shouldSpawn(cargs[0]) && rnf < 90) {
          Task *t = submitTask(in->a, 1, cargs, atypes1);
          result = waitTask(t);
        } else result = runRFunc(in->a, 1, cargs, atypes1);
        setrvTyped(in->c, result);
        break;
      }
      case R_RETOP: {
        if (in->c == R_ADD && rframes[rnf - 1].type[in->a & 255] == 1 &&
            rframes[rnf - 1].type[in->b & 255] == 1) {
          char *x = (char *)(uintptr_t)rv(in->a), *y = (char *)(uintptr_t)rv(in->b);
          size_t lx = strlen(x), ly = strlen(y);
          char *nb = malloc(lx + ly + 1);
          if (!nb) rdie("out of memory");
          memcpy(nb, x, lx); memcpy(nb + lx, y, ly + 1);
          lastRetType = 1;
          int64_t v = (int64_t)(intptr_t)nb;
          rnf--; return v;
        }
        lastRetType = 0;
        int64_t v = binopval(in->c, rv(in->a), rv(in->b));
        rnf--; return v;
      }
      case R_BANDI: setrv(in->a, rv(in->b) & in->imm); break;
      case R_BORI: setrv(in->a, rv(in->b) | in->imm); break;
      case R_BXORI: setrv(in->a, rv(in->b) ^ in->imm); break;
      case R_SHLI: setrv(in->a, rv(in->b) << (in->imm & 63)); break;
      case R_SHRI: setrv(in->a, rv(in->b) >> (in->imm & 63)); break;
      case R_PEEK8: setrv(in->a, *(unsigned char *)(uintptr_t)rv(in->b)); break;
      case R_POKE8: *(unsigned char *)(uintptr_t)rv(in->a) = (unsigned char)(rv(in->b) & 255); break;
      case R_PEEK32: { uint32_t x; memcpy(&x, (void *)(uintptr_t)rv(in->b), 4); setrv(in->a, (int64_t)x); break; }
      case R_POKE32: { uint32_t x = (uint32_t)rv(in->b); memcpy((void *)(uintptr_t)rv(in->a), &x, 4); break; }
      case R_PEEK64: { int64_t x; memcpy(&x, (void *)(uintptr_t)rv(in->b), 8); setrv(in->a, x); break; }
      case R_POKE64: { int64_t x = rv(in->b); memcpy((void *)(uintptr_t)rv(in->a), &x, 8); break; }
      case R_ALLOC: setrv(in->a, (int64_t)(intptr_t)vmAlloc(rv(in->b))); break;
      case R_COPY: memmove((void *)(uintptr_t)rv(in->a), (void *)(uintptr_t)rv(in->b), (size_t)rv(in->c)); break;
      case R_LEN: {
        int t = rframes[rnf - 1].type[in->b & 255];
        setrv(in->a, t == 1 ? (int64_t)strlen((char *)(uintptr_t)rv(in->b)) :
                  t == 2 ? ((VArray *)(uintptr_t)rv(in->b))->len :
                  t == 3 ? ((VRec *)(uintptr_t)rv(in->b))->len :
                  t == 4 ? ((VEnum *)(uintptr_t)rv(in->b))->n : 0);
        break;
      }
      case R_EXIT: exit((int)rv(in->a));
      case R_WRITE: {
        pthread_mutex_lock(&printMutex);
        fwrite((void *)(uintptr_t)rv(in->a), 1, (size_t)rv(in->b), stdout);
        pthread_mutex_unlock(&printMutex);
        break;
      }
      case R_ARRNEW: setrvarr(in->a, (int64_t)(intptr_t)arrNew(4)); break;
      case R_ARRPUSH: arrPush((VArray *)(uintptr_t)rv(in->a), regValue(in->b)); break;
      case R_ARREXTEND: {
        VArray *a = (VArray *)(uintptr_t)rv(in->b);
        VArray *na = arrNew(a->cap > a->len ? a->cap : (a->cap ? a->cap * 2 : 4));
        for (int64_t i = 0; i < a->len; i++) na->elems[i] = a->elems[i];
        na->len = a->len + 1;
        na->elems[a->len] = regValue(in->c);
        setrvarr(in->a, (int64_t)(intptr_t)na);
        break;
      }
      case R_IDXGET: {
        int64_t idx = rv(in->c);
        int bt = rframes[rnf - 1].type[in->b & 255];
        if (bt == 2) {
          VArray *a = (VArray *)(uintptr_t)rv(in->b);
          if (idx < 0 || idx >= a->len) rdie("index out of range");
          setRegValue(in->a, a->elems[idx]);
        } else if (bt == 1) {
          char *str = (char *)(uintptr_t)rv(in->b);
          if (idx < 0 || idx >= (int64_t)strlen(str)) rdie("string index out of range");
          setrv(in->a, (unsigned char)str[idx]);
        } else rdie("indexing requires an array or string");
        break;
      }
      case R_IDXSET: {
        int bt = rframes[rnf - 1].type[in->a & 255];
        int64_t idx = rv(in->b);
        if (bt == 2) {
          VArray *a = (VArray *)(uintptr_t)rv(in->a);
          if (idx < 0 || idx >= a->len) rdie("index out of range");
          a->elems[idx] = regValue(in->c);
        } else if (bt == 1) {
          char *str = (char *)(uintptr_t)rv(in->a);
          if (idx < 0 || idx >= (int64_t)strlen(str)) rdie("string index out of range");
          str[idx] = (char)(rv(in->c) & 255);
        } else rdie("indexed assignment requires an array or string");
        break;
      }
      case R_SLICE: {
        int bt = rframes[rnf - 1].type[in->b & 255];
        int64_t lo = rv(in->c), hi = rv(in->x);
        if (bt == 2) {
          VArray *a = (VArray *)(uintptr_t)rv(in->b);
          if (lo < 0 || hi < lo || hi > a->len) rdie("slice out of range");
          VArray *na = arrNew(hi - lo > 0 ? (int)(hi - lo) : 1);
          for (int64_t i = lo; i < hi; i++) arrPush(na, a->elems[i]);
          setrvarr(in->a, (int64_t)(intptr_t)na);
        } else if (bt == 1) {
          char *str = (char *)(uintptr_t)rv(in->b);
          int64_t len = (int64_t)strlen(str);
          if (lo < 0 || hi < lo || hi > len) rdie("slice out of range");
          char *nb = malloc((size_t)(hi - lo) + 1);
          if (!nb) rdie("out of memory");
          memcpy(nb, str + lo, (size_t)(hi - lo));
          nb[hi - lo] = 0;
          setrvstr(in->a, (int64_t)(intptr_t)nb);
        } else rdie("slicing requires an array or string");
        break;
      }
      case R_ITSTARTA: {
        if (rframes[rnf - 1].type[in->a & 255] != 2) rdie("for loop requires a range or array");
        int id = -1;
        for (int i = 0; i < 256; i++) if (!rist[i].used) { id = i; break; }
        if (id < 0) rdie("too many iterators");
        VArray *a = (VArray *)(uintptr_t)rv(in->a);
        RIState *st = &rist[id];
        st->used = 1; st->elems = a->elems; st->len = a->len; st->idx = 0; st->data = 0;
        setrv(in->b, id);
        break;
      }
      case R_ITNEXTA: {
        RIState *st = &rist[rv(in->a)];
        if (st->idx >= st->len) { setrv(in->x, 0); break; }
        setrv(in->b, st->idx);
        setRegValue(in->c, st->elems[st->idx]);
        st->idx++;
        setrv(in->x, 1);
        break;
      }
      case R_RECNEW: {
        VRec *r = malloc(sizeof(VRec));
        if (!r) rdie("out of memory");
        r->type = typeReg[in->b].name;
        r->len = 0;
        r->cap = typeReg[in->b].nfields > 0 ? typeReg[in->b].nfields : 1;
        r->elems = malloc(sizeof(Value) * (size_t)r->cap);
        if (!r->elems) rdie("out of memory");
        setrvrec(in->a, (int64_t)(intptr_t)r);
        break;
      }
      case R_RECPUSH: {
        VRec *r = (VRec *)(uintptr_t)rv(in->a);
        if (r->len >= r->cap) {
          r->cap *= 2;
          Value *ne = realloc(r->elems, sizeof(Value) * (size_t)r->cap);
          if (!ne) rdie("out of memory");
          r->elems = ne;
        }
        r->elems[r->len++] = regValue(in->b);
        break;
      }
      case R_FIELD: {
        if (rframes[rnf - 1].type[in->b & 255] != 3) rdie("field access on a non-record value");
        VRec *r = (VRec *)(uintptr_t)rv(in->b);
        int ti = findTypeIdx(r->type);
        int fi = -1;
        if (ti >= 0) for (int i = 0; i < typeReg[ti].nfields; i++)
          if (!strcmp(typeReg[ti].fields[i], names[in->x])) fi = i;
        if (fi < 0 || fi >= r->len) rdie("unknown field");
        setRegValue(in->a, r->elems[fi]);
        break;
      }
      case R_FIELDSET: {
        if (rframes[rnf - 1].type[in->a & 255] != 3) rdie("field assignment on a non-record value");
        VRec *r = (VRec *)(uintptr_t)rv(in->a);
        int ti = findTypeIdx(r->type);
        int fi = -1;
        if (ti >= 0) for (int i = 0; i < typeReg[ti].nfields; i++)
          if (!strcmp(typeReg[ti].fields[i], names[in->x])) fi = i;
        if (fi < 0 || fi >= r->len) rdie("unknown field");
        r->elems[fi] = regValue(in->b);
        break;
      }
      case R_ENUM: {
        VEnum *e = malloc(sizeof(VEnum));
        if (!e) rdie("out of memory");
        e->type = tagReg[in->x].owner;
        e->tag = (int)in->x;
        e->n = in->b;
        e->vals = malloc(sizeof(Value) * (size_t)(in->b > 0 ? in->b : 1));
        if (!e->vals) rdie("out of memory");
        for (int i = 0; i < in->b; i++) {
          int sr = (int)(((uint64_t)in->imm >> (8 * i)) & 255);
          e->vals[i] = regValue(sr);
        }
        setrvenum(in->a, (int64_t)(intptr_t)e);
        break;
      }
      case R_TAGEQ: {
        Value v = regValue(in->b);
        setrv(in->a, v.k == V_ENUM && v.i == (long long)in->x);
        break;
      }
      case R_PAYLOAD: {
        Value v = regValue(in->b);
        if (v.k == V_ENUM && ((VEnum *)v.s)->n > 0) setRegValue(in->a, ((VEnum *)v.s)->vals[0]);
        else setrv(in->a, 0);
        break;
      }
      case R_CALLM: {
        int base = (int)(((uint64_t)in->imm >> 56) & 255);
        int64_t margs[13];
        uint8_t mtypes[13];
        margs[0] = rv(base);
        mtypes[0] = rframes[rnf - 1].type[base & 255];
        for (int i = 0; i < in->b && i < 12; i++) {
          int sr = i < 4 ? (int)((in->x >> (8 * i)) & 255) : (int)(((uint64_t)in->imm >> (8 * (i - 4))) & 255);
          margs[i + 1] = rv(sr);
          mtypes[i + 1] = rframes[rnf - 1].type[sr & 255];
        }
        Value self = regValue(base);
        const char *ty = NULL;
        if (self.k == V_REC) ty = ((VRec *)self.s)->type;
        else if (self.k == V_ENUM) ty = ((VEnum *)self.s)->type;
        else rdie("method call on a non-record value");
        char full[400];
        snprintf(full, sizeof(full), "%s.%s", ty, names[in->a]);
        int idx = -1;
        for (int i = 0; i < nrf; i++) if (!strcmp(rf[i].name, full)) idx = i;
        if (idx < 0) rdie("unknown method");
        int64_t result = runRFunc(idx, in->b + 1, margs, mtypes);
        setrvTyped(in->c, result);
        break;
      }
      case R_DEREF: {
        uint64_t pp = (uint64_t)rv(in->b);
        if ((pp >> 48) == 1) {
          int depth = (int)((pp >> 8) & 255);
          int reg = (int)(pp & 255);
          if (depth < 0 || depth >= rnf) rdie("dangling local address");
          rframes[rnf - 1].regs[in->a & 255] = rframes[depth].regs[reg];
          rframes[rnf - 1].type[in->a & 255] = rframes[depth].type[reg];
        } else setRegValue(in->a, *(Value *)(uintptr_t)pp);
        break;
      }
      case R_DEREFSET: {
        uint64_t pp = (uint64_t)rv(in->a);
        if ((pp >> 48) == 1) {
          int depth = (int)((pp >> 8) & 255);
          int reg = (int)(pp & 255);
          if (depth < 0 || depth >= rnf) rdie("dangling local address");
          rframes[depth].regs[reg] = rv(in->b);
          rframes[depth].type[reg] = rframes[rnf - 1].type[in->b & 255];
        } else *(Value *)(uintptr_t)pp = regValue(in->b);
        break;
      }
      case R_ADDR: {
        uint64_t tagged = (1ULL << 48) | ((uint64_t)(rnf - 1) << 8) | (uint64_t)(in->b & 255);
        setrv(in->a, (int64_t)tagged);
        break;
      }
      case R_ADDRFIELD: {
        if (rframes[rnf - 1].type[in->b & 255] != 3) rdie("field address on a non-record value");
        VRec *r = (VRec *)(uintptr_t)rv(in->b);
        int ti = findTypeIdx(r->type);
        int fi = -1;
        if (ti >= 0) for (int i = 0; i < typeReg[ti].nfields; i++)
          if (!strcmp(typeReg[ti].fields[i], names[in->x])) fi = i;
        if (fi < 0 || fi >= r->len) rdie("unknown field");
        setrv(in->a, (int64_t)(intptr_t)&r->elems[fi]);
        break;
      }
      case R_ADDRIDX: {
        int bt = rframes[rnf - 1].type[in->b & 255];
        int64_t idx = rv(in->c);
        if (bt == 2) {
          VArray *a = (VArray *)(uintptr_t)rv(in->b);
          if (idx < 0 || idx >= a->len) rdie("index out of range");
          setrv(in->a, (int64_t)(intptr_t)&a->elems[idx]);
        } else if (bt == 1) {
          char *str = (char *)(uintptr_t)rv(in->b);
          if (idx < 0 || idx >= (int64_t)strlen(str)) rdie("string index out of range");
          setrv(in->a, (int64_t)(intptr_t)&str[idx]);
        } else rdie("address-of index requires an array or string");
        break;
      }
      case R_LOADG: setrv(in->a, atomic_load(&globals[in->x])); break;
      case R_STOREG: atomic_store(&globals[in->x], rv(in->a)); break;
      default: rdie("bad opcode");
    }
    if (++running > 100000000) rdie("step limit");
  }
}

int main(int argc, char **argv) {
  if (argc < 2) { fprintf(stderr, "rvm: usage: rvm <file.sld>\n"); return 1; }
  loadFile(argv[1]);
  lex();
  Node *prog = program();
  checkProgram(prog);
  for (int i = 0; i < prog->nkids; i++)
    if (prog->kids[i]->k == N_STATIC) globalFor(prog->kids[i]->s);
  for (int i = 0; i < prog->nkids; i++) {
    Node *d = prog->kids[i];
    if (d->k != N_FUNC) continue;
    int found = 0;
    for (int j = 0; j < nrf; j++) if (!strcmp(rf[j].name, d->s)) { found = 1; break; }
    if (!found) { rf[nrf].name = strdup(d->s); rf[nrf].argc = d->nkids; nrf++; }
  }
  for (int i = 0; i < prog->nkids; i++) {
    Node *d = prog->kids[i];
    if (d->k == N_FUNC) compileFunc(d);
  }
  int initIdx = -1;
  if (nGNamesR > 0) {
    curFn = nrf++;
    rf[curFn].name = strdup("__init");
    rf[curFn].argc = 0;
    nextReg = 1;
    nfree = 0; nAllocLog = 0;
    memset(freeFlag, 0, sizeof(freeFlag));
    matchCtrR = 0; forCtrR = 0;
    nrb = 0;
    for (int gi = 0; gi < nGNamesR; gi++) { int bi = bindreg(gNamesR[gi], gi); rb[bi].global = 1; }
    for (int i = 0; i < prog->nkids; i++) {
      Node *st = prog->kids[i];
      if (st->k != N_STATIC) continue;
      int v = rexpr(st->a);
      rstoreName(st->s, v);
    }
    rem(R_MOVI, 1, 0, 0, 0, 0);
    rem(R_RET, 1, 0, 0, 0, 0);
    rem(R_HALT, 0, 0, 0, 0, 0);
    initIdx = curFn;
  }
  int mainIdx = -1;
  for (int i = 0; i < nrf; i++) if (!strcmp(rf[i].name, "main")) mainIdx = i;
  if (mainIdx < 0) rdie("no main function");
  poolConfigure();
  if (initIdx >= 0) runRFunc(initIdx, 0, NULL, NULL);
  runRFunc(mainIdx, 0, NULL, NULL);
  poolStop();
  if (getenv("RVM_DEBUG_POOL")) fprintf(stderr, "pool: spawned=%ld helped=%ld workers=%d\n", atomic_load(&nSpawn), atomic_load(&nHelp), nworkers);
  printf("\nexit 0\n");
  return 0;
}
