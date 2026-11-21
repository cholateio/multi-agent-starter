"""kit verify [--all | --slow] [--only NAME...] [--no-stamp] [--suggest] [--stats] [--probe]

Runs the checks a project declares in kit.toml [verify.fast] / [verify.slow]
and records, per lane, WHICH working tree they ran on (the stamp). The Stop
hook plugin/hooks/verify-gate.sh only compares that tree hash with the current
one — it never runs a check itself.

Cross-file couplings:
  - working_tree_hash() must return the same tree id as the bash function of
    the same name in plugin/hooks/ (tests/unit/test_verify.py binds the two).
  - --probe output is the gate's only view of [verify]; its keys are read by
    plugin/hooks/verify-gate.sh and session-start.sh with jq.
  - stamp dir = <state>/verify/<repo-id>/ with the guard's repo-id rule
    (sha1 of the toplevel path, 12 hex).
"""
import datetime
import hashlib
import json
import os
import signal
import subprocess
import sys
import tempfile
import time
import tomllib
from pathlib import Path

from cli import kittoml, paths

FAST_BUDGET_SECS = 30
TAIL_LINES = 40
ORDER = {"green": 0, "red": 1, "dirty": 2, "error": 3}


# ------------------------------------------------------------------ git plumbing
def _git(root, *args, env=None) -> tuple[int, str]:
    r = subprocess.run(["git", "-C", str(root), *args], capture_output=True, text=True, env=env)
    return r.returncode, r.stdout.strip()


def toplevel(start) -> Path | None:
    rc, out = _git(start, "rev-parse", "--show-toplevel")
    return Path(out) if rc == 0 and out else None


def working_tree_hash(root) -> str:
    """Tree id of tracked + untracked content (.gitignore honored); "" on failure."""
    try:
        fd, idx = tempfile.mkstemp(prefix="claude-kit-idx.")
        os.close(fd)
        os.unlink(idx)
    except OSError:
        return ""
    env = dict(os.environ, GIT_INDEX_FILE=idx)
    try:
        if _git(root, "rev-parse", "--verify", "HEAD")[0] == 0:
            _git(root, "read-tree", "HEAD", env=env)   # keep tracked-but-ignored files tracked
        if _git(root, "add", "-A", env=env)[0] != 0:
            return ""
        rc, tree = _git(root, "write-tree", env=env)
        return tree if rc == 0 else ""
    finally:
        for p in (idx, idx + ".lock"):
            try:
                os.unlink(p)
            except OSError:
                pass


def head_sha(root) -> str:
    rc, out = _git(root, "rev-parse", "--verify", "HEAD")
    return out if rc == 0 and out else "unborn"


def repo_id(root) -> str:
    return hashlib.sha1(str(root).encode()).hexdigest()[:12]


def stamp_dir(root) -> Path:
    return paths.state_dir() / "verify" / repo_id(root)


def log_path() -> Path:
    return paths.state_dir() / "verify" / "log.jsonl"


