#!/bin/bash
set -euo pipefail

# project.sh end to end (feature 005, US1/#72): a fixture project with the
# extension installed (tests/lib/fixture.sh) is projected, re-projected,
# edited, and half-uninstalled, and each run is checked for its exit code,
# its output, and the files it left behind. The canary suite is skipped
# (GATES_TEST=1 --skip-canary) except in the cases that test the proof.

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=tests/lib/tools.sh
source "$REPO_ROOT/tests/lib/tools.sh"
# shellcheck source=/dev/null
source "$REPO_ROOT/tests/lib/fixture.sh"
export GATES_TEST=1
P=.specify/extensions/gates/runtime/project.sh

PASS=0
FAIL=0
TOTAL=0
ok() { # <name> <command...>
    local name="$1"
    shift
    TOTAL=$((TOTAL + 1))
    if "$@" >/dev/null 2>&1; then
        echo "PASS: $name"
        PASS=$((PASS + 1))
    else
        echo "FAIL: $name"
        FAIL=$((FAIL + 1))
    fi
}
rc_is() { # <name> <expected-rc> <dir> <project.sh args...>: also keeps output in $OUT
    local name="$1" want="$2" dir="$3" rc=0
    shift 3
    OUT="$(cd "$dir" && bash "$P" "$@" 2>&1)" || rc=$?
    TOTAL=$((TOTAL + 1))
    if [[ "$rc" -eq "$want" ]]; then
        echo "PASS: $name"
        PASS=$((PASS + 1))
    else
        echo "FAIL: $name (exit=$rc, expect=$want)"
        printf '%s\n' "$OUT" | sed 's/^/      /'
        FAIL=$((FAIL + 1))
    fi
}
treehash() { # <dir>: content and execute bit of every file outside .git
    (cd "$1" && find . -path ./.git -prune -o -type f -print | LC_ALL=C sort \
        | while IFS= read -r p; do
            printf '%s %s ' "$p" "$([[ -x "$p" ]] && echo x || echo -)"
            cksum <"$p"
        done) | cksum
}
FIXTURES=""
fixture() { # -> new fixture dir in $D
    D="$(fx_project)"
    FIXTURES="$FIXTURES $D"
}
cleanup() {
    local f
    for f in $FIXTURES; do fx_cleanup "$f"; done
}
trap cleanup EXIT

echo "=== fresh projection ==="
fixture
rc_is "dry run exits 0" 0 "$D" --dry-run --skip-canary
ok "dry run lists the writes" grep -q 'write .specify/gates/verify.sh' <<<"$OUT"
ok "dry run wrote nothing" test ! -e "$D/.specify/gates/verify.sh"
ok "check exits 1 when work is pending" bash -c "cd '$D' && ! bash '$P' --check"
rc_is "projection exits 0" 0 "$D" --skip-canary
# shellcheck source=/dev/null
while IFS=$'\t' read -r _ t; do
    ok "projected $t" test -f "$D/$t"
done < <(source "$D/.specify/extensions/gates/runtime/lib/manifest.sh" \
    && gates_projection_table "$D/.specify/extensions/gates/runtime" 1)
for t in .specify/gates/verify.sh .specify/gates/project.sh .specify/gates/lib/policy.sh \
    .specify/gates/hooks/pre-commit .specify/gates/hooks/pre-merge-commit .specify/gates/hooks/commit-msg \
    .claude/hooks/gates/protect-files.sh; do
    ok "executable: $t" test -x "$D/$t"
done
for h in pre-commit pre-merge-commit commit-msg; do
    ok "vendored git hook $h made executable (FR-005a)" test -x "$D/.specify/extensions/gates/runtime/hooks/git/$h"
    ok "stub installed as .git/hooks/$h" cmp -s "$D/.specify/extensions/gates/runtime/hooks/git/stub.sh" "$D/.git/hooks/$h"
    ok ".git/hooks/$h executable" test -x "$D/.git/hooks/$h"
done
ok "manifest header" grep -q '^# spec-gates-manifest v1 version=' "$D/.specify/gates/.projected.sha256"
ok "manifest verifies against the tree" bash -c "cd '$D' && tail -n +2 .specify/gates/.projected.sha256 | { sha256sum -c --quiet 2>/dev/null || shasum -a 256 -c --quiet; }"
ok ".runtime-version recorded" test -s "$D/.specify/gates/.runtime-version"
ok "attestations ignored" grep -qxF attestations.jsonl "$D/.specify/gates/.gitignore"
ok "the gate lock ignored (#263)" grep -qxF .lock/ "$D/.specify/gates/.gitignore"
ok "the per-gate failure output ignored" grep -qxF output/ "$D/.specify/gates/.gitignore"
# An upgrade from a release that listed only the log adds the lock and the
# output directory on lines of their own, also after a last line without
# its newline.
GI_SAVED="$(cat "$D/.specify/gates/.gitignore")"
printf 'attestations.jsonl' >"$D/.specify/gates/.gitignore"
rc_is "an upgrade adds the missing ignore lines" 0 "$D" --skip-canary
ok "the plan names the added lines" grep -qF 'add .lock/ output/ to .specify/gates/.gitignore' <<<"$OUT"
ok "every ignore line is a whole line" \
    test "$(cat "$D/.specify/gates/.gitignore")" == "attestations.jsonl
.lock/
output/"
# A 0.5.0 projection (log and lock) is pending until re-projected.
printf 'attestations.jsonl\n.lock/\n' >"$D/.specify/gates/.gitignore"
rc_is "--check: a missing output/ line is pending work" 1 "$D" --check
ok "--check names the output/ line" grep -qF 'add output/ to .specify/gates/.gitignore' <<<"$OUT"
printf '%s\n' "$GI_SAVED" >"$D/.specify/gates/.gitignore"
ok "settings carry the protect-files hook" jq -e '[.hooks.PreToolUse[].hooks[].command] | any(test("protect-files"))' "$D/.claude/settings.json"
ok "policy.json untouched" grep -qx '{ "hooks": {} }' "$D/.specify/gates/policy.json"

echo ""
echo "=== no git binary (#122) ==="
# Without git the note must say git is missing, not "run git init". PATH
# is a shim dir with every tool project.sh uses except git.
fixture
NOGIT="$D/../nogit-path-$$"
mkdir -p "$NOGIT"
for t in bash sh cat grep sed awk head tail tr wc cut sort uniq env mkdir cp mv rm ln \
    mktemp dirname basename date find chmod touch jq cmp sha256sum shasum perl python3; do
    _tb="$(gates_test_bin "$t")" && [[ -n "$_tb" ]] && ln -sf "$_tb" "$NOGIT/$t"
done
OUT="$(cd "$D" && PATH="$NOGIT" bash "$P" --dry-run --skip-canary 2>&1)" || true
ok "no git: says git is not installed" grep -q 'git is not installed: the git boundary is not wired' <<<"$OUT"
ok "no git: does not send the user to git init" bash -c "! grep -q 'after git init' <<<\"\$1\"" _ "$OUT"
# --check promises exit 1 when work is pending; an unwired git boundary is
# pending work, not "nothing to do" (#172).
rc_is "projected with git" 0 "$D" --skip-canary
rc_is "--check with git: current" 0 "$D" --check
rc=0
OUT="$(cd "$D" && PATH="$NOGIT" bash "$P" --check 2>&1)" || rc=$?
ok "no git: --check exits 1" test "$rc" -eq 1
ok "no git: --check says the git boundary is not wired" grep -q 'git is not installed: the git boundary is not wired' <<<"$OUT"
rc=0
(cd "$D" && PATH="$NOGIT" bash "$P" --check --no-git-hooks >/dev/null 2>&1) || rc=$?
ok "no git, --no-git-hooks: --check exits 0" test "$rc" -eq 0
rm -rf "$NOGIT"

echo ""
echo "=== git refuses the repository: dubious ownership (#203) ==="
# GIT_TEST_ASSUME_DIFFERENT_OWNER makes git treat the repository as owned
# by another user, exactly as it would for a checkout another uid made.
fixture
if ! (cd "$D" && GIT_TEST_ASSUME_DIFFERENT_OWNER=1 git rev-parse --git-dir >/dev/null 2>&1); then
    rc_is "projected before git refuses it" 0 "$D" --skip-canary
    rc=0
    OUT="$(cd "$D" && GIT_TEST_ASSUME_DIFFERENT_OWNER=1 bash "$P" --skip-canary 2>&1)" || rc=$?
    ok "dubious ownership: the run exits 1" test "$rc" -eq 1
    ok "dubious ownership: the cause is named" grep -q 'git refuses this repository: dubious ownership' <<<"$OUT"
    ok "dubious ownership: the safe.directory fix is printed" grep -qF "git config --global --add safe.directory '$D'" <<<"$OUT"
    ok "dubious ownership: not reported as a missing work tree" bash -c "! grep -q 'not a git work tree' <<<\"\$1\"" _ "$OUT"
    rc=0
    OUT="$(cd "$D" && GIT_TEST_ASSUME_DIFFERENT_OWNER=1 bash "$P" --check 2>&1)" || rc=$?
    ok "dubious ownership: --check exits 1" test "$rc" -eq 1
    ok "dubious ownership: --check names the cause" grep -q 'dubious ownership' <<<"$OUT"
    rc_is "git accepting it again: --check passes" 0 "$D" --check
else
    echo "SKIP: this git ignores GIT_TEST_ASSUME_DIFFERENT_OWNER"
