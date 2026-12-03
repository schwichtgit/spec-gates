# Tasks: Tool Manager Resolution

**Input**: Design documents from `/specs/009-tool-manager-resolution/`

**Prerequisites**: [plan.md](plan.md), [spec.md](spec.md),
[research.md](research.md), [data-model.md](data-model.md),
[contracts/](contracts/), [quickstart.md](quickstart.md)

**Tests**: required (constitution Principle II); every new test is
mutation-checked. Each story ends with fenced `accept` blocks the spec gate
runs once this feature is Complete. Each block brings its own fake mise
(`fx_fake_mise`), so no block needs a real mise, and calls a fixture's
`verify.sh` with `env -u GATES_SPEC_EXEC`, as feature 007's blocks do.
Every policy in a block gives each hook a `severity`.

**Organization**: by user story; all three ship in one release (0.8.0).

## Format: `[ID] [P?] [Story] Description`

- **[P]**: can run in parallel (different files, no dependency on an
  unfinished task)
- **[Story]**: US1 to US3
- Paths are repository-relative; the runtime is `extension/runtime/`

---

## Phase 1: Setup

- [x] T001 Add `fx_fake_mise <dir>` to `tests/lib/fixture.sh` (research R9): a POSIX-sh `<dir>/bin/mise` that logs `<cwd> <args>` to `<dir>/calls`, answers `which <bin>` with `<dir>/tools/<bin>` when it exists (else fails like mise), and for `install --dry-run` prints one "would install" line per line of `<dir>/pending` on stderr, or `<dir>/fail` with exit 1; prints `<dir>/bin`; document it in the header comment

---

## Phase 2: Foundational

- [x] T002 Create `extension/runtime/lib/toolmgr.sh` (bash 3.2, research R1, R2, R6): `gates_mise_config <root>` (`.mise.toml`, then `mise.toml`, or nothing), `gates_mise_which <bin> <root>` (nothing without a config or mise; `cd <root> && mise which <bin> </dev/null 2>/dev/null`; the first line only when it is an absolute path to an executable file), `gates_mise_node_dir <root>`, `gates_mise_pending <root>` (`pending<TAB>tool@version` per "would install" line of both streams; `error<TAB><first line>` when the dry run fails and lists nothing; nothing otherwise); source it from `lib/formatter-dispatch.sh` and `lib/attest.sh` beside them

**Checkpoint**: the helpers exist; nothing calls them yet.

---

## Phase 3: User Story 1 - The gates run the toolchain the project pins (P1) #374

**Goal**: with a root mise config, the walk and the formatter run the tools
mise resolves, the npm tools on mise's node.

**Independent Test**: quickstart sections 1 and 2.

