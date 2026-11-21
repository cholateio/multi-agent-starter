"""kit delta: the computed change list (spec M3.1, M3.2)."""
import contextlib
import io
import json
import os

from tests.unit._helpers import IsolatedTestCase
from cli import main

SIDEBAR = '''export function Sidebar() {
  return (
    <nav>
      <h2>Menu</h2>
      <ul>
        <SidebarItem label="Alpha" />
        <SidebarItem label="Beta" />
      </ul>
    </nav>
  );
}
'''


def delta(repo, *argv):
    out, err = io.StringIO(), io.StringIO()
    old = os.getcwd()
    try:
        os.chdir(repo)
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = main.main(["delta", *argv])
    finally:
        os.chdir(old)
    return rc, out.getvalue(), err.getvalue()


class Base(IsolatedTestCase):
    def setUp(self):
        super().setUp()
        os.environ.pop("KIT_SESSION_ID", None)

    def tearDown(self):
        os.environ.pop("KIT_SESSION_ID", None)
        super().tearDown()

    def repo(self, files=None, toml=""):
        f = {"kit.toml": "kit = 5\n" + toml, "src/Sidebar.tsx": SIDEBAR, "src/util.py": "x = 1\n",
             "tests/test_util.py": "def test_x():\n    assert True\n",
             "package.json": json.dumps({"dependencies": {"react": "19.0.0"}}),
             "pyproject.toml": '[project]\nname = "p"\ndependencies = ["requests>=2"]\n'}
        f.update(files or {})
        return self.make_repo("r", f)

    def data(self, repo, *argv):
        rc, out, err = delta(repo, "--json", *argv)
        self.assertEqual(rc, 0, err)
        return json.loads(out)


class TestFileStates(Base):
    def test_untracked_staged_unstaged_deleted_renamed(self):
        repo = self.repo({"src/old_name.py": "a = 1\nb = 2\nc = 3\nd = 4\n", "src/gone.py": "z = 1\n"})
        (repo / "src/NewCard.tsx").write_text("export const NewCard = () => <section><h3>New</h3></section>;\n")  # untracked
        (repo / "src/staged.py").write_text("s = 1\n")
        self.git(repo, "add", "src/staged.py")                                                                # staged
        (repo / "src/util.py").write_text("x = 2\n")                                                           # unstaged edit
        (repo / "src/gone.py").unlink()                                                                        # deleted
        self.git(repo, "mv", "src/old_name.py", "src/new_name.py")                                             # renamed
        d = self.data(repo)
        added = {x["path"] for x in d["files"]["added"]}
        self.assertEqual(added, {"src/NewCard.tsx", "src/staged.py"})
        self.assertEqual([x["path"] for x in d["files"]["deleted"]], ["src/gone.py"])
        self.assertEqual([(x["from"], x["path"]) for x in d["files"]["renamed"]], [("src/old_name.py", "src/new_name.py")])
        self.assertEqual(d["structure"], [{"path": "src/NewCard.tsx", "markers": {"<h1-6": 1, "landmark": 1}}])
        self.assertEqual(d["base"], "HEAD (no session baseline)")

    def test_ignored_files_are_not_listed(self):
        repo = self.repo({".gitignore": "dist/\n"})
        (repo / "dist").mkdir()
        (repo / "dist/bundle.js").write_text("x\n")
        self.assertEqual(self.data(repo)["files"]["added"], [])

    def test_text_output_says_none_for_empty_sections(self):
        repo = self.repo()
        rc, out, _ = delta(repo)
        self.assertEqual(rc, 0)
        self.assertTrue(out.startswith("KIT_DELTA base: HEAD"))
        self.assertEqual(out.count("\n無\n"), 5)


