#define main vm_interp_main_unused
#include "vm.c"
#include <sys/stat.h>

typedef enum { TGT_AARCH64_ELF, TGT_X64_ELF, TGT_X64_MACHO, TGT_X64_PE } Target;

static Target gTarget;
static int gIsAarch;
static int gAndroidFlavor;
static long long gDynSize;

static unsigned char *txt; static int txtN, txtCap;
static unsigned char *ro; static int roN, roCap;
static unsigned char *dat;

#define TEXT_BASE 0x400000LL
#define ARENA_SIZE (16 * 1024 * 1024)
#define MAXSLOTS 505
#define SLOT_FRAME 4080
#define STACK_SIZE (2 * 1024 * 1024)

typedef struct { int at; int isDat; int rt; int off; } FixAddr;
static FixAddr *fixAddr; static int nFixAddr, fixAddrCap;
typedef struct { int at; int nameIdx; } FixCall;
static FixCall *fixCall; static int nFixCall, fixCallCap;

static void pushFixAddr(int at, int isDat, int rt, int off) {
  if (nFixAddr >= fixAddrCap) { fixAddrCap = fixAddrCap ? fixAddrCap * 2 : 64; fixAddr = realloc(fixAddr, sizeof(FixAddr) * (size_t)fixAddrCap); if (!fixAddr) die("out of memory"); }
  fixAddr[nFixAddr].at = at; fixAddr[nFixAddr].isDat = isDat; fixAddr[nFixAddr].rt = rt; fixAddr[nFixAddr].off = off; nFixAddr++;
}
static void pushFixCall(int at, int nameIdx) {
  if (nFixCall >= fixCallCap) { fixCallCap = fixCallCap ? fixCallCap * 2 : 256; fixCall = realloc(fixCall, sizeof(FixCall) * (size_t)fixCallCap); if (!fixCall) die("out of memory"); }
  fixCall[nFixCall].at = at; fixCall[nFixCall].nameIdx = nameIdx; nFixCall++;
}

static int strTabOff[4096]; static int nStrTab;
static void roGrow(int need) {
  if (roN + need <= roCap) return;
  roCap = roCap ? roCap * 2 : 4096;
  while (roCap < roN + need) roCap *= 2;
  ro = realloc(ro, (size_t)roCap);
  if (!ro) die("out of memory");
}
static int rodataStr(const char *s, int len) {
  for (int i = 0; i < nStrTab; i++) {
    int off = strTabOff[i];
    int j = 0;
    while (j < len && ro[off + j] == (unsigned char)s[j]) j++;
    if (j == len && ro[off + len] == 0) return off;
  }
  if (nStrTab >= 4096) die("too many strings");
  roGrow(len + 16);
  int off = roN;
  for (int i = 0; i < len; i++) ro[roN++] = (unsigned char)s[i];
  ro[roN++] = 0;
  while (roN & 7) ro[roN++] = 0;
  strTabOff[nStrTab++] = off;
  return off;
}
static int rodataCstr(const char *s) { return rodataStr(s, (int)strlen(s)); }

typedef struct { char *name; int nparams; int codeOff; Type *ret; char *pparams[8]; } SCFunc;
static SCFunc scf[256]; static int nscf;
static int gMainIdx = -1;
static int findCFunc(const char *name) {
  for (int i = 0; i < nscf; i++) if (!strcmp(scf[i].name, name)) return i;
  return -1;
}

static int curSlots;
static char *bindNames[1024]; static int bindSlots[1024]; static Type *bindTypes[1024]; static int nbind;
static int newSlot(void) {
  if (curSlots >= MAXSLOTS) die("function too complex for native backend (slot limit)");
  return curSlots++;
}
static int findBind(const char *n) {
  for (int i = nbind - 1; i >= 0; i--) if (!strcmp(bindNames[i], n)) return bindSlots[i];
  return -1;
}
static void bindSlotT(const char *n, int slot, Type *ty);
static void bindSlot(const char *n, int slot) { bindSlotT(n, slot, NULL); }
static void bindSlotT(const char *n, int slot, Type *ty) {
  if (nbind >= 1024) die("too many bindings");
  bindNames[nbind] = (char *)n; bindSlots[nbind] = slot; bindTypes[nbind] = ty; nbind++;
}
static Type *findBindType(const char *n) {
  for (int i = nbind - 1; i >= 0; i--) if (!strcmp(bindNames[i], n)) return bindTypes[i];
  return NULL;
}
static Type *typeInt(void) { Type *t = typeNew(TY_INT); memcpy(t->name, "int", 4); return t; }
static Type *typeStr(void) { Type *t = typeNew(TY_STR); memcpy(t->name, "str", 4); return t; }
static Type *typeBool(void) { Type *t = typeNew(TY_INT); memcpy(t->name, "bool", 5); return t; }
static int fieldIdxOf(const char *typeName, const char *field) {
  int ti = findTypeIdx(typeName);
  if (ti < 0) return -1;
  for (int i = 0; i < typeReg[ti].nfields; i++)
    if (!strcmp(typeReg[ti].fields[i], field)) return i;
  return -1;
}
static Type *inferType(Node *n);
static const char *methodOwner(Node *recv) {
  Type *rt = inferType(recv);
  if (rt && rt->kind == TY_PTR && rt->elem && (rt->elem->kind == TY_RECORD || rt->elem->kind == TY_ENUM)) rt = rt->elem;
  if (rt && (rt->kind == TY_RECORD || rt->kind == TY_ENUM)) return rt->name;
  if (recv->k == N_VAR) {
    if (findTypeIdx(recv->s) >= 0) return recv->s;
    for (int gi = 0; gi < nTagReg; gi++) if (!strcmp(tagReg[gi].owner, recv->s)) return recv->s;
  }
  return NULL;
}
static Type *inferType(Node *n);
static Type *inferType(Node *n) {
  if (!n) return NULL;
  switch (n->k) {
    case N_NUM: return typeInt();
    case N_STR: return typeStr();
    case N_STRUCTLIT: return findTypeIdx(n->s) >= 0 ? namedType(TY_RECORD, n->s) : NULL;
    case N_VAR: {
      if (!strcmp(n->s, "true") || !strcmp(n->s, "false")) return typeBool();
      return findBindType(n->s);
    }
    case N_MEMBER: {
      if (!strcmp(n->s, "len")) return typeInt();
      Type *rt = inferType(n->a);
      if (rt && rt->kind == TY_PTR && rt->elem && (rt->elem->kind == TY_RECORD || rt->elem->kind == TY_ENUM)) rt = rt->elem;
      if (!rt || rt->kind != TY_RECORD) return NULL;
      int ti = findTypeIdx(rt->name);
      if (ti < 0) return NULL;
      for (int i = 0; i < typeReg[ti].nfields; i++)
        if (!strcmp(typeReg[ti].fields[i], n->s)) return typeReg[ti].fieldTypes[i];
      return NULL;
    }
    case N_INDEX: {
      Type *bt = inferType(n->a);
      if (!bt) return NULL;
      if (bt->kind == TY_ARRAY) return bt->elem;
      if (bt->kind == TY_STR) return typeInt();
      return NULL;
    }
    case N_ARRAYLIT: {
      Type *t = typeNew(TY_ARRAY);
      memcpy(t->name, "[]", 3);
      t->elem = n->nkids > 0 ? inferType(n->kids[0]) : NULL;
      return t;
    }
    case N_UN: {
      Type *at = inferType(n->a);
      if (!strcmp(n->s, "*")) {
        if (at && at->kind == TY_PTR) return at->elem;
        return NULL;
      }
      if (!strcmp(n->s, "&")) {
        if (!at) return NULL;
        Type *t = typeNew(TY_PTR);
        memcpy(t->name, "*", 2);
        t->elem = at;
        return t;
      }
      return NULL;
    }
    case N_CALL: {
      if (!strncmp(n->s, "$push", 5)) {
        Type *at = inferType(n->kids[0]);
        if (at && at->kind == TY_ARRAY) {
          if (at->elem) return at;
          Type *t = typeNew(TY_ARRAY);
          memcpy(t->name, "[]", 3);
          t->elem = inferType(n->kids[1]);
          return t;
        }
        return NULL;
      }
      if (n->a && n->a->k == N_MEMBER && n->a->a) {
        const char *owner = methodOwner(n->a->a);
        if (!owner) return NULL;
        char full[400];
        snprintf(full, sizeof(full), "%s.%s", owner, n->s);
        int idx = findCFunc(full);
        return idx >= 0 ? scf[idx].ret : NULL;
      }
      int idx = findCFunc(n->s);
      return idx >= 0 ? scf[idx].ret : NULL;
    }
    default: return NULL;
  }
}

static int brkList[4096], nBrk;
static int contList[4096], nCont;

static void txtGrow(int need) {
  if (txtN + need <= txtCap) return;
  txtCap = txtCap ? txtCap * 2 : 4096;
  while (txtCap < txtN + need) txtCap *= 2;
  txt = realloc(txt, (size_t)txtCap);
  if (!txt) die("out of memory");
}
static void e32(unsigned int w) {
  txtGrow(4);
  txt[txtN++] = (unsigned char)(w & 0xff);
  txt[txtN++] = (unsigned char)((w >> 8) & 0xff);
  txt[txtN++] = (unsigned char)((w >> 16) & 0xff);
  txt[txtN++] = (unsigned char)((w >> 24) & 0xff);
}
static void w32(int at, unsigned int w) {
  txt[at] = (unsigned char)(w & 0xff);
  txt[at + 1] = (unsigned char)((w >> 8) & 0xff);
  txt[at + 2] = (unsigned char)((w >> 16) & 0xff);
  txt[at + 3] = (unsigned char)((w >> 24) & 0xff);
}

