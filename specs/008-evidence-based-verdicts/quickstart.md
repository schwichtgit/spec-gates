# Quickstart: validating evidence-based verdicts

Runnable checks that the feature works end to end. Flags are in
[contracts/verify-cli.md](contracts/verify-cli.md), records and evidence in
[contracts/record.md](contracts/record.md), keys in
[contracts/policy-evidence.md](contracts/policy-evidence.md), pipelines in
[contracts/ci-projection.md](contracts/ci-projection.md), agent reuse in
[contracts/agent-reuse.md](contracts/agent-reuse.md).

## Prerequisites

- A scratch project from `tests/lib/fixture.sh` `fx_gates_project` with a
  commit (`fx_commit`), `.specify/gates/.runtime-version` written so doctor
  sees a projected runtime.
- Policy: shellcheck enabled on `**/*.sh`, and a project gate:

  ```json
  "unit": {
    "command": "echo x >>.git/unit-runs; test ! -f .git/fail-unit",
    "inputs": ["src/**"],
    "skip_at": ["mr"]
  }
  ```

- `src/a.txt` and one clean `scripts/ok.sh`, committed.
- Unset `GITHUB_ACTIONS` and `GITLAB_CI` in the shell (the push-pipeline
  guard would otherwise disable evidence).

## 1. Record and accept (Story 1)

```sh
verify.sh --boundary ci --only unit --record .git/rec/unit.json
verify.sh --boundary ci --only shellcheck --record .git/rec/shellcheck.json
verify.sh --boundary ci --records .git/rec
```

- Both `--only` runs exit 0 and write no attestation line.
- The verdict reports `accepted from record` for both; `.git/unit-runs`
  has one line; the attestation's entries carry `evidence.kind: "record"`
  and shellcheck's entry keeps its version and counts.

## 2. Records that must not be accepted (Story 1)

Each time, the verdict names the reason and runs the gate:

- edit `src/a.txt` (input hash differs);
- edit the policy's `unit.command` (policy differs);
- `git commit --allow-empty` (commit differs);
- set `"result": "fail"` in the record;
- copy the record to a second file (several records);
- remove `inputs` from `unit` and try `--only unit --record`: refused,
  exit 1.

## 3. Fan out (Story 2)

- `verify.sh --list-gates --json`: `shellcheck` and `unit` recordable,
  `spec` and `parity` under `verdict_only`.
- Copy `extension/ci/github/gates-fanout.yml` to
  `.github/workflows/gates.yml`: doctor reports the gates step. Remove
  `if: ${{ !cancelled() }}` from the `gates` job: doctor fails it.
  Replace the verdict's command with only `--only` steps: doctor reports
  no ci verdict.
- `verify.sh --list-gates --gitlab-child .gitlab/gates-base.yml`: a child
  with `gates-shellcheck`, `gates-unit` and `gates-verdict`.

## 4. The `mr` boundary (Story 3)

- `verify.sh --boundary mr` and `--boundary ci` with no evidence: same
  gates, same exit codes; the attestation's boundary is `mr`.
- `GITHUB_ACTIONS=true GITHUB_EVENT_NAME=push verify.sh --boundary mr`:
  warns that no evidence is used.
- `.github/workflows/gates.yml` from `extension/ci/github/gates-mr.yml`:
  doctor accepts it; drop the pull request condition from the `mr` step:
  doctor fails it.

## 5. Skip on evidence (Story 4)

```sh
verify.sh --boundary ci
tail -n 1 .specify/gates/attestations.jsonl >.git/evidence.json
echo doc >README.md && git add -A && git commit -qm docs
touch .git/fail-unit
verify.sh --boundary mr --evidence .git/evidence.json   # exit 0, unit skipped (evidence <commit>)
verify.sh --boundary mr                                 # exit 2, unit runs
verify.sh --boundary ci                                 # exit 2, unit runs
echo b >src/a.txt
verify.sh --boundary mr --evidence .git/evidence.json   # exit 2, input hash differs
```

Also, a merge request behind the default branch still uses the evidence
(no ancestry rule, research R8): restore `src/a.txt`, `rm .git/fail-unit`,
run `--boundary ci` and keep its line as the evidence, then `git checkout
-q HEAD~1` (behind the evidence's commit, same `src/`), `touch
.git/fail-unit` and run at `mr` with the evidence: exit 0, `unit` skipped
naming the evidence's commit. Edit the policy: "policy differs".
Canaries:
`canary.sh --only record`, `--only evidence`, `--only covered` all blocked.

## 6. Fetch in CI (Story 5)

- With a stub `gh` on `PATH` that fails: `fetch-evidence.sh github
.git/att.json` prints `no default-branch evidence`, exits 0, writes
  nothing. With a stub that prints a run id and writes the artifact: the
  file holds the attestation line.
- With a stub `curl` likewise for `fetch-evidence.sh gitlab`.
- Doctor on a `--mr` pipeline whose ci job keeps no artifact: the `[rec]`
  line about evidence.

## 7. Reuse at the agent boundary (Stories 6 and 7)

Add `"reuse_at": ["agent"]` to `verify-quality` and a second project gate
`docs` (`"command": "echo x >>.git/docs-runs"`, `"inputs": ["docs/**"]`).

```sh
verify.sh --boundary agent        # exit 0, runs everything, writes the state
verify.sh --boundary agent        # exit 0, nothing runs: [reused] for each gate
verify.sh --boundary git          # runs everything (git never reads the state)
echo b >src/a.txt
touch .git/fail-unit
verify.sh --boundary agent        # exit 2: the change runs everything
verify.sh --boundary agent        # exit 2 again: a failed run removed the state
```

- After the second run `.git/unit-runs` did not grow, and the attestation
  holds `result: "reused"` entries with the first run's time.
- `git status` and `git diff --cached` are unchanged by a run (the user's
  index is never written).
- Corrupt the state (`echo x >"$(git rev-parse --git-path
gates/agent-reuse.json)"`): the next run says `reuse: state unreadable`
  and runs everything.
- Story 7: after a pass, edit only `docs/x.md`: `docs` runs, `unit` is
  reported as reused, and every accept block runs.
- Canary: `canary.sh --only reuse` blocked.
