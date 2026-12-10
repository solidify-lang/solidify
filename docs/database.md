# Solidify DB

A small TCP key-value store written in Solidify itself
(`db/server.sld` + `db/kv.sld`). One process, one event loop, no threads.

## Run it

On macOS, build and run the executable directly:

```sh
powershell -File tools/build-aot.ps1 -Files db/server.sld
chmod +x out/server.out
./out/server.out   # listening 17377
```

Anywhere else, the test harness runs it under the emulator with real
sockets: `python tools/test-db.py` builds it, starts it, and drives it
with a Python client (correctness, throughput, flood, oversize).

## Protocol

One command per line, replies end with `\n`. Keys and values contain no
spaces except that a `SET` value is the rest of the line.

| Command | Reply |
|---|---|
| `PING` | `+PONG` |
| `SET k v` | `+OK` |
| `GET k` | the value, or `-ERR not found` |
| `DEL k` | `+OK`, or `-ERR not found` |
| `STATS` | `keys <n> requests <r>` |

## Flood behaviour

The server assumes clients can be hostile and keeps its promises cheap:

- **Rate limit per connection.** A token bucket (20,000 requests/second,
  burst 40,000). Past the burst the server replies `-ERR rate limited`
  once and closes that connection. Other connections are unaffected.
- **Request size cap.** Lines over 8 KiB close the connection with
  `-ERR too large`. Memory per connection stays bounded.
- **Slow-reader cap.** More than 256 KiB of unsent replies closes the
  connection (`-ERR slow reader`).
- **Idle timeout.** Connections quiet for 10 seconds are closed, which
  also ends slow-drip (slowloris) stalls.
- **Connection cap.** At most 128 connections; extras are accepted and
  immediately closed so the listen backlog drains fast. File descriptors
  past the 1024-bit `fd_set` are refused outright.
- **Store cap.** At most 1,000,000 keys; further new keys get
  `-ERR store full` instead of growing memory without bound. Hash seeds
  are randomized per process, so crafted collision floods don't work.
- **Event loop.** One `select` loop serves every socket; a busy or
  abusive client cannot starve the others beyond its own turn.

Measured through the emulator: about 9,200 pipelined `PING`s/sec and
3,800 `GET`-misses/sec. On native hardware the same binary is far
quicker; the emulator is the slow part.

## Limits, honestly

- Data lives in memory only. Restarting the server loses everything.
- No authentication, no TLS. Anyone who can reach the port can read
  and write. Bind it to localhost, or put something in front of it.
- One process, one core. Throughput scales with the machine, not out.
- `SET` replies `+OK` once the value is in the hash table; there is no
  durability promise behind that.