class TestStructure(Base):
    def test_unrequested_group_heading_is_listed(self):
        repo = self.repo()
        (repo / "src/Sidebar.tsx").write_text(SIDEBAR.replace(
            '        <SidebarItem label="Beta" />\n',
            '        <SidebarItem label="Beta" />\n      </ul>\n      <h3>Team</h3>\n      <ul>\n'
            '        <SidebarItem label="Member 1" />\n'))
        d = self.data(repo)
        self.assertEqual(d["structure"], [{"path": "src/Sidebar.tsx", "markers": {"<h1-6": 1}}])
        self.assertIn("src/Sidebar.tsx: <h1-6 +1", delta(repo)[1])

    def test_siblings_only_leaves_structure_empty(self):
        repo = self.repo()
        (repo / "src/Sidebar.tsx").write_text(SIDEBAR.replace(
            '        <SidebarItem label="Beta" />\n',
            '        <SidebarItem label="Beta" />\n        <SidebarItem label="Member 1" />\n'))
        self.assertEqual(self.data(repo)["structure"], [])

    def test_custom_marker_from_kit_toml(self):
        repo = self.repo(toml="[structure]\nmarkers = ['<SidebarGroup\\b']\n")
        (repo / "src/Sidebar.tsx").write_text(SIDEBAR.replace("<ul>", '<SidebarGroup label="Team">\n      <ul>'))
        self.assertEqual(self.data(repo)["structure"], [{"path": "src/Sidebar.tsx", "markers": {"<SidebarGroup\\b": 1}}])

    def test_removed_markers_show_negative(self):
        repo = self.repo()
        (repo / "src/Sidebar.tsx").write_text(SIDEBAR.replace("      <h2>Menu</h2>\n", ""))
        self.assertEqual(self.data(repo)["structure"][0]["markers"], {"<h1-6": -1})


class TestJudgesSuppressionsDeps(Base):
    def test_existing_test_modified_is_a_judge_new_test_is_not(self):
        repo = self.repo({"tests/__snapshots__/a.snap": "v1\n", "eslint.config.mjs": "export default [];\n"})
        (repo / "tests/test_util.py").write_text("def test_x():\n    assert 1 == 1\n")
        (repo / "tests/test_new.py").write_text("def test_n():\n    assert True\n")
        (repo / "tests/__snapshots__/a.snap").write_text("v2\n")
        (repo / "eslint.config.mjs").write_text("export default [{ rules: {} }];\n")
        (repo / "kit.toml").write_text("kit = 5\n# edited\n")
        kinds = {(x["path"], x["kind"]) for x in self.data(repo)["judges"]}
        self.assertEqual(kinds, {("tests/test_util.py", "existing test modified"),
                                 ("tests/__snapshots__/a.snap", "snapshot / baseline changed"),
                                 ("eslint.config.mjs", "check / review config changed"),
                                 ("kit.toml", "check / review config changed")})

    def test_deleted_and_renamed_tests_are_judges(self):
        repo = self.repo({"tests/test_b.py": "def test_b():\n    assert True\n# pad\n# pad\n# pad\n"})
        (repo / "tests/test_util.py").unlink()
        self.git(repo, "mv", "tests/test_b.py", "tests/helper_b.py")
        kinds = {(x["path"], x["kind"]) for x in self.data(repo)["judges"]}
        self.assertEqual(kinds, {("tests/test_util.py", "existing test deleted"), ("tests/test_b.py", "existing test renamed")})

    def test_suppressions_carry_file_and_line(self):
        repo = self.repo({"src/a.ts": "const a = 1;\nconst b = 2;\n"})
        (repo / "src/a.ts").write_text("const a = 1;\n// eslint-disable-next-line no-explicit-any\nconst b: any = 2;\n")
        (repo / "src/util.py").write_text("x = 1\nimport os  # noqa: F401\n")
        (repo / "tests/test_util.py").write_text("import pytest\n@pytest.mark.skip\ndef test_x():\n    assert True\n")
        got = {(x["path"], x["line"], x["kind"]) for x in self.data(repo)["suppressions"]}
        self.assertEqual(got, {("src/a.ts", 2, "eslint-disable"), ("src/util.py", 2, "noqa"),
                               ("tests/test_util.py", 2, "skipped-test")})

    def test_preexisting_suppressions_are_not_reported(self):
        repo = self.repo({"src/a.ts": "// eslint-disable-next-line\nconst a: any = 1;\n"})
        (repo / "src/a.ts").write_text("// eslint-disable-next-line\nconst a: any = 1;\nconst c = 3;\n")
        self.assertEqual(self.data(repo)["suppressions"], [])

    def test_dependencies_added_removed_changed(self):
        repo = self.repo({"requirements.txt": "flask==3.0\n"})
        (repo / "package.json").write_text(json.dumps({"dependencies": {"react": "19.1.0", "zod": "^4"},
                                                       "devDependencies": {"vitest": "^3"}}))
        (repo / "pyproject.toml").write_text('[project]\nname = "p"\ndependencies = ["httpx>=0.27"]\n')
        (repo / "requirements.txt").write_text("flask==3.0\nrich\n")
        (repo / "go.mod").write_text("module x\n")
        got = {(x["file"], x["change"], x["name"]) for x in self.data(repo)["dependencies"]}
        self.assertEqual(got, {("package.json", "added", "zod"), ("package.json", "added", "vitest"),
                               ("package.json", "changed", "react"), ("pyproject.toml", "added", "httpx"),
                               ("pyproject.toml", "removed", "requests"), ("requirements.txt", "added", "rich"),
                               ("go.mod", "manifest changed (not parsed)", "")})


