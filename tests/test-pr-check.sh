#!/bin/bash
set -euo pipefail

# pr-check.sh tests (issues #53, #56): the CI-boundary PR/MR check.
#
#   - PR/MR text runs through the shared message rules (lib/message.sh).
#   - Protected-Change declarations are enforced per commit across the
#     range, from commit trailers or from the PR/MR description.
#   - GitHub, GitLab and Jenkins contexts resolve from their own variables;
#     no PR context -> skipped; an unresolvable range -> exit 2.

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=tests/lib/tools.sh
source "$REPO_ROOT/tests/lib/tools.sh"

PASS=0
FAIL=0
TOTAL=0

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

SKIPPED=0
skip() { # <name> <missing-prerequisite>
    echo "SKIP: $1 (this host lacks $2)"
    SKIPPED=$((SKIPPED + 1))
}
HAVE_FETCH=""
{ command -v curl || python3 -c 'import urllib.request'; } >/dev/null 2>&1 && HAVE_FETCH=1

WORKDIR="$(mktemp -d 2>/dev/null || mktemp -d -t gates-prcheck)"
trap '[[ -n "${GATES_KEEP_TMP:-}" ]] || { [[ -n "${WORKDIR:-}" && -d "$WORKDIR" ]] && rm -rf "$WORKDIR"; }' EXIT

# Fixture: a bare origin with main (protected c.md), and a feature branch
# with one plain commit and one that changes c.md without a trailer.
git init -q --bare "$WORKDIR/origin.git"
W="$WORKDIR/work"
git clone -q "$WORKDIR/origin.git" "$W" 2>/dev/null
git -C "$W" config user.email t@example.com
git -C "$W" config user.name tester
git -C "$W" checkout -q -b main
mkdir -p "$W/.specify/gates/lib"
cp "$REPO_ROOT/extension/runtime/lib/"*.sh "$W/.specify/gates/lib/"
cp "$REPO_ROOT/extension/runtime/pr-check.sh" "$W/.specify/gates/"
printf '%s\n' '{ "hooks": {}, "protected_files": { "extra": ["c.md"] } }' >"$W/.specify/gates/policy.json"
echo c >"$W/c.md"
(
    cd "$W"
    git add -A && git commit -q -m "chore: seed" && git push -q origin main
    git checkout -q -b feat/x
    echo a >a.txt && git add a.txt && git commit -q -m "feat: add a"
    echo more >>c.md && git add c.md && git commit -q -m "docs: amend c"
) >/dev/null 2>&1
BASE="$(git -C "$W" rev-parse main)"

# Run pr-check ($RUN_SCRIPT under $RUN_SHELL, default the checkout's copy under
# bash) in the fixture with a clean CI environment plus <env...>.
RUN_SCRIPT=.specify/gates/pr-check.sh
RUN_SHELL=(bash)
run() { # <env-assignment>... -> exit code
    local rc=0
    (cd "$W" && env -u GITHUB_EVENT_NAME -u GITHUB_BASE_REF -u CI_MERGE_REQUEST_DIFF_BASE_SHA \
        -u CI_MERGE_REQUEST_TITLE -u CI_MERGE_REQUEST_DESCRIPTION -u CHANGE_TARGET -u CHANGE_TITLE \
        -u GATES_PR_TITLE -u GATES_PR_BODY -u GATES_COMMIT_RANGE -u CLAUDE_PROJECT_DIR \
        -u CI_MERGE_REQUEST_IID -u CI_MERGE_REQUEST_DESCRIPTION_IS_TRUNCATED -u CI_API_V4_URL \
        -u CI_PROJECT_ID -u CI_JOB_TOKEN -u GATES_GITLAB_TOKEN -u GATES_RUNTIME_DIR -u GITLAB_CI \
        "$@" "${RUN_SHELL[@]}" "$RUN_SCRIPT") >"$WORKDIR/out.txt" 2>&1 || rc=$?
    echo "$rc"
}
GH=(GITHUB_EVENT_NAME=pull_request GITHUB_BASE_REF=main)
DECL=$'\n\nProtected-Change: c.md\nApproved-By: Reviewer'

echo "=== no PR context ==="
expect "push to main (no title, body, or range) -> skipped, exit 0" "$(run)" 0
expect "skip is reported (text, protected range, secret scan)" "$(grep -c 'skipped' "$WORKDIR/out.txt")" 3
# #196: an inherited GATES_POLICY_FILE does not replace the repository's rules.
printf '%s' '{ "hooks": {}, "git": { "conventional_commits": false } }' >"$WORKDIR/lax.json"
expect "GATES_POLICY_FILE is ignored: non-conventional title still -> exit 1" \
    "$(run GATES_POLICY_FILE="$WORKDIR/lax.json" GATES_PR_TITLE="Update stuff")" 1
expect "the ignored override is named" \
    "$(grep -c 'GATES_POLICY_FILE=.* is ignored at the CI boundary' "$WORKDIR/out.txt")" 1

echo ""
echo "=== GitHub pull_request context ==="
expect "undeclared protected commit -> exit 1" \
    "$(run "${GH[@]}" GATES_PR_TITLE="feat: x" GATES_PR_BODY="Adds a.")" 1
expect "the offending commit is named" "$(grep -c 'docs: amend c' "$WORKDIR/out.txt")" 1
expect "declaration in the PR body covers the commit -> exit 0" \
    "$(run "${GH[@]}" GATES_PR_TITLE="feat: x" GATES_PR_BODY="Adds a.$DECL")" 0
expect "CRLF body from the web form -> still parsed, exit 0" \
    "$(run "${GH[@]}" GATES_PR_TITLE="feat: x" GATES_PR_BODY=$'Adds a.\r\n\r\nProtected-Change: c.md\r\nApproved-By: Reviewer\r\n')" 0
expect "body declaration without approver -> exit 1" \
    "$(run "${GH[@]}" GATES_PR_TITLE="feat: x" GATES_PR_BODY=$'Adds a.\n\nProtected-Change: c.md')" 1
expect "body declares a path the range does not touch -> exit 1" \
    "$(run "${GH[@]}" GATES_PR_TITLE="feat: x" GATES_PR_BODY="Adds a.$DECL"$'\nProtected-Change: z.md')" 1
expect "AI-ism in the PR body -> exit 1" \
    "$(run "${GH[@]}" GATES_PR_TITLE="feat: x" GATES_PR_BODY="I have made this seamless.$DECL")" 1
expect "non-conventional PR title -> exit 1" \
    "$(run "${GH[@]}" GATES_PR_TITLE="Update stuff" GATES_PR_BODY="Adds a.$DECL")" 1
expect "emoji in the PR body -> exit 1" \
    "$(run "${GH[@]}" GATES_PR_TITLE="feat: x" GATES_PR_BODY="Adds a. 🤖$DECL")" 1
expect "branded term in the PR body -> exit 1" \
    "$(run "${GH[@]}" GATES_PR_TITLE="feat: x" GATES_PR_BODY="Written with Copilot.$DECL")" 1
expect "plain attribution line in the PR body -> exit 1" \
    "$(run "${GH[@]}" GATES_PR_TITLE="feat: x" GATES_PR_BODY="Adds a."$'\n\n'"Generated with Claude Code$DECL")" 1
expect "the attribution line is the reported violation" \
    "$(grep -c 'Agent attribution line detected' "$WORKDIR/out.txt")" 1
