#!/bin/bash
# shellcheck shell=bash
# Tool resolution for the restricted-PATH tests (sourced; bash 3.2).
#
#   gates_test_bin <tool>   print the path to link into a restricted PATH
#                           for <tool>, or nothing when it is not installed
#
# A version manager's shim (mise, asdf, pyenv, rbenv, Volta and the like)
# cannot run outside its own environment: linked into a directory of its
# own, it looks for its configuration and fails, so a test that strips one
# tool from PATH saw the others fail too (#373). The first candidate on
# PATH that is not a shim is used; when every candidate is one, the first,
# as before.
gates_test_shim() { # <path>
    local target
    case "$1" in */shims/*) return 0 ;; esac
    target="$(readlink "$1" 2>/dev/null)" || return 1
    case "${target##*/}" in
        mise | rtx | asdf | pyenv | rbenv | volta-shim) return 0 ;;
    esac
    return 1
}
gates_test_bin() { # <tool>
    local first="" p
    while IFS= read -r p; do
        [[ -n "$p" ]] || continue
        [[ -n "$first" ]] || first="$p"
        if ! gates_test_shim "$p"; then
            printf '%s\n' "$p"
            return 0
        fi
    done < <(type -ap "$1" 2>/dev/null)
    [[ -n "$first" ]] && printf '%s\n' "$first"
}
