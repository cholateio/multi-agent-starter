---
name: review
description: Run the kit's profile-aware review on the current change set and
  record it for the Stop-hook gate. full profile -> cross-model /codex:review;
  solo profile -> fresh-context solo-reviewer subagent (state/time isolation
  only, disclosed to the user). Use when a change set needs its kit review,
  when the user says "review this", or when the Stop hook blocked the turn
  asking for a review.
---

# /kit:review — profile-aware review

One skill, one promise: the review that runs matches the active profile, and
the Stop-hook gate learns about it (evidence marker written) so it won't
re-block.

## Steps

1. **Resolve the active profile and session id**: profile = `KIT_PROFILE`
   env var, else `profile` in `~/.config/kit/config.toml`, default `full`;
   session id = `$KIT_SESSION_ID` env var, else read it from the marker
   paths in KIT_CONTEXT. The session-start KIT_CONTEXT block announces the
   profile and this session's exact marker paths.

2. **Write the review brief** (v5.2) with the Write tool, to
   `.claude/kit-review-brief.md` in the project (gitignored, so it stays out
   of the reviewed diff). Exactly these four fields — name files, do not paste
   them:

   ```text
   Request: <what the owner asked for, in their words>
   Spec: <path(s) under docs/specs/, or none>
   Acceptance criteria: <the list, or none stated>
   Notes: <anything the reviewer must know; optional>
   ```

   NEVER put the brief's text on a command line. It quotes the owner and
   names repo-controlled files; inside a double-quoted shell argument its
   backticks and `$(...)` would be executed. The helper below reads the file.

   The helper appends what the implementer does NOT get to declare: the
   `kit delta` change list, and the diff of the root `REVIEW.md` since the
   gate's certified baseline. The rubric it applies is `REVIEW.md` next to
   this file (kit default) plus the project's root `REVIEW.md` if present.

3. **Run the review**:
   - **full, brief path** — when ANY of these holds: a spec exists; `kit
     delta` shows anything under structure, judges, suppressions or
     dependencies; the batch touches UI files (tsx / jsx / vue / svelte /
     astro / html / css); the batch touches `REVIEW.md` or `kit.toml`:

     ```bash
     bash "<plugin root>/skills/review/codex-brief-review.sh" --session "<session id>" .claude/kit-review-brief.md
     ```

     (`<plugin root>` is in KIT_CONTEXT; `<session id>` is the one resolved
     in step 1 — ALWAYS pass it: without it the helper cannot find the
     certified baseline, the change list silently shrinks to "since HEAD" and
     a loosened `REVIEW.md` is shown as if it had always read that way.) It runs codex's
     `adversarial-review` — the only codex review entry that accepts
     instructions. Exit 3 = reviewer unavailable, see below.
   - **full, plain path** — none of the above holds → run the codex companion script directly with Bash. Do NOT
     try to invoke `/codex:review` or `/codex:adversarial-review` via the
     Skill tool: both carry `disable-model-invocation: true`, so the call
     fails with "cannot be used with Skill tool" and the model ends up
     improvising a detour through `codex:codex-rescue` (receipt
     2026-07-20). Those two slash commands are for the USER to type.

     Resolve the plugin root dynamically — the path carries a version
     number that moves on every plugin update, so never hardcode it.
     Resolve it with node, not python3: node is already required to run
     the companion script, while python3 is absent on supported Windows /
     Git Bash installs (codex review finding, 2026-07-20).

     ```bash
     ROOT=$(node -e "const os=require('os'),fs=require('fs');const p=JSON.parse(fs.readFileSync(os.homedir()+'/.claude/plugins/installed_plugins.json','utf8'));process.stdout.write(p.plugins['codex@openai-codex'][0].installPath)")
     node "$ROOT/scripts/codex-companion.mjs" review --wait
     ```

     A codex review commonly runs 3-10 minutes: give the Bash call a
     timeout of at least 900000 ms, or run it with `run_in_background`
     and collect the output. For high-stakes work (auth, payments,
     schema/data migration, security boundaries) use `adversarial-review`
     in place of `review`, appending the focus text.

     If `ROOT` comes back empty or the script path does not exist, the
     reviewer is UNAVAILABLE — go to "Reviewer unavailable?" below. Do not
     substitute a Claude self-review, and do not fall back to
     `codex:codex-rescue`: rescue is the write-capable fix path, not the
     reviewer, and it bypasses the native reviewer's git scoping.
   - **solo** → run the helper with `--print --session "<session id>"` and give its output to the
     `solo-reviewer` subagent as the brief (it reads the rubric files itself),
     spawn it on the diff, and disclose
     the isolation downgrade to the user (kit-workflow is canonical on the
     wording; never silently).

4. **Handle findings before claiming done**: fix or explicitly defer each
   finding and report the outcome to the user. Never silently absorb
   findings.

5. **Write the evidence marker** so the Stop gate records the review. Exact
   paths are in KIT_CONTEXT (session start). One line, no more:
   - full:
     `echo "reviewed-by=codex verdict=<approve|with-fixes> scope=\"<one line: what was reviewed>\" date=<YYYY-MM-DD>" > /tmp/claude-codex-reviewed-<session_id>`
   - solo:
     `echo "reviewed-by=solo verdict=<approve|with-fixes> scope=\"<one line>\" date=<YYYY-MM-DD>" > /tmp/claude-reviewed-<session_id>`

   If the review verdict is **Blocked**, do NOT write the marker — the gate
   rejects `verdict=blocked` by design. Fix the blocking findings, then
   re-run /kit:review and record the passing verdict.

   A bare `touch` does NOT pass the gate (v4.0). NEVER write this line
   without having actually run the review in this session — the marker is
   an audit record, cross-checkable against the session tool log
   (/tmp/claude-kit-toollog-<session_id>.jsonl). Faking it is the single
   fastest way to corrupt this harness.

   The marker certifies the working-tree state at the moment the turn ends —
   small finding-fixes made between review and turn-end ride along with it.
   If the fix wave after a review is substantial, re-run /kit:review instead
   of riding the marker.

## Reviewer unavailable?

full profile with codex missing / quota exhausted / auth broken: do NOT
silently fall back to a Claude self-review — that breaks the isolation
guarantee. Report the failure (quota / auth / network, plus the fix) and ask
the user: wait, skip, or explicitly accept a temporary solo-style
self-review.
