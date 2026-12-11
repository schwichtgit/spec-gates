# Contract: records, evidence and the content hash

## Record file

Written by `verify.sh --boundary ci --only <gate> --record <file>`, one
JSON object, compact, newline-terminated, written to a temporary file in
the same directory and renamed.

```json
{
  "v": 1,
  "kind": "gates-record",
  "gate": "shellcheck",
  "boundary": "ci",
  "result": "pass",
  "input_sha256": "3f1c...e9",
  "policy_sha256": "a07d...12",
  "runtime_version": "0.8.0",
  "commit": "9c92241d...",
  "run": "1234567890",
  "ts": "2026-12-03T10:00:00Z",
  "entry": {
    "name": "shellcheck",
    "bin": "shellcheck",
    "version": "0.11.0",
    "pinned": "0.11.0",
    "candidates": 42,
    "checked": 42,
    "result": "pass",
    "reason": "",
    "duration_s": 7,
    "input_sha256": "3f1c...e9"
  }
}
```

- `run`: `GITHUB_RUN_ID`, else `CI_PIPELINE_ID`, else null. Audit only.
- `entry`: the GateEntry the `--only` run built (feature 001 shape plus
  `input_sha256`). It never holds output (evidence hygiene).
- The record is written whatever the gate's result. A write failure warns
  and leaves the exit code as the gate's.

## Acceptance by the verdict (`--records <dir>`)

Read: every regular `*.json` file directly in `<dir>`, at most 1 MiB each.
For each gate G of the verdict's gate set that is recordable, a record is
accepted when every rule holds, checked in this order; the first failure is
the reason the report gives.

| #   | Rule                                                        | Reason when it fails                   |
| --- | ----------------------------------------------------------- | -------------------------------------- |
| 1   | parses; `v == 1`; `kind == "gates-record"`                  | `malformed record <file>`              |
| 2   | exactly one record names G                                  | `several records for G`                |
| 3   | `boundary == "ci"`                                          | `record for G made at <b>, not ci`     |
| 4   | `result` is `pass` or `warn`                                | `record for G is <result>; running it` |
| 5   | `policy_sha256` equals the verdict's                        | `record for G: policy differs`         |
| 6   | `runtime_version` equals the verdict's                      | `record for G: runtime differs`        |
| 7   | `commit` equals the verdict's `HEAD`                        | `record for G: commit differs`         |
| 8   | `input_sha256` non-empty and equals the verdict's hash of G | `record for G: input hash differs`     |

A record naming a gate outside the gate set, or a non-recordable one, is
reported once (`record for <name> ignored: not a recordable gate of this
policy`) and changes nothing.

An accepted gate's report line: `[pass] shellcheck -- accepted from record
(job run 1234567890, 7s)`. Its attestation entry is `entry` with
`duration_s: 0` and `evidence: {kind: "record", commit, run, ts,
duration_s: <entry.duration_s>}`.

## Evidence (`--evidence <file>`, `--boundary mr` only)

The file is one attestation line of a default-branch verdict, as
`fetch-evidence.sh` stores it. Usable when:

| #   | Rule                                                                            | Reason when it fails                                      |
| --- | ------------------------------------------------------------------------------- | --------------------------------------------------------- |
| 1   | parses; `v == 1`                                                                | `evidence not used: malformed`                            |
| 2   | `boundary == "ci"`, `exit == 0` and `commit` present                            | `evidence not used: not a passing ci verdict`             |
| 3   | `policy_sha256` equals this run's                                               | `evidence not used: policy differs`                       |
| 4   | `runtime_version` equals this run's                                             | `evidence not used: runtime differs`                      |
| 5   | the run is a pull or merge request (GitHub event; GitLab `CI_MERGE_REQUEST_ID`) | `evidence not used: not a pull or merge request pipeline` |

`commit` is kept for the skip reason and the attestation; it is not
compared with `HEAD`, and no ancestry is checked (research R8, decision
(b)): a merge request behind the default branch uses the evidence for
every gate whose content hash still matches.

Then, per item declared for `mr`:

- gate G: an entry named G with `result == "pass"` and `input_sha256` equal
  to this run's hash of G → skipped; else it runs, reason
  `no evidence for G: <no entry | not passed | input hash differs>`.
- block: the covering script vouches, and `spec.results[]` holds the same
  `feature` with a block of the same `task`, `ordinal`, `result == "pass"`
  and `text_sha256` → covered; else it runs.

## Content hash manifest

```text
gates-input v1
gate <name>
kind <walk|project>
runtime <runtime-version or "unknown">
policy <sha256 of jq -S -c of the gate's policy entry>
tool <binname> <version> <resolved-path>
file <path> <blob-id>
```

`tool` only for walk gates. `file` lines sorted with `LC_ALL=C sort`, one
per file of the input set, blob ids from one `git hash-object
--stdin-paths` call. The hash is `gates_sha256` of the manifest bytes.
