"""kit delta [--base TREE-ISH] [--json]

A computed change list: what the batch added structurally, which judges it
touched, which suppressions and dependencies it introduced. It replaces the
implementer's self-declared "structural changes" in the 驗收卡 and the review
brief. Report only — heuristics inform, they never block (exit 0).

Compares <base tree> → <working tree materialized as a git tree> (tracked AND
untracked files, .gitignore honored — plain `git diff` would miss the files a
session just created). Base: --base > the session's certified tree (the review
gate's baseline, via $KIT_SESSION_ID) > HEAD.

Known limits (DEFENSES.md): structure that lives in data (a nav config array)
and CSS-only layout changes are invisible to marker counting.
"""
import json
import os
import re
import subprocess
import sys
import tomllib
from pathlib import Path

from cli import kittoml, verify

EMPTY_TREE = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"
UI_EXT = (".tsx", ".jsx", ".vue", ".svelte", ".astro", ".html", ".htm", ".mdx")
DEFAULT_MARKERS = [
    ("<h1-6", r"<h[1-6]\b"),
    ("landmark", r"<(nav|section|aside|header|footer|main)\b"),
    ("role", r"""role=["'](group|navigation|heading|region|tablist|menu)["']"""),
]
# kept in step with TEST_PATH_REGEX in plugin/hooks/gate-lib.sh
TEST_RE = re.compile(r"(^|/)(tests?|__tests__|__mocks__|spec)/|(^|/)(test|spec)_[^/]*$|_(test|spec)\.[^/.]+$"
                     r"|\.(test|spec)\.[^/.]+$|(^|/)conftest\.py$|(Test|Tests|Spec)\.(java|kt|kts|scala|cs|swift)$")
SNAPSHOT_RE = re.compile(r"(^|/)(__snapshots__|__image_snapshots__)/|\.snap$|-snapshots/")
JUDGE_CONFIG_RE = re.compile(
    r"^(kit\.toml|REVIEW\.md)$|^\.github/workflows/|(^|/)(eslint\.config\.[cm]?[jt]s|\.eslintrc(\.[a-z]+)?|biome\.jsonc?"
    r"|tsconfig[^/]*\.json|ruff\.toml|\.ruff\.toml|mypy\.ini|pyrightconfig\.json|pytest\.ini|tox\.ini|setup\.cfg"
    r"|\.pre-commit-config\.yaml|(vitest|jest|playwright)\.config\.[cm]?[jt]s)$")
DOC_RE = re.compile(r"\.(md|mdx|rst|txt)$|^docs/", re.I)
CONFIG_RE = re.compile(r"\.(json|ya?ml|toml|ini|cfg|lock)$|(^|/)\.[^/]+rc$|(^|/)(Dockerfile|Makefile)$", re.I)
SUPPRESS = [
    ("eslint-disable", r"eslint-disable"), ("ts-ignore", r"@ts-(ignore|expect-error|nocheck)"),
    ("noqa", r"#\s*noqa"), ("type-ignore", r"#\s*type:\s*ignore"), ("pylint-disable", r"pylint:\s*disable"),
    ("no-cover", r"pragma:\s*no cover|istanbul ignore|c8 ignore"),
    ("skipped-test", r"\b(it|test|describe)\.(skip|only|todo)\(|\b(xit|xdescribe|fit|fdescribe)\("
                     r"|@pytest\.mark\.(skip|skipif|xfail)|@unittest\.skip|\bt\.Skip\(|#\[ignore\]"),
    ("nolint", r"//\s*nolint|#\[allow\("),
]
OTHER_MANIFESTS = re.compile(r"(^|/)(go\.mod|Cargo\.toml|Gemfile|pom\.xml|build\.gradle(\.kts)?|composer\.json)$")


def _git(root, *args) -> tuple[int, str]:
    r = subprocess.run(["git", "-C", str(root), *args], capture_output=True)
    return r.returncode, r.stdout.decode("utf-8", errors="replace")


def _is_tree(root, rev: str) -> bool:
    return bool(rev) and _git(root, "rev-parse", "--verify", "--quiet", rev + "^{tree}")[0] == 0


