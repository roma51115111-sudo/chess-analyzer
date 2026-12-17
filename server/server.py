#!/usr/bin/env python3
"""chessapi: тонкая обёртка над Stockfish для приложения.

Пакетный разбор позиций, очередь задач, кэш по позиции. Только стандартная
библиотека Python, ставить ничего не нужно.

API (все запросы, кроме /v1/health, требуют заголовок X-Api-Key):
  GET    /v1/health
  POST   /v1/analyze   {"fens": [...], "nodes": 45000, "wait": false}
  GET    /v1/jobs/<id>
  DELETE /v1/jobs/<id>

Оценка (cp) всегда со стороны белых; мат кодируется как +-(10000 - ходов до мата),
так же, как в приложении.
"""
import hmac
import json
import os
import re
import secrets
import signal
import subprocess
import sys
import threading
import time
from collections import OrderedDict, deque
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


def _env_int(name, default):
    try:
        return int(os.environ.get(name, default))
    except ValueError:
        return default


BIND = os.environ.get("CHESSAPI_BIND", "127.0.0.1")
PORT = _env_int("CHESSAPI_PORT", 8081)
STOCKFISH = os.environ.get("CHESSAPI_STOCKFISH", "/opt/stockfish/stockfish")
KEYS = [k.strip() for k in os.environ.get("CHESSAPI_KEYS", "").split(",") if k.strip()]
WORKERS = max(1, _env_int("CHESSAPI_WORKERS", 1))
HASH_MB = _env_int("CHESSAPI_HASH_MB", 64)
CACHE_FILE = os.environ.get("CHESSAPI_CACHE_FILE", "/var/lib/chessapi/cache.jsonl")
CACHE_MAX = _env_int("CHESSAPI_CACHE_MAX", 200000)
MAX_FENS = _env_int("CHESSAPI_MAX_FENS", 400)
MAX_NODES = _env_int("CHESSAPI_MAX_NODES", 1500000)
MAX_JOBS_PER_KEY = _env_int("CHESSAPI_MAX_JOBS_PER_KEY", 3)
MAX_WAITING_JOBS = _env_int("CHESSAPI_MAX_WAITING_JOBS", 30)
JOB_TTL_S = 30 * 60
MAX_BODY = 512 * 1024
URGENT_MAX_FENS = 4  # маленькие запросы (проверка одной позиции) идут вне очереди

# Только безопасные символы: строка уходит в stdin движка, перевод строки недопустим.
FEN_RE = re.compile(
    r"^[pnbrqkPNBRQK1-8/]{15,90} [wb] (?:-|[KQkqA-Ha-h]{1,4}) (?:-|[a-h][36])(?: \d{1,3} \d{1,4})?$"
)
SCORE_RE = re.compile(r"\bscore (cp|mate) (-?\d+)")
PV_RE = re.compile(r"\bpv (.+)$")
PV_MAX_MOVES = 16


def log(msg):
    print(msg, file=sys.stderr, flush=True)


class EngineError(Exception):
    pass