fi

echo ""
echo "=== vendored modes ==="
# The fixture has the modes Spec Kit's extraction produces: every *.sh
# executable, the two extension-less git hooks not. Projection may fix
# those two and must change no other mode in the vendored copy.
fixture
vmodes() { (cd "$D/.specify/extensions/gates" && find . -type f -print | LC_ALL=C sort \
    | while IFS= read -r p; do [[ -x "$p" ]] && echo "x $p" || echo "- $p"; done); }
before="$(vmodes)"
rc_is "projection for the mode check" 0 "$D" --skip-canary
changed="$({ diff <(printf '%s\n' "$before") <(vmodes) || true; } | { grep '^>' || true; } | sed 's/^> x //' | LC_ALL=C sort | tr '\n' ' ')"
ok "only the git hooks changed mode" test "$changed" = "./runtime/hooks/git/commit-msg ./runtime/hooks/git/pre-commit ./runtime/hooks/git/pre-merge-commit "

echo ""
echo "=== idempotence ==="
before="$(treehash "$D")"
rc_is "second run exits 0" 0 "$D" --skip-canary
ok "second run says no changes" grep -q 'no changes' <<<"$OUT"
ok "second run changed nothing" test "$before" = "$(treehash "$D")"
ok "check exits 0 when current" bash -c "cd '$D' && bash '$P' --check"

echo ""
echo "=== settings merge keeps user entries ==="
fixture
mkdir -p "$D/.claude"
# shellcheck disable=SC2016  # the literal $CLAUDE_PROJECT_DIR is the settings value
printf '%s' '{"permissions":{"allow":["Bash(ls)"]},"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"my-own-hook.sh"},{"type":"command","command":"$CLAUDE_PROJECT_DIR/.claude/hooks/gates/validate-bash.sh"}]}]}}' \
    >"$D/.claude/settings.json"
rc_is "projection with existing settings" 0 "$D" --skip-canary
ok "user permission kept" jq -e '.permissions.allow == ["Bash(ls)"]' "$D/.claude/settings.json"
ok "user hook kept first" jq -e '.hooks.PreToolUse[0].hooks[0].command == "my-own-hook.sh"' "$D/.claude/settings.json"
ok "already-wired command not duplicated" jq -e '[.hooks.PreToolUse[].hooks[].command | select(test("validate-bash"))] | length == 1' "$D/.claude/settings.json"
ok "missing gates hooks appended" jq -e '[.hooks.PreToolUse[].hooks[].command] | any(test("protect-files"))' "$D/.claude/settings.json"
fixture
rc_is "--no-agent-hooks" 0 "$D" --skip-canary --no-agent-hooks
ok "--no-agent-hooks writes no agent hooks" test ! -e "$D/.claude/hooks/gates"
ok "--no-agent-hooks leaves settings alone" test ! -e "$D/.claude/settings.json"

OUT="$(cd "$D" && bash .specify/gates/project.sh --check --no-agent-hooks 2>&1)" && rc=0 || rc=$?
ok "projected copy --check keeps the caller's flags" test "$rc" -eq 0

# The projected copy takes every option and hands it on (#315): a hold
# and the lint ignores reach the installed copy, which does the work.
printf '# local hardening\n' >>"$D/.specify/gates/verify.sh"
printf '\n# newer upstream\n' >>"$D/.specify/extensions/gates/runtime/verify.sh"
printf 'node_modules\n' >"$D/.prettierignore"
OUT="$(cd "$D" && bash .specify/gates/project.sh --skip-canary --no-agent-hooks \
    --keep-local ./.specify/gates/verify.sh --add-lint-ignores 2>&1)" && rc=0 || rc=$?
ok "projected copy runs --keep-local and --add-lint-ignores" test "$rc" -eq 0
ok "projected copy: the local edit is kept" grep -q '^# local hardening' "$D/.specify/gates/verify.sh"
ok "projected copy: the hold is recorded" grep -qxF .specify/gates/verify.sh "$D/.specify/gates/.upgrade-holds"
ok "projected copy: the lint ignores are added" grep -qxF .specify/extensions/ "$D/.prettierignore"

echo ""
echo "=== local edits ==="
fixture
rc_is "initial projection" 0 "$D" --skip-canary
printf '# local hardening\n' >>"$D/.specify/gates/verify.sh"
printf '\n# newer upstream\n' >>"$D/.specify/extensions/gates/runtime/verify.sh"
printf '\n# newer upstream\n' >>"$D/.specify/extensions/gates/runtime/canary.sh"
edited="$(cksum <"$D/.specify/gates/verify.sh")"
pristine="$(cksum <"$D/.specify/gates/canary.sh")"
rc_is "edited file -> exit 3" 3 "$D" --skip-canary
ok "conflict names the file" grep -q '.specify/gates/verify.sh' <<<"$OUT"
ok "conflict names both flags" bash -c "grep -q -- --take-upstream <<<\"\$1\" && grep -q -- --keep-local <<<\"\$1\"" _ "$OUT"
ok "edited file untouched" test "$edited" = "$(cksum <"$D/.specify/gates/verify.sh")"
ok "nothing else written either" test "$pristine" = "$(cksum <"$D/.specify/gates/canary.sh")"
rc_is "--keep-local resolves" 0 "$D" --skip-canary --keep-local .specify/gates/verify.sh
ok "kept file untouched" test "$edited" = "$(cksum <"$D/.specify/gates/verify.sh")"
ok "kept file added to holds" grep -qxF .specify/gates/verify.sh "$D/.specify/gates/.upgrade-holds"
ok "pristine file upgraded" grep -q 'newer upstream' "$D/.specify/gates/canary.sh"
rc_is "held file stays held on the next run" 0 "$D" --skip-canary
ok "held file reported" grep -q 'held (never overwritten' <<<"$OUT"
fixture
rc_is "initial projection" 0 "$D" --skip-canary
printf '# local\n' >>"$D/.specify/gates/doctor.sh"
rc_is "--take-upstream resolves" 0 "$D" --skip-canary --take-upstream .specify/gates/doctor.sh
ok "taken file equals upstream" cmp -s "$D/.specify/extensions/gates/runtime/doctor.sh" "$D/.specify/gates/doctor.sh"
rm -f "$D/.specify/gates/contract.sh"
rc_is "deleted projected file -> exit 3" 3 "$D" --skip-canary
rc_is "a path outside the table is refused" 2 "$D" --skip-canary --take-upstream src/app.ts