static void a_movz(int rd, unsigned int imm16, int hw) { e32(0xD2800000u | ((unsigned)(imm16 & 0xffff) << 5) | ((unsigned)(hw & 3) << 21) | (unsigned)rd); }
static void a_movk(int rd, unsigned int imm16, int hw) { e32(0xF2800000u | ((unsigned)(imm16 & 0xffff) << 5) | ((unsigned)(hw & 3) << 21) | (unsigned)rd); }
static void a_movn(int rd, unsigned int imm16) { e32(0x92800000u | ((unsigned)(imm16 & 0xffff) << 5) | (unsigned)rd); }
static void a_mov_imm(int rd, long long v) {
  unsigned long long u = (unsigned long long)v;
  if ((u >> 16) == 0) { a_movz(rd, (unsigned)(u & 0xffff), 0); return; }
  a_movz(rd, (unsigned)(u & 0xffff), 0);
  a_movk(rd, (unsigned)((u >> 16) & 0xffff), 1);
  a_movk(rd, (unsigned)((u >> 32) & 0xffff), 2);
  a_movk(rd, (unsigned)((u >> 48) & 0xffff), 3);
}
static void a_mov_reg(int rd, int rm) { e32(0xAA0003E0u | ((unsigned)rm << 16) | (unsigned)rd); }
static void a_add_imm(int rd, int rn, long long imm) {
  if (imm < 0 || imm > 4095) die("internal: aarch add imm range");
  e32(0x91000000u | ((unsigned)imm << 10) | ((unsigned)rn << 5) | (unsigned)rd);
}
static void a_sub_imm(int rd, int rn, long long imm) {
  if (imm < 0 || imm > 4095) die("internal: aarch sub imm range");
  e32(0xD1000000u | ((unsigned)imm << 10) | ((unsigned)rn << 5) | (unsigned)rd);
}
static void a_add_reg(int rd, int rn, int rm) { e32(0x8B000000u | ((unsigned)rm << 16) | ((unsigned)rn << 5) | (unsigned)rd); }
static void a_sub_reg(int rd, int rn, int rm) { e32(0xCB000000u | ((unsigned)rm << 16) | ((unsigned)rn << 5) | (unsigned)rd); }
static void a_mul(int rd, int rn, int rm) { e32(0x9B007C00u | ((unsigned)rm << 16) | ((unsigned)rn << 5) | (unsigned)rd); }
static void a_msub(int rd, int rn, int rm, int ra) { e32(0x9B008000u | ((unsigned)rm << 16) | ((unsigned)ra << 10) | ((unsigned)rn << 5) | (unsigned)rd); }
static void a_sdiv(int rd, int rn, int rm) { e32(0x9AC00C00u | ((unsigned)rm << 16) | ((unsigned)rn << 5) | (unsigned)rd); }
static void a_and_reg(int rd, int rn, int rm) { e32(0x8A000000u | ((unsigned)rm << 16) | ((unsigned)rn << 5) | (unsigned)rd); }
static void a_orr_reg(int rd, int rn, int rm) { e32(0xAA000000u | ((unsigned)rm << 16) | ((unsigned)rn << 5) | (unsigned)rd); }
static void a_eor_reg(int rd, int rn, int rm) { e32(0xCA000000u | ((unsigned)rm << 16) | ((unsigned)rn << 5) | (unsigned)rd); }
static void a_mvn(int rd, int rm) { e32(0xAA2003E0u | ((unsigned)rm << 16) | (unsigned)rd); }
static void a_lslv(int rd, int rn, int rm) { e32(0x9AC02000u | ((unsigned)rm << 16) | ((unsigned)rn << 5) | (unsigned)rd); }
static void a_asrv(int rd, int rn, int rm) { e32(0x9AC02800u | ((unsigned)rm << 16) | ((unsigned)rn << 5) | (unsigned)rd); }
static void a_cmp_reg(int rn, int rm) { e32(0xEB00001Fu | ((unsigned)rm << 16) | ((unsigned)rn << 5)); }
static void a_cmp_imm(int rn, long long imm) {
  if (imm >= 0 && imm <= 4095) { e32(0xF1000000u | ((unsigned)imm << 10) | ((unsigned)rn << 5) | 31u); return; }
  a_mov_imm(9, imm);
  a_cmp_reg(rn, 9);
}
static void a_cset(int rd, int csetCond) { e32(0x9A9F07E0u | ((unsigned)(csetCond & 0xf) << 12) | (unsigned)rd); }
static int a_jmpAt(void) { int at = txtN; e32(0x14000000u); return at; }
static int a_bcondAt(int cond) { int at = txtN; e32(0x54000000u | ((unsigned)cond & 0xfu)); return at; }
static void a_patchB(int at, int target) {
  long long off = ((long long)target - at) / 4;
  if (off < -(1 << 25) || off >= (1 << 25)) die("branch out of range");
  w32(at, 0x14000000u | ((unsigned)(off & 0x3ffffff)));
}
static void a_patchBcond(int at, int cond, int target) {
  long long off = ((long long)target - at) / 4;
  if (off < -(1 << 20) || off >= (1 << 20)) die("branch out of range");
  w32(at, 0x54000000u | ((unsigned)(off & 0x7ffff) << 5) | ((unsigned)cond & 0xfu));
}
static void a_patchCbz(int at, int rt, int target) {
  long long off = ((long long)target - at) / 4;
  if (off < -(1 << 20) || off >= (1 << 20)) die("branch out of range");
  unsigned int base = (txt[at + 3] & 1u) ? 0xB5000000u : 0xB4000000u;
  w32(at, base | ((unsigned)(off & 0x7ffff) << 5) | (unsigned)(rt));
}
static int a_cbzAt(int rt, int zeroBranch) {
  int at = txtN;
  e32((zeroBranch ? 0xB4000000u : 0xB5000000u) | ((unsigned)rt));
  return at;
}
static void a_ret(void) { e32(0xD65F03C0u); }
static void a_svc(void) { e32(0xD4000001u); }
static void a_ldr(int rt, int base, long long byteOff) {
  if (byteOff < 0 || (byteOff & 7) || byteOff > 32760) die("internal: ldr offset");
  e32(0xF9400000u | ((unsigned)((byteOff >> 3) & 0xfff) << 10) | ((unsigned)base << 5) | (unsigned)rt);
}
static void a_str(int rt, int base, long long byteOff) {
  if (byteOff < 0 || (byteOff & 7) || byteOff > 32760) die("internal: str offset");
  e32(0xF9000000u | ((unsigned)((byteOff >> 3) & 0xfff) << 10) | ((unsigned)base << 5) | (unsigned)rt);
}
static void a_ldrb(int rt, int rn) { e32(0x39400000u | ((unsigned)rn << 5) | (unsigned)rt); }
static void a_strb(int rt, int rn) { e32(0x39000000u | ((unsigned)rn << 5) | (unsigned)rt); }
static void a_ldr32(int rt, int rn) { e32(0xB9400000u | ((unsigned)rn << 5) | (unsigned)rt); }
static void a_str32(int rt, int rn) { e32(0xB9000000u | ((unsigned)rn << 5) | (unsigned)rt); }
static void a_stp_pair(void) { e32(0xA9BF7BFDu); }
static void a_ldp_pair(void) { e32(0xA8C17BFDu); }

static int x_slot_off(int slot) { return -8 * (slot + 1); }

typedef enum { CC_EQ, CC_NE, CC_LT, CC_LE, CC_GT, CC_GE, CC_HS, CC_LO } CC;
static int errStubAt = -1;
static int aarchCond(CC c) {
  switch (c) {
    case CC_EQ: return 0; case CC_NE: return 1; case CC_HS: return 2; case CC_LO: return 3;
    case CC_GE: return 10; case CC_LT: return 11; case CC_GT: return 12; case CC_LE: return 13;
  }
  return 0;
}
static int aarchCset(CC c) {
  switch (c) {
    case CC_NE: return 0; case CC_EQ: return 1; case CC_LO: return 2; case CC_HS: return 3;
    case CC_LT: return 10; case CC_GE: return 11; case CC_LE: return 12; case CC_GT: return 13;
  }
  return 1;
}

static int slotOff(int slot) { return gIsAarch ? (SLOT_FRAME - 8 * (slot + 1)) : x_slot_off(slot); }

