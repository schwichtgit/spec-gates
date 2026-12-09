#!/bin/bash
set -euo pipefail

# canary.sh behaviour tests: the gate's own proof that it still blocks.
#
# Regression guard for SC-001: the historical no-op-dispatch bug (check-mode
# silently gone, every file "passed") must be caught by the canary suite in
# a single run, naming the gate. Also asserts FR-006: a canary run never
# creates or modifies files in the user's project.
#
# Tool-dependent checks are skipped (not failed) when the tool is absent, so
# the suite stays portable; CI has the tools installed and exercises them.

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=tests/lib/tools.sh
source "$REPO_ROOT/tests/lib/tools.sh"

PASS=0
FAIL=0
SKIP=0
TOTAL=0

WORKDIR="$(mktemp -d 2>/dev/null || mktemp -d -t gates-canary-test)"
trap '[[ -n "${GATES_KEEP_TMP:-}" ]] || { [[ -n "${WORKDIR:-}" && -d "$WORKDIR" ]] && rm -rf "$WORKDIR"; }' EXIT

expect() { # <name> <actual> <wanted>
    TOTAL=$((TOTAL + 1))
    if [[ "$2" == "$3" ]]; then
        echo "PASS: $1"
        PASS=$((PASS + 1))
    else
        echo "FAIL: $1 (got $2, want $3)"
        FAIL=$((FAIL + 1))
    fi
}
skip() { # <name> <why>
    TOTAL=$((TOTAL + 1))
    SKIP=$((SKIP + 1))
    echo "SKIP: $1 ($2)"
}

have_node_linters() { [[ -x "$REPO_ROOT/node_modules/.bin/prettier" ]]; }

# Project a full real-install layout into <dir>: runtime + canary next to it,
# Claude hooks under .claude/hooks/gates/, git pre-commit + commit-msg under
# .specify/gates/hooks/ — exactly where /speckit.gates.init puts them.
# The policy enables only the linters present in this environment so the
# healthy-suite expectation holds everywhere (a policy-enabled-but-missing
# tool is, correctly, a canary failure).
project_fixture() { # <dir>
    local dir="$1"
    mkdir -p "$dir/.specify/gates/lib" "$dir/.specify/gates/hooks" \
        "$dir/.claude/hooks/gates"
    cp "$REPO_ROOT/extension/runtime/verify.sh" \
        "$REPO_ROOT/extension/runtime/doctor.sh" \
        "$REPO_ROOT/extension/runtime/canary.sh" \
        "$REPO_ROOT/extension/runtime/contract.sh" \
        "$REPO_ROOT/extension/runtime/pr-check.sh" "$dir/.specify/gates/"
    cp "$REPO_ROOT/extension/runtime/lib/"*.sh "$dir/.specify/gates/lib/"
    cp "$REPO_ROOT/extension/runtime/hooks/claude/"*.sh "$dir/.claude/hooks/gates/"
    cp "$REPO_ROOT/extension/runtime/hooks/git/pre-commit" \
        "$REPO_ROOT/extension/runtime/hooks/git/commit-msg" \
        "$REPO_ROOT/extension/runtime/hooks/git/stub.sh" "$dir/.specify/gates/hooks/"
    local policy='{"hooks":{"verify-quality":{"orchestrator":"none","severity":"error"}}}'
    if have_node_linters; then
        policy="$(printf '%s' "$policy" | jq -c '.hooks.prettier = {"include":["**/*.md"],"orchestrator":"none","severity":"error"}')"
    fi
    if command -v shellcheck >/dev/null 2>&1; then
        policy="$(printf '%s' "$policy" | jq -c '.hooks.shellcheck = {"include":["**/*.sh"],"orchestrator":"none","severity":"error"}')"
    fi
    printf '%s' "$policy" >"$dir/.specify/gates/policy.json"
    if [[ -d "$REPO_ROOT/node_modules" ]]; then
        ln -sfn "$REPO_ROOT/node_modules" "$dir/node_modules"
    fi
}

# Run the fixture's canary suite and echo its exit code.
canary() { # <dir> [flag...]
    local dir="$1"
    shift
    local rc=0
    CLAUDE_PROJECT_DIR="$dir" bash "$dir/.specify/gates/canary.sh" "$@" \
        >/dev/null 2>&1 || rc=$?
    echo "$rc"
}

FIX="$WORKDIR/fixture"
project_fixture "$FIX"

# --- healthy suite: every canary blocked, exit 0 ---
echo "=== healthy checkout: canaries pass ==="
HOOK_CANARIES=bash,protect,secret,credential,protected,branding
expect "hook canaries ($HOOK_CANARIES) -> exit 0" \
    "$(canary "$FIX" --only "$HOOK_CANARIES")" 0