echo ""
echo "=== holds: release, deletions, path forms (#132) ==="
fixture
rc_is "initial projection" 0 "$D" --skip-canary
printf '# local\n' >>"$D/.specify/gates/doctor.sh"
rc_is "a ./-prefixed path is accepted" 0 "$D" --skip-canary --keep-local ./.specify/gates/doctor.sh
ok "the hold records the path without ./" grep -qxF .specify/gates/doctor.sh "$D/.specify/gates/.upgrade-holds"
rc_is "--take-upstream on a held file resolves" 0 "$D" --skip-canary --take-upstream .specify/gates/doctor.sh
ok "the held file now equals upstream" cmp -s "$D/.specify/extensions/gates/runtime/doctor.sh" "$D/.specify/gates/doctor.sh"
ok "the hold is released" bash -c "! grep -qxF .specify/gates/doctor.sh '$D/.specify/gates/.upgrade-holds'"
printf '# local\n' >>"$D/.specify/gates/doctor.sh"
rc_is "the same path for both flags is refused" 2 "$D" --skip-canary --keep-local .specify/gates/doctor.sh --take-upstream .specify/gates/doctor.sh
ok "the refusal says to choose" grep -q 'choose one' <<<"$OUT"
rc_is "a path with a space is one path, not two" 2 "$D" --skip-canary --keep-local ".specify/gates/no such file.sh"
ok "the refusal names the whole path" grep -q 'no such file.sh is not a projected file' <<<"$OUT"
rm -f "$D/.specify/gates/contract.sh"
before="$(treehash "$D")"
rc_is "a deletion cannot be held (#168)" 2 "$D" --skip-canary --keep-local .specify/gates/doctor.sh --keep-local .specify/gates/contract.sh
ok "the refusal says why and how to restore" bash -c "grep -q 'A deletion cannot be held' <<<\"\$1\" && grep -q -- '--take-upstream .specify/gates/contract.sh' <<<\"\$1\"" _ "$OUT"
ok "nothing was written" test "$before" = "$(treehash "$D")"
rm -f "$D/.claude/hooks/gates/protect-files.sh"
rc_is "a deleted agent hook cannot be held" 2 "$D" --skip-canary --keep-local .claude/hooks/gates/protect-files.sh
ok "the hook is not recorded as held" bash -c "! grep -qxF .claude/hooks/gates/protect-files.sh '$D/.specify/gates/.upgrade-holds'"
rc_is "--take-upstream restores the deleted files" 0 "$D" --skip-canary --take-upstream .specify/gates/contract.sh --take-upstream .claude/hooks/gates/protect-files.sh --take-upstream .specify/gates/doctor.sh
ok "the hook is back" cmp -s "$D/.specify/extensions/gates/runtime/hooks/claude/protect-files.sh" "$D/.claude/hooks/gates/protect-files.sh"
# A holds file written before #168 may already hold a deletion.
printf '.claude/hooks/gates/protect-files.sh\n.specify/gates/lib/attest.sh\n' >>"$D/.specify/gates/.upgrade-holds"
rm -f "$D/.claude/hooks/gates/protect-files.sh" "$D/.specify/gates/lib/attest.sh"
rc_is "an existing held deletion fails the run" 1 "$D" --skip-canary
ok "it names each file and the fix" bash -c "grep -q 'held files that do not exist' <<<\"\$1\" && grep -q '^project:   .specify/gates/lib/attest.sh\$' <<<\"\$1\" && grep -q -- '--take-upstream <path>' <<<\"\$1\"" _ "$OUT"
rc_is "--check fails on a held deletion" 1 "$D" --check
rc_is "--take-upstream restores a held deletion" 0 "$D" --skip-canary --take-upstream .claude/hooks/gates/protect-files.sh --take-upstream .specify/gates/lib/attest.sh
ok "the library is back" cmp -s "$D/.specify/extensions/gates/runtime/lib/attest.sh" "$D/.specify/gates/lib/attest.sh"
ok "and both holds are released" bash -c "! grep -qE 'protect-files|attest' '$D/.specify/gates/.upgrade-holds'"
# A file emptied to 0 bytes turns its check off like a deletion (#203).
: >"$D/.claude/hooks/gates/protect-files.sh"
rc_is "an emptied agent hook cannot be held" 2 "$D" --skip-canary --keep-local .claude/hooks/gates/protect-files.sh
ok "the refusal says the file is empty" grep -q 'it is missing or empty' <<<"$OUT"
ok "the emptied hook is not recorded as held" bash -c "! grep -qxF .claude/hooks/gates/protect-files.sh '$D/.specify/gates/.upgrade-holds'"
rc_is "--take-upstream restores the emptied hook" 0 "$D" --skip-canary --take-upstream .claude/hooks/gates/protect-files.sh
printf '.specify/gates/lib/attest.sh\n' >>"$D/.specify/gates/.upgrade-holds"
: >"$D/.specify/gates/lib/attest.sh"
rc_is "an existing hold on an emptied file fails the run" 1 "$D" --skip-canary
ok "it names the emptied file" bash -c "grep -q 'held files that do not exist or are empty' <<<\"\$1\" && grep -q '^project:   .specify/gates/lib/attest.sh\$' <<<\"\$1\"" _ "$OUT"
rc_is "--check fails on an emptied held file" 1 "$D" --check
rc_is "--take-upstream restores the emptied held file" 0 "$D" --skip-canary --take-upstream .specify/gates/lib/attest.sh
chmod -x "$D/.specify/gates/verify.sh"
rc_is "a lost execute bit is planned" 0 "$D" --skip-canary --dry-run
ok "the plan names the file" grep -q 'restore the execute bit on .specify/gates/verify.sh' <<<"$OUT"
printf '9.9.9\n' >"$D/.specify/gates/.runtime-version"
rc_is "a wrong version marker is planned" 0 "$D" --skip-canary --dry-run
ok "the plan says what the marker claimed" grep -q 'runtime-version said 9.9.9' <<<"$OUT"

echo ""
echo "=== upgrading a 0.3.x projection (no manifest) ==="
# Project v0.3.6's files the way 0.3.6 did (no manifest), then upgrade:
# the known-release table must recognize every untouched file (#70).
old036() { # <dir>: lay down v0.3.6's projected files and its version marker
    local x="$1/.old036" s t
    mkdir -p "$x"
    git -C "$REPO_ROOT" archive v0.3.6 extension/runtime | tar -x -C "$x"
    while IFS=$'\t' read -r s t; do
        mkdir -p "$(dirname "$1/$t")"
        cp "$x/extension/runtime/$s" "$1/$t"
    done < <(gates_projection_table "$x/extension/runtime" 1)
    rm -rf "$x"
    printf '0.3.6\n' >"$1/.specify/gates/.runtime-version"
}
# shellcheck source=/dev/null
source "$REPO_ROOT/extension/runtime/lib/manifest.sh"
if git -C "$REPO_ROOT" rev-parse -q --verify v0.3.6 >/dev/null; then
    fixture
    old036 "$D"
    rc_is "untouched 0.3.6 projection upgrades without conflicts" 0 "$D" --skip-canary
    ok "upgraded files equal the new release" cmp -s "$D/.specify/extensions/gates/runtime/doctor.sh" "$D/.specify/gates/doctor.sh"
    ok "manifest written by the upgrade" test -f "$D/.specify/gates/.projected.sha256"
    fixture
    old036 "$D"
    printf '# local hardening\n' >>"$D/.specify/gates/hooks/pre-commit"
    rc_is "one edited 0.3.6 file -> exit 3" 3 "$D" --skip-canary
    ok "only the edited file is listed" test "$(grep -c '^project:   \.' <<<"$OUT")" -eq 1
    ok "the edited file is the one listed" grep -q '^project:   .specify/gates/hooks/pre-commit$' <<<"$OUT"
else
    TOTAL=$((TOTAL + 1)); FAIL=$((FAIL + 1))
    echo "FAIL: tag v0.3.6 not present (fetch tags: git fetch --tags)"
fi

echo ""
echo "=== holds and CI drift ==="
fixture
rc_is "initial projection" 0 "$D" --skip-canary
rc_is "--keep-local on an unedited file holds it" 0 "$D" --skip-canary --keep-local .specify/gates/doctor.sh
ok "hold recorded" grep -qxF .specify/gates/doctor.sh "$D/.specify/gates/.upgrade-holds"
# Doctor fails on a stale hold, so project.sh does too (#203).
rc_is "a hold equal to upstream is stale and fails the run" 1 "$D" --skip-canary
ok "stale hold named" bash -c "grep -A1 'FAILED: stale holds' <<<\"\$1\" | grep -q '.specify/gates/doctor.sh'" _ "$OUT"
rc_is "--check fails on a stale hold" 1 "$D" --check
ok "--check names the stale hold" grep -q 'FAILED: stale holds' <<<"$OUT"
sed -i.bak '/^\.specify\/gates\/doctor\.sh$/d' "$D/.specify/gates/.upgrade-holds" && rm -f "$D/.specify/gates/.upgrade-holds.bak"
rc_is "with the stale hold removed, --check passes" 0 "$D" --check
rc_is "--keep-local on a missing file is refused" 2 "$D" --skip-canary --keep-local .specify/gates/nope.sh
mkdir -p "$D/.github/workflows"
printf 'on: push\njobs:\n  g:\n    steps:\n      - run: bash .specify/gates/verify.sh --boundary ci\n      - run: bash .specify/gates/canary.sh\n' \
    >"$D/.github/workflows/gates.yml"
rc_is "CI drift is reported" 0 "$D" --skip-canary
ok "the missing pr step is named" grep -q '^project:   pr$' <<<"$OUT"
ok "the pipeline file is named without a stray space (#215)" grep -qF 'the CI pipeline (.github/workflows/gates.yml) lacks' <<<"$OUT"
# The missing pr step comes with the step on its own, for the platform the
# gates run on (#235); the pipeline file is not written.
ok "the pr step on its own is printed" grep -qF 'project:   the pr step on its own (github), without the rest of the template:' <<<"$OUT"
# shellcheck disable=SC2016  # the needle is literal snippet text
ok "it runs the base revision's pr-check.sh" grep -qF 'project:           GATES_RUNTIME_DIR="$rt/.specify/gates" bash "$rt/.specify/gates/pr-check.sh"' <<<"$OUT"
ok "the pipeline file is not changed" bash -c "! grep -q pr-check '$D/.github/workflows/gates.yml'"
SNIP="$(sed -n 's/^project:     //p' <<<"$OUT")"
ok "the printed step is the shipped snippet" test "$SNIP" = "$(gates_ci_pr_snippet github)"
printf 'ci:pr  # no PRs in this repo\n' >>"$D/.specify/gates/.upgrade-holds"
rc_is "an acknowledged omission is not reported" 0 "$D" --skip-canary
ok "no drift reported after ci:pr" bash -c "! grep -q 'lacks these template steps' <<<\"\$1\"" _ "$OUT"
# A held step is named with the check CI gives up (#235).
ok "a ci:pr hold says what it gives up" grep -qF "project: [rec] CI step 'pr' held (ci:pr in .specify/gates/.upgrade-holds): PR titles, descriptions and Protected-Change declarations are not checked in CI" <<<"$OUT"
ok "and still prints the pr step on its own" grep -qF 'project:   the pr step on its own (github)' <<<"$OUT"
rc_is "--check reports the held step too" 0 "$D" --check
ok "--check names what ci:pr gives up" grep -qF "project: [rec] CI step 'pr' held" <<<"$OUT"
printf 'ci:canary\n' >>"$D/.specify/gates/.upgrade-holds"
rc_is "a hold for a step that runs is not reported as held" 0 "$D" --check
ok "no held line for the running canary step" bash -c "! grep -qF \"CI step 'canary' held\" <<<\"\$1\"" _ "$OUT"
fixture
printf '#!/bin/sh\necho mine\n' >"$D/.git/hooks/pre-commit"
chmod +x "$D/.git/hooks/pre-commit"
rc_is "projection with a foreign hook" 1 "$D" --skip-canary
OUT="$(cd "$D" && bash "$P" --check 2>&1)" && rc=0 || rc=$?
ok "--check exits 1 while a git hook is unwired" test "$rc" -eq 1