static void EM_prologue(void) {
  if (gIsAarch) {
    a_stp_pair();
    e32(0x910003FDu);
    e32(0xD1000000u | ((unsigned)SLOT_FRAME << 10) | (31u << 5) | 31u);
  } else {
    die("x64 backend pending");
  }
}
static void EM_epilogue(void) {
  if (gIsAarch) {
    e32(0x910003BFu);
    a_ldp_pair();
    a_ret();
  } else {
    die("x64 backend pending");
  }
}
static void EM_storeAcc(int slot) {
  if (gIsAarch) a_str(0, 31, slotOff(slot));
  else die("x64 backend pending");
}
static void EM_loadAcc(int slot) {
  if (gIsAarch) a_ldr(0, 31, slotOff(slot));
  else die("x64 backend pending");
}
static void EM_loadOp1(int slot) {
  if (gIsAarch) a_ldr(1, 31, slotOff(slot));
  else die("x64 backend pending");
}
static void EM_movAccImm(long long v) {
  if (gIsAarch) a_mov_imm(0, v);
  else die("x64 backend pending");
}
static void a_adrp_add_at(int rt, long long targetOff, int at) {
  long long pcV = TEXT_BASE + 0x1000 + at;
  long long tgtV = TEXT_BASE + targetOff;
  long long imm = (tgtV - (pcV & ~0xfffLL)) >> 12;
  if (imm < -(1LL << 20) || imm >= (1LL << 20)) die("adrp out of range");
  unsigned int immlo = (unsigned)(imm & 3);
  unsigned int immhi = (unsigned)((imm >> 2) & 0x7ffff);
  w32(at, 0x90000000u | (immlo << 29) | (immhi << 5) | (unsigned)rt);
  long long lo = tgtV & 0xfff;
  if (lo) w32(at + 4, 0x91000000u | ((unsigned)lo << 10) | ((unsigned)rt << 5) | (unsigned)rt);
  else w32(at + 4, 0xaa1f03e0u | ((unsigned)rt << 5) | (unsigned)rt);
}
static void EM_addrOf(int roOff) {
  if (!gIsAarch) die("x64 backend pending");
  int at = txtN;
  e32(0); e32(0);
  pushFixAddr(at, 0, 0, roOff);
}
static void EM_dataAddr(int rt, int datOff) {
  if (!gIsAarch) die("x64 backend pending");
  int at = txtN;
  e32(0); e32(0);
  pushFixAddr(at, 1, rt, datOff);
}
static int EM_jmp(void) {
  if (gIsAarch) return a_jmpAt();
  die("x64 backend pending");
  return 0;
}
static int EM_jcc(CC c) {
  if (gIsAarch) return a_bcondAt(aarchCond(c));
  die("x64 backend pending");
  return 0;
}
static void EM_patchJmp(int at, int target) {
  if (gIsAarch) { a_patchB(at, target); return; }
  die("x64 backend pending");
}
static void EM_patchJcc(int at, CC c, int target) {
  if (gIsAarch) { a_patchBcond(at, aarchCond(c), target); return; }
  die("x64 backend pending");
}
static void EM_cmpAccImm(long long imm) {
  if (gIsAarch) a_cmp_imm(0, imm);
  else die("x64 backend pending");
}
static void EM_setCC(CC c) {
  if (gIsAarch) a_cset(0, aarchCset(c));
  else die("x64 backend pending");
}
static void EM_binArith(int code) {
  if (gIsAarch) {
    if (code == '+') a_add_reg(0, 0, 1);
    else if (code == '-') a_sub_reg(0, 0, 1);
    else if (code == '*') a_mul(0, 0, 1);
    else die("internal: aarch arith");
  } else die("x64 backend pending");
}
static void EM_bitwise(int code) {
  if (gIsAarch) {
    if (code == '&') a_and_reg(0, 0, 1);
    else if (code == '|') a_orr_reg(0, 0, 1);
    else a_eor_reg(0, 0, 1);
  } else die("x64 backend pending");
}
static void EM_shift(int left) {
  if (gIsAarch) {
    a_mov_imm(2, 63);
    a_and_reg(1, 1, 2);
    if (left) a_lslv(0, 0, 1);
    else a_asrv(0, 0, 1);
  } else die("x64 backend pending");
}
static void EM_div(int wantMod) {
  if (gIsAarch) {
    a_cmp_imm(1, 0);
    int jz = a_bcondAt(0);
    if (!wantMod) a_sdiv(0, 0, 1);
    else { a_sdiv(2, 0, 1); a_msub(0, 1, 2, 0); }
    int jend = a_jmpAt();
    int errAt = txtN;
    int msgOff = rodataCstr("solid: division by zero\n");
    EM_addrOf(msgOff);
    a_jmpAt();
    int stubJmp = txtN - 4;
    a_patchB(stubJmp, errStubAt);
    int here = txtN;
    a_patchBcond(jz, 0, errAt);
    a_patchB(jend, here);
  } else die("x64 backend pending");
}
static void EM_neg(void) {
  if (gIsAarch) a_sub_reg(0, 31, 0);
  else die("x64 backend pending");
}
static void EM_lognot(void) {
  if (gIsAarch) { a_cmp_imm(0, 0); a_cset(0, 1); }
  else die("x64 backend pending");
}
static void EM_bnot(void) {
  if (gIsAarch) a_mvn(0, 0);
  else die("x64 backend pending");
}
static void EM_strlenAcc(void) {
  if (gIsAarch) {
    a_mov_imm(1, 0);
    int l1 = txtN;
    a_ldrb(2, 0);
    int j1 = a_cbzAt(2, 1);
    a_add_imm(0, 0, 1);
    a_add_imm(1, 1, 1);
    int jb = a_jmpAt();
    a_patchCbz(j1, 2, txtN);
    a_mov_reg(0, 1);
    a_patchB(jb, l1);
  } else die("x64 backend pending");
}
static void EM_callAt(int nameIdx) {
  if (gIsAarch) {
    int at = txtN;
    e32(0x94000000u);
    pushFixCall(at, nameIdx);
  } else die("x64 backend pending");
}
static void EM_storeArgReg(int i, int slot) {
  if (gIsAarch) a_ldr(i, 31, slotOff(slot));
  else die("x64 backend pending");
}
static void EM_errToStub(void) {
  if (gIsAarch) {
    int j = a_jmpAt();
    a_patchB(j, errStubAt);
  } else die("x64 backend pending");
}

static void emitErrStub(void) {
  errStubAt = txtN;
  if (gIsAarch) {
    a_mov_reg(1, 0);
    a_mov_imm(2, 0);
    int l1 = txtN;
    a_ldrb(3, 1);
    int j1 = a_cbzAt(3, 1);
    a_add_imm(1, 1, 1);
    a_add_imm(2, 2, 1);
    int jb = a_jmpAt();
    a_patchCbz(j1, 3, txtN);
    a_mov_reg(3, 0);
    a_mov_imm(0, 2);
    a_mov_reg(1, 3);
    a_mov_imm(8, 64);
    a_svc();
    a_mov_imm(0, 1);
    a_mov_imm(8, 94);
    a_svc();
    a_patchB(jb, l1);
  } else die("x64 backend pending");
}

static void emitEntry(void) {
  if (gIsAarch) {
    a_mov_imm(0, 0);
    a_mov_imm(1, ARENA_SIZE + STACK_SIZE);
    a_mov_imm(2, 3);
    a_mov_imm(3, 0x22);
    a_movn(4, 0);
    a_mov_reg(5, 31);
    a_mov_imm(8, 222);
    a_svc();
    EM_dataAddr(9, (int)gDynSize);
    a_mov_imm(1, ARENA_SIZE);
    a_add_reg(2, 0, 1);
    a_str(0, 9, 0);
    a_str(0, 9, 8);
    a_str(2, 9, 16);
    a_mov_imm(3, ARENA_SIZE + STACK_SIZE - 16);
    a_add_reg(3, 0, 3);
    e32(0x9100007Fu);
    EM_callAt(-2);
    a_mov_imm(8, 94);
    a_svc();
  } else die("x64 backend pending");
}

static void a_ldrb_reg(int rt, int rn, int rm) { e32(0x38606800u | ((unsigned)rm << 16) | ((unsigned)rn << 5) | (unsigned)rt); }
static void a_strb_reg(int rt, int rn, int rm) { e32(0x38006800u | ((unsigned)rm << 16) | ((unsigned)rn << 5) | (unsigned)rt); }
static void a_mov_sp_acc(void) { e32(0x910003E0u); }
static void emitAlloc(int sizeSlot, int dst) {
  EM_loadAcc(sizeSlot);
  EM_dataAddr(9, (int)gDynSize);
  a_ldr(10, 9, 8);
  a_ldr(11, 9, 16);
  a_mov_imm(13, 15);
  a_add_reg(14, 10, 13);
  a_movn(13, 15);
  a_and_reg(14, 14, 13);
  a_add_reg(13, 14, 0);
  a_cmp_reg(13, 11);
  int joom = a_bcondAt(8);
  a_str(13, 9, 8);
  a_mov_reg(0, 14);
  int jok = a_jmpAt();
  int msgOff = rodataCstr("solid: out of memory\n");
  int oomAt = txtN;
  EM_addrOf(msgOff);
  EM_errToStub();
  int storeAt = txtN;
  EM_storeAcc(dst);
  a_patchBcond(joom, 8, oomAt);
  a_patchB(jok, storeAt);
}
static void emitBinOpR(char op) {
  if (op == '/') EM_div(0);
  else if (op == '%') EM_div(1);
  else if (op == '&' || op == '|' || op == '^') EM_bitwise(op);
  else EM_binArith(op);
}
static void emitCompound(char op, int aSlot, int bSlot, int dst) {
  EM_loadAcc(aSlot);
  EM_loadOp1(bSlot);
  emitBinOpR(op);
  EM_storeAcc(dst);
}
static void emitDieMsg(const char *msg) {
  int msgOff = rodataCstr(msg);
  EM_addrOf(msgOff);
  EM_errToStub();
}
static void emitBoundsCheck(int baseSlot, int idxSlot, int isArray) {
  EM_loadAcc(baseSlot);
  if (isArray) a_ldr(10, 0, 0);
  else { EM_strlenAcc(); a_mov_reg(10, 0); }
  EM_loadAcc(idxSlot);
  a_cmp_reg(0, 10);
  int jbad = a_bcondAt(2);
  int jskip = a_jmpAt();
  int badAt = txtN;
  emitDieMsg("solid: index out of range\n");
  a_patchBcond(jbad, 2, badAt);
  a_patchB(jskip, txtN);
}
static void emitCopyWords(void) {
  int l1 = txtN;
  int jz = a_cbzAt(2, 1);
  a_ldr(3, 1, 0);
  a_str(3, 0, 0);
  a_add_imm(0, 0, 8);
  a_add_imm(1, 1, 8);
  a_sub_imm(2, 2, 1);
  int jb = a_jmpAt();
  int end = txtN;
  a_patchCbz(jz, 2, end);
  a_patchB(jb, l1);
}
static void emitCopyBytes(void) {
  int l1 = txtN;
  int jz = a_cbzAt(2, 1);
  a_ldrb(3, 1);
  a_strb(3, 0);
  a_add_imm(0, 0, 1);
  a_add_imm(1, 1, 1);
  a_sub_imm(2, 2, 1);
  int jb = a_jmpAt();
  int end = txtN;
  a_patchCbz(jz, 2, end);
  a_patchB(jb, l1);
}
static void emitIdxScale(int idxReg) {
  a_mov_imm(3, 3);
  a_lslv(idxReg, idxReg, 3);
}
static void EM_loadToReg(int reg, int slot) {
  if (gIsAarch) a_ldr(reg, 31, slotOff(slot));
  else die("x64 backend pending");
}
static void genExpr(Node *n, int dst);
static void genStmt(Node *n);