class Engine:
    """Один процесс Stockfish на одно ядро. Не потокобезопасен: им владеет один рабочий поток."""

    def __init__(self, exe, hash_mb):
        self.exe = exe
        self.hash_mb = hash_mb
        self.p = None
        self.timed_out = False

    def _send(self, cmd):
        try:
            self.p.stdin.write(cmd + "\n")
            self.p.stdin.flush()
        except (BrokenPipeError, OSError, AttributeError):
            raise EngineError("Stockfish недоступен")

    def kill(self):
        p = self.p
        if p is not None:
            try:
                p.kill()
            except OSError:
                pass

    def _alive(self):
        return self.p is not None and self.p.poll() is None

    def _read_until(self, token, timeout):
        timer = threading.Timer(timeout, self._on_timeout)
        timer.start()
        try:
            while True:
                line = self.p.stdout.readline()
                if not line:
                    raise EngineError("Stockfish завершился" + (" (таймаут)" if self.timed_out else ""))
                if line.strip() == token:
                    return
        finally:
            timer.cancel()

    def _on_timeout(self):
        self.timed_out = True
        self.kill()

    def _start(self):
        self.timed_out = False
        self.p = subprocess.Popen(
            [self.exe], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL, text=True, bufsize=1,
        )
        self._send("uci")
        self._send("setoption name Threads value 1")
        self._send(f"setoption name Hash value {self.hash_mb}")
        self._send("isready")
        self._read_until("readyok", 15)

    def new_game(self):
        if not self._alive():
            self._start()
        self._send("ucinewgame")
        self._send("isready")
        self._read_until("readyok", 15)

    def evaluate(self, fen, nodes):
        if not self._alive():
            self._start()
        self.timed_out = False
        white = fen.split(" ")[1] == "w"
        cp, pv = 0, ""
        self._send(f"position fen {fen}")
        self._send(f"go nodes {nodes}")
        timer = threading.Timer(10 + nodes / 40000.0, self._on_timeout)
        timer.start()
        try:
            while True:
                line = self.p.stdout.readline()
                if not line:
                    raise EngineError("Stockfish завершился" + (" (таймаут)" if self.timed_out else ""))
                line = line.strip()
                if line.startswith("info") and " score " in line:
                    if "lowerbound" in line or "upperbound" in line:
                        continue
                    m = SCORE_RE.search(line)
                    if not m:
                        continue
                    v = int(m.group(2))
                    if m.group(1) == "cp":
                        cp = v
                    else:
                        cp = 10000 - v if v > 0 else -10000 - v
                    m2 = PV_RE.search(line)
                    if m2:
                        pv = " ".join(m2.group(1).split()[:PV_MAX_MOVES])
                elif line.startswith("bestmove"):
                    parts = line.split()
                    best = parts[1] if len(parts) > 1 else ""
                    if best in ("(none)", "0000"):
                        best = ""
                    # Stockfish считает со стороны ходящего -> переводим к белым
                    return {"cp": cp if white else -cp, "best": best, "pv": pv, "n": nodes}
        finally:
            timer.cancel()

    def close(self):
        if self._alive():
            try:
                self._send("quit")
            except EngineError:
                pass
        self.kill()


class EvalCache:
    """Кэш оценок по позиции (без счётчиков ходов). Хранит лучший по числу узлов результат."""

    def __init__(self, path, max_entries):
        self.path = path
        self.max = max_entries
        self.lock = threading.Lock()
        self.map = OrderedDict()
        self.fh = None

    @staticmethod
    def key(fen):
        return " ".join(fen.split(" ")[:4])

    def get(self, fen, nodes):
        k = self.key(fen)
        with self.lock:
            e = self.map.get(k)
            if e is None or e["n"] < nodes:
                return None
            self.map.move_to_end(k)
            return e

    def put(self, fen, e):
        k = self.key(fen)
        with self.lock:
            old = self.map.get(k)
            if old is not None and old["n"] > e["n"]:
                return
            self.map[k] = e
            self.map.move_to_end(k)
            while len(self.map) > self.max:
                self.map.popitem(last=False)
            if self.fh is not None:
                self.fh.write(json.dumps({"k": k, **e}) + "\n")

    def open(self):
        if not self.path:
            return
        try:
            if os.path.exists(self.path):
                with open(self.path, encoding="utf-8") as f:
                    for line in f:
                        try:
                            d = json.loads(line)
                            k = d.pop("k")
                            if not (isinstance(d["cp"], int) and isinstance(d["n"], int)
                                    and isinstance(d["best"], str) and isinstance(d["pv"], str)):
                                continue
                            old = self.map.get(k)
                            if old is not None and old["n"] > d["n"]:
                                continue
                            self.map[k] = {"cp": d["cp"], "best": d["best"], "pv": d["pv"], "n": d["n"]}
                            self.map.move_to_end(k)
                        except (ValueError, KeyError, TypeError):
                            continue
                while len(self.map) > self.max:
                    self.map.popitem(last=False)
            tmp = self.path + ".tmp"
            with open(tmp, "w", encoding="utf-8") as f:
                for k, e in self.map.items():
                    f.write(json.dumps({"k": k, **e}) + "\n")
            os.replace(tmp, self.path)
            self.fh = open(self.path, "a", encoding="utf-8")
        except OSError as e:
            log(f"кэш на диск не пишется: {e}")
            self.fh = None
        log(f"кэш: {len(self.map)} позиций")

    def flush(self):
        with self.lock:
            if self.fh is not None:
                try:
                    self.fh.flush()
                except OSError:
                    pass

    def close(self):
        self.flush()
        with self.lock:
            if self.fh is not None:
                self.fh.close()
                self.fh = None