echo ""
echo "=== hooks.local.d and policy notices (#71) ==="
fixture
rc_is "initial projection" 0 "$D" --skip-canary
mkdir -p "$D/.specify/gates/hooks.local.d/validate-bash"
printf 'exit 0\n' >"$D/.specify/gates/hooks.local.d/validate-bash/10-mine.sh"
localsum="$(cksum <"$D/.specify/gates/hooks.local.d/validate-bash/10-mine.sh")"
printf '\n# newer upstream\n' >>"$D/.specify/extensions/gates/runtime/verify.sh"
rc_is "upgrade with local rules present" 0 "$D" --skip-canary
ok "local rule untouched" test "$localsum" = "$(cksum <"$D/.specify/gates/hooks.local.d/validate-bash/10-mine.sh")"
ok "local rule not reported" bash -c "! grep -q hooks.local.d <<<\"\$1\"" _ "$OUT"
ok "local rule not in the manifest" bash -c "! grep -q hooks.local.d '$D/.specify/gates/.projected.sha256'"
fixture
sed -i.b 's/^  version: .*/  version: "0.4.0"/' "$D/.specify/extensions/gates/extension.yml" && rm -f "$D/.specify/extensions/gates/extension.yml.b"
fx_registry "$D" 0.4.0
printf '0.3.6\n' >"$D/.specify/gates/.runtime-version"
polsum="$(cksum <"$D/.specify/gates/policy.json")"
rc_is "upgrade from 0.3.6 lists new policy settings" 0 "$D" --skip-canary
ok "the new setting is named" grep -q 'git.block_bulk_staging (since 0.4.0, default false)' <<<"$OUT"
ok "policy.json unchanged" test "$polsum" = "$(cksum <"$D/.specify/gates/policy.json")"
fixture
sed -i.b 's/^  version: .*/  version: "0.4.0"/' "$D/.specify/extensions/gates/extension.yml" && rm -f "$D/.specify/extensions/gates/extension.yml.b"
fx_registry "$D" 0.4.0
printf '0.3.6\n' >"$D/.specify/gates/.runtime-version"
printf '{ "hooks": {}, "git": { "block_bulk_staging": false } }\n' >"$D/.specify/gates/policy.json"
rc_is "a setting the policy already has is not listed" 0 "$D" --skip-canary
ok "no notice for a set key" bash -c "! grep -q 'new policy settings' <<<\"\$1\"" _ "$OUT"
fixture
rc_is "a fresh install lists no settings" 0 "$D" --skip-canary
ok "no notice on a fresh install" bash -c "! grep -q 'new policy settings' <<<\"\$1\"" _ "$OUT"

echo ""
echo "=== callers without --boundary (#216) ==="
fixture
printf '{\n  "scripts": {\n    "gates": "bash .specify/gates/verify.sh",\n    "gates:ci": "bash .specify/gates/verify.sh --boundary ci"\n  }\n}\n' >"$D/package.json"
printf 'gates:\n\tbash .specify/gates/verify.sh \\\n\t  --boundary git\nold:\n\tbash .specify/gates/verify.sh --json\n' >"$D/Makefile"
rc_is "dry run with callers that omit --boundary" 0 "$D" --dry-run --skip-canary
ok "the notice is printed" grep -q 'these callers run verify.sh without --boundary' <<<"$OUT"
ok "it names the package.json script" grep -qx 'project:   package.json:3' <<<"$OUT"
ok "it names the Makefile recipe" grep -qx 'project:   Makefile:5' <<<"$OUT"
ok "it names the fix" grep -qF 'add --boundary agent|git|ci to each' <<<"$OUT"
ok "a script with --boundary is not named" bash -c "! grep -q 'package.json:4' <<<\"\$1\"" _ "$OUT"
ok "a continued --boundary is not named" bash -c "! grep -q 'Makefile:2' <<<\"\$1\"" _ "$OUT"
rc_is "the full run prints it too" 0 "$D" --skip-canary
ok "full run: notice printed" grep -qx 'project:   package.json:3' <<<"$OUT"
fixture
rc_is "no callers, no notice" 0 "$D" --skip-canary
ok "no notice without callers" bash -c "! grep -q 'without --boundary' <<<\"\$1\"" _ "$OUT"

echo ""
echo "=== lint scope (#73) ==="
fixture
rc_is "no prettier in the repo: nothing reported" 0 "$D" --skip-canary
ok "no .prettierignore advice without prettier" bash -c "! grep -q prettierignore <<<\"\$1\"" _ "$OUT"
fixture
printf '{ "devDependencies": { "prettier": "3.3.3" } }\n' >"$D/package.json"
printf 'dist/' >"$D/.prettierignore"
rc_is "prettier in package.json: missing ignores reported" 0 "$D" --skip-canary
ok "each vendored path is named" bash -c "grep -q '^project:   .specify/extensions/\$' <<<\"\$1\" && grep -q '^project:   .claude/hooks/gates/\$' <<<\"\$1\"" _ "$OUT"
ok ".prettierignore untouched without the flag" test "$(cat "$D/.prettierignore")" = "dist/"
rc_is "--add-lint-ignores appends them" 0 "$D" --skip-canary --add-lint-ignores
ok "existing entry kept, last line not run together" grep -qx 'dist/' "$D/.prettierignore"
ok "all three paths added" test "$(grep -cE '^(\.specify/gates/|\.specify/extensions/|\.claude/hooks/gates/)$' "$D/.prettierignore")" -eq 3
rc_is "next run is quiet" 0 "$D" --skip-canary
ok "nothing reported once ignored" bash -c "! grep -q prettierignore <<<\"\$1\"" _ "$OUT"
before="$(cksum <"$D/.prettierignore")"
rc_is "--add-lint-ignores again changes nothing" 0 "$D" --skip-canary --add-lint-ignores
ok ".prettierignore unchanged on the second add" test "$before" = "$(cksum <"$D/.prettierignore")"
# A parent directory entry excludes the vendored paths too (#217).
printf '.specify/\n.claude/\n' >"$D/.prettierignore"
rc_is "parent directory entries: quiet" 0 "$D" --skip-canary
ok "parent entries cover all three paths" bash -c "! grep -q prettierignore <<<\"\$1\"" _ "$OUT"
before="$(cksum <"$D/.prettierignore")"
rc_is "--add-lint-ignores under parent entries" 0 "$D" --skip-canary --add-lint-ignores
ok "no redundant lines under parent entries" test "$before" = "$(cksum <"$D/.prettierignore")"
printf '.specify/**\n/.claude/hooks\n' >"$D/.prettierignore"
rc_is "glob and rooted parent entries: quiet" 0 "$D" --skip-canary
ok ".specify/** and /.claude/hooks cover the paths" bash -c "! grep -q prettierignore <<<\"\$1\"" _ "$OUT"
printf '.specify/memory/\nxspecify/\n.claude/\n' >"$D/.prettierignore"
rc_is "a sibling or look-alike entry is no parent" 0 "$D" --skip-canary
ok "uncovered .specify paths still named" bash -c "grep -q '^project:   .specify/gates/\$' <<<\"\$1\" && grep -q '^project:   .specify/extensions/\$' <<<\"\$1\"" _ "$OUT"
ok "the covered .claude path is not named" bash -c "! grep -q '^project:   .claude/hooks/gates/\$' <<<\"\$1\"" _ "$OUT"
# CRLF line endings (a file saved on Windows) still match (#226).
printf '.specify/\r\n.claude/\r\n' >"$D/.prettierignore"
rc_is "CRLF .prettierignore entries: quiet" 0 "$D" --skip-canary
ok "CRLF parent entries cover all three paths" bash -c "! grep -q prettierignore <<<\"\$1\"" _ "$OUT"
before="$(cksum <"$D/.prettierignore")"
rc_is "--add-lint-ignores under CRLF entries" 0 "$D" --skip-canary --add-lint-ignores
ok "no duplicate lines added under CRLF entries" test "$before" = "$(cksum <"$D/.prettierignore")"

echo ""
echo "=== git probe in the proof (#74) ==="
fixture
rc_is "projection proves both git hooks" 0 "$D" --skip-canary
ok "pre-commit probe reported" grep -q 'git probe: pre-commit reaches the gates hook' <<<"$OUT"
ok "commit-msg probe reported" grep -q 'git probe: commit-msg reaches the gates hook' <<<"$OUT"
# A locally edited hook that no longer answers the probe (still valid bash).
sed 's/GATES_PROBE:-/GATES_PROBE_OFF:-/' "$D/.specify/gates/hooks/commit-msg" >"$D/cm.tmp"
cp "$D/cm.tmp" "$D/.specify/gates/hooks/commit-msg"
rc_is "a projected hook that cannot answer fails the proof" 1 "$D" --skip-canary --keep-local .specify/gates/hooks/commit-msg
ok "the failing hook is named" grep -q 'FAILED: git probe: git runs .git/hooks/commit-msg, but it does not reach the gates commit-msg hook' <<<"$OUT"

echo ""
echo "=== hook managers (#74b) ==="
# yamlq <file> <js-expression over doc>: parse the YAML with js-yaml (from the
# pinned toolchain) and print the expression; empty when node is missing.
JSYAML="$REPO_ROOT/node_modules/js-yaml"
yamlq() {
    [[ -d "$JSYAML" ]] && command -v node >/dev/null 2>&1 || return 0
    node -e "const y=require('$JSYAML');const doc=y.load(require('fs').readFileSync(process.argv[1],'utf8'));console.log($2)" "$1"
}
have_yaml() { [[ -d "$JSYAML" ]] && command -v node >/dev/null 2>&1; }

