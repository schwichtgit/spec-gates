#!/usr/bin/env bash
# shellcheck shell=bash
# toolmgr.sh -- tool manager resolution (feature 009, #374 #377): mise only.
#
# Sourced by formatter-dispatch.sh and attest.sh (and through them by
# verify.sh, doctor.sh and the agent hooks). Provides:
#   gates_mise_config <root>         # the root's mise config, "" when none
#   gates_mise_which <bin> <root>    # the executable mise resolves, or ""
#   gates_mise_node_dir <root>       # the directory of mise's node, or ""
#   gates_mise_pending <root>        # what `mise install --dry-run` reports
#
# Resolution through mise applies exactly when the project root has a
# mise.toml or .mise.toml and mise is on PATH (FR-001). The other mise
# config locations stay pin sources only (lib/attest.sh). Every mise call
# runs from <root> with standard input closed, so a trust prompt cannot
# wait for an answer; any failure is no answer, and the caller resolves the
# tool as it did before (FR-004). bash 3.2.

# The root's mise config, in mise's own precedence: .mise.toml first.
gates_mise_config() { # <root>
    local f
    for f in .mise.toml mise.toml; do
        if [[ -f "$1/$f" ]]; then
            printf '%s\n' "$f"
            return 0
        fi
    done
    return 0
}

# The path of the executable mise runs for <bin> in <root>, when it is an
# executable file; nothing otherwise (no config, no mise, the tool not
# declared or not installed, an untrusted config, any error).
gates_mise_which() { # <bin> <root>
    local bin="$1" root="$2" p
    [[ -n "$bin" && -n "$root" && -n "$(gates_mise_config "$root")" ]] || return 0
    command -v mise >/dev/null 2>&1 || return 0
    p="$(cd "$root" 2>/dev/null && mise which "$bin" </dev/null 2>/dev/null)" || return 0
    p="${p%%$'\n'*}"
    [[ "$p" == /* && -f "$p" && -x "$p" ]] || return 0
    printf '%s\n' "$p"
}

# The directory of the node mise resolves for <root>, to put first on PATH
# for the npm tools (prettier, markdownlint-cli2 are `env node` scripts).
gates_mise_node_dir() { # <root>
    local p
    p="$(gates_mise_which node "$1")"
    [[ -n "$p" ]] && printf '%s\n' "${p%/*}"
    return 0
}

# What mise would install for <root>, from `mise install --dry-run` (both
# streams: mise prints the plan on standard error). One line per entry:
#   pending<TAB><tool@version>   a tool it would install
#   error<TAB><message>          the dry run failed and listed nothing
# Nothing when nothing is pending, or when <root> has no mise config or
# mise is not on PATH (the caller tells those apart). A failed run is never
# read as "nothing pending" (FR-011).
gates_mise_pending() { # <root>
    local root="$1" raw pend first rc=0
    [[ -n "$(gates_mise_config "$root")" ]] || return 0
    command -v mise >/dev/null 2>&1 || return 0
    raw="$(cd "$root" 2>/dev/null && mise install --dry-run </dev/null 2>&1)" || rc=$?
    pend="$(awk '
        /would install/ {
            for (i = 1; i <= NF; i++) if ($i ~ /.@./) { print "pending\t" $i; break }
        }' <<<"$raw")"
    if [[ -n "$pend" ]]; then
        printf '%s\n' "$pend"
    elif [[ "$rc" -ne 0 ]]; then
        first="$(awk 'NF { sub(/^[ \t]+/, ""); print; exit }' <<<"$raw")"
        printf 'error\t%s\n' "${first:-mise install --dry-run exited $rc}"
    fi
    return 0
}
