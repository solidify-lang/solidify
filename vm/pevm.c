#define main vm_interpreter_main
#include "vm.c"
#undef main

#define IMAGE_BASE 0x140000000ULL
#define TEXT_RVA 0x1000u
#define RDATA_RVA 0x2000u
#define DATA_RVA 0x3000u
#define FILE_ALIGN 0x200u
#define SECTION_ALIGN 0x1000u

static unsigned char nat[1 << 20];
static int nn;
static int fnOff[256];
static int mainNative;
static int *ipMap;
static int ipStride;
static int inFunc;

typedef struct { int at, target, base; } JPatch;
typedef struct { int at, idx; } IPatch;
typedef struct { int at, off; } DPatch;

static JPatch jp[16384]; static int nj;
static JPatch cp[16384]; static int nc2;
static DPatch strp[16384]; static int ns;
static IPatch iatp[16384]; static int na;
static DPatch dp[16384]; static int nd;
static int strOffset[4096];
static int nlStr;

static void diep(const char *s) { fprintf(stderr, "pevm: %s\n", s); exit(1); }
static void nb8(unsigned char v) { if (nn + 1 >= (int)sizeof(nat)) diep("code full"); nat[nn++] = v; }
static void nb32(uint32_t v) { nb8(v & 255); nb8((v >> 8) & 255); nb8((v >> 16) & 255); nb8(v >> 24); }
static void nb64(uint64_t v) { nb32((uint32_t)v); nb32((uint32_t)(v >> 32)); }

static void mov_rax_imm(uint64_t v) { nb8(0x48); nb8(0xb8); nb64(v); }
static void mov_rax_slot(int off) { nb8(0x48); nb8(0x8b); nb8(0x45); nb8((unsigned char)(-off)); }
static void mov_slot_rax(int off) { nb8(0x48); nb8(0x89); nb8(0x45); nb8((unsigned char)(-off)); }
static void pop_reg(int r) {
  if (r == 0) nb8(0x59);
  else if (r == 1) nb8(0x5a);
  else if (r == 2) { nb8(0x41); nb8(0x58); }
  else if (r == 3) { nb8(0x41); nb8(0x59); }
  else diep("too many arguments");
}

static void emit_bin(int op) {
  pop_reg(0); nb8(0x58);
  switch (op) {
    case OP_ADD: nb8(0x48); nb8(0x01); nb8(0xc8); break;
    case OP_SUB: nb8(0x48); nb8(0x29); nb8(0xc8); break;
    case OP_MUL: nb8(0x48); nb8(0x0f); nb8(0xaf); nb8(0xc1); break;
    case OP_DIV: nb8(0x48); nb8(0x99); nb8(0x48); nb8(0xf7); nb8(0xf9); break;
    case OP_MOD: nb8(0x48); nb8(0x99); nb8(0x48); nb8(0xf7); nb8(0xf9); nb8(0x48); nb8(0x89); nb8(0xd0); break;
    case OP_EQ: case OP_NE: case OP_LT: case OP_LE: case OP_GT: case OP_GE: {
      nb8(0x48); nb8(0x39); nb8(0xc8);
      unsigned char cc = op == OP_EQ ? 0x94 : op == OP_NE ? 0x95 :
        op == OP_LT ? 0x9c : op == OP_LE ? 0x9e : op == OP_GT ? 0x9f : 0x9d;
      nb8(0x0f); nb8(cc); nb8(0xc0);
      nb8(0x0f); nb8(0xb6); nb8(0xc0);
      break;
    }
    default: diep("bad binary opcode");
  }
  nb8(0x50);
}

static void emit_align_pre(void) {
  if (!inFunc) return;
  nb8(0x49); nb8(0x89); nb8(0xe3);              /* mov r11,rsp */
  nb8(0x49); nb8(0x83); nb8(0xe3); nb8(0x0f);    /* and r11,15 */
  nb8(0x4c); nb8(0x89); nb8(0x5d); nb8(0xf0);    /* mov [rbp-16],r11 */
  nb8(0x4c); nb8(0x29); nb8(0xdc);              /* sub rsp,r11 */
}
static void emit_align_post(void) {
  if (!inFunc) return;
  nb8(0x4c); nb8(0x8b); nb8(0x5d); nb8(0xf0);    /* mov r11,[rbp-16] */
  nb8(0x4c); nb8(0x01); nb8(0xdc);              /* add rsp,r11 */
}
static void emit_iat_call(int idx, int arg5) {
  emit_align_pre();
  nb8(0x48); nb8(0x83); nb8(0xec); nb8(0x20);
  if (arg5) { nb8(0x48); nb8(0xc7); nb8(0x44); nb8(0x24); nb8(0x20); nb32(0); }
  nb8(0xff); nb8(0x15);
  if (na >= 16384) diep("too many import calls");
  iatp[na].at = nn; iatp[na].idx = idx; na++;
  nb32(0);
  nb8(0x48); nb8(0x83); nb8(0xc4); nb8(0x20);
  emit_align_post();
}

