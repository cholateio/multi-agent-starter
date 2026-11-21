"""kit verify: schema fixtures, runner states, stamps, probe, suggest, stats (spec M2.1-M2.4)."""
import contextlib
import io
import json
import os
import subprocess
import time
from pathlib import Path

from tests.unit._helpers import IsolatedTestCase, KIT_ROOT
from cli import kittoml, main, verify

FIX = KIT_ROOT / "tests" / "fixtures" / "verify-toml"
# bash twin of verify.working_tree_hash (kept in sync with the hooks' copies)
BASH_HASH = r'''
idx=$(mktemp "${TMPDIR:-/tmp}/claude-kit-idx.XXXXXX"); rm -f "$idx"
git rev-parse --verify HEAD >/dev/null 2>&1 && GIT_INDEX_FILE="$idx" git read-tree HEAD
GIT_INDEX_FILE="$idx" git add -A && GIT_INDEX_FILE="$idx" git write-tree
rm -f "$idx" "$idx.lock"
'''


def kit(*argv, cwd=None):
    out, err = io.StringIO(), io.StringIO()
    old = os.getcwd()
    try:
        if cwd:
            os.chdir(cwd)
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = main.main(["verify", *argv])
    finally:
        os.chdir(old)
    return rc, out.getvalue(), err.getvalue()


class Base(IsolatedTestCase):
    def setUp(self):
        super().setUp()
        os.environ["KIT_STATE_HOME"] = str(self.tmp / "state")

    def repo(self, toml, files=None, name="repo"):
        f = {"kit.toml": "kit = 5\n" + toml, "README.md": "# x\n"}
        f.update(files or {})
        return self.make_repo(name, f)

    def stamp(self, repo, lane="fast"):
        return verify.read_stamp(repo, lane)


class TestSchemaFixtures(Base):
    def test_every_fixture_matches_its_expectation(self):
        expect = json.loads((FIX / "expected.json").read_text())
        seen = set()
        for f in sorted(FIX.glob("*.toml")):
            seen.add(f.name)
            cfg = kittoml.load_verify(f)
            want = expect[f.name]
            self.assertEqual(cfg.status, want["config"], f.name)
            self.assertEqual(cfg.fast, want.get("fast", {}), f.name)
            self.assertEqual(sorted(cfg.slow), want.get("slow", []), f.name)
            if want["config"] == "invalid":
                self.assertTrue(cfg.errors, f.name)
                self.assertTrue(kittoml.validate_kit_toml(f), f.name)
        self.assertEqual(seen, set(expect), "every fixture needs an expectation and vice versa")

    def test_equivalent_encodings_yield_identical_checks(self):
        same = ["std-headers.toml", "inline-table.toml", "dotted-keys.toml", "quoted-header.toml", "escaped-key.toml"]
        got = [kittoml.load_verify(FIX / n).fast for n in same]
        self.assertTrue(all(g == got[0] and g for g in got), got)

    def test_probe_reports_absent_valid_invalid(self):
        for name, want in (("no-verify.toml", ("absent", 0, "none")), ("std-headers.toml", ("valid", 2, "missing")),
                           ("inline-table.toml", ("valid", 2, "missing")), ("slow-only.toml", ("valid", 0, "none")),
                           ("empty-verify.toml", ("valid", 0, "none")), ("bad-syntax.toml", ("invalid", 0, "invalid")),
                           ("bad-name.toml", ("invalid", 0, "invalid"))):
            repo = self.make_repo(name.replace(".", "-"), {"kit.toml": (FIX / name).read_text()})
            rc, out, _ = kit("--probe", cwd=repo)
            d = json.loads(out)
            self.assertEqual((rc, d["config"], d["fast"], d["state"]), (0, *want), name)

    def test_timeouts_and_markers(self):
        p = self.tmp / "kit.toml"
        p.write_text('kit = 5\n[verify]\nfast_timeout = 7\n[verify.fast]\na = "true"\n[structure]\nmarkers = ["<Side\\\\b"]\n')
        cfg = kittoml.load_verify(p)
        self.assertEqual((cfg.timeouts["fast"], cfg.timeouts["slow"], cfg.markers), (7, 1200, ["<Side\\b"]))
        for bad in ('[verify]\nfast_timeout = 0\n', '[verify]\nfast_timeout = "x"\n', '[verify]\nnope = 1\n',
                    '[verify.fast]\na = 3\n', '[verify.fast]\na = ""\n', '[structure]\nmarkers = ["("]\n',
                    '[verify.fast]\na = "x"\n[verify.slow]\na = "y"\n'):
            p.write_text("kit = 5\n" + bad)
            self.assertEqual(kittoml.load_verify(p).status, "invalid", bad)