# husky 9 layout: generated shims in .husky/_ (core.hooksPath), the user's
# scripts in .husky/<hook>. The shim records that it ran.
fixture
mkdir -p "$D/.husky/_"
for h in pre-commit pre-merge-commit commit-msg; do
    # shellcheck disable=SC2016  # literal script or message text
    printf '#!/bin/sh\ntouch "$(git rev-parse --show-toplevel)/ran.txt"\ns="$(dirname "$(dirname "$0")")/$(basename "$0")"\n[ -f "$s" ] || exit 0\nsh -e "$s" "$@"\n' >"$D/.husky/_/$h"
    chmod +x "$D/.husky/_/$h"
done
printf 'npm test\n' >"$D/.husky/pre-commit"
git -C "$D" config core.hooksPath .husky/_
shims="$(cat "$D/.husky/_/pre-commit" "$D/.husky/_/commit-msg" | cksum)"
rc_is "husky without --wire-manager -> exit 1" 1 "$D" --skip-canary
ok "husky: the entry and file are printed" grep -q 'pre-commit: add to .husky/pre-commit' <<<"$OUT"
ok "husky: .husky/pre-commit untouched without the flag" test "$(cat "$D/.husky/pre-commit")" = "npm test"
rc_is "husky with --wire-manager" 0 "$D" --skip-canary --wire-manager
ok "husky: user script keeps its line and gains the call-through" bash -c "head -n 1 '$D/.husky/pre-commit' | grep -qx 'npm test' && grep -qF '.specify/gates/hooks/pre-commit' '$D/.husky/pre-commit'"
ok "husky: commit-msg script created with the call-through" grep -qF '.specify/gates/hooks/commit-msg' "$D/.husky/commit-msg"
ok "husky: generated shims untouched" test "$shims" = "$(cat "$D/.husky/_/pre-commit" "$D/.husky/_/commit-msg" | cksum)"
ok "husky: nothing written into .git/hooks" bash -c "! ls '$D/.git/hooks' | grep -qx pre-commit"
ok "husky: the hooks were checked statically, not run" test ! -e "$D/ran.txt"
rc_is "husky: a second run changes nothing" 0 "$D" --skip-canary --wire-manager
ok "husky: still one call-through line" test "$(grep -cF '.specify/gates/hooks/pre-commit' "$D/.husky/pre-commit")" -eq 1
# A call-through whose status is masked is not wiring (#202): the entry is
# still planned, and --wire-manager appends the whole command.
# shellcheck disable=SC2016  # the husky script is written literally
printf 'npm test\nbash .specify/gates/hooks/pre-commit "$@" || true\n' >"$D/.husky/pre-commit"
rc_is "husky: a masked call-through -> exit 1" 1 "$D" --skip-canary
ok "husky: the masked call-through is planned again" grep -q 'pre-commit: add to .husky/pre-commit' <<<"$OUT"
rc_is "husky: --wire-manager wires past the masked line" 0 "$D" --skip-canary --wire-manager
# shellcheck disable=SC2016  # the expected line is literal
ok "husky: the whole command was appended" test "$(tail -n 1 "$D/.husky/pre-commit")" = 'bash "$(git rev-parse --show-toplevel)/.specify/gates/hooks/pre-commit" "$@"'

# husky 8 layout (#159): core.hooksPath=.husky, so git runs .husky/<hook>
# itself and skips one without the execute bit. A created script is
# executable; an existing one git would skip fails the git check.
fixture
mkdir -p "$D/.husky"
printf 'npm test\n' >"$D/.husky/pre-commit"
chmod +x "$D/.husky/pre-commit"
git -C "$D" config core.hooksPath .husky
rc_is "husky 8 with --wire-manager" 0 "$D" --skip-canary --wire-manager
ok "husky 8: created commit-msg script is executable" test -x "$D/.husky/commit-msg"
ok "husky 8: created pre-merge-commit script is executable" test -x "$D/.husky/pre-merge-commit"
ok "husky 8: the static check passes" grep -q 'git check (static): another tool owns commit-msg and calls the gates hook' <<<"$OUT"
fixture
mkdir -p "$D/.husky"
printf 'npm test\n' >"$D/.husky/pre-commit"
chmod 644 "$D/.husky/pre-commit"
git -C "$D" config core.hooksPath .husky
rc_is "husky 8: appended to a non-executable script -> exit 1" 1 "$D" --skip-canary --wire-manager
ok "husky 8: the call-through was appended" grep -qF '.specify/gates/hooks/pre-commit' "$D/.husky/pre-commit"
ok "husky 8: the user's file keeps its mode" test ! -x "$D/.husky/pre-commit"
ok "husky 8: the skipped script is named with the fix" grep -qF 'FAILED: git static: .husky/pre-commit is not executable, so git skips it (fix: chmod +x .husky/pre-commit)' <<<"$OUT"

# lefthook: config at the root, generated scripts in .git/hooks.
fixture
printf 'colors: false\n' >"$D/lefthook.yml"
rc_is "lefthook without --wire-manager -> exit 1" 1 "$D" --skip-canary
rc_is "lefthook with --wire-manager" 1 "$D" --skip-canary --wire-manager
# shellcheck disable=SC2016  # literal script or message text
ok "lefthook: tells the user to run lefthook install" grep -q 'now run `lefthook install`' <<<"$OUT"
# The generated hooks do not exist until lefthook install: pending, not a
# failed probe (#148).
ok "lefthook: no failed probe before lefthook install" bash -c "! grep -q 'FAILED: git' <<<\"\$1\"" _ "$OUT"
# shellcheck disable=SC2016  # literal message text
ok "lefthook: each hook is pending the install command" test "$(grep -c 'pending: lefthook.yml calls the gates .* hook, but git runs no .* hook until you run `lefthook install`' <<<"$OUT")" -eq 3
# --check agrees with the full run (#203).
rc_is "lefthook: --check fails while the install is pending" 1 "$D" --check
# shellcheck disable=SC2016  # literal message text
ok "lefthook: --check names each pending hook" test "$(grep -c 'pending: lefthook.yml calls the gates .* hook, but git runs no .* hook until you run `lefthook install`' <<<"$OUT")" -eq 3
OUT="$(cd "$D" && CLAUDE_PROJECT_DIR="$D" bash .specify/gates/doctor.sh 2>&1)" || true
# shellcheck disable=SC2016  # literal message text
ok "doctor: still flags the hook until lefthook install" grep -q 'pre-merge-commit not installed — lefthook.yml calls the gates hook, but git runs no pre-merge-commit hook until you run `lefthook install`' <<<"$OUT"
if have_yaml; then
    ok "lefthook: pre-merge-commit runs the gates hook" test "$(yamlq "$D/lefthook.yml" 'doc["pre-merge-commit"].commands["spec-gates"].run')" = "bash .specify/gates/hooks/pre-merge-commit"
    ok "lefthook: the result parses and runs the gates pre-commit" test "$(yamlq "$D/lefthook.yml" 'doc["pre-commit"].commands["spec-gates"].run')" = "bash .specify/gates/hooks/pre-commit # {files}"
    # lefthook skips a pre-commit job while nothing is staged unless it has
    # files to inspect (#167): the config file is always there.
    ok "lefthook: the gates pre-commit runs with nothing staged" test "$(yamlq "$D/lefthook.yml" 'doc["pre-commit"].commands["spec-gates"].files')" = "echo lefthook.yml"
    ok "lefthook: commit-msg passes the message file" test "$(yamlq "$D/lefthook.yml" 'doc["commit-msg"].commands["spec-gates"].run')" = "bash .specify/gates/hooks/commit-msg {1}"
    ok "lefthook: existing keys kept" test "$(yamlq "$D/lefthook.yml" 'doc.colors')" = "false"
else
    echo "SKIP: no node + js-yaml; lefthook YAML not parsed"
fi
fixture
printf 'pre-commit:\n  commands:\n    lint:\n      run: npm run lint\n' >"$D/lefthook.yml"
cfg="$(cksum <"$D/lefthook.yml")"
printf '#!/bin/sh\n# lefthook generated\nexit 0\n' >"$D/.git/hooks/pre-commit"
chmod +x "$D/.git/hooks/pre-commit"
rc_is "lefthook: an existing pre-commit key is not edited -> exit 1" 1 "$D" --skip-canary --wire-manager
ok "lefthook: the by-hand entry is printed" grep -q 'merge this spec-gates command into your existing pre-commit: block by hand' <<<"$OUT"
ok "lefthook: the existing block is untouched" bash -c "head -n 4 '$D/lefthook.yml' | cksum | grep -q '$(printf '%s' "$cfg" | cut -d' ' -f1)'"
ok "lefthook: the absent commit-msg key was still added" grep -q '^commit-msg:' "$D/lefthook.yml"
if have_yaml; then
    ok "lefthook: the file still parses (no duplicate key)" test "$(yamlq "$D/lefthook.yml" 'doc["pre-commit"].commands.lint.run')" = "npm run lint"