static void emit_data_lea(int reg, int dataOff) {
  if (reg == 1) { nb8(0x48); nb8(0x8b); nb8(0x0d); }
  else if (reg == 9) { nb8(0x4c); nb8(0x8d); nb8(0x0d); }
  else if (reg == 7) { nb8(0x48); nb8(0x8d); nb8(0x3d); }
  else diep("bad data register");
  if (nd >= 16384) diep("too many data refs");
  dp[nd].at = nn; dp[nd].off = dataOff; nd++;
  nb32(0);
}

static void emit_write(int isNewline, int nlOff) {
  if (!isNewline) {
    nb8(0x5a);                 /* pop rdx */
  } else {
    nb8(0x48); nb8(0x8d); nb8(0x15);
    if (ns >= 16384) diep("too many string refs");
    strp[ns].at = nn; strp[ns].off = nlOff; ns++;
    nb32(0);
  }
  nb8(0x48); nb8(0x89); nb8(0x55); nb8(0xf8);   /* mov [rbp-8],rdx */
  nb8(0x48); nb8(0x89); nb8(0xd1);              /* mov rcx,rdx */
  emit_iat_call(3,0);                             /* lstrlenA */
  nb8(0x49); nb8(0x89); nb8(0xc0);              /* mov r8,rax */
  nb8(0x48); nb8(0x8b); nb8(0x55); nb8(0xf8);   /* mov rdx,[rbp-8] */
  emit_data_lea(1, 0);                          /* mov rcx,[g_handle] */
  emit_data_lea(9, 8);                          /* lea r9,[g_written] */
  emit_iat_call(2,1);                             /* WriteFile */
  nb8(0x50);                                    /* push result */
}