JSON="$(CLAUDE_PROJECT_DIR="$FIX" bash "$FIX/.specify/gates/canary.sh" --json --only "$HOOK_CANARIES")"
expect "hook canaries: all six ran" \
    "$(printf '%s' "$JSON" | jq -r '.canaries | length')" 6
expect "hook canaries all report status=blocked" \
    "$(printf '%s' "$JSON" | jq -r '[.canaries[].status] | unique | join(",")')" blocked
expect "hook canaries report failed=0" \
    "$(printf '%s' "$JSON" | jq -r '.failed')" 0

# --- an inherited GATES_POLICY_FILE does not empty the sandboxes' policy (#196) ---
printf '%s' '{"hooks":{}}' >"$WORKDIR/min-policy.json"
PF_ONLY="secret,credential,protected,branding"
have_node_linters && PF_ONLY="format,markdown,$PF_ONLY"
expect "GATES_POLICY_FILE: no canary accepted ($PF_ONLY)" \
    "$(GATES_POLICY_FILE="$WORKDIR/min-policy.json" CLAUDE_PROJECT_DIR="$FIX" \
        bash "$FIX/.specify/gates/canary.sh" --json --only "$PF_ONLY" 2>/dev/null \
        | jq -r '[.canaries[] | select(.status != "blocked") | .id] | join(",")')" ""

# --- a job-wide GATES_TIMELINE / GATES_PROGRESS gets no canary lines ---
# spec and project run verify.sh on a planted failure; worktree runs it
# through a commit.
TL_ONLY="spec,project,worktree"
expect "GATES_TIMELINE, GATES_PROGRESS: the canaries still block ($TL_ONLY)" \
    "$(GATES_TIMELINE="$WORKDIR/job-timeline.tsv" GATES_PROGRESS="$WORKDIR/job-progress.txt" CLAUDE_PROJECT_DIR="$FIX" \
        bash "$FIX/.specify/gates/canary.sh" --json --only "$TL_ONLY" 2>/dev/null \
        | jq -r '[.canaries[].status] | join(",")')" "blocked,blocked,blocked"
expect "GATES_TIMELINE, GATES_PROGRESS: no line from a canary's planted failure" \
    "$(cat "$WORKDIR/job-timeline.tsv" "$WORKDIR/job-progress.txt" 2>/dev/null | wc -l | tr -d ' ')" 0

# --- without git the suite cannot run, and says why (#172) ---
NOGIT="$WORKDIR/path-nogit"
mkdir -p "$NOGIT"
for t in bash sh jq cat grep sed awk head tail tr wc dirname basename mktemp rm cp mv ln env sort uniq cut date find mkdir chmod; do
    p="$(gates_test_bin "$t")" && [[ -n "$p" ]] && ln -sf "$p" "$NOGIT/$t"
done
rc=0
OUT="$(PATH="$NOGIT" CLAUDE_PROJECT_DIR="$FIX" bash "$FIX/.specify/gates/canary.sh" 2>&1)" || rc=$?
expect "no git: setup failure exit 2" "$rc" 2
expect "no git: names git" "$(grep -c 'canary: git not found' <<<"$OUT" || true)" 1

# --- full run + FR-006 isolation: nothing in the project tree is touched ---
echo ""
echo "=== full suite + sandbox isolation (FR-006) ==="
find "$FIX" | sort >"$WORKDIR/listing-before"
STAMP="$WORKDIR/stamp"
touch "$STAMP"
sleep 1
if python3 -c 'import json, re' >/dev/null 2>&1; then
    expect "full suite on healthy fixture -> exit 0" "$(canary "$FIX")" 0
else
    # Without python3 the PR hook refuses every PR command (#66), so the
    # prhook canary reports a gap; it must be the only one (#92).
    expect "no python3: the only gap is the PR hook" \
        "$(CLAUDE_PROJECT_DIR="$FIX" bash "$FIX/.specify/gates/canary.sh" --json 2>/dev/null \
            | jq -r '[.canaries[] | select(.status == "accepted") | .id] | join(",")')" prhook
fi
find "$FIX" | sort >"$WORKDIR/listing-after"
expect "no file created or deleted in the project tree" \
    "$(diff "$WORKDIR/listing-before" "$WORKDIR/listing-after" >/dev/null 2>&1 && echo clean || echo dirty)" clean
expect "no file modified in the project tree" \
    "$(find "$FIX" -type f -newer "$STAMP" | wc -l | tr -d ' ')" 0

# --- --only subset ---
echo ""
echo "=== --only subset ==="
SUB="$(CLAUDE_PROJECT_DIR="$FIX" bash "$FIX/.specify/gates/canary.sh" --json --only bash)"
expect "--only bash runs exactly one canary" \
    "$(printf '%s' "$SUB" | jq -r '.canaries | length')" 1
