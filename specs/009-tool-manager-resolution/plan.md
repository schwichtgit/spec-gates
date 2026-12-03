# Implementation Plan: Tool Manager Resolution

**Branch**: `009-tool-manager-resolution` | **Date**: 2026-12-03 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/009-tool-manager-resolution/spec.md`

## Summary

When the project root has a `mise.toml` or `.mise.toml` and mise is on
PATH, the one function that resolves the built-in walk's tools asks
`mise which` (from the root, standard input closed) after the lockfile-pinned
`node_modules/.bin` copy of an npm tool and before PATH; for shellcheck
mise comes first. The npm tools run, and are versioned, with mise's node
first on PATH. Parity keeps its pin precedence and names `mise install` for
a drift from a mise pin. Doctor reports a missing mise, pending installs
(`mise install --dry-run`) and a failed dry run as [rec] lines. No policy
key. Decisions: [research.md](research.md).

## Technical Context

**Language/Version**: bash 3.2-compatible shell (stock macOS floor), POSIX
awk/sed/grep (BSD and GNU, mawk).

**Primary Dependencies**: jq, git (unchanged); mise, optional and only when
the project declares it.

**Storage**: none new; the attestation records the resolved binary and
version as before.

**Testing**: `tests/run.sh` suites test-attest (resolution, node, parity)
and test-doctor (the [rec] lines); a fake mise from
`tests/lib/fixture.sh`; every new test is mutation-checked.

**Target Platform**: macOS (bash 3.2) and Linux CI runners.

**Project Type**: Spec Kit extension (CLI runtime + command prose).

**Performance Goals**: with a mise config, one `mise which` per tool and
one for node per check run (tens of milliseconds each); without one, no
added process.

**Constraints**: fail closed (no answer from mise is the 0.7.0 order, and
parity still fails a drifted fallback); a mise failure never fails or
skips a gate; backward compatible output without a mise config.

**Scale/Scope**: three walk tools plus node; three stories.

## Constitution Check

_GATE: Must pass before Phase 0 research. Re-check after Phase 1 design._

| Principle                         | Status | Notes                                                                                                                                                                 |
| --------------------------------- | ------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| I. Fail Closed                    | Pass   | No answer from mise falls back to the 0.7.0 order; a fallback that drifts from an exact pin still fails parity; a failed dry run is a [rec], never "nothing pending". |
| II. Provable Enforcement          | Pass   | The attestation names the binary mise resolved and its version; parity compares it with the pin; tests prove each order with a fake mise.                             |
| III. One Policy, Three Boundaries | Pass   | One resolution function serves agent, git and CI (and the post-edit formatter); no boundary resolves differently.                                                     |
| IV. Projection, Not Dependency    | Pass   | mise is optional; the new library is projected with `lib/*.sh`; templates unchanged.                                                                                  |
| V. The Spec Is a Boundary         | Pass   | Accept blocks per story in tasks.md, each with its own fake mise; Status flips to Complete last.                                                                      |
| Portability floor                 | Pass   | POSIX sh fakes, awk for the dry-run plan, no associative arrays, `PATH=` prefixes per command.                                                                        |

Post-design re-check: unchanged, all pass.

## Project Structure

### Documentation (this feature)

```text
specs/009-tool-manager-resolution/
├── plan.md
├── research.md            # R1-R9
├── data-model.md
├── quickstart.md
├── contracts/
│   └── resolution.md      # order, mise calls, parity fix text, doctor lines
├── checklists/requirements.md
└── tasks.md
```

### Source Code (repository root)

```text
extension/runtime/
├── doctor.sh              # mise absent / pending / dry-run error lines; pin note text
└── lib/
    ├── toolmgr.sh         # NEW: gates_mise_config, gates_mise_which,
    │                      # gates_mise_node_dir, gates_mise_pending
    ├── formatter-dispatch.sh  # _gates_tool_bin order, node on PATH for the
    │                      # npm tools (check mode and format_file), install step
    └── attest.sh          # version query with mise's node; mise install fix text

tests/lib/fixture.sh       # fx_fake_mise
tests/test-attest.sh, tests/test-doctor.sh

docs/how-it-works.md, README.md, extension/commands/speckit.gates.doctor.md, CHANGELOG.md
```

**Structure Decision**: the existing layout plus one small library
(`lib/toolmgr.sh`) that both the dispatcher process and attest.sh source.

## Story order

1. **US1 (P1)**: resolution order, node on PATH, the formatter.
2. **US2 (P1)**: parity's `mise install` fix text (the comparison itself is
   #260's).
3. **US3 (P2)**: doctor's mise lines and the install step.
4. **Polish**: docs, CHANGELOG (Added, Upgrading), Status Complete.

## Complexity Tracking

None: the Constitution Check passes without exceptions.