- [x] T003 [US1] In `_gates_tool_bin` (`extension/runtime/lib/formatter-dispatch.sh`): order per contracts/resolution.md (npm tools: `node_modules/.bin`, mise, PATH; shellcheck: mise, then the 0.7.0 order); ask mise from `<root>` when it has a config, else from the project root when that has one (`_gates_tool_mise_root`)
- [x] T004 [US1] Run prettier and markdownlint-cli2 with mise's node directory first on PATH (a `PATH=` prefix on that command only): in `_gates_check_tool` and in `format_file`'s prettier branch (FR-005, FR-006)
- [x] T005 [US1] In `gates_tool_version` (`extension/runtime/lib/attest.sh`): a node linter's `--version` query outside `node_modules` runs with mise's node first on PATH
- [x] T006 [US1] Tests in `tests/test-attest.sh` (section 10d): mise's shellcheck runs and is attested over a PATH one; mise is asked from the project root; `.mise.toml` works too; no config means no mise call and the PATH tool; mise without an answer means the PATH tool; `node_modules/.bin/prettier` still beats mise's prettier and runs on mise's node; the post-edit formatter does too; without `node_modules`, mise's prettier with its version; mutation-check each

  ```accept
  # verifies: FR-001, FR-002, FR-003, FR-004, FR-007
  set -eu
  . tests/lib/fixture.sh
  d="$(fx_gates_project '{"hooks":{"shellcheck":{"include":["a.sh"],"orchestrator":"none","severity":"error"},"verify-quality":{"orchestrator":"none","severity":"error"}}}')"
  m="$(mktemp -d)"
  trap 'fx_cleanup "$d"; rm -rf "$m"' EXIT
  mb="$(fx_fake_mise "$m")"
  printf '#!/bin/sh\necho "version: 0.9.0"\n' >"$m/tools/shellcheck"
  chmod +x "$m/tools/shellcheck"
  printf 'echo hi\n' >"$d/a.sh"
  sc_bin() { PATH="$mb:$PATH" CLAUDE_PROJECT_DIR="$d" env -u GATES_SPEC_EXEC bash "$d/.specify/gates/verify.sh" --boundary ci --json 2>/dev/null | jq -r '.attestation.gates[] | select(.name == "shellcheck") | .bin'; }
  printf '[tools]\nshellcheck = "0.9.0"\n' >"$d/mise.toml"
  test "$(sc_bin)" = "$m/tools/shellcheck"
  grep -q "^$(cd "$d" && pwd -P) which shellcheck\$" "$m/calls"
  rm -f "$d/mise.toml" "$m/calls"
  test "$(sc_bin)" != "$m/tools/shellcheck"
  test ! -f "$m/calls"
  ```

  ```accept
  # verifies: FR-005
  set -eu
  . tests/lib/fixture.sh
  d="$(fx_gates_project '{"hooks":{"prettier":{"include":["README.md"],"orchestrator":"none","severity":"error"},"verify-quality":{"orchestrator":"none","severity":"error"}}}')"
  m="$(mktemp -d)"
  trap 'fx_cleanup "$d"; rm -rf "$m"' EXIT
  mb="$(fx_fake_mise "$m")"
  printf '#!/bin/sh\necho "$*" >>"%s/node-ran"\n' "$m" >"$m/tools/node"
  chmod +x "$m/tools/node"
  mkdir -p "$d/node_modules/.bin" "$d/node_modules/prettier"
  printf '#!/usr/bin/env node\n' >"$d/node_modules/.bin/prettier"
  chmod +x "$d/node_modules/.bin/prettier"
  printf '{"version":"3.1.0"}\n' >"$d/node_modules/prettier/package.json"
  printf '# Title\n' >"$d/README.md"
  printf '[tools]\nnode = "22.1.0"\n' >"$d/mise.toml"
  PATH="$mb:$PATH" CLAUDE_PROJECT_DIR="$d" env -u GATES_SPEC_EXEC bash "$d/.specify/gates/verify.sh" --boundary ci >/dev/null 2>&1
  grep -q 'node_modules/.bin/prettier --check' "$m/node-ran"
  ```

**Checkpoint**: the walk and the formatter resolve through mise.

---

## Phase 4: User Story 2 - Parity holds the tool to the mise pin (P1) #374

**Goal**: a drift from a mise pin fails parity and names `mise install`.

**Independent Test**: quickstart section 3.

- [ ] T007 [US2] In `gates_pin_mismatches` (`extension/runtime/lib/attest.sh`): when a mise config the pin reader knows exists at the root, find the tools whose first pin source is a mise config or mise.lock; their drift reads `(install the pinned version: mise install)`; every other drift keeps its 0.7.0 text (FR-009)
- [ ] T008 [US2] Tests in `tests/test-attest.sh` (section 10d): the mise pin matching the resolved version passes parity; a drift fails naming both versions and `mise install`; a `.tool-versions` drift keeps the install-shellcheck.sh text; mutation-check each

  ```accept
  # verifies: FR-008, FR-009
  set -eu
  . tests/lib/fixture.sh
  d="$(fx_gates_project '{"hooks":{"shellcheck":{"include":["a.sh"],"orchestrator":"none","severity":"error"},"verify-quality":{"orchestrator":"none","severity":"error"}}}')"
  m="$(mktemp -d)"
  trap 'fx_cleanup "$d"; rm -rf "$m"' EXIT
  mb="$(fx_fake_mise "$m")"
  printf '#!/bin/sh\necho "version: 0.9.0"\n' >"$m/tools/shellcheck"
  chmod +x "$m/tools/shellcheck"
  printf 'echo hi\n' >"$d/a.sh"
  printf '[tools]\nshellcheck = "0.9.0"\n' >"$d/mise.toml"
  PATH="$mb:$PATH" CLAUDE_PROJECT_DIR="$d" env -u GATES_SPEC_EXEC bash "$d/.specify/gates/verify.sh" --boundary ci >/dev/null 2>&1
  printf '[tools]\nshellcheck = "0.8.0"\n' >"$d/mise.toml"
  rc=0; out="$(PATH="$mb:$PATH" CLAUDE_PROJECT_DIR="$d" env -u GATES_SPEC_EXEC bash "$d/.specify/gates/verify.sh" --boundary ci 2>&1)" || rc=$?
  test "$rc" -eq 2
  grep -qF 'shellcheck: resolved 0.9.0, pinned 0.8.0 (install the pinned version: mise install)' <<<"$out"
  ```