fi
ok "lefthook: the generated hook is untouched" grep -q 'lefthook generated' "$D/.git/hooks/pre-commit"
# A call-through under another hook key does not wire the hook (#167).
fixture
printf 'pre-commit:\n  commands:\n    lint:\n      run: echo user-lint\npre-push:\n  commands:\n    spec-gates:\n      run: "bash .specify/gates/hooks/pre-commit # {files}"\n      files: echo lefthook.yml\n' >"$D/lefthook.yml"
rc_is "lefthook: gates only under pre-push: -> exit 1" 1 "$D" --skip-canary
ok "lefthook: pre-commit is planned although the file mentions its hook" grep -q 'lefthook owns the git hooks and does not run gates for: pre-commit' <<<"$OUT"
rc_is "lefthook: --wire-manager still leaves pre-commit to the user" 1 "$D" --skip-canary --wire-manager
ok "lefthook: told to merge pre-commit by hand" grep -q 'merge this spec-gates command into your existing pre-commit: block' <<<"$OUT"
# A shared hook that calls gates itself in a guarded if block, then runs
# lefthook (#404): gates runs for pre-commit, so it is not planned (a
# --wire-manager entry would run gates twice); without the exit it is.
fixture
printf 'pre-commit:\n  commands:\n    lint:\n      run: echo user-lint\n' >"$D/lefthook.yml"
# shellcheck disable=SC2016  # the hook body is written literally
printf '#!/bin/sh\nif [ -f .specify/gates/hooks/pre-commit ]; then\n    bash .specify/gates/hooks/pre-commit "$@" || exit $?\nfi\nlefthook run pre-commit "$@"\n' >"$D/.git/hooks/pre-commit"
chmod +x "$D/.git/hooks/pre-commit"
rc_is "lefthook: a guarded gates call in the hook (other hooks still unwired) -> exit 1" 1 "$D" --skip-canary
plan="$(grep 'does not run gates for:' <<<"$OUT" || true)"
ok "lefthook: the hook that calls gates itself is not planned" bash -c "[[ -n \"\$1\" ]] && ! grep -q 'pre-commit' <<<\"\$1\"" _ "$plan"
# shellcheck disable=SC2016
printf '#!/bin/sh\nif [ -f .specify/gates/hooks/pre-commit ]; then\n    bash .specify/gates/hooks/pre-commit "$@"\nfi\nlefthook run pre-commit "$@"\n' >"$D/.git/hooks/pre-commit"
rc_is "lefthook: the same call without the exit -> exit 1" 1 "$D" --skip-canary
plan="$(grep 'does not run gates for:' <<<"$OUT" || true)"
ok "lefthook: without the exit, pre-commit is planned" grep -q 'pre-commit' <<<"$plan"
# lefthook reads lefthook.toml / .json / .jsonc too (#167): a lefthook.yml
# next to them would replace the user's configuration.
for cfg in lefthook.toml .lefthook.jsonc .config/lefthook.json; do
    fixture
    mkdir -p "$D/.config"
    case "$cfg" in
        *.toml) printf '[pre-commit.commands.lint]\nrun = "npm run lint"\n' >"$D/$cfg" ;;
        *) printf '{ "pre-commit": { "commands": { "lint": { "run": "npm run lint" } } } }\n' >"$D/$cfg" ;;
    esac
    sum="$(cksum <"$D/$cfg")"
    rc_is "lefthook ($cfg): --wire-manager -> exit 1" 1 "$D" --skip-canary --wire-manager
    ok "lefthook ($cfg): no lefthook.yml created" test ! -e "$D/lefthook.yml"
    ok "lefthook ($cfg): the config is untouched" test "$sum" = "$(cksum <"$D/$cfg")"
    ok "lefthook ($cfg): told to add the entry by hand" grep -qF "$cfg is lefthook's configuration and gates edits only YAML" <<<"$OUT"
    ok "lefthook ($cfg): the pre-commit entry names the config" grep -qF "echo $cfg" <<<"$OUT"
done
fixture
printf 'colors = false\n' >"$D/lefthook.toml"
rc_is "lefthook (toml): planned without the flag -> exit 1" 1 "$D" --skip-canary
ok "lefthook (toml): the entry is printed as TOML" grep -qF '[pre-commit.commands.spec-gates]' <<<"$OUT"
# lefthook adopted after the gates stubs went in (#203): lefthook install
# replaced pre-commit only, so git still runs the stub for the other two,
# and the summary must not claim they run no gates.
fixture
rc_is "lefthook adopted later: plain projection first" 0 "$D" --skip-canary
printf 'pre-commit:\n  commands:\n    lint:\n      run: npm run lint\n' >"$D/lefthook.yml"
printf '#!/bin/sh\n# lefthook generated\nexit 0\n' >"$D/.git/hooks/pre-commit"
rc_is "lefthook adopted later: the missing entries -> exit 1" 1 "$D" --skip-canary
ok "lefthook adopted later: only pre-commit runs no gates" grep -q 'lefthook owns the git hooks and does not run gates for: pre-commit$' <<<"$OUT"
ok "lefthook adopted later: the stubs still running are named apart" grep -q 'lefthook.yml has no gates entry for: pre-merge-commit commit-msg (git still runs the gates stub for them' <<<"$OUT"

# A pre-commit config the framework never installed, over 0.3.x hook
# copies (#314): git runs the copies, so the config does not make the
# framework the owner. The copies become the stub, the missing hook is
# installed, and every hook is probed.
fixture
for h in pre-commit commit-msg; do
    git -C "$REPO_ROOT" show "v0.3.6:extension/runtime/hooks/git/$h" >"$D/.git/hooks/$h"
    chmod +x "$D/.git/hooks/$h"
done
printf 'repos: []\n' >"$D/.pre-commit-config.yaml"
rc_is "pre-commit config, framework not installed, old copies -> exit 0" 0 "$D" --skip-canary
for h in pre-commit pre-merge-commit commit-msg; do
    ok "framework not installed: $h is the stub" cmp -s "$D/.specify/extensions/gates/runtime/hooks/git/stub.sh" "$D/.git/hooks/$h"
    ok "framework not installed: $h is probed" grep -q "git probe: $h reaches the gates hook" <<<"$OUT"
done
ok "framework not installed: no config entry asked for" bash -c "! grep -q 'does not run gates for\|has no gates entry' <<<\"\$1\"" _ "$OUT"
ok "framework not installed: the config is untouched" test "$(cat "$D/.pre-commit-config.yaml")" = "repos: []"
# The framework installed for pre-commit only: it owns the hooks, and the
# old copy git still runs for commit-msg is replaced with the stub whatever
# the config says, and named as what git runs.
fixture
printf '#!/bin/sh\n# File generated by pre-commit: https://pre-commit.com\nexit 0\n' >"$D/.git/hooks/pre-commit"
git -C "$REPO_ROOT" show v0.3.6:extension/runtime/hooks/git/commit-msg >"$D/.git/hooks/commit-msg"
chmod +x "$D/.git/hooks/pre-commit" "$D/.git/hooks/commit-msg"
printf 'repos: []\n' >"$D/.pre-commit-config.yaml"
rc_is "framework installed, old commit-msg copy: --check" 1 "$D" --check
ok "framework installed: --check names the copy git runs" grep -q 'has no gates entry for: commit-msg (git runs an older gates hook for them' <<<"$OUT"
rc_is "framework installed, old commit-msg copy -> exit 1 (entries missing)" 1 "$D" --skip-canary
ok "framework installed: the copy is now the stub" cmp -s "$D/.specify/extensions/gates/runtime/hooks/git/stub.sh" "$D/.git/hooks/commit-msg"
ok "framework installed: the generated hook is untouched" grep -q 'File generated by pre-commit' "$D/.git/hooks/pre-commit"
ok "framework installed: the summary names the stub" grep -q 'has no gates entry for: commit-msg (git still runs the gates stub for them' <<<"$OUT"

# pre-commit framework: .pre-commit-config.yaml; repos: last, both indents.
for ind in "" "  "; do
    fixture
    printf 'default_stages: [pre-commit]\nrepos:\n%s- repo: https://github.com/pre-commit/pre-commit-hooks\n%s  rev: v4.6.0\n%s  hooks:\n%s    - id: trailing-whitespace\n' \
        "$ind" "$ind" "$ind" "$ind" >"$D/.pre-commit-config.yaml"
    rc_is "pre-commit (indent '${#ind}') with --wire-manager" 1 "$D" --skip-canary --wire-manager
    if have_yaml; then
        ok "pre-commit (indent '${#ind}'): parses with four repos" test "$(yamlq "$D/.pre-commit-config.yaml" 'doc.repos.length')" = "4"
        ok "pre-commit (indent '${#ind}'): the gates pre-commit hook" test "$(yamlq "$D/.pre-commit-config.yaml" 'doc.repos[1].hooks[0].id + " " + doc.repos[1].hooks[0].stages')" = "spec-gates-pre-commit pre-commit"
        ok "pre-commit (indent '${#ind}'): the gates pre-merge-commit hook takes no file names" test "$(yamlq "$D/.pre-commit-config.yaml" 'doc.repos[2].hooks[0].stages + " " + doc.repos[2].hooks[0].pass_filenames + " " + doc.repos[2].hooks[0].always_run')" = "pre-merge-commit false true"
        ok "pre-commit (indent '${#ind}'): the gates commit-msg hook" test "$(yamlq "$D/.pre-commit-config.yaml" 'doc.repos[3].hooks[0].entry')" = "bash .specify/gates/hooks/commit-msg"
    fi
    ok "pre-commit (indent '${#ind}'): install hint for commit-msg" grep -q 'pre-commit install --hook-type commit-msg' <<<"$OUT"
    # shellcheck disable=SC2016  # literal message text
    ok "pre-commit (indent '${#ind}'): pre-merge-commit pending its install" grep -q 'pending: .pre-commit-config.yaml calls the gates pre-merge-commit hook, but git runs no pre-merge-commit hook until you run `pre-commit install --hook-type pre-merge-commit`' <<<"$OUT"