static void genIntrinsic(Node *n, int dst) {
  const char *nm = n->s;
  if (!gIsAarch) die("x64 backend pending");
  if (!strcmp(nm, "$write")) {
    int s0 = newSlot(), s1 = newSlot(), s2 = newSlot();
    genExpr(n->kids[0], s0); genExpr(n->kids[1], s1); genExpr(n->kids[2], s2);
    a_ldr(0, 31, slotOff(s0));
    a_ldr(1, 31, slotOff(s1));
    a_ldr(2, 31, slotOff(s2));
    a_mov_imm(8, 64);
    a_svc();
    EM_storeAcc(dst);
    return;
  }
  if (!strcmp(nm, "$peek8") || !strcmp(nm, "$peek32") || !strcmp(nm, "$peek64")) {
    int s0 = newSlot();
    genExpr(n->kids[0], s0);
    EM_loadAcc(s0);
    if (nm[5] == '8') a_ldrb(0, 0);
    else if (nm[5] == '3') a_ldr32(0, 0);
    else a_ldr(0, 0, 0);
    EM_storeAcc(dst);
    return;
  }
  if (!strcmp(nm, "$poke8") || !strcmp(nm, "$poke32") || !strcmp(nm, "$poke64")) {
    int s0 = newSlot(), s1 = newSlot();
    genExpr(n->kids[0], s0);
    genExpr(n->kids[1], s1);
    EM_loadAcc(s0);
    EM_loadOp1(s1);
    if (nm[5] == '8') a_strb(1, 0);
    else if (nm[5] == '3') a_str32(1, 0);
    else a_str(1, 0, 0);
    EM_movAccImm(0);
    EM_storeAcc(dst);
    return;
  }
  if (!strcmp(nm, "$alloc")) {
    int s0 = newSlot();
    genExpr(n->kids[0], s0);
    emitAlloc(s0, dst);
    return;
  }
  if (!strcmp(nm, "$push")) {
    int s0 = newSlot(), s1 = newSlot();
    genExpr(n->kids[0], s0);
    genExpr(n->kids[1], s1);
    int lenS = newSlot(), capS = newSlot(), ncS = newSlot();
    EM_loadAcc(s0); a_ldr(0, 0, 0); EM_storeAcc(lenS);
    EM_loadAcc(s0); a_ldr(0, 0, 8); EM_storeAcc(capS);
    EM_loadAcc(capS);
    EM_loadOp1(lenS);
    a_cmp_reg(0, 1);
    int jA = a_bcondAt(8);
    EM_loadAcc(capS);
    a_add_reg(2, 0, 0);
    EM_loadAcc(capS);
    a_cmp_imm(0, 0);
    int jB = a_bcondAt(0);
    a_mov_reg(0, 2);
    int jC = a_jmpAt();
    int at4 = txtN;
    a_mov_imm(0, 4);
    int jD = a_jmpAt();
    EM_loadAcc(capS);
    int join = txtN;
    a_patchB(jD, join);
    a_patchBcond(jA, 8, join);
    a_patchBcond(jB, 0, at4);
    a_patchB(jC, join);
    EM_storeAcc(ncS);
    int szS = newSlot();
    EM_loadAcc(ncS);
    a_mov_imm(3, 3);
    a_lslv(0, 0, 3);
    a_add_imm(0, 0, 16);
    EM_storeAcc(szS);
    int np = newSlot();
    emitAlloc(szS, np);
    EM_loadAcc(np);
    a_add_imm(0, 0, 16);
    EM_loadToReg(1, s0);
    a_add_imm(1, 1, 16);
    EM_loadToReg(2, lenS);
    emitCopyWords();
    EM_loadToReg(1, lenS);
    a_add_imm(1, 1, 1);
    EM_loadToReg(0, np);
    a_str(1, 0, 0);
    EM_loadToReg(1, ncS);
    EM_loadToReg(0, np);
    a_str(1, 0, 8);
    EM_loadToReg(1, lenS);
    emitIdxScale(1);
    EM_loadToReg(0, np);
    a_add_imm(0, 0, 16);
    a_add_reg(0, 0, 1);
    EM_loadToReg(2, s1);
    a_str(2, 0, 0);
    EM_loadAcc(np);
    EM_storeAcc(dst);
    return;
  }
  if (!strcmp(nm, "$len")) {
    int s0 = newSlot();
    genExpr(n->kids[0], s0);
    EM_loadAcc(s0);
    EM_strlenAcc();
    EM_storeAcc(dst);
    return;
  }
  if (!strcmp(nm, "$print") || !strcmp(nm, "$println")) {
    int s0 = newSlot();
    genExpr(n->kids[0], s0);
    EM_loadAcc(s0);
    a_mov_reg(9, 0);
    EM_strlenAcc();
    a_mov_reg(2, 0);
    a_mov_reg(1, 9);
    a_mov_imm(0, 1);
    a_mov_imm(8, 64);
    a_svc();
    if (nm[6] == 'l') {
      int nlOff = rodataCstr("\n");
      EM_addrOf(nlOff);
      a_mov_reg(1, 0);
      a_mov_imm(2, 1);
      a_mov_imm(0, 1);
      a_mov_imm(8, 64);
      a_svc();
    }
    EM_movAccImm(0);
    EM_storeAcc(dst);
    return;
  }
  if (!strcmp(nm, "$exit")) {
    int s0 = newSlot();
    genExpr(n->kids[0], s0);
    EM_loadAcc(s0);
    a_mov_imm(8, 94);
    a_svc();
    return;
  }
  if (!strcmp(nm, "$open")) {
    int s0 = newSlot(), s1 = newSlot(), s2 = newSlot();
    genExpr(n->kids[0], s0); genExpr(n->kids[1], s1); genExpr(n->kids[2], s2);
    a_mov_imm(0, -100);
    a_ldr(1, 31, slotOff(s0));
    a_ldr(2, 31, slotOff(s1));
    a_ldr(3, 31, slotOff(s2));
    a_mov_imm(8, 56);
    a_svc();
    EM_storeAcc(dst);
    return;
  }
  if (!strcmp(nm, "$close")) {
    int s0 = newSlot();
    genExpr(n->kids[0], s0);
    EM_loadAcc(s0);
    a_mov_imm(8, 57);
    a_svc();
    EM_movAccImm(0);
    EM_storeAcc(dst);
    return;
  }
  if (!strcmp(nm, "$read")) {
    int s0 = newSlot(), s1 = newSlot(), s2 = newSlot();
    genExpr(n->kids[0], s0); genExpr(n->kids[1], s1); genExpr(n->kids[2], s2);
    a_ldr(0, 31, slotOff(s0));
    a_ldr(1, 31, slotOff(s1));
    a_ldr(2, 31, slotOff(s2));
    a_mov_imm(8, 63);
    a_svc();
    EM_storeAcc(dst);
    return;
  }
  if (!strcmp(nm, "$copy")) {
    int s0 = newSlot(), s1 = newSlot(), s2 = newSlot();
    genExpr(n->kids[0], s0); genExpr(n->kids[1], s1); genExpr(n->kids[2], s2);
    a_ldr(0, 31, slotOff(s0));
    a_ldr(1, 31, slotOff(s1));
    a_ldr(2, 31, slotOff(s2));
    a_mov_reg(9, 2);
    int l1 = txtN;
    int jz = a_cbzAt(2, 1);
    a_ldrb(3, 1);
    a_strb(3, 0);
    a_add_imm(0, 0, 1);
    a_add_imm(1, 1, 1);
    a_sub_imm(2, 2, 1);
    int jb = a_jmpAt();
    a_patchCbz(jz, 2, txtN);
    a_mov_reg(0, 9);
    a_patchB(jb, l1);
    EM_storeAcc(dst);
    return;
  }
  if (!strcmp(nm, "$add_wrap") || !strcmp(nm, "$sub_wrap") || !strcmp(nm, "$mul_wrap")) {
    int sa = newSlot(), sb = newSlot();
    genExpr(n->kids[0], sa);
    genExpr(n->kids[1], sb);
    EM_loadAcc(sa);
    EM_loadOp1(sb);
    if (nm[1] == 'a') EM_binArith('+');
    else if (nm[1] == 's') EM_binArith('-');
    else EM_binArith('*');
    EM_storeAcc(dst);
    return;
  }
  die("solid: intrinsic not supported natively yet");
}