**Checkpoint**: parity proves the mise pin.

---

## Phase 5: User Story 3 - Doctor says when mise cannot serve the gates (P2) #374 #377

**Goal**: doctor names a missing mise, pending installs and a failed dry
run, never changing its exit code.

**Independent Test**: quickstart section 4.

- [ ] T009 [US3] In `extension/runtime/doctor.sh` "Recommended (optional)": with a root mise config, the four lines of contracts/resolution.md (mise absent; pending installs from `gates_mise_pending`; a failed dry run; [ok]); none counts as missing (FR-010, FR-011)
- [ ] T010 [US3] `_gates_install_step` (`extension/runtime/lib/formatter-dispatch.sh`): `mise install` when no package.json lists the tool and the root mise config declares it in `[tools]` (FR-012)
- [ ] T011 [US3] The node and linter pin note in `doctor.sh` no longer says the hooks use the shell's PATH: they resolve as doctor does; the fix names `mise install` for a mise project
- [ ] T012 [US3] Tests in `tests/test-doctor.sh`: no config, no mise line and no mise call; config without mise, the [rec] and an unchanged exit code; the `mise install` install step; pending installs named, asked from the root, exit code unchanged; nothing pending, [ok]; a failed dry run, its message and no [ok]; update the pin note assertion; mutation-check each

  ```accept
  # verifies: FR-010, FR-011
  set -eu
  . tests/lib/fixture.sh
  d="$(fx_gates_project '{"hooks":{"verify-quality":{"orchestrator":"none","severity":"error"}}}')"
  m="$(mktemp -d)"
  trap 'fx_cleanup "$d"; rm -rf "$m"' EXIT
  mb="$(fx_fake_mise "$m")"
  sed -n 's/^  version: *"\{0,1\}\([0-9][0-9.]*\)"\{0,1\} *$/\1/p' extension/extension.yml >"$d/.specify/gates/.runtime-version"
  printf '[tools]\nshellcheck = "0.9.0"\n' >"$d/mise.toml"
  printf 'shellcheck@0.9.0\n' >"$m/pending"
  out="$(PATH="$mb:$PATH" CLAUDE_PROJECT_DIR="$d" bash "$d/.specify/gates/doctor.sh" 2>&1 || true)"
  grep -qF '[rec] mise has pending installs (shellcheck@0.9.0)' <<<"$out"
  printf 'mise ERROR not trusted\n' >"$m/fail"
  out="$(PATH="$mb:$PATH" CLAUDE_PROJECT_DIR="$d" bash "$d/.specify/gates/doctor.sh" 2>&1 || true)"
  grep -qF '[rec] mise could not check for pending installs: mise ERROR not trusted' <<<"$out"
  ```

**Checkpoint**: doctor reports every mise state.

---

## Phase 6: Polish & cross-cutting concerns

- [ ] T013 [P] Document resolution through mise (trigger, order, node, the fallback, parity's fix text, doctor's lines) in `docs/how-it-works.md` (Toolchain parity) and `README.md` (the linter prerequisites), and the order in `extension/commands/speckit.gates.doctor.md`
- [ ] T014 [P] `CHANGELOG.md` `[Unreleased]`: `### Added` for resolution through mise (#374) and the pending-install [rec] (#377); `### Upgrading`: a project with a root `mise.toml` or `.mise.toml` and mise installed now runs the tools mise resolves (no policy key)
- [ ] T015 Run test-attest and test-doctor, `bash .specify/gates/verify.sh --boundary ci` (the spec gate runs this feature's accept blocks once Complete), shellcheck, prettier and markdownlint on the changed files
- [ ] T016 Set `**Status**: Complete` in `specs/009-tool-manager-resolution/spec.md` last

---

## Dependencies & Execution Order

- **Setup (T001)**: needed by every test and accept block.
- **Foundational (T002)**: blocks every story.
- **US1 (T003 to T006)**: after T002.
- **US2 (T007, T008)**: after T002; its tests need US1's resolution.
- **US3 (T009 to T012)**: after T002; independent of US1 and US2.
- **Polish (T013 to T016)**: after the stories; T016 last.

## Parallel Examples

```text
US1/US2: T003-T005 (dispatch, attest)  ||  US3: T009-T011 (doctor)
Polish:  T013  ||  T014
```

## Implementation Strategy

One branch, a commit per story after the design commit; Status Complete
only when every accept block passes in the spec gate.