done
fixture
printf 'repos:\n- repo: local\n  hooks: []\nci:\n  autofix_prs: false\n' >"$D/.pre-commit-config.yaml"
cfg="$(cksum <"$D/.pre-commit-config.yaml")"
rc_is "pre-commit: repos: not last -> not edited, exit 1" 1 "$D" --skip-canary --wire-manager
ok "pre-commit: file untouched" test "$cfg" = "$(cksum <"$D/.pre-commit-config.yaml")"
ok "pre-commit: by-hand entry printed" grep -q 'add this item to repos: by hand' <<<"$OUT"

# Wiring edge cases (#128).
for q in '"' "'"; do
    fixture
    printf '%spre-commit%s:\n  commands:\n    lint:\n      run: npm run lint\n' "$q" "$q" >"$D/lefthook.yml"
    rc_is "lefthook: a quoted ($q) pre-commit key is not appended to -> exit 1" 1 "$D" --skip-canary --wire-manager
    ok "lefthook ($q): still one pre-commit key" test "$(grep -cE "^[\"']?pre-commit[\"']?:" "$D/lefthook.yml")" -eq 1
    ok "lefthook ($q): the summary does not claim the pre-commit entry" bash -c "! grep -q 'add the gates pre-commit entry' <<<\"\$1\"" _ "$OUT"
    ok "lefthook ($q): the summary names the commit-msg entry" grep -q 'add the gates commit-msg entry to lefthook.yml' <<<"$OUT"
    ok "lefthook ($q): told to merge into the existing block" grep -q 'merge this spec-gates command into your existing pre-commit: block' <<<"$OUT"
    if have_yaml; then
        ok "lefthook ($q): the file still parses" test "$(yamlq "$D/lefthook.yml" 'doc["pre-commit"].commands.lint.run')" = "npm run lint"
    fi
done
fixture
printf 'pre-commit:\n  commands: {}\n' >"$D/lefthook.yml"
rc_is "lefthook: dry run with an existing block" 0 "$D" --skip-canary --wire-manager --dry-run
ok "lefthook: the dry-run plan does not list the pre-commit entry" bash -c "! grep -q 'add the gates pre-commit entry' <<<\"\$1\"" _ "$OUT"
for body in 'repos: []\n' 'repos: [{repo: local, hooks: []}]\n'; do
    fixture
    # shellcheck disable=SC2059  # the body carries the newline escape
    printf "$body" >"$D/.pre-commit-config.yaml"
    cfg="$(cksum <"$D/.pre-commit-config.yaml")"
    rc_is "pre-commit: a flow-style repos: is not appended to -> exit 1" 1 "$D" --skip-canary --wire-manager
    ok "pre-commit (flow repos): file untouched" test "$cfg" = "$(cksum <"$D/.pre-commit-config.yaml")"
    ok "pre-commit (flow repos): the reason is printed" grep -q 'not a block list' <<<"$OUT"
done
fixture
mkdir -p "$D/.husky/_"
printf 'npm test\nexit 0\n' >"$D/.husky/pre-commit"
git -C "$D" config core.hooksPath .husky/_
rc_is "husky: a script ending in exit 0 is not appended to -> exit 1" 1 "$D" --skip-canary --wire-manager
ok "husky (exit 0): the script is untouched" test "$(cat "$D/.husky/pre-commit")" = "$(printf 'npm test\nexit 0')"
ok "husky (exit 0): told to put the line before any exit" grep -q 'add this line by hand, before any exit' <<<"$OUT"
# A call-through that never runs is not a call-through: commented out, or
# after an unconditional exit.
for body in '#!/bin/sh\n# bash .specify/gates/hooks/pre-commit "$@"\n' \
    '#!/bin/sh\necho mine\nexit 0\nbash .specify/gates/hooks/pre-commit "$@"\n'; do
    fixture
    # shellcheck disable=SC2059  # the body carries the newline escapes
    printf "$body" >"$D/.git/hooks/pre-commit"
    chmod +x "$D/.git/hooks/pre-commit"
    rc_is "a call-through that never runs is not counted -> exit 1" 1 "$D" --skip-canary
    ok "the call-through is printed, to go before any exit" grep -q 'pre-commit: add this line to it, before any exit' <<<"$OUT"
done
fixture
# shellcheck disable=SC2016  # the hook body is written literally
printf '#!/bin/sh\nif [ -n "$SKIP" ]; then\n  exit 0\nfi\nbash .specify/gates/hooks/pre-commit "$@"\n' >"$D/.git/hooks/pre-commit"
chmod +x "$D/.git/hooks/pre-commit"
rc_is "an exit inside a block does not hide the call-through -> exit 0" 0 "$D" --skip-canary

# Doctor reads the managers' config statically.
fixture
printf 'colors: false\n' >"$D/lefthook.yml"
rc_is "lefthook wired for doctor" 1 "$D" --skip-canary --wire-manager
for h in pre-commit pre-merge-commit commit-msg; do
    # shellcheck disable=SC2016  # literal script or message text
    printf '#!/bin/sh\n# lefthook\ntouch "$(git rev-parse --show-toplevel)/ran.txt"\n' >"$D/.git/hooks/$h"
    chmod +x "$D/.git/hooks/$h"
done
OUT="$(cd "$D" && CLAUDE_PROJECT_DIR="$D" bash .specify/gates/doctor.sh 2>&1)" || true
ok "doctor: lefthook entry found statically" grep -q 'commit-msg (static): another tool owns the hook and calls the gates commit-msg hook' <<<"$OUT"
ok "doctor: lefthook hooks not run" test ! -e "$D/ran.txt"
rc_is "lefthook after lefthook install: proven, exit 0" 0 "$D" --skip-canary --wire-manager
ok "lefthook after install: nothing pending" bash -c "! grep -q 'pending:' <<<\"\$1\"" _ "$OUT"

echo ""
echo "=== git merge runs the pre-commit checks (#148) ==="
# git merge runs pre-merge-commit and commit-msg, never pre-commit. History
# is built before projection, so no hook runs while it is set up.
fixture
mg() { git -C "$D" "$@" >/dev/null 2>&1; }
mg commit --allow-empty -m "chore: init"
mg branch -M main
mg switch -c topic
printf 'x\n' >"$D/topic.txt"
mg add topic.txt
mg commit -m "feat: topic"
mg switch -c leak main
printf 'AKIA%s\n' "ABCDEFGHIJKLMNOP" >"$D/leak.txt"
mg add leak.txt
mg commit -m "feat: leak"
mg switch main
printf 'y\n' >"$D/main.txt"
mg add main.txt
mg commit -m "feat: main moves on"
rc_is "projection for the merge cases" 0 "$D" --skip-canary
merge_out() { # <expected-rc> <merge args...>: merge on the current branch
    local want="$1" rc=0
    shift
    OUT="$(cd "$D" && GATES_SKIP=1 git merge --no-ff --no-edit "$@" 2>&1)" || rc=$?
    [[ "$rc" -eq "$want" ]]
}
ok "merge into main is refused" merge_out 1 topic
ok "merge into main: refused by the protected-branch block" grep -q "Merge commits into 'main' are blocked" <<<"$OUT"
mg merge --abort || true
ok "merge into main: no merge commit" test "$(git -C "$D" rev-list --count HEAD)" -eq 2
mg switch -c integ
ok "merge bringing in a secret is refused" merge_out 1 leak
ok "merge with a secret: refused by the secret scan" grep -q 'SECRET' <<<"$OUT"
mg merge --abort || true
ok "a clean merge off main still commits" merge_out 0 topic
# A branch projected before pre-merge-commit shipped: the stub falls back
# to that branch's pre-commit hook rather than refusing every merge.
mg switch main
rm -f "$D/.specify/gates/hooks/pre-merge-commit"
ok "older runtime: merge into main still refused" merge_out 1 topic
ok "older runtime: by the pre-commit checks" grep -q "Merge commits into 'main' are blocked" <<<"$OUT"
mg merge --abort || true

echo ""
echo "=== refusals before writing ==="
fixture
rm -f "$D/.specify/gates/policy.json"
rc_is "no policy.json -> exit 2" 2 "$D" --skip-canary
ok "nothing projected without a policy" test ! -e "$D/.specify/gates/verify.sh"
# An invalid policy would leave every boundary refusing to run (#124).
for bad in '{"version":' '{}' '{ "hooks": {}, "attestation": { "max_records": 0 } }'; do
    fixture
    printf '%s' "$bad" >"$D/.specify/gates/policy.json"
    rc_is "invalid policy $bad -> exit 2" 2 "$D" --skip-canary
    ok "invalid policy $bad: refusal names it" grep -qF 'the policy is invalid; fix it before projecting' <<<"$OUT"
    ok "invalid policy $bad: nothing projected" test ! -e "$D/.specify/gates/verify.sh"