# ------------------------------------------------------------------ stamps
def read_stamp(root, lane: str) -> dict | None:
    try:
        d = json.loads((stamp_dir(root) / f"{lane}.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    if not (isinstance(d, dict) and d.get("lane") == lane and isinstance(d.get("tree"), str)
            and d.get("status") in ORDER):
        return None
    return d


def write_stamp(root, stamp: dict) -> None:
    d = stamp_dir(root)
    d.mkdir(parents=True, exist_ok=True)
    try:
        os.chmod(d, 0o700)
    except OSError:
        pass
    text = json.dumps(stamp, ensure_ascii=False, sort_keys=True)
    tmp = d / f".{stamp['lane']}.json.{os.getpid()}"
    tmp.write_text(text + "\n", encoding="utf-8")
    os.replace(tmp, d / f"{stamp['lane']}.json")
    with (d / "stamps.jsonl").open("a", encoding="utf-8") as f:
        f.write(text + "\n")


def lane_state(root, cfg: kittoml.VerifyConfig, tree: str) -> str:
    """none | invalid | unmeasurable | missing | stale | green | red | dirty | error"""
    if cfg.status == "invalid":
        return "invalid"
    if cfg.status != "valid" or not cfg.fast:
        return "none"
    if not tree:
        return "unmeasurable"
    st = read_stamp(root, "fast")
    if st is None:
        return "missing"
    return st["status"] if st["tree"] == tree else "stale"


# ------------------------------------------------------------------ runner
def _run_check(root, name: str, cmd: str, timeout: int, logf: Path) -> dict:
    t0 = time.monotonic()
    timed_out = False
    with logf.open("wb") as out:
        proc = subprocess.Popen(cmd, shell=True, cwd=str(root), stdin=subprocess.DEVNULL,
                                stdout=out, stderr=subprocess.STDOUT, start_new_session=True)
        try:
            rc = proc.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            timed_out = True
            # TERM, a short grace, then ALWAYS KILL the group: the shell leader exiting on
            # TERM says nothing about a background child that ignores it (review 2026-11-21).
            # The leader is NOT reaped until after the KILL: an unreaped (zombie) leader
            # keeps its pid — and so the group id — reserved, so the delayed killpg cannot
            # land on a recycled, unrelated group.
            for sig, grace in ((signal.SIGTERM, 1.0), (signal.SIGKILL, 0.0)):
                try:
                    os.killpg(proc.pid, sig)
                except (ProcessLookupError, PermissionError):
                    pass
                time.sleep(grace)
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                pass
            rc = proc.returncode if proc.returncode is not None else -9
    return {"name": name, "exit": rc, "secs": round(time.monotonic() - t0, 2), "timed_out": timed_out}


def _tail(logf: Path, n: int) -> str:
    try:
        lines = logf.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        return ""
    return "\n".join("    | " + l for l in lines[-n:])


def run_lane(root, cfg: kittoml.VerifyConfig, lane: str, only: list[str] | None = None, out=None) -> dict:
    out = out or sys.stdout
    checks = {k: v for k, v in cfg.lane(lane).items() if not only or k in only}
    logs = stamp_dir(root) / "logs"
    logs.mkdir(parents=True, exist_ok=True)
    before = working_tree_hash(root)
    results = []
    # The tree is re-hashed after EVERY check: a lane whose checks change the tree and
    # put it back (prepare / test / cleanup) must not be stamped green for a tree the
    # tests never ran on. A change made and undone inside ONE check is invisible here.
    drifted: list[str] = []
    for name, cmd in checks.items():
        logf = logs / f"{lane}-{name}.log"
        r = _run_check(root, name, cmd, cfg.timeouts[lane], logf)
        results.append(r)
        if before and working_tree_hash(root) != before and name not in drifted:
            drifted.append(name)
        if r["exit"] == 0:
            print(f"ok    {lane}/{name}  {r['secs']}s", file=out)
        else:
            why = f"timed out after {cfg.timeouts[lane]}s" if r["timed_out"] else f"exit={r['exit']}"
            print(f"FAIL  {lane}/{name}  {why}  {r['secs']}s  $ {cmd}", file=out)
            tail = _tail(logf, TAIL_LINES)
            if tail:
                print(tail, file=out)
            print(f"    full log: {logf}", file=out)
    after = working_tree_hash(root)
    mutated: list[str] = []
    if not before or not after:
        status = "error"
        print(f"ERROR {lane}: could not hash the working tree — no evidence recorded as green", file=out)
    elif any(r["exit"] != 0 for r in results):
        status = "red"
    elif before != after or drifted:
        status = "dirty"
        mutated = [p for p in _git(root, "diff", "--no-renames", "--name-only", before, after)[1].splitlines() if p]
        what = f"{len(mutated)} path(s) differ at the end" if mutated else "it was restored before the end"
        print(f"DIRTY {lane}: the working tree changed while the checks ran ({what}; first seen after: "
              f"{', '.join(drifted) or 'the last check'}) — a check must be read-only; add its outputs to "
              ".gitignore or use its check-only mode, and do not edit files during a run:", file=out)
        for p in mutated[:20]:
            print(f"    {p}", file=out)
    else:
        status = "green"
    return {"v": 1, "lane": lane, "tree": after or "", "head": head_sha(root), "status": status,
            "ts": datetime.datetime.now().astimezone().isoformat(timespec="seconds"),
            "secs": round(sum(r["secs"] for r in results), 2), "checks": results, "mutated": mutated,
            "kit": paths.version()}


def summary_line(stamps: dict[str, dict], cfg: kittoml.VerifyConfig, partial: bool = False) -> str:
    status = max((s["status"] for s in stamps.values()), key=ORDER.get)
    tree = next(iter(stamps.values()))["tree"][:12] or "unknown"
    parts = [f"KIT_VERIFY {'partial-' if partial else ''}{status} tree={tree}"]
    for lane in kittoml.LANES:
        s = stamps.get(lane)
        parts.append(f"{lane}=" + (f"{sum(c['exit'] == 0 for c in s['checks'])}/{len(s['checks'])}" if s else "-"))
    failed = [c["name"] for s in stamps.values() for c in s["checks"] if c["exit"] != 0]
    if failed:
        parts.append("failed=" + ",".join(failed))
    parts.append("secs=" + str(round(sum(s["secs"] for s in stamps.values()), 1)))
    return " ".join(parts)


# ------------------------------------------------------------------ --suggest
def suggest(root: Path) -> str:
    fast: dict[str, str] = {}
    slow: dict[str, str] = {}
    pkg = root / "package.json"
    if pkg.is_file():
        try:
            scripts = json.loads(pkg.read_text(encoding="utf-8")).get("scripts", {})
        except (OSError, ValueError):
            scripts = {}
        scripts = scripts if isinstance(scripts, dict) else {}
        for key, name in (("lint", "lint"), ("typecheck", "types"), ("type-check", "types"), ("tsc", "types"),
                          ("test:unit", "unit"), ("test", "unit")):
            if key in scripts and name not in fast:
                fast[name] = f"npm run {key}" if key != "test" else "npm test"
        if "types" not in fast and (root / "tsconfig.json").is_file():
            fast["types"] = "npx tsc --noEmit"
        for key in ("test:e2e", "e2e", "playwright"):
            if key in scripts and "e2e" not in slow:
                slow["e2e"] = f"npm run {key}"
        if "build" in scripts:
            slow["build"] = "npm run build"
    pyp = root / "pyproject.toml"
    if pyp.is_file():
        try:
            tool = tomllib.loads(pyp.read_text(encoding="utf-8")).get("tool", {})
        except (OSError, tomllib.TOMLDecodeError):
            tool = {}
        pre = "uv run " if (root / "uv.lock").is_file() else ""
        if "ruff" in tool:
            fast.setdefault("lint", f"{pre}ruff check .")
        if "mypy" in tool:
            fast.setdefault("types", f"{pre}mypy .")
        if "pyright" in tool:
            fast.setdefault("types", f"{pre}pyright")
        if "pytest" in tool or (root / "tests").is_dir():
            fast.setdefault("unit", f"{pre}pytest -q")
    if not fast and not slow:
        return ("# kit verify --suggest: no package.json scripts / pyproject tools recognized.\n"
                "# Declare the commands yourself:\n# [verify.fast]\n# unit = \"<your test command>\"\n")
    q = lambda s: '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'
    lines = ["# kit verify --suggest (review before pasting into kit.toml; fast = seconds, slow = minutes)",
             "[verify.fast]"] + [f"{k} = {q(v)}" for k, v in fast.items()]
    if slow:
        lines += ["", "[verify.slow]"] + [f"{k} = {q(v)}" for k, v in slow.items()]
    return "\n".join(lines) + "\n"


# ------------------------------------------------------------------ --stats
def stats() -> str:
    rows = []
    try:
        for line in log_path().read_text(encoding="utf-8").splitlines():
            try:
                d = json.loads(line)
            except ValueError:
                continue
            if isinstance(d, dict):
                rows.append(d)
    except OSError:
        pass
    if not rows:
        return "kit verify --stats: no verify-gate records yet (" + str(log_path()) + ")\n"
    by: dict[tuple, int] = {}
    for d in rows:
        k = (str(d.get("mode", "?")), str(d.get("state", "?")), "small" if d.get("small") else "over")
        by[k] = by.get(k, 0) + 1
    ts = sorted(str(d.get("ts", "")) for d in rows if d.get("ts"))
    out = [f"verify-gate records: {len(rows)}  repos: {len({d.get('repo') for d in rows})}"
           f"  from {ts[0] if ts else '?'} to {ts[-1] if ts else '?'}",
           f"{'mode':<9}{'state':<14}{'batch':<7}count"]
    out += [f"{m:<9}{s:<14}{b:<7}{n}" for (m, s, b), n in sorted(by.items())]
    return "\n".join(out) + "\n"


# ------------------------------------------------------------------ entry
def probe(root: Path, tree: str | None) -> dict:
    cfg = kittoml.load_verify(root / "kit.toml")
    tree = tree if tree is not None else working_tree_hash(root)
    return {"config": cfg.status, "fast": len(cfg.fast), "slow": len(cfg.slow), "tree": tree,
            "state": lane_state(root, cfg, tree), "errors": cfg.errors[:3]}


def run(args) -> int:
    if args.stats:
        sys.stdout.write(stats())
        return 0
    root = Path(args.root).resolve() if args.root else toplevel(Path.cwd())
    if root is None:
        if args.probe:
            print(json.dumps({"config": "absent", "fast": 0, "slow": 0, "tree": "", "state": "none", "errors": []}))
            return 0
        print("kit verify: not inside a git repository", file=sys.stderr)
        return 2
    if args.probe:
        print(json.dumps(probe(root, args.tree)))
        return 0
    if args.suggest:
        sys.stdout.write(suggest(root))
        return 0
    cfg = kittoml.load_verify(root / "kit.toml")
    if cfg.status == "invalid":
        for e in cfg.errors:
            print(e, file=sys.stderr)
        print("KIT_VERIFY invalid: kit.toml [verify] is not usable — nothing ran, nothing recorded", file=sys.stderr)
        return 2
    lanes = ["slow"] if args.slow else ["fast", "slow"] if args.all else ["fast"]
    only = list(args.only or [])
    if only:
        unknown = [n for n in only if n not in cfg.fast and n not in cfg.slow]
        if unknown:
            print(f"kit verify: unknown check name(s): {', '.join(unknown)}", file=sys.stderr)
            return 2
        lanes = [l for l in kittoml.LANES if any(n in cfg.lane(l) for n in only)]
    lanes = [l for l in lanes if cfg.lane(l)]
    if not lanes:
        which = "fast" if not (args.slow or args.all) else "requested"
        print(f"KIT_VERIFY none: no {which} checks declared in kit.toml [verify] "
              "(kit verify --suggest prints a starting point)")
        return 0
    stamps = {}
    for lane in lanes:
        st = run_lane(root, cfg, lane, only or None)
        stamps[lane] = st
        if not only and not args.no_stamp:
            write_stamp(root, st)
    for lane, st in stamps.items():
        if lane == "fast" and not only and st["secs"] > FAST_BUDGET_SECS:
            print(f"note: the fast lane took {st['secs']}s (budget {FAST_BUDGET_SECS}s) — "
                  "consider moving the slow checks to [verify.slow]")
    print(summary_line(stamps, cfg, partial=bool(only)))
    return 0 if all(s["status"] == "green" for s in stamps.values()) else 1