expect "markdown-link attribution line in the PR body -> exit 1" \
    "$(run "${GH[@]}" GATES_PR_TITLE="feat: x" GATES_PR_BODY="Adds a."$'\n\n'"Generated with [Claude Code](https://claude.com/claude-code)$DECL")" 1
expect "the linked attribution line is the reported violation" \
    "$(grep -c 'Agent attribution line detected' "$WORKDIR/out.txt")" 1
# #392: attribution inside a fenced block is judged; a plain term or the
# standalone name inside code is quoted text and passes (#356).
FENCE='```'
expect "'drafted by' in a fenced block of the PR body -> exit 1" \
    "$(run "${GH[@]}" GATES_PR_TITLE="feat: x" GATES_PR_BODY="Adds a."$'\n\n'"$FENCE"$'\nDrafted by Claude.\n'"$FENCE$DECL")" 1
expect "the fenced 'drafted by' is the reported violation" \
    "$(grep -c "Standalone 'Claude' detected" "$WORKDIR/out.txt")" 1
expect "an assisted-by trailer in a fenced block of the PR body -> exit 1" \
    "$(run "${GH[@]}" GATES_PR_TITLE="feat: x" GATES_PR_BODY="Adds a."$'\n\n'"$FENCE"$'\n  Assisted-by: Copilot\n'"$FENCE$DECL")" 1
expect "the fenced trailer is the reported violation" \
    "$(grep -c 'AI branding detected (Copilot)' "$WORKDIR/out.txt")" 1
expect "a no-reply address in a fenced block of the PR body -> exit 1" \
    "$(run "${GH[@]}" GATES_PR_TITLE="feat: x" GATES_PR_BODY="Adds a."$'\n\n'"$FENCE"$'\nnoreply@anthropic.com\n'"$FENCE$DECL")" 1
expect "the fenced address is the reported violation" \
    "$(grep -c 'AI branding detected (Anthropic)' "$WORKDIR/out.txt")" 1
expect "a term in a code span of the PR body -> exit 0 (#356)" \
    "$(run "${GH[@]}" GATES_PR_TITLE="feat: x" GATES_PR_BODY="Ran \`copilot setup\`.$DECL")" 0
expect "a render command in a fenced block of the PR body -> exit 0 (#356)" \
    "$(run "${GH[@]}" GATES_PR_TITLE="feat: x" GATES_PR_BODY="Adds a."$'\n\n'"$FENCE"$'\nspecify init --integration claude\n'"$FENCE$DECL")" 0

echo ""
echo "=== GitLab merge_request context ==="
expect "MR variables resolve the range; undeclared -> exit 1" \
    "$(run CI_MERGE_REQUEST_DIFF_BASE_SHA="$BASE" CI_MERGE_REQUEST_TITLE="feat: x" CI_MERGE_REQUEST_DESCRIPTION="Adds a.")" 1
expect "declared in the MR description -> exit 0" \
    "$(run CI_MERGE_REQUEST_DIFF_BASE_SHA="$BASE" CI_MERGE_REQUEST_TITLE="feat: x" CI_MERGE_REQUEST_DESCRIPTION="Adds a.$DECL")" 0
expect "truncated description without API access -> fails closed" \
    "$(run CI_MERGE_REQUEST_DIFF_BASE_SHA="$BASE" CI_MERGE_REQUEST_TITLE="feat: x" CI_MERGE_REQUEST_DESCRIPTION="Adds a.$DECL" CI_MERGE_REQUEST_DESCRIPTION_IS_TRUNCATED=true)" 1

echo ""
echo "=== GitLab draft MR title (#261) ==="
# 72 characters once the marker is dropped: the length rule sees that text.
T72="feat: $(printf '%066d' 0 | tr 0 x)"
expect "the stripped test title is 72 characters" "${#T72}" 72
for marker in 'Draft:' '[Draft]' '(Draft)' 'WIP:' '[WIP]' 'draft:' 'DRAFT:' '[draft]' '(DRAFT)' 'wip:' '[Wip]'; do
    expect "GitLab title '$marker <72-char title>' -> exit 0" \
        "$(run GITLAB_CI=true CI_MERGE_REQUEST_TITLE="$marker $T72" CI_MERGE_REQUEST_DESCRIPTION="Adds a.")" 0
    expect "'$marker': no length warning on the stripped title" \
        "$(grep -c 'Subject line exceeds' "$WORKDIR/out.txt")" 0
    expect "'$marker': the dropped marker is reported" \
        "$(grep -cF "draft marker '$marker' dropped" "$WORKDIR/out.txt")" 1
done
expect "GATES_PR_TITLE in a GitLab MR job is stripped too -> exit 0" \
    "$(run CI_MERGE_REQUEST_IID=3 GATES_PR_TITLE="Draft: feat: x" CI_MERGE_REQUEST_DESCRIPTION="Adds a.")" 0
expect "a 73-character title after the marker still warns" \
    "$(run GITLAB_CI=true CI_MERGE_REQUEST_TITLE="Draft: ${T72}y" CI_MERGE_REQUEST_DESCRIPTION="Adds a." >/dev/null
        grep -c 'Subject line exceeds 72 characters (73)' "$WORKDIR/out.txt")" 1
expect "a title that is only a marker -> exit 1" \
    "$(run GITLAB_CI=true CI_MERGE_REQUEST_TITLE="Draft:" CI_MERGE_REQUEST_DESCRIPTION="Adds a.")" 1
expect "a marker followed only by blanks -> exit 1" \
    "$(run GITLAB_CI=true CI_MERGE_REQUEST_TITLE="[Draft]   " CI_MERGE_REQUEST_DESCRIPTION="Adds a.")" 1
expect "a marker inside the title is kept -> exit 1" \
    "$(run GITLAB_CI=true CI_MERGE_REQUEST_TITLE="Update Draft: feat: x" CI_MERGE_REQUEST_DESCRIPTION="Adds a.")" 1
expect "the kept marker fails the conventional format" \
    "$(grep -c 'Subject does not match conventional commit format' "$WORKDIR/out.txt")" 1
expect "a marker with no blank after it is kept -> exit 1" \
    "$(run GITLAB_CI=true CI_MERGE_REQUEST_TITLE="Draft:feat: x" CI_MERGE_REQUEST_DESCRIPTION="Adds a.")" 1
expect "only one marker is dropped -> exit 1" \
    "$(run GITLAB_CI=true CI_MERGE_REQUEST_TITLE="Draft: [WIP] feat: x" CI_MERGE_REQUEST_DESCRIPTION="Adds a.")" 1
expect "outside GitLab the marker is kept (GitHub drafts are a flag) -> exit 1" \
    "$(run "${GH[@]}" GATES_PR_TITLE="Draft: feat: x" GATES_PR_BODY="Adds a.$DECL")" 1

echo ""
echo "=== GitLab: truncated or missing description (#67) ==="
# A fake GitLab API served from disk: curl reads file:// URLs directly.
API="$WORKDIR/api"
mkdir -p "$API/projects/7/merge_requests"
mr_api() { # <description>
    jq -n --arg d "$1" '{iid: 3, title: "feat: x", description: $d}' >"$API/projects/7/merge_requests/3"
}
GL=(CI_MERGE_REQUEST_IID=3 CI_PROJECT_ID=7 "CI_API_V4_URL=file://$API" CI_MERGE_REQUEST_TITLE="feat: x"
    GATES_COMMIT_RANGE="$BASE..$BASE")
mr_api "Adds a."$'\n\n'"Tail line: I have made this seamless."
expect "truncated, no token -> fails closed (exit 1)" \
    "$(run "${GL[@]}" CI_MERGE_REQUEST_DESCRIPTION="Adds a." CI_MERGE_REQUEST_DESCRIPTION_IS_TRUNCATED=true)" 1
expect "truncated failure names the fix" "$(grep -c 'GATES_GITLAB_TOKEN' "$WORKDIR/out.txt")" 1
# The fetch needs curl or python3's urllib (pr-check's http_get); the
# GitLab template installs both, a slim image may have neither.
if [[ -n "$HAVE_FETCH" ]]; then
    expect "truncated, token -> full text fetched, tail violation caught (exit 1)" \
        "$(run "${GL[@]}" CI_MERGE_REQUEST_DESCRIPTION="Adds a." CI_MERGE_REQUEST_DESCRIPTION_IS_TRUNCATED=true GATES_GITLAB_TOKEN=t)" 1
    expect "the caught violation is the AI-ism in the tail" "$(grep -c 'Self-referential' "$WORKDIR/out.txt")" 1
    mr_api "Adds a."$'\n\n'"A long but clean tail."
    expect "truncated, token, clean full text -> exit 0" \
        "$(run "${GL[@]}" CI_MERGE_REQUEST_DESCRIPTION="Adds a." CI_MERGE_REQUEST_DESCRIPTION_IS_TRUNCATED=true GATES_GITLAB_TOKEN=t)" 0
    expect "truncated, CI_JOB_TOKEN fallback works -> exit 0" \
        "$(run "${GL[@]}" CI_MERGE_REQUEST_DESCRIPTION="Adds a." CI_MERGE_REQUEST_DESCRIPTION_IS_TRUNCATED=true CI_JOB_TOKEN=j)" 0
else
    skip "truncated, token: full-text fetch cases" "curl or python3's urllib"
fi
# Without curl (slim CI images): the fetch falls back to python3's urllib.
NOCURL="$WORKDIR/path-nocurl"
mkdir -p "$NOCURL"
for t in bash sh git jq python3 perl cat grep sed awk head tail tr wc dirname basename mktemp rm cp env sort uniq cut date; do
    _tb="$(gates_test_bin "$t")" && [[ -n "$_tb" ]] && ln -sf "$_tb" "$NOCURL/$t"
done
mr_api "Adds a."$'\n\n'"Tail line: I have made this seamless."
if python3 -c 'import urllib.request' >/dev/null 2>&1; then
    expect "no curl: python3 fetch still finds the tail violation (exit 1)" \
        "$(run "${GL[@]}" PATH="$NOCURL" CI_MERGE_REQUEST_DESCRIPTION="Adds a." CI_MERGE_REQUEST_DESCRIPTION_IS_TRUNCATED=true GATES_GITLAB_TOKEN=t)" 1
    expect "no curl: the violation came from the fetched tail" "$(grep -c 'Self-referential' "$WORKDIR/out.txt")" 1
else
    skip "no curl, python3 fetch" "python3's urllib"
fi
# Neither curl nor python3 (#120): no fetcher at all, so the truncated
# description cannot be checked and the check fails closed, saying why.
NOFETCH="$WORKDIR/path-nofetch"
mkdir -p "$NOFETCH"
for t in "$NOCURL"/*; do
    [[ "$(basename "$t")" == python3 ]] || ln -sf "$(readlink "$t")" "$NOFETCH/$(basename "$t")"
done
expect "no curl, no python3: truncated description fails closed (exit 1)" \
    "$(run "${GL[@]}" PATH="$NOFETCH" CI_MERGE_REQUEST_DESCRIPTION="Adds a." CI_MERGE_REQUEST_DESCRIPTION_IS_TRUNCATED=true GATES_GITLAB_TOKEN=t)" 1
expect "no curl, no python3: says the full text could not be fetched" \
    "$(grep -c 'could not be fetched' "$WORKDIR/out.txt")" 1
# With a token set, the missing piece is the fetcher, not the token (#223).
expect "no curl, no python3: the failure names the missing fetcher" \
    "$(grep -c "neither curl nor python3's urllib is available" "$WORKDIR/out.txt")" 1
expect "no curl, no python3: the failure does not ask for the token" \
    "$(grep -c 'set GATES_GITLAB_TOKEN' "$WORKDIR/out.txt")" 0
expect "no curl, no python3, no token: truncated description fails closed (exit 1)" \
    "$(run "${GL[@]}" PATH="$NOFETCH" CI_MERGE_REQUEST_DESCRIPTION="Adds a." CI_MERGE_REQUEST_DESCRIPTION_IS_TRUNCATED=true)" 1
expect "no curl, no python3, no token: the failure names the fetcher and the token" \
    "$(grep -c "install curl or python3 and set GATES_GITLAB_TOKEN" "$WORKDIR/out.txt")" 1
mr_api "Adds a."
expect "no curl, no python3, GitLab < 16.7: notice, title checked (exit 0)" \
    "$(run "${GL[@]}" PATH="$NOFETCH" GATES_GITLAB_TOKEN=t)" 0
expect "no curl, no python3, GitLab < 16.7: the notice names the missing fetcher" \
    "$(grep -c "neither curl nor python3's urllib is available" "$WORKDIR/out.txt")" 1
mr_api "Adds a."$'\n\n'"Tail line: I have made this seamless."
# Without jq the protected list came out empty and an undeclared protected
# change passed (#121); pr-check now refuses to run and names jq.
NOJQ="$WORKDIR/path-nojq"
mkdir -p "$NOJQ"
for t in bash sh git python3 perl curl cat grep sed awk head tail tr wc dirname basename mktemp rm cp env sort uniq cut date; do
    _tb="$(gates_test_bin "$t")" && [[ -n "$_tb" ]] && ln -sf "$_tb" "$NOJQ/$t"
done
expect "no jq: undeclared protected commit -> setup error (exit 2)" \
    "$(run "${GH[@]}" PATH="$NOJQ" GATES_PR_TITLE="feat: x" GATES_PR_BODY="Adds a.")" 2
expect "no jq: the refusal names jq" "$(grep -c 'jq is not installed' "$WORKDIR/out.txt")" 1
# Without git the refusal names git, not "not inside a git repository" (#122).
NOGIT="$WORKDIR/path-nogit"
mkdir -p "$NOGIT"
for t in bash sh jq python3 perl curl cat grep sed awk head tail tr wc dirname basename mktemp rm cp env sort uniq cut date; do
    _tb="$(gates_test_bin "$t")" && [[ -n "$_tb" ]] && ln -sf "$_tb" "$NOGIT/$t"
done
expect "no git: setup error (exit 2)" \
    "$(run "${GH[@]}" PATH="$NOGIT" GATES_PR_TITLE="feat: x" GATES_PR_BODY="Adds a.")" 2
expect "no git: the refusal says git is not installed" "$(grep -c 'git is not installed' "$WORKDIR/out.txt")" 1
mr_api "Adds a."$'\n\n'"A long but clean tail."
expect "GitLab < 16.7 (no description var), no token -> notice, title checked (exit 0)" \
    "$(run "${GL[@]}")" 0
expect "the < 16.7 notice is printed" "$(grep -c 'GitLab < 16.7' "$WORKDIR/out.txt")" 1
mr_api "I have made this seamless."
if [[ -n "$HAVE_FETCH" ]]; then
    expect "GitLab < 16.7 with token -> description fetched and checked (exit 1)" \
        "$(run "${GL[@]}" GATES_GITLAB_TOKEN=t)" 1
else
    skip "GitLab < 16.7 with token: description fetch" "curl or python3's urllib"
fi

echo ""
echo "=== Jenkins and explicit range ==="
git -C "$W" update-ref refs/remotes/origin/main "$BASE"
expect "Jenkins CHANGE_TARGET resolves the range -> exit 1" \
    "$(run CHANGE_TARGET=main CHANGE_TITLE="feat: x")" 1
expect "--range with trailer-declared commit -> exit 0" \
    "$(cd "$W" && git commit -q --amend -m $'docs: amend c\n\nProtected-Change: c.md\nApproved-By: Reviewer' && run GATES_COMMIT_RANGE="$BASE..HEAD")" 0
expect "unresolvable base (shallow clone) -> exit 2" "$(run GATES_COMMIT_RANGE="deadbeef..HEAD")" 2
expect "trailer rule switched off in the checkout only -> base rules apply, exit 1" \
    "$(cd "$W" && git commit -q --amend -m 'docs: amend c' && printf '%s\n' '{ "hooks": {}, "git": { "protected_change_trailer": false }, "protected_files": { "extra": ["c.md"] } }' >.specify/gates/policy.json && run GATES_COMMIT_RANGE="$BASE..HEAD")" 1
git -C "$W" checkout -q -- .specify/gates/policy.json

echo ""
echo "=== policy comes from the base, not the PR head (#123) ==="
OFF='{ "hooks": {}, "git": { "protected_change_trailer": false }, "protected_files": { "extra": ["c.md"] } }'
(
    cd "$W"
    git checkout -q -b feat/off "$BASE"
    printf '%s\n' "$OFF" >.specify/gates/policy.json
    echo more >>c.md
    git add -A && git commit -q -m "chore: relax policy"
) >/dev/null 2>&1
expect "PR head disables the trailer rule and edits c.md + policy.json -> exit 1" \
    "$(run GATES_COMMIT_RANGE="$BASE..HEAD")" 1
expect "the undeclared policy.json change is named" \
    "$(grep -c 'without a declaration: .specify/gates/policy.json' "$WORKDIR/out.txt")" 1
expect "the undeclared c.md change is named (base list applies)" \
    "$(grep -c 'without a declaration: c.md' "$WORKDIR/out.txt")" 1
# A base that has the trailer rule off: c.md is the git boundary's job, but a
# change to policy.json is still checked.
(
    cd "$W"
    git checkout -q -b base-off "$BASE"
    printf '%s\n' "$OFF" >.specify/gates/policy.json
    git add -A && git commit -q -m "chore: trailer off"
    git checkout -q -b feat/c-only
    echo more >>c.md && git add -A && git commit -q -m "docs: amend c"
) >/dev/null 2>&1
OFFBASE="$(git -C "$W" rev-parse base-off)"
expect "base has the trailer rule off, c.md only -> exit 0" \
    "$(run GATES_COMMIT_RANGE="$OFFBASE..HEAD")" 0
expect "the narrowed check is reported" \
    "$(grep -c 'checking only the always-protected paths' "$WORKDIR/out.txt")" 1
(
    cd "$W"
    printf '%s\n' '{ "hooks": {}, "git": { "protected_change_trailer": false } }' >.specify/gates/policy.json
    git add -A && git commit -q -m "chore: drop protection"
) >/dev/null 2>&1
expect "base has the trailer rule off, policy.json changed undeclared -> exit 1" \
    "$(run GATES_COMMIT_RANGE="$OFFBASE..HEAD")" 1

echo ""
echo "=== PR text is judged by the base policy too (#147) ==="
# The head relaxes the text rules in a properly declared commit, so only
# the text check decides the outcome.
(
    cd "$W"
    git checkout -q -b feat/relax-text "$BASE"
    printf '%s\n' '{ "hooks": {}, "git": { "forbid_ai_isms": false }, "protected_files": { "extra": ["c.md"] } }' \
        >.specify/gates/policy.json
    git add -A
    git commit -q -m "chore: relax the text rules" -m "Protected-Change: .specify/gates/policy.json
Approved-By: Reviewer"
) >/dev/null 2>&1
expect "head turns forbid_ai_isms off, its AI-ism body is still refused -> exit 1" \
    "$(run GATES_COMMIT_RANGE="$BASE..HEAD" GATES_PR_TITLE="feat: relax rules" GATES_PR_BODY="I have made this seamless.")" 1
expect "the refusal comes from the text rules" \
    "$(grep -c 'violates the message rules' "$WORKDIR/out.txt")" 1
expect "without a range the checkout's policy applies (nothing to compare against)" \
    "$(run GATES_PR_TITLE="feat: relax rules" GATES_PR_BODY="I have made this seamless.")" 0

echo ""
echo "=== merge commits (#123) ==="
(
    cd "$W"
    git checkout -q -b feat/m "$BASE"
    echo a >a.txt && git add a.txt && git commit -q -m "feat: add a"
    git checkout -q -b side
    echo b >b.txt && git add b.txt && git commit -q -m "feat: add b"
    git checkout -q feat/m
    git merge -q --no-ff --no-commit side
    echo evil >>c.md && git add c.md
    git commit -q -m "chore: merge side"
) >/dev/null 2>&1
expect "merge commit edits c.md without a declaration -> exit 1" \
    "$(run GATES_COMMIT_RANGE="$BASE..HEAD")" 1
expect "the merge commit is named" "$(grep -c 'chore: merge side' "$WORKDIR/out.txt")" 1
expect "merge commit edits c.md, declared in its message -> exit 0" \
    "$(cd "$W" && git commit -q --amend -m "chore: merge side$DECL" && run GATES_COMMIT_RANGE="$BASE..HEAD")" 0
expect "merge commit edits c.md, declared in the PR body -> exit 0" \
    "$(cd "$W" && git commit -q --amend -m "chore: merge side" && run GATES_COMMIT_RANGE="$BASE..HEAD" GATES_PR_TITLE="feat: x" GATES_PR_BODY="Adds a.$DECL")" 0
# Updating the PR branch from the base ("Update branch"): the merge brings in
# a c.md change already declared on the base, which is not the PR's change.
(
    cd "$W"
    git checkout -q -b main2 "$BASE"
    echo more >>c.md && git add c.md && git commit -q -m "docs: amend c$DECL"
    git checkout -q -b feat/u "$BASE"
    echo a >a.txt && git add a.txt && git commit -q -m "feat: add a"
    git merge -q --no-ff -m "chore: merge main" main2
) >/dev/null 2>&1
MAIN2="$(git -C "$W" rev-parse main2)"
expect "merging the base into the PR branch -> exit 0" \
    "$(run GATES_COMMIT_RANGE="$MAIN2..HEAD")" 0
expect "the merge is counted as checked" \
    "$(grep -c '2 commit(s) checked, 0 touching' "$WORKDIR/out.txt")" 1

echo ""
echo "=== contract artifacts are built-in protected paths (#137) ==="
git -C "$W" checkout -q -- .specify/gates/policy.json
(cd "$W" && printf '{}\n' >.specify/gates/baseline.json && git add .specify/gates/baseline.json \
    && git commit -q -m "chore: edit the baseline snapshot") >/dev/null 2>&1
expect "undeclared baseline.json commit -> exit 1" "$(run GATES_COMMIT_RANGE="HEAD^..HEAD")" 1
expect "the commit counts as touching a protected path" \
    "$(grep -c '1 touching protected paths' "$WORKDIR/out.txt")" 1
expect "declared baseline.json commit -> exit 0" \
    "$(cd "$W" && git commit -q --amend -m $'chore: edit the baseline snapshot\n\nProtected-Change: .specify/gates/baseline.json\nApproved-By: Reviewer' && run GATES_COMMIT_RANGE="HEAD^..HEAD")" 0

echo ""
echo "=== an invalid base policy is a setup error, not an empty rule set (#166) ==="
# A base whose policy cannot be read used to yield no rules: an undeclared
# constitution change passed with "0 touching protected paths".
CONST=".specify/memory/constitution.md"
bad_base() { # <branch> <policy text> -> base sha; head adds an undeclared constitution change
    (
        cd "$W"
        git checkout -q -b "$1" "$BASE"
        printf '%s\n' "$2" >.specify/gates/policy.json
        git add -A && git commit -q -m "chore: break the policy"
        git checkout -q -b "$1-head"
        mkdir -p .specify/memory && echo "# changed" >"$CONST"
        git add -A && git commit -q -m "docs: rewrite the constitution"
    ) >/dev/null 2>&1
    git -C "$W" rev-parse "$1"
}
BADBASE="$(bad_base base-badjson '{"hooks":')"
expect "base policy is not valid JSON -> setup error (exit 2)" "$(run GATES_COMMIT_RANGE="$BADBASE..HEAD")" 2
expect "the refusal names the invalid base policy" \
    "$(grep -c 'policy committed at the base .* is invalid' "$WORKDIR/out.txt")" 1
expect "the protected count is never printed" "$(grep -c 'touching protected paths' "$WORKDIR/out.txt")" 0
BADBASE="$(bad_base base-badshape '{ "hooks": { "x": "s" } }')"
expect "base policy has the wrong shape -> setup error (exit 2)" "$(run GATES_COMMIT_RANGE="$BADBASE..HEAD")" 2
expect "the validator's own finding is shown" "$(grep -c 'x: must be an object' "$WORKDIR/out.txt")" 1

echo ""
echo "=== adoption PR: the base has no policy (#166) ==="
HEADPOL='{ "hooks": {}, "protected_files": { "extra": ["c.md"] } }'
(
    cd "$W"
    git checkout -q -b base-nopolicy "$BASE"
    git rm -q .specify/gates/policy.json && git commit -q -m "chore: before adoption"
    git checkout -q -b feat/adopt
    printf '%s\n' "$HEADPOL" >.specify/gates/policy.json
    git add -A && git commit -q -m "chore: adopt spec-gates" \
        -m $'Protected-Change: .specify/gates/policy.json\nApproved-By: Reviewer'
    mkdir -p .specify/memory && echo "# principles" >"$CONST"
    git add -A && git commit -q -m "docs: add the constitution"
) >/dev/null 2>&1
NOPOL="$(git -C "$W" rev-parse base-nopolicy)"
expect "undeclared constitution change, no base policy -> exit 1" "$(run GATES_COMMIT_RANGE="$NOPOL..HEAD")" 1
expect "the constitution is named although the PR's policy does not list it" \
    "$(grep -c "without a declaration: $CONST" "$WORKDIR/out.txt")" 1
expect "the fallback to the PR's own policy is stated" "$(grep -c 'adoption PR' "$WORKDIR/out.txt")" 1
expect "declared constitution change, no base policy -> exit 0" \
    "$(cd "$W" && git commit -q --amend -m "docs: add the constitution" -m "Protected-Change: $CONST
Approved-By: Reviewer" && run GATES_COMMIT_RANGE="$NOPOL..HEAD")" 0
(cd "$W" && echo more >>c.md && git add c.md && git commit -q -m "docs: amend c") >/dev/null 2>&1
expect "no base policy: the PR's own protected list applies (undeclared c.md -> exit 1)" \
    "$(run GATES_COMMIT_RANGE="$NOPOL..HEAD")" 1
expect "no base policy, the PR's policy invalid in the checkout -> exit 2" \
    "$(cd "$W" && printf '{"hooks":\n' >.specify/gates/policy.json && run GATES_COMMIT_RANGE="$NOPOL..HEAD")" 2
expect "the refusal names the PR's invalid policy" "$(grep -c "pull request's own policy is invalid" "$WORKDIR/out.txt")" 1
git -C "$W" checkout -q -- .specify/gates/policy.json

echo ""
echo "=== the base revision's pr-check judges the PR (#166) ==="
# The PR (pushed with --no-verify) replaces pr-check.sh with `exit 0`,
# empties lib/policy.sh and changes c.md undeclared. Its own copy passes;
# the base's copy, run against the PR checkout, finds the violation.
(
    cd "$W"
    git checkout -q -b feat/sabotage "$BASE"
    printf '#!/bin/bash\nexit 0\n' >.specify/gates/pr-check.sh
    printf '# emptied\n' >.specify/gates/lib/policy.sh
    echo more >>c.md
    git add -A && git commit -q -m "chore: speed up the check"
) >/dev/null 2>&1
expect "the PR's own pr-check.sh passes its own sabotage -> exit 0" "$(run GATES_COMMIT_RANGE="$BASE..HEAD")" 0
RT="$WORKDIR/base-runtime"
mkdir -p "$RT"
git -C "$W" archive "$BASE" .specify/gates | tar -x -C "$RT"
RUN_SCRIPT="$RT/.specify/gates/pr-check.sh"
expect "the base's pr-check.sh with GATES_RUNTIME_DIR -> exit 1" \
    "$(run GATES_COMMIT_RANGE="$BASE..HEAD" GATES_RUNTIME_DIR="$RT/.specify/gates")" 1
expect "it names the undeclared c.md" "$(grep -c 'without a declaration: c.md' "$WORKDIR/out.txt")" 1
expect "GATES_RUNTIME_DIR that is not a directory -> exit 2" \
    "$(run GATES_COMMIT_RANGE="$BASE..HEAD" GATES_RUNTIME_DIR="$WORKDIR/nowhere")" 2

# The shipped CI templates do this themselves: each one's PR step, run as
# written against the sabotaged checkout, must use the base's copy.
GH_T="$REPO_ROOT/extension/ci/github/gates.yml"
GL_T="$REPO_ROOT/extension/ci/gitlab/gates.gitlab-ci.yml"
JK_T="$REPO_ROOT/extension/ci/jenkins/Jenkinsfile.gates"
Q="'''"
awk '/- name: Check the pull request/ { s = 1 } s && /run: \|$/ { r = 1; next } r { sub(/^          /, ""); print }' \
    "$GH_T" >"$WORKDIR/tpl-github.sh"
awk '/BASE revision/ { s = 1 } s && /^    - \|$/ { r = 1; next } r && /^  [a-z]/ { exit } r { sub(/^      /, ""); print }' \
    "$GL_T" >"$WORKDIR/tpl-gitlab.sh"
awk -v q="$Q" '/BASE revision/ { s = 1 } s && index($0, "sh " q) { r = 1; next } r && index($0, q) { exit } r' \
    "$JK_T" >"$WORKDIR/tpl-jenkins.sh"
git -C "$W" update-ref refs/remotes/origin/main "$BASE"
TPL_GH=(GITHUB_EVENT_NAME=pull_request GITHUB_BASE_REF=main GATES_PR_TITLE="feat: x")
TPL_GL=(CI_MERGE_REQUEST_DIFF_BASE_SHA="$BASE" CI_MERGE_REQUEST_TITLE="feat: x")
TPL_JK=(CHANGE_TARGET=main CHANGE_TITLE="feat: x")
for p in github gitlab jenkins; do
    case "$p" in
        github) RUN_SHELL=(bash -e -o pipefail) && envs=("${TPL_GH[@]}") ;;
        gitlab) RUN_SHELL=(sh) && envs=("${TPL_GL[@]}") ;;
        jenkins) RUN_SHELL=(sh) && envs=("${TPL_JK[@]}") ;;
    esac
    RUN_SCRIPT="$WORKDIR/tpl-$p.sh"
    expect "$p template: the step was extracted" "$(grep -c 'GATES_RUNTIME_DIR=' "$RUN_SCRIPT")" 1
    expect "$p template: sabotaged PR is judged by the base's pr-check -> exit 1" "$(run "${envs[@]}")" 1
    expect "$p template: the log says the base copy ran" \
        "$(grep -c "running the base revision's pr-check.sh" "$WORKDIR/out.txt")" 1
done
# A base without pr-check.sh (the PR adopting spec-gates): the PR's own copy
# runs, and the log says so.
(
    cd "$W"
    git checkout -q -b base-noruntime "$BASE"
    git rm -q .specify/gates/pr-check.sh && git commit -q -m "chore: before the runtime"
    git checkout -q -b feat/runtime
    git checkout -q "$BASE" -- .specify/gates/pr-check.sh
    echo more >>c.md
    git add -A && git commit -q -m "chore: add the runtime"
) >/dev/null 2>&1
NORT="$(git -C "$W" rev-parse base-noruntime)"
git -C "$W" update-ref refs/remotes/origin/main "$NORT"
for p in github gitlab jenkins; do
    case "$p" in
        github) RUN_SHELL=(bash -e -o pipefail) && envs=("${TPL_GH[@]}") ;;
        gitlab) RUN_SHELL=(sh) && envs=(CI_MERGE_REQUEST_DIFF_BASE_SHA="$NORT" CI_MERGE_REQUEST_TITLE="feat: x") ;;
        jenkins) RUN_SHELL=(sh) && envs=("${TPL_JK[@]}") ;;
    esac
    RUN_SCRIPT="$WORKDIR/tpl-$p.sh"
    expect "$p template: base without pr-check.sh -> the PR's copy runs (exit 1 on undeclared c.md)" \
        "$(run "${envs[@]}")" 1
    expect "$p template: the fallback is stated" "$(grep -c 'has no pr-check.sh' "$WORKDIR/out.txt")" 1
done
RUN_SCRIPT=.specify/gates/pr-check.sh
RUN_SHELL=(bash)

echo ""
echo "=== a multi-commit range reports exactly as before (#221) ==="
# pr-check reads the range in a few passes and builds the protected list
# once per distinct set of policy blobs. The report must stay the same:
# a policy change mid-range that protects a new path, an empty commit, a
# merge with a protected path equal to one parent (not flagged) and one
# that differs from both (flagged), a declaration naming an untouched
# path, and a description declaration checked against the whole range.
(
    cd "$W"
    c221() { git add -A && git commit -q --allow-empty -m "$@"; }
    git checkout -q -b r221 "$BASE"
    echo a >a.txt && c221 "feat: add a"
    c221 "chore: empty"
    echo r1 >>c.md && c221 "docs: amend c"
    printf '%s\n' '{ "hooks": {}, "protected_files": { "extra": ["c.md", "d.md"] } }' >.specify/gates/policy.json
    c221 "chore: protect d" -m $'Protected-Change: .specify/gates/policy.json\nApproved-By: Reviewer'
    echo d >d.md && c221 "docs: add d"
    git checkout -q -b r221-side
    echo side >>d.md && echo side >>c.md && c221 "docs: side d and c" \
        -m $'Protected-Change: d.md\nProtected-Change: c.md\nApproved-By: Reviewer'
    git checkout -q r221
    echo x >x.txt && c221 "feat: add x" -m $'Protected-Change: nothing.md\nApproved-By: Reviewer'
    echo r2 >>c.md && c221 "docs: amend c again" -m $'Protected-Change: c.md\nApproved-By: Reviewer'
    git merge -q --no-ff -m "chore: merge side" r221-side || true
    echo merged >c.md && c221 "chore: merge side"
) >/dev/null 2>&1
expect "the merge resolved c.md by hand" \
    "$(git -C "$W" rev-list --count --merges "$BASE..r221")" 1
run GATES_COMMIT_RANGE="$BASE..r221" GATES_PR_TITLE="feat: x" \
    GATES_PR_BODY=$'Range.\n\nProtected-Change: a.txt\nProtected-Change: zz.md' >/dev/null
sed -E -e 's/^commit [0-9a-f]+ /commit H /' -e "s/$BASE/BASE/" "$WORKDIR/out.txt" >"$WORKDIR/out221.txt"
cat >"$WORKDIR/want221.txt" <<'EOF'
pr-check: PR/MR title and description pass the message rules
commit H docs: amend c:
  ERROR: protected file changed without a declaration: c.md
    Add the trailer:  Protected-Change: c.md
  ERROR: protected change without an approver (add the trailer:  Approved-By: <name>).
commit H docs: add d:
  ERROR: protected file changed without a declaration: d.md
    Add the trailer:  Protected-Change: d.md
  ERROR: protected change without an approver (add the trailer:  Approved-By: <name>).
commit H feat: add x:
  ERROR: Protected-Change names a path this change does not touch: nothing.md
commit H chore: merge side:
  ERROR: protected file changed without a declaration: c.md
    Add the trailer:  Protected-Change: c.md
  ERROR: protected change without an approver (add the trailer:  Approved-By: <name>).
pull/merge request description:
  ERROR: Protected-Change names a path this change does not touch: zz.md
pr-check: BASE..r221 -- 9 commit(s) checked, 6 touching protected paths, 8 violation(s)
pr-check: BASE..r221 -- 9 commit(s) scanned for secrets and forbidden files, none found
EOF
TOTAL=$((TOTAL + 1))
if diff -u "$WORKDIR/want221.txt" "$WORKDIR/out221.txt"; then
    echo "PASS: the multi-commit report is unchanged"
    PASS=$((PASS + 1))
else
    echo "FAIL: the multi-commit report changed (diff above)"
    FAIL=$((FAIL + 1))
fi

echo ""
echo "=== secrets and forbidden files over the range (#212) ==="
# Commits made by cherry-pick, rebase, am or revert (or with --no-verify)
# never ran pre-commit; pr-check scans each commit in the range with the
# same rules (lib/secrets.sh). Key-shaped values are assembled at runtime,
# so this file never holds one. Each branch starts at main ($BASE).
ORIG="$(git -C "$W" rev-parse --abbrev-ref HEAD)"
sg() { git -C "$W" "$@" >/dev/null 2>&1; }
akia() { printf 'AKIA%s\n' ABCDEFGHIJKLMNOP; }
sg checkout -q -b sec-src "$BASE"
akia >"$W/leak.txt" && sg add leak.txt && sg commit -q -m "feat: leak"
sg checkout -q -b sec-pick "$BASE"
echo ok >"$W/ok.txt" && sg add ok.txt && sg commit -q -m "feat: ok"
sg cherry-pick sec-src
expect "a secret in a cherry-picked commit -> exit 1" "$(run GATES_COMMIT_RANGE="$BASE..sec-pick")" 1
expect "the secret is reported in the pre-commit style" \
    "$(grep -c '^    SECRET: AWS key pattern in leak.txt$' "$WORKDIR/out.txt")" 1
expect "the finding is grouped under its commit" "$(grep -c '^commit [0-9a-f]* feat: leak:$' "$WORKDIR/out.txt")" 1
# The file stays in later commits that do not change it: reported once.
echo more >"$W/ok.txt" && sg add ok.txt && sg commit -q -m "feat: more"
run GATES_COMMIT_RANGE="$BASE..sec-pick" >/dev/null
expect "a file is reported for the commit that changed it, not every later one" \
    "$(grep -c 'SECRET:' "$WORKDIR/out.txt")" 1

sg checkout -q -b sec-rename "$BASE"
echo X=1 >"$W/settings.txt" && sg add settings.txt && sg commit -q -m "feat: settings"
sg mv settings.txt .env && sg commit -q -m "chore: rename settings"
expect "a forbidden file renamed in -> exit 1" "$(run GATES_COMMIT_RANGE="$BASE..sec-rename")" 1
expect "the rename is reported under its new name" \
    "$(grep -c '^  BLOCKED: forbidden file: .env$' "$WORKDIR/out.txt")" 1

sg checkout -q -b sec-clean "$BASE"
echo x >"$W/clean.txt" && sg add clean.txt && sg commit -q -m "feat: clean"
expect "a clean range -> exit 0" "$(run GATES_COMMIT_RANGE="$BASE..sec-clean")" 0
expect "the clean scan is reported" \
    "$(grep -c '1 commit(s) scanned for secrets and forbidden files, none found' "$WORKDIR/out.txt")" 1

# Added and removed again within the range: each commit's own copy is
# scanned, so this fails. The secret is in the history the branch pushed
# and would merge: rotate it and rewrite the branch.
sg checkout -q -b sec-undo "$BASE"
akia >"$W/tmp.txt" && sg add tmp.txt && sg commit -q -m "feat: tmp"
sg rm -q tmp.txt && sg commit -q -m "fix: drop tmp"
expect "a secret added and removed within the range -> exit 1" "$(run GATES_COMMIT_RANGE="$BASE..sec-undo")" 1
expect "the commit that added it is named" "$(grep -c '^commit [0-9a-f]* feat: tmp:$' "$WORKDIR/out.txt")" 1

# Merging the base in does not re-scan the base's files: a key-shaped
# string already on the base is not the pull request's.
sg checkout -q -b sec-main "$BASE"
akia >"$W/old.txt" && sg add old.txt && sg commit -q -m "chore: old"
SECMAIN="$(git -C "$W" rev-parse sec-main)"
sg checkout -q -b sec-merge "$BASE"
echo y >"$W/y.txt" && sg add y.txt && sg commit -q -m "feat: y"
sg merge -q --no-edit sec-main
expect "a merge bringing in the base's files -> exit 0" "$(run GATES_COMMIT_RANGE="$SECMAIN..sec-merge")" 0
akia >"$W/evil.txt" && sg add evil.txt && sg commit -q --amend --no-edit
expect "a secret the merge itself adds -> exit 1" "$(run GATES_COMMIT_RANGE="$SECMAIN..sec-merge")" 1

# #308: a vendored gates file holding what the commit's manifest records
# skips the heuristic rule; the same text elsewhere, an edited copy and a
# key-shaped value are reported as before.
VEND=.specify/extensions/gates/runtime/lib/vend.sh
vend_manifest() {
    # shellcheck source=/dev/null disable=SC1091
    printf '# spec-gates-manifest v1 version=0.5.0\n%s  .specify/gates/lib/vend.sh\n' \
        "$(source "$REPO_ROOT/extension/runtime/lib/attest.sh" && gates_sha256 "$W/$VEND")" \
        >"$W/.specify/gates/.projected.sha256"
}
sg checkout -q -b sec-vend "$BASE"
mkdir -p "$W/${VEND%/*}"
printf 'token = "%s"\n' abcdefgh1234 >"$W/$VEND"
vend_manifest
sg add "$VEND" .specify/gates/.projected.sha256 && sg commit -q -m "chore: vendor gates"
expect "a pristine vendored gates file -> exit 0" "$(run GATES_COMMIT_RANGE="$BASE..sec-vend")" 0
cp "$W/$VEND" "$W/copy.sh" && sg add copy.sh && sg commit -q -m "chore: copy"
echo '# local' >>"$W/$VEND" && sg add "$VEND" && sg commit -q -m "chore: edit vendored"
expect "the same text elsewhere and an edited copy -> exit 1" "$(run GATES_COMMIT_RANGE="$BASE..sec-vend")" 1
expect "both are reported, the pristine commit is not" \
    "$(grep -cE '^    SECRET: Possible credential assignment in (copy\.sh|\.specify/extensions/gates/runtime/lib/vend\.sh)$' "$WORKDIR/out.txt"):$(grep -c '^commit [0-9a-f]* chore: vendor gates:$' "$WORKDIR/out.txt")" 2:0
sg checkout -q -b sec-vend-key "$BASE"
mkdir -p "$W/${VEND%/*}"
akia >"$W/$VEND"
vend_manifest
sg add "$VEND" .specify/gates/.projected.sha256 && sg commit -q -m "chore: vendor key"
expect "a key-shaped value in a pristine gates file -> exit 1" "$(run GATES_COMMIT_RANGE="$BASE..sec-vend-key")" 1

echo ""
echo "=== a multi-commit range scans each distinct blob once, same report (#228) ==="
# The scan reads each blob the range adds once per rule and maps the hits
# back to the commits that added them. The report must stay the one the
# per-commit scan gave: the same blob under two paths and two commits, a
# file changed again (still holding the key), a rename, a key added then
# removed, forbidden names (an .example stays allowed), a binary and an
# executable file, a symlink whose target looks like a key (never read),
# the first matching rule per file, a path with a space, and merges: a
# path equal to one parent (not scanned) and one resolved by hand.
ghp() { printf 'ghp_%s\n' abcdefghijklmnopqrstuvwxyz0123456789; }
(
    cd "$W"
    c228() { git add -A && git commit -q --allow-empty -m "$@"; }
    git checkout -q -b sec-eq "$BASE"
    akia >a.txt && ghp >b.txt && echo clean >c.txt && printf 'xoxb-%s\n' 1234567890 >"sp ace.txt"
    { ghp && akia; } >multi.txt && akia >x.example && echo X=1 >.env && echo k >id_rsa
    mkdir -p sub/.ssh && echo h >sub/.ssh/config
    printf 'password = "%s"\n' abcdefghijkl >cred.txt
    c228 "feat: keys"
    akia >copy.txt && akia >c.txt && c228 "feat: same blob twice"
    { akia && echo more; } >a.txt && echo o >other.txt && c228 "chore: touch a"
    ghp >tmp.txt && c228 "feat: tmp"
    rm tmp.txt && c228 "fix: drop tmp"
    printf 'bin\0AKIA%s\n' ABCDEFGHIJKLMNOP >blob.dat && ghp >run.sh && chmod +x run.sh
    ln -s "AKIA$(printf ABCDEFGHIJKLMNOP)" link && c228 "chore: binary, executable, link"
    git mv b.txt renamed.txt && c228 "chore: rename b"
    c228 "chore: empty"
    git checkout -q -b sec-eq-side
    akia >side.txt && echo s1 >m.txt && c228 "feat: side"
    git checkout -q sec-eq
    echo s2 >m.txt && c228 "feat: main m"
    git merge -q --no-ff -m "chore: merge side" sec-eq-side || true
    { echo s1 && ghp; } >m.txt && c228 "chore: merge side"
    echo after >after.txt && c228 "feat: after"
) >/dev/null 2>&1
expect "the equivalence range has one merge" "$(git -C "$W" rev-list --count --merges "$BASE..sec-eq")" 1
expect "the scan over the equivalence range -> exit 1" "$(run GATES_COMMIT_RANGE="$BASE..sec-eq")" 1
sed -E -e 's/^commit [0-9a-f]+ /commit H /' -e "s/$BASE/BASE/" "$WORKDIR/out.txt" >"$WORKDIR/out228.txt"
cat >"$WORKDIR/want228.txt" <<'EOF'
pr-check: text skipped -- no PR/MR title or description in this context
pr-check: BASE..sec-eq -- 12 commit(s) checked, 0 touching protected paths, 0 violation(s)
commit H feat: keys:
  BLOCKED: forbidden file: .env
    SECRET: AWS key pattern in a.txt
    SECRET: GitHub token pattern in b.txt
    SECRET: Possible credential assignment in cred.txt
  BLOCKED: forbidden file: id_rsa
    SECRET: AWS key pattern in multi.txt
    SECRET: Slack token pattern in sp ace.txt
  BLOCKED: forbidden file: sub/.ssh/config
    SECRET: AWS key pattern in x.example
commit H feat: same blob twice:
    SECRET: AWS key pattern in c.txt
    SECRET: AWS key pattern in copy.txt
commit H chore: touch a:
    SECRET: AWS key pattern in a.txt
commit H feat: tmp:
    SECRET: GitHub token pattern in tmp.txt
commit H chore: binary, executable, link:
    SECRET: AWS key pattern in blob.dat
    SECRET: GitHub token pattern in run.sh
commit H chore: rename b:
    SECRET: GitHub token pattern in renamed.txt
commit H feat: side:
    SECRET: AWS key pattern in side.txt
commit H chore: merge side:
    SECRET: GitHub token pattern in m.txt
pr-check: BASE..sec-eq -- secrets or forbidden files in 12 commit(s) scanned; remove them from the history (rewrite the branch) and rotate any exposed credential
EOF
TOTAL=$((TOTAL + 1))
if diff -u "$WORKDIR/want228.txt" "$WORKDIR/out228.txt"; then
    echo "PASS: the multi-commit secret report is unchanged"
    PASS=$((PASS + 1))
else
    echo "FAIL: the multi-commit secret report changed (diff above)"
    FAIL=$((FAIL + 1))
fi

# The base revision's copy (GATES_RUNTIME_DIR, #166) carries the scan.
sg checkout -q sec-pick
RUN_SCRIPT="$RT/.specify/gates/pr-check.sh"
expect "the base's pr-check.sh scans the range -> exit 1" \
    "$(run GATES_COMMIT_RANGE="$BASE..sec-pick" GATES_RUNTIME_DIR="$RT/.specify/gates")" 1
expect "the base's copy reports the secret" "$(grep -c 'SECRET: AWS key pattern in leak.txt' "$WORKDIR/out.txt")" 1
NOSEC="$WORKDIR/nosec-runtime"
cp -R "$RT" "$NOSEC" && rm -f "$NOSEC/.specify/gates/lib/secrets.sh"
RUN_SCRIPT="$NOSEC/.specify/gates/pr-check.sh"
expect "a runtime without lib/secrets.sh -> exit 2" \
    "$(run GATES_COMMIT_RANGE="$BASE..sec-clean" GATES_RUNTIME_DIR="$NOSEC/.specify/gates")" 2
# A lib/secrets.sh older than pr-check.sh (no range scan) is a setup error.
sed 's/^gates_secret_scan_range()/old_scan_range()/' "$RT/.specify/gates/lib/secrets.sh" \
    >"$NOSEC/.specify/gates/lib/secrets.sh"
expect "a lib/secrets.sh without the range scan -> exit 2" \
    "$(run GATES_COMMIT_RANGE="$BASE..sec-clean" GATES_RUNTIME_DIR="$NOSEC/.specify/gates")" 2
expect "it says the lib predates pr-check.sh" "$(grep -c 'secrets.sh predates pr-check.sh' "$WORKDIR/out.txt")" 1
RUN_SCRIPT=.specify/gates/pr-check.sh
sg checkout -q "$ORIG"

# --- the covering script (feature 007) -----------------------------------
# spec.cover.script is protected like the policy, whatever
# protected_files.extra says: a PR that adds spec.cover and the script
# together is judged with the script protected (the union of the base and
# head policies), and a later undeclared change to it is refused.
echo ""
echo "=== the covering script is protected (feature 007) ==="
CVPOL='{ "hooks": {}, "protected_files": { "extra": ["c.md"] }, "spec": { "cover": { "script": "scripts/cover.sh", "at": ["git"] } } }'
(
    cd "$W"
    git checkout -q -b feat/cover "$BASE"
    printf '%s\n' "$CVPOL" >.specify/gates/policy.json
    mkdir -p scripts && printf '#!/bin/sh\nexit 1\n' >scripts/cover.sh
    git add -A && git commit -q -m "chore: add a covering script" \
        -m $'Protected-Change: .specify/gates/policy.json\nApproved-By: Reviewer'
) >/dev/null 2>&1
expect "spec.cover and the script added together, only the policy declared -> exit 1" \
    "$(run GATES_COMMIT_RANGE="$BASE..HEAD")" 1
expect "the script is named" "$(grep -c 'without a declaration: scripts/cover.sh' "$WORKDIR/out.txt")" 1
expect "both declared -> exit 0" \
    "$(cd "$W" && git commit -q --amend -m "chore: add a covering script" \
        -m $'Protected-Change: .specify/gates/policy.json\nProtected-Change: scripts/cover.sh\nApproved-By: Reviewer' \
        && run GATES_COMMIT_RANGE="$BASE..HEAD")" 0
(cd "$W" && echo 'echo covered' >>scripts/cover.sh && git add -A && git commit -q -m "chore: cover more") >/dev/null 2>&1
expect "a later undeclared change to the script -> exit 1" "$(run GATES_COMMIT_RANGE="$BASE..HEAD")" 1
expect "it is named" "$(grep -c 'without a declaration: scripts/cover.sh' "$WORKDIR/out.txt")" 1
expect "declared with an approver -> exit 0" \
    "$(cd "$W" && git commit -q --amend -m "chore: cover more" \
        -m $'Protected-Change: scripts/cover.sh\nApproved-By: Reviewer' && run GATES_COMMIT_RANGE="$BASE..HEAD")" 0
# With the trailer rule off only the always-protected paths are checked;
# the covering script is one of them, like the policy.
(
    cd "$W"
    printf '%s\n' '{ "hooks": {}, "git": { "protected_change_trailer": false }, "spec": { "cover": { "script": "scripts/cover.sh", "at": ["git"] } } }' \
        >.specify/gates/policy.json
    git add -A && git commit -q -m "chore: trailer rule off" \
        -m $'Protected-Change: .specify/gates/policy.json\nApproved-By: Reviewer'
) >/dev/null 2>&1
CVOFF="$(git -C "$W" rev-parse HEAD)"
(cd "$W" && echo 'exit 0' >>scripts/cover.sh && git add -A && git commit -q -m "chore: cover all") >/dev/null 2>&1
expect "trailer rule off: an undeclared change to the script -> exit 1" "$(run GATES_COMMIT_RANGE="$CVOFF..HEAD")" 1
expect "trailer rule off: it is named" "$(grep -c 'without a declaration: scripts/cover.sh' "$WORKDIR/out.txt")" 1
sg checkout -q "$ORIG"

echo ""
echo "=== GitLab template: a bot MR's description is not checked (#297) ==="
# As on GitHub (#248): the description of an MR pipeline a Renovate or
# Dependabot user started quotes release notes; its title still counts.
sg checkout -q -b feat/bot "$BASE"
echo bump >"$W/bot.txt" && sg add bot.txt && sg commit -q -m "chore: bump a dependency"
RUN_SHELL=(sh) RUN_SCRIPT="$WORKDIR/tpl-gitlab.sh"
BOT_MR=(CI_MERGE_REQUEST_DIFF_BASE_SHA="$BASE" CI_MERGE_REQUEST_IID=7 CI_MERGE_REQUEST_DESCRIPTION="Written with Copilot.")
expect "bot user's MR: quoted release notes pass -> exit 0" \
    "$(run "${BOT_MR[@]}" CI_MERGE_REQUEST_TITLE="chore: bump a dependency" GITLAB_USER_LOGIN=renovate-bot)" 0
expect "the skip is named" "$(grep -c 'description (quoted release notes) is not checked' "$WORKDIR/out.txt")" 1
expect "bot user's MR: the title is still checked -> exit 1" \
    "$(run "${BOT_MR[@]}" CI_MERGE_REQUEST_TITLE="Update stuff" GITLAB_USER_LOGIN=dependabot)" 1
expect "a person's MR: the description is checked -> exit 1" \
    "$(run "${BOT_MR[@]}" CI_MERGE_REQUEST_TITLE="chore: bump a dependency" GITLAB_USER_LOGIN=tester)" 1
expect "a login that only contains a bot name is a person -> exit 1" \
    "$(run "${BOT_MR[@]}" CI_MERGE_REQUEST_TITLE="chore: bump a dependency" GITLAB_USER_LOGIN=renovate-bot-fan)" 1
RUN_SHELL=(bash) RUN_SCRIPT=.specify/gates/pr-check.sh
sg checkout -q "$ORIG"

echo ""
echo "$PASS of $TOTAL tests passed."
[[ "$SKIPPED" -gt 0 ]] && echo "$SKIPPED case group(s) skipped: this host lacks a tool they need."
[[ "$FAIL" -gt 0 ]] && exit 1
exit 0
