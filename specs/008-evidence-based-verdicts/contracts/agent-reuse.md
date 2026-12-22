# Contract: reuse at the agent boundary

Declared by `hooks.verify-quality.reuse_at: ["agent"]`
([policy-evidence.md](policy-evidence.md)); designed in research R17.
Read and written by `verify.sh --boundary agent` only.

## Fingerprint

SHA-256 (`gates_sha256`) of this manifest, computed before any gate runs:

```text
gates-reuse v1
boundary agent
tree <tree id>
policy <effective policy sha256>
runtime <runtime-version or "unknown">
tool <binname> <version> <resolved-path>
```

- `tree`: `git write-tree` of a temporary index (`GIT_INDEX_FILE`), seeded
  by copying the real index and filled with `git add -A`: tracked and
  untracked, not ignored files. The user's index is never written; the
  temporary index is removed.
- `tool`: one line per enabled walk tool, sorted with `LC_ALL=C sort`.
- Any git error (an unmerged index, no repository) means no fingerprint:
  everything runs.

## State file

Path: `$(git rev-parse --git-path gates/agent-reuse.json)` (per worktree).
One JSON object, written to a temporary file in the same directory and
renamed.

```json
{
  "v": 1,
  "kind": "gates-agent-reuse",
  "boundary": "agent",
  "exit": 0,
  "fingerprint": "5e0b...41",
  "policy_sha256": "a07d...12",
  "runtime_version": "0.8.0",
  "ts": "2026-12-09T10:00:00Z",
  "gates": [
    {
      "name": "shellcheck",
      "result": "pass",
      "ts": "2026-12-09T10:00:00Z",
      "input_sha256": "3f1c...e9"
    },
    { "name": "spec", "result": "pass", "ts": "2026-12-09T10:00:00Z" }
  ],
  "blocks": [
    {
      "feature": "006-boundary-skips",
      "task": "T012",
      "ordinal": 1,
      "result": "pass"
    }
  ]
}
```

- Written only by an agent run with `agent` in `reuse_at` that ran its
  full gate set (not lock-deferred, `--dry-run`, `--accept`, `--only`,
  `--walk`, or itself reused) and exited 0. The fingerprint is the one
  computed before the gates ran.
- Removed by an agent run that exits 2 or 3.
- Names, results, hashes and times only: no output, no file list.
- `input_sha256` per recordable gate is used by per-gate reuse (User
  Story 7) only.

## Reuse decision

| Case                                                                      | Run        | Report note                                   |
| ------------------------------------------------------------------------- | ---------- | --------------------------------------------- |
| state valid (`v`, `kind`, `boundary`, `exit == 0`), fingerprint equal     | nothing    | `reuse: nothing changed since <ts>`           |
| no state                                                                  | everything | `reuse: no earlier passing run`               |
| state unreadable or malformed                                             | everything | `reuse: state unreadable`                     |
| fingerprint differs                                                       | everything | `reuse: files, policy or tools changed`       |
| fingerprint unavailable                                                   | everything | `reuse: fingerprint unavailable: <git error>` |
| fingerprint differs, per-gate reuse (User Story 7), gate hash equal, pass | all others | `[reused] <gate>`; every accept block runs    |

At `git`, `mr` and `ci` (and without `--boundary`) the state is never read.

## Report

```text
  reuse: nothing changed since 2026-12-09T10:00:00Z
  [reused] prettier -- passed at 2026-12-09T10:00:00Z, nothing changed since
  [reused] spec -- passed at 2026-12-09T10:00:00Z, nothing changed since
    [reused] 006-boundary-skips T012 #1 -- passed at 2026-12-09T10:00:00Z
    [covered] 007-covered-blocks T020 #1 -- <the covering script's line> (reused)
```

- Every stored gate and block is named, one line each. An item the stored
  run skipped by declaration or covered keeps that status and reason,
  marked reused, never reported as passed.
- The projected `.specify/gates/.gitignore` ignores the run-time files
  (`attestations.jsonl`, `.lock/`, `output/`), so a run does not change
  the next run's fingerprint.

- `--json`: gate objects `{name, status: "reused", detail}`; the note goes
  in the top-level `notes` array (contracts/verify-cli.md).
- Attestation: gate and block entries `result: "reused"`,
  `reused: {ts, result}` (the stored pass or warn), `duration_s: 0`; top
  level `reuse: {fingerprint, ts}` when the run was reused whole. Parity
  fails a `reused` entry at any boundary but `agent`.
