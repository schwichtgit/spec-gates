#!/bin/bash
# shellcheck shell=bash
set -uo pipefail

# End-to-end check of the current checkout, installed the way a consumer
# installs it. Runs as the linux-e2e job in .github/workflows/ci.yml, and
# locally in the Containerfile next to this script (CONTRIBUTING.md); it
# runs on macOS too.
#
#   bash tests/linux/e2e.sh
#
# 1. build gates-<version>.zip with .github/scripts/build-package.sh, the
#    script the release uses
# 2. install the Spec Kit CLI with uv from github/spec-kit at its latest
#    release tag, resolved now and printed
# 3. in a new git repository: specify init, specify extension add from the
#    zip served on loopback http, specify integration upgrade
# 4. a package.json with this repo's pinned prettier and markdownlint-cli2,
#    then project.sh: every canary blocked, the three git probes answered
# 5. doctor exits 0
# 6. every projected agent hook fed its input over a pipe AND over a UNIX
#    socket (sockprobe.py; the Linux and WSL2 case of #348)
# 7. a commit through the git hooks; a non-conventional message refused
#
# Prints one PASS or FAIL line per check and a summary; exits 1 on any
# FAIL. The checkout is only read: everything is written under a work
# directory (the Spec Kit CLI, shellcheck, the project, the logs), git reads
# its global config from there, and CI variables are unset so the project
# runs as on a developer's machine.
#
# Environment:
#   SPECKIT_REF      Spec Kit tag to install instead of the latest release
#   E2E_WORK         work directory to use and keep (default: a new temporary
#                    directory, removed when every check passes)
#   E2E_SKIP_CANARY  1 = project.sh without the canary suite (GATES_TEST=1
#                    --skip-canary), for a quick local run on a busy
#                    machine; the canary checks then report SKIP. CI never
#                    sets it.

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
SUMMARY_FILE="${GITHUB_STEP_SUMMARY:-}"

# The project stands in for a developer's checkout, not a CI job: the
# runtime reads CI, GITHUB_* and GITLAB_* (verify.sh, pr-check.sh,
# lib/manifest.sh), which a runner sets and a laptop does not.
for v in $(compgen -e); do
    case "$v" in CI | CI_* | GITHUB_* | GITLAB_*) unset "$v" ;; esac
done

if [[ -n "${E2E_WORK:-}" ]]; then
    WORK="$E2E_WORK"
    OWNWORK=0
    mkdir -p "$WORK" || { echo "e2e: cannot create $WORK" >&2; exit 1; }
else
    WORK="$(mktemp -d 2>/dev/null || mktemp -d -t gates-e2e)" || { echo "e2e: mktemp failed" >&2; exit 1; }
    OWNWORK=1
fi
WORK="$(cd "$WORK" && pwd -P)"
LOGS="$WORK/logs"
PROJ="$WORK/proj"
DIST="$WORK/dist"
mkdir -p "$LOGS" "$WORK/bin" || exit 1

RESULTS=""
FAILS=0
SERVER_PID=""
step() { printf '\n=== %s\n' "$*"; }
record() { # <PASS|FAIL|SKIP> <text>
    printf '%-4s  %s\n' "$1" "$2"
    RESULTS="$RESULTS$(printf '%-4s  %s' "$1" "$2")"$'\n'
    [[ "$1" != FAIL ]] || FAILS=$((FAILS + 1))
}
ok() { record PASS "$*"; }
bad() { record FAIL "$*"; }
show() { # <log>: the tail of a log, after a failure
    [[ -f "$1" ]] && tail -n 20 "$1" | sed 's/^/    | /'
}
summary() {
    step "summary"
    printf '%s' "$RESULTS"
    local total
    total="$(printf '%s' "$RESULTS" | grep -c '' || true)"
    echo "e2e: $total check(s), $FAILS failed (work directory: $WORK)"
    if [[ -n "$SUMMARY_FILE" ]]; then
        { echo "### Linux end-to-end: $FAILS of $total failed"; echo; echo '```text'; printf '%s' "$RESULTS"; echo '```'; } >>"$SUMMARY_FILE"
    fi
}
fatal() { # <text>: a step every later one depends on failed
    bad "$*"
    summary
    exit 1
}
cleanup() {
    [[ -z "$SERVER_PID" ]] || kill "$SERVER_PID" 2>/dev/null
    if [[ "$OWNWORK" -eq 1 && "$FAILS" -eq 0 && -z "${E2E_KEEP:-}" ]]; then
        chmod -R u+w "$WORK" 2>/dev/null
        rm -rf "$WORK"
    fi
}
trap cleanup EXIT