class Job:
    def __init__(self, key, fens, nodes):
        self.id = secrets.token_hex(8)
        self.key = key
        self.fens = fens
        self.nodes = nodes
        self.urgent = len(fens) <= URGENT_MAX_FENS
        self.status = "queued"  # queued | running | done | failed | cancelled
        self.results = [None] * len(fens)
        self.done = 0
        self.cached = 0
        self.error = None
        self.cancelled = False
        self.finished = threading.Event()
        self.created = time.time()
        self.finished_at = None

    def view(self):
        d = {"jobId": self.id, "status": self.status, "done": self.done,
             "total": len(self.fens), "cached": self.cached}
        if self.error:
            d["error"] = self.error
        if self.status == "done":
            d["results"] = [{"cp": r["cp"], "best": r["best"], "pv": r["pv"]} for r in self.results]
        return d


class Scheduler:
    def __init__(self, cache):
        self.cache = cache
        self.cv = threading.Condition()
        self.queue = deque()
        self.urgent = deque()
        self.jobs = {}
        self.running = 0
        self.stopping = False

    # --- приём задач ---
    def submit(self, job):
        """Возвращает None, если принято, иначе текст причины отказа."""
        with self.cv:
            active = sum(1 for j in self.jobs.values()
                         if j.key == job.key and j.status in ("queued", "running"))
            if active >= MAX_JOBS_PER_KEY:
                return "слишком много активных задач"
            if len(self.queue) + len(self.urgent) >= MAX_WAITING_JOBS:
                return "очередь переполнена"
            self.jobs[job.id] = job
            (self.urgent if job.urgent else self.queue).append(job)
            self.cv.notify()
        return None

    def get(self, job_id, key):
        with self.cv:
            j = self.jobs.get(job_id)
            return j if j is not None and j.key == key else None

    def stats(self):
        with self.cv:
            return {"queued": len(self.queue) + len(self.urgent), "running": self.running}

    def gc(self):
        now = time.time()
        with self.cv:
            for jid in [i for i, j in self.jobs.items()
                        if j.finished_at is not None and now - j.finished_at > JOB_TTL_S]:
                del self.jobs[jid]

    # --- рабочие потоки ---
    def worker_loop(self, engine):
        while True:
            with self.cv:
                while not self.stopping and not self.urgent and not self.queue:
                    self.cv.wait()
                if self.stopping:
                    return
                job = self.urgent.popleft() if self.urgent else self.queue.popleft()
                self.running += 1
            try:
                self.run(engine, job)
            finally:
                with self.cv:
                    self.running -= 1

    def _finish(self, job, status, error=None):
        job.status = status
        job.error = error
        job.finished_at = time.time()
        job.finished.set()

    def _drain_urgent(self, engine):
        while True:
            with self.cv:
                if not self.urgent:
                    return
                u = self.urgent.popleft()
                self.running += 1
            try:
                self.run(engine, u)
            finally:
                with self.cv:
                    self.running -= 1

    def run(self, engine, job):
        if job.cancelled:
            self._finish(job, "cancelled")
            return
        job.status = "running"
        t0 = time.time()
        try:
            fresh = not job.urgent
            for i, fen in enumerate(job.fens):
                if job.cancelled:
                    break
                if not job.urgent:
                    self._drain_urgent(engine)  # короткие запросы не ждут конца партии
                hit = self.cache.get(fen, job.nodes)
                if hit is not None:
                    job.results[i] = hit
                    job.cached += 1
                    job.done += 1
                    continue
                if fresh:
                    engine.new_game()
                    fresh = False
                e = engine.evaluate(fen, job.nodes)
                self.cache.put(fen, e)
                job.results[i] = e
                job.done += 1
            if job.cancelled:
                self._finish(job, "cancelled")
            else:
                self._finish(job, "done")
                log(f"job {job.id}: {len(job.fens)} поз., из кэша {job.cached}, {time.time() - t0:.1f} с")
        except Exception as e:  # noqa: BLE001 - любая ошибка движка = задача провалена, служба живёт
            log(f"job {job.id}: ошибка {e}")
            self._finish(job, "failed", "ошибка движка")


class HttpError(Exception):
    def __init__(self, code, msg):
        super().__init__(msg)
        self.code = code
        self.msg = msg