static int emit_func(int fidx, int maxSlot, int nlOff) {
  Func *f = &funcs[fidx];
  inFunc = 1;
  int frame = ((maxSlot + 4) * 8 + 31) / 16 * 16;
  fnOff[fidx] = nn;
  nb8(0x55); nb8(0x48); nb8(0x89); nb8(0xe5);
  if (frame < 128) { nb8(0x48); nb8(0x83); nb8(0xec); nb8((unsigned char)frame); }
  else { nb8(0x48); nb8(0x81); nb8(0xec); nb32((uint32_t)frame); }

  for (int ip = 0; ip < f->n; ip++) {
    Ins in = f->code[ip];
    ipMap[fidx * ipStride + ip] = nn;
    switch (in.op) {
      case OP_PUSH: {
        if (consts[in.a].k == V_STR) {
          nb8(0x48); nb8(0x8d); nb8(0x05);
          if (ns >= 16384) diep("too many string refs");
          strp[ns].at = nn; strp[ns].off = strOffset[in.a] >= 0 ? strOffset[in.a] : nlStr; ns++;
          nb32(0);
        } else {
          mov_rax_imm((uint64_t)(int64_t)consts[in.a].i);
        }
        nb8(0x50);
        break;
      }
      case OP_LOAD: mov_rax_slot(8 * (in.a + 1)); nb8(0x50); break;
      case OP_STORE: nb8(0x58); mov_slot_rax(8 * (in.a + 1)); break;
      case OP_ADD: case OP_SUB: case OP_MUL: case OP_DIV: case OP_MOD:
      case OP_EQ: case OP_NE: case OP_LT: case OP_LE: case OP_GT: case OP_GE:
        emit_bin(in.op); break;
      case OP_NEG: nb8(0x58); nb8(0x48); nb8(0xf7); nb8(0xd8); nb8(0x50); break;
      case OP_JMP:
        nb8(0xe9);
        if (nj >= 16384) diep("too many jumps");
        jp[nj].at = nn; jp[nj].target = in.a; jp[nj].base = fidx; nj++;
        nb32(0); break;
      case OP_JZ:
        nb8(0x58); nb8(0x48); nb8(0x85); nb8(0xc0); nb8(0x0f); nb8(0x84);
        if (nj >= 16384) diep("too many jumps");
        jp[nj].at = nn; jp[nj].target = in.a; jp[nj].base = fidx; nj++;
        nb32(0); break;
      case OP_CALL: {
        int argc = in.b;
        for (int i = argc - 1; i >= 0; i--) pop_reg(i);
        emit_align_pre();
        nb8(0x48); nb8(0x83); nb8(0xec); nb8(0x20);
        nb8(0xe8);
        if (nc2 >= 16384) diep("too many calls");
        cp[nc2].at = nn; cp[nc2].target = in.a; cp[nc2].base = 0; nc2++;
        nb32(0);
        nb8(0x48); nb8(0x83); nb8(0xc4); nb8(0x20);
        emit_align_post();
        nb8(0x50);
        break;
      }
      case OP_WRITE: {
        nb8(0x41); nb8(0x58);                  /* pop r8 = count */
        nb8(0x5a);                             /* pop rdx = buffer */
        emit_data_lea(1, 0);                   /* mov rcx,[g_handle] */
        emit_data_lea(9, 8);                   /* lea r9,[g_written] */
        emit_iat_call(2,1);                    /* WriteFile */
        nb8(0x50);                             /* push result */
        break;
      }
      case OP_PRINT: emit_write(0, nlOff); break;
      case OP_PRINTLN: emit_write(0, nlOff); emit_write(1, nlOff); break;
      case OP_PRINTINT:
        nb8(0x58);
        emit_data_lea(7, 16);
        nb8(0xe8);
        if (nc2 >= 16384) diep("too many calls");
        cp[nc2].at = nn; cp[nc2].target = -1; cp[nc2].base = 0; nc2++;
        nb32(0);
        nb8(0x50);                                  /* push buffer pointer */
        emit_write(0, nlOff);
        break;
      case OP_ITSTART: case OP_ITNEXT: diep("for loops are not supported in the PE backend"); break;
      case OP_PAUSE: break;
      case OP_RET: nb8(0x58); nb8(0xc9); nb8(0xc3); break;
      case OP_HALT: nb8(0xc9); nb8(0xc3); break;
      default: diep("unsupported bytecode opcode");
    }
  }
  return 0;
}

static int itoaOff;
static void emit_itoa(void) {
  itoaOff = nn;
  unsigned char b[] = {
    0x48,0x85,0xc0,             /* test rax,rax */
    0x79,0x09,                  /* jns +9 */
    0x48,0xf7,0xd8,             /* neg rax */
    0xc6,0x07,0x2d,             /* mov byte [rdi],'-' */
    0x48,0xff,0xc7,             /* inc rdi */
    0x48,0x31,0xc9,             /* xor rcx,rcx */
    0x48,0x31,0xd2,             /* xor rdx,rdx */
    0x41,0xb8,0x0a,0,0,0,       /* mov r8d,10 */
    0x49,0xf7,0xf0,             /* div r8 */
    0x48,0x83,0xc2,0x30,        /* add rdx,48 */
    0x52,                       /* push rdx */
    0x48,0xff,0xc1,             /* inc rcx */
    0x48,0x85,0xc0,             /* test rax,rax */
    0x75,0xe7,                  /* jnz -25 */
    0x5a,                       /* pop rdx */
    0x88,0x17,                  /* mov [rdi],dl */
    0x48,0xff,0xc7,             /* inc rdi */
    0x48,0xff,0xc9,             /* dec rcx */
    0x75,0xf5,                  /* jnz -11 */
    0xc6,0x07,0x00,             /* mov byte [rdi],0 */
    0x48,0x89,0xf8,             /* mov rax,rdi */
    0xc3                        /* ret */
  };
  for (unsigned i = 0; i < sizeof(b); i++) nb8(b[i]);
}

static unsigned char rd[1 << 20];
static int rn;
static int impNameOff[4], impIltOff[4], impIatOff[4], dllOff, descOff;
static const char *impNames[4] = { "ExitProcess", "GetStdHandle", "WriteFile", "lstrlenA" };