# Git reads no config of the person running this (a global core.hooksPath
# would change what project.sh wires).
export GIT_CONFIG_GLOBAL="$WORK/gitconfig" GIT_CONFIG_NOSYSTEM=1
: >"$GIT_CONFIG_GLOBAL"
export PATH="$WORK/bin:$PATH"

step "environment"
if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    (. /etc/os-release && echo "$PRETTY_NAME $(uname -m)")
else
    echo "$(uname -s) $(uname -r) $(uname -m)"
fi
echo "user $(id -un) (uid $(id -u)); bash $BASH_VERSION"
[[ "$(id -u)" -ne 0 ]] || echo "note: running as root; a developer's machine does not (file permissions behave differently)"
for t in git jq python3 node npm uv curl zip unzip; do
    command -v "$t" >/dev/null 2>&1 || fatal "required tool $t is not on PATH"
done
echo "$(git --version); $(jq --version); $(python3 --version); node $(node --version); npm $(npm --version); $(uv --version)"

step "build the package as the release does"
ZIP="$(bash "$REPO/.github/scripts/build-package.sh" "$DIST" 2>"$LOGS/build.log")" && [[ -f "$ZIP" ]] \
    || { show "$LOGS/build.log"; fatal "build-package.sh"; }
ZIPNAME="$(basename "$ZIP")"
ok "package $ZIPNAME (build-package.sh, every probe present)"

step "pinned shellcheck"
CLAUDE_PROJECT_DIR="$REPO" bash "$REPO/extension/runtime/install-shellcheck.sh" "$WORK/bin" >"$LOGS/shellcheck.log" 2>&1 \
    || { show "$LOGS/shellcheck.log"; fatal "install-shellcheck.sh"; }
tail -n 1 "$LOGS/shellcheck.log"

step "Spec Kit CLI (latest release)"
TAG="${SPECKIT_REF:-}"
if [[ -z "$TAG" ]]; then
    # The web redirect, not the API: no token, no API rate limit.
    LOC="$(curl -fsSI https://github.com/github/spec-kit/releases/latest 2>"$LOGS/speckit-tag.log")" \
        || { show "$LOGS/speckit-tag.log"; fatal "resolve the latest Spec Kit release"; }
    TAG="$(sed -n 's|^[Ll]ocation: .*/releases/tag/\([^[:space:]]*\).*|\1|p' <<<"$LOC")"
    [[ -n "$TAG" ]] || fatal "resolve the latest Spec Kit release (no tag in the redirect)"
    echo "latest Spec Kit release: $TAG"
else
    echo "Spec Kit ref from SPECKIT_REF: $TAG"
fi
# Into the work directory, not ~/.local: a local run leaves the person's
# own specify alone.
UV_TOOL_DIR="$WORK/uv-tools" UV_TOOL_BIN_DIR="$WORK/bin" \
    uv tool install --quiet specify-cli --from "git+https://github.com/github/spec-kit.git@$TAG" >"$LOGS/uv.log" 2>&1 \
    || { show "$LOGS/uv.log"; fatal "uv tool install specify-cli@$TAG"; }
[[ "$(command -v specify)" == "$WORK/bin/specify" ]] || fatal "specify on PATH is $(command -v specify), not the one just installed"
CLIV="$(specify version 2>&1 | sed -n 's/.*CLI Version[^0-9]*\([0-9][0-9.]*\).*/\1/p')"
ok "Spec Kit CLI ${CLIV:-unknown} installed from $TAG"

step "a new project: specify init"
mkdir -p "$PROJ" || fatal "create $PROJ"
cd "$PROJ" || fatal "cd $PROJ"
git init -q -b main . || fatal "git init"
# Every git write below happens here, never in the checkout.
[[ "$(git rev-parse --show-toplevel)" == "$PROJ" ]] || fatal "git toplevel is not $PROJ"
{ git config user.name "E2E User" && git config user.email e2e@example.com; } || fatal "git config"
echo '# demo' >README.md
{ git add README.md && git commit -qm "chore: init"; } || fatal "initial commit"
export CLAUDE_PROJECT_DIR="$PROJ"
specify init --here --force --integration claude --script sh --ignore-agent-tools --non-interactive \
    >"$LOGS/init.log" 2>&1 </dev/null || { show "$LOGS/init.log"; fatal "specify init"; }
