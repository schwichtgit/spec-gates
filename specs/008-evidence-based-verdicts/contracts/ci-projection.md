# Contract: CI projection and doctor

`/speckit.gates.ci <github|gitlab|jenkins> [--fan-out] [--mr]`. Without
options the serial template is projected as today. Jenkins accepts neither
option (the command says so).

## GitHub, `--fan-out`

```yaml
jobs:
  gates-plan:
    runs-on: ubuntu-latest
    outputs:
      gates: ${{ steps.list.outputs.gates }}
      count: ${{ steps.list.outputs.count }}
    steps:
      - uses: actions/checkout@v7
        with: { persist-credentials: false }
      - id: list
        run: |
          sudo apt-get install -y -q jq
          g="$(bash .specify/gates/verify.sh --list-gates --json \
            | jq -c '[.gates[] | select(.recordable) | .name]')"
          echo "gates=$g" >>"$GITHUB_OUTPUT"
          echo "count=$(jq length <<<"$g")" >>"$GITHUB_OUTPUT"
  gates-run:
    needs: gates-plan
    if: needs.gates-plan.outputs.count != '0'
    strategy:
      fail-fast: false
      matrix:
        gate: ${{ fromJSON(needs.gates-plan.outputs.gates) }}
    steps:
      # checkout and tooling as in the serial job
      - run: bash .specify/gates/verify.sh --boundary ci --only "${{ matrix.gate }}" --record ".gates-records/${{ matrix.gate }}.json"
      - if: ${{ !cancelled() }}
        uses: actions/upload-artifact@v5
        with:
          {
            name: "gates-record-${{ matrix.gate }}",
            path: .gates-records/,
            retention-days: 1,
          }
  gates:
    needs: [gates-plan, gates-run]
    if: ${{ !cancelled() }}
    steps:
      # checkout (fetch-depth: 0) and tooling as in the serial job
      - uses: actions/download-artifact@v5
        with:
          {
            pattern: gates-record-*,
            merge-multiple: true,
            path: .gates-records,
          }
        continue-on-error: true
      - run: bash .specify/gates/verify.sh --boundary ci --records .gates-records
      - run: bash .specify/gates/canary.sh
      # the pr step as in the serial job
```

The verdict job keeps the name `gates`, so existing required checks stay
valid. Its `if: ${{ !cancelled() }}` makes it run when a gate job failed: a
skipped job would pass a required check. `continue-on-error` on the
download step is safe: a missing record makes the verdict run the gate.

## GitHub, `--mr`

The serial (or fan-out) verdict job splits its gates step in two and gains
the evidence steps; `permissions` gains `actions: read`.

```yaml
- name: Fetch the default branch's evidence
  if: github.event_name == 'pull_request'
  env: { GH_TOKEN: "${{ github.token }}" }
  run: bash .specify/gates/fetch-evidence.sh github .gates-evidence/attestation.json
- name: Run quality gates (pull request)
  if: github.event_name == 'pull_request'
  run: bash .specify/gates/verify.sh --boundary mr --evidence .gates-evidence/attestation.json
- name: Run quality gates
  if: github.event_name != 'pull_request'
  run: |
    bash .specify/gates/verify.sh --boundary ci
    # The run just appended its attestation; a fresh checkout holds no other
    # line (attestations.jsonl is not committed).
    mkdir -p .gates-evidence
    tail -n 1 .specify/gates/attestations.jsonl >.gates-evidence/attestation.json
- name: Keep the evidence
  if: github.event_name == 'push' && github.ref_name == github.event.repository.default_branch
  uses: actions/upload-artifact@v5
  with:
    {
      name: gates-attestation,
      path: .gates-evidence/attestation.json,
      retention-days: 30,
    }
```

The ci step prints the text report as today. A verdict that fails stops
the step before the evidence is written, so only a passing verdict is kept.

## GitLab, `--fan-out`

```yaml
gates-plan:
  stage: test
  image: node:26-slim
  before_script: [apt-get update -q && apt-get install -y -q jq git]
  script:
    - bash .specify/gates/verify.sh --list-gates --gitlab-child .gitlab/gates-base.yml >gates-child.yml
  artifacts: { paths: [gates-child.yml], expire_in: 1 day }
  rules: # as the serial job
gates:
  stage: test
  needs: [gates-plan]
  trigger:
    include:
      - artifact: gates-child.yml
        job: gates-plan
    strategy: depend
  rules: # as the serial job
```

`.gitlab/gates-base.yml` (projected) defines `.gates-base` with the serial
job's image, `GIT_DEPTH: "0"` and `before_script`. The child is described
in contracts/verify-cli.md. The pr job stays in the parent file.

## GitLab, `--mr`

The verdict job (serial `gates`, or the child's `gates-verdict` when
combined with `--fan-out`) runs, in a merge request pipeline:

```sh
bash .specify/gates/fetch-evidence.sh gitlab .gates-evidence/attestation.json
bash .specify/gates/verify.sh --boundary mr --evidence .gates-evidence/attestation.json
```

and on the default branch `verify.sh --boundary ci`, then the run's
attestation line (`tail -n 1 .specify/gates/attestations.jsonl`) to
`.gates-evidence/attestation.json`, kept with `artifacts: { paths:
[.gates-evidence/attestation.json], expire_in: 30 days, when: on_success
}`. The serial form uses two jobs, `gates` (rules: default branch, `--boundary
ci`) and `gates-mr` (rules: `$CI_PIPELINE_SOURCE == "merge_request_event"`,
`--boundary mr`), so doctor can read each job's rule.

## fetch-evidence.sh

`fetch-evidence.sh <github|gitlab> <out-file>`: writes `<out-file>` or
prints `gates: no default-branch evidence: <why>`; exits 0 either way
(no evidence means every gate runs). GitHub: `gh run list --workflow
"$GITHUB_WORKFLOW_REF" basename, --branch <default> --event push --status
success --limit 1`, then `gh run download --name gates-attestation`.
GitLab: `curl --fail --header "JOB-TOKEN: $CI_JOB_TOKEN"` on
`/projects/$CI_PROJECT_ID/jobs/artifacts/$CI_DEFAULT_BRANCH/raw/.gates-evidence/attestation.json?job=<verdict job>`.
It never runs gates and `verify.sh` never calls it.

## Doctor

| Pipeline shape                                                                             | Doctor                                                  |
| ------------------------------------------------------------------------------------------ | ------------------------------------------------------- |
| a `--boundary ci` step (serial, or `--records` verdict) on default-branch pushes           | `[ok]` gates step                                       |
| `--boundary mr` step or job limited to pull or merge requests, plus the above              | `[ok]`                                                  |
| `--boundary mr` step that can run on a push                                                | `[fail]` mr outside a pull or merge request rule        |
| `--boundary mr` step and no `--boundary ci` step                                           | `[fail]` no ci verdict (gates step missing)             |
| only `--only` / `--list-gates` runs                                                        | `[fail]` no ci verdict (gates step missing)             |
| GitHub verdict with `needs:` and no `!cancelled()` / `always()` in its `if:`               | `[fail]` verdict skipped when a gate job fails          |
| GitLab `--list-gates --gitlab-child` job plus a `strategy: depend` trigger of its artifact | `[ok]` gates step (fan-out)                             |
| the same trigger without `strategy: depend`                                                | `[fail]` the child's verdict does not fail the pipeline |
| `--mr` form whose ci job keeps no attestation artifact                                     | `[rec]` pull requests will never find evidence          |