class TestHardening(Base):
    """M3 review: quoted paths, manifest-hosted settings, binary and oversized diffs."""

    def test_suppressions_in_unusual_file_names(self):
        names = ["src/元件 表.ts", 'src/quo"te.ts', "src/tab\there.ts"]
        repo = self.repo({n: "const a = 1;\n" for n in names})
        for n in names:
            (repo / n).write_text("const a = 1;\n// @ts-ignore\nconst b: number = 'x';\n")
        got = {(x["path"], x["line"], x["kind"]) for x in self.data(repo)["suppressions"]}
        self.assertEqual(got, {(n, 2, "ts-ignore") for n in names})

    def test_manifest_settings_change_without_dependency_change_is_a_judge(self):
        repo = self.repo({"package.json": json.dumps({"dependencies": {"react": "19.0.0"},
                                                      "scripts": {"test": "vitest run", "lint": "eslint ."}}),
                          "pyproject.toml": '[project]\nname = "p"\ndependencies = ["requests>=2"]\n'
                                            '[tool.ruff.lint]\nselect = ["E", "F"]\n'})
        (repo / "package.json").write_text(json.dumps({"dependencies": {"react": "19.0.0"},
                                                       "scripts": {"test": "vitest run --passWithNoTests", "lint": "true"}}))
        (repo / "pyproject.toml").write_text('[project]\nname = "p"\ndependencies = ["requests>=2"]\n'
                                             '[tool.ruff.lint]\nselect = ["E"]\n')
        d = self.data(repo)
        self.assertEqual({(x["path"], x["kind"]) for x in d["judges"]},
                         {("package.json", "manifest scripts / tool settings changed"),
                          ("pyproject.toml", "manifest scripts / tool settings changed")})
        self.assertEqual(d["dependencies"], [])

    def test_dependency_only_bump_is_not_a_judge(self):
        repo = self.repo()
        (repo / "package.json").write_text(json.dumps({"dependencies": {"react": "19.1.0"}}))
        d = self.data(repo)
        self.assertEqual(d["judges"], [])
        self.assertEqual([x["change"] for x in d["dependencies"]], ["changed"])

    def test_binary_files_are_skipped_and_oversized_diffs_are_reported(self):
        from cli import delta as delta_mod
        repo = self.repo({"blob.bin": b"\x00\x01\x02" * 100})
        (repo / "blob.bin").write_bytes(b"\x00eslint-disable\x00" * 200)
        (repo / "src/big.ts").write_text("// eslint-disable\n" * 50)
        old = delta_mod.SCAN_MAX_CHANGED_LINES
        delta_mod.SCAN_MAX_CHANGED_LINES = 10
        try:
            d = self.data(repo)
        finally:
            delta_mod.SCAN_MAX_CHANGED_LINES = old
        self.assertEqual(d["suppressions"], [])
        self.assertEqual(len(d["suppressions_skipped"]), 1)
        self.assertIn("src/big.ts: 50 added / 0 deleted lines", d["suppressions_skipped"][0])
        (repo / "src/big.ts").write_text("// eslint-disable\n" * 50)
        self.assertIn("（未掃描）src/big.ts", self._text_with_limit(repo, 10))

    def test_added_and_deleted_manifests_are_judges(self):
        repo = self.repo({"sub/pyproject.toml": '[project]\nname = "s"\n[tool.pytest.ini_options]\naddopts = "-x"\n'})
        (repo / "sub/pyproject.toml").unlink()
        (repo / "web").mkdir()
        (repo / "web/package.json").write_text(json.dumps({"scripts": {"test": "true"}}))
        d = self.data(repo)
        self.assertEqual({(x["path"], x["kind"]) for x in d["judges"]},
                         {("sub/pyproject.toml", "manifest scripts / tool settings deleted"),
                          ("web/package.json", "manifest scripts / tool settings added")})

    def test_byte_and_deletion_limits_stop_the_scan_and_say_so(self):
        from cli import delta as delta_mod
        repo = self.repo({"src/shrunk.ts": "const a = 1;\n" * 300, "src/wide.ts": "const a = 1;\n"})
        (repo / "src/shrunk.ts").write_text("// eslint-disable\n")                      # 1 added, 300 deleted
        (repo / "src/wide.ts").write_text("const a = 1;\n// @ts-ignore " + "x" * 5000 + "\n")   # one very long added line
        saved = (delta_mod.SCAN_MAX_CHANGED_LINES, delta_mod.SCAN_MAX_PATCH_BYTES)
        delta_mod.SCAN_MAX_CHANGED_LINES, delta_mod.SCAN_MAX_PATCH_BYTES = 100, 1000
        try:
            d = self.data(repo)
        finally:
            delta_mod.SCAN_MAX_CHANGED_LINES, delta_mod.SCAN_MAX_PATCH_BYTES = saved
        self.assertEqual(d["suppressions"], [])
        notes = "\n".join(d["suppressions_skipped"])
        self.assertIn("src/shrunk.ts: 1 added / 300 deleted lines", notes)
        self.assertIn("src/wide.ts: patch larger than 1000 bytes", notes)
        saved = delta_mod.SCAN_MAX_TOTAL_BYTES
        delta_mod.SCAN_MAX_TOTAL_BYTES = 0
        try:
            self.assertIn("scan budget", "\n".join(self.data(repo)["suppressions_skipped"]))
        finally:
            delta_mod.SCAN_MAX_TOTAL_BYTES = saved

    def test_scan_budget_counts_raw_bytes_of_multibyte_patches(self):
        from cli import delta as delta_mod
        body = "// 註解" + "字" * 300 + "\n"                       # ~900 bytes, ~300 characters per file
        repo = self.repo({f"src/m{i}.ts": "const a = 1;\n" for i in range(4)})
        for i in range(4):
            (repo / f"src/m{i}.ts").write_text("const a = 1;\n" + body)
        saved = delta_mod.SCAN_MAX_TOTAL_BYTES
        delta_mod.SCAN_MAX_TOTAL_BYTES = 2000                      # two patches in bytes; all four in characters
        try:
            notes = "\n".join(self.data(repo)["suppressions_skipped"])
        finally:
            delta_mod.SCAN_MAX_TOTAL_BYTES = saved
        self.assertIn("scan budget", notes)
        self.assertNotIn("src/m0.ts", notes)

    def _text_with_limit(self, repo, limit):
        from cli import delta as delta_mod
        old = delta_mod.SCAN_MAX_CHANGED_LINES
        delta_mod.SCAN_MAX_CHANGED_LINES = limit
        try:
            return delta(repo)[1]
        finally:
            delta_mod.SCAN_MAX_CHANGED_LINES = old


