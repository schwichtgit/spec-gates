# Research: Evidence-Based Verdicts

Decisions for [plan.md](plan.md), grounded in the runtime at `9c92241`
(0.7.0 on main). The maintainer's decisions 2 and 3 (spec.md,
Clarifications) are fixed; everything below designs what they leave open.
Items marked **proposal** are open for the maintainer's review before
implementation starts.

## R1. One idea: evidence under a content hash

- **Decision**: records (#376) and `mr` evidence (#375) use the same unit,
  a gate entry carrying `input_sha256`, and the same acceptance test: the
  entry passed, and its content hash equals the one this run computes for
  the same gate now. Records come from `--only` runs of the same pipeline
  and commit; evidence comes from the default branch's last full ci
  verdict, at an ancestor commit. One library, `lib/evidence.sh`, computes
  input sets and hashes, writes records, and judges records and evidence.
- **Rationale**: decision 3 ("both rest on a verdict may use evidence made
  elsewhere, under a content hash"). One acceptance function means one set
  of canaries proves both.
- **Alternatives**: evidence at `mr` as a plain "main is green" check with
  no hash (the issue's first sketch). Rejected: it would skip a gate whose
  inputs the merge request changed, so `mr` would prove nothing about the
  change; with the hash it proves the gate's result for identical inputs.

## R2. Input sets per gate kind (proposal)

- **Walk gates** (`prettier`, `markdownlint`, `shellcheck`):
  - the candidate files the walk checks, listed by the same selection code
    (`lib/formatter-dispatch.sh`, refactored so the hash and the check call
    one function, `_gates_tool_files <tool> <root>`);
  - the tool's configuration and ignore files at any depth, tracked or
    untracked and not ignored:
    - prettier: `.prettierrc`, `.prettierrc.*`, `prettier.config.*`,
      `.prettierignore`, `.editorconfig`, and `package.json` (it may hold a
      `prettier` key);
    - markdownlint: `.markdownlint.*`, `.markdownlint-cli2.*`,
      `.markdownlintignore`;
    - shellcheck: `.shellcheckrc`;
  - the root package lockfile, when present (`package-lock.json`,
    `npm-shrinkwrap.json`, `pnpm-lock.yaml`, `yarn.lock`, `bun.lock`,
    `bun.lockb`): it pins plugins the tool version does not name;
  - the resolved tool (its project-relative path, or `PATH`) and its
    version, from `gates_tool_version`;
  - when any `.shellcheckrc` sets `external-sources=true`, shellcheck may
    read any sourced file, so its input set becomes every file the walk can
    see (`git ls-files -co --exclude-standard`).
- **Project gates**: only what `inputs` declares (R3), plus the gate's
  policy entry. No tool version: a project that depends on one lists its
  pin file (`mise.toml`, a lockfile) in `inputs`.
- **Every kind** also hashes the gate's name and kind, the canonical JSON
  of its policy entry (`jq -S -c`: the tool's hook section, or the project
  gate's object), and the runtime version (`.runtime-version`, or
  `unknown`).
- **Not recordable**: `task-lint`, `task-test` and `custom` (their inputs
  are undeclared and undeclarable from the policy), and the contract, spec
  and parity gates (decision 3; they decide over the whole run).
- **Rationale**: FR-001 to FR-003. A walk gate's result depends only on the
  files it is given, the tool, its configuration and plugins; widening on
  external sources keeps it fail-closed.

## R3. The `inputs` key (proposal)

- **Decision**: `hooks.verify-quality.gates.<name>.inputs`: a non-empty,
  unique array of non-empty strings, each a project-relative glob (no
  leading `/`, no `..` segment), matched as git pathspecs with the `glob`
  magic (`**` crosses directories), against `git ls-files -co
--exclude-standard`. A pattern that matches nothing is allowed (the hash
  then covers the gate's definition alone) but doctor says so (`[warn]`).
- **Rationale**: git pathspec matching is already how the runtime lists
  files and behaves the same on macOS and Linux; ignored files are left out
  because build output is not an input, its sources are.
- **Alternatives**: a single `inputs_command` printing paths: not
  reviewable in the policy and slower. Rejected.

## R4. The content hash (proposal)

- **Decision**: the hash is SHA-256 (`gates_sha256`, lib/attest.sh) of a
  canonical manifest, one line each, in this order:

  ```text
  gates-input v1
  gate <name>
  kind <walk|project>
  runtime <runtime-version>
  policy <sha256 of the canonical policy entry>
  tool <binname> <version> <resolved-path>      (walk gates only)
  file <path> <git blob id>                     (one per file, sorted)
  ```

  Paths are sorted bytewise (`LC_ALL=C sort`). File content ids come from
  `git hash-object --stdin-paths`, which hashes the working-tree bytes, so
  an uncommitted edit changes the hash. A path holding a newline or a tab
  makes the gate unrecordable for that run (its hash is empty; it runs).
  A file listed but unreadable empties the hash too.

- **Rationale**: git's blob ids are fast (one process for all files) and
  exist on every supported platform; the outer SHA-256 matches the policy
  hash the attestation already uses. The manifest is never stored (only
  its hash), so no path list leaks into records (evidence hygiene).
- **Cost**: one `git ls-files` and one `git hash-object` per recordable
  gate, at ci and `mr` only; agent and git runs compute nothing.

## R5. `--only`, `--record`, `--list-gates` (proposal)

- **Decision**:
  - `--list-gates` needs a valid policy, runs no gate, takes no lock,
    writes no attestation, and prints one gate name per line; `--json`
    prints the object in contracts/verify-cli.md. With `--boundary mr
--evidence <file>` each entry also says whether the evidence would let
    it skip (`skip_at_mr: true`), so a pipeline can leave it out of the
    fan-out; the verdict decides again (decision 3: a stale list costs
    time).
  - `--only <gate>` needs `--boundary ci` or `--boundary mr`, names one
    gate the list holds except `contract`, `spec` and `parity`, and runs
    only that gate (the lock is taken as for any run). It writes no
    attestation line, so it can never be read as a verdict or as evidence.
  - `--record <file>` needs `--only` and a recordable gate; it writes the
    record (contracts/record.md) atomically (temp file and `mv`) after the
    gate ran, whatever its result, so the verdict can tell "ran and failed"
    from "never ran". `--record` at `--boundary mr` writes boundary `ci`
    in the record: the `--only` run judges the ci gate set with no skips.
- **Rationale**: FR-004 to FR-006 and the advisor's point that an `--only`
  attestation could pass as a "latest successful record".

## R6. How the verdict trusts a record (proposal)

- **Decision**: `--records <dir>` reads every `*.json` regular file in
  `<dir>` (not recursive; a file over 1 MiB is ignored). A record is
  accepted for gate G only when all hold:
  1. it parses, `v == 1`, `kind == "gates-record"`;
  2. `gate == G`, G is in this run's gate set and recordable, and no other
     record in the directory names G;
  3. `boundary == "ci"`;
  4. `result` is `pass` or `warn`;
  5. `policy_sha256` and `runtime_version` equal this run's;
  6. `commit` equals this run's `HEAD` commit (records are for the same
     pipeline, which checks out one commit);
  7. `input_sha256` equals the hash this run computes for G now.
     `run` (the CI run id) is recorded for audit and not compared:
     GitLab's child pipeline has its own id (R11).
- A rejected record is named in the report with its first failing rule
  (`record for shellcheck not used: input hash differs`), and the gate
  runs. A `fail` or `inconclusive` record is never accepted: the verdict
  reruns the gate, so its output lands in the verdict's log.
- **Rationale**: FR-007; every rule the runtime can check offline. A
  record with a correct hash and a false result is undetectable without a
  signature (R14), so the threat model is stated in the spec's Assumptions.

## R7. The `mr` boundary in verify.sh

- **Decision**: `mr` is accepted by `--boundary` and is treated as `ci` by
  every existing ci rule, listed here so none is missed:
  - `GATES_POLICY_FILE` is ignored (the `git | ci | unspecified` case);
  - `MISSING_TOOL_FAILS=1`;
  - the lock waits (only `agent` skips);
  - failed output is secret-scanned before it is kept and printed in the
    log (`gates_output_keep`, the report loop);
  - the attestation's boundary whitelist gains `mr`;
  - `gates_declared_skip` accepts `mr` only with evidence (R8) and still
    returns 1 for `ci`;
  - `gates_spec_covered_at_ci` keeps its ci rule; at `mr` parity checks
    instead that every covered block carries evidence (R9);
  - the walk's `OUTER_BOUNDARY` rule (`git | ci`) gains `mr`;
  - doctor's `gates_verify_unbounded` advice lists `mr`.
- **CI guard (FR-016)**: when `GITHUB_ACTIONS=true` and `GITHUB_EVENT_NAME`
  is not `pull_request` or `pull_request_target`, or `GITLAB_CI=true` and
  `CI_MERGE_REQUEST_ID` is empty, a run at `mr` ignores
  `--evidence` and warns. Outside a known CI, `mr` runs as given (local
  testing). GitLab sets `CI_PIPELINE_SOURCE` to `parent_pipeline` in a
  child pipeline, but passes the parent's `CI_MERGE_REQUEST_*` variables to
  it (GitLab docs, downstream pipelines, checked 2026-12-03), so the guard
  keys on `CI_MERGE_REQUEST_ID`, which holds in a merge request pipeline
  and in its child alike.
- **Rationale**: decision 2 ("runs the ci gate set", "ci keeps every
  rule").

## R8. Evidence at `mr` (proposal)

- **Decision**: `--evidence <file>` (only at `mr`) is one attestation line
  (JSON). It is usable only when all hold:
  1. it parses, `v == 1`, `boundary == "ci"`, `exit == 0`, and it has
     `commit`;
  2. `policy_sha256` and `runtime_version` equal this run's;
  3. `git merge-base --is-ancestor <commit> HEAD` succeeds (a shallow
     clone that cannot answer counts as stale).
     Then a gate G with `mr` in `skip_at` is skipped when the evidence has a
     gate entry named G with `result == "pass"` and `input_sha256` equal to
     this run's hash for G. A block is covered at `mr` when `spec.cover.at`
     names `mr`, the covering script vouches for it (feature 007, unchanged),
     and the evidence's `spec.results[]` has the same feature with a block
     entry of the same `task` and `ordinal`, `result == "pass"`, and
     `text_sha256` equal to this block's.
- An unusable evidence file is named once in the report
  (`evidence not used: commit 1a2b3c4 is not an ancestor of HEAD`); every
  item declared for `mr` then runs. A missing `--evidence` at `mr` is not an
  error: every declared item runs.
- The skip is recorded with feature 006's shape: `result: "skipped"`,
  `declared_skip: "mr"`, plus `evidence: {kind: "default-branch",
commit, ts}`; the reason reads `skipped by declaration at mr (evidence
<short commit>)`.
- **Rationale**: decision 2 (a skip at `mr` needs evidence); "missing or
  stale: run, never skip". Ancestry plus the content hash is enough for
  correctness; ancestry keeps a merge request from borrowing a result made
  on a line of history it does not contain.
- **Not added**: an age limit. The artifact retention (R11) bounds age, and
  a content-identical result does not age.

## R9. Parity at `mr` and at `ci`

- **Decision**: at `ci` parity is unchanged: every declared gate ran (an
  accepted record counts as run, since it ran in this pipeline on this
  content) and no block was covered. At `mr`, parity additionally fails if
  any entry has `declared_skip: "mr"` or a block has `result: "covered"`
  without an `evidence` object, naming the items (FR-017). The gate-set
  check (`gates_declared_not_run`) learns that at `mr` a gate is allowed to
  be absent only when its entry is skipped with evidence.
- **Rationale**: a second line of defense behind R8, as feature 007's
  parity rule is behind FR-005 there.

## R10. Attestation changes

- **Decision** (all additive; `v` stays 1):
  - `boundary` enum gains `mr`;
  - top level: `commit` (the `HEAD` commit, or null outside git) and `run`
    (`GITHUB_RUN_ID`, else `CI_PIPELINE_ID`, else null);
  - gate entries: `input_sha256` (string or null; computed at ci and `mr`
    for recordable gates) and `evidence` (object or absent):
    `{kind: "record", commit, run, ts, duration_s}` for an accepted record,
    `{kind: "default-branch", commit, ts}` for a skip at `mr`;
  - `declared_skip` enum gains `mr`;
  - block entries: `text_sha256` (SHA-256 of the block's command text) and
    the same `evidence` object on a block covered at `mr`;
  - an accepted record's entry copies the record's `bin`, `version`,
    `pinned`, `candidates`, `checked` and `result`, so parity's pin check
    and doctor's no-op signature see what the gate job saw; `duration_s` is
    the verdict's own time (0), the job's is in `evidence.duration_s`.
- **Rationale**: FR-018. The record's tool fields feed the existing parity
  pin comparison; dropping them would turn a recorded gate into a no-op
  shape for doctor.

## R11. Publishing and fetching evidence (proposal)

- **GitHub** (verified against the GitHub docs, 2026-12-03: a fork's pull
  request token keeps read permissions and loses write ones; a skipped job
  reports success to a required check):
  - The `mr` form's verdict job, on `push` to the default branch with
    `--boundary ci`, copies the line the run just appended to
    `attestations.jsonl` (the only line in a fresh checkout) to
    `.gates-evidence/attestation.json` and uploads it with
    `actions/upload-artifact` as `gates-attestation`, `retention-days: 30`,
    only when the step succeeded. The attestation holds hashes, versions
    and counts only (constitution, evidence hygiene), so unlike gate output
    it is safe as an artifact.
  - On `pull_request`, the job (with `permissions: actions: read` added to
    `contents: read`) runs `.specify/gates/fetch-evidence.sh github`, which
    calls `gh run list --workflow <this workflow file> --branch <default
branch> --event push --status success --limit 1 --json databaseId` and
    `gh run download <id> --name gates-attestation`, with
    `GH_TOKEN: ${{ github.token }}`.
- **GitLab** (verified against the GitLab docs, 2026-12-03: the job token
  can use the job-artifact download endpoints of its own project on every
  tier, header `JOB-TOKEN`; the by-ref endpoint returns the latest
  successful pipeline's artifact and searches child pipelines):
  - The default-branch verdict job keeps `.gates-evidence/attestation.json`
    as an artifact (`expire_in: 30 days`, `when: on_success`).
  - The merge request job runs `.specify/gates/fetch-evidence.sh gitlab`,
    which calls `curl --header "JOB-TOKEN: $CI_JOB_TOKEN"
"$CI_API_V4_URL/projects/$CI_PROJECT_ID/jobs/artifacts/$CI_DEFAULT_BRANCH/raw/.gates-evidence/attestation.json?job=<verdict job>"`.
  - A merge request from a fork whose pipeline runs in the fork reads the
    fork's default branch; the ancestry and hash rules still apply.
- **Both**: `fetch-evidence.sh` is a projected CI helper that writes the
  file or prints why it could not and exits 0 (no evidence means run
  everything, never a red job). `verify.sh` never calls it (Principle IV:
  the gates run offline).
- **Rationale**: FR-019, decision 2 ("read with the job token").

## R12. The fan-out projection (proposal)

- **GitHub** (`/speckit.gates.ci github --fan-out`):
  - job `gates-plan`: `verify.sh --list-gates --json` →
    `jq -c '[.gates[] | select(.recordable) | .name]'` as the output
    `gates`, and its length as `count`;
  - job `gates-run` (`needs: gates-plan`, `if: needs.gates-plan.outputs.count
!= '0'`, `strategy.fail-fast: false`, `matrix.gate: ${{
fromJSON(needs.gates-plan.outputs.gates) }}`): installs tooling as
    today, runs `verify.sh --boundary ci --only <gate> --record
.gates-records/<gate>.json`, uploads `gates-record-<gate>` with
    `if: ${{ !cancelled() }}`;
  - job `gates` (the verdict, keeping today's job name so required checks
    stay valid): `needs: [gates-plan, gates-run]`, `if: ${{ !cancelled()
}}`, downloads `pattern: gates-record-*` with `merge-multiple: true`,
    runs `verify.sh --boundary ci --records .gates-records`, the canary
    and the pr step as today.
- **GitLab** (`/speckit.gates.ci gitlab --fan-out`): the parent pipeline
  cannot read a child pipeline's artifacts with the job token (the jobs
  list endpoint is not open to it), so the verdict runs in the child:
  - parent job `gates-plan`: `verify.sh --list-gates --gitlab-child
.gitlab/gates-base.yml >gates-child.yml`, kept as an artifact;
  - parent job `gates`: `trigger: include: [{artifact: gates-child.yml,
job: gates-plan}]`, `strategy: depend` (the parent fails when the
    child fails);
  - the child, written by the runtime (never by hand): one job per
    recordable gate (`extends: .gates-base`, `--only ... --record`), and
    `gates-verdict` with `needs:` on all of them (`artifacts: true`),
    running `verify.sh --boundary ci --records .gates-records` and the
    canary;
  - `.gitlab/gates-base.yml` (projected) holds the hidden job
    `.gates-base`: image, tooling install, `GIT_DEPTH: "0"`;
  - the pr job stays in the parent as today.
- **Default**: the serial template stays the default; `--fan-out` and
  `--mr` are opt-in.
- **Jenkins**: unchanged (serial ci); documented.
- **Rationale**: decision 3 ("GitHub matrix from a job output; GitLab child
  pipeline"). Keeping the verdict job named `gates` on GitHub keeps
  existing branch protection valid.

## R13. Doctor's rules for the new forms (proposal)

- **Gates step** (`gates_ci_steps`): a `verify.sh` call with `--only` or
  `--list-gates` is never the gates step; the regex gains a negative check
  for those flags.
- **`mr` steps**: a `verify.sh --boundary mr` step is accepted only when
  it, or its job, is conditioned to pull or merge requests alone: GitHub
  `if: github.event_name == 'pull_request'` on the step or job, or a
  workflow whose only trigger is `pull_request`; GitLab job rules whose
  every running rule tests `$CI_PIPELINE_SOURCE == "merge_request_event"`.
  Any other `mr` step fails doctor. A pipeline must still prove a
  `--boundary ci` step that runs on pushes to the default branch; an `mr`
  step never satisfies the gates step.
- **GitHub fan-out**: a job that runs the gates step with `--records` and
  `needs:` other jobs must have `if:` containing `!cancelled()` or
  `always()`; otherwise doctor fails it ("the verdict job is skipped when a
  gate job fails, and a skipped job passes a required check").
- **GitLab fan-out**: the parent file proves the gates step when a job
  runs `verify.sh --list-gates --gitlab-child` and a trigger job includes
  that job's artifact with `strategy: depend`, neither dropped by
  `_gates_ci_yaml_drop` (manual, never, allow_failure). The child's content
  is the runtime's; its shape is fixed by tests, not by doctor.
- **Rationale**: FR-020, SC-006; decision 2 ("doctor accepts --boundary mr
  in the PR/MR rule and requires --boundary ci elsewhere").

## R14. Threat model and what canaries can prove

- **Decision**: no signing in 008. A pull request controls its own
  pipeline definition, so it can always bypass a pre-merge check; the
  guarantee that holds is the default branch's `ci` run after the merge,
  which runs everything (Principle III). Records add no new bypass: the
  verdict recomputes every hash and runs what it cannot accept. Canaries
  prove the checkable rules:
  - `record`: a sandbox whose project gate declares `inputs` and passes;
    its record is written, then a planted change to an input makes the
    gate fail (so the record's `input_sha256` no longer matches).
    `verify.sh --boundary ci --records` must exit 2 naming the input hash.
    A project gate keeps the canary independent of installed linters.
  - `evidence`: a sandbox with a failing project gate declaring `inputs`
    and `skip_at: ["mr"]`; `verify.sh --boundary mr` with no evidence, and
    again with evidence whose entry hash differs, must exit 2 both times;
    `verify.sh --boundary ci` (no `--evidence`, which ci refuses) must
    exit 2 too.
  - `covered` (feature 007) unchanged: a block covered at ci fails.
- **Open**: an HMAC over records with a CI secret would stop a forged
  record within one pipeline, but fork pull requests get no secrets, so
  evidence would vanish exactly where `mr` is used. Not proposed for 008.

## R15. Policy keys, schema, contract and 0.7.x

- **Decision**:
  - `skip_at` items enum: `agent`, `git`, `mr`; `ci` still refused naming
    Principle III; `mr` refused on a gate without `inputs` ("skip_at mr
    needs inputs: without a content hash no evidence can match").
  - `spec.cover.at` items enum: `agent`, `git`, `mr`.
  - `inputs` on project gates (R3).
  - Contract (`gates_contract_deviations`): `inputs` added on a gate is
    weakened ("gate made reusable"), changed is changed, removed is
    strengthened; `skip_at` and `spec.cover.at` gaining `mr` is weakened by
    the existing gained-boundary rule.
  - A 0.7.x runtime refuses a policy that uses any of these (its schema
    and validator reject the key and the value) with exit 1 at every
    boundary; a 0.7.x runtime also refuses `--boundary mr`, `--only`,
    `--record`, `--records`, `--evidence` and `--list-gates` as usage
    errors (exit 1). A pipeline projected by 0.8.0 therefore needs the
    0.8.0 runtime; mixed versions fail closed. The CHANGELOG's
    `### Upgrading` says so.
- **Rationale**: round brief ("a 0.7.x runtime refuses a policy that sets
  them, and a policy contract may classify them").

## R16. Constitution wording

- **Decision**: no amendment in 008. Principle III's substance holds
  (plan.md, Constitution Check): `mr` is an earlier boundary in its sense,
  it may run less only where the policy declares it and evidence proves the
  result, every skip is named, and nothing leaves `ci`. Its title and first
  sentence count "three boundaries"; a PATCH amendment that names the four
  (agent, git, merge request, CI) is proposed to the maintainer, not made
  here.