static void genExpr(Node *n, int dst) {
  if (!n) { EM_movAccImm(0); EM_storeAcc(dst); return; }
  switch (n->k) {
    case N_NUM: EM_movAccImm(n->n); EM_storeAcc(dst); return;
    case N_STR: {
      int off = rodataStr(n->s, (int)strlen(n->s));
      EM_addrOf(off);
      EM_storeAcc(dst);
      return;
    }
    case N_VAR: {
      if (!strcmp(n->s, "true")) { EM_movAccImm(1); EM_storeAcc(dst); return; }
      if (!strcmp(n->s, "false")) { EM_movAccImm(0); EM_storeAcc(dst); return; }
      int slot = findBind(n->s);
      if (slot < 0) die("solid: undefined variable");
      if (slot != dst) { EM_loadAcc(slot); EM_storeAcc(dst); }
      return;
    }
    case N_UN: {
      if (!strcmp(n->s, "&")) {
        if (n->a->k == N_VAR) {
          int slot = findBind(n->a->s);
          if (slot < 0) die("solid: undefined variable");
          a_mov_sp_acc();
          a_add_imm(0, 0, SLOT_FRAME - 8 * (slot + 1));
          EM_storeAcc(dst);
          return;
        }
        if (n->a->k == N_MEMBER) {
          Type *rt = inferType(n->a->a);
          if (rt && rt->kind == TY_PTR && rt->elem && rt->elem->kind == TY_RECORD) rt = rt->elem;
          if (!rt || rt->kind != TY_RECORD) die("solid: &field requires a record");
          int fi = fieldIdxOf(rt->name, n->a->s);
          if (fi < 0) die("solid: unknown field");
          int s = newSlot();
          genExpr(n->a->a, s);
          EM_loadAcc(s);
          a_add_imm(0, 0, 16 + 8 * fi);
          EM_storeAcc(dst);
          return;
        }
        if (n->a->k == N_INDEX) {
          Type *bt = inferType(n->a->a);
          if (!bt || (bt->kind != TY_ARRAY && bt->kind != TY_STR)) die("solid: &index requires an array or string");
          int s = newSlot(), si = newSlot();
          genExpr(n->a->a, s);
          genExpr(n->a->b, si);
          emitBoundsCheck(s, si, bt->kind == TY_ARRAY);
          EM_loadAcc(s);
          EM_loadToReg(1, si);
          emitIdxScale(1);
          a_add_reg(0, 0, 1);
          if (bt->kind == TY_ARRAY) a_add_imm(0, 0, 16);
          EM_storeAcc(dst);
          return;
        }
        die("solid: address-of requires a variable, field, or index");
        return;
      }
      int s = newSlot();
      genExpr(n->a, s);
      EM_loadAcc(s);
      if (!strcmp(n->s, "-")) EM_neg();
      else if (!strcmp(n->s, "not")) EM_lognot();
      else if (!strcmp(n->s, "~")) EM_bnot();
      else if (!strcmp(n->s, "*")) a_ldr(0, 0, 0);
      else die("solid: unary operator not supported natively");
      EM_storeAcc(dst);
      return;
    }
    case N_BIN: {
      const char *op = n->s;
      if (!strcmp(op, "&&")) {
        int s = newSlot();
        genExpr(n->a, s);
        EM_loadAcc(s);
        EM_cmpAccImm(0);
        int j = EM_jcc(CC_EQ);
        genExpr(n->b, dst);
        int e = EM_jmp();
        EM_patchJcc(j, CC_EQ, txtN);
        EM_movAccImm(0);
        EM_storeAcc(dst);
        EM_patchJmp(e, txtN);
        return;
      }
      if (!strcmp(op, "||")) {
        int s = newSlot();
        genExpr(n->a, s);
        EM_loadAcc(s);
        EM_cmpAccImm(0);
        int j = EM_jcc(CC_EQ);
        EM_movAccImm(1);
        EM_storeAcc(dst);
        int e = EM_jmp();
        EM_patchJcc(j, CC_EQ, txtN);
        genExpr(n->b, dst);
        EM_patchJmp(e, txtN);
        return;
      }
      int sa = newSlot(), sb = newSlot();
      genExpr(n->a, sa);
      genExpr(n->b, sb);
      if (!strcmp(op, "/") || !strcmp(op, "%")) {
        EM_loadAcc(sa);
        EM_loadOp1(sb);
        EM_div(op[0] == '%');
      } else {
        EM_loadAcc(sa);
        EM_loadOp1(sb);
        if (!strcmp(op, "+") || !strcmp(op, "-") || !strcmp(op, "*")) EM_binArith(op[0]);
        else if (!strcmp(op, "==")) { a_cmp_reg(0, 1); EM_setCC(CC_EQ); }
        else if (!strcmp(op, "!=")) { a_cmp_reg(0, 1); EM_setCC(CC_NE); }
        else if (!strcmp(op, "<")) { a_cmp_reg(0, 1); EM_setCC(CC_LT); }
        else if (!strcmp(op, "<=")) { a_cmp_reg(0, 1); EM_setCC(CC_LE); }
        else if (!strcmp(op, ">")) { a_cmp_reg(0, 1); EM_setCC(CC_GT); }
        else if (!strcmp(op, ">=")) { a_cmp_reg(0, 1); EM_setCC(CC_GE); }
        else if (!strcmp(op, "&") || !strcmp(op, "|") || !strcmp(op, "^")) EM_bitwise(op[0]);
        else if (!strcmp(op, "<<") || !strcmp(op, ">>")) EM_shift(op[0] == '<');
        else die("solid: operator not supported natively");
      }
      EM_storeAcc(dst);
      return;
    }
    case N_MEMBER: {
      if (!strcmp(n->s, "len")) {
        if (n->a && n->a->k == N_STR) {
          EM_movAccImm((long long)strlen(n->a->s));
          EM_storeAcc(dst);
          return;
        }
        if (n->a && n->a->k == N_ARRAYLIT) {
          EM_movAccImm(n->a->nkids);
          EM_storeAcc(dst);
          return;
        }
        Type *bt = inferType(n->a);
        if (bt && bt->kind == TY_ARRAY) {
          int s = newSlot();
          genExpr(n->a, s);
          EM_loadAcc(s);
          a_ldr(0, 0, 0);
          EM_storeAcc(dst);
          return;
        }
        if (bt && bt->kind == TY_RECORD) {
          int ti = findTypeIdx(bt->name);
          EM_movAccImm(ti >= 0 ? typeReg[ti].nfields : 0);
          EM_storeAcc(dst);
          return;
        }
        int s = newSlot();
        genExpr(n->a, s);
        EM_loadAcc(s);
        EM_strlenAcc();
        EM_storeAcc(dst);
        return;
      }
      Type *rt = inferType(n->a);
      if (rt && rt->kind == TY_PTR && rt->elem && rt->elem->kind == TY_RECORD) rt = rt->elem;
      if (!rt || rt->kind != TY_RECORD) die("solid: field access requires a record");
      int fi = fieldIdxOf(rt->name, n->s);
      if (fi < 0) die("solid: unknown field");
      int s = newSlot();
      genExpr(n->a, s);
      EM_loadAcc(s);
      a_ldr(0, 0, 16 + 8 * fi);
      EM_storeAcc(dst);
      return;
    }
    case N_STRUCTLIT: {
      int ti = findTypeIdx(n->s);
      if (ti < 0) die("solid: unknown type");
      int nf = typeReg[ti].nfields;
      if (nf > 64) die("too many fields");
      int szS = newSlot();
      EM_movAccImm(16 + 8 * nf);
      EM_storeAcc(szS);
      int p = newSlot();
      emitAlloc(szS, p);
      EM_loadAcc(p); a_mov_imm(1, nf); a_str(1, 0, 0);
      EM_loadAcc(p); a_mov_imm(1, nf); a_str(1, 0, 8);
      for (int fi = 0; fi < nf; fi++) {
        Node *found = NULL;
        for (int k = 0; k < n->nkids; k++) if (!strcmp(n->kids[k]->s, typeReg[ti].fields[fi])) found = n->kids[k];
        int vs = newSlot();
        if (found) genExpr(found->a, vs);
        else { EM_movAccImm(0); EM_storeAcc(vs); }
        EM_loadAcc(p);
        EM_loadOp1(vs);
        a_str(1, 0, 16 + 8 * fi);
      }
      EM_loadAcc(p);
      EM_storeAcc(dst);
      return;
    }
    case N_ARRAYLIT: {
      int nk = n->nkids;
      if (16 + 8 * nk > 32760) die("array literal too large");
      int szS = newSlot();
      EM_movAccImm(16 + 8 * (nk > 0 ? nk : 1));
      EM_storeAcc(szS);
      int p = newSlot();
      emitAlloc(szS, p);
      EM_loadAcc(p); a_mov_imm(1, nk); a_str(1, 0, 0);
      EM_loadAcc(p); a_mov_imm(1, nk > 0 ? nk : 1); a_str(1, 0, 8);
      for (int i = 0; i < nk; i++) {
        int vs = newSlot();
        genExpr(n->kids[i], vs);
        EM_loadAcc(p);
        EM_loadOp1(vs);
        a_add_imm(0, 0, 16 + 8 * i);
        a_str(1, 0, 0);
      }
      EM_loadAcc(p);
      EM_storeAcc(dst);
      return;
    }
    case N_INDEX: {
      Type *bt = inferType(n->a);
      if (!bt || (bt->kind != TY_ARRAY && bt->kind != TY_STR)) die("solid: indexing requires an array or string");
      if (n->b && n->b->k == N_BIN && !strcmp(n->b->s, "..")) {
        int bs = newSlot(), lo = newSlot(), hi = newSlot();
        genExpr(n->a, bs);
        genExpr(n->b->a, lo);
        genExpr(n->b->b, hi);
        EM_loadAcc(lo);
        EM_cmpAccImm(0);
        int j1 = a_bcondAt(11);
        int s1 = a_jmpAt();
        int bad1 = txtN;
        emitDieMsg("solid: slice out of range\n");
        a_patchBcond(j1, 11, bad1);
        a_patchB(s1, txtN);
        int lenS = newSlot();
        EM_loadAcc(bs);
        if (bt->kind == TY_ARRAY) { a_ldr(0, 0, 0); EM_storeAcc(lenS); }
        else { EM_strlenAcc(); EM_storeAcc(lenS); }
        EM_loadAcc(hi);
        EM_loadAcc(lenS);
        a_cmp_reg(0, 1);
        int j2 = a_bcondAt(12);
        int s2 = a_jmpAt();
        int bad2 = txtN;
        emitDieMsg("solid: slice out of range\n");
        a_patchBcond(j2, 12, bad2);
        a_patchB(s2, txtN);
        EM_loadAcc(hi);
        EM_loadOp1(lo);
        a_cmp_reg(0, 1);
        int j3 = a_bcondAt(11);
        int s3 = a_jmpAt();
        int bad3 = txtN;
        emitDieMsg("solid: slice out of range\n");
        a_patchBcond(j3, 11, bad3);
        a_patchB(s3, txtN);
        int cnt = newSlot();
        EM_loadAcc(hi);
        EM_loadOp1(lo);
        a_sub_reg(0, 0, 1);
        EM_storeAcc(cnt);
        int capS = newSlot();
        EM_loadAcc(cnt);
        a_cmp_imm(0, 0);
        int jz = a_bcondAt(0);
        EM_loadAcc(cnt);
        int jC = a_jmpAt();
        int at1 = txtN;
        a_mov_imm(0, 1);
        int join = txtN;
        a_patchBcond(jz, 0, at1);
        a_patchB(jC, join);
        EM_storeAcc(capS);
        int szS = newSlot();
        if (bt->kind == TY_ARRAY) {
          EM_loadAcc(capS);
          a_mov_imm(3, 3);
          a_lslv(0, 0, 3);
          a_add_imm(0, 0, 16);
        } else {
          EM_loadAcc(cnt);
          a_add_imm(0, 0, 1);
        }
        EM_storeAcc(szS);
        int np = newSlot();
        emitAlloc(szS, np);
        if (bt->kind == TY_ARRAY) {
          EM_loadToReg(0, np);
          a_add_imm(0, 0, 16);
          EM_loadToReg(1, bs);
          a_add_imm(1, 1, 16);
          EM_loadToReg(4, lo);
          emitIdxScale(4);
          a_add_reg(1, 1, 4);
          EM_loadToReg(2, cnt);
          emitCopyWords();
          EM_loadToReg(1, cnt);
          EM_loadToReg(0, np);
          a_str(1, 0, 0);
          EM_loadToReg(1, capS);
          EM_loadToReg(0, np);
          a_str(1, 0, 8);
        } else {
          EM_loadToReg(1, bs);
          EM_loadToReg(4, lo);
          a_add_reg(1, 1, 4);
          EM_loadToReg(0, np);
          EM_loadToReg(2, cnt);
          emitCopyBytes();
          EM_loadToReg(0, np);
          EM_loadToReg(1, cnt);
          a_add_reg(0, 0, 1);
          a_mov_imm(2, 0);
          a_strb(2, 0);
        }
        EM_loadAcc(np);
        EM_storeAcc(dst);
        return;
      }
      int bs = newSlot(), is = newSlot();
      genExpr(n->a, bs);
      genExpr(n->b, is);
      emitBoundsCheck(bs, is, bt->kind == TY_ARRAY);
      if (bt->kind == TY_ARRAY) {
        EM_loadAcc(bs);
        EM_loadToReg(1, is);
        emitIdxScale(1);
        a_add_imm(0, 0, 16);
        a_add_reg(0, 0, 1);
        a_ldr(0, 0, 0);
        EM_storeAcc(dst);
      } else {
        EM_loadAcc(bs);
        EM_loadToReg(1, is);
        a_ldrb_reg(0, 0, 1);
        EM_storeAcc(dst);
      }
      return;
    }
    case N_CALL: {
      if (n->s[0] == '$') { genIntrinsic(n, dst); return; }
      if (n->a && n->a->k == N_MEMBER && n->a->a) {
        Node *recv = n->a->a;
        const char *mname = n->a->s;
        const char *owner = methodOwner(recv);
        int isTypeName = recv->k == N_VAR && owner && owner == recv->s;
        if (owner) {
          int tg = findTagInType(owner, mname);
          if (tg >= 0) die("solid: enums not supported natively yet");
          char full[400];
          snprintf(full, sizeof(full), "%s.%s", owner, mname);
          int fidx = findCFunc(full);
          if (fidx < 0) die("solid: unknown method");
          SCFunc *fn = &scf[fidx];
          int hasSelf = fn->nparams > 0 && fn->pparams[0] && !strcmp(fn->pparams[0], "self");
          if (hasSelf && isTypeName) die("solid: method call on a type name needs an instance receiver");
          if (fn->nparams > 8) die("solid: too many parameters for native backend");
          if (hasSelf ? (fn->nparams != n->nkids + 1) : (fn->nparams != n->nkids)) die("solid: call arity mismatch");
          int aslots[9];
          int off = hasSelf ? 1 : 0;
          if (hasSelf) { aslots[0] = newSlot(); genExpr(recv, aslots[0]); }
          for (int i = 0; i < n->nkids; i++) { aslots[off + i] = newSlot(); genExpr(n->kids[i], aslots[off + i]); }
          for (int i = 0; i < fn->nparams; i++) EM_storeArgReg(i, aslots[i]);
          EM_callAt(fidx);
          EM_storeAcc(dst);
          return;
        }
                die("solid: method call needs a known receiver type");
      }
      int idx = findCFunc(n->s);
      if (idx < 0) {
        if (findTagIdx(n->s) >= 0) die("solid: enums not supported natively yet");
        die("solid: unknown function");
      }
      SCFunc *fn = &scf[idx];
      if (fn->nparams > 8) die("solid: too many parameters for native backend");
      if (fn->nparams != n->nkids) die("solid: call arity mismatch");
      int aslots[8];
      for (int i = 0; i < fn->nparams; i++) { aslots[i] = newSlot(); genExpr(n->kids[i], aslots[i]); }
      for (int i = 0; i < fn->nparams; i++) EM_storeArgReg(i, aslots[i]);
      EM_callAt(idx);
      EM_storeAcc(dst);
      return;
    }
    default:
      die("solid: expression not supported natively");
  }
}