class TestRunner(Base):
    def test_green_writes_fast_stamp_for_the_hooks_tree_hash(self):
        repo = self.repo('[verify.fast]\na = "true"\nb = "test -f README.md"\n', {"untracked.txt": "x\n"})
        (repo / "new.py").write_text("print(1)\n")            # untracked → part of the tree
        rc, out, _ = kit(cwd=repo)
        self.assertEqual(rc, 0, out)
        st = self.stamp(repo)
        bash = subprocess.run(["bash", "-c", BASH_HASH], cwd=repo, capture_output=True, text=True).stdout.strip()
        self.assertEqual(st["tree"], bash)
        self.assertEqual(st["tree"], verify.working_tree_hash(repo))
        self.assertEqual((st["status"], [c["name"] for c in st["checks"]]), ("green", ["a", "b"]))
        self.assertRegex(out.strip().splitlines()[-1], r"^KIT_VERIFY green tree=[0-9a-f]{12} fast=2/2 slow=- secs=")
        self.assertIsNone(self.stamp(repo, "slow"))

    def test_red_names_the_failed_check_and_shows_its_output(self):
        repo = self.repo('[verify.fast]\nok = "true"\nbad = "echo boom-marker; exit 3"\n')
        rc, out, _ = kit(cwd=repo)
        self.assertEqual(rc, 1)
        self.assertIn("boom-marker", out)
        self.assertIn("exit=3", out)
        self.assertRegex(out.strip().splitlines()[-1], r"^KIT_VERIFY red tree=\w+ fast=1/2 slow=- failed=bad ")
        self.assertEqual(self.stamp(repo)["status"], "red")

    def test_dirty_when_a_check_changes_the_tree(self):
        repo = self.repo('[verify.fast]\nw = "echo x > generated.txt"\n')
        rc, out, _ = kit(cwd=repo)
        self.assertEqual(rc, 1)
        self.assertIn("generated.txt", out)
        st = self.stamp(repo)
        self.assertEqual((st["status"], st["mutated"]), ("dirty", ["generated.txt"]))
        self.assertIn("KIT_VERIFY dirty", out)

    def test_ignored_outputs_do_not_make_it_dirty(self):
        repo = self.repo('[verify.fast]\nw = "echo x > out.log"\n', {".gitignore": "*.log\n"})
        self.assertEqual(kit(cwd=repo)[0], 0)

    def test_slow_run_leaves_the_fast_stamp_alone(self):
        repo = self.repo('[verify.fast]\nbad = "false"\n[verify.slow]\ne2e = "true"\n')
        self.assertEqual(kit(cwd=repo)[0], 1)
        rc, out, _ = kit("--slow", cwd=repo)
        self.assertEqual(rc, 0, out)
        self.assertEqual((self.stamp(repo)["status"], self.stamp(repo, "slow")["status"]), ("red", "green"))
        self.assertEqual(json.loads(kit("--probe", cwd=repo)[1])["state"], "red")
        self.assertIn("fast=- slow=1/1", out)

    def test_all_runs_both_and_reports_the_worst(self):
        repo = self.repo('[verify.fast]\na = "true"\n[verify.slow]\ne2e = "false"\n')
        rc, out, _ = kit("--all", cwd=repo)
        self.assertEqual(rc, 1)
        self.assertRegex(out.strip().splitlines()[-1], r"^KIT_VERIFY red tree=\w+ fast=1/1 slow=0/1 failed=e2e ")
        self.assertEqual((self.stamp(repo)["status"], self.stamp(repo, "slow")["status"]), ("green", "red"))

    def test_only_and_no_stamp_record_nothing(self):
        repo = self.repo('[verify.fast]\na = "true"\nb = "true"\n')
        rc, out, _ = kit("--only", "a", cwd=repo)
        self.assertEqual(rc, 0)
        self.assertIn("KIT_VERIFY partial-green", out)
        self.assertIsNone(self.stamp(repo))
        self.assertEqual(kit("--no-stamp", cwd=repo)[0], 0)
        self.assertIsNone(self.stamp(repo))
        self.assertEqual(kit("--only", "zzz", cwd=repo)[0], 2)

    def test_invalid_config_exits_2_without_a_stamp(self):
        repo = self.repo('[verify.fast]\n"Bad Name" = "true"\n')
        rc, out, err = kit(cwd=repo)
        self.assertEqual(rc, 2)
        self.assertIn("KIT_VERIFY invalid", err)
        self.assertIsNone(self.stamp(repo))

    def test_no_checks_exits_0_without_a_stamp(self):
        for toml in ("", '[verify.slow]\ne2e = "true"\n'):
            repo = self.repo(toml, name="r" + str(len(toml)))
            rc, out, _ = kit(cwd=repo)
            self.assertEqual(rc, 0)
            self.assertIn("KIT_VERIFY none", out)
            self.assertIsNone(self.stamp(repo))

    def test_stale_after_any_change_including_docs(self):
        repo = self.repo('[verify.fast]\na = "true"\n', {"docs/guide.md": "a\n"})
        self.assertEqual(kit(cwd=repo)[0], 0)
        self.assertEqual(json.loads(kit("--probe", cwd=repo)[1])["state"], "green")
        (repo / "docs/guide.md").write_text("b\n")
        self.assertEqual(json.loads(kit("--probe", cwd=repo)[1])["state"], "stale")

    def test_probe_uses_the_callers_tree(self):
        repo = self.repo('[verify.fast]\na = "true"\n')
        kit(cwd=repo)
        d = json.loads(kit("--probe", "--tree", "0" * 40, "--root", str(repo))[1])
        self.assertEqual((d["state"], d["tree"]), ("stale", "0" * 40))
        self.assertEqual(json.loads(kit("--probe", "--tree", "", "--root", str(repo))[1])["state"], "unmeasurable")

    def test_stdin_is_closed_and_shell_syntax_is_preserved(self):
        repo = self.repo('[verify.fast]\nstdin = "! read -t 5 line"\npipe = "printf \'a b\\\\n\' | grep -q \\"a b\\""\n')
        rc, out, _ = kit(cwd=repo)
        self.assertEqual(rc, 0, out)

    def test_timeout_kills_the_whole_process_group(self):
        marker = self.tmp / "survivor"
        cmd = f"(sleep 3; touch {marker}) & sleep 30"
        repo = self.repo('[verify]\nfast_timeout = 1\n[verify.fast]\nhang = ' + json.dumps(cmd) + "\n")
        t0 = time.monotonic()
        rc, out, _ = kit(cwd=repo)
        took = time.monotonic() - t0
        self.assertEqual(rc, 1)
        self.assertLess(took, 5, out)
        self.assertIn("timed out after 1s", out)
        self.assertTrue(self.stamp(repo)["checks"][0]["timed_out"])
        time.sleep(3.6)
        self.assertFalse(marker.exists(), "a background child of the timed-out check survived")

    def test_mutate_then_restore_across_checks_is_dirty_not_green(self):
        repo = self.repo('[verify.fast]\nprepare = "echo candidate > app.py"\nunit = "true"\n'
                         'cleanup = "printf \'original\\\\n\' > app.py"\n', {"app.py": "original\n"})
        rc, out, _ = kit(cwd=repo)
        self.assertEqual(rc, 1, out)
        st = self.stamp(repo)
        self.assertEqual((st["status"], st["mutated"]), ("dirty", []))
        self.assertIn("restored before the end", out)
        self.assertIn("first seen after: prepare", out)
        self.assertEqual((repo / "app.py").read_text(), "original\n")

    def test_timeout_kills_a_child_that_ignores_sigterm(self):
        marker = self.tmp / "survivor2"
        cmd = f"(trap '' TERM; sleep 4; touch {marker}) & sleep 30"
        repo = self.repo('[verify]\nfast_timeout = 1\n[verify.fast]\nhang = ' + json.dumps(cmd) + "\n")
        rc, out, _ = kit(cwd=repo)
        self.assertEqual(rc, 1)
        time.sleep(4.5)
        self.assertFalse(marker.exists(), "a TERM-ignoring background child survived the timeout")

    def test_fast_budget_note(self):
        repo = self.repo('[verify.fast]\na = "true"\n')
        old = verify.FAST_BUDGET_SECS
        verify.FAST_BUDGET_SECS = -1
        try:
            self.assertIn("consider moving the slow checks", kit(cwd=repo)[1])
        finally:
            verify.FAST_BUDGET_SECS = old