done
ok "invalid policy: the validator's error is shown" grep -qF 'attestation: max_records must be an integer >= 1' <<<"$OUT"
fixture
fx_registry "$D" 9.9.9
rc_is "registry/vendored mismatch -> exit 2" 2 "$D" --skip-canary
fixture
rc_is "initial projection" 0 "$D" --skip-canary
printf 'garbage\n' >"$D/.specify/gates/.projected.sha256"
rc_is "corrupt manifest -> exit 2" 2 "$D" --skip-canary
ok "corrupt manifest kept" grep -qx garbage "$D/.specify/gates/.projected.sha256"
fixture
rc_is "initial projection" 0 "$D" --skip-canary
sed -i.bak '1s/version=.*/version=99.0.0/' "$D/.specify/gates/.projected.sha256" && rm -f "$D/.specify/gates/.projected.sha256.bak"
rc_is "newer manifest -> exit 2" 2 "$D" --skip-canary
rc_is "--allow-downgrade accepts it" 0 "$D" --skip-canary --allow-downgrade
fixture
OUT="$(cd "$D" && env -u GATES_TEST bash "$P" --skip-canary 2>&1)" && rc=0 || rc=$?
ok "--skip-canary needs GATES_TEST=1" test "$rc" -eq 2

echo ""
echo "=== half-done remove + add ==="
fixture
rc_is "initial projection" 0 "$D" --skip-canary
rm -rf "$D/.specify/extensions"
OUT="$(cd "$D" && bash .specify/gates/project.sh --check 2>&1)" && rc=0 || rc=$?
ok "projected copy reports the half-done upgrade (exit 2)" test "$rc" -eq 2
ok "it prints the add command" grep -q 'specify extension add gates --from' <<<"$OUT"

echo ""
echo "=== a hook that only calls the gates hook (#298) ==="
fixture
# shellcheck disable=SC2016  # the 0.3.x hook text, written literally
printf '#!/bin/sh\n# spec-gates: delegate to projected git hook (survives extension removal)\nexec "$(git rev-parse --show-toplevel)/.specify/gates/hooks/pre-commit" "$@"\n' >"$D/.git/hooks/pre-commit"
chmod +x "$D/.git/hooks/pre-commit"
rc_is "a delegate: --check plans the stub" 1 "$D" --check
ok "a delegate: the plan names the stub" grep -q 'install the gates stub as git hook pre-commit' <<<"$OUT"
rc_is "a delegate is replaced with the stub" 0 "$D" --skip-canary
ok "a delegate: now the stub" cmp -s "$D/.specify/extensions/gates/runtime/hooks/git/stub.sh" "$D/.git/hooks/pre-commit"
ok "a delegate: not reported as another tool's" bash -c "! grep -q 'another tool owns' <<<\"\$1\"" _ "$OUT"
# shellcheck disable=SC2016  # the hook text, written literally
printf '#!/bin/sh\nnpm test\nexec "$(git rev-parse --show-toplevel)/.specify/gates/hooks/pre-commit" "$@"\n' >"$D/.git/hooks/pre-commit"
rc_is "a hook that runs more than the gates hook" 0 "$D" --skip-canary
ok "that hook stays the user's" grep -q '^npm test' "$D/.git/hooks/pre-commit"

echo ""
echo "=== git boundary ==="
fixture
printf '#!/bin/sh\necho mine\n' >"$D/.git/hooks/pre-commit"
chmod +x "$D/.git/hooks/pre-commit"
rc_is "foreign pre-commit hook -> exit 1" 1 "$D" --skip-canary
ok "foreign hook untouched" grep -q 'echo mine' "$D/.git/hooks/pre-commit"
ok "call-through printed" grep -q '.specify/gates/hooks/pre-commit' <<<"$OUT"
ok "commit-msg still wired" cmp -s "$D/.specify/extensions/gates/runtime/hooks/git/stub.sh" "$D/.git/hooks/commit-msg"
# shellcheck disable=SC2016  # the call-through line is written literally
printf 'bash "$(git rev-parse --show-toplevel)/.specify/gates/hooks/pre-commit" "$@" || exit $?\n' >>"$D/.git/hooks/pre-commit"
# Leave a trace when the hook runs, before the call-through (the probe
# makes the gates hook exit, so anything after it never runs).
# shellcheck disable=SC2016  # the hook line is written literally
{ head -n 1 "$D/.git/hooks/pre-commit"; printf 'touch "$(git rev-parse --show-toplevel)/ran.txt"\n'; tail -n +2 "$D/.git/hooks/pre-commit"; } >"$D/hook.tmp"
cp "$D/hook.tmp" "$D/.git/hooks/pre-commit"
rc_is "foreign hook with the call-through -> exit 0" 0 "$D" --skip-canary
ok "the foreign hook is checked statically" grep -q 'git check (static): another tool owns pre-commit and calls the gates hook' <<<"$OUT"
ok "projection did not run the foreign hook" test ! -e "$D/ran.txt"
rc_is "--probe-git runs the full chain" 0 "$D" --skip-canary --probe-git
ok "--probe-git ran the foreign hook" test -e "$D/ran.txt"
ok "--probe-git reports the probe" grep -q 'git probe: pre-commit reaches the gates hook' <<<"$OUT"
fixture
cp "$D/.specify/extensions/gates/runtime/hooks/git/commit-msg" "$D/.git/hooks/commit-msg"
rc_is "a copied gates hook is migrated to the stub" 0 "$D" --skip-canary
ok "copied hook replaced by the stub" cmp -s "$D/.specify/extensions/gates/runtime/hooks/git/stub.sh" "$D/.git/hooks/commit-msg"
fixture
git -C "$D" config core.hooksPath .husky/_
rc_is "core.hooksPath owned by another tool -> exit 1" 1 "$D" --skip-canary
ok "nothing written into the other tool's directory" test ! -e "$D/.husky"
# `pre-commit install` after projection (#201) moves each stub to
# <hook>.legacy and runs it from there; an older stub refuses there.
fixture
rc_is "initial projection" 0 "$D" --skip-canary
STUBF="$D/.specify/extensions/gates/runtime/hooks/git/stub.sh"
for h in pre-commit pre-merge-commit commit-msg; do
    mv "$D/.git/hooks/$h" "$D/.git/hooks/$h.legacy"
    fx_precommit_hook "$D/.git/hooks" "$h"
done
# shellcheck disable=SC2016  # the stub's line, matched literally
grep -v '^name="${name%\.legacy}"' "$STUBF" >"$D/.git/hooks/pre-commit.legacy"
rc_is "migration mode: re-projection -> exit 0" 0 "$D" --skip-canary
ok "migration mode: the older pre-commit.legacy stub is refreshed" cmp -s "$STUBF" "$D/.git/hooks/pre-commit.legacy"
ok "migration mode: the refresh is reported" grep -q 'refresh the gates stub the pre-commit framework runs as pre-commit.legacy' <<<"$OUT"
ok "migration mode: the refreshed stub stays executable" test -x "$D/.git/hooks/pre-commit.legacy"
ok "migration mode: a current stub is left alone" test "$(grep -c 'runs as commit-msg.legacy' <<<"$OUT")" -eq 0
ok "migration mode: no config entry is asked for" test "$(grep -c 'does not run gates for' <<<"$OUT")" -eq 0
ok "migration mode: the framework's hook is untouched" grep -q 'File generated by pre-commit' "$D/.git/hooks/pre-commit"
ok "migration mode: the check passes" grep -q 'git check (static): another tool owns pre-commit and calls the gates hook' <<<"$OUT"

echo ""
echo "=== proof ==="
fixture
if python3 -c 'import json, re' >/dev/null 2>&1; then
    rc_is "projection with the canary suite" 0 "$D"
    ok "canary suite ran" grep -q 'canary: .* run, .* blocked, 0 accepted' <<<"$OUT"
else
    # Without python3 the PR hook refuses every PR command (#66), so the
    # prhook canary reports a gap and the proof must fail (#86).
    rc_is "projection without python3 fails its proof" 1 "$D"
    ok "the failure names the PR hook canary" grep -q 'prhook -- ACCEPTED' <<<"$OUT"
fi
fixture
# A hook that allows everything must fail the projection's proof.
printf '#!/bin/bash\nexit 0\n' >"$D/.specify/extensions/gates/runtime/hooks/claude/validate-bash.sh"
rc_is "an accepted canary fails the projection" 1 "$D"
ok "the failure names the canary" grep -q 'bash -- ACCEPTED' <<<"$OUT"
# A new clone or linked worktree without the project's tool install: the
# failed proof names the install step. The stub stands for a canary that
# found a policy-enabled tool missing.
fixture
printf '#!/bin/bash\necho "canary: format -- skipped: stub"\nexit 1\n' >"$D/.specify/extensions/gates/runtime/canary.sh"
printf '{}\n' >"$D/package.json"
: >"$D/uv.lock"
rc_is "a failed proof in a checkout without its tool install -> exit 1" 1 "$D"
ok "package.json without node_modules: npm ci is named" \
    grep -q 'has a package.json but no node_modules: install the toolchain here (npm ci)' <<<"$OUT"
ok "uv.lock without .venv: uv sync is named" \
    grep -q 'has a uv.lock but no .venv: install the toolchain here (uv sync)' <<<"$OUT"
mkdir -p "$D/node_modules" "$D/.venv"
rc_is "a failed proof with the tools installed -> exit 1" 1 "$D"
ok "installed toolchain: no install step is named" test "$(grep -c 'install the toolchain here' <<<"$OUT")" -eq 0

echo ""
echo "$PASS of $TOTAL tests passed."
[[ "$FAIL" -eq 0 ]]
