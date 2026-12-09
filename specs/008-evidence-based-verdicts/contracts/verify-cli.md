# Contract: verify.sh flags

```text
verify.sh --boundary agent|git|mr|ci [--json] [--dry-run] [--accept <feature|all>]
          [--records <dir>] [--evidence <file>]
verify.sh --boundary mr|ci --only <gate> [--record <file>] [--json]
verify.sh --list-gates [--json] [--boundary mr --evidence <file>]
verify.sh --list-gates --gitlab-child <base-file> [--mr]
```

| Flag             | Needs                   | Refused (exit 1, no gate runs) when                                                                |
| ---------------- | ----------------------- | -------------------------------------------------------------------------------------------------- |
| `--boundary mr`  |                         |                                                                                                    |
| `--only <gate>`  | `--boundary mr` or `ci` | unknown gate; `contract`, `spec` or `parity`; with `--records`, `--evidence`, `--accept`, `--walk` |
| `--record <f>`   | `--only`                | the gate is not recordable (names why: no `inputs`, task or custom)                                |
| `--records <d>`  | `--boundary mr` or `ci` | with `--only`                                                                                      |
| `--evidence <f>` | `--boundary mr`         | at any other boundary                                                                              |
| `--list-gates`   | a valid policy          | with any flag but `--json`, `--boundary mr`, `--evidence`, `--gitlab-child`, `--mr`                |

A `--records` directory or `--evidence` file that does not exist is not a
refusal: the run says so and runs every gate (a missing record costs time).

Exit codes are unchanged (0, 1, 2, 3). `--only` exits with the one gate's
outcome. `--list-gates` exits 0, or 1 on an invalid policy.

## `--list-gates --json`

```json
{
  "v": 1,
  "policy_sha256": "a07d...12",
  "gates": [
    { "name": "prettier", "kind": "walk", "recordable": true },
    { "name": "shellcheck", "kind": "walk", "recordable": true },
    {
      "name": "unit",
      "kind": "project",
      "recordable": true,
      "skip_at_mr": false
    },
    {
      "name": "e2e",
      "kind": "project",
      "recordable": false,
      "why": "no inputs declared"
    },
    {
      "name": "task-lint",
      "kind": "task",
      "recordable": false,
      "why": "task orchestrator"
    }
  ],
  "verdict_only": ["contract", "spec", "parity"]
}
```

- `gates`: in run order, every gate a ci verdict would run except those in
  `verdict_only` (which lists only those the policy enables).
- `skip_at_mr`: present for gates whose `skip_at` names `mr`; with
  `--boundary mr --evidence <file>` it is true when the evidence would let
  the gate skip now. Advisory: the verdict decides again.
- A pipeline fans out over `[.gates[] | select(.recordable and
(.skip_at_mr | not)) | .name]`.

## `--list-gates --gitlab-child <base-file> [--mr]`

Prints a GitLab child pipeline (YAML) on stdout: `include: local:
<base-file>`, one job `gates-<name>` per recordable gate (`extends:
.gates-base`, running `verify.sh --boundary ci --only <name> --record
.gates-records/<name>.json`, artifacts `.gates-records/` with `when:
always`), and the job `gates-verdict` (`extends: .gates-base`, `needs:`
every gate job with `artifacts: true`) running the verdict and
`canary.sh`. Every child job carries `rules: [{if: '$CI_PIPELINE_SOURCE ==
"parent_pipeline"'}]` (child jobs run as branch pipelines without rules).

The verdict:

- without `--mr`, or with `--mr` when `CI_MERGE_REQUEST_ID` is empty:
  `verify.sh --boundary ci --records .gates-records`; with `--mr` it then
  copies the run's attestation line to `.gates-evidence/attestation.json`,
  kept as an artifact (`when: on_success`, `expire_in: 30 days`);
- with `--mr` when `CI_MERGE_REQUEST_ID` is set (a child of a merge request
  pipeline keeps the parent's merge request variables, while its
  `CI_PIPELINE_SOURCE` is `parent_pipeline`):
  `GATES_EVIDENCE_JOB=gates-verdict fetch-evidence.sh gitlab
.gates-evidence/attestation.json`, then `verify.sh --boundary mr --records
.gates-records --evidence .gates-evidence/attestation.json`.

With no recordable gate the child holds the verdict job alone.

## Report lines (text mode)

```text
  [pass] shellcheck -- accepted from record (job run 1234567890, 7s)
  [pass] unit
    record for unit not used: input hash differs
  [skipped] e2e -- skipped by declaration at mr (evidence 1a2b3c4)
  evidence not used: 1a2b3c4 is not an ancestor of HEAD
```

`--json` gate objects keep `{name, status, detail}`; the detail carries
the same words. Run-level notes (a records directory with no usable
record, evidence not used and why) go in a top-level `notes` array of
strings, present only when non-empty. The attestation carries the fields in data-model.md.