static void genStmt(Node *n) {
  if (!n) return;
  switch (n->k) {
    case N_BLOCK:
      for (int i = 0; i < n->nkids; i++) genStmt(n->kids[i]);
      return;
    case N_STATIC:
      die("solid: static globals not supported natively yet");
      return;
    case N_MATCH:
      die("solid: enums not supported natively yet");
      return;
    case N_LET: {
      int s = newSlot();
      genExpr(n->a, s);
      bindSlotT(n->s, s, inferType(n->a));
      return;
    }
    case N_RET: {
      int s = newSlot();
      if (n->a) genExpr(n->a, s);
      EM_loadAcc(s);
      EM_epilogue();
      return;
    }
    case N_EXPRSTMT: {
      int s = newSlot();
      genExpr(n->a, s);
      return;
    }
    case N_IF: {
      int s = newSlot();
      genExpr(n->a, s);
      EM_loadAcc(s);
      EM_cmpAccImm(0);
      int jelse = EM_jcc(CC_EQ);
      genStmt(n->b);
      if (n->c) {
        int jend = EM_jmp();
        EM_patchJcc(jelse, CC_EQ, txtN);
        genStmt(n->c);
        EM_patchJmp(jend, txtN);
      } else {
        EM_patchJcc(jelse, CC_EQ, txtN);
      }
      return;
    }
    case N_WHILE: {
      int saveB = nBrk, saveC = nCont;
      int start = txtN;
      int s = newSlot();
      genExpr(n->a, s);
      EM_loadAcc(s);
      EM_cmpAccImm(0);
      int jend = EM_jcc(CC_EQ);
      genStmt(n->b);
      for (int i = saveC; i < nCont; i++) EM_patchJmp(contList[i], txtN);
      if (n->c) genStmt(n->c);
      EM_patchJmp(EM_jmp(), start);
      EM_patchJcc(jend, CC_EQ, txtN);
      for (int i = saveB; i < nBrk; i++) EM_patchJmp(brkList[i], txtN);
      nBrk = saveB; nCont = saveC;
      return;
    }
    case N_DO: {
      int saveB = nBrk, saveC = nCont;
      int start = txtN;
      genStmt(n->b);
      for (int i = saveC; i < nCont; i++) EM_patchJmp(contList[i], txtN);
      int s = newSlot();
      genExpr(n->a, s);
      EM_loadAcc(s);
      EM_cmpAccImm(0);
      int jback = EM_jcc(CC_NE);
      EM_patchJcc(jback, CC_NE, start);
      nBrk = saveB; nCont = saveC;
      return;
    }
    case N_FOR: {
      if (!n->a || n->a->k != N_RANGE) {
        Type *f_bt = inferType(n->a);
        if (!f_bt || f_bt->kind != TY_ARRAY) die("solid: only range/array for-loops supported natively");
        Type *f_elem = f_bt->elem;
        int saveB = nBrk, saveC = nCont;
        int bs = newSlot();
        genExpr(n->a, bs);
        int lenS = newSlot();
        EM_loadAcc(bs);
        a_ldr(0, 0, 0);
        EM_storeAcc(lenS);
        int is = newSlot(), vs = newSlot();
        EM_movAccImm(0);
        EM_storeAcc(is);
        int start = txtN;
        EM_loadAcc(is);
        EM_loadOp1(lenS);
        a_cmp_reg(0, 1);
        int jend = EM_jcc(CC_GE);
        if (n->c) bindSlotT(n->s, is, typeInt());
        EM_loadAcc(bs);
        EM_loadToReg(1, is);
        emitIdxScale(1);
        a_add_imm(0, 0, 16);
        a_add_reg(0, 0, 1);
        a_ldr(0, 0, 0);
        EM_storeAcc(vs);
        if (n->c) bindSlotT(n->c->s, vs, f_elem);
        else bindSlotT(n->s, vs, f_elem);
        genStmt(n->b);
        for (int i = saveC; i < nCont; i++) EM_patchJmp(contList[i], txtN);
        EM_loadAcc(is);
        a_add_imm(0, 0, 1);
        EM_storeAcc(is);
        EM_patchJmp(EM_jmp(), start);
        EM_patchJcc(jend, CC_GE, txtN);
        for (int i = saveB; i < nBrk; i++) EM_patchJmp(brkList[i], txtN);
        nBrk = saveB; nCont = saveC;
        return;
      }
      int saveB = nBrk, saveC = nCont;
      int slo = newSlot(), shi = newSlot(), si = newSlot();
      genExpr(n->a->a, slo);
      genExpr(n->a->b, shi);
      EM_loadAcc(slo);
      EM_storeAcc(si);
      int start = txtN;
      EM_loadAcc(si);
      EM_loadOp1(shi);
      a_cmp_reg(0, 1);
      int jend = EM_jcc(CC_GE);
      bindSlot(n->s, si);
      genStmt(n->b);
      for (int i = saveC; i < nCont; i++) EM_patchJmp(contList[i], txtN);
      EM_loadAcc(si);
      a_add_imm(0, 0, 1);
      EM_storeAcc(si);
      EM_patchJmp(EM_jmp(), start);
      EM_patchJcc(jend, CC_GE, txtN);
      for (int i = saveB; i < nBrk; i++) EM_patchJmp(brkList[i], txtN);
      nBrk = saveB; nCont = saveC;
      return;
    }
    case N_LOOP: {
      int saveB = nBrk, saveC = nCont;
      int start = txtN;
      genStmt(n->b);
      for (int i = saveC; i < nCont; i++) EM_patchJmp(contList[i], txtN);
      EM_patchJmp(EM_jmp(), start);
      for (int i = saveB; i < nBrk; i++) EM_patchJmp(brkList[i], txtN);
      nBrk = saveB; nCont = saveC;
      return;
    }
    case N_BREAK: {
      if (nBrk >= 4096) die("too many breaks");
      brkList[nBrk++] = EM_jmp();
      return;
    }
    case N_CONTINUE: {
      if (nCont >= 4096) die("too many continues");
      contList[nCont++] = EM_jmp();
      return;
    }
    case N_ASSIGNFIELD: {
      Node *base = n->a->a;
      Type *rt = inferType(base);
      if (rt && rt->kind == TY_PTR && rt->elem && rt->elem->kind == TY_RECORD) rt = rt->elem;
      if (!rt || rt->kind != TY_RECORD) die("solid: field assignment requires a record");
      int fi = fieldIdxOf(rt->name, n->a->s);
      if (fi < 0) die("solid: unknown field");
      int bs = newSlot();
      genExpr(base, bs);
      if (n->n == 0) {
        int vs = newSlot();
        genExpr(n->b, vs);
        EM_loadAcc(bs);
        EM_loadOp1(vs);
        a_str(1, 0, 16 + 8 * fi);
      } else {
        static const char aops2[11] = {0, '+', '-', '*', '/', '%', '&', '|', '^', 0, 0};
        char op = aops2[n->n];
        if (!op) die("solid: bad assign op");
        int tmp = newSlot();
        genExpr(n->b, tmp);
        EM_loadAcc(bs);
        a_ldr(0, 0, 16 + 8 * fi);
        EM_loadOp1(tmp);
        emitBinOpR(op);
        EM_loadToReg(1, bs);
        a_str(0, 1, 16 + 8 * fi);
      }
      return;
    }
    case N_ASSIGNIDX: {
      Node *ba = n->a->a;
      Type *bt = inferType(ba);
      if (!bt || (bt->kind != TY_ARRAY && bt->kind != TY_STR)) die("solid: indexed assignment requires an array or string");
      int isArray = bt->kind == TY_ARRAY;
      int bs = newSlot(), is = newSlot();
      genExpr(ba, bs);
      genExpr(n->a->b, is);
      emitBoundsCheck(bs, is, isArray);
      if (n->n == 0) {
        int vs = newSlot();
        genExpr(n->b, vs);
        EM_loadAcc(bs);
        EM_loadToReg(1, is);
        if (isArray) {
          emitIdxScale(1);
          a_add_imm(0, 0, 16);
          a_add_reg(2, 0, 1);
          EM_loadOp1(vs);
          a_str(1, 2, 0);
        } else {
          EM_loadToReg(2, vs);
          a_strb_reg(2, 0, 1);
        }
      } else {
        static const char aops3[11] = {0, '+', '-', '*', '/', '%', '&', '|', '^', 0, 0};
        char op = aops3[n->n];
        if (!op) die("solid: bad assign op");
        int tmp = newSlot();
        genExpr(n->b, tmp);
        EM_loadAcc(bs);
        EM_loadToReg(1, is);
        if (isArray) { emitIdxScale(1); a_add_imm(0, 0, 16); a_add_reg(0, 0, 1); a_ldr(0, 0, 0); }
        else a_ldrb_reg(0, 0, 1);
        EM_loadOp1(tmp);
        emitBinOpR(op);
        EM_loadToReg(2, bs);
        EM_loadToReg(3, is);
        if (isArray) { a_mov_imm(4, 3); a_lslv(3, 3, 4); a_add_imm(2, 2, 16); a_add_reg(2, 2, 3); a_str(0, 2, 0); }
        else a_strb_reg(0, 2, 3);
      }
      return;
    }
    case N_ASSIGNPTR: {
      int ps = newSlot();
      genExpr(n->a->a, ps);
      if (n->n == 0) {
        int vs = newSlot();
        genExpr(n->b, vs);
        EM_loadAcc(ps);
        EM_loadOp1(vs);
        a_str(1, 0, 0);
      } else {
        static const char aops4[11] = {0, '+', '-', '*', '/', '%', '&', '|', '^', 0, 0};
        char op = aops4[n->n];
        if (!op) die("solid: bad assign op");
        int tmp = newSlot();
        genExpr(n->b, tmp);
        EM_loadAcc(ps);
        a_ldr(0, 0, 0);
        EM_loadOp1(tmp);
        emitBinOpR(op);
        EM_loadToReg(2, ps);
        a_str(0, 2, 0);
      }
      return;
    }
    case N_ASSIGN: {
      if (n->a->k != N_VAR) die("solid: assignment target not supported natively yet");
      int slot = findBind(n->a->s);
      if (slot < 0) die("solid: undefined variable");
      if (n->n == 0) {
        genExpr(n->b, slot);
        Type *vt = findBindType(n->a->s);
        Type *rt = inferType(n->b);
        if (vt && rt && vt->kind == TY_ARRAY && rt->kind == TY_ARRAY && !vt->elem && rt->elem) {
          for (int i = nbind - 1; i >= 0; i--) if (!strcmp(bindNames[i], n->a->s)) { bindTypes[i] = rt; break; }
        }
        return;
      }
      static const char aops[11] = {0, '+', '-', '*', '/', '%', '&', '|', '^', '<', '>'};
      char op = aops[n->n];
      if (!op) die("solid: bad assign op");
      if (op == '<' || op == '>') die("solid: shift-assign not supported natively yet");
      int tmp = newSlot();
      genExpr(n->b, tmp);
      emitCompound(op, slot, tmp, slot);
      return;
    }
    default:
      die("solid: statement not supported natively");
  }
}

