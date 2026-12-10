#!/usr/bin/env python3
"""Test-only x86-64 emulator for Solidify Mach-O output.

Maps the whole image at 0x100000000 so RIP-relative references are valid,
runs from LC_MAIN, and treats the stub's macOS `exit` syscall as the end of
the program. Exit status is the value in EDI.

Usage: python tools/run-macho.py out/hello.out [--expect N] [--trace]
"""
import argparse
import select as select_mod
import socket as sock_mod
import struct
import sys
import time

from unicorn import Uc, UC_ARCH_X86, UC_MODE_64, UC_HOOK_CODE, UC_HOOK_INSN, UC_HOOK_MEM_INVALID, UcError
from unicorn.x86_const import (
    UC_X86_REG_RSP, UC_X86_REG_RIP, UC_X86_REG_EDI, UC_X86_REG_EAX,
    UC_X86_REG_RSI, UC_X86_REG_RDX, UC_X86_REG_RAX, UC_X86_REG_RBX,
    UC_X86_REG_RCX, UC_X86_REG_RDI, UC_X86_REG_R8, UC_X86_REG_R9,
    UC_X86_REG_R10, UC_X86_INS_SYSCALL,
)

IMAGE_BASE = 0x100000000
STACK_BASE = 0x700000000000
STACK_SIZE = 0x100000


def u32(b, o):
    return struct.unpack_from("<I", b, o)[0]


def load(path):
    b = open(path, "rb").read()
    if u32(b, 0) != 0xFEEDFACF:
        raise SystemExit(f"not a Mach-O: {path}")
    ncmds = u32(b, 16)
    off = 32
    entry = None
    text_off = text_size = 0
    for _ in range(ncmds):
        cmd = u32(b, off)
        size = u32(b, off + 4)
        if cmd == 0x28:  # LC_MAIN
            entry = u32(b, off + 8)
        elif cmd == 0x19:  # LC_SEGMENT_64
            nsects = u32(b, off + 64)
            s = off + 72
            for _ in range(nsects):
                name = b[s:s + 16].split(b"\0")[0]
                if name == b"__text":
                    text_size = u32(b, s + 40)
                    text_off = u32(b, s + 48)
                s += 80
        off += size
    if entry is None:
        raise SystemExit("no LC_MAIN")
    return b, entry, text_off, text_size


