#!/usr/bin/env python3
"""Compare query latency of the running daemon with fzf and mdfind.

    scripts/compare.py PATHS [QUERIES]

PATHS is the file list fzf searches, one path per line; for a fair run it is exactly what the
daemon indexes. QUERIES defaults to scripts/queries.txt. Every query is run once per tool:
  something  connect to the daemon socket, send a search, read the whole response
  fzf        one interactive fzf (in a pty) loads PATHS before timing starts; each query is a
             change-query over its --listen socket, timed until fzf reports the search done.
             This leaves out loading the list, as it is for someone typing into fzf. fzf keeps
             a per-query result cache, so a query that extends an earlier one may reuse it.
  mdfind     mdfind -name QUERY, first result line and exit (Spotlight)
Memory is reported after the queries: footprint (what Activity Monitor calls Memory; macOS's
`footprint` tool) and RSS. Spotlight's mds and mds_stores run as root, so without sudo only their
RSS is known; Spotlight also indexes content and metadata, not only names, so its memory is an
upper bound for what name search needs.
The tools match differently (fuzzy with typos, fuzzy subsequence, filename substring), so the
result counts differ; this measures speed only.
"""
import json, os, pty, socket, statistics, subprocess, sys, tempfile, threading, time

here = os.path.dirname(os.path.abspath(__file__))
paths = sys.argv[1]
qfile = sys.argv[2] if len(sys.argv) > 2 else os.path.join(here, "queries.txt")
sock = os.environ.get("SOMETHING_SOCKET", os.path.expanduser("~/Library/Caches/something/daemon.sock"))
queries = [l.strip() for l in open(qfile) if l.strip()]


def unix_request(path, raw):
    s = socket.socket(socket.AF_UNIX)
    s.connect(path)
    s.sendall(raw)
    buf = b""
    while chunk := s.recv(65536):
        buf += chunk
    s.close()
    return buf


def something(q):
    t = time.perf_counter()
    buf = unix_request(sock, json.dumps({"command": "search", "query": q}).encode() + b"\n")
    dt = time.perf_counter() - t
    return dt, dt, len(json.loads(buf)["matches"])


class Fzf:
    def __init__(self):
        self.sock = os.path.join(tempfile.mkdtemp(), "fzf.sock")
        self.pid, self.fd = pty.fork()
        if self.pid == 0:
            fd = os.open(paths, os.O_RDONLY)
            os.dup2(fd, 0)
            os.execvp("fzf", ["fzf", "--listen", self.sock])
        # Keep the pty drained so fzf never blocks on drawing
        threading.Thread(target=self._drain, daemon=True).start()
        while not os.path.exists(self.sock):
            time.sleep(0.01)
        t = time.perf_counter()
        while (s := self.state()) is None or s["reading"] or s["progress"] < 100:
            time.sleep(0.05)
        self.load = time.perf_counter() - t
        self.total = s["totalCount"]

    def _drain(self):
        while True:
            try:
                os.read(self.fd, 65536)
            except OSError:
                return

    def http(self, method, body=b""):
        # fzf keeps the connection open, so read by Content-Length instead of until close
        # fzf answers 400 to a GET with "Content-Length: 0"
        length = f"Content-Length: {len(body)}\r\n" if body else ""
        target = "/" if body else "/?limit=0"  # POST only at "/"
        head = f"{method} {target} HTTP/1.1\r\nHost: fzf\r\n{length}\r\n"
        s = socket.socket(socket.AF_UNIX)
        s.connect(self.sock)
        s.sendall(head.encode() + body)
        buf = b""
        # A POST is answered with bare "\n" line ends
        while b"\r\n\r\n" not in buf and b"\n\n" not in buf:
            if not (chunk := s.recv(65536)):
                break
            buf += chunk
        sep = b"\r\n\r\n" if b"\r\n\r\n" in buf else b"\n\n"
        header, _, rest = buf.partition(sep)
        length = 0
        for line in header.splitlines():
            if line.lower().startswith(b"content-length:"):
                length = int(line.split(b":", 1)[1])
        while len(rest) < length and (chunk := s.recv(65536)):
            rest += chunk
        s.close()
        return rest

    def state(self):
        try:
            return json.loads(self.http("GET"))
        except (ValueError, OSError):
            return None

    def __call__(self, q):
        delim = next(d for d in ("()", "[]", "{}", "<>", "~~", "!!") if d[0] not in q and d[1] not in q)
        t = time.perf_counter()
        self.http("POST", f"change-query{delim[0]}{q}{delim[1]}".encode())
        while True:
            if time.perf_counter() - t > 30:
                sys.exit(f"fzf did not finish {q!r} in 30s: {self.state()}")
            s = self.state()
            if s and s["query"] == q and s["progress"] >= 100:
                dt = time.perf_counter() - t
                # Guard against reading the previous search's "done": the count must hold
                time.sleep(0.2)
                if (later := self.state()["matchCount"]) != s["matchCount"]:
                    sys.exit(f"fzf {q!r}: {s['matchCount']} matches when timed, {later} later")
                return dt, dt, s["matchCount"]

    def close(self):
        os.kill(self.pid, 9)
        os.waitpid(self.pid, 0)