expect "--only bash runs the bash canary" \
    "$(printf '%s' "$SUB" | jq -r '.canaries[0].id')" bash
RC_BOGUS=0
CLAUDE_PROJECT_DIR="$FIX" bash "$FIX/.specify/gates/canary.sh" --only bogus \
    >/dev/null 2>&1 || RC_BOGUS=$?
expect "--only with an unknown id -> exit 1" "$RC_BOGUS" 1

# --- doctor delegation ---
echo ""
echo "=== doctor.sh --canary delegates ==="
RC_DOC=0
CLAUDE_PROJECT_DIR="$FIX" bash "$FIX/.specify/gates/doctor.sh" --canary --only protect \
    >/dev/null 2>&1 || RC_DOC=$?
expect "doctor --canary propagates canary exit 0" "$RC_DOC" 0

# --- SC-001: the historical no-op bug is caught in one run, naming the gate ---
echo ""
echo "=== broken dispatch is caught (SC-001) ==="
if have_node_linters; then
    printf '#!/bin/bash\nexit 0\n' >"$FIX/.specify/gates/lib/formatter-dispatch.sh"
    RC_BROKEN=0
    OUT="$(CLAUDE_PROJECT_DIR="$FIX" bash "$FIX/.specify/gates/canary.sh" --only format 2>&1)" || RC_BROKEN=$?
    expect "no-op dispatch -> suite fails (exit 1)" "$RC_BROKEN" 1
    expect "output names the format canary as ACCEPTED" \
        "$(printf '%s' "$OUT" | grep -c 'format.*ACCEPTED\|ACCEPTED.*format' || true)" 1
    cp "$REPO_ROOT/extension/runtime/lib/formatter-dispatch.sh" "$FIX/.specify/gates/lib/"
    expect "restored dispatch -> suite green again (exit 0)" \
        "$(canary "$FIX" --only format)" 0
else
    skip "broken-dispatch canary checks" "run npm ci to install pinned prettier"
fi

# --- SC-003: the spec canary catches a no-op accept-block runner ---
echo ""
echo "=== spec canary (feature 002, SC-003) ==="
expect "healthy fixture: spec canary blocked (exit 0)" \
    "$(canary "$FIX" --only spec)" 0
SPECJSON="$(CLAUDE_PROJECT_DIR="$FIX" bash "$FIX/.specify/gates/canary.sh" --json --only spec)"
expect "spec canary reports status=blocked" \
    "$(printf '%s' "$SPECJSON" | jq -r '.canaries[0].status')" blocked
expect "doctor --canary --only spec propagates exit 0" \
    "$(rc=0; CLAUDE_PROJECT_DIR="$FIX" bash "$FIX/.specify/gates/doctor.sh" --canary --only spec >/dev/null 2>&1 || rc=$?; echo "$rc")" 0

# Stub the accept-block runner to a no-op: every block "passes", so the
# sandboxed spec gate accepts the failing fixture — the suite must fail
# naming the spec gate (the spec-gate analogue of the no-op-dispatch bug).
printf '\ngates_spec_run_block() { SPEC_BLOCK_DETAIL=""; return 0; }\n' \
    >>"$FIX/.specify/gates/lib/spec-gate.sh"
RC_SPEC=0
OUT_SPEC="$(CLAUDE_PROJECT_DIR="$FIX" bash "$FIX/.specify/gates/canary.sh" --only spec 2>&1)" || RC_SPEC=$?
expect "no-op block runner -> suite fails (exit 1)" "$RC_SPEC" 1
expect "output names the spec canary as ACCEPTED" \
    "$(printf '%s' "$OUT_SPEC" | grep -c 'spec.*ACCEPTED\|ACCEPTED.*spec' || true)" 1
cp "$REPO_ROOT/extension/runtime/lib/spec-gate.sh" "$FIX/.specify/gates/lib/"
expect "restored runner -> spec canary green again (exit 0)" \
    "$(canary "$FIX" --only spec)" 0

# --- #236: the errexit canary catches a runner that judges the last line ---
echo ""
echo "=== errexit canary (#236) ==="
expect "healthy fixture: errexit canary blocked (exit 0)" \
    "$(canary "$FIX" --only errexit)" 0
# Run blocks without errexit and pipefail again: a block that fails on its
# first line and ends on `true` passes, which the canary must report.
sed 's/bash -eo pipefail "/bash "/' \
    "$REPO_ROOT/extension/runtime/lib/spec-gate.sh" >"$FIX/.specify/gates/lib/spec-gate.sh"
expect "the regressed runner was planted" \
    "$(grep -c 'bash -eo pipefail "' "$FIX/.specify/gates/lib/spec-gate.sh" || true)" 0