static void r8(unsigned char v) { if (rn + 1 >= (int)sizeof(rd)) diep("rdata full"); rd[rn++] = v; }
static void r16(uint16_t v) { r8(v & 255); r8(v >> 8); }
static void r32(uint32_t v) { r8(v & 255); r8((v >> 8) & 255); r8((v >> 16) & 255); r8(v >> 24); }
static void r64(uint64_t v) { r32((uint32_t)v); r32((uint32_t)(v >> 32)); }
static void ralign(int a) { while (rn % a) r8(0); }
static void rbytes(const char *s) { while (*s) r8((unsigned char)*s++); }

static void build_rdata(void) {
  for (int i = 0; i < 4096; i++) strOffset[i] = -1;
  for (int i = 0; i < nconst; i++) {
    if (consts[i].k != V_STR || strOffset[i] >= 0) continue;
    strOffset[i] = rn;
    rbytes(consts[i].s);
    r8(0);
  }
  nlStr = rn;
  rbytes("\n"); r8(0);
  ralign(2);
  for (int i = 0; i < 4; i++) {
    impNameOff[i] = rn;
    r16(0); rbytes(impNames[i]); r8(0);
    ralign(2);
  }
  dllOff = rn;
  rbytes("kernel32.dll"); r8(0);
  ralign(8);
  for (int i = 0; i < 4; i++) {
    impIltOff[i] = rn;
    r64(RDATA_RVA + impNameOff[i]);
    r64(0);
  }
  ralign(8);
  for (int i = 0; i < 4; i++) {
    impIatOff[i] = rn;
    r64(RDATA_RVA + impNameOff[i]);
    r64(0);
  }
  ralign(4);
  descOff = rn;
  for (int i = 0; i < 4; i++) {
    r32(RDATA_RVA + impIltOff[i]); r32(0); r32(0);
    r32(RDATA_RVA + dllOff); r32(RDATA_RVA + impIatOff[i]);
  }
  for (int i = 0; i < 5; i++) r32(0);
}

static void patch_code(void) {
  for (int i = 0; i < nj; i++) {
    int dst = ipMap[jp[i].base * ipStride + jp[i].target];
    uint32_t rel = (uint32_t)(dst - (jp[i].at + 4));
    nat[jp[i].at] = rel & 255;
    nat[jp[i].at + 1] = (rel >> 8) & 255;
    nat[jp[i].at + 2] = (rel >> 16) & 255;
    nat[jp[i].at + 3] = (rel >> 24) & 255;
  }
  for (int i = 0; i < nc2; i++) {
    int dst = cp[i].target == -1 ? itoaOff : fnOff[cp[i].target];
    uint32_t rel = (uint32_t)(dst - (cp[i].at + 4));
    nat[cp[i].at] = rel & 255;
    nat[cp[i].at + 1] = (rel >> 8) & 255;
    nat[cp[i].at + 2] = (rel >> 16) & 255;
    nat[cp[i].at + 3] = (rel >> 24) & 255;
  }
  for (int i = 0; i < ns; i++) {
    uint64_t target = IMAGE_BASE + RDATA_RVA + strp[i].off;
    uint64_t from = IMAGE_BASE + TEXT_RVA + strp[i].at + 4;
    uint32_t rel = (uint32_t)(target - from);
    nat[strp[i].at] = rel & 255;
    nat[strp[i].at + 1] = (rel >> 8) & 255;
    nat[strp[i].at + 2] = (rel >> 16) & 255;
    nat[strp[i].at + 3] = (rel >> 24) & 255;
  }
  for (int i = 0; i < na; i++) {
    uint64_t target = IMAGE_BASE + RDATA_RVA + impIatOff[iatp[i].idx];
    uint64_t from = IMAGE_BASE + TEXT_RVA + iatp[i].at + 4;
    uint32_t rel = (uint32_t)(target - from);
    nat[iatp[i].at] = rel & 255;
    nat[iatp[i].at + 1] = (rel >> 8) & 255;
    nat[iatp[i].at + 2] = (rel >> 16) & 255;
    nat[iatp[i].at + 3] = (rel >> 24) & 255;
  }
  for (int i = 0; i < nd; i++) {
    uint64_t target = IMAGE_BASE + DATA_RVA + dp[i].off;
    uint64_t from = IMAGE_BASE + TEXT_RVA + dp[i].at + 4;
    uint32_t rel = (uint32_t)(target - from);
    nat[dp[i].at] = rel & 255;
    nat[dp[i].at + 1] = (rel >> 8) & 255;
    nat[dp[i].at + 2] = (rel >> 16) & 255;
    nat[dp[i].at + 3] = (rel >> 24) & 255;
  }
}