def run(path, expect=None, trace=False, max_instr=5_000_000):
    image, entry, text_off, text_size = load(path)

    uc = Uc(UC_ARCH_X86, UC_MODE_64)
    page = 0x1000
    size = (len(image) + page - 1) // page * page
    uc.mem_map(IMAGE_BASE, size, 7)
    uc.mem_write(IMAGE_BASE, image)

    uc.mem_map(STACK_BASE, STACK_SIZE, 7)
    uc.reg_write(UC_X86_REG_RSP, STACK_BASE + STACK_SIZE - 0x100)

    start = IMAGE_BASE + entry
    stop = start + 14  # the stub's `syscall`
    state = {"status": 0, "steps": 0, "heap": 0x200000000, "files": {}, "nextfd": 3}

    def on_code(uc, address, size_, _):
        state["steps"] += 1
        if address == stop:
            state["status"] = uc.reg_read(UC_X86_REG_EDI)
            uc.emu_stop()

    def on_syscall(uc, _):
        nr = uc.reg_read(UC_X86_REG_EAX) & 0xFFFFFFFF
        if nr == 0x2000001:  # exit
            state["status"] = uc.reg_read(UC_X86_REG_EDI)
            uc.emu_stop()
        elif nr == 0x20000C5:  # mmap
            size = uc.reg_read(UC_X86_REG_RSI)
            size = (size + 0xFFF) & ~0xFFF
            base = state["heap"]
            uc.mem_map(base, size, 7)
            state["heap"] += size
            uc.reg_write(UC_X86_REG_RAX, base)
        elif nr == 0x2000004:  # write
            fd = uc.reg_read(UC_X86_REG_EDI)
            buf = uc.reg_read(UC_X86_REG_RSI)
            n = uc.reg_read(UC_X86_REG_RDX)
            data = bytes(uc.mem_read(buf, n))
            obj = state["files"].get(fd)
            if isinstance(obj, sock_mod.socket):
                try:
                    uc.reg_write(UC_X86_REG_RAX, obj.send(data))
                except (BlockingIOError, InterruptedError):
                    uc.reg_write(UC_X86_REG_RAX, 0xFFFFFFFFFFFFFFFF)
                except OSError:
                    uc.reg_write(UC_X86_REG_RAX, 0xFFFFFFFFFFFFFFFF)
            elif obj is not None:
                obj.write(data)
                obj.flush()
                uc.reg_write(UC_X86_REG_RAX, n)
            elif fd == 2:
                sys.stderr.buffer.write(data)
                sys.stderr.buffer.flush()
                uc.reg_write(UC_X86_REG_RAX, n)
            else:
                sys.stdout.buffer.write(data)
                sys.stdout.buffer.flush()
                uc.reg_write(UC_X86_REG_RAX, n)
        elif nr == 0x2000003:  # read
            fd = uc.reg_read(UC_X86_REG_EDI)
            buf = uc.reg_read(UC_X86_REG_RSI)
            n = uc.reg_read(UC_X86_REG_RDX)
            obj = state["files"].get(fd)
            if isinstance(obj, sock_mod.socket):
                try:
                    data = obj.recv(n)
                except (BlockingIOError, InterruptedError, OSError):
                    uc.reg_write(UC_X86_REG_RAX, 0xFFFFFFFFFFFFFFFF)
                else:
                    uc.mem_write(buf, data)
                    uc.reg_write(UC_X86_REG_RAX, len(data))
            elif obj is not None:
                data = obj.read(n)
                uc.mem_write(buf, data)
                uc.reg_write(UC_X86_REG_RAX, len(data))
            else:
                uc.reg_write(UC_X86_REG_RAX, 0xFFFFFFFFFFFFFFFF)
        elif nr == 0x2000005:  # open
            ptr = uc.reg_read(UC_X86_REG_RDI)
            flags = uc.reg_read(UC_X86_REG_RSI)
            raw = b""
            while True:
                ch = bytes(uc.mem_read(ptr + len(raw), 1))
                if ch == b"\0":
                    break
                raw += ch
            path = raw.decode("utf-8", "replace")
            mode = "wb" if flags & 0x601 else "rb"
            try:
                f = open(path, mode)
            except OSError:
                if trace: print(f"  open {path!r} -> ENOENT")
                uc.reg_write(UC_X86_REG_RAX, 0xFFFFFFFFFFFFFFFF)
            else:
                fd = state["nextfd"]
                state["nextfd"] += 1
                state["files"][fd] = f
                if trace: print(f"  open {path!r} -> fd {fd}")
                uc.reg_write(UC_X86_REG_RAX, fd)
        elif nr == 0x2000006:  # close
            fd = uc.reg_read(UC_X86_REG_EDI)
            f = state["files"].pop(fd, None)
            if f is not None:
                f.close()
                uc.reg_write(UC_X86_REG_RAX, 0)
            else:
                uc.reg_write(UC_X86_REG_RAX, 0xFFFFFFFFFFFFFFFF)
        elif nr == 0x2000061:  # socket
            try:
                s = sock_mod.socket(sock_mod.AF_INET, sock_mod.SOCK_STREAM)
                s.setblocking(False)
            except OSError:
                uc.reg_write(UC_X86_REG_RAX, 0xFFFFFFFFFFFFFFFF)
            else:
                fd = state["nextfd"]
                state["nextfd"] += 1
                state["files"][fd] = s
                uc.reg_write(UC_X86_REG_RAX, fd)
        elif nr == 0x2000068:  # bind
            fd = uc.reg_read(UC_X86_REG_EDI)
            addr = uc.reg_read(UC_X86_REG_RSI)
            raw = bytes(uc.mem_read(addr, 16))
            port = struct.unpack(">H", raw[2:4])[0]
            ip = ".".join(str(b) for b in raw[4:8])
            obj = state["files"].get(fd)
            try:
                obj.setsockopt(sock_mod.SOL_SOCKET, sock_mod.SO_REUSEADDR, 1)
                obj.bind((ip, port))
                uc.reg_write(UC_X86_REG_RAX, 0)
            except (OSError, AttributeError):
                uc.reg_write(UC_X86_REG_RAX, 0xFFFFFFFFFFFFFFFF)
        elif nr == 0x200006a:  # listen
            fd = uc.reg_read(UC_X86_REG_EDI)
            backlog = uc.reg_read(UC_X86_REG_RSI)
            try:
                state["files"][fd].listen(backlog)
                uc.reg_write(UC_X86_REG_RAX, 0)
            except (OSError, KeyError, AttributeError):
                uc.reg_write(UC_X86_REG_RAX, 0xFFFFFFFFFFFFFFFF)
        elif nr == 0x200001e:  # accept
            fd = uc.reg_read(UC_X86_REG_EDI)
            abuf = uc.reg_read(UC_X86_REG_RSI)
            alen = uc.reg_read(UC_X86_REG_RDX)
            try:
                conn, peer = state["files"][fd].accept()
            except (BlockingIOError, InterruptedError, OSError, KeyError, AttributeError):
                uc.reg_write(UC_X86_REG_RAX, 0xFFFFFFFFFFFFFFFF)
            else:
                conn.setblocking(False)
                nfd = state["nextfd"]
                state["nextfd"] += 1
                state["files"][nfd] = conn
                if abuf:
                    sa = bytearray(16)
                    sa[0] = 16
                    sa[1] = 2
                    sa[2:4] = struct.pack(">H", peer[1])
                    sa[4:8] = sock_mod.inet_aton(peer[0])
                    uc.mem_write(abuf, bytes(sa))
                    if alen:
                        uc.mem_write(alen, struct.pack("<I", 16))
                uc.reg_write(UC_X86_REG_RAX, nfd)
        elif nr == 0x200005c:  # fcntl
            fd = uc.reg_read(UC_X86_REG_EDI)
            cmd = uc.reg_read(UC_X86_REG_RSI)
            arg = uc.reg_read(UC_X86_REG_RDX)
            obj = state["files"].get(fd)
            if cmd == 4 and hasattr(obj, "setblocking"):
                obj.setblocking((arg & 4) == 0)
                uc.reg_write(UC_X86_REG_RAX, 0)
            else:
                uc.reg_write(UC_X86_REG_RAX, 0xFFFFFFFFFFFFFFFF)
        elif nr == 0x2000074:  # gettimeofday
            ptr = uc.reg_read(UC_X86_REG_RDI)
            t = time.time()
            sec = int(t)
            usec = int((t - sec) * 1_000_000)
            uc.mem_write(ptr, struct.pack("<qq", sec, usec))
            uc.reg_write(UC_X86_REG_RAX, 0)
        elif nr == 0x200005d:  # select
            rptr = uc.reg_read(UC_X86_REG_RSI)
            tptr = uc.reg_read(UC_X86_REG_R10)
            raw = bytes(uc.mem_read(rptr, 128)) if rptr else bytes(128)
            fds = [fd for fd in range(1024) if raw[fd >> 3] >> (fd & 7) & 1]
            socks = {fd: state["files"][fd] for fd in fds
                     if isinstance(state["files"].get(fd), sock_mod.socket)}
            timeout = None
            if tptr:
                sec, usec = struct.unpack("<qq", bytes(uc.mem_read(tptr, 16)))
                timeout = sec + usec / 1_000_000
            try:
                ready, _, _ = select_mod.select(list(socks.values()), [], [], timeout)
            except (OSError, ValueError):
                ready = []
            out = bytearray(128)
            inv = {id(s): fd for fd, s in socks.items()}
            for s in ready:
                fd = inv[id(s)]
                out[fd >> 3] |= 1 << (fd & 7)
            if rptr:
                uc.mem_write(rptr, bytes(out))
            uc.reg_write(UC_X86_REG_RAX, len(ready))
        else:
            uc.reg_write(UC_X86_REG_RAX, 0xFFFFFFFFFFFFFFFF)

    uc.hook_add(UC_HOOK_CODE, on_code, None, start, stop + 1)
    uc.hook_add(UC_HOOK_INSN, on_syscall, None, 1, 0, UC_X86_INS_SYSCALL)

    def on_badmem(uc, access, address, size, value, _):
        print(f"invalid memory access={access} addr=0x{address:x} size={size}")
        return False

    uc.hook_add(UC_HOOK_MEM_INVALID, on_badmem)
    try:
        uc.emu_start(start, IMAGE_BASE + len(image), count=max_instr)
    except UcError as e:
        pc = uc.reg_read(UC_X86_REG_RIP)
        regs = " ".join(
            f"{n}=0x{uc.reg_read(r):x}"
            for n, r in [("rax", UC_X86_REG_RAX), ("rbx", UC_X86_REG_RBX),
                         ("rcx", UC_X86_REG_RCX), ("rdx", UC_X86_REG_RDX),
                         ("r8", UC_X86_REG_R8), ("r9", UC_X86_REG_R9),
                         ("r10", UC_X86_REG_R10)]
        )
        raise SystemExit(f"emulation fault: {e} at 0x{pc:x} (entry 0x{start:x})\n  {regs}")

    status = state["status"]
    name = path.rsplit("/", 1)[-1].rsplit("\\", 1)[-1]
    if trace:
        print(f"{name}: steps={state['steps']} entry=0x{entry:x} text={text_size}")
    if expect is not None and status != expect:
        print(f"{name:<18} exit={status}  EXPECTED {expect}")
        return 1
    print(f"{name:<18} exit={status}" + ("  OK" if expect is not None else ""))
    return 0


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("file")
    ap.add_argument("--expect", type=int, default=None)
    ap.add_argument("--trace", action="store_true")
    ap.add_argument("--max-instr", type=int, default=5_000_000)
    a = ap.parse_args()
    sys.exit(run(a.file, a.expect, a.trace, a.max_instr))