RC_ERR=0
OUT_ERR="$(CLAUDE_PROJECT_DIR="$FIX" bash "$FIX/.specify/gates/canary.sh" --only spec,errexit 2>&1)" || RC_ERR=$?
expect "last-line-only runner -> suite fails (exit 1)" "$RC_ERR" 1
expect "output names the errexit canary as ACCEPTED" \
    "$(grep -c '^canary: errexit -- ACCEPTED' <<<"$OUT_ERR" || true)" 1
expect "the plain spec canary still blocks" \
    "$(grep -c '^canary: spec -- blocked' <<<"$OUT_ERR" || true)" 1
cp "$REPO_ROOT/extension/runtime/lib/spec-gate.sh" "$FIX/.specify/gates/lib/"
expect "restored runner -> errexit canary green again (exit 0)" \
    "$(canary "$FIX" --only errexit)" 0

# --- SC-002 (003): the contract canary catches a no-op drift check ---
echo ""
echo "=== contract canary (feature 003) ==="
expect "healthy fixture: contract canary blocked (exit 0)" \
    "$(canary "$FIX" --only contract)" 0
CONJSON="$(CLAUDE_PROJECT_DIR="$FIX" bash "$FIX/.specify/gates/canary.sh" --json --only contract)"
expect "contract canary reports status=blocked" \
    "$(printf '%s' "$CONJSON" | jq -r '.canaries[0].status')" blocked

# Stub the invariant check to an unconditional pass: the tampered sandbox
# is accepted, so the suite must fail naming the contract gate.
cat >>"$FIX/.specify/gates/lib/contract.sh" <<'EOF'

gates_contract_check() {
    CONTRACT_STATUS="pass"
    CONTRACT_DETAIL=""
    CONTRACT_DEVIATIONS=""
    CONTRACT_WEAKENED=0
    CONTRACT_CHANGED=0
    CONTRACT_EFFECTIVE_SHA256=""
    CONTRACT_PIN_DIGEST=""
    CONTRACT_SOURCE="stub"
    CONTRACT_VERSION="v0"
    return 0
}
EOF
RC_CON=0
OUT_CON="$(CLAUDE_PROJECT_DIR="$FIX" bash "$FIX/.specify/gates/canary.sh" --only contract 2>&1)" || RC_CON=$?
expect "no-op drift check -> suite fails (exit 1)" "$RC_CON" 1
expect "output names the contract canary as ACCEPTED" \
    "$(printf '%s' "$OUT_CON" | grep -c 'contract.*ACCEPTED\|ACCEPTED.*contract' || true)" 1
cp "$REPO_ROOT/extension/runtime/lib/contract.sh" "$FIX/.specify/gates/lib/"
expect "restored check -> contract canary green again (exit 0)" \
    "$(canary "$FIX" --only contract)" 0

# --- FR-017 (006): the project canary catches a gate that never runs ---
echo ""
echo "=== project canary (feature 006) ==="
expect "healthy fixture: project canary blocked (exit 0)" \
    "$(canary "$FIX" --only project)" 0
PJSON="$(CLAUDE_PROJECT_DIR="$FIX" bash "$FIX/.specify/gates/canary.sh" --json --only project)"
expect "project canary reports status=blocked" \
    "$(printf '%s' "$PJSON" | jq -r '.canaries[0].status')" blocked
expect "an inherited GATES_POLICY_FILE does not empty the agent run" \
    "$(GATES_POLICY_FILE="$WORKDIR/min-policy.json" canary "$FIX" --only project)" 0
# A watchdog that never starts the command passes every project gate:
# the failing gate no longer blocks at ci, an enforcement gap.
cat >>"$FIX/.specify/gates/lib/watch.sh" <<'EOF'

gates_run_watched() { return 0; }
EOF
RC_PRJ=0
OUT_PRJ="$(CLAUDE_PROJECT_DIR="$FIX" bash "$FIX/.specify/gates/canary.sh" --only project 2>&1)" || RC_PRJ=$?
expect "project gates that never run -> suite fails (exit 1)" "$RC_PRJ" 1
expect "output names the project canary as ACCEPTED" \
    "$(grep -c '^canary: project -- ACCEPTED' <<<"$OUT_PRJ" || true)" 1
expect "and reports an enforcement gap" \
    "$(grep -c 'FAILED .* 1 enforcement gap' <<<"$OUT_PRJ" || true)" 1
cp "$REPO_ROOT/extension/runtime/lib/watch.sh" "$FIX/.specify/gates/lib/"
expect "restored watchdog -> project canary green again (exit 0)" \
    "$(canary "$FIX" --only project)" 0