class TestSuggestAndStats(Base):
    def test_suggest_reads_package_json_and_pyproject_and_writes_nothing(self):
        repo = self.make_repo("node", {"package.json": json.dumps({"scripts": {"lint": "eslint .", "test": "vitest run",
                                                                              "test:e2e": "playwright test"}}),
                                       "tsconfig.json": "{}"})
        before = sorted(p.name for p in repo.iterdir())
        rc, out, _ = kit("--suggest", cwd=repo)
        self.assertEqual(rc, 0)
        cfg = self.tmp / "s.toml"
        cfg.write_text(out)
        got = kittoml.load_verify(cfg)
        self.assertEqual((got.status, got.fast, got.slow),
                         ("valid", {"lint": "npm run lint", "unit": "npm test", "types": "npx tsc --noEmit"},
                          {"e2e": "npm run test:e2e"}))
        self.assertEqual(sorted(p.name for p in repo.iterdir()), before)
        py = self.make_repo("py", {"pyproject.toml": "[tool.ruff]\n[tool.pytest.ini_options]\n", "uv.lock": ""})
        self.assertIn('unit = "uv run pytest -q"', kit("--suggest", cwd=py)[1])
        self.assertIn("no package.json scripts", kit("--suggest", cwd=self.make_repo("bare"))[1])

    def test_stats_counts_by_mode_state_and_batch(self):
        self.assertIn("no verify-gate records", kit("--stats")[1])
        log = verify.log_path()
        log.parent.mkdir(parents=True)
        rows = [{"ts": "2026-11-21T10:00:00", "repo": "a", "mode": "observe", "state": "stale", "small": False},
                {"ts": "2026-11-21T11:00:00", "repo": "b", "mode": "observe", "state": "stale", "small": False},
                {"ts": "2026-11-21T12:00:00", "repo": "b", "mode": "enforce", "state": "green", "small": True}]
        log.write_text("\n".join(json.dumps(r) for r in rows) + "\nnot json\n")
        out = kit("--stats")[1]
        self.assertIn("records: 3  repos: 2", out)
        self.assertRegex(out, r"observe\s+stale\s+over\s+2")
        self.assertRegex(out, r"enforce\s+green\s+small\s+1")
