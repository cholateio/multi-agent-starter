#!/usr/bin/env bash
#
# gate-lib.sh — what "the unreviewed batch" is, shared by the Stop gates
# (sourced by verify-final-review.sh and verify-gate.sh; never run).
#
# One definition on purpose: the verify gate's "small change, do not nag"
# rule must agree with the review gate's small-allow threshold to the line.
# Inputs the caller sets before batch_measure: SCAN_FAILED, CERT_TREE,
# CURRENT_TREE, PROTECTED_LIST (output of kit_toml_protected), SENSITIVE_HIT=0.
# working_tree_hash() is kept in sync with the copies in session-start.sh and
# classify-task.sh, and with cli/verify.py (tests/unit/test_verify.py binds
# the Python one).

# Content-addressed snapshot of the working tree (tracked + untracked,
# .gitignore honored). Prints a tree sha, or nothing on failure.
# (Kept in sync with the copy in session-start.sh.)
working_tree_hash() {
    local idx tree
    idx=$(mktemp "${TMPDIR:-/tmp}/claude-kit-idx.XXXXXX" 2>/dev/null) || return 0
    rm -f "$idx"
    # Seed from HEAD so tracked-but-gitignored files stay tracked in the
    # throwaway index — from an empty index `git add -A` would treat them
    # as untracked and skip them, blinding the hash to their edits.
    if git rev-parse --verify HEAD >/dev/null 2>&1; then
        GIT_INDEX_FILE="$idx" git read-tree HEAD 2>/dev/null
    fi
    GIT_INDEX_FILE="$idx" git add -A 2>/dev/null \
        && tree=$(GIT_INDEX_FILE="$idx" git write-tree 2>/dev/null) \
        && printf '%s\n' "$tree"
    rm -f "$idx" "$idx.lock"
    return 0
}

# --- compute: business / sensitive classification --------------------------
# Sensitive stems stay size-blind. No right boundary on purpose: "auth"
# catches authentication/authorize (and false-positives like authors.py —
# acceptable, it errs toward review). "oauth"/"sso" listed explicitly:
# the left-delimiter requirement means "auth" does NOT match inside
# "oauth.py" (codex review finding, 2026-07-10).
# v5: kit.toml is size-blind sensitive too — loosening [protected] or
# [privacy] allow_literals needs a review or the USER's word (kit-evolution:
# protection lists may only tighten). 5.1.1: the root REVIEW.md too — it is the
# reviewer's rubric, and a change may not loosen its own judge unreviewed.
SENSITIVE_PATH_REGEX='(^|[/_.-])(auth|oauth|sso|login|password|payment|billing|migrat|security|secret|crypto)|(^|/)kit\.toml$|^REVIEW\.md$'

# matches_protected <path>: 0 if the path hits a kit.toml [protected] glob
# (same semantics as protect-paths.sh: `*` crosses `/`, trailing slash means
# the subtree). No list means "no protected paths" (normal), not a scan
# failure. A malformed array fails open here exactly as in protect-paths —
# but editing kit.toml is itself a sensitive-path change (regex above), so
# breaking the list to dodge the floor still lands in front of a review.
matches_protected() {
    local pat
    [[ -n "$PROTECTED_LIST" ]] || return 1
    while IFS= read -r pat; do
        [[ -z "$pat" ]] && continue
        [[ "$pat" == */ ]] && pat="${pat}*"
        # shellcheck disable=SC2053  # unquoted RHS is the point: glob match
        [[ "$1" == $pat ]] && return 0
    done <<< "$PROTECTED_LIST"
    return 1
}

# The sensitive scan runs BEFORE the extension filter and over the full
# changed set: a migrations/001.sql batch has no "business" extension yet is
# exactly what the migration floor exists for (codex finding 2026-08-02,
# test g12). SENSITIVE_HIT gates skip/defer/small-allow.
BUSINESS_LOGIC_REGEX='\.(py|ts|tsx|js|jsx|go|rs|rb|java|kt|swift|cs|php|ex|exs|clj|scala|cpp|c|h|hpp|sh)$'
SKIP_REGEX='(^|/)(\.claude/|node_modules/|dist/|build/|\.next/|target/|\.git/|vendor/|__pycache__/)'

SMALL_MAX_LINES=150
SMALL_MAX_FILES=8
# Test files count toward NEITHER cap (verification, not business logic);
# sensitive-NAMED test files stay size-blind because the sensitive check
# runs first. Suffix-style names recognized only where that convention holds.
TEST_PATH_REGEX='(^|/)(tests?|__tests__|__mocks__|spec)/|(^|/)(test|spec)_[^/]*$|_(test|spec)\.[^/.]+$|\.(test|spec)\.[^/.]+$|(^|/)conftest\.py$|(Test|Tests|Spec)\.(java|kt|kts|scala|cs|swift)$'

# batch_measure: cumulative certified-tree -> current-tree numstat, business
# non-test lines/files. Sets BATCH_TOTAL/BATCH_FILES/BATCH_MEASURABLE and can
# raise SENSITIVE_HIT (batch may contain paths outside CHANGED_FILES after
# reverts). Any scan failure => not measurable (fail closed for small-allow,
# defer and model-skip alike).
BATCH_TOTAL=0
BATCH_FILES=0
BATCH_MEASURABLE=1
batch_measure() {
    local numstat add del path
    if [[ "$SCAN_FAILED" -eq 1 || -z "$CERT_TREE" || -z "$CURRENT_TREE" ]] \
       || ! git rev-parse --verify --quiet "${CERT_TREE}^{tree}" >/dev/null 2>&1; then
        BATCH_MEASURABLE=0
        return 0
    fi
    # --no-renames keeps a rename deterministic: full delete + full add
    # (a renamed file counts big and gets reviewed — conservative).
    numstat=$(git diff --no-renames --numstat "$CERT_TREE" "$CURRENT_TREE" 2>/dev/null) \
        || { BATCH_MEASURABLE=0; return 0; }
    while IFS=$'\t' read -r add del path; do
        [[ -z "$path" ]] && continue
        path="${path#\"}"; path="${path%\"}"
        echo "$path" | grep -qE "$SKIP_REGEX" && continue
        if echo "$path" | grep -qiE "$SENSITIVE_PATH_REGEX" || matches_protected "$path"; then
            SENSITIVE_HIT=1
        fi
        echo "$path" | grep -qE "$BUSINESS_LOGIC_REGEX" || continue
        [[ "$add" == "-" || "$del" == "-" ]] && { BATCH_MEASURABLE=0; continue; }
        echo "$path" | grep -qE "$TEST_PATH_REGEX" && continue
        BATCH_TOTAL=$((BATCH_TOTAL + add + del))
        BATCH_FILES=$((BATCH_FILES + 1))
    done <<< "$numstat"
}
