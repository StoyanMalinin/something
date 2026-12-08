#!/usr/bin/env python3
"""Compare query latency of the running daemon with fzf and mdfind.

    scripts/compare.py PATHS [QUERIES]

PATHS is a file list for fzf, one path per line, ideally the same tree the daemon indexes:

    find / \\( -path /System/Volumes -o -path /dev \\) -prune -o -print 2>/dev/null > paths.txt

QUERIES defaults to scripts/queries.txt. Every query is run once per tool, as a client sees it:
  something  connect to the daemon socket, send a search, read the whole response
  fzf        fzf --filter QUERY < PATHS, to exit (reads and ranks the whole list each time)
  mdfind     mdfind -name QUERY, first result line and exit (Spotlight, whole disk)
The tools match differently (fuzzy with typos, fuzzy subsequence, filename substring), so the
result counts differ; this measures speed only.
"""
import json, os, socket, statistics, subprocess, sys, time

here = os.path.dirname(os.path.abspath(__file__))
paths = sys.argv[1]
qfile = sys.argv[2] if len(sys.argv) > 2 else os.path.join(here, "queries.txt")
sock = os.environ.get("SOMETHING_SOCKET", os.path.expanduser("~/Library/Caches/something/daemon.sock"))
queries = [l.strip() for l in open(qfile) if l.strip()]


def something(q):
    t = time.perf_counter()
    s = socket.socket(socket.AF_UNIX)
    s.connect(sock)
    s.sendall(json.dumps({"command": "search", "query": q}).encode() + b"\n")
    buf = b""
    while chunk := s.recv(65536):
        buf += chunk
    s.close()
    dt = time.perf_counter() - t
    return dt, dt, len(json.loads(buf)["matches"])


def proc(argv, stdin=None):
    t = time.perf_counter()
    p = subprocess.Popen(argv, stdin=stdin, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    first = p.stdout.readline()
    t_first = time.perf_counter() - t
    n = (1 if first else 0) + sum(1 for _ in p.stdout)
    p.wait()
    return t_first, time.perf_counter() - t, n


def fzf(q):
    with open(paths, "rb") as f:
        return proc(["fzf", "--filter", q], stdin=f)


def mdfind(q):
    return proc(["mdfind", "-name", q])


tools = {"something": something, "fzf": fzf, "mdfind": mdfind}
for fn in tools.values():  # warm up: page cache, Spotlight connection
    fn("warmup")

rows = []
for q in queries:
    rows.append((q, {name: fn(q) for name, fn in tools.items()}))
    print(".", end="", file=sys.stderr, flush=True)
print(file=sys.stderr)

ms = lambda s: s * 1000
qw = max(len(q) for q, _ in rows)
print(f"{'query':<{qw}}  " + "  ".join(f"{n + ' ms':>13} {'hits':>7}" for n in tools))
for q, r in rows:
    print(f"{q:<{qw}}  " + "  ".join(f"{ms(r[n][1]):>13.1f} {r[n][2]:>7}" for n in tools))

print("\nper query, ms     median      p90      max   first-result median")
for n in tools:
    tot = sorted(ms(r[n][1]) for _, r in rows)
    first = [ms(r[n][0]) for _, r in rows]
    p90 = tot[int(0.9 * (len(tot) - 1))]
    print(f"{n:<14} {statistics.median(tot):>9.1f} {p90:>8.1f} {tot[-1]:>8.1f} {statistics.median(first):>14.1f}")
