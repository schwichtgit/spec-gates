# Data Model: Evidence-Based Verdicts

Entities from [spec.md](spec.md), shapes from [research.md](research.md).
Record format: [contracts/record.md](contracts/record.md). Flags and list
output: [contracts/verify-cli.md](contracts/verify-cli.md). Policy keys:
[contracts/policy-evidence.md](contracts/policy-evidence.md). Pipelines:
[contracts/ci-projection.md](contracts/ci-projection.md). Agent reuse:
[contracts/agent-reuse.md](contracts/agent-reuse.md).

## Input set (computed, never stored)

| Gate kind                                                   | Files                                                                                                  | Other inputs                                       |
| ----------------------------------------------------------- | ------------------------------------------------------------------------------------------------------ | -------------------------------------------------- |
| walk (prettier, markdownlint, shellcheck)                   | the walk's candidate files; the tool's config and ignore files at any depth; the root package lockfile | tool binname, version, resolved path; hook section |
| project (with `inputs`)                                     | tracked, or untracked and not ignored, files matching `inputs`                                         | the gate's policy object                           |
| project (no `inputs`), task, custom, contract, spec, parity | none: not recordable                                                                                   |                                                    |

Every recordable kind also hashes its name, kind and the runtime version
(R2, R4).

## Content hash

`input_sha256`: SHA-256 of the manifest in research R4. Empty (and the gate
not recordable for this run) when a path holds a tab or newline or a
listed file cannot be read.

## Record (`--record <file>`)

| Field             | Type                                | Rule                                              |
| ----------------- | ----------------------------------- | ------------------------------------------------- |
| `v`               | 1                                   |                                                   |
| `kind`            | `"gates-record"`                    |                                                   |
| `gate`            | string                              | a recordable gate of the policy                   |
| `boundary`        | `"ci"`                              | records are made by ci-set runs only              |
| `result`          | `pass` `warn` `fail` `inconclusive` | only `pass` and `warn` are accepted               |
| `input_sha256`    | hex string                          | must equal the verdict's                          |
| `policy_sha256`   | hex string                          | must equal the verdict's                          |
| `runtime_version` | string or null                      | must equal the verdict's                          |
| `commit`          | hex string                          | must equal the verdict's `HEAD`                   |
| `run`             | string or null                      | audit only                                        |
| `ts`              | UTC timestamp                       | audit only                                        |
| `entry`           | GateEntry (feature 001)             | copied into the verdict's attestation if accepted |

## Evidence (`--evidence <file>`)

One attestation line of the default branch. Usable when `v == 1`,
`boundary == "ci"`, `exit == 0`, `commit` is present (reported, not
compared: no ancestry rule, decision (b)), `policy_sha256` and
`runtime_version` equal this run's, and the run is a pull or merge
request pipeline (R8).

## Reuse state (`git rev-parse --git-path gates/agent-reuse.json`)

Written by a passing agent run when `reuse_at` names `agent`; read only
at the agent boundary (R17, contracts/agent-reuse.md).

| Field             | Type                                | Rule                                                             |
| ----------------- | ----------------------------------- | ---------------------------------------------------------------- |
| `v`               | 1                                   |                                                                  |
| `kind`            | `"gates-agent-reuse"`               |                                                                  |
| `boundary`        | `"agent"`                           | any other value: not used                                        |
| `exit`            | 0                                   | written only after exit 0; a run exiting 2 or 3 removes the file |
| `fingerprint`     | hex string                          | must equal this run's for whole-run reuse                        |
| `policy_sha256`   | hex string                          | audit (also inside the fingerprint)                              |
| `runtime_version` | string or null                      | audit (also inside the fingerprint)                              |
| `ts`              | UTC timestamp                       | the time of the pass, reported                                   |
| `gates[]`         | `{name, result, ts, input_sha256?}` | names reported as reused; hashes for per-gate reuse              |
| `blocks[]`        | `{feature, task, ordinal, result}`  | reported as reused, only with the whole run                      |

The fingerprint (R17) covers the temporary-index tree of tracked and
untracked, not ignored files, the effective policy hash, the runtime
version and each enabled walk tool's binname, version and resolved path.

## Attestation additions (all optional, `v` stays 1)

| Where       | Field           | Type                                           | Present                          |
| ----------- | --------------- | ---------------------------------------------- | -------------------------------- |
| top level   | `boundary`      | adds `mr`                                      | always                           |
| top level   | `commit`        | string or null                                 | every run                        |
| top level   | `run`           | string or null                                 | every run                        |
| gate entry  | `input_sha256`  | string or null                                 | at ci and `mr`, recordable gates |
| gate entry  | `declared_skip` | adds `mr`                                      | a skip at `mr`                   |
| gate entry  | `evidence`      | `{kind:"record", commit, run, ts, duration_s}` | an accepted record               |
| gate entry  | `evidence`      | `{kind:"default-branch", commit, ts}`          | a skip at `mr`                   |
| block entry | `text_sha256`   | string                                         | every evaluated block            |
| block entry | `declared_skip` | adds `mr`                                      | a block covered at `mr`          |
| block entry | `evidence`      | `{kind:"default-branch", commit, ts}`          | a block covered at `mr`          |
| gate, block | `result`        | adds `reused`                                  | a reused item, agent only        |
| gate, block | `reused`        | `{ts, result}`                                 | a reused item, agent only        |
| top level   | `reuse`         | `{fingerprint, ts}`                            | a run reused whole, agent only   |

## Gate lifecycle in a verdict

```text
gate in policy --(not recordable)--------------------------------> run
gate in policy --(record accepted: R6 rules 1-7)-----------------> pass|warn, evidence.kind=record
gate in policy --(record rejected or absent)---------------------> run
at mr: skip_at has mr --(evidence usable, entry pass, same hash)--> skipped, declared_skip=mr, evidence
at mr: skip_at has mr --(anything else)--------------------------> (as above: record or run)
at ci: skip_at mr ignored
at agent: reuse_at has agent --(fingerprint equal to a passing state)--> reused (every gate and block)
at agent: reuse_at has agent --(fingerprint differs, gate hash equal)--> reused (User Story 7; never a block)
at agent: reuse_at has agent --(anything else)-------------------------> run
```

## Boundary table

| Rule                              | agent                        | git       | mr                                       | ci                  |
| --------------------------------- | ---------------------------- | --------- | ---------------------------------------- | ------------------- |
| `GATES_POLICY_FILE` applies       | yes                          | no        | no                                       | no                  |
| missing tool fails                | no                           | yes       | yes                                      | yes                 |
| lock: skip or wait                | skip                         | wait      | wait                                     | wait                |
| output secret-scanned and logged  | no                           | no        | yes                                      | yes                 |
| `skip_at` / `spec.cover.at` apply | yes                          | yes       | with evidence only                       | never               |
| records accepted (`--records`)    | no                           | no        | yes                                      | yes                 |
| `reuse_at` applies (agent reuse)  | yes                          | never     | never                                    | never               |
| content hash computed             | with reuse_at (User Story 7) | no        | yes                                      | yes                 |
| parity extra rule                 |                              | no reused | no skip or cover w/o evidence; no reused | no cover; no reused |