static void write_le32(unsigned char *b, int p, uint32_t v) {
  b[p] = v & 255; b[p+1] = (v>>8)&255; b[p+2] = (v>>16)&255; b[p+3] = (v>>24)&255;
}
static void write_le64(unsigned char *b, int p, uint64_t v) {
  write_le32(b, p, (uint32_t)v); write_le32(b, p+4, (uint32_t)(v>>32));
}

static void write_pe(const char *path) {
  int textRaw = ((nn + FILE_ALIGN - 1) / FILE_ALIGN) * FILE_ALIGN;
  int rdataRaw = ((rn + FILE_ALIGN - 1) / FILE_ALIGN) * FILE_ALIGN;
  int dataLen = 32;
  int dataRaw = ((dataLen + FILE_ALIGN - 1) / FILE_ALIGN) * FILE_ALIGN;
  int textFile = FILE_ALIGN;
  int rdataFile = textFile + textRaw;
  int dataFile = rdataFile + rdataRaw;
  int fileSize = dataFile + dataRaw;
  int sizeOfImage = ((DATA_RVA + dataRaw + SECTION_ALIGN - 1) / SECTION_ALIGN) * SECTION_ALIGN;

  unsigned char *b = calloc(1, fileSize);
  if (!b) diep("out of memory");
  b[0] = 'M'; b[1] = 'Z';
  write_le32(b, 0x3c, 0x80);
  int p = 0x80;
  write_le32(b, p, 0x00004550); p += 4;
  b[p++] = 0x64; b[p++] = 0x86;
  b[p++] = 3; b[p++] = 0;
  write_le32(b, p, 0); p += 4;
  write_le32(b, p, 0); p += 4;
  write_le32(b, p, 0); p += 4;
  b[p++] = 0xf0; b[p++] = 0; b[p++] = 0x22; b[p++] = 0;
  int opt = p;
  b[p++] = 0x0b; b[p++] = 0x02;
  b[p++] = 14; b[p++] = 0;
  write_le32(b, p, (uint32_t)nn); p += 4;
  write_le32(b, p, (uint32_t)(rn + dataLen)); p += 4;
  write_le32(b, p, 0); p += 4;
  write_le32(b, p, (uint32_t)(TEXT_RVA + fnOff[mainNative])); p += 4;
  write_le32(b, p, TEXT_RVA); p += 4;
  write_le64(b, p, IMAGE_BASE); p += 8;
  write_le32(b, p, SECTION_ALIGN); p += 4;
  write_le32(b, p, FILE_ALIGN); p += 4;
  b[p++] = 6; b[p++] = 0; b[p++] = 0; b[p++] = 0;
  b[p++] = 6; b[p++] = 0; b[p++] = 0; b[p++] = 0;
  write_le32(b, p, 0); p += 4;
  write_le32(b, p, (uint32_t)sizeOfImage); p += 4;
  write_le32(b, p, FILE_ALIGN); p += 4;
  write_le32(b, p, 0); p += 4;
  b[p++] = 3; b[p++] = 0; b[p++] = 0; b[p++] = 0;
  write_le64(b, p, 0x100000); p += 8;
  write_le64(b, p, 0x1000); p += 8;
  write_le64(b, p, 0x100000); p += 8;
  write_le64(b, p, 0x1000); p += 8;
  write_le32(b, p, 0); p += 4;
  write_le32(b, p, 16); p += 4;
  write_le32(b, opt + 56, (uint32_t)sizeOfImage);
  write_le32(b, opt + 60, FILE_ALIGN);
  b[opt + 68] = 3; b[opt + 69] = 0;
  b[opt + 70] = 0; b[opt + 71] = 0;
  write_le32(b, opt + 104, 0);
  write_le32(b, opt + 108, 16);
  write_le32(b, opt + 120, RDATA_RVA + descOff);
  write_le32(b, opt + 124, 5 * 20);

  int sh = 0x188;
  memcpy(b + sh, ".text", 5);
  write_le32(b, sh + 8, (uint32_t)nn);
  write_le32(b, sh + 12, TEXT_RVA);
  write_le32(b, sh + 16, (uint32_t)textRaw);
  write_le32(b, sh + 20, textFile);
  write_le32(b, sh + 36, 0x60000020);
  sh += 40;
  memcpy(b + sh, ".rdata", 6);
  write_le32(b, sh + 8, (uint32_t)rn);
  write_le32(b, sh + 12, RDATA_RVA);
  write_le32(b, sh + 16, (uint32_t)rdataRaw);
  write_le32(b, sh + 20, rdataFile);
  write_le32(b, sh + 36, 0x40000040);
  sh += 40;
  memcpy(b + sh, ".data", 5);
  write_le32(b, sh + 8, (uint32_t)dataLen);
  write_le32(b, sh + 12, DATA_RVA);
  write_le32(b, sh + 16, (uint32_t)dataRaw);
  write_le32(b, sh + 20, dataFile);
  write_le32(b, sh + 36, 0xc0000040);

  memcpy(b + textFile, nat, nn);
  memcpy(b + rdataFile, rd, rn);
  write_le64(b, dataFile, 0);
  write_le32(b, dataFile + 8, 0);
  memset(b + dataFile + 16, 0, 16);

  FILE *f = fopen(path, "wb");
  if (!f) { perror(path); exit(1); }
  fwrite(b, 1, fileSize, f);
  fclose(f);
  free(b);
  printf("pevm: %s (%d code bytes, %d rdata bytes, %d sections)\n", path, nn, rn, 3);
}

