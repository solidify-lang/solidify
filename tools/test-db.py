#!/usr/bin/env python3
"""Integration test: Solidify DB server over TCP through the emulator.

Usage: python tools/test-db.py [--skip-build]
"""
import socket
import subprocess
import sys
import threading
import time

PORT = 17377


def wait_port(deadline=60):
    t0 = time.time()
    while time.time() - t0 < deadline:
        try:
            with socket.create_connection(("127.0.0.1", PORT), timeout=1):
                return True
        except OSError:
            time.sleep(0.2)
    return False


class Client:
    def __init__(self):
        self.s = socket.create_connection(("127.0.0.1", PORT), timeout=30)
        self.f = self.s.makefile("rb")

    def cmd(self, line):
        self.s.sendall(line.encode() + b"\n")
        return self.f.readline().decode().strip()

    def pipeline(self, lines, count_reply=True):
        data = "".join(l + "\n" for l in lines).encode()
        t = threading.Thread(target=self._send, args=(data,), daemon=True)
        t.start()
        return t

    def _send(self, data):
        try:
            self.s.sendall(data)
        except OSError:
            pass

    def readlines(self, n, deadline=60):
        out = []
        t0 = time.time()
        while len(out) < n and time.time() - t0 < deadline:
            line = self.f.readline()
            if not line:
                break
            out.append(line.decode().strip())
        return out

    def close(self):
        try:
            self.s.close()
        except OSError:
            pass


def check(name, got, want):
    if got != want:
        raise SystemExit(f"FAIL {name}: got {got!r} want {want!r}")
    print(f"ok {name}: {got!r}")


def main():
    if "--skip-build" not in sys.argv:
        r = subprocess.run(
            ["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass",
             "-File", "tools/build-aot.ps1", "-NoCache", "-Files", "db/server.sld"],
            capture_output=True, text=True)
        if "built" not in r.stdout or "diag:" in r.stdout:
            print(r.stdout[-2000:])
            print(r.stderr[-2000:])
            raise SystemExit("server build failed")

    proc = subprocess.Popen(
        [sys.executable, "tools/run-macho.py", "out/server.out",
         "--max-instr", "1000000000000"],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    try:
        if not wait_port():
            raise SystemExit("server did not start listening")

        c = Client()
        check("ping", c.cmd("PING"), "+PONG")
        check("set", c.cmd("SET foo bar"), "+OK")
        check("get", c.cmd("GET foo"), "bar")
        check("get missing", c.cmd("GET nope"), "-ERR not found")
        check("value with spaces", c.cmd("SET k2 hello world"), "+OK")
        check("get spaces", c.cmd("GET k2"), "hello world")
        check("del", c.cmd("DEL foo"), "+OK")
        check("get deleted", c.cmd("GET foo"), "-ERR not found")
        check("unknown", c.cmd("BOGUS x"), "-ERR unknown command")
        stats = c.cmd("STATS")
        check("stats prefix", stats.startswith("keys "), True)
        print(f"ok stats: {stats!r}")
        c.close()

        # Throughput: pipelined misses on one connection.
        n = 20000
        c = Client()
        t0 = time.time()
        c.pipeline(["GET missing"] * n)
        replies = c.readlines(n, deadline=120)
        dt = time.time() - t0
        check("throughput replies", len(replies), n)
        check("throughput values", set(replies), {"-ERR not found"})
        print(f"throughput: {n / dt:.0f} req/s ({dt:.1f}s for {n})")
        if n / dt < 1000:
            raise SystemExit(f"FAIL throughput too low: {n / dt:.0f} req/s")
        c.close()

        # Flood: far past the per-connection rate limit.
        c = Client()
        c.s.settimeout(60)
        c.pipeline(["PING"] * 120000)
        got = []
        limited = False
        t0 = time.time()
        while time.time() - t0 < 90:
            line = c.f.readline()
            if not line:
                break
            text = line.decode().strip()
            got.append(text)
            if "rate limited" in text:
                limited = True
                break
        print(f"flood: {len(got)} replies before limit, limited={limited}")
        if not limited and len(got) >= 120000:
            raise SystemExit("FAIL flood was not rate limited")
        c.close()

        # Server still serves normal clients after the flood.
        c = Client()
        check("alive after flood", c.cmd("PING"), "+PONG")
        c.close()

        # Oversize line: connection dropped with an error.
        c = Client()
        c.s.settimeout(15)
        c.s.sendall(b"X" * 9000 + b"\n")
        reply = c.f.readline().decode().strip()
        check("oversize reply", reply, "-ERR too large")
        c.close()

        print("DB TEST PASS")
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            proc.kill()


if __name__ == "__main__":
    main()