# Declarations ignored: the gate runs (and fails) at agent instead of being
# reported skipped, which the canary must also refuse.
printf '\ngates_declared_skip() { return 1; }\n' >>"$FIX/.specify/gates/lib/policy.sh"
RC_PRJ=0
OUT_PRJ="$(CLAUDE_PROJECT_DIR="$FIX" bash "$FIX/.specify/gates/canary.sh" --only project 2>&1)" || RC_PRJ=$?
expect "declared skips not reported at agent -> suite fails (exit 1)" \
    "$RC_PRJ:$(grep -c "^canary: project -- ACCEPTED.*reported as 'fail" <<<"$OUT_PRJ" || true)" "1:1"
cp "$REPO_ROOT/extension/runtime/lib/policy.sh" "$FIX/.specify/gates/lib/"

# --- FR-010 (007): the covered canary catches covering at ci ---
echo ""
echo "=== covered canary (feature 007) ==="
expect "healthy fixture: covered canary blocked (exit 0)" \
    "$(canary "$FIX" --only covered)" 0
CVJSON="$(CLAUDE_PROJECT_DIR="$FIX" bash "$FIX/.specify/gates/canary.sh" --json --only covered)"
expect "covered canary reports status=blocked" \
    "$(printf '%s' "$CVJSON" | jq -r '.canaries[0].status')" blocked
# A covered decision that also covers at ci: the failing block no longer
# fails the spec gate there. Parity still fails the run (exit 2), so the
# canary must judge the spec gate's own line, not the exit code alone.
# shellcheck disable=SC2016  # the stub's own code
printf '\ngates_spec_cover_boundary() { [[ -n "$(gates_cover_script)" ]]; }\n' \
    >>"$FIX/.specify/gates/lib/spec-gate.sh"
RC_CV=0
OUT_CV="$(CLAUDE_PROJECT_DIR="$FIX" bash "$FIX/.specify/gates/canary.sh" --only covered 2>&1)" || RC_CV=$?
expect "covering at ci -> suite fails (exit 1)" "$RC_CV" 1
expect "output names the covered canary as ACCEPTED at ci" \
    "$(grep -c '^canary: covered -- ACCEPTED.*at ci' <<<"$OUT_CV" || true)" 1
cp "$REPO_ROOT/extension/runtime/lib/spec-gate.sh" "$FIX/.specify/gates/lib/"
# A covered decision that never covers: the git run fails on the block.
printf '\ngates_spec_cover_ask() { return 1; }\n' >>"$FIX/.specify/gates/lib/spec-gate.sh"
RC_CV=0
OUT_CV="$(CLAUDE_PROJECT_DIR="$FIX" bash "$FIX/.specify/gates/canary.sh" --only covered 2>&1)" || RC_CV=$?
expect "covering that never covers -> suite fails naming git" \
    "$RC_CV:$(grep -c '^canary: covered -- ACCEPTED.*at git' <<<"$OUT_CV" || true)" "1:1"
cp "$REPO_ROOT/extension/runtime/lib/spec-gate.sh" "$FIX/.specify/gates/lib/"
expect "restored spec gate -> covered canary green again (exit 0)" \
    "$(canary "$FIX" --only covered)" 0

# --- a file staged in one state and changed in the tree afterwards ---
echo ""
echo "=== staged canary ==="
STJSON="$(CLAUDE_PROJECT_DIR="$FIX" bash "$FIX/.specify/gates/canary.sh" --json --only staged)"
expect "healthy fixture: staged canary blocked" \
    "$(jq -r '"\(.canaries[0].status) \(.failed)"' <<<"$STJSON")" "blocked 0"
# A pre-commit hook without the refusal commits the staged copy: accepted.
STBAD="$WORKDIR/staged-broken"
project_fixture "$STBAD"
# shellcheck disable=SC2016  # the hook's own text, not an expansion
sed 's/PARTIAL="\$(staged_and_unstaged)"/PARTIAL=""/' "$FIX/.specify/gates/hooks/pre-commit" \
    >"$STBAD/.specify/gates/hooks/pre-commit"
RC_ST=0
OUT_ST="$(CLAUDE_PROJECT_DIR="$STBAD" bash "$STBAD/.specify/gates/canary.sh" --only staged 2>&1)" || RC_ST=$?
expect "a hook that lets the staged copy through: staged canary ACCEPTED, exit 1" \
    "$RC_ST:$(grep -c '^canary: staged -- ACCEPTED.*was committed' <<<"$OUT_ST" || true)" "1:1"