int main(int argc, char **argv) {
  if (argc < 3 || strcmp(argv[2], "-o") != 0) {
    fprintf(stderr, "pevm: usage: pevm <file.sld> -o <out.exe>\n");
    return 1;
  }
  loadFile(argv[1]);
  lex();
  Node *prog = program();
  for (int i = 0; i < prog->nkids; i++) {
    Node *f = prog->kids[i];
    int idx = nfunc++;
    funcnames[idx] = strdup(f->s);
    for (int j = 0; j < f->nkids; j++) funcs[idx].params[funcs[idx].nparams++] = strdup(f->kids[j]->s);
    int save = nfunc - 1;
    gencode(&funcs[idx], f->a);
    nfunc = save + 1;
    emit(&funcs[idx], OP_PUSH, constidx(mkint(0)));
    emit(&funcs[idx], OP_RET, 0);
  }
  mainNative = -1;
  for (int i = 0; i < nfunc; i++) if (!strcmp(funcnames[i], "main")) mainNative = i;
  if (mainNative < 0) diep("no main function");

  int maxSlot = 8;
  for (int i = 0; i < nfunc; i++) {
    for (int j = 0; j < funcs[i].n; j++) {
      Ins in = funcs[i].code[j];
      if ((in.op == OP_LOAD || in.op == OP_STORE) && in.a > maxSlot) maxSlot = in.a;
    }
  }
  build_rdata();

  /* entry stub: align, initialize stdout handle, call main, exit */
  nb8(0x48); nb8(0x83); nb8(0xe4); nb8(0xf0);    /* and rsp,-16 */
  nb8(0xb9); nb32((uint32_t)-11);             /* mov ecx,-11 */
  emit_iat_call(1,0);                           /* GetStdHandle */
  nb8(0x48); nb8(0x89); nb8(0x05);            /* mov [rip+disp],rax */
  dp[nd].at = nn; dp[nd].off = 0; nd++;
  nb32(0);
  nb8(0xe8);
  cp[nc2].at = nn; cp[nc2].target = mainNative; cp[nc2].base = 0; nc2++;
  nb32(0);
  nb8(0x89); nb8(0xc1);                      /* mov ecx,eax */
  nb8(0x31); nb8(0xc0);                      /* xor eax,eax */
  emit_iat_call(0,0);                          /* ExitProcess */
  nb8(0xcc);

  ipStride = 0;
  for (int i = 0; i < nfunc; i++) if (funcs[i].n > ipStride) ipStride = funcs[i].n;
  if (ipStride < 1) ipStride = 1;
  ipMap = malloc(sizeof(int) * (size_t)nfunc * (size_t)ipStride);
  if (!ipMap) diep("out of memory");
  for (int i = 0; i < nfunc; i++) emit_func(i, maxSlot, nlStr);
  emit_itoa();
  patch_code();
  write_pe(argv[3]);
  return 0;
}