def footprint_mb(pid):
    out = subprocess.run(["footprint", "-p", str(pid)], capture_output=True, text=True).stdout
    for line in out.splitlines():
        if "Footprint:" in line:
            num, unit = line.split("Footprint:")[1].split()[:2]
            return float(num) * {"KB": 1 / 1024, "MB": 1, "GB": 1024}[unit]
    return None


def rss_mb(pid):
    out = subprocess.run(["ps", "-o", "rss=", "-p", str(pid)], capture_output=True, text=True).stdout
    return int(out) / 1024 if out.strip() else None


def pids(pattern):
    out = subprocess.run(["pgrep", "-f", pattern], capture_output=True, text=True).stdout
    return [int(p) for p in out.split()]


def memory_rows():
    rows = [("something-daemon", pids("something-daemon")), ("fzf", [fzf.pid] + pids(f"fzf --listen {fzf.sock}"))]
    rows = [(name, sorted(set(p))[-1:]) for name, p in rows]  # the pty child is fzf itself
    spotlight = [("mds", "Support/mds$"), ("mds_stores", "Support/mds_stores"),
                 ("corespotlightd", "Support/corespotlightd"), ("mdworker_shared", "Support/mdworker_shared")]
    rows += [(name, pids(pat)) for name, pat in spotlight]
    out = []
    for name, ps in rows:
        fp = [footprint_mb(p) for p in ps]
        rss = [rss_mb(p) for p in ps]
        fp_txt = f"{sum(fp):.0f}" if ps and None not in fp else "n/a (root)"
        rss_txt = f"{sum(r for r in rss if r):.0f}"
        out.append((name, len(ps), fp_txt, rss_txt))
    return out


def mdfind(q):
    t = time.perf_counter()
    p = subprocess.Popen(["mdfind", "-name", q], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    first = p.stdout.readline()
    t_first = time.perf_counter() - t
    n = (1 if first else 0) + sum(1 for _ in p.stdout)
    p.wait()
    return t_first, time.perf_counter() - t, n


fzf = Fzf()
t = time.perf_counter()
for _ in range(20):
    fzf.state()
poll = (time.perf_counter() - t) / 20
print(f"fzf: {fzf.total} items loaded in {fzf.load * 1000:.0f}ms (not timed); "
      f"one state poll {poll * 1000:.2f}ms", file=sys.stderr)

tools = {"something": something, "fzf": fzf, "mdfind": mdfind}
for fn in tools.values():  # warm up: caches, Spotlight connection
    fn("warmup")

loaded_fp = footprint_mb(fzf.pid)
rows = []
try:
    for q in queries:
        rows.append((q, {name: fn(q) for name, fn in tools.items()}))
        print(".", end="", file=sys.stderr, flush=True)
    mem = memory_rows()
finally:
    fzf.close()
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

print(f"\nmemory after the queries  {'procs':>5}  {'footprint MB':>12}  {'RSS MB':>7}")
for name, n, fp, rss in mem:
    print(f"{name:<24}  {n:>5}  {fp:>12}  {rss:>7}")
print(f"(fzf footprint right after loading, before any query: {loaded_fp:.0f} MB)")