def resolve_base(root, explicit: str | None) -> tuple[str, str]:
    if explicit:
        if not _is_tree(root, explicit):
            raise ValueError(f"--base {explicit!r} is not a commit or tree in this repository")
        return explicit, f"--base {explicit}"
    sid = os.environ.get("KIT_SESSION_ID", "")
    if re.fullmatch(r"[A-Za-z0-9_-]+", sid):
        try:
            lines = Path(f"/tmp/claude-kit-baseline-{sid}").read_text().splitlines()
        except OSError:
            lines = []
        if len(lines) >= 2 and _is_tree(root, lines[1].strip()):
            return lines[1].strip(), "session baseline (last certified tree)"
    if _is_tree(root, "HEAD"):
        return "HEAD", "HEAD (no session baseline)"
    return EMPTY_TREE, "empty tree (no commits yet)"


def _show(root, tree: str, path: str) -> str | None:
    rc, out = _git(root, "show", f"{tree}:{path}")
    return out if rc == 0 else None


def category(path: str) -> str:
    if TEST_RE.search(path):
        return "test"
    if DOC_RE.search(path):
        return "docs"
    if CONFIG_RE.search(path):
        return "config"
    return "source"


def _name_status(root, base: str, cur: str) -> list[tuple[str, str, str | None]]:
    """[(status letter, path, old path for renames)]"""
    rc, out = _git(root, "diff", "--name-status", "-M", "-z", base, cur)
    parts, i, rows = out.split("\0"), 0, []
    while i < len(parts) - 1:
        st = parts[i][:1]
        if st in ("R", "C") and i + 2 < len(parts):
            rows.append((st, parts[i + 2], parts[i + 1]))
            i += 3
        elif st:
            rows.append((st, parts[i + 1], None))
            i += 2
        else:
            i += 1
    return rows


def _deps_json(text: str | None) -> dict[str, str]:
    try:
        d = json.loads(text) if text else {}
    except ValueError:
        return {}
    out = {}
    for key in ("dependencies", "devDependencies", "peerDependencies", "optionalDependencies"):
        sec = d.get(key) if isinstance(d, dict) else None
        if isinstance(sec, dict):
            out.update({f"{name}": f"{ver} ({key})" for name, ver in sec.items()})
    return out


def _req_name(spec: str) -> str:
    return re.split(r"[\s<>=!~;\[@]", spec.strip(), 1)[0].lower()


def _deps_pyproject(text: str | None) -> dict[str, str]:
    try:
        d = tomllib.loads(text) if text else {}
    except tomllib.TOMLDecodeError:
        return {}
    specs: list[str] = []
    proj = d.get("project", {}) if isinstance(d.get("project"), dict) else {}
    specs += [s for s in proj.get("dependencies", []) if isinstance(s, str)]
    for grp in (proj.get("optional-dependencies"), d.get("dependency-groups")):
        if isinstance(grp, dict):
            for v in grp.values():
                specs += [s for s in v if isinstance(s, str)] if isinstance(v, list) else []
    return {_req_name(s): s for s in specs if _req_name(s)}


def _deps_requirements(text: str | None) -> dict[str, str]:
    out = {}
    for line in (text or "").splitlines():
        line = line.split("#", 1)[0].strip()
        if line and not line.startswith("-"):
            out[_req_name(line)] = line
    return out