# --- git.gate_index: the gate judges the staged tree (#378) ---
echo ""
echo "=== index canary (#378) ==="
if have_node_linters; then
    IXJSON="$(CLAUDE_PROJECT_DIR="$FIX" bash "$FIX/.specify/gates/canary.sh" --json --only index)"
    expect "healthy fixture: index canary blocked" \
        "$(jq -r '"\(.canaries[0].status) \(.failed)"' <<<"$IXJSON")" "blocked 0"
    # A hook that ignores the key keeps the staged-and-unstaged refusal.
    IXBAD="$WORKDIR/index-ignored"
    project_fixture "$IXBAD"
    # shellcheck disable=SC2016  # the hook's own text, not an expansion
    sed 's/git gate_index)" == "true" ]]/git gate_index)" == "never" ]]/' "$FIX/.specify/gates/hooks/pre-commit" \
        >"$IXBAD/.specify/gates/hooks/pre-commit"
    RC_IX=0
    OUT_IX="$(CLAUDE_PROJECT_DIR="$IXBAD" bash "$IXBAD/.specify/gates/canary.sh" --only index 2>&1)" || RC_IX=$?
    expect "a hook that ignores git.gate_index: index canary ACCEPTED, exit 1" \
        "$RC_IX:$(grep -c '^canary: index -- ACCEPTED.*the key is not honoured' <<<"$OUT_IX" || true)" "1:1"
    # A hook that runs the gate on the working tree with the key on.
    # shellcheck disable=SC2016  # the hook's own text, not an expansion
    sed 's#cd "\$GI_TMP/tree" || exit 1#cd "$PROJECT_ROOT" || exit 1#; s#export CLAUDE_PROJECT_DIR="\$GI_TMP/tree"#export CLAUDE_PROJECT_DIR="$PROJECT_ROOT"#' \
        "$FIX/.specify/gates/hooks/pre-commit" >"$IXBAD/.specify/gates/hooks/pre-commit"
    RC_IX=0
    OUT_IX="$(CLAUDE_PROJECT_DIR="$IXBAD" bash "$IXBAD/.specify/gates/canary.sh" --only index 2>&1)" || RC_IX=$?
    expect "a hook that judges the working tree: index canary ACCEPTED, exit 1" \
        "$RC_IX:$(grep -c '^canary: index -- ACCEPTED.*was committed' <<<"$OUT_IX" || true)" "1:1"
else
    echo "SKIP: index canary (npm ci has not run)"
fi

# --- #293: gate commands in a linked worktree build their own repository ---
echo ""
echo "=== worktree canary (#293) ==="
expect "healthy fixture: worktree canary blocked (exit 0)" \
    "$(canary "$FIX" --only worktree)" 0
WTJSON="$(CLAUDE_PROJECT_DIR="$FIX" bash "$FIX/.specify/gates/canary.sh" --json --only worktree)"
expect "worktree canary reports status=blocked" \
    "$(printf '%s' "$WTJSON" | jq -r '.canaries[0].status')" blocked
# Gate commands that keep git's hook variables (0.5.0): the sandbox's
# throwaway repository lands in the canary's own sandbox repository.
printf '\ngates_git_env_clear() { :; }\n' >>"$FIX/.specify/gates/lib/watch.sh"
RC_WT=0
OUT_WT="$(CLAUDE_PROJECT_DIR="$FIX" bash "$FIX/.specify/gates/canary.sh" --only worktree 2>&1)" || RC_WT=$?
expect "inherited hook variables -> suite fails naming core.bare" \
    "$RC_WT:$(grep -c "^canary: worktree -- ACCEPTED.*core.bare to 'true'" <<<"$OUT_WT" || true)" "1:1"
cp "$REPO_ROOT/extension/runtime/lib/watch.sh" "$FIX/.specify/gates/lib/"

# --- #403: the sandboxes ignore the user's global git config ---
echo ""
echo "=== a hostile global git config (#403) ==="
GHOOKS="$WORKDIR/global-hooks"
mkdir -p "$GHOOKS"
printf '#!/bin/sh\n# sentinel global hook\nexit 0\n' >"$GHOOKS/pre-commit"
chmod +x "$GHOOKS/pre-commit"
cp "$GHOOKS/pre-commit" "$WORKDIR/global-pre-commit.orig"
printf '.specify/\n' >"$WORKDIR/global-excludes"
printf '[core]\n\thooksPath = %s\n\texcludesFile = %s\n' "$GHOOKS" "$WORKDIR/global-excludes" \
    >"$WORKDIR/global-gitconfig"
# Every canary that runs at all (the linter canaries skip on a host
# without the linters) is blocked under it.
GCJSON="$(GIT_CONFIG_GLOBAL="$WORKDIR/global-gitconfig" CLAUDE_PROJECT_DIR="$FIX" \
    bash "$FIX/.specify/gates/canary.sh" --json 2>/dev/null || true)"
expect "hostile global config: no canary accepted or failed, all 21 reported" \
    "$(jq -r '"\([.canaries[] | select(.status == "accepted") | .id] | join(",")) \(.failed) \(.canaries | length)"' <<<"$GCJSON" 2>/dev/null)" " 0 21"