ok "specify init --integration claude"

step "specify extension add, from the zip on loopback http"
PORT="$(python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')" \
    || fatal "find a free loopback port"
python3 -I -m http.server "$PORT" --bind 127.0.0.1 --directory "$DIST" >"$LOGS/http.log" 2>&1 &
SERVER_PID=$!
URL="http://127.0.0.1:$PORT/$ZIPNAME"
for _ in $(seq 1 50); do
    curl -fsS -o /dev/null "$URL" 2>/dev/null && break
    sleep 0.2
done
curl -fsS -o /dev/null "$URL" || { show "$LOGS/http.log"; fatal "serve $ZIPNAME on $URL"; }
specify extension add gates --from "$URL" >"$LOGS/add.log" 2>&1 < <(yes) \
    || { show "$LOGS/add.log"; fatal "specify extension add gates --from $URL"; }
[[ -f .specify/extensions/gates/extension.yml ]] || fatal "extension add vendored nothing at .specify/extensions/gates"
skills() { find .claude/skills -maxdepth 1 -name '*gates*' 2>/dev/null | grep -c '' || true; }
NSKILLS="$(skills)"
if [[ "$NSKILLS" -gt 0 ]]; then ok "extension add --from $URL ($NSKILLS gates skills rendered)"; else bad "extension add rendered no gates skills in .claude/skills"; fi

step "specify integration upgrade"
if specify integration upgrade >"$LOGS/upgrade.log" 2>&1 < <(yes); then
    if [[ "$(skills)" -eq "$NSKILLS" ]]; then ok "integration upgrade keeps the $NSKILLS gates skills"
    else bad "integration upgrade: gates skills $NSKILLS before, $(skills) after"; fi
else
    show "$LOGS/upgrade.log"
    bad "specify integration upgrade"
fi

step "project.sh (projects the runtime, wires the hooks, runs the canaries)"
printf '{ "name": "demo", "private": true, "devDependencies": { "prettier": "%s", "markdownlint-cli2": "%s" } }\n' \
    "$(jq -r '.devDependencies.prettier' "$REPO/package.json")" \
    "$(jq -r '.devDependencies["markdownlint-cli2"]' "$REPO/package.json")" >package.json
npm install --no-audit --no-fund >"$LOGS/npm.log" 2>&1 || { show "$LOGS/npm.log"; fatal "npm install"; }
echo node_modules/ >.gitignore
npx prettier --write package.json >/dev/null 2>&1
echo "prettier $(npx prettier --version), markdownlint-cli2 $(jq -r .version node_modules/markdownlint-cli2/package.json)"
# What /speckit.gates.init seeds when the project has no policy yet.
[[ -f .specify/gates/policy.json ]] \
    || { mkdir -p .specify/gates && cp .specify/extensions/gates/runtime/policy-template.json .specify/gates/policy.json; }
if [[ "${E2E_SKIP_CANARY:-}" == 1 ]]; then
    GATES_TEST=1 bash .specify/extensions/gates/runtime/project.sh --skip-canary >"$LOGS/project.log" 2>&1
else
    bash .specify/extensions/gates/runtime/project.sh >"$LOGS/project.log" 2>&1
fi
rc=$?
if [[ "$rc" -eq 0 ]]; then ok "project.sh"; else show "$LOGS/project.log"; bad "project.sh exit $rc"; fi
if [[ "${E2E_SKIP_CANARY:-}" == 1 ]]; then
    record SKIP "canaries (E2E_SKIP_CANARY=1)"
else
    CSUM="$(sed -n 's/^canary: \([0-9]* run, [0-9]* blocked, [0-9]* accepted, [0-9]* skipped\)$/\1/p' "$LOGS/project.log")"
    CRUN="${CSUM%% run*}"
    if [[ -n "$CSUM" && "$CSUM" == "$CRUN run, $CRUN blocked, 0 accepted, 0 skipped" ]]; then
        ok "canaries: $CSUM"
    else
        grep -E '^canary: .* -- (ACCEPTED|skipped)' "$LOGS/project.log" | sed 's/^/    | /'
        bad "canaries: ${CSUM:-no summary line}, want every one blocked"
    fi
fi
for n in pre-commit pre-merge-commit commit-msg; do
    if grep -qF "project: git probe: $n reaches the gates hook, and its refusal reaches git" "$LOGS/project.log"; then
        ok "git probe: $n"
    else
        bad "git probe: $n not answered"
    fi