def compute(root: Path, base: str, cur: str, extra_markers: list[str]) -> dict:
    rows = _name_status(root, base, cur)
    files = {"added": [], "deleted": [], "renamed": []}
    structure, judges, deps = [], [], []
    markers = DEFAULT_MARKERS + [(m, m) for m in extra_markers]
    for st, path, old in rows:
        if st == "A":
            files["added"].append({"path": path, "category": category(path)})
        elif st == "D":
            files["deleted"].append({"path": path, "category": category(path)})
        elif st == "R":
            files["renamed"].append({"path": path, "from": old, "category": category(path)})
        # judges: an existing test changed / removed / renamed away; snapshots; judge configs
        was = old or path
        if st in ("M", "D", "R", "T") and TEST_RE.search(was) and not SNAPSHOT_RE.search(was):
            judges.append({"path": was, "kind": "existing test " + {"M": "modified", "D": "deleted", "R": "renamed",
                                                                  "T": "type changed"}[st]})
        if SNAPSHOT_RE.search(path) or (old and SNAPSHOT_RE.search(old)):
            judges.append({"path": path, "kind": "snapshot / baseline " + {"A": "added", "D": "deleted"}.get(st, "changed")})
        if JUDGE_CONFIG_RE.search(path) or (old and JUDGE_CONFIG_RE.search(old)):
            judges.append({"path": path, "kind": "check / review config " + {"A": "added", "D": "deleted"}.get(st, "changed")})
        # structure markers on UI files
        if path.lower().endswith(UI_EXT) or (old and old.lower().endswith(UI_EXT)):
            before = _show(root, base, old or path) if st != "A" else ""
            after = _show(root, cur, path) if st != "D" else ""
            delta = {}
            for label, rx in markers:
                try:
                    n = len(re.findall(rx, after or "")) - len(re.findall(rx, before or ""))
                except re.error:
                    continue
                if n:
                    delta[label] = n
            if delta:
                structure.append({"path": path, "markers": delta})
        # dependencies
        base_name = path.rsplit("/", 1)[-1]
        parser = (_deps_json if base_name == "package.json" else _deps_pyproject if base_name == "pyproject.toml"
                  else _deps_requirements if re.fullmatch(r"requirements[^/]*\.txt", base_name) else None)
        if parser:
            b = parser(_show(root, base, old or path) if st != "A" else None)
            a = parser(_show(root, cur, path) if st != "D" else None)
            for name in sorted(set(a) - set(b)):
                deps.append({"file": path, "change": "added", "name": name, "spec": a[name]})
            for name in sorted(set(b) - set(a)):
                deps.append({"file": path, "change": "removed", "name": name, "spec": b[name]})
            for name in sorted(set(a) & set(b)):
                if a[name] != b[name]:
                    deps.append({"file": path, "change": "changed", "name": name, "spec": f"{b[name]} -> {a[name]}"})
        elif OTHER_MANIFESTS.search(path):
            deps.append({"file": path, "change": "manifest changed (not parsed)", "name": "", "spec": ""})
    return {"files": files, "structure": structure, "judges": judges,
            "suppressions": _suppressions(root, base, cur), "dependencies": deps}


def _suppressions(root, base: str, cur: str) -> list[dict]:
    rc, out = _git(root, "diff", "--no-renames", "-U0", "--no-color", "--no-ext-diff", "--text", base, cur)
    found, path, lineno = [], None, 0
    for line in out.splitlines():
        if line.startswith("+++ "):
            path = line[6:] if line.startswith("+++ b/") else None
        elif line.startswith("@@"):
            m = re.match(r"@@ -\S+ \+(\d+)", line)
            lineno = int(m.group(1)) if m else 0
        elif line.startswith("+") and not line.startswith("+++") and path:
            text = line[1:]
            for kind, rx in SUPPRESS:
                if re.search(rx, text):
                    found.append({"path": path, "line": lineno, "kind": kind, "text": text.strip()[:120]})
                    break
            lineno += 1
    return found


def render(d: dict, base_note: str) -> str:
    L = [f"KIT_DELTA base: {base_note}"]

    def section(title, rows):
        L.append(f"## {title}")
        L.extend(rows if rows else ["無"])

    f = d["files"]
    rows = [f"+ {x['path']}  [{x['category']}]" for x in f["added"]]
    rows += [f"- {x['path']}  [{x['category']}]" for x in f["deleted"]]
    rows += [f"> {x['from']} -> {x['path']}  [{x['category']}]" for x in f["renamed"]]
    section("新增／刪除／改名的檔案", rows)
    section("結構標記（UI 檔，數量變化）",
            [f"{x['path']}: " + ", ".join(f"{k} {v:+d}" for k, v in x["markers"].items()) for x in d["structure"]])
    section("裁判（既有測試、snapshot、檢查設定）", [f"{x['path']}: {x['kind']}" for x in d["judges"]])
    section("新增的抑制標記", [f"{x['path']}:{x['line']}: {x['kind']}: {x['text']}" for x in d["suppressions"]])
    section("依賴", [f"{x['file']}: {x['change']} {x['name']} {x['spec']}".rstrip() for x in d["dependencies"]])
    return "\n".join(L) + "\n"


def run(args) -> int:
    root = Path(args.root).resolve() if args.root else verify.toplevel(Path.cwd())
    if root is None:
        print("kit delta: not inside a git repository", file=sys.stderr)
        return 2
    try:
        base, note = resolve_base(root, args.base)
    except ValueError as e:
        print(f"kit delta: {e}", file=sys.stderr)
        return 2
    cur = verify.working_tree_hash(root)
    if not cur:
        print("kit delta: could not hash the working tree", file=sys.stderr)
        return 2
    cfg = kittoml.load_verify(root / "kit.toml")
    data = compute(root, base, cur, cfg.markers)
    if args.json:
        print(json.dumps({"base": note, "tree": cur, **data}, ensure_ascii=False))
    else:
        sys.stdout.write(render(data, note))
    return 0