expect "hostile global config: every git-boundary canary blocked" \
    "$(jq -r '[.canaries[] | select(.id | IN("secret","credential","protected","branding","pr","contract","worktree","staged")) | .status] | join(",")' <<<"$GCJSON" 2>/dev/null)" \
    "blocked,blocked,blocked,blocked,blocked,blocked,blocked,blocked"
if have_node_linters; then
    expect "hostile global config: index canary blocked" \
        "$(jq -r '.canaries[] | select(.id == "index") | .status' <<<"$GCJSON" 2>/dev/null)" blocked
fi
expect "hostile global config: the global pre-commit hook is untouched" \
    "$(cmp -s "$GHOOKS/pre-commit" "$WORKDIR/global-pre-commit.orig" && echo same || echo changed)" same
# Git reads $XDG_CONFIG_HOME/git/ignore with no config at all.
mkdir -p "$WORKDIR/xdg/git"
printf '.specify/\n' >"$WORKDIR/xdg/git/ignore"
expect "an XDG git/ignore listing .specify/: the commit canaries still block" \
    "$(XDG_CONFIG_HOME="$WORKDIR/xdg" CLAUDE_PROJECT_DIR="$FIX" \
        bash "$FIX/.specify/gates/canary.sh" --json --only worktree,staged 2>/dev/null \
        | jq -r '[.canaries[].status] | join(",")')" "blocked,blocked"
# Without the isolation, a hooks path outside the sandbox is refused
# before anything is installed there.
GCBAD="$WORKDIR/global-config-unisolated"
project_fixture "$GCBAD"
grep -v '^export GIT_CONFIG_GLOBAL=' "$REPO_ROOT/extension/runtime/canary.sh" >"$GCBAD/.specify/gates/canary.sh"
printf '[core]\n\thooksPath = %s\n' "$GHOOKS" >"$WORKDIR/global-gitconfig-hooks"
GCIDS="worktree staged"
# The index canary skips before its hook install without prettier.
have_node_linters && GCIDS="$GCIDS index"
for gcid in $GCIDS; do
    RC_GC=0
    OUT_GC="$(GIT_CONFIG_GLOBAL="$WORKDIR/global-gitconfig-hooks" CLAUDE_PROJECT_DIR="$GCBAD" \
        bash "$GCBAD/.specify/gates/canary.sh" --only "$gcid" 2>&1)" || RC_GC=$?
    expect "unisolated $gcid canary: a global hooks path is refused (exit 2)" \
        "$RC_GC:$(grep -c "sandbox setup failed: $gcid hooks path .* is outside the sandbox" <<<"$OUT_GC" || true)" "2:1"
    expect "unisolated $gcid canary: the global pre-commit hook is untouched" \
        "$(cmp -s "$GHOOKS/pre-commit" "$WORKDIR/global-pre-commit.orig" && echo same || echo changed)" same
done

# --- skipped semantics: absent tool, and the policy-enabled gap rule ---
echo ""
echo "=== skipped vs enforcement-gap semantics ==="
if command -v prettier >/dev/null 2>&1; then
    skip "absent-tool skip checks" "a global prettier is on PATH"
else
    NOPIN="$WORKDIR/no-linters"
    project_fixture "$NOPIN"
    rm -f "$NOPIN/node_modules"
    printf '%s' '{"hooks":{"verify-quality":{"orchestrator":"none","severity":"error"}}}' \
        >"$NOPIN/.specify/gates/policy.json"
    expect "tool absent + not policy-enabled -> skipped, exit 0" \
        "$(canary "$NOPIN" --only format)" 0
    SKIPJSON="$(CLAUDE_PROJECT_DIR="$NOPIN" bash "$NOPIN/.specify/gates/canary.sh" --json --only format)"
    expect "skip is reported as status=skipped" \
        "$(printf '%s' "$SKIPJSON" | jq -r '.canaries[0].status')" skipped
    printf '%s' '{"hooks":{"prettier":{"include":["**/*.md"],"orchestrator":"none","severity":"error"},"verify-quality":{"orchestrator":"none","severity":"error"}}}' \
        >"$NOPIN/.specify/gates/policy.json"
    expect "tool absent but policy-enabled -> enforcement gap, exit 1" \
        "$(canary "$NOPIN" --only format)" 1
    # The gap names the install step when package.json lists the tool (a
    # new clone or linked worktree without node_modules), and none otherwise.
    expect "no package.json: the gap names no install step" \
        "$(CLAUDE_PROJECT_DIR="$NOPIN" bash "$NOPIN/.specify/gates/canary.sh" --json --only format 2>/dev/null \
            | jq -r '.canaries[0].outcome' | grep -c 'install it' || true)" 0
    printf '{ "devDependencies": { "prettier": "3.0.0" } }\n' >"$NOPIN/package.json"
    expect "package.json lists the tool: the gap names npm ci" \
        "$(CLAUDE_PROJECT_DIR="$NOPIN" bash "$NOPIN/.specify/gates/canary.sh" --json --only format 2>/dev/null \
            | jq -r '.canaries[0].outcome' | grep -c 'not installed — enforcement gap (format gate); install it in this checkout: npm ci$' || true)" 1
    rm -f "$NOPIN/package.json"
fi

# markdownlint had no canary, so a CI job that installed no linters stayed
# green under a policy enabling it (#138).
echo ""
echo "=== markdown canary (#138) ==="
if command -v markdownlint-cli2 >/dev/null 2>&1; then
    skip "markdownlint gap checks" "a global markdownlint-cli2 is on PATH"
else
    NOML="$WORKDIR/no-markdownlint"
    project_fixture "$NOML"
    rm -f "$NOML/node_modules"
    printf '%s' '{"hooks":{"verify-quality":{"orchestrator":"none","severity":"error"}}}' \
        >"$NOML/.specify/gates/policy.json"
    expect "markdownlint absent + not policy-enabled -> skipped, exit 0" \
        "$(canary "$NOML" --only markdown)" 0
    printf '%s' '{"hooks":{"markdownlint":{"include":["**/*.md"],"orchestrator":"none","severity":"error"},"verify-quality":{"orchestrator":"none","severity":"error"}}}' \
        >"$NOML/.specify/gates/policy.json"
    expect "markdownlint absent but policy-enabled -> enforcement gap, exit 1" \
        "$(canary "$NOML" --only markdown)" 1
    expect "the gap names markdownlint" \
        "$(CLAUDE_PROJECT_DIR="$NOML" bash "$NOML/.specify/gates/canary.sh" --json --only markdown \
            | jq -r '.canaries[0].outcome' | grep -c 'markdownlint-cli2 is policy-enabled but not installed' || true)" 1
fi
if have_node_linters; then
    expect "markdownlint installed: markdown canary blocked (exit 0)" \
        "$(canary "$FIX" --only markdown)" 0
    printf '#!/bin/bash\nexit 0\n' >"$FIX/.specify/gates/lib/formatter-dispatch.sh"
    expect "no-op dispatch -> markdown canary fails (exit 1)" \
        "$(canary "$FIX" --only markdown)" 1
    cp "$REPO_ROOT/extension/runtime/lib/formatter-dispatch.sh" "$FIX/.specify/gates/lib/"
else
    skip "markdown canary blocking checks" "run npm ci to install pinned markdownlint-cli2"
fi

# Degraded hosts (#122): a canary that cannot run for a missing tool names
# that tool. PATH is a shim dir holding every tool the suite uses, minus
# the ones under test.
echo ""
echo "=== missing tools are named (#122) ==="
shim_path() { # <dir> <excluded-tool>...
    local dir="$1" t x skip_t
    shift
    mkdir -p "$dir"
    for t in bash sh cat grep sed awk head tail tr wc cut sort uniq env mkdir cp mv rm ln \
        mktemp dirname basename date find chmod touch printf git jq cmp python3 perl \
        sha256sum shasum; do
        skip_t=0
        for x in "$@"; do [[ "$t" == "$x" ]] && skip_t=1; done
        [[ "$skip_t" -eq 1 ]] && continue
        _tb="$(gates_test_bin "$t")" && [[ -n "$_tb" ]] && ln -sf "$_tb" "$dir/$t"
    done
    return 0
}
shim_path "$WORKDIR/path-nopy" python3
PRJSON="$(PATH="$WORKDIR/path-nopy" CLAUDE_PROJECT_DIR="$FIX" bash "$FIX/.specify/gates/canary.sh" --json --only prhook 2>/dev/null || true)"
expect "no python3: the prhook canary fails" \
    "$(jq -r '.failed' <<<"$PRJSON")" 1
expect "no python3: the prhook outcome names python3" \
    "$(jq -r '.canaries[0].outcome' <<<"$PRJSON" | grep -c 'python3 with the json module is not installed' || true)" 1
shim_path "$WORKDIR/path-nosha" sha256sum shasum
RC_NOSHA=0
OUT_NOSHA="$(PATH="$WORKDIR/path-nosha" CLAUDE_PROJECT_DIR="$FIX" bash "$FIX/.specify/gates/canary.sh" --only contract 2>&1)" || RC_NOSHA=$?
expect "no SHA-256 tool: the contract canary fails (exit 1, not a setup error)" "$RC_NOSHA" 1
expect "no SHA-256 tool: the outcome names sha256sum and shasum" \
    "$(grep -c 'neither sha256sum nor shasum is installed' <<<"$OUT_NOSHA" || true)" 1

echo ""
echo "$PASS passed, $FAIL failed, $SKIP skipped ($TOTAL total)"
[[ "$FAIL" -gt 0 ]] && exit 1
exit 0