class Handler(BaseHTTPRequestHandler):
    server_version = "chessapi"
    protocol_version = "HTTP/1.1"
    sched = None

    def log_message(self, fmt, *args):  # без ключей и лишнего шума
        pass

    def _send_json(self, code, obj, extra=None):
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def _auth(self):
        given = self.headers.get("X-Api-Key", "")
        for k in KEYS:
            if hmac.compare_digest(k.encode(), given.encode()):
                return k
        raise HttpError(401, "неверный ключ")

    def _body(self):
        try:
            n = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            raise HttpError(400, "bad length")
        if n <= 0:
            raise HttpError(400, "пустое тело")
        if n > MAX_BODY:
            raise HttpError(413, "слишком большой запрос")
        try:
            return json.loads(self.rfile.read(n).decode("utf-8"))
        except (ValueError, UnicodeDecodeError):
            raise HttpError(400, "некорректный JSON")

    def _route(self, method):
        path = self.path.split("?", 1)[0]
        if method == "GET" and path == "/v1/health":
            return self._send_json(200, {"ok": True, **self.sched.stats()})
        key = self._auth()
        if method == "POST" and path == "/v1/analyze":
            return self._analyze(key)
        m = re.fullmatch(r"/v1/jobs/([0-9a-f]{16})", path)
        if m:
            job = self.sched.get(m.group(1), key)
            if job is None:
                raise HttpError(404, "задача не найдена")
            if method == "GET":
                return self._send_json(200, job.view())
            if method == "DELETE":
                job.cancelled = True
                return self._send_json(200, {"ok": True})
        raise HttpError(404, "не найдено")

    def _analyze(self, key):
        body = self._body()
        if not isinstance(body, dict):
            raise HttpError(400, "ожидался объект")
        fens = body.get("fens")
        if not isinstance(fens, list) or not fens or len(fens) > MAX_FENS:
            raise HttpError(400, f"fens: от 1 до {MAX_FENS} позиций")
        for f in fens:
            if not isinstance(f, str) or not FEN_RE.match(f):
                raise HttpError(400, "некорректный FEN")
        nodes = body.get("nodes", 45000)
        if isinstance(nodes, bool) or not isinstance(nodes, int):
            raise HttpError(400, "nodes: целое число")
        nodes = min(MAX_NODES, max(1000, nodes))
        job = Job(key, fens, nodes)
        why = self.sched.submit(job)
        if why:
            raise HttpError(429, why)
        if body.get("wait") is True:
            job.finished.wait(timeout=90)
            return self._send_json(200, job.view())
        return self._send_json(202, job.view())

    def _handle(self, method):
        try:
            self._route(method)
        except HttpError as e:
            extra = {"Retry-After": "5"} if e.code == 429 else None
            self._send_json(e.code, {"error": e.msg}, extra)
        except (BrokenPipeError, ConnectionResetError):
            pass
        except Exception as e:  # noqa: BLE001
            log(f"необработанная ошибка: {e!r}")
            try:
                self._send_json(500, {"error": "внутренняя ошибка"})
            except OSError:
                pass

    def do_GET(self):
        self._handle("GET")

    def do_POST(self):
        self._handle("POST")

    def do_DELETE(self):
        self._handle("DELETE")


def main():
    if not KEYS:
        sys.exit("CHESSAPI_KEYS не задан (ключи через запятую)")
    if not os.path.isfile(STOCKFISH):
        sys.exit(f"не найден Stockfish: {STOCKFISH}")

    cache = EvalCache(CACHE_FILE, CACHE_MAX)
    cache.open()
    sched = Scheduler(cache)
    engines = [Engine(STOCKFISH, HASH_MB) for _ in range(WORKERS)]
    for e in engines:
        threading.Thread(target=sched.worker_loop, args=(e,), daemon=True).start()

    def housekeeping():
        while True:
            time.sleep(10)
            cache.flush()
            sched.gc()

    threading.Thread(target=housekeeping, daemon=True).start()

    Handler.sched = sched
    httpd = ThreadingHTTPServer((BIND, PORT), Handler)
    httpd.daemon_threads = True

    def stop(*_):
        threading.Thread(target=httpd.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    log(f"chessapi слушает {BIND}:{PORT}, рабочих: {WORKERS}")
    try:
        httpd.serve_forever()
    finally:
        with sched.cv:
            sched.stopping = True
            sched.cv.notify_all()
        for e in engines:
            e.close()
        cache.close()


if __name__ == "__main__":
    main()