class TestBase(Base):
    def test_explicit_base_session_baseline_and_errors(self):
        repo = self.repo()
        first = self.git(repo, "rev-parse", "HEAD").strip()
        (repo / "src/committed.py").write_text("c = 1\n")
        self.git(repo, "add", "-A")
        self.git(repo, "commit", "-q", "-m", "second")
        self.assertEqual(self.data(repo)["files"]["added"], [])                       # vs HEAD: nothing
        d = self.data(repo, "--base", first)
        self.assertEqual([x["path"] for x in d["files"]["added"]], ["src/committed.py"])
        tree = self.git(repo, "rev-parse", first + "^{tree}").strip()
        sid = "unit-delta-" + str(os.getpid())
        bl = "/tmp/claude-kit-baseline-" + sid
        try:
            with open(bl, "w") as f:
                f.write(first + "\n" + tree + "\n")
            os.environ["KIT_SESSION_ID"] = sid
            d = self.data(repo)
            self.assertEqual(d["base"], "session baseline (last certified tree)")
            self.assertEqual([x["path"] for x in d["files"]["added"]], ["src/committed.py"])
        finally:
            os.environ.pop("KIT_SESSION_ID", None)
            os.path.exists(bl) and os.unlink(bl)
        self.assertEqual(delta(repo, "--base", "nope")[0], 2)