typedef struct {
  long long textOff, interpOff, dynsymOff, dynstrOff, hashOff, roStrOff, dOff, shOff, shstrOff, bodyEnd, stackTopOff;
  int nsec;
} ELFLayout;
static ELFLayout gL;

static void computeLayout(void) {
  long long interpLen = gAndroidFlavor ? (long long)strlen("/system/bin/linker64") + 1 : 0;
  gL.textOff = 0x1000;
  gL.interpOff = gL.textOff + ((txtN + 15) & ~15);
  gL.dynsymOff = gL.interpOff + ((interpLen + 15) & ~15);
  gL.dynstrOff = gL.dynsymOff + (gAndroidFlavor ? 48 : 0);
  gL.hashOff = gL.dynstrOff + (gAndroidFlavor ? 1 : 0);
  gL.roStrOff = (gL.hashOff + (gAndroidFlavor ? 16 : 0) + 7) & ~7LL;
  gL.dOff = (gL.roStrOff + roN + 0xfff) & ~0xfff;
  gL.bodyEnd = gL.dOff + gDynSize + 24;
  gL.nsec = gAndroidFlavor ? 10 : 5;
  gL.shOff = gL.bodyEnd;
  gL.shstrOff = gL.shOff + 64 * gL.nsec;
}

static void layoutAndPatch(void) {
  computeLayout();
  for (int i = 0; i < nFixAddr; i++) {
    int targetOff;
    if (fixAddr[i].isDat == 2) targetOff = (int)(gL.stackTopOff - 16);
    else if (fixAddr[i].isDat) targetOff = (int)(gL.dOff + fixAddr[i].off);
    else targetOff = (int)(gL.roStrOff + fixAddr[i].off);
    a_adrp_add_at(fixAddr[i].rt, targetOff, fixAddr[i].at);
  }
  for (int i = 0; i < nFixCall; i++) {
    int at = fixCall[i].at;
    int nameIdx = fixCall[i].nameIdx;
    int target;
    if (nameIdx == -2) target = gMainIdx >= 0 ? scf[gMainIdx].codeOff : -1;
    else target = (nameIdx >= 0 && nameIdx < nscf) ? scf[nameIdx].codeOff : -1;
    if (target < 0) die("solid: call target missing");
    if (gIsAarch) {
      long long off = ((long long)target - at) / 4;
      if (off < -(1 << 25) || off >= (1 << 25)) die("call out of range");
      w32(at, 0x94000000u | ((unsigned)(off & 0x3ffffff)));
    } else die("x64 backend pending");
  }
}

static void u16at(unsigned char *h, int at, unsigned v) { h[at] = (unsigned char)(v & 0xff); h[at + 1] = (unsigned char)((v >> 8) & 0xff); }
static void u32at(unsigned char *h, int at, unsigned long long v) { for (int i = 0; i < 4; i++) h[at + i] = (unsigned char)((v >> (8 * i)) & 0xff); }
static void u64at(unsigned char *h, int at, unsigned long long v) { for (int i = 0; i < 8; i++) h[at + i] = (unsigned char)((v >> (8 * i)) & 0xff); }

static void padTo(FILE *f, long long target) {
  static const unsigned char z[4096];
  long long n = target - (long long)ftell(f);
  if (n < 0) die("internal: elf layout drift");
  while (n > 0) { int w = n > 4096 ? 4096 : (int)n; fwrite(z, 1, (size_t)w, f); n -= w; }
}

static void secHdr(unsigned char *sh, int si, unsigned name, unsigned type, unsigned long long flags,
                   unsigned long long addr, unsigned long long off, unsigned long long size,
                   unsigned link, unsigned info, unsigned long long align, unsigned long long entsize) {
  unsigned char *p = sh + si * 64;
  u32at(p, 0, name);
  u32at(p, 4, type);
  u64at(p, 8, flags);
  u64at(p, 16, addr);
  u64at(p, 24, off);
  u64at(p, 32, size);
  u32at(p, 40, link);
  u32at(p, 44, info);
  u64at(p, 48, align);
  u64at(p, 56, entsize);
}