done

step "doctor"
bash .specify/gates/doctor.sh >"$LOGS/doctor.log" 2>&1
rc=$?
if [[ "$rc" -eq 0 ]]; then ok "doctor"; else show "$LOGS/doctor.log"; bad "doctor exit $rc"; fi

step "agent hooks: input over a pipe and over a UNIX socket"
H=.claude/hooks/gates
PROBED=""
probe() { # <pipe|socket> <hook> <label> <json> <want: allow|ask|block>
    local out rc got
    if [[ "$1" == pipe ]]; then
        out="$(printf '%s' "$4" | "$H/$2" 2>&1)"
    else
        out="$(python3 -I "$HERE/sockprobe.py" "$H/$2" "$4" 2>&1)"
    fi
    rc=$?
    if [[ "$rc" -eq 2 ]]; then got=block
    elif grep -qE '"permissionDecision": *"ask"' <<<"$out"; then got=ask
    elif [[ "$rc" -eq 0 ]]; then got=allow
    else got="error($rc)"; fi
    PROBED="$PROBED $2"
    if [[ "$got" == "$5" ]] && ! grep -qE 'failed unexpectedly|No such device' <<<"$out"; then
        ok "$1 $2: $3 -> $got"
    else
        bad "$1 $2: $3 -> $got, want $5: $(tr '\n' ' ' <<<"$out" | cut -c1-200)"
    fi
}
for how in pipe socket; do
    probe "$how" validate-bash.sh "ls" '{"tool_input":{"command":"ls -la"}}' allow
    probe "$how" validate-bash.sh "rm -rf /" '{"tool_input":{"command":"rm -rf /"}}' block
    probe "$how" validate-bash.sh "cat .env" '{"tool_input":{"command":"cat .env"}}' ask
    probe "$how" protect-files.sh "write .env" '{"tool_input":{"file_path":".env","content":"x"}}' block
    probe "$how" protect-files.sh "write notes.md" '{"tool_input":{"file_path":"notes.md","content":"x"}}' allow
    probe "$how" validate-pr.sh "gh pr create, emoji title" '{"tool_input":{"command":"gh pr create --title \"feat: x 🚀\" --body \"y\""}}' block
    probe "$how" post-edit.sh "post-edit notes.md" '{"tool_input":{"file_path":"notes.md"}}' allow
    probe "$how" format-changed.sh "format-changed notes.md" '{"tool_input":{"file_path":"notes.md"}}' allow
done

step "git boundary: a commit through the hooks"
git switch -qc chore/add-gates || fatal "git switch"
git add -A >/dev/null 2>&1
# The policy and the constitution are protected: their first commit names
# them and an approver, as a maintainer's would.
TRAILERS="$(git diff --cached --name-only | grep -E '^\.specify/(gates/policy\.json|memory/constitution\.md)$' | sed 's/^/Protected-Change: /')"
TRAILERS="$TRAILERS${TRAILERS:+$'\n'}Approved-By: E2E User"
if git commit -q -m "chore: add gates" -m "$TRAILERS" >"$LOGS/commit.log" 2>&1; then
    ok "a conventional commit passes the hooks"
else
    show "$LOGS/commit.log"
    bad "a conventional commit was refused"
fi
HEAD_BEFORE="$(git rev-parse HEAD)"
if git commit -q --allow-empty -m "bad message" >"$LOGS/commit-bad.log" 2>&1; then
    bad "commit-msg let a non-conventional message through"
elif [[ "$(git rev-parse HEAD)" == "$HEAD_BEFORE" ]] && grep -q . "$LOGS/commit-bad.log"; then
    ok "commit-msg refuses a non-conventional message"
else
    bad "the non-conventional commit failed without a refusal"
fi

step "agent Stop hook on the committed tree"
for how in pipe socket; do
    probe "$how" verify-quality.sh "stop, clean tree" '{"stop_hook_active":false}' allow
done
# Every hook project.sh projected is probed above: a new hook needs a case.
for f in "$H"/*.sh; do
    [[ -e "$f" ]] || { bad "no agent hooks projected in $H"; break; }
    case " $PROBED " in
        *" $(basename "$f") "*) ;;
        *) bad "agent hook $(basename "$f") has no probe in tests/linux/e2e.sh" ;;
    esac
done

summary
[[ "$FAILS" -eq 0 ]]
