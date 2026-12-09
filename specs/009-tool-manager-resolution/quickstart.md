# Quickstart: validating tool manager resolution

Runnable checks that the feature works end to end, without a real mise.
Order and output lines: [contracts/resolution.md](contracts/resolution.md).

## Prerequisites

- A scratch project from `tests/lib/fixture.sh` `fx_gates_project` with a
  policy enabling shellcheck on `**/*.sh` and one shell file.
- A fake mise: `mb="$(fx_fake_mise "$m")"`, and `PATH="$mb:$PATH"` for each
  run. A fake tool in `$m/tools/<name>` prints a version for `--version`.

## 1. shellcheck through mise (Story 1)

```sh
printf '[tools]\nshellcheck = "0.9.0"\n' >"$d/mise.toml"
PATH="$mb:$PATH" CLAUDE_PROJECT_DIR="$d" bash "$d/.specify/gates/verify.sh" --boundary ci --json \
  | jq -r '.attestation.gates[] | select(.name == "shellcheck") | .bin'
```

Prints `$m/tools/shellcheck`; `$m/calls` shows `which shellcheck` asked from
`$d`. Remove `mise.toml`: the PATH shellcheck runs and `$m/calls` gets no
line.

## 2. node for the npm tools (Story 1)

With `node_modules/.bin/prettier` (a `#!/usr/bin/env node` script) and a
fake node in `$m/tools/node` that logs its arguments, a prettier gate runs
`node_modules/.bin/prettier --check ...` through the fake node.

## 3. Parity against the mise pin (Story 2)

Set `shellcheck = "0.8.0"` in `mise.toml` while the fake reports 0.9.0: the
run exits 2 and the parity line ends `(install the pinned version: mise
install)`.

## 4. Doctor (Story 3)

- No mise on PATH: `[rec] mise.toml declares the project's toolchain, but
mise is not installed ...`.
- `printf 'shellcheck@0.9.0\n' >"$m/pending"`: `[rec] mise has pending
installs (shellcheck@0.9.0) ...`.
- `echo 'mise ERROR not trusted' >"$m/fail"`: `[rec] mise could not check
for pending installs: mise ERROR not trusted ...`.
- Neither file: `[ok]  mise (mise.toml resolves the gates' tools; nothing
pending to install)`.

Doctor's exit code is the same in every case.