static void writeElf(const char *path) {
  FILE *f = fopen(path, "wb");
  if (!f) { perror(path); exit(1); }
  const char *interp = "/system/bin/linker64";
  int interpLen = (int)strlen(interp) + 1;
  computeLayout();
  int phnum = gAndroidFlavor ? 5 : 2;
  unsigned char h[64];
  memset(h, 0, sizeof(h));
  h[0] = 0x7f; h[1] = 'E'; h[2] = 'L'; h[3] = 'F';
  h[4] = 2; h[5] = 1; h[6] = 1;
  u16at(h, 16, 3);
  u16at(h, 18, 183);
  h[20] = 1;
  u64at(h, 24, TEXT_BASE + gL.textOff);
  u64at(h, 32, 64);
  u64at(h, 40, (unsigned long long)gL.shOff);
  u32at(h, 48, 0);
  u16at(h, 52, 64);
  u16at(h, 54, 56);
  u16at(h, 56, (unsigned)phnum);
  u16at(h, 58, 64);
  u16at(h, 60, (unsigned)gL.nsec);
  u16at(h, 62, (unsigned)(gL.nsec - 1));
  fwrite(h, 1, 64, f);
  unsigned char ph[5][56];
  memset(ph, 0, sizeof(ph));
  int nph = 0;
  if (gAndroidFlavor) {
    u32at(ph[nph], 0, 6); u32at(ph[nph], 4, 4);
    u64at(ph[nph], 8, 64);
    u64at(ph[nph], 16, TEXT_BASE + 64);
    u64at(ph[nph], 24, TEXT_BASE + 64);
    u64at(ph[nph], 32, 56 * 5);
    u64at(ph[nph], 40, 56 * 5);
    u64at(ph[nph], 48, 8);
    nph++;
  }
  u32at(ph[nph], 0, 1); u32at(ph[nph], 4, 5);
  u64at(ph[nph], 8, 0);
  u64at(ph[nph], 16, TEXT_BASE);
  u64at(ph[nph], 24, TEXT_BASE);
  u64at(ph[nph], 32, (unsigned long long)(gL.roStrOff + roN));
  u64at(ph[nph], 40, (unsigned long long)(gL.roStrOff + roN));
  u64at(ph[nph], 48, 0x1000);
  nph++;
  if (gAndroidFlavor) {
    u32at(ph[nph], 0, 3); u32at(ph[nph], 4, 4);
    u64at(ph[nph], 8, (unsigned long long)gL.interpOff);
    u64at(ph[nph], 16, TEXT_BASE + gL.interpOff);
    u64at(ph[nph], 24, TEXT_BASE + gL.interpOff);
    u64at(ph[nph], 32, (unsigned long long)interpLen);
    u64at(ph[nph], 40, (unsigned long long)interpLen);
    u64at(ph[nph], 48, 1);
    nph++;
  }
  u32at(ph[nph], 0, 1); u32at(ph[nph], 4, 6);
  u64at(ph[nph], 8, (unsigned long long)gL.dOff);
  u64at(ph[nph], 16, TEXT_BASE + gL.dOff);
  u64at(ph[nph], 24, TEXT_BASE + gL.dOff);
  u64at(ph[nph], 32, (unsigned long long)(gDynSize + 24));
  u64at(ph[nph], 40, (unsigned long long)(gDynSize + 24));
  u64at(ph[nph], 48, 0x1000);
  nph++;
  if (gAndroidFlavor) {
    u32at(ph[nph], 0, 2); u32at(ph[nph], 4, 6);
    u64at(ph[nph], 8, (unsigned long long)gL.dOff);
    u64at(ph[nph], 16, TEXT_BASE + gL.dOff);
    u64at(ph[nph], 24, TEXT_BASE + gL.dOff);
    u64at(ph[nph], 32, 80);
    u64at(ph[nph], 40, 80);
    u64at(ph[nph], 48, 8);
    nph++;
  }
  fwrite(ph, 1, (size_t)(56 * nph), f);
  padTo(f, gL.textOff);
  fwrite(txt, 1, (size_t)txtN, f);
  if (gAndroidFlavor) {
    padTo(f, gL.interpOff);
    fwrite(interp, 1, (size_t)interpLen, f);
    padTo(f, gL.dynsymOff);
    { unsigned char ds[48]; memset(ds, 0, sizeof(ds)); fwrite(ds, 1, 48, f); }
    padTo(f, gL.dynstrOff);
    { unsigned char zs = 0; fwrite(&zs, 1, 1, f); }
    padTo(f, gL.hashOff);
    { unsigned char hs[16]; u32at(hs, 0, 1); u32at(hs, 4, 2); u32at(hs, 8, 1); u32at(hs, 12, 0); fwrite(hs, 1, 16, f); }
  }
  padTo(f, gL.roStrOff);
  if (roN > 0) fwrite(ro, 1, (size_t)roN, f);
  padTo(f, gL.dOff);
  if (gAndroidFlavor) {
    unsigned char dz[80];
    memset(dz, 0, sizeof(dz));
    u64at(dz, 0, 4); u64at(dz, 8, (unsigned long long)(TEXT_BASE + gL.hashOff));
    u64at(dz, 16, 5); u64at(dz, 24, (unsigned long long)(TEXT_BASE + gL.dynstrOff));
    u64at(dz, 32, 10); u64at(dz, 40, 1);
    u64at(dz, 48, 6); u64at(dz, 56, (unsigned long long)(TEXT_BASE + gL.dynsymOff));
    fwrite(dz, 1, 80, f);
  }
  fwrite(dat, 1, 24, f);
  padTo(f, gL.shOff);
  unsigned char sh[11 * 64];
  memset(sh, 0, sizeof(sh));
  const char *namesA[] = {".interp", ".dynsym", ".dynstr", ".hash", ".dynamic", ".text", ".rodata", ".data", ".shstrtab"};
  const char *namesL[] = {".text", ".rodata", ".data", ".shstrtab"};
  const char **names = gAndroidFlavor ? (const char **)namesA : (const char **)namesL;
  int nnames = gAndroidFlavor ? 9 : 4;
  unsigned char strtab[160];
  int strn = 1;
  strtab[0] = 0;
  unsigned nameOffs[12];
  for (int i = 0; i < nnames; i++) {
    nameOffs[i] = (unsigned)strn;
    int l = (int)strlen(names[i]);
    memcpy(strtab + strn, names[i], (size_t)l + 1);
    strn += l + 1;
  }
  int si = 1;
  if (gAndroidFlavor) {
    secHdr(sh, si, nameOffs[0], 1, 0, TEXT_BASE + gL.interpOff, gL.interpOff, interpLen, 0, 0, 1, 0); si++;
    secHdr(sh, si, nameOffs[1], 11, 2, TEXT_BASE + gL.dynsymOff, gL.dynsymOff, 48, 3, 1, 8, 24); si++;
    secHdr(sh, si, nameOffs[2], 3, 2, TEXT_BASE + gL.dynstrOff, gL.dynstrOff, 1, 0, 0, 1, 0); si++;
    secHdr(sh, si, nameOffs[3], 4, 2, TEXT_BASE + gL.hashOff, gL.hashOff, 16, 2, 1, 4, 4); si++;
    secHdr(sh, si, nameOffs[4], 6, 0, TEXT_BASE + gL.dOff, gL.dOff, 80, 3, 1, 8, 0); si++;
  }
  int textName = gAndroidFlavor ? 5 : 0;
  secHdr(sh, si, nameOffs[textName], 1, 6, TEXT_BASE + gL.textOff, gL.textOff, txtN, 0, 0, 16, 0); si++;
  secHdr(sh, si, nameOffs[textName + 1], 1, 2, TEXT_BASE + gL.roStrOff, gL.roStrOff, roN, 0, 0, 8, 0); si++;
  secHdr(sh, si, nameOffs[textName + 2], 1, 3, TEXT_BASE + gL.dOff + gDynSize, gL.dOff + gDynSize, 24, 0, 0, 8, 0); si++;
  secHdr(sh, si, nameOffs[nnames - 1], 3, 0, 0, gL.shstrOff, strn, 0, 0, 1, 0); si++;
  fwrite(sh, 1, (size_t)(64 * gL.nsec), f);
  fwrite(strtab, 1, (size_t)strn, f);
  fclose(f);
}

#undef main
int main(int argc, char **argv) {
  if (argc < 2) { fprintf(stderr, "solid: usage: solid prog.sld [-o out] [-target T]\n"); return 1; }
  const char *outPath = 0;
  int haveTarget = 0;
  for (int i = 2; i < argc; i++) {
    if (!strcmp(argv[i], "-o") && i + 1 < argc) { outPath = argv[++i]; continue; }
    if (!strcmp(argv[i], "-target") && i + 1 < argc) {
      const char *t = argv[++i];
      haveTarget = 1;
      if (!strncmp(t, "aarch64", 7) || !strncmp(t, "arm64", 5)) {
        gTarget = TGT_AARCH64_ELF;
        if (strstr(t, "android")) gAndroidFlavor = 1;
        else if (strstr(t, "linux")) gAndroidFlavor = 0;
      }
      else { fprintf(stderr, "solid: target '%s' not supported yet\n", t); return 1; }
      continue;
    }
    if (!strcmp(argv[i], "--version")) { printf("solid 0.1\n"); return 0; }
    fprintf(stderr, "solid: unknown option '%s'\n", argv[i]);
    return 1;
  }
  (void)haveTarget;
#if defined(__APPLE__)
  if (!haveTarget) gTarget = TGT_X64_MACHO;
#elif defined(_WIN32)
  if (!haveTarget) gTarget = TGT_X64_PE;
#elif defined(__aarch64__) || defined(__arm64__)
  if (!haveTarget) gTarget = TGT_AARCH64_ELF;
  if (!haveTarget) gAndroidFlavor = 1;
#else
  if (!haveTarget) gTarget = TGT_X64_ELF;
#endif
#ifdef __ANDROID__
  gAndroidFlavor = 1;
#endif
  if (gTarget != TGT_AARCH64_ELF) die("solid: this target is not implemented yet");
  gIsAarch = 1;
  gDynSize = gAndroidFlavor ? 80 : 0;
  const char *src = argv[1];
  loadFile(src);
  lex();
  Node *prog = program();
  checkProgram(prog);
  txt = calloc(1, 4096); txtCap = 4096;
  ro = calloc(1, 4096); roCap = 4096;
  dat = calloc(1, 24);
  for (int i = 0; i < prog->nkids; i++) {
    Node *f = prog->kids[i];
    if (f->k == N_STATIC) die("solid: static globals not supported natively yet");
    if (f->k != N_FUNC) continue;
    if (findCFunc(f->s) >= 0) continue;
    if (nscf >= 256) die("too many functions");
    scf[nscf].name = f->s;
    scf[nscf].nparams = f->nkids;
    scf[nscf].codeOff = -1;
    scf[nscf].ret = f->type;
    for (int j = 0; j < f->nkids && j < 8; j++) scf[nscf].pparams[j] = f->kids[j]->s;
    nscf++;
  }
  gMainIdx = findCFunc("main");
  if (gMainIdx < 0) die("solid: no main function");
  emitEntry();
  emitErrStub();
  for (int i = 0; i < prog->nkids; i++) {
    Node *f = prog->kids[i];
    if (f->k != N_FUNC) continue;
    int idx = findCFunc(f->s);
    if (idx < 0 || scf[idx].codeOff >= 0) continue;
    if (f->nkids > 8) die("solid: too many parameters for native backend");
    curSlots = f->nkids;
    nbind = 0;
    nBrk = 0; nCont = 0;
    for (int j = 0; j < f->nkids; j++) bindSlotT(f->kids[j]->s, j, f->kids[j]->type);
    scf[idx].codeOff = txtN;
    EM_prologue();
    for (int j = 0; j < f->nkids; j++) a_str(j, 31, slotOff(j));
    if (f->a) genStmt(f->a);
    EM_movAccImm(0);
    EM_epilogue();
  }
  layoutAndPatch();
  if (!outPath) {
    const char *slash = 0;
    for (const char *q = src; *q; q++) if (*q == '/') slash = q;
    const char *fn = slash ? slash + 1 : src;
    int n = (int)strlen(fn);
    if (n > 4 && !strcmp(fn + n - 4, ".sld")) n -= 4;
    if (n >= 500) n = 499;
    char *out = malloc((size_t)n + 1);
    if (!out) die("out of memory");
    memcpy(out, fn, (size_t)n); out[n] = 0;
    outPath = out;
  }
  writeElf(outPath);
  chmod(outPath, 0755);
  printf("solid: %s\n", outPath);
  return 0;
}