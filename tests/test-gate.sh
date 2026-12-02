#!/bin/bash
set -euo pipefail

# verify.sh gate-behaviour tests: the orchestrator dispatch itself.
#
# Regression guard for three bugs found while wiring the boundaries:
#   - the default `none` orchestrator was a silent no-op (formatter-dispatch
#     had no --check CLI), so every file "passed";
#   - the `custom` orchestrator read the wrong policy field and never ran;
#   - an empty gate set crashed verify.sh under bash 3.2.
#
# Tool-dependent checks are skipped (not failed) when the tool is absent, so
# the suite stays portable; CI has the tools installed and exercises them.

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"

PASS=0
FAIL=0
SKIP=0
TOTAL=0

WORKDIR="$(mktemp -d 2>/dev/null || mktemp -d -t gates-gate)"
trap '[[ -n "${GATES_KEEP_TMP:-}" ]] || { [[ -n "${WORKDIR:-}" && -d "$WORKDIR" ]] && rm -rf "$WORKDIR"; }' EXIT

# Project the runtime into <dir> with a caller-supplied policy body. Also link
# the repo's pinned node_modules so the gate resolves the same prettier /
# markdownlint-cli2 the product uses (the check-mode never auto-downloads).
project() { # <dir> <policy-json>
    local dir="$1" policy="$2"
    mkdir -p "$dir/.specify/gates/lib"
    cp "$REPO_ROOT/extension/runtime/verify.sh" "$dir/.specify/gates/"
    cp "$REPO_ROOT/extension/runtime/lib/"*.sh "$dir/.specify/gates/lib/"
    printf '%s' "$policy" >"$dir/.specify/gates/policy.json"
    if [[ -d "$REPO_ROOT/node_modules" ]]; then
        ln -sfn "$REPO_ROOT/node_modules" "$dir/node_modules"
    fi
}

# True if the pinned node linters are installed (npm ci has run).
have_node_linters() { [[ -x "$REPO_ROOT/node_modules/.bin/prettier" ]]; }

# Run verify.sh in <dir> and echo its exit code.
gate() { # <dir> [flag...]
    local dir="$1"
    shift
    local rc=0
    CLAUDE_PROJECT_DIR="$dir" bash "$dir/.specify/gates/verify.sh" \
        --boundary ci "$@" >/dev/null 2>&1 || rc=$?
    echo "$rc"
}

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

NONE_PRETTIER='{ "hooks": { "prettier": { "include": ["**/*.md"], "orchestrator": "none", "severity": "error" }, "verify-quality": { "orchestrator": "none", "severity": "error" } } }'
NONE_SHELL='{ "hooks": { "shellcheck": { "include": ["**/*.sh"], "orchestrator": "none", "severity": "error" }, "verify-quality": { "orchestrator": "none", "severity": "error" } } }'

# --- default (none) orchestrator: prettier actually checks ---
echo "=== none orchestrator enforces prettier ==="
if have_node_linters; then
    D="$WORKDIR/pretty"
    project "$D" "$NONE_PRETTIER"
    printf '#Bad md\n\n\n- x\n' >"$D/README.md"
    expect "badly-formatted md -> gate fails (exit 2)" "$(gate "$D")" 2
    printf '# Title\n\nBody text.\n' >"$D/README.md"
    expect "prettier-clean md -> gate passes (exit 0)" "$(gate "$D")" 0
else
    skip "prettier none-orchestrator checks" "run npm ci to install pinned prettier"
fi

# --- default (none) orchestrator: shellcheck actually checks ---
echo ""
echo "=== none orchestrator enforces shellcheck ==="
if command -v shellcheck >/dev/null 2>&1; then
    D="$WORKDIR/shell"
    project "$D" "$NONE_SHELL"
    # bad.sh must contain a literal unquoted $HOME (an SC2086 finding) so the
    # gate flags it; the single quotes below are intentional, not a mistake.
    # shellcheck disable=SC2016
    printf '#!/bin/bash\nrm -rf $HOME/x\n' >"$D/bad.sh"
    expect "shellcheck finding -> gate fails (exit 2)" "$(gate "$D")" 2
    rm -f "$D/bad.sh"
    printf '#!/bin/bash\necho "ok"\n' >"$D/good.sh"
    expect "clean shell -> gate passes (exit 0)" "$(gate "$D")" 0
else
    skip "shellcheck none-orchestrator checks" "shellcheck not installed"
fi

# --- files git ignores are not linted (#126) ---
# husky v9 generates .husky/_/husky.sh (no shebang, SC2148) and gitignores
# it; CI never sees it, so the local gate must not lint it either. A tracked
# file stays in scope even when an ignore pattern matches it.
echo ""
echo "=== untracked files git ignores are skipped ==="
if command -v shellcheck >/dev/null 2>&1; then
    D="$WORKDIR/ignored"
    project "$D" "$NONE_SHELL"
    git -C "$D" init -q
    mkdir -p "$D/.husky/_"
    printf '*\n' >"$D/.husky/_/.gitignore"
    printf 'echo generated\n' >"$D/.husky/_/husky.sh"
    expect "gitignored generated shell -> gate passes" "$(gate "$D")" 0
    printf 'gen/\n' >"$D/.gitignore"
    mkdir -p "$D/gen"
    printf 'echo tracked\n' >"$D/gen/tracked.sh"
    git -C "$D" add -f gen/tracked.sh
    expect "tracked file under an ignore pattern -> still checked (exit 2)" "$(gate "$D")" 2
else
    skip "gitignored-file checks" "shellcheck not installed"
fi
# prettier reads .gitignore itself and skips a named file it lists, so the
# same tracked-file rule needs --ignore-path (#199); .prettierignore holds.
if have_node_linters; then
    D="$WORKDIR/ignored-md"
    project "$D" "$NONE_PRETTIER"
    git -C "$D" init -q
    printf '*.md\n' >"$D/.gitignore"
    printf '#Bad md\n\n\n- x\n' >"$D/README.md"
    git -C "$D" add -f README.md
    expect "tracked md listed in .gitignore -> prettier still checks it (exit 2)" "$(gate "$D")" 2
    printf 'README.md\n' >"$D/.prettierignore"
    expect "tracked md listed in .prettierignore -> prettier skips it" "$(gate "$D")" 0
else
    skip "prettier tracked-but-gitignored check" "run npm ci to install pinned prettier"
fi

# --- candidate collection starts no process per file (#169) ---
# A jq and a git shim count their invocations while check mode walks a tree
# twice: once small, once with ten times the files (matching, gitignored, and
# matching no include glob). The counts must not grow with the tree. A
# stubbed linter keeps the test independent of installed tools; the meta
# line shows the candidate count is still exact.
echo ""
echo "=== candidate collection does not scale processes with files ==="
SHIM="$WORKDIR/shim"
mkdir -p "$SHIM"
for t in jq git; do
    printf '#!/bin/sh\necho %s >>"%s/calls"\nexec "%s" "$@"\n' \
        "$t" "$SHIM" "$(command -v "$t")" >"$SHIM/$t"
    chmod +x "$SHIM/$t"
done
printf '#!/bin/sh\nexit 0\n' >"$SHIM/shellcheck"
chmod +x "$SHIM/shellcheck"
D="$WORKDIR/scan"
project "$D" '{ "hooks": { "shellcheck": { "include": ["**/*.sh"], "exclude": ["vendor/**", ".specify/**"], "orchestrator": "none", "severity": "error" }, "verify-quality": { "orchestrator": "none", "severity": "error" } } }'
git -C "$D" init -q
printf 'build/\n' >"$D/.gitignore"
# Out of scope as before: a tracked file under dist/ (the find walk pruned
# it) and a symlink (find -type f skipped it).
mkdir -p "$D/dist"
: >"$D/dist/d.sh"
ln -s src/s1.sh "$D/link.sh"
git -C "$D" add dist/d.sh link.sh
# In scope as before: a file in a nested repository, which git lists only
# as a directory entry.
mkdir -p "$D/nested"
git -C "$D/nested" init -q
: >"$D/nested/n.sh"
# <count>: grow the tree to <count> files of each kind, print
# "<jq calls> <git calls> <candidates>" for one check-mode run.
scan_calls() {
    local n="$1" i meta
    mkdir -p "$D/src" "$D/build" "$D/notes" "$D/vendor"
    for ((i = 1; i <= n; i++)); do
        : >"$D/src/s$i.sh"
        : >"$D/build/b$i.sh"
        : >"$D/notes/n$i.txt"
    done
    : >"$D/vendor/v.sh"
    : >"$SHIM/calls"
    meta="$(PATH="$SHIM:$PATH" bash "$D/.specify/gates/lib/formatter-dispatch.sh" --check \
        --tool shellcheck --project-root "$D" 2>&1 >/dev/null)"
    printf '%s %s %s\n' "$(grep -c '^jq$' "$SHIM/calls")" \
        "$(grep -c '^git$' "$SHIM/calls")" \
        "$(sed -n 's/.*candidates=\([0-9]*\).*/\1/p' <<<"$meta")"
}
read -r JQ_S GIT_S CAND_S <<<"$(scan_calls 20)"
read -r JQ_L GIT_L CAND_L <<<"$(scan_calls 200)"
expect "jq calls do not grow with the tree ($JQ_S vs $JQ_L)" "$JQ_L" "$JQ_S"
expect "git calls do not grow with the tree ($GIT_S vs $GIT_L)" "$GIT_L" "$GIT_S"
expect "small tree: only matching, unignored, unexcluded files" "$CAND_S" 21
expect "large tree: only matching, unignored, unexcluded files" "$CAND_L" 201

# --- exclude globs are honored ---
echo ""
echo "=== exclude globs are honored ==="
if have_node_linters; then
    D="$WORKDIR/excl"
    project "$D" '{ "hooks": { "prettier": { "include": ["**/*.md"], "exclude": ["vendor/**"], "orchestrator": "none", "severity": "error" }, "verify-quality": { "orchestrator": "none", "severity": "error" } } }'
    mkdir -p "$D/vendor"
    printf '#bad\n\n\n- x\n' >"$D/vendor/junk.md"
    expect "bad file under excluded path -> gate passes" "$(gate "$D")" 0
else
    skip "exclude-glob check" "run npm ci to install pinned prettier"
fi

# --- markdownlint excludes hold even when a config file declares globs ---
# markdownlint-cli2 UNIONS a config's "globs" with explicit file args; the
# gate must pass --no-globs so policy file selection stays authoritative.
echo ""
echo "=== markdownlint config globs do not bypass policy excludes ==="
if have_node_linters; then
    D="$WORKDIR/mdglobs"
    project "$D" '{ "hooks": { "markdownlint": { "include": ["docs/**"], "exclude": ["machinery/**"], "orchestrator": "none", "severity": "error" }, "verify-quality": { "orchestrator": "none", "severity": "error" } } }'
    printf '{ "globs": ["**/*.md"] }\n' >"$D/.markdownlint-cli2.jsonc"
    mkdir -p "$D/docs" "$D/machinery"
    printf '# Title\n\nClean body.\n' >"$D/docs/ok.md"
    printf '#bad heading\n#another\n' >"$D/machinery/vendor.md"
    expect "excluded bad md ignored despite config globs" "$(gate "$D")" 0
    printf '#bad heading\n#another\n' >"$D/docs/bad.md"
    expect "included bad md still caught" "$(gate "$D")" 2
else
    skip "markdownlint config-glob check" "run npm ci to install pinned linters"
fi

# --- custom orchestrator reads custom_command and maps exit codes ---
echo ""
echo "=== custom orchestrator ==="
DP="$WORKDIR/custom-pass"
project "$DP" '{ "hooks": { "verify-quality": { "orchestrator": "custom", "severity": "error", "custom_command": "true" } } }'
expect "custom true -> pass (exit 0)" "$(gate "$DP")" 0
DF="$WORKDIR/custom-fail"
project "$DF" '{ "hooks": { "verify-quality": { "orchestrator": "custom", "severity": "error", "custom_command": "false" } } }'
expect "custom false -> fail (exit 2)" "$(gate "$DF")" 2
# The custom command runs from the project root, wherever verify.sh was
# started (#276).
DCW="$WORKDIR/custom-root"
project "$DCW" '{ "hooks": { "verify-quality": { "orchestrator": "custom", "severity": "error", "custom_command": "test -f marker" } } }'
: >"$DCW/marker"
mkdir -p "$DCW/sub/dir"
rc=0
(cd "$DCW/sub/dir" && CLAUDE_PROJECT_DIR="$DCW" bash "$DCW/.specify/gates/verify.sh" --boundary ci >/dev/null 2>&1) || rc=$?
expect "custom command started from a subdirectory runs from the root (#276)" "$rc" 0

# --- the failing-gate summary names the failure (#262) ---
# The detail is the output's last 2000 bytes; the summary used to be the
# first line of that window, a line near the cut.
echo ""
echo "=== failing-gate summary line ==="
DS="$WORKDIR/summary"
project "$DS" '{ "hooks": { "verify-quality": { "orchestrator": "custom", "severity": "error", "custom_command": "sh ./step.sh" } } }'
i=0
while [[ $i -lt 100 ]]; do
    echo "noise line $i padding padding padding"
    i=$((i + 1))
done >"$DS/noise.txt"
{
    echo '#!/bin/sh'
    echo 'cat noise.txt'
    echo 'echo "LAST-LINE-262 the real error"'
    echo 'echo ""'
    echo 'exit 1'
} >"$DS/step.sh"
summary_line() { # <dir>: the report line of the custom gate
    (cd "$1" && CLAUDE_PROJECT_DIR="$1" bash "$1/.specify/gates/verify.sh" --boundary ci 2>&1) \
        | grep '^  \[fail\] custom' || true
}
expect "output over 2000 bytes: the summary is its first and last non-empty line" \
    "$(summary_line "$DS")" "  [fail] custom -- noise line 0 padding padding padding | LAST-LINE-262 the real error"
{
    echo '#!/bin/sh'
    echo 'echo "##gates-fail## FIRST-MARK-262"'
    echo 'echo "##gates-fail## PICKED-MARK-262 lint found 3 errors"'
    echo 'cat noise.txt'
    echo 'echo "  ##gates-fail## TAIL-MARK-262 visible"'
    echo 'echo "trailing line"'
    echo 'exit 1'
} >"$DS/step.sh"
expect "a ##gates-fail## line wins over the last line (the last one wins)" \
    "$(summary_line "$DS")" "  [fail] custom -- TAIL-MARK-262 visible"
SJ="$(cd "$DS" && CLAUDE_PROJECT_DIR="$DS" bash "$DS/.specify/gates/verify.sh" --boundary ci --json 2>/dev/null || true)"
SJD="$(jq -r '.gates[] | select(.name == "custom") | .detail' <<<"$SJ")"
expect "--json detail keeps the marked text" \
    "$(grep -c 'TAIL-MARK-262 visible' <<<"$SJD")" 1
expect "--json detail carries no ##gates-fail## marker" \
    "$(grep -c 'gates-fail##' <<<"$SJD" || true)" 0
expect "text report carries no ##gates-fail## marker" \
    "$(cd "$DS" && CLAUDE_PROJECT_DIR="$DS" bash "$DS/.specify/gates/verify.sh" --boundary ci 2>&1 | grep -c 'gates-fail##' || true)" 0

# --- a failed gate keeps its output (#309) ---
echo ""
echo "=== failed gate output: file, ci tail, GATES_VERBOSE ==="
DO="$WORKDIR/keep-output"
project "$DO" '{ "hooks": { "verify-quality": { "orchestrator": "custom", "severity": "error", "custom_command": "sh ./check.sh",
    "gates": { "pg": { "command": "echo pg-first-309; echo pg-last-309; exit 1" } } } } }'
{
    echo '#!/bin/sh'
    echo 'echo "lint: TOML parse error at line 1, column 4 in pyproject.toml"'
    echo 'echo "##gates-fail## MARKED-309 only here"'
    # shellcheck disable=SC2016 # the script's own variables
    echo 'i=1; while [ $i -le 50 ]; do echo "noise line $i"; i=$((i + 1)); done'
    echo 'echo "task: [check:tools] missing"'
    echo 'exit 1'
} >"$DO/check.sh"
DOF="$DO/.specify/gates/output/custom.log"
rc=0
# Off a forge (no GITHUB_ACTIONS, no GITLAB_CI), as on a plain CI runner.
OUT="$(cd "$DO" && env -u GITHUB_ACTIONS -u GITLAB_CI CLAUDE_PROJECT_DIR="$DO" \
    bash "$DO/.specify/gates/verify.sh" --boundary ci 2>/dev/null)" || rc=$?
expect "ci: the run fails (exit 2)" "$rc" 2
expect "the report names the kept file after the summary" \
    "$(grep -A1 '^  \[fail\] custom -- ' <<<"$OUT" | sed -n 2p)" "    output: .specify/gates/output/custom.log"
expect "the kept file holds the whole output, markers stripped" \
    "$(grep -c 'lint: TOML parse error at line 1' "$DOF" 2>/dev/null)|$(grep -c 'MARKED-309 only here' "$DOF" 2>/dev/null)|$(grep -c 'gates-fail##' "$DOF" 2>/dev/null || true)|$(grep -c '' "$DOF" 2>/dev/null)" "1|1|0|53"
expect "ci: the report prints the last 40 lines of the output" \
    "$(grep -c '^    | ' <<<"$OUT")|$(grep -c '^    | noise line 12$' <<<"$OUT")|$(grep -c '^    | noise line 11$' <<<"$OUT" || true)|$(grep -c '^    | task: \[check:tools\] missing$' <<<"$OUT")" "42|1|0|1"
expect "a project gate keeps its output too" \
    "$(cat "$DO/.specify/gates/output/pg.log" 2>/dev/null | paste -sd ' ' -)|$(grep -c '^    output: .specify/gates/output/pg.log$' <<<"$OUT")" "pg-first-309 pg-last-309|1"
expect "the output directory ignores itself" "$(cat "$DO/.specify/gates/output/.gitignore" 2>/dev/null)" "*"
# On a forge the whole output goes to the job log, folded, where the forge
# masks secrets; every line indented, so none can act as a workflow command.
OUT="$(cd "$DO" && env -u GITLAB_CI GITHUB_ACTIONS=true CLAUDE_PROJECT_DIR="$DO" \
    bash "$DO/.specify/gates/verify.sh" --boundary ci 2>/dev/null || true)"
expect "GitHub: the whole output in a collapsed group" \
    "$(grep -c '^::group::custom: full output$' <<<"$OUT")|$(grep -c '^::endgroup::$' <<<"$OUT")|$(sed -n '/^::group::custom/,/^::endgroup::/p' <<<"$OUT" | grep -c '^    | ')|$(grep -c '^    | noise line 1$' <<<"$OUT")" "1|2|53|1"
expect "GitHub: no output line starts a workflow command" "$(grep -c '^::' <<<"$OUT")" 4
OUT="$(cd "$DO" && env -u GITHUB_ACTIONS GITLAB_CI=true CLAUDE_PROJECT_DIR="$DO" \
    bash "$DO/.specify/gates/verify.sh" --boundary ci 2>/dev/null || true)"
expect "GitLab: the whole output in a collapsed section" \
    "$(grep -c 'section_start:[0-9]*:gates_custom\[collapsed=true\]' <<<"$OUT")|$(grep -c 'section_end:[0-9]*:gates_custom' <<<"$OUT")|$(grep -c '^    | noise line 1$' <<<"$OUT")" "1|1|1"
# Output that looks like it holds a secret is not kept at ci and not
# printed: a file is never masked, and the scan is the same as pre-commit's.
DSX="$WORKDIR/secret-output"
project "$DSX" '{ "hooks": { "verify-quality": { "orchestrator": "custom", "severity": "error", "custom_command": "sh ./leak.sh" } } }'
# shellcheck disable=SC2016 # the script's own expansion builds the token
printf '#!/bin/sh\necho "calling the API"\nprintf "auth: ghp_%%s\\n" "$(printf %%036d 7)"\nexit 1\n' >"$DSX/leak.sh"
for forge in GITHUB_ACTIONS GITLAB_CI none; do
    rc=0
    if [[ "$forge" == none ]]; then
        OUT="$(cd "$DSX" && env -u GITHUB_ACTIONS -u GITLAB_CI CLAUDE_PROJECT_DIR="$DSX" bash "$DSX/.specify/gates/verify.sh" --boundary ci 2>&1)" || rc=$?
    else
        OUT="$(cd "$DSX" && env -u GITHUB_ACTIONS -u GITLAB_CI "$forge=true" CLAUDE_PROJECT_DIR="$DSX" bash "$DSX/.specify/gates/verify.sh" --boundary ci 2>&1)" || rc=$?
    fi
    expect "ci ($forge): output with a secret is withheld, named by its rule" \
        "$rc|$(grep -c '^  \[fail\] custom -- output withheld: it looks like it holds a secret (GitHub token pattern); run the step locally to see it$' <<<"$OUT")" "2|1"
    expect "ci ($forge): the secret is printed nowhere and no file is kept" \
        "$(grep -c 'ghp_' <<<"$OUT" || true)|$(grep -c 'calling the API' <<<"$OUT" || true)|$(find "$DSX/.specify/gates/output" -name '*.log' 2>/dev/null | grep -c . || true)" "0|0|0"
done
OUT="$(cd "$DSX" && CLAUDE_PROJECT_DIR="$DSX" bash "$DSX/.specify/gates/verify.sh" --boundary agent 2>/dev/null || true)"
expect "agent: the local file is kept for the developer" \
    "$(grep -c '^    output: .specify/gates/output/custom.log$' <<<"$OUT")|$(grep -c 'ghp_' "$DSX/.specify/gates/output/custom.log" 2>/dev/null)" "1|1"
expect "the attestation carries no tool output" \
    "$(grep -c 'noise line\|pg-first-309' "$DO/.specify/gates/attestations.jsonl" || true)" 0
OUT="$(cd "$DO" && CLAUDE_PROJECT_DIR="$DO" bash "$DO/.specify/gates/verify.sh" --boundary agent 2>/dev/null || true)"
expect "agent: the file is named, the tail is not printed" \
    "$(grep -c '^    output: .specify/gates/output/custom.log$' <<<"$OUT")|$(grep -c '^    | ' <<<"$OUT" || true)" "1|0"
OUT="$(cd "$DO" && CLAUDE_PROJECT_DIR="$DO" bash "$DO/.specify/gates/verify.sh" --boundary ci --json 2>/dev/null || true)"
expect "--json: stdout stays one JSON object" "$(jq -r '.failed' <<<"$OUT" 2>/dev/null)" 2
# GATES_VERBOSE=1 streams the output to stderr, for the custom command
# and a (watched) project gate; stdout and the outcome do not change.
rc=0
VERR="$(cd "$DO" && GATES_VERBOSE=1 CLAUDE_PROJECT_DIR="$DO" bash "$DO/.specify/gates/verify.sh" --boundary agent 2>&1 >/dev/null)" || rc=$?
expect "GATES_VERBOSE=1: the outcome is unchanged (exit 2)" "$rc" 2
expect "GATES_VERBOSE=1: both gates' output reaches stderr" \
    "$(grep -c '^noise line 37$' <<<"$VERR")|$(grep -c '^pg-last-309$' <<<"$VERR")|$(grep -c '^gates: output of custom' <<<"$VERR")" "1|1|1"
expect "GATES_VERBOSE=1: the kept files are written too" \
    "$(grep -c '' "$DOF" 2>/dev/null)|$(grep -c '' "$DO/.specify/gates/output/pg.log" 2>/dev/null)" "53|2"
expect "without GATES_VERBOSE no gate output reaches stderr" \
    "$(cd "$DO" && CLAUDE_PROJECT_DIR="$DO" bash "$DO/.specify/gates/verify.sh" --boundary agent 2>&1 >/dev/null | grep -c 'noise line\|pg-last-309' || true)" 0
# --dry-run keeps the files.
(cd "$DO" && CLAUDE_PROJECT_DIR="$DO" bash "$DO/.specify/gates/verify.sh" --boundary ci --dry-run >/dev/null 2>&1) || true
expect "--dry-run leaves the kept files alone" "$(test -f "$DOF" && echo kept)" kept
# A gate's file is replaced or removed only when that gate runs: an agent
# run that skips pg by declaration keeps pg's file from the ci run, while
# custom, which it ran and which still fails, replaces its own.
project "$DO" '{ "hooks": { "verify-quality": { "orchestrator": "custom", "severity": "error", "custom_command": "sh ./check.sh",
    "gates": { "pg": { "command": "echo pg-first-309; echo pg-last-309; exit 1", "skip_at": ["agent"] } } } } }'
(cd "$DO" && CLAUDE_PROJECT_DIR="$DO" bash "$DO/.specify/gates/verify.sh" --boundary ci >/dev/null 2>&1) || true
(cd "$DO" && CLAUDE_PROJECT_DIR="$DO" bash "$DO/.specify/gates/verify.sh" --boundary agent >/dev/null 2>&1) || true
expect "an agent run keeps the file of a gate it skipped by declaration" \
    "$(cat "$DO/.specify/gates/output/pg.log" 2>/dev/null | paste -sd ' ' -)|$(grep -c '' "$DOF" 2>/dev/null)" "pg-first-309 pg-last-309|53"
# A green run of the same gates removes their files.
project "$DO" '{ "hooks": { "verify-quality": { "orchestrator": "custom", "severity": "error", "custom_command": "true",
    "gates": { "pg": { "command": "true" } } } } }'
rc=0
(cd "$DO" && CLAUDE_PROJECT_DIR="$DO" bash "$DO/.specify/gates/verify.sh" --boundary ci >/dev/null 2>&1) || rc=$?
expect "a green run removes the files of the gates it ran" \
    "$rc|$(find "$DO/.specify/gates/output" -name '*.log' 2>/dev/null | grep -c . || true)" "0|0"

# A file linter's output opens with banners and ends with a footer
# (prettier's "Run Prettier with --write", shellcheck's wiki links), so
# its summary is the first finding, marked by the dispatch.
# <tool> <policy> <ext> <bad-content>: 150 bad files, so the output
# outgrows the 2000-byte detail window.
linter_summary() {
    local d="$WORKDIR/sum-$1" i=100 v
    project "$d" "$2"
    while [[ $i -lt 250 ]]; do
        printf '%b' "$4" >"$d/bad$i.$3"
        i=$((i + 1))
    done
    v="$d/.specify/gates/verify.sh"
    expect "$1: the output fills the detail window" \
        "$(CI=true CLAUDE_PROJECT_DIR="$d" bash "$v" --boundary ci --json 2>/dev/null \
            | jq -r --arg t "$1" '.gates[] | select(.name == $t) | .detail | length > 1900')" true
    # CI=true as in every GitHub Actions job: prettier then colors its
    # "[warn]" lines even without a terminal.
    S="$(CI=true CLAUDE_PROJECT_DIR="$d" bash "$v" --boundary ci 2>&1 | grep "^  \[fail\] $1 -- " || true)"
    [[ -n "${GATES_TEST_VERBOSE:-}" ]] && echo "  $1 summary: $S"
    return 0
}
if command -v shellcheck >/dev/null 2>&1; then
    # shellcheck disable=SC2016  # the bad file's literal $HOME
    linter_summary shellcheck "$NONE_SHELL" sh '#!/bin/bash\nrm -rf $HOME/x\n'
    expect "shellcheck: the summary names the first finding, not the footer" \
        "$(grep -cE '^  \[fail\] shellcheck -- bad[0-9]+\.sh line 2: SC2086 \(info\): ' <<<"$S")" 1
    # Its mark joins two of its lines, so no line holds it verbatim; the
    # detail still names the file once (#279).
    sc1="$WORKDIR/once-shellcheck"
    project "$sc1" "$NONE_SHELL"
    # shellcheck disable=SC2016  # the bad file's literal $HOME
    printf '#!/bin/bash\nrm -rf $HOME/x\n' >"$sc1/once-bad.sh"
    expect "shellcheck: the --json detail names the failing file once" \
        "$(CLAUDE_PROJECT_DIR="$sc1" bash "$sc1/.specify/gates/verify.sh" --boundary ci --json 2>/dev/null \
            | jq -r '.gates[] | select(.name == "shellcheck") | .detail' | grep -c 'once-bad\.sh' || true)" 1
else
    skip "shellcheck summary" "shellcheck not installed"
fi
if have_node_linters; then
    linter_summary prettier "$NONE_PRETTIER" md '#Bad md\n\n\n- x\n'
    expect "prettier: the summary names an unformatted file, not the footer" \
        "$(grep -cE '^  \[fail\] prettier -- \[warn\] bad[0-9]+\.md$' <<<"$S")" 1
    linter_summary markdownlint '{ "hooks": { "markdownlint": { "include": ["**/*.md"], "orchestrator": "none", "severity": "error" }, "verify-quality": { "orchestrator": "none", "severity": "error" } } }' md '#Bad md\n'
    expect "markdownlint: the summary names the first finding, not the banner" \
        "$(grep -cE '^  \[fail\] markdownlint -- bad[0-9]+\.md:1(:1)? error MD' <<<"$S")" 1
    # The dispatch's marker repeats a finding the output already holds, so
    # the detail must not name the file a second time (#279).
    # <tool> <bad-content> <needle>: one file with one finding, whose line
    # <needle> matches; markdownlint's banner names its files too.
    named_once() {
        local d="$WORKDIR/once-$1" txt json det
        project "$d" "{ \"hooks\": { \"$1\": { \"include\": [\"**/*.md\"], \"orchestrator\": \"none\", \"severity\": \"error\" }, \"verify-quality\": { \"orchestrator\": \"none\", \"severity\": \"error\" } } }"
        printf '%b' "$2" >"$d/once-bad.md"
        txt="$(CLAUDE_PROJECT_DIR="$d" bash "$d/.specify/gates/verify.sh" --boundary ci 2>&1 || true)"
        json="$(CLAUDE_PROJECT_DIR="$d" bash "$d/.specify/gates/verify.sh" --boundary ci --json 2>/dev/null || true)"
        det="$(jq -r --arg t "$1" '.gates[] | select(.name == $t) | .detail' <<<"$json")"
        # The kept output's tail (#309, indented) quotes the tool itself.
        expect "$1: the text report names the failing file once" \
            "$(grep -v '^    ' <<<"$txt" | grep -c 'once-bad\.md' || true)" 1
        expect "$1: the --json detail names the finding once" \
            "$(grep -cE "$3" <<<"$det" || true)" 1
    }
    named_once prettier '# Title\n\n- x\n-   y\n' 'once-bad\.md'
    named_once markdownlint '# Title\n\n#Bad\n' '^once-bad\.md:3(:1)? error MD018'
else
    skip "prettier and markdownlint summaries" "run npm ci to install pinned linters"
fi

# --- one gate run per working tree (#263) ---
# A second run used to see the first one's writes and fail on them. The
# holder's custom step blocks until the test creates "release", so the
# timing does not depend on machine load.
echo ""
echo "=== gate lock ==="
DL="$WORKDIR/lock"
project "$DL" "{ \"hooks\": { \"verify-quality\": { \"orchestrator\": \"custom\", \"severity\": \"error\", \"custom_command\": \"sh $DL/hold.sh\" } } }"
# shellcheck disable=SC2016  # script text, expanded when it runs
{
    echo '#!/bin/sh'
    echo "d='$DL'"
    echo ': >"$d/started"'
    # Gives up after two minutes or once the work dir is gone, so a
    # failed test cannot leave it running.
    echo 'n=0'
    echo 'while [ ! -f "$d/release" ] && [ -d "$d" ] && [ $n -lt 1200 ]; do sleep 0.1; n=$((n + 1)); done'
    echo 'exit "${HOLD_RC:-0}"'
} >"$DL/hold.sh"
LOCK="$DL/.specify/gates/.lock"
wait_for() { # <seconds> <test-args...>: poll until the test holds
    local n=0 limit=$(($1 * 10))
    shift
    while ! test "$@"; do
        [[ $n -ge $limit ]] && return 1
        sleep 0.1
        n=$((n + 1))
    done
}
vrun() { # <boundary> [arg...]: verify.sh in the lock fixture
    local b="$1"
    shift
    CLAUDE_PROJECT_DIR="$DL" bash "$DL/.specify/gates/verify.sh" --boundary "$b" "$@"
}
start_holder() { # <boundary>: sets HOLDER, returns once its step runs
    rm -f "$DL/started" "$DL/release"
    # Not through vrun: $! must be verify.sh's own pid.
    CLAUDE_PROJECT_DIR="$DL" bash "$DL/.specify/gates/verify.sh" --boundary "$1" \
        >"$WORKDIR/holder.out" 2>&1 &
    HOLDER=$!
    wait_for 60 -f "$DL/started" || echo "FAIL: the holder's step never started"
}

start_holder git
expect "the holder owns the lock (pid and boundary)" \
    "$(head -n 2 "$LOCK/owner" 2>/dev/null | paste -sd ' ' -)" "$HOLDER git"
rc=0
out="$(vrun agent 2>&1)" || rc=$?
expect "agent boundary under a held lock: exit 0" "$rc" 0
expect "agent boundary: skips naming the holder" \
    "$(grep -c "gates: skipped: the gate run of pid $HOLDER (git) is in progress" <<<"$out")" 1
expect "agent boundary: no gate ran" "$(grep -c '^gates: boundary=' <<<"$out" || true)" 0
out="$(vrun agent --json 2>/dev/null)" || true
expect "agent boundary --json: one skipped object" \
    "$(jq -r '"\(.result) \(.boundary)"' <<<"$out" 2>/dev/null)" "skipped agent"
rc=0
out="$(vrun git --dry-run 2>&1)" || rc=$?
expect "--dry-run takes no lock and does not wait" \
    "$rc:$(grep -c 'waiting for' <<<"$out" || true)" "0:0"
rc=0
out="$(GATES_LOCK_WAIT_S=1 vrun ci 2>&1)" || rc=$?
expect "ci boundary: gives up after GATES_LOCK_WAIT_S (exit 1)" "$rc" 1
expect "ci boundary: the refusal names the holder" \
    "$(grep -c "the gate run of pid $HOLDER (git) still holds" <<<"$out")" 1
GATES_LOCK_WAIT_S=120 CLAUDE_PROJECT_DIR="$DL" bash "$DL/.specify/gates/verify.sh" \
    --boundary git >"$WORKDIR/waiter.out" 2>&1 &
WAITER=$!
wait_for 60 -s "$WORKDIR/waiter.out" || true
sleep 3 # a few polls, each of which could repeat the message
expect "git boundary: says once whom it waits for" \
    "$(grep -c "^gates: waiting for the gate run of pid $HOLDER (git)$" "$WORKDIR/waiter.out")" 1
: >"$DL/release"
rc=0
wait "$HOLDER" || rc=$?
expect "the holder passes" "$rc" 0
rc=0
wait "$WAITER" || rc=$?
expect "git boundary: runs once the holder ends, and passes" "$rc" 0
expect "the waiter ran its gates" "$(grep -c '^  \[pass\] custom' "$WORKDIR/waiter.out")" 1
expect "the lock is gone after both runs" "$([[ -e "$LOCK" ]] && echo held || echo free)" free

rc=0
HOLD_RC=1 vrun git >/dev/null 2>&1 || rc=$?
expect "a failing run exits 2" "$rc" 2
expect "the lock is gone after a failing run" "$([[ -e "$LOCK" ]] && echo held || echo free)" free

start_holder git
kill -TERM "$HOLDER"
# The shell runs the trap once the foreground step ends, as after Ctrl-C.
: >"$DL/release"
rc=0
wait "$HOLDER" || rc=$?
expect "an interrupted run exits 143" "$rc" 143
expect "the lock is gone after an interrupted run" "$([[ -e "$LOCK" ]] && echo held || echo free)" free

# A run whose lock another run took over (it judged this one stale) must
# leave the new holder's lock in place when it exits.
sleep 120 &
OTHER=$!
start_holder git
printf '%s\nci\n\n' "$OTHER" >"$LOCK/owner"
: >"$DL/release"
wait "$HOLDER" || true
expect "a run leaves a lock it no longer owns in place" \
    "$(head -n 1 "$LOCK/owner" 2>/dev/null || echo none)" "$OTHER"
kill "$OTHER" 2>/dev/null || true
wait "$OTHER" 2>/dev/null || true
rm -rf "$LOCK"

sh -c 'exit 0' &
DEAD=$!
wait "$DEAD" || true
mkdir -p "$LOCK"
printf '%s\nci\n\n' "$DEAD" >"$LOCK/owner"
rc=0
out="$(GATES_LOCK_WAIT_S=5 vrun git 2>&1)" || rc=$?
expect "a stale lock is taken over: the run passes" "$rc" 0
expect "the takeover is noted" \
    "$(grep -c "taking over the stale gate lock of pid $DEAD (ci)" <<<"$out")" 1
expect "the lock is gone after the run that took it over" \
    "$([[ -e "$LOCK" ]] && echo held || echo free)" free

# A run started from inside the holder (an accept block, verify.sh --walk
# from a gate command) must not wait on its own parent.
DN="$WORKDIR/lock-nested"
project "$DN" "{ \"hooks\": { \"verify-quality\": { \"orchestrator\": \"custom\", \"severity\": \"error\", \"custom_command\": \"sh $DN/nest.sh\" } } }"
{
    echo '#!/bin/sh'
    echo "CLAUDE_PROJECT_DIR='$DN' bash '$DN/.specify/gates/verify.sh' --walk --boundary git"
} >"$DN/nest.sh"
rc=0
out="$(GATES_LOCK_WAIT_S=2 CLAUDE_PROJECT_DIR="$DN" bash "$DN/.specify/gates/verify.sh" --boundary git 2>&1)" || rc=$?
expect "a nested run does not wait on its parent's lock" \
    "$rc:$(grep -c 'waiting for' <<<"$out" || true)" "0:0"
expect "the nested run leaves the parent's lock to the parent" \
    "$([[ -e "$DN/.specify/gates/.lock" ]] && echo held || echo free)" free

# A full run from a gate command on the same project would run that gate
# again without end; it is refused (exit 1), so the gate fails within
# seconds. A gate may still run verify.sh on another project.
echo ""
echo "=== a gate command running the full suite ==="
DR="$WORKDIR/recurse"
DR2="$WORKDIR/recurse-other"
REC_MSG="verify.sh called from inside a gate of the same project; a gate command must not run the full gate suite (use verify.sh --walk for the built-in walk)"
# The run is watched (lib/watch.sh, 60 s, process group stopped): without
# the refusal it would recurse until stopped, so the case fails instead
# of hanging the suite.
recurse_run() { # <policy-json> [root]: sets REC_RC, REC_OUT and REC_S (seconds)
    local t0 root="${2:-$DR}"
    project "$DR" "$1"
    t0="$(date +%s)"
    REC_RC=0
    (
        # shellcheck source=../extension/runtime/lib/watch.sh disable=SC1091
        source "$REPO_ROOT/extension/runtime/lib/watch.sh"
        GATES_LOCK_WAIT_S=3 CLAUDE_PROJECT_DIR="$root" gates_run_watched 60 "$WORKDIR/recurse.out" \
            bash "$root/.specify/gates/verify.sh" --boundary git
    ) || REC_RC=$?
    REC_OUT="$(cat "$WORKDIR/recurse.out")"
    REC_S=$(($(date +%s) - t0))
}
recurse_run "{ \"hooks\": { \"verify-quality\": { \"orchestrator\": \"custom\", \"severity\": \"error\",
    \"custom_command\": \"CLAUDE_PROJECT_DIR='$DR' bash '$DR/.specify/gates/verify.sh' --boundary git\" } } }"
expect "custom calling the full suite: refused, the gate fails (exit 2)" \
    "$REC_RC|$(grep -c "^  \[fail\] custom -- gates: $REC_MSG" <<<"$REC_OUT" || true)" "2|1"
expect "custom calling the full suite: the run ends within 20 s" "$([[ $REC_S -le 20 ]] && echo yes || echo "no (${REC_S}s)")" yes
# The outer run names the project through a symlink, the inner one by its
# real path: the same directory, so it is refused too.
ln -sfn "$DR" "$WORKDIR/recurse-link"
recurse_run "{ \"hooks\": { \"verify-quality\": { \"orchestrator\": \"none\", \"severity\": \"error\",
    \"gates\": { \"again\": { \"command\": \"CLAUDE_PROJECT_DIR='$DR' bash '$DR/.specify/gates/verify.sh' --boundary ci\", \"timeout_s\": 5 } } } } }" \
    "$WORKDIR/recurse-link"
expect "a project gate calling the full suite: refused, the gate fails (exit 2)" \
    "$REC_RC|$(grep -c "^  \[fail\] again -- gates: $REC_MSG" <<<"$REC_OUT" || true)" "2|1"
expect "a project gate calling the full suite: the run ends within 20 s" "$([[ $REC_S -le 20 ]] && echo yes || echo "no (${REC_S}s)")" yes
project "$DR2" '{ "hooks": { "verify-quality": { "orchestrator": "none", "severity": "error" } } }'
recurse_run "{ \"hooks\": { \"verify-quality\": { \"orchestrator\": \"none\", \"severity\": \"error\",
    \"gates\": { \"other\": { \"command\": \"CLAUDE_PROJECT_DIR='$DR2' bash '$DR2/.specify/gates/verify.sh' --boundary ci\", \"timeout_s\": 60 } } } } }"
expect "a gate running verify.sh on another project passes" \
    "$(grep -c '^  \[pass\] other$' <<<"$REC_OUT" || true)" 1

# The agent-boundary skip names what it defers (FR-019, constitution
# Principle III). A fake holder: a live process written into the owner file.
DLD="$WORKDIR/lock-deferred"
sleep 120 &
FAKE=$!
deferred_run() { # <policy-json> [--json]: the agent run's stderr (or stdout with --json)
    rm -rf "$DLD"
    project "$DLD" "$1"
    mkdir -p "$DLD/.specify/gates/.lock"
    printf '%s\ngit\n\n' "$FAKE" >"$DLD/.specify/gates/.lock/owner"
    if [[ "${2:-}" == "--json" ]]; then
        CLAUDE_PROJECT_DIR="$DLD" bash "$DLD/.specify/gates/verify.sh" --boundary agent --json 2>/dev/null || true
    else
        { CLAUDE_PROJECT_DIR="$DLD" bash "$DLD/.specify/gates/verify.sh" --boundary agent >/dev/null; } 2>&1 || true
    fi
}
DPOL='{ "hooks": { "prettier": { "include": ["**/*.md"], "severity": "error" },
    "shellcheck": { "include": ["**/*.sh"], "severity": "error" },
    "verify-quality": { "orchestrator": "none", "severity": "error",
        "gates": { "lint": { "command": "true" }, "build": { "command": "true", "skip_at": ["agent"] },
                   "pkg": { "command": "true", "skip_at": ["git"] } } } } }'
expect "the deferral names the gates it does not run, and the declared skips" \
    "$(deferred_run "$DPOL")" \
    "gates: skipped: the gate run of pid $FAKE (git) is in progress; deferred: prettier, shellcheck, lint, pkg, spec, parity; skipped by declaration at agent: build"
expect "--json: deferred and declared_skip, the reason unchanged" \
    "$(deferred_run "$DPOL" --json | jq -c '[.result, .reason, .deferred, .declared_skip]')" \
    "[\"skipped\",\"skipped: the gate run of pid $FAKE (git) is in progress\",[\"prettier\",\"shellcheck\",\"lint\",\"pkg\",\"spec\",\"parity\"],[\"build\"]]"
TPOL='{ "hooks": { "verify-quality": { "orchestrator": "task", "severity": "error" } },
    "spec": { "enabled": false }, "attestation": { "parity": "off" } }'
expect "task orchestrator, spec and parity off: only the task steps" \
    "$(deferred_run "$TPOL")" \
    "gates: skipped: the gate run of pid $FAKE (git) is in progress; deferred: task-lint, task-test"
expect "--json: no declared_skip without declared skips" \
    "$(deferred_run "$TPOL" --json | jq -c '[.deferred, has("declared_skip")]')" '[["task-lint","task-test"],false]'
expect "a policy that extends a baseline defers the contract gate first" \
    "$(deferred_run '{ "extends": { "source": "x", "version": "v1" },
        "hooks": { "verify-quality": { "orchestrator": "custom", "severity": "error", "custom_command": "true" } } }' --json \
        | jq -c '.deferred')" '["contract","custom","spec","parity"]'
kill "$FAKE" 2>/dev/null || true
wait "$FAKE" 2>/dev/null || true

# --- empty gate set does not crash under bash 3.2, and --json is well-formed ---
echo ""
echo "=== empty gate set (bash 3.2 regression) ==="
DE="$WORKDIR/empty"
project "$DE" '{ "hooks": { "verify-quality": { "orchestrator": "none", "severity": "error" } } }'
expect "no enabled tools -> clean exit 0" "$(gate "$DE")" 0
if command -v jq >/dev/null 2>&1; then
    JSON="$(CLAUDE_PROJECT_DIR="$DE" bash "$DE/.specify/gates/verify.sh" --boundary ci --json)"
    OK="$(printf '%s' "$JSON" | jq -e '.gates | type == "array"' >/dev/null 2>&1 && echo yes || echo no)"
    expect "--json emits a well-formed gates array" "$OK" yes
else
    skip "--json shape" "jq not installed"
fi

# --- an invalid policy runs no gate (#124) ---
# The policy reader is fail-open, so before the fix a malformed or
# schema-invalid policy dropped the tool gates and the run passed.
echo ""
echo "=== invalid policy is refused before any gate ==="
# <name> <policy-json> <needle>: verify.sh exits 1, names the error, writes
# no attestation.
refused() {
    local d="$WORKDIR/inv-$1" out rc=0
    project "$d" "$2"
    out="$(CLAUDE_PROJECT_DIR="$d" bash "$d/.specify/gates/verify.sh" --boundary git 2>&1)" || rc=$?
    expect "$1: exit 1" "$rc" 1
    expect "$1: names the error" "$(grep -qF -- "$3" <<<"$out" && echo yes || echo no)" yes
    expect "$1: says no gate ran" "$(grep -qF 'no gate ran' <<<"$out" && echo yes || echo no)" yes
    expect "$1: no attestation" "$([[ -e "$d/.specify/gates/attestations.jsonl" ]] && echo yes || echo no)" no
}
VQ='"verify-quality": { "orchestrator": "none", "severity": "error" }'
refused malformed '{"version":' 'is not valid JSON'
refused empty-object '{}' 'top-level "hooks" object'
refused severity-case '{ "hooks": { "prettier": { "include": ["**/*.md"], "severity": "Error" } } }' 'invalid severity "Error"'
refused spec-severity "{ \"hooks\": { $VQ }, \"spec\": { \"severity\": \"eror\" } }" 'spec: invalid severity "eror"'
refused spec-timeout "{ \"hooks\": { $VQ }, \"spec\": { \"timeout_s\": \"abc\" } }" 'spec: timeout_s must be an integer >= 1'
refused spec-timeout-neg "{ \"hooks\": { $VQ }, \"spec\": { \"timeout_s\": -1 } }" 'spec: timeout_s must be an integer >= 1'
refused spec-snapshot-exclude "{ \"hooks\": { $VQ }, \"spec\": { \"snapshot_exclude\": \"cache/**\" } }" 'spec: snapshot_exclude must be an array of strings'
refused max-records-zero "{ \"hooks\": { $VQ }, \"attestation\": { \"max_records\": 0 } }" 'attestation: max_records must be an integer >= 1'
refused max-records-str "{ \"hooks\": { $VQ }, \"attestation\": { \"max_records\": \"abc\" } }" 'attestation: max_records must be an integer >= 1'
refused hook-not-object '{ "hooks": { "prettier": "on" } }' 'prettier: must be an object'

# In a contract repo the enforced file is policy.effective.json: that is
# the one validated.
D="$WORKDIR/inv-effective"
project "$D" "{ \"extends\": { \"source\": \"x\", \"version\": \"v1\" }, \"hooks\": { $VQ } }"
printf '{}' >"$D/.specify/gates/policy.effective.json"
rc=0
OUT="$(CLAUDE_PROJECT_DIR="$D" bash "$D/.specify/gates/verify.sh" --boundary ci 2>&1)" || rc=$?
expect "invalid effective policy: exit 1" "$rc" 1
expect "invalid effective policy: names policy.effective.json" \
    "$(grep -qF 'policy.effective.json must be an object' <<<"$OUT" && echo yes || echo no)" yes

# --- argument errors are usage errors, not raw bash errors (#124) ---
echo ""
echo "=== verify.sh argument handling ==="
# <name> <needle> <arg...>: exit 1 with the message and the usage line.
usage_err() {
    local name="$1" needle="$2" out rc=0
    shift 2
    out="$(CLAUDE_PROJECT_DIR="$DE" bash "$DE/.specify/gates/verify.sh" "$@" 2>&1)" || rc=$?
    expect "$name: exit 1" "$rc" 1
    expect "$name: message" "$(grep -qF -- "$needle" <<<"$out" && echo yes || echo no)" yes
    expect "$name: usage line" "$(grep -qF 'usage: verify.sh --boundary agent|git|ci' <<<"$out" && echo yes || echo no)" yes
}
usage_err "--boundary foo" 'invalid value: foo (allowed: agent, git, ci)' --boundary foo
usage_err "--boundary without a value" '--boundary needs a value' --boundary
usage_err "--boundary followed by a flag" '--boundary needs a value' --boundary --json
usage_err "a repeated --boundary" '--boundary given more than once' --boundary ci --boundary agent
usage_err "--accept without a value" '--accept needs a feature name or all' --boundary ci --accept
usage_err "--accept with an empty value" '--accept needs a feature name or all' --boundary ci --accept ""
ATT_BEFORE="$(cat "$DE/.specify/gates/attestations.jsonl" 2>/dev/null | wc -l | tr -d ' ')"
# No --boundary warns and runs as 0.3.6 did (#216): every gate, boundary
# "unspecified", the gates' exit code; stdout stays one JSON object.
rc=0
NB_OUT="$(CLAUDE_PROJECT_DIR="$DE" bash "$DE/.specify/gates/verify.sh" --json 2>"$WORKDIR/nb.err")" || rc=$?
expect "no --boundary: runs the gates (exit 0)" "$rc" 0
expect "no --boundary: stdout is one JSON object" \
    "$(printf '%s\n' "$NB_OUT" | wc -l | tr -d ' '):$(jq -e . <<<"$NB_OUT" >/dev/null 2>&1 && echo json)" "1:json"
expect "no --boundary: result object says unspecified, with gates" \
    "$(jq -r '"\(.boundary) \(has("result")) \(.gates | length > 0)"' <<<"$NB_OUT")" "unspecified false true"
expect "no --boundary: one stderr deprecation warning naming the fix" \
    "$(grep -c 'without --boundary is deprecated.*Pass --boundary agent|git|ci' "$WORKDIR/nb.err")" 1
expect "no --boundary: no usage line" "$(grep -c 'usage: verify.sh' "$WORKDIR/nb.err")" 0
expect "no --boundary: the attestation records unspecified" \
    "$(($(wc -l <"$DE/.specify/gates/attestations.jsonl" | tr -d ' ') - ATT_BEFORE)):$(tail -n 1 "$DE/.specify/gates/attestations.jsonl" | jq -r .boundary)" "1:unspecified"
rc=0
NB_TEXT="$(CLAUDE_PROJECT_DIR="$DE" bash "$DE/.specify/gates/verify.sh" 2>&1)" || rc=$?
expect "no arguments: runs the gates (exit 0)" "$rc" 0
expect "no arguments: text report says boundary=unspecified" \
    "$(grep -c '^gates: boundary=unspecified ' <<<"$NB_TEXT")" 1
# A failing gate still fails the unspecified run.
rc=0
CLAUDE_PROJECT_DIR="$DF" bash "$DF/.specify/gates/verify.sh" >/dev/null 2>&1 || rc=$?
expect "no --boundary: a failing gate exits 2" "$rc" 2
for b in agent git ci; do
    expect "--boundary $b accepted" "$(CLAUDE_PROJECT_DIR="$DE" bash "$DE/.specify/gates/verify.sh" --boundary "$b" >/dev/null 2>&1 && echo 0 || echo $?)" 0
done
# Without git the spec gate cannot prove an accept block left the tree
# alone, so verify.sh refuses like it does without jq (#121): exit 1, the
# "could not run" code the Stop hook lets through.
echo ""
echo "=== missing git (#121) ==="
NOGIT="$WORKDIR/path-nogit"
mkdir -p "$NOGIT"
for t in bash sh jq cat grep sed awk head tail tr wc dirname basename mktemp rm cp env sort uniq cut date find; do
    command -v "$t" >/dev/null 2>&1 && ln -sf "$(command -v "$t")" "$NOGIT/$t"
done
rc=0
out="$(CLAUDE_PROJECT_DIR="$DE" PATH="$NOGIT" bash "$DE/.specify/gates/verify.sh" --boundary ci 2>&1)" || rc=$?
expect "no git -> verify.sh exits 1" "$rc" 1
expect "no git -> the refusal names git" "$(grep -c 'git not found' <<<"$out")" 1

# --- --json refusals print one JSON object (#172) ---
# A workflow step parsing --json output must get an object even when no
# gate ran; the stderr message and exit 1 stay.
echo ""
echo "=== --json refusals ==="
# <name> <needle-in-reason> <env-and-args...>: stdout is one refusal object.
json_refused() {
    local name="$1" needle="$2" out err rc=0
    shift 2
    out="$(env "$@" 2>"$WORKDIR/json-err")" || rc=$?
    err="$(cat "$WORKDIR/json-err")"
    expect "$name: exit 1" "$rc" 1
    expect "$name: one line on stdout" "$(grep -c '' <<<"$out")" 1
    expect "$name: result refused" "$(jq -r '.result' <<<"$out" 2>/dev/null)" refused
    expect "$name: reason names the cause" \
        "$(jq -r '.reason' <<<"$out" 2>/dev/null | grep -qF -- "$needle" && echo yes || echo no)" yes
    expect "$name: stderr keeps the message" "$(grep -qF -- "$needle" <<<"$err" && echo yes || echo no)" yes
}
V="$DE/.specify/gates/verify.sh"
json_refused "bad --boundary" 'invalid value: foo' CLAUDE_PROJECT_DIR="$DE" bash "$V" --boundary foo --json
json_refused "--json before a bad --boundary" 'invalid value: foo' CLAUDE_PROJECT_DIR="$DE" bash "$V" --json --boundary foo
json_refused "unknown argument" 'unknown argument: --nope' CLAUDE_PROJECT_DIR="$DE" bash "$V" --json --nope
json_refused "no git" 'git not found' CLAUDE_PROJECT_DIR="$DE" PATH="$NOGIT" bash "$V" --boundary ci --json
NOJQ="$WORKDIR/path-nojq"
mkdir -p "$NOJQ"
for t in bash sh git cat grep sed awk head tail tr wc dirname basename mktemp rm cp env sort uniq cut date find; do
    command -v "$t" >/dev/null 2>&1 && ln -sf "$(command -v "$t")" "$NOJQ/$t"
done
json_refused "no jq" 'jq not found' CLAUDE_PROJECT_DIR="$DE" PATH="$NOJQ" bash "$V" --boundary ci --json
json_refused "no policy" 'no policy at' CLAUDE_PROJECT_DIR="$WORKDIR/no-such-project" bash "$V" --boundary ci --json
json_refused "invalid policy" 'invalid policy, no gate ran' \
    CLAUDE_PROJECT_DIR="$WORKDIR/inv-malformed" bash "$WORKDIR/inv-malformed/.specify/gates/verify.sh" --boundary git --json
expect "invalid policy: the refusal carries the boundary" \
    "$(CLAUDE_PROJECT_DIR="$WORKDIR/inv-malformed" bash "$WORKDIR/inv-malformed/.specify/gates/verify.sh" --boundary git --json 2>/dev/null | jq -r '.boundary')" git
expect "a quote in the reason stays valid JSON" \
    "$(CLAUDE_PROJECT_DIR="$DE" bash "$V" --json --boundary 'a"b' 2>/dev/null | jq -r '.reason' | grep -c 'a"b')" 1

# --- project gates (feature 006): hooks.verify-quality.gates ---
echo ""
echo "=== project gates ==="
# pg_run <dir> [verify args...]: text report and stderr, exit code last
pg_run() {
    local d="$1" rc=0 out
    shift
    out="$(CLAUDE_PROJECT_DIR="$d" bash "$d/.specify/gates/verify.sh" "$@" 2>&1)" || rc=$?
    printf '%s\nEXIT=%s\n' "$out" "$rc"
}
# pg_lines <dir> [verify args...]: the report's gate lines, " | "-joined
pg_lines() {
    pg_run "$@" | grep '^  \[' | sed 's/^  //' | paste -sd '|' - | sed 's/|/ | /g'
}
pg_att() { # <dir> <jq filter on the last attestation record>
    tail -n 1 "$1/.specify/gates/attestations.jsonl" | jq -c "$2"
}
expect_has() { # <name> <haystack> <needle>
    TOTAL=$((TOTAL + 1))
    if grep -qF -- "$3" <<<"$2"; then
        echo "PASS: $1"
        PASS=$((PASS + 1))
    else
        echo "FAIL: $1 (no \"$3\" in: $2)"
        FAIL=$((FAIL + 1))
    fi
}

if have_node_linters; then
    PG="$WORKDIR/pg-walk"
    project "$PG" '{ "hooks": { "prettier": { "include": ["**/*.md"], "severity": "error" },
        "verify-quality": { "orchestrator": "none", "severity": "error",
            "gates": { "zz-first": { "command": "echo first-ran" }, "aa-second": { "command": "true" } } } } }'
    printf '# Ok\n' >"$PG/ok.md"
    expect "two project gates follow the built-in walk, in key order" \
        "$(pg_lines "$PG" --boundary ci)" \
        "[pass] prettier | [pass] zz-first | [pass] aa-second | [pass] spec | [pass] parity"
    expect "--json: one entry per project gate, same order" \
        "$(CLAUDE_PROJECT_DIR="$PG" bash "$PG/.specify/gates/verify.sh" --boundary ci --json 2>/dev/null \
            | jq -c '[.gates[] | [.name, .status]]')" \
        '[["prettier","pass"],["zz-first","pass"],["aa-second","pass"],["spec","pass"],["parity","pass"]]'
    expect "the attestation has an entry per project gate" \
        "$(pg_att "$PG" '[.gates[].name]')" '["prettier","zz-first","aa-second","spec","parity"]'
else
    skip "project gates after the built-in walk" "run npm ci to install pinned linters"
fi

PG="$WORKDIR/pg-sev"
project "$PG" '{ "hooks": { "verify-quality": { "orchestrator": "none", "severity": "error",
    "gates": { "hard": { "command": "echo noise; echo \"##gates-fail## hard gate failed\"; echo tail; exit 3" },
               "soft": { "command": "echo soft-last-line; exit 1", "severity": "warning" },
               "note": { "command": "exit 1", "severity": "info" } } } } }'
OUT="$(pg_run "$PG" --boundary ci)"
expect_has "an error gate fails the run (exit 2)" "$OUT" "EXIT=2"
expect_has "##gates-fail## sets the summary" "$OUT" "  [fail] hard -- hard gate failed"
expect_has "a warning gate warns, with its last line as summary" "$OUT" "  [warn] soft -- soft-last-line"
expect_has "an info gate warns" "$OUT" "  [warn] note"
expect_has "the counts include project gates" "$OUT" "failed=1 warnings=2"
expect "attestation: results and fixed reasons" \
    "$(pg_att "$PG" '[.gates[] | select(.name == "hard" or .name == "soft") | [.result, .reason]]')" \
    '[["fail","check failed"],["warn","check failed (warning)"]]'
project "$PG" '{ "hooks": { "verify-quality": { "orchestrator": "none", "severity": "error",
    "gates": { "soft": { "command": "exit 1", "severity": "warning" } } } } }'
expect_has "warnings alone pass (exit 0)" "$(pg_run "$PG" --boundary ci)" "EXIT=0"
# A tool that prints the location first and the message last keeps both
# (#296); a one-line output is shown once.
project "$PG" '{ "hooks": { "verify-quality": { "orchestrator": "none", "severity": "error",
    "gates": { "loc": { "command": "echo; echo \"TOML parse error at line 1, column 4\"; echo noise; echo \"key with no value\"; echo; exit 1" },
               "one": { "command": "echo only-line-296; exit 1" } } } } }'
OUT="$(pg_run "$PG" --boundary ci)"
expect "the summary joins the first and the last non-empty line (#296)" \
    "$(grep -c '^  \[fail\] loc -- TOML parse error at line 1, column 4 | key with no value$' <<<"$OUT" || true)" 1
expect "a single output line is not repeated (#296)" \
    "$(grep -c '^  \[fail\] one -- only-line-296$' <<<"$OUT" || true)" 1

# timeout_s counts CPU seconds (a kernel limit), so the verdict does not
# depend on the load: a gate that computes past it fails whatever its
# severity, a gate that only waits is not cut at it. No sleep or measured
# time decides these: a busy loop uses the CPU, a hang is a read on a FIFO
# nobody writes, and the hang guard is the test override
# GATES_TEST_GUARD_S (read only under GATES_TEST=1).
PG="$WORKDIR/pg-timeout"
project "$PG" '{ "hooks": { "verify-quality": { "orchestrator": "none", "severity": "error",
    "gates": { "busy": { "command": "echo BUSY-OUTPUT; while :; do :; done", "timeout_s": 1, "severity": "warning" },
               "waits": { "command": "sleep 2", "timeout_s": 1 } } } } }'
OUT="$(pg_run "$PG" --boundary ci)"
expect_has "a gate over its CPU budget fails, whatever its severity (exit 2)" "$OUT" "EXIT=2"
expect_has "the summary names the CPU budget" "$OUT" "  [fail] busy -- used more than 1s of CPU time"
expect_has "a gate that waits past timeout_s passes" "$OUT" "  [pass] waits"
expect "attestation: the reason is the CPU budget" "$(pg_att "$PG" '.gates[] | select(.name == "busy") | [.result, .reason]')" \
    '["fail","used more than 1s of CPU time"]'
# The policy-wide default applies to a gate without timeout_s.
project "$PG" '{ "hooks": { "verify-quality": { "orchestrator": "none", "severity": "error", "gate_timeout_s": 1,
    "gates": { "busy": { "command": "while :; do :; done" } } } } }'
expect_has "gate_timeout_s is the default limit" "$(pg_run "$PG" --boundary ci)" "  [fail] busy -- used more than 1s of CPU time"
# A gate with no result at the hang guard is stopped and inconclusive,
# whatever its severity: the run is not green (exit 3) and not failed.
PGH="$WORKDIR/pg-hang.fifo"
mkfifo "$PGH"
project "$PG" "{ \"hooks\": { \"verify-quality\": { \"orchestrator\": \"none\", \"severity\": \"error\",
    \"gates\": { \"hung\": { \"command\": \"echo HUNG-OUTPUT; echo \$\$ >'$WORKDIR/pg-hang.pid'; read x <'$PGH'\", \"timeout_s\": 1, \"severity\": \"warning\" } } } } }"
# This run also shows the gate's output and pid file, so its guard is 5 s:
# a loaded machine does not reach it before the command has started.
OUT="$(GATES_TEST=1 GATES_TEST_GUARD_S=5 pg_run "$PG" --boundary ci)"
expect_has "a hung gate is not green: exit 3" "$OUT" "EXIT=3"
expect_has "the gate is inconclusive, with the guard" "$OUT" "  [inconclusive] hung -- inconclusive: no result after 5s (wall)"
expect_has "the summary line counts it apart from failures" "$OUT" "gates: boundary=ci failed=0 warnings=0 inconclusive=1"
expect_has "its output is kept and, at ci, shown like a failure's" "$OUT" "    | HUNG-OUTPUT"
expect_has "the parity gate counts it as run" "$OUT" "  [pass] parity"
expect "nothing is reported as failed" "$(grep -c '\[fail\]' <<<"$OUT" || true)" 0
expect "the hung gate's process is stopped" \
    "$(kill -0 "$(cat "$WORKDIR/pg-hang.pid")" 2>/dev/null && echo alive || echo stopped)" stopped
expect "attestation: exit 3, result inconclusive, the guard as reason" \
    "$(pg_att "$PG" '[.exit, (.gates[] | select(.name == "hung") | .result, (.reason | test("^inconclusive: no result after 5s \\(wall\\)( at load [0-9.]+)?$")))]')" \
    '[3,"inconclusive",true]'
expect "--json: inconclusive is counted apart" \
    "$(GATES_TEST=1 GATES_TEST_GUARD_S=1 CLAUDE_PROJECT_DIR="$PG" bash "$PG/.specify/gates/verify.sh" --boundary ci --json 2>/dev/null \
        | jq -c '[.failed, .warnings, .inconclusive, (.gates[] | select(.name == "hung") | .status)]')" '[0,0,1,"inconclusive"]'
PGTL="$WORKDIR/pg-hang.tl"
GATES_TEST=1 GATES_TEST_GUARD_S=1 GATES_TIMELINE="$PGTL" GATES_PROGRESS="$PGTL.progress" pg_run "$PG" --boundary ci >/dev/null
expect "timeline and progress name the result" \
    "$(grep -c "^hung	ci	[0-9]*	[0-9]*	inconclusive	inconclusive: no result after 1s (wall)" "$PGTL" || true):$(grep -c -E 'end hung inconclusive [0-9]+s$' "$PGTL.progress" || true)" "1:1"
# gates_run_limited (lib/watch.sh), read directly: the kind tells the CPU
# budget from the guard, with and without the output streamed. A status of
# 152 from the command is the CPU limit; a command that ends in time keeps
# its own status.
limited() { # [env...] <cpu-s> <cmd...>: "<rc>|<kind>|<detail>"
    (
        while [[ "$1" == *=* ]]; do
            export "${1?}"
            shift
        done
        # shellcheck source=../extension/runtime/lib/watch.sh disable=SC1091
        source "$REPO_ROOT/extension/runtime/lib/watch.sh"
        rc=0
        before="$(ulimit -St)"
        gates_run_limited "$1" "$WORKDIR/limited.out" "${@:2}" 2>/dev/null || rc=$?
        # The limit is set for the command only, never in the caller.
        [[ "$(ulimit -St)" == "$before" ]] || GATES_WATCH_KIND="caller-limited"
        printf '%s|%s|%s\n' "$rc" "$GATES_WATCH_KIND" "${GATES_WATCH_DETAIL:-}"
    )
}
expect "limited: a busy command ends with 152, kind cpu" "$(limited 1 sh -c 'while :; do :; done')" \
    "152|cpu|used more than 1s of CPU time"
expect "limited: streamed output does not change it" "$(limited GATES_WATCH_STREAM=1 1 sh -c 'while :; do :; done')" \
    "152|cpu|used more than 1s of CPU time"
expect "limited: a quick command keeps its status" "$(limited 1 sh -c 'exit 3')|$(limited 1 true)" "3|||0||"
expect "limited: a hang is inconclusive at the guard" \
    "$(limited GATES_TEST=1 GATES_TEST_GUARD_S=1 5 sh -c "read x <'$PGH'")" "124|inconclusive|inconclusive: no result after 1s (wall)"
expect "limited: a command that ignores SIGXCPU is stopped by the guard" \
    "$(limited GATES_TEST=1 GATES_TEST_GUARD_S=3 1 sh -c 'trap "" XCPU; while :; do :; done')" \
    "124|inconclusive|inconclusive: no result after 3s (wall)"

PG="$WORKDIR/pg-missing"
project "$PG" '{ "hooks": { "verify-quality": { "orchestrator": "none", "severity": "error",
    "gates": { "gone": { "command": "no-such-command-243", "severity": "warning" },
               "noexec": { "command": "./not-executable.sh" } } } } }'
printf '#!/bin/sh\nexit 0\n' >"$PG/not-executable.sh"
chmod 644 "$PG/not-executable.sh"
OUT="$(pg_run "$PG" --boundary ci)"
expect_has "a missing command fails, whatever its severity (exit 2)" "$OUT" "EXIT=2"
expect_has "the summary is the shell's message" "$OUT" "no-such-command-243"
expect "attestation: command not found or not executable (127 and 126)" \
    "$(pg_att "$PG" '[.gates[] | select(.name == "gone" or .name == "noexec") | [.result, .reason]]')" \
    '[["fail","command not found or not executable"],["fail","command not found or not executable"]]'

PG="$WORKDIR/pg-env"
# shellcheck disable=SC2016  # expanded by the gate commands
project "$PG" '{ "hooks": { "verify-quality": { "orchestrator": "custom", "severity": "error",
    "custom_command": "echo \"##gates-fail## custom-boundary=$GATES_BOUNDARY\"; exit 1",
    "gates": { "env": { "command": "echo \"##gates-fail## boundary=$GATES_BOUNDARY cwd=$(pwd -P)\"; exit 1" } } } } }'
PGP="$(cd "$PG" && pwd -P)"
for b in agent git ci; do
    OUT="$(cd "$WORKDIR" && pg_run "$PG" --boundary "$b")"
    expect_has "GATES_BOUNDARY=$b reaches the gate command, run from the project root" \
        "$OUT" "  [fail] env -- boundary=$b cwd=$PGP"
done
OUT="$(cd "$WORKDIR" && pg_run "$PG")"
expect_has "without --boundary GATES_BOUNDARY is none" "$OUT" "  [fail] env -- boundary=none"
expect_has "the custom step sees GATES_BOUNDARY too" "$OUT" "  [fail] custom -- custom-boundary=none"
expect "the custom orchestrator and project gates both run" \
    "$(pg_lines "$PG" --boundary ci | sed 's/ -- [^|]* |/ |/g; s/ -- [^|]*$//')" "[fail] custom | [fail] env | [pass] spec | [pass] parity"

# A gate's own ##gates-meta## line claims nothing: tool fields stay null.
PG="$WORKDIR/pg-meta"
project "$PG" '{ "hooks": { "verify-quality": { "orchestrator": "none", "severity": "error",
    "gates": { "spoof": { "command": "echo \"##gates-meta## binname=prettier candidates=9 checked=0 skipped=prettier bin=/x\"; exit 1" } } } } }'
OUT="$(pg_run "$PG" --boundary ci)"
expect_has "a spoofed meta line cannot turn a failure into a skip" "$OUT" "  [fail] spoof"
expect "project gates attest null tool fields" \
    "$(pg_att "$PG" '.gates[] | select(.name == "spoof") | [.bin, .version, .pinned, .candidates, .checked, .result]')" \
    '[null,null,null,null,null,"fail"]'

PG="$WORKDIR/pg-dry"
project "$PG" '{ "hooks": { "verify-quality": { "orchestrator": "none", "severity": "error", "gate_timeout_s": 900,
    "gates": { "a": { "command": "touch ran-a" }, "b": { "command": "touch ran-b", "timeout_s": 5 } } } } }'
expect "--dry-run plans each project gate with its command and limit, runs none" \
    "$(CLAUDE_PROJECT_DIR="$PG" bash "$PG/.specify/gates/verify.sh" --boundary ci --dry-run --json 2>/dev/null \
        | jq -c '[.gates[] | select(.name == "a" or .name == "b") | [.status, .detail]]'):$(find "$PG" -maxdepth 1 -name 'ran-*' | wc -l | tr -d ' ')" \
    '[["planned","touch ran-a (CPU time limit 900s)"],["planned","touch ran-b (CPU time limit 5s)"]]:0'

# A policy without gates: the same gates, results and report as before.
PG="$WORKDIR/pg-none"
project "$PG" '{ "hooks": { "verify-quality": { "orchestrator": "custom", "severity": "error", "custom_command": "true" } } }'
expect "no gates key: the report is unchanged" \
    "$(pg_run "$PG" --boundary ci)" "$(printf 'gates: boundary=ci failed=0 warnings=0\n  [pass] custom\n  [pass] spec\n  [pass] parity\nEXIT=0')"
expect "no gates key: the attestation lists the same gates" \
    "$(pg_att "$PG" '[.gates[].name]')" '["custom","spec","parity"]'

# --- declared skips (feature 006, US2): skip_at keeps a gate out of the
# agent or git boundary, reported by name, never out of CI ---
echo ""
echo "=== project gates: declared skips ==="
PG="$WORKDIR/pg-skip"
project "$PG" "{ \"hooks\": { \"verify-quality\": { \"orchestrator\": \"none\", \"severity\": \"error\",
    \"gates\": { \"build\": { \"command\": \"touch '$PG/ran-build'\", \"skip_at\": [\"agent\"] },
                 \"pkg\": { \"command\": \"touch '$PG/ran-pkg'\", \"skip_at\": [\"git\"] } } } } }"
ran() { # which of the two gates started a process: "build pkg", "pkg", ...
    local r=""
    [[ -e "$PG/ran-build" ]] && r="build"
    [[ -e "$PG/ran-pkg" ]] && r="${r:+$r }pkg"
    rm -f "$PG/ran-build" "$PG/ran-pkg"
    printf '%s' "${r:-none}"
}
OUT="$(pg_run "$PG" --boundary agent)"
expect_has "skip_at agent: skipped at agent, by name" "$OUT" "  [skipped] build -- skipped by declaration at agent"
expect_has "skip_at git: runs at agent" "$OUT" "  [pass] pkg"
expect_has "a declared skip counts as neither failed nor warned" "$OUT" "gates: boundary=agent failed=0 warnings=0"
expect "skip_at agent: no process started at agent" "$(ran)" "pkg"
expect "attestation: result skipped, the reason, declared_skip agent" \
    "$(pg_att "$PG" '.gates[] | select(.name == "build") | [.result, .reason, .declared_skip, .duration_s]')" \
    '["skipped","skipped by declaration at agent","agent",0]'
expect "attestation: a gate that ran has no declared_skip" \
    "$(pg_att "$PG" '.gates[] | select(.name == "pkg") | has("declared_skip")')" false
expect "--json: skipped, with the declaration as detail" \
    "$(CLAUDE_PROJECT_DIR="$PG" bash "$PG/.specify/gates/verify.sh" --boundary agent --json 2>/dev/null \
        | jq -c '.gates[] | select(.name == "build") | [.status, .detail]')" \
    '["skipped","skipped by declaration at agent"]'
ran >/dev/null
OUT="$(pg_run "$PG" --boundary git)"
expect_has "skip_at git: skipped at git" "$OUT" "  [skipped] pkg -- skipped by declaration at git"
expect_has "skip_at agent: runs at git" "$OUT" "  [pass] build"
expect "at git only the agent-skipped gate started" "$(ran)" "build"
OUT="$(pg_run "$PG" --boundary ci)"
expect "at ci every gate runs" "$(ran)" "build pkg"
expect "at ci no entry carries declared_skip" \
    "$(pg_att "$PG" '[.gates[] | select(has("declared_skip"))] | length')" 0
OUT="$(pg_run "$PG" 2>&1)"
expect "without --boundary every gate runs" "$(ran)" "build pkg"
expect "a skipped gate is never counted as passed" \
    "$(CLAUDE_PROJECT_DIR="$PG" bash "$PG/.specify/gates/verify.sh" --boundary agent --json 2>/dev/null \
        | jq -c '[.gates[] | select(.status == "pass") | .name]')" '["pkg","spec","parity"]'
ran >/dev/null
expect "--dry-run plans a skipped gate and names the skip" \
    "$(CLAUDE_PROJECT_DIR="$PG" bash "$PG/.specify/gates/verify.sh" --boundary agent --dry-run --json 2>/dev/null \
        | jq -r '.gates[] | select(.name == "build") | "\(.status): \(.detail)"' | sed "s|$PG|PG|"):$(ran)" \
    "planned: touch 'PG/ran-build' (CPU time limit 600s; skipped by declaration at agent):none"

# --- verify.sh --walk (feature 006, US3): the built-in walk alone ---
# The policy's orchestrator and project gate both fail, so a walk that ran
# either (or the spec or parity gate) could not pass once bad.md is fixed.
echo ""
echo "=== verify.sh --walk ==="
# The walk fixtures enable shellcheck, and at git a linter the policy
# enables but that is not installed fails its gate. These checks are about
# the walk, not the linter: on a host without shellcheck a stub that
# passes every file stands in for it, for this section.
WALK_SAVED_PATH="$PATH"
if ! command -v shellcheck >/dev/null 2>&1; then
    mkdir -p "$WORKDIR/walk-stub"
    # shellcheck disable=SC2016  # the stub's own text
    printf '#!/bin/sh\n[ "$1" = --version ] && echo "version: 0.0.0"\nexit 0\n' >"$WORKDIR/walk-stub/shellcheck"
    chmod +x "$WORKDIR/walk-stub/shellcheck"
    PATH="$WORKDIR/walk-stub:$PATH"
fi
DW="$WORKDIR/walk"
WALK_POL='{ "hooks": { "prettier": { "include": ["**/*.md"], "severity": "error" },
    "shellcheck": { "include": ["**/*.sh"], "severity": "error" },
    "verify-quality": { "orchestrator": "custom", "severity": "error", "custom_command": "false",
        "gates": { "never": { "command": "false" } } } } }'
project "$DW" "$WALK_POL"
att_lines() { wc -l <"$DW/.specify/gates/attestations.jsonl" 2>/dev/null | tr -d ' ' || echo 0; }
walk() { # [arg...]: verify.sh --walk in the walk fixture; "<exit>" then the output
    local rc=0 out
    out="$(cd "$DW" && CLAUDE_PROJECT_DIR="$DW" bash "$DW/.specify/gates/verify.sh" --walk "$@" 2>&1)" || rc=$?
    printf '%s\n%s\n' "$rc" "$out"
}
walk_json() { # [arg...]: stdout of verify.sh --walk --json in the walk fixture
    (cd "$DW" && CLAUDE_PROJECT_DIR="$DW" bash "$DW/.specify/gates/verify.sh" --walk --json "$@" 2>/dev/null) || true
}
expect "--accept with --walk is a usage error" "$(walk --accept all | sed -n 1p)" 1
W="$(GATES_IN_WALK=1 walk)"
expect "a walk inside a walk is refused (exit 1), not run" \
    "$(sed -n 1p <<<"$W")|$(grep -c 'verify.sh --walk called from inside a walk; the built-in walk never runs the orchestrator' <<<"$W")" "1|1"
# A policy that extends a baseline with no synced snapshot fails the
# contract gate of a full run; the walk does not run that gate.
project "$DW" '{ "extends": { "source": "x", "version": "v1" },
    "hooks": { "verify-quality": { "orchestrator": "none", "severity": "error" } } }'
expect "--walk runs no contract gate" "$(walk_json | jq -c '[.failed, [.gates[].name]]')" '[0,[]]'
project "$DW" "$WALK_POL"
if have_node_linters; then
    printf '#  Bad   md\n\n\n- x\n' >"$DW/bad.md"
    W="$(walk --boundary git)"
    expect "--walk fails on a badly formatted file and names it" \
        "$(sed -n 1p <<<"$W")|$(grep -c '^  \[fail\] prettier -- \[warn\] bad\.md$' <<<"$W")" "2|1"
    expect "--walk prints only the built-in gates" \
        "$(grep -o '^  \[[a-z]*\] [a-z-]*' <<<"$W" | sed 's/.*\] //' | paste -sd ' ' -)" "prettier shellcheck"
    expect "--walk --json lists only the built-in gates, no attestation" \
        "$(walk_json | jq -c '[[.gates[].name], has("attestation"), .failed]')" '[["prettier","shellcheck"],false,1]'
    expect "--walk without --boundary does not warn about it" "$(grep -c 'deprecated' <<<"$(walk)" || true)" 0
    expect "--walk by hand prints no ##gates-fail## marker" "$(grep -c 'gates-fail##' <<<"$(walk)" || true)" 0
    printf '# Title\n\nBody text.\n' >"$DW/bad.md"
    expect "--walk passes once the file is fixed" "$(walk --boundary git | sed -n 1p)" 0
    expect "--walk appended no attestation line" "$(att_lines)" 0

    # Called from a custom command inside a gate run: the walk joins the
    # holder's lock (a walk that waited would give up after
    # GATES_LOCK_WAIT_S and fail the gate with the lock message), writes no
    # record of its own, and its first failure is the custom gate's summary
    # though shellcheck, after it, passed. The command runs from the
    # project root (#276), so its relative path finds the fixture's runtime.
    project "$DW" '{ "hooks": { "prettier": { "include": ["**/*.md"], "severity": "error" },
        "shellcheck": { "include": ["**/*.sh"], "severity": "error" },
        "verify-quality": { "orchestrator": "custom", "severity": "error",
            "custom_command": "bash .specify/gates/verify.sh --walk" } } }'
    printf '#  Bad   md\n\n\n- x\n' >"$DW/bad.md"
    rc=0
    t0="$(date +%s)"
    out="$(GATES_LOCK_WAIT_S=3 CLAUDE_PROJECT_DIR="$DW" bash "$DW/.specify/gates/verify.sh" --boundary git 2>&1)" || rc=$?
    TOTAL=$((TOTAL + 1))
    if [[ $(($(date +%s) - t0)) -le 60 ]]; then
        echo "PASS: nested walk: the run ends within 60 s"
        PASS=$((PASS + 1))
    else
        echo "FAIL: nested walk took $(($(date +%s) - t0))s"
        FAIL=$((FAIL + 1))
    fi
    [[ -n "${GATES_TEST_VERBOSE:-}" ]] && echo "  nested walk: $out"
    expect "nested walk: the custom gate fails, its summary names the file" \
        "$rc|$(grep '^  \[fail\] custom' <<<"$out" || true)" "2|  [fail] custom -- prettier -- [warn] bad.md"
    expect "nested walk: one attestation line, the outer run's" \
        "$(att_lines)|$(tail -n 1 "$DW/.specify/gates/attestations.jsonl" | jq -c '[.gates[].name]')" '1|["custom","spec","parity"]'
    expect "nested walk: the outer report carries no ##gates-fail## marker" \
        "$(grep -c 'gates-fail##' <<<"$out" || true)" 0
    expect "nested walk: the lock is released" \
        "$([[ -e "$DW/.specify/gates/.lock" ]] && echo held || echo free)" free
    printf '# Title\n\nBody text.\n' >"$DW/bad.md"
    rc=0
    (GATES_LOCK_WAIT_S=3 CLAUDE_PROJECT_DIR="$DW" bash "$DW/.specify/gates/verify.sh" --boundary git >/dev/null 2>&1) || rc=$?
    expect "nested walk: passes once the file is fixed" "$rc|$(att_lines)" "0|2"
    # The walk's mark repeats its own report line, so the custom gate's
    # detail names the file once (#279).
    printf '#  Bad   md\n\n\n- x\n' >"$DW/bad.md"
    nw_det="$(GATES_LOCK_WAIT_S=3 CLAUDE_PROJECT_DIR="$DW" bash "$DW/.specify/gates/verify.sh" --boundary git --json 2>/dev/null \
        | jq -r '.gates[] | select(.name == "custom") | .detail' || true)"
    expect "nested walk: the custom gate's --json detail names the file once" \
        "$(grep -c 'bad\.md' <<<"$nw_det" || true)" 1
else
    skip "verify.sh --walk" "run npm ci to install pinned prettier"
fi
# Standalone it takes the lock: at agent, under another run's lock, it
# skips and defers only the walk tools.
sleep 120 &
FAKE=$!
project "$DW" "$WALK_POL"
mkdir -p "$DW/.specify/gates/.lock"
printf '%s\ngit\n\n' "$FAKE" >"$DW/.specify/gates/.lock/owner"
expect "--walk at agent under a held lock defers only the walk tools" \
    "$(walk_json --boundary agent | jq -c '[.result, .deferred]')" \
    '["skipped",["prettier","shellcheck"]]'
kill "$FAKE" 2>/dev/null || true
wait "$FAKE" 2>/dev/null || true
rm -rf "$DW/.specify/gates/.lock"
PATH="$WALK_SAVED_PATH"

# --- test_severity (feature 006, US4): the task orchestrator's test step ---
# A fake task on PATH: `task lint` passes, `task test` fails.
echo ""
echo "=== task test severity ==="
TS="$WORKDIR/task-sev"
mkdir -p "$TS/bin"
# shellcheck disable=SC2016  # script text for the fake task
printf '#!/bin/sh\n[ "$1" = test ] && { echo "TASK-TEST-FAILED"; exit 1; }\nexit 0\n' >"$TS/bin/task"
chmod +x "$TS/bin/task"
task_sev() { # <policy-json>: "<exit>|<task-lint line>|<task-test line>"
    local rc=0 out
    project "$TS" "$1"
    out="$(PATH="$TS/bin:$PATH" CLAUDE_PROJECT_DIR="$TS" bash "$TS/.specify/gates/verify.sh" --boundary git 2>&1)" || rc=$?
    printf '%s|%s|%s\n' "$rc" "$(grep '^  \[[a-z]*\] task-lint' <<<"$out" || true)" \
        "$(grep '^  \[[a-z]*\] task-test' <<<"$out" || true)"
}
expect "without test_severity a failing task test warns (exit 0)" \
    "$(task_sev '{ "hooks": { "verify-quality": { "orchestrator": "task", "severity": "error" } } }')" \
    "0|  [pass] task-lint|  [warn] task-test -- TASK-TEST-FAILED"
expect "test_severity error: a failing task test fails the run (exit 2)" \
    "$(task_sev '{ "hooks": { "verify-quality": { "orchestrator": "task", "severity": "error", "test_severity": "error" } } }')" \
    "2|  [pass] task-lint|  [fail] task-test -- TASK-TEST-FAILED"
expect "test_severity info: a failing task test does not fail the run" \
    "$(task_sev '{ "hooks": { "verify-quality": { "orchestrator": "task", "severity": "error", "test_severity": "info" } } }' | cut -d'|' -f1)" 0
# shellcheck disable=SC2016  # script text for the fake task
printf '#!/bin/sh\n[ "$1" = lint ] && exit 1\nexit 0\n' >"$TS/bin/task"
expect "test_severity leaves task-lint at error" \
    "$(task_sev '{ "hooks": { "verify-quality": { "orchestrator": "task", "severity": "error", "test_severity": "info" } } }' | cut -d'|' -f1,2)" \
    "2|  [fail] task-lint"

# --- lib/watch.sh: gates_run_watched (feature 006) ---
echo ""
echo "=== gates_run_watched ==="
# watched <timeout> <outfile> <cmd...>: "<rc>|<GATES_WATCH_DETAIL>|<seconds>"
watched() {
    (
        # shellcheck source=../extension/runtime/lib/watch.sh disable=SC1091
        source "$REPO_ROOT/extension/runtime/lib/watch.sh"
        local t0 rc=0
        t0="$(date +%s)"
        gates_run_watched "$@" || rc=$?
        printf '%s|%s|%s\n' "$rc" "$GATES_WATCH_DETAIL" "$(($(date +%s) - t0))"
    )
}
WO="$WORKDIR/watched.out"
expect "a passing command returns 0" "$(watched 10 "$WO" true | cut -d'|' -f1,2)" "0|"
expect "a failing command returns its status" "$(watched 10 "$WO" sh -c 'exit 3' | cut -d'|' -f1,2)" "3|"
watched 10 "$WO" sh -c 'echo to-stdout; echo to-stderr >&2' >/dev/null
expect "stdout and stderr go to the file" "$(tr '\n' ' ' <"$WO")" "to-stdout to-stderr "
expect "stdin is /dev/null" "$(echo piped | watched 10 "$WO" cat >/dev/null; wc -c <"$WO" | tr -d ' ')" 0
expect "a command exiting 124 by itself is not a timeout" "$(watched 10 "$WO" sh -c 'exit 124' | cut -d'|' -f1,2)" "124|"
W="$(watched 2 "$WO" sleep 30)"
expect "sleep 30 under a 2 s limit returns 124" "${W%%|*}" 124
expect_detail="$(cut -d'|' -f2 <<<"$W")"
TOTAL=$((TOTAL + 1))
if [[ "$expect_detail" == "timeout after 2s" || "$expect_detail" == "timeout after 2s at load "* ]]; then
    echo "PASS: the timeout detail names the limit (and the load)"
    PASS=$((PASS + 1))
else
    echo "FAIL: timeout detail: $expect_detail"
    FAIL=$((FAIL + 1))
fi
TOTAL=$((TOTAL + 1))
if [[ "${W##*|}" -le 6 ]]; then
    echo "PASS: the timeout fires within 6 s"
    PASS=$((PASS + 1))
else
    echo "FAIL: the timeout took ${W##*|}s"
    FAIL=$((FAIL + 1))
fi
# A command that ends before its limit is never a timeout. Up to 0.5.0 a
# timer process ran `sleep <limit>`, then wrote a marker; stopping it
# killed the sleep, and under load its shell could write the marker
# before its own TERM landed. A TERM handler that keeps that shell busy
# forces the order: the old timer then failed every run. The command
# spins briefly so a timer would have its handler in place. Both functions
# are called only by the library under test.
# shellcheck disable=SC2329
spin() { # <count>
    local i=0
    while [[ $i -lt $1 ]]; do i=$((i + 1)); done
}
# shellcheck disable=SC2329
sleep() {
    [[ "$1" == 600 ]] && trap 'spin 200000' TERM
    command sleep "$@"
}
RACED=0
for _ in 1 2 3 4 5 6 7 8; do
    # shellcheck disable=SC2016  # expanded by the inner bash
    W="$(watched 600 "$WO" bash -c 'i=0; while [ $i -lt 30000 ]; do i=$((i + 1)); done' | cut -d'|' -f1,2)"
    [[ "$W" == "0|" ]] || RACED=$((RACED + 1))
done
unset -f sleep spin
expect "a command that ends first is never a timeout (forced race, 8 runs)" "$RACED" 0
expect "no status FIFO is left behind" "$(find "$WORKDIR" -maxdepth 1 -name 'watched.out.*' | wc -l | tr -d ' ')" 0
# The command and a child it started: both are in the stopped group.
PIDF="$WORKDIR/watched.pids"
watched 2 "$WO" sh -c "echo \$\$ >'$PIDF'; sleep 31 & echo \$! >>'$PIDF'; wait" >/dev/null
alive=0
while IFS= read -r p; do
    [[ -n "$p" ]] && kill -0 "$p" 2>/dev/null && alive=$((alive + 1))
done <"$PIDF"
expect "no process of the stopped group keeps running" "$(wc -l <"$PIDF" | tr -d ' '):$alive" "2:0"
# A quick command under a long limit: the timer is stopped with it, so a
# caller capturing the run's output does not wait for the limit.
W="$(watched 20 "$WO" true)"
TOTAL=$((TOTAL + 1))
if [[ "${W##*|}" -le 3 ]]; then
    echo "PASS: a quick command does not wait for its limit"
    PASS=$((PASS + 1))
else
    echo "FAIL: a quick command under a 20 s limit took ${W##*|}s"
    FAIL=$((FAIL + 1))
fi

# --- timeline and progress (feature 007, US5) ---
# GATES_TIMELINE gets one line per ended gate or block, GATES_PROGRESS a
# line as each starts and ends; names, results and fixed reasons only.
# Both belong to the run they are given to: nothing it starts inherits
# them, so a nested verify.sh on another directory adds no lines.
echo ""
echo "=== timeline and progress ==="
# shellcheck source=lib/fixture.sh disable=SC1091
source "$REPO_ROOT/tests/lib/fixture.sh"
TAB="$(printf '\t')"
TLO="$WORKDIR/tl-other"
project "$TLO" '{ "hooks": { "verify-quality": { "orchestrator": "none", "severity": "error",
    "gates": { "inner": { "command": "true" } } } } }'
TLD="$WORKDIR/tl"
TLF="$WORKDIR/tl.tsv"
TLP="$WORKDIR/tl-progress.txt"
TLE="$WORKDIR/tl-env-seen"
project "$TLD" "{ \"hooks\": { \"verify-quality\": { \"orchestrator\": \"none\", \"severity\": \"error\",
    \"gates\": { \"a-first\": { \"command\": \"echo A-OUTPUT; echo own-output-of-a-first >>'$TLP'; echo \\\"gate \${GATES_TIMELINE-unset} \${GATES_PROGRESS-unset}\\\" >>'$TLE'\" },
                 \"b-fail\": { \"command\": \"echo B-SECRET; exit 1\" },
                 \"c-skip\": { \"command\": \"true\", \"skip_at\": [\"git\"] },
                 \"d-nested\": { \"command\": \"CLAUDE_PROJECT_DIR='$TLO' bash '$TLO/.specify/gates/verify.sh' --boundary git >/dev/null 2>&1\" } } } },
    \"spec\": { \"severity\": \"error\" } }"
git init -q "$TLD"
fx_spec_feature "$TLD" 900-demo T001 "echo \"block \${GATES_TIMELINE-unset} \${GATES_PROGRESS-unset}\" >>'$TLE'
CLAUDE_PROJECT_DIR='$TLO' bash '$TLO/.specify/gates/verify.sh' --boundary git >/dev/null 2>&1"
rm -f "$TLF" "$TLP" "$TLE"
rc=0
GATES_TIMELINE="$TLF" GATES_PROGRESS="$TLP" CLAUDE_PROJECT_DIR="$TLD" env -u GATES_SPEC_EXEC \
    bash "$TLD/.specify/gates/verify.sh" --boundary git >"$WORKDIR/tl.out" 2>"$WORKDIR/tl.err" || rc=$?
expect "timeline: the run fails on b-fail (exit 2)" "$rc" 2
expect "timeline: one line per gate and block, in order" \
    "$(cut -f1 "$TLF" | paste -sd '|' -)" "a-first|b-fail|c-skip|d-nested|accept 900-demo T001#1|spec|parity"
expect "timeline: six fields, boundary git, start <= end in epoch seconds" \
    "$(awk -F'\t' 'NF != 6 || $2 != "git" || $3 !~ /^[0-9]+$/ || $4 !~ /^[0-9]+$/ || $3 > $4 || $3 < 1700000000 { bad++ } END { print bad + 0 }' "$TLF")" 0
expect "timeline: result and fixed reason per line" \
    "$(cut -f1,5,6 "$TLF" | paste -sd '|' -)" \
    "a-first${TAB}pass${TAB}|b-fail${TAB}fail${TAB}check failed|c-skip${TAB}skipped${TAB}skipped by declaration at git|d-nested${TAB}pass${TAB}|accept 900-demo T001#1${TAB}pass${TAB}|spec${TAB}pass${TAB}|parity${TAB}pass${TAB}"
expect "timeline and progress: no command output" \
    "$(cat "$TLF" "$TLP" | grep -c -e A-OUTPUT -e B-SECRET || true)" 0
expect "progress: lines of the documented shape only" \
    "$(grep -v -E '^gates: [0-9]{2}:[0-9]{2}:[0-9]{2} (start [^ ].*|end [^ ].* (pass|fail|warn|skipped|covered|timeout|mutation) [0-9]+s)$' "$TLP" \
        | grep -v -c '^own-output-of-a-first$' || true)" 0
for g in a-first b-fail d-nested "accept 900-demo T001#1" spec parity; do
    expect "progress: one start and one end for $g" \
        "$(grep -c -E "^gates: [0-9:]{8} start $g\$" "$TLP")/$(grep -c -E "^gates: [0-9:]{8} end $g [a-z]+ [0-9]+s\$" "$TLP")" "1/1"
done
expect "progress: a declared skip writes its end line only" \
    "$(grep -c ' start c-skip$' "$TLP")/$(grep -c -E ' end c-skip skipped 0s$' "$TLP")" "0/1"
expect "progress: a gate's start line precedes its own output, its end follows it" \
    "$(grep -n -e ' start a-first$' -e '^own-output-of-a-first$' -e ' end a-first ' "$TLP" | cut -d: -f1 | paste -sd ' ' - \
        | awk '{ print ($1 < $2 && $2 < $3) ? "ordered" : "unordered: " $0 }')" ordered
expect "progress: the end line of a failing gate says fail" \
    "$(grep -c -E ' end b-fail fail [0-9]+s$' "$TLP")" 1
expect "neither file reaches the commands the run starts" \
    "$(paste -sd '|' - <"$TLE")" "gate unset unset|block unset unset"
expect "the nested runs did run (two records on the other directory)" \
    "$(wc -l <"$TLO/.specify/gates/attestations.jsonl" | tr -d ' ')" 2
expect "a nested verify.sh adds no lines to the parent's files" \
    "$(cat "$TLF" "$TLP" | grep -c inner || true)" 0
expect "progress and timeline write nothing to the report" \
    "$(grep -c -e '^gates: [0-9]' -e "$TAB" "$WORKDIR/tl.out" "$WORKDIR/tl.err" | awk -F: '{ s += $NF } END { print s }')" 0
# Files inside the project are written between blocks, never during one:
# the next block's read-only check does not count them.
TLI="$WORKDIR/tl-inside"
project "$TLI" '{ "hooks": { "verify-quality": { "orchestrator": "none", "severity": "error" } }, "spec": { "severity": "error" } }'
git init -q "$TLI"
fx_spec_feature "$TLI" 900-demo T001 'true' T002 'true' T003 'true'
rc=0
GATES_TIMELINE="$TLI/timeline.tsv" GATES_PROGRESS="$TLI/progress.txt" CLAUDE_PROJECT_DIR="$TLI" env -u GATES_SPEC_EXEC \
    bash "$TLI/.specify/gates/verify.sh" --boundary git >"$WORKDIR/tli.out" 2>&1 || rc=$?
expect "files inside the project: the blocks still pass (exit 0)" "$rc" 0
expect "files inside the project: a line per block" "$(grep -c '^accept 900-demo T00[123]#1' "$TLI/timeline.tsv")" 3
# A failing spec gate's line carries the fixed reason, not its detail.
fx_spec_feature "$TLI" 901-red T001 'echo RED-OUTPUT; false'
rm -f "$TLI/timeline.tsv"
GATES_TIMELINE="$TLI/timeline.tsv" CLAUDE_PROJECT_DIR="$TLI" env -u GATES_SPEC_EXEC \
    bash "$TLI/.specify/gates/verify.sh" --boundary git >/dev/null 2>&1 || true
expect "a failing spec gate: result fail, reason check failed" \
    "$(awk -F'\t' '$1 == "spec" || $1 == "accept 901-red T001#1" { print $1 "|" $5 "|" $6 }' "$TLI/timeline.tsv" | paste -sd ' ' -)" \
    "accept 901-red T001#1|fail|check failed spec|fail|check failed"
# The same run without the variables prints the same report.
CLAUDE_PROJECT_DIR="$TLD" env -u GATES_SPEC_EXEC \
    bash "$TLD/.specify/gates/verify.sh" --boundary git >"$WORKDIR/tl-plain.out" 2>"$WORKDIR/tl-plain.err" || true
expect "no variable set: the same report and stderr" \
    "$(diff "$WORKDIR/tl.out" "$WORKDIR/tl-plain.out" >/dev/null && diff "$WORKDIR/tl.err" "$WORKDIR/tl-plain.err" >/dev/null && echo same || echo differ)" same
# An unwritable file warns once and changes no exit code.
TLG="$WORKDIR/tl-green"
project "$TLG" '{ "hooks": { "verify-quality": { "orchestrator": "none", "severity": "error",
    "gates": { "one": { "command": "true" }, "two": { "command": "true" } } } } }'
# It is found at init, before the first gate: the parent here is a file.
: >"$WORKDIR/tl-notdir"
for var in GATES_TIMELINE GATES_PROGRESS; do
    rc=0
    env "$var=$WORKDIR/tl-notdir/f.txt" CLAUDE_PROJECT_DIR="$TLG" GATES_VERBOSE=1 \
        bash "$TLG/.specify/gates/verify.sh" --boundary git >/dev/null 2>"$WORKDIR/tl-bad.err" || rc=$?
    expect "$var unwritable: exit code unchanged (0)" "$rc" 0
    expect "$var unwritable: one warning" \
        "$(grep -c "^gates: warning: cannot write $WORKDIR/tl-notdir/f.txt; no [a-z]* lines this run\$" "$WORKDIR/tl-bad.err")/$(grep -c 'cannot write' "$WORKDIR/tl-bad.err")" "1/1"
    expect "$var unwritable: the warning comes before the first gate" \
        "$(grep -n -e 'cannot write' -e '^gates: output of one' "$WORKDIR/tl-bad.err" | sed -n '1s/.*cannot write.*/first/p')" first
done
# A missing directory is created at init, so the first gate's line is
# kept: here gate "one" would be lost and "two" creates the directory.
TLM="$WORKDIR/tl-mkdir"
project "$TLM" "{ \"hooks\": { \"verify-quality\": { \"orchestrator\": \"none\", \"severity\": \"error\",
    \"gates\": { \"one\": { \"command\": \"true\" }, \"two\": { \"command\": \"mkdir -p '$WORKDIR/tl-late/reports'\" } } } } }"
GATES_TIMELINE="$WORKDIR/tl-late/reports/timeline.tsv" GATES_PROGRESS="$WORKDIR/tl-late/reports/progress.txt" \
    CLAUDE_PROJECT_DIR="$TLM" bash "$TLM/.specify/gates/verify.sh" --boundary git >/dev/null 2>"$WORKDIR/tl-late.err" || true
expect "a missing directory is created: the first gate's line is there, no warning" \
    "$(awk -F'\t' '{ print $1 }' "$WORKDIR/tl-late/reports/timeline.tsv" 2>/dev/null | sed -n '1p')/$(grep -c ' start one$' "$WORKDIR/tl-late/reports/progress.txt" 2>/dev/null)/$(grep -c 'cannot write' "$WORKDIR/tl-late.err")" \
    "one/1/0"
# GATES_PROGRESS=/dev/stderr (the pre-commit terminal view) reaches stderr.
GATES_PROGRESS=/dev/stderr CLAUDE_PROJECT_DIR="$TLG" \
    bash "$TLG/.specify/gates/verify.sh" --boundary git >"$WORKDIR/tl-se.out" 2>"$WORKDIR/tl-se.err" || true
expect "GATES_PROGRESS=/dev/stderr: the lines are on stderr, not stdout" \
    "$(grep -c -E '^gates: [0-9:]{8} (start|end) (one|two|spec|parity)( pass [0-9]+s)?$' "$WORKDIR/tl-se.err")/$(grep -c '^gates: [0-9:]' "$WORKDIR/tl-se.out" || true)" "8/0"
# --dry-run writes no line and creates neither file.
GATES_TIMELINE="$WORKDIR/tl-dry/timeline.tsv" GATES_PROGRESS="$WORKDIR/tl-dry/progress.txt" CLAUDE_PROJECT_DIR="$TLG" \
    bash "$TLG/.specify/gates/verify.sh" --boundary git --dry-run >/dev/null 2>&1 || true
expect "--dry-run: no timeline or progress file, no directory" "$([[ -e "$WORKDIR/tl-dry" ]] && echo created || echo none)" none
# The library alone: fields stay on one line, an unset variable is a no-op.
TLU="$(
    # shellcheck source=../extension/runtime/lib/timeline.sh disable=SC1091
    source "$REPO_ROOT/extension/runtime/lib/timeline.sh"
    GATES_TIMELINE="$WORKDIR/tl-unit.tsv"
    gates_timeline_init ci
    gates_timeline_line "$(printf 'a\tb')" 1 2 pass "$(printf 'x\ny\rz')"
    printf '%s|' "${GATES_TIMELINE-unset}"
    unset GATES_TL_FILE GATES_PG_FILE
    gates_timeline_line ignored 1 2 pass ""
    gates_progress_start ignored
)"
expect "timeline.sh: the variable is unset after init" "$TLU" "unset|"
expect "timeline.sh: tabs, newlines and returns in fields become spaces" \
    "$(cat "$WORKDIR/tl-unit.tsv")" "a b${TAB}ci${TAB}1${TAB}2${TAB}pass${TAB}x y z"

# --- a walk tool the policy enables but that is not installed ---
# At git and ci the gate fails, whatever its severity, and names the
# install step; at agent it is skipped (a missing tool must not lock the
# agent in), and a run without --boundary keeps the 0.3.6 skip.
echo ""
echo "=== enabled tool not installed ==="
# PATH with each directory that holds <tool> replaced by links to
# everything else in it, so a globally installed linter does not hide the
# case.
path_without() { # <tool>
    local out="" d shadow n=0
    local -a dirs
    IFS=: read -r -a dirs <<<"$PATH"
    for d in "${dirs[@]}"; do
        if [[ -n "$d" && -x "$d/$1" ]]; then
            n=$((n + 1))
            shadow="$WORKDIR/path-without-$1-$n"
            mkdir -p "$shadow"
            ln -s "$d"/* "$shadow"/ 2>/dev/null || true
            rm -f "$shadow/$1"
            d="$shadow"
        fi
        out="$out${out:+:}$d"
    done
    printf '%s\n' "$out"
}
MT_PATH="$(path_without prettier)"
MT="$WORKDIR/missing-tool"
project "$MT" '{ "hooks": { "prettier": { "include": ["**/*.md"], "severity": "warning" }, "verify-quality": { "orchestrator": "none", "severity": "error" } } }'
rm -f "$MT/node_modules"
printf '# Title\n\nBody.\n' >"$MT/README.md"
printf '{ "devDependencies": { "prettier": "3.0.0" } }\n' >"$MT/package.json"
mt_run() { # [flag...]: the report, then EXIT=<code>
    local rc=0
    PATH="$MT_PATH" CLAUDE_PROJECT_DIR="$MT" bash "$MT/.specify/gates/verify.sh" "$@" 2>&1 || rc=$?
    echo "EXIT=$rc"
}
for b in git ci; do
    OUT="$(mt_run --boundary "$b")"
    expect_has "$b: an enabled tool that is not installed fails the run (exit 2)" "$OUT" "EXIT=2"
    expect_has "$b: the failure names the tool and the install step" "$OUT" \
        "  [fail] prettier -- prettier is enabled in the policy but not installed (node_modules/.bin or PATH); install it: npm ci"
done
expect "ci: the attestation entry is a failure with the fixed reason" \
    "$(PATH="$MT_PATH" CLAUDE_PROJECT_DIR="$MT" bash "$MT/.specify/gates/verify.sh" --boundary ci --json 2>/dev/null \
        | jq -r '.attestation.gates[0] | "\(.name):\(.result):\(.reason):\(.checked)"')" \
    "prettier:fail:prettier not installed:0"
OUT="$(mt_run --boundary agent)"
expect_has "agent: still skipped, the run passes (exit 0)" "$OUT" "EXIT=0"
expect_has "agent: reported skipped with the reason" "$OUT" "  [skipped] prettier -- prettier not installed"
OUT="$(mt_run 2>&1)"
expect_has "no --boundary: skipped as in 0.3.6 (exit 0)" "$OUT" "EXIT=0"
# No package.json entry: no install step is claimed.
rm -f "$MT/package.json"
OUT="$(mt_run --boundary ci)"
expect "ci, no package.json: the failure names no install step" \
    "$(grep -c 'not installed (node_modules/.bin or PATH)$' <<<"$OUT")/$(grep -c 'install it:' <<<"$OUT")" "2/0"
# A custom command that runs the walk without --boundary takes the
# boundary of the run it is part of.
jq '.hooks["verify-quality"] = { "orchestrator": "custom", "severity": "error", "custom_command": "bash .specify/gates/verify.sh --walk" }' \
    "$MT/.specify/gates/policy.json" >"$MT/policy.tmp" && mv "$MT/policy.tmp" "$MT/.specify/gates/policy.json"
expect_has "a nested walk at ci fails on the missing tool (exit 2)" "$(mt_run --boundary ci)" "EXIT=2"
expect_has "a nested walk at git fails on the missing tool (exit 2)" "$(mt_run --boundary git)" "EXIT=2"
expect_has "a nested walk at agent skips it (exit 0)" "$(mt_run --boundary agent)" "EXIT=0"
# A walk on this root that no gate command of it started (a fixture walked
# from another run's accept block inherits that run's GATES_BOUNDARY) skips,
# also when started in the root itself.
expect_has "a walk outside a gate command ignores an inherited boundary (exit 0)" \
    "$(cd "$MT" && GATES_BOUNDARY=ci mt_run --walk)" "EXIT=0"
expect_has "a walk from another project's gate command ignores its boundary (exit 0)" \
    "$(GATES_BOUNDARY=ci GATES_GATE_ROOT="$WORKDIR" mt_run --walk)" "EXIT=0"
# The check mode called directly (#370), as a project gate or a custom
# command may: in a gate run at git or ci a missing tool fails it too.
mt_check() { # [VAR=value...]: formatter-dispatch.sh --check on the fixture; the output, then EXIT=<code>
    local rc=0
    env PATH="$MT_PATH" "$@" bash "$MT/.specify/gates/lib/formatter-dispatch.sh" --check \
        --tool prettier --project-root "$MT" 2>&1 || rc=$?
    echo "EXIT=$rc"
}
printf '{ "devDependencies": { "prettier": "3.0.0" } }\n' >"$MT/package.json"
for b in git ci; do
    OUT="$(mt_check GATES_BOUNDARY="$b" GATES_GATE_ROOT="$MT")"
    expect_has "direct --check in a $b gate run: a missing tool fails it (exit 1)" "$OUT" "EXIT=1"
    expect_has "direct --check in a $b gate run: the install step is named" "$OUT" \
        "gates: prettier is enabled in the policy but not installed (node_modules/.bin or PATH); install it: npm ci"
done
expect_has "direct --check in an agent gate run: exit 0" "$(mt_check GATES_BOUNDARY=agent GATES_GATE_ROOT="$MT")" "EXIT=0"
expect_has "direct --check by hand: exit 0" "$(mt_check)" "EXIT=0"
expect_has "direct --check from another project's gate run: exit 0" \
    "$(mt_check GATES_BOUNDARY=ci GATES_GATE_ROOT="$WORKDIR")" "EXIT=0"
mv "$MT/README.md" "$MT/README.txt"
expect_has "direct --check with nothing to check stays 0 at ci" \
    "$(mt_check GATES_BOUNDARY=ci GATES_GATE_ROOT="$MT")" "EXIT=0"
mv "$MT/README.txt" "$MT/README.md"
# Through verify.sh: a project gate that calls the check mode fails at ci
# and passes at agent.
jq '.hooks["verify-quality"] = { "orchestrator": "custom", "severity": "error", "custom_command": "true",
    "gates": { "fmt": { "command": "bash .specify/gates/lib/formatter-dispatch.sh --check --tool prettier --project-root ." } } }' \
    "$MT/.specify/gates/policy.json" >"$MT/policy.tmp" && mv "$MT/policy.tmp" "$MT/.specify/gates/policy.json"
OUT="$(mt_run --boundary ci)"
expect_has "a project gate calling --check fails at ci (exit 2)" "$OUT" "EXIT=2"
expect_has "a project gate calling --check: the gate is named failed" "$OUT" "  [fail] fmt"
expect_has "a project gate calling --check passes at agent" "$(mt_run --boundary agent)" "  [pass] fmt"

echo ""
echo "$PASS passed, $FAIL failed, $SKIP skipped ($TOTAL total)"
[[ "$FAIL" -gt 0 ]] && exit 1
exit 0
