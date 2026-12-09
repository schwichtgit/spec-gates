# Feature Specification: Evidence-Based Verdicts

**Feature Branch**: `008-evidence-based-verdicts`

**Created**: 2026-12-03

**Status**: Draft

**Input**: User description: "Evidence-based verdicts (GitHub issues #375
and #376, milestone 0.8.0). Recorded passes: a CI pipeline that splits the
serial gates job into parallel jobs lets each job record its gate's result
under a content hash of the gate's declared inputs, and the final verdict
run accepts a record only for identical content, runs any gate without one
itself, and attests every gate. A merge-request boundary `mr`, for GitHub
pull requests and GitLab merge requests alike, runs the CI gate set but may
skip a gate or cover an accept block where the policy declares it and the
default branch's latest successful gate record proves the result for the
same content; `ci` keeps every rule. Both rest on one idea: a verdict may
use evidence made elsewhere, under a content hash."

## Clarifications

### Session 2026-12-03

The maintainer decided these points for milestone 0.8.0 (round brief,
decisions 2 and 3). They are recorded here as answers and not asked again.

- Q: How does a merge request get cheaper without weakening CI? → A: A
  fourth boundary, `mr`, for GitHub pull requests and GitLab merge requests
  alike. `verify.sh --boundary mr` runs the ci gate set. `spec.cover.at`
  and a project gate's `skip_at` may name `mr`, and such a skip needs
  evidence: the default branch's latest successful gate record, read with
  the job token. `ci` keeps every rule (constitution Principle III
  unchanged).
- Q: What do the attestation and the tooling around it learn? → A:
  Attestations record `mr`; doctor accepts `--boundary mr` in the pull or
  merge request rule of a pipeline and requires `--boundary ci` elsewhere;
  the CI projection emits it; the canary keeps proving that a block covered
  at ci fails.
- Q: What is a recorded pass? → A: `verify.sh --boundary ci --only <gate>
--record <file>` writes the gate, its result and a content hash of the
  gate's declared inputs (the files it checks, its configuration, the tool
  version). The verdict run (`--records <dir>`) accepts a record only for
  an identical content hash, runs any gate without one itself, and attests
  every gate.
- Q: How does CI know which gates to fan out? → A: `verify.sh --list-gates
--json` lists the policy's gates; `/speckit.gates.ci` projects a GitHub
  matrix from a job output and a GitLab child pipeline.
- Q: Which gates can be recorded? → A: The built-in walk gates and project
  gates, not the spec gate.
- Q: Who decides? → A: The verdict job is the authority. A stale gate list
  or a missing record costs time, never correctness.
- Q: One feature or two? → A: One feature (008): #375 and #376 both rest on
  "a verdict may use evidence made elsewhere, under a content hash".

## User Scenarios & Testing _(mandatory)_

### User Story 1 - Accept a recorded pass for identical content (Priority: P1)

A maintainer splits the serial gates job into parallel jobs, one per gate.
Each job runs one gate and writes a record of its result under a content
hash of what the gate read. The final verdict run, given the records,
accepts each one whose content hash equals the hash it computes itself for
the same gate, runs every gate it has no acceptable record for, and writes
one attestation that names every gate, recorded or run.

**Why this priority**: it is the foundation both issues rest on (the content
hash, the record, the trust rules), it shortens a CI run on its own, and it
cannot make CI weaker: the verdict recomputes every hash and runs whatever
it cannot accept.

**Independent Test**: in a fixture with a passing walk gate and a passing
project gate that declares its inputs, run each with `--only ... --record`,
then the verdict with `--records`: neither gate's command runs again and
the attestation names both with their record as evidence. Change one input
file and run the verdict again with the same records: that gate runs.

**Acceptance Scenarios**:

1. **Given** a record of a passing gate whose content hash equals the one
   the verdict computes, **When** the verdict runs at ci with the records,
   **Then** the gate does not run again and is reported and attested as
   passed on the record's evidence.
2. **Given** a record whose content hash, gate, policy hash, runtime
   version or commit differs from the verdict's, or a record that is
   malformed or not a pass, **When** the verdict runs, **Then** the record
   is not used, the report says why, and the gate runs.
3. **Given** no record for a gate, **When** the verdict runs, **Then** the
   gate runs as it does today.
4. **Given** a project gate that declares no inputs, **When** a job asks to
   record it, **Then** the run is refused before the gate starts, naming the
   missing declaration; the verdict always runs that gate.
5. **Given** a run with `--only`, **When** it ends, **Then** it writes its
   record and no attestation line, so it can never stand in for a verdict.

---

### User Story 2 - Fan out in CI from the gate list (Priority: P1)

A maintainer wants the parallel form without writing it by hand. The gate
runtime lists the policy's gates for a pipeline to fan out over, and the CI
projection emits the fan-out form for GitHub (a matrix built from a job's
output) and GitLab (a child pipeline). Doctor recognizes these forms, and
still fails a pipeline whose verdict can be skipped or that runs only
single-gate jobs.

**Why this priority**: without it, story 1 exists only for projects that
write their own pipelines, and doctor must keep proving that a verdict
runs.

**Independent Test**: list the gates of a fixture as JSON; project the
GitHub and GitLab fan-out forms into fixtures; doctor reports each pipeline
as running the gates; delete the verdict job, or let it be skipped when a
gate job fails, and doctor fails the pipeline.

**Acceptance Scenarios**:

1. **Given** a policy, **When** the gates are listed as JSON, **Then** the
   output names every gate the verdict would run, says which can be
   recorded, and runs no gate.
2. **Given** the projected GitHub fan-out form, **When** doctor checks it,
   **Then** it is accepted: one job per recordable gate from the list, and a
   verdict job that runs even when a gate job failed.
3. **Given** a GitHub pipeline whose verdict job would be skipped when a
   gate job fails, or a pipeline whose only gate steps are single-gate runs,
   **When** doctor checks it, **Then** doctor fails it naming the gap.
4. **Given** the projected GitLab form, **When** the pipeline runs,
   **Then** the child pipeline holds one job per recordable gate and the
   verdict, and the parent job fails when the child fails; doctor accepts
   the parent file.
5. **Given** a list that is stale or a gate job that never ran, **When**
   the verdict runs, **Then** every gate without an accepted record runs in
   the verdict.

---

### User Story 3 - A merge-request boundary that runs the CI set (Priority: P2)

A maintainer wants pull and merge request pipelines to run as their own
boundary, `mr`, so a later story can let them skip on evidence. Run as
`--boundary mr`, the gates run exactly the ci set under every ci rule: the
repository's policy, missing tools fail, the lock waits, output is scanned
for secrets before it reaches the log. The attestation records `mr`.
Doctor accepts `--boundary mr` only in a step that runs for pull or merge
requests, and still requires `--boundary ci` for the default branch.

**Why this priority**: it is the base of #375 and safe alone (with nothing
declared it is the ci run under another name), but saves nothing without
story 4.

**Independent Test**: run a fixture at `--boundary mr` and at
`--boundary ci`: same gates, same exit code, the attestation's boundary is
`mr`; doctor accepts a pipeline with an `mr` step under a pull request
condition next to a `ci` step for pushes, and fails one whose `mr` step
runs on pushes or that has no `ci` step.

**Acceptance Scenarios**:

1. **Given** a policy with no declaration naming `mr`, **When** the gates
   run at `mr`, **Then** every gate the ci run would run runs, with the same
   results and exit code, and the attestation records boundary `mr`.
2. **Given** `GATES_POLICY_FILE` set, **When** the gates run at `mr`,
   **Then** it is ignored, as at git and ci.
3. **Given** a pipeline whose `--boundary mr` step runs only for pull or
   merge requests and whose `--boundary ci` step runs on the default
   branch, **When** doctor checks it, **Then** it is accepted.
4. **Given** a `--boundary mr` step that also runs on pushes, or a pipeline
   with an `mr` step and no `ci` step, **When** doctor checks it, **Then**
   doctor fails it.
5. **Given** a run at `mr` inside a CI job that is not a pull or merge
   request (a push pipeline), **When** it runs, **Then** it uses no evidence
   and runs every gate, warning that `mr` applies to pull and merge requests
   only.

---

### User Story 4 - Skip at mr only on the default branch's evidence (Priority: P2)

A maintainer whose merge requests mostly change documentation wants those
pipelines not to repeat a long test gate, or every Complete feature's
accept blocks, when nothing they read changed. The policy may name `mr` in
a project gate's `skip_at` and in `spec.cover.at`. At `mr`, such a gate is
skipped, and such a block covered, only when the default branch's latest
successful ci verdict passed it for the same content; without that
evidence it runs. Every skip names its evidence. The ci run on the default
branch still runs everything after the merge.

**Why this priority**: it is the saving #375 asks for, and it needs stories
1 and 3.

**Independent Test**: with a project gate declaring inputs and
`skip_at: ["mr"]`, and an evidence file from a passing ci run: at `mr` the
gate is skipped naming the evidence; change one input and it runs; remove
the evidence and it runs; at `ci` it always runs. Two canaries prove that a
mismatched record and a skip without evidence both fail.

**Acceptance Scenarios**:

1. **Given** evidence from a successful full ci run whose commit is an
   ancestor of the merge request's head, whose policy hash and runtime
   version equal this run's, and whose entry for the gate passed with the
   same content hash, **When** the gates run at `mr`, **Then** the gate is
   skipped, reported and attested as skipped by declaration at `mr` with
   the evidence's commit.
2. **Given** missing, unreadable or stale evidence, or evidence whose entry
   for the gate differs in content hash or did not pass, **When** the gates
   run at `mr`, **Then** the gate runs and the report says why the evidence
   was not used.
3. **Given** `spec.cover.at` names `mr`, **When** the covering script
   vouches for a block at `mr`, **Then** the block is covered only when the
   evidence records the same block (feature, task, ordinal, same text) as
   passed; otherwise it runs.
4. **Given** the same policy and evidence, **When** the gates run at `ci`,
   **Then** nothing is skipped or covered; the existing canary still proves
   that a block covered at ci fails.
5. **Given** a run at `mr` that skipped or covered anything without valid
   evidence (a defect), **When** parity checks the run, **Then** parity
   fails naming the items.
6. **Given** a policy where `skip_at` names `mr` on a gate with no declared
   inputs, **When** the policy is validated, **Then** it is refused naming
   the gate: such a skip could never have evidence.

---

### User Story 5 - Publish and fetch the evidence in CI (Priority: P3)

A maintainer wants the projected pipeline to do the plumbing: the default
branch's ci verdict keeps its attestation as a pipeline artifact; a pull or
merge request pipeline fetches the latest successful one with the job's own
token and hands it to the `mr` run. When it cannot fetch one, the run uses
no evidence and runs everything.

**Why this priority**: story 4 works with any evidence file; this story
makes it work without project code, on GitHub and GitLab.

**Independent Test**: project the `mr` form for GitHub and GitLab into
fixtures; with the forge calls stubbed, a pull request run fetches the
evidence and passes it on; with the fetch failing, the run proceeds with no
evidence and runs everything; doctor accepts both forms.

**Acceptance Scenarios**:

1. **Given** the GitHub `mr` form, **When** a push to the default branch
   passes the verdict, **Then** the attestation line is kept as an
   artifact; **When** a pull request runs, **Then** the latest successful
   default-branch run's artifact is fetched with the job token and passed
   to `--boundary mr`.
2. **Given** the GitLab `mr` form, **When** a merge request pipeline runs,
   **Then** the default branch's latest successful verdict artifact is
   fetched with the job token and passed to `--boundary mr`.
3. **Given** a fetch that fails (no successful run, an expired artifact, no
   permission, no network), **When** the merge request pipeline runs,
   **Then** it says so and runs every gate.

---

### Edge Cases

- A record and the verdict see the same commit but different files (a job
  that generated files before recording): the content hash differs, the
  record is not used, the gate runs.
- Two records name the same gate: neither is used; the gate runs.
- A record directory that does not exist or holds no records: every gate
  runs; the report says no record was used.
- A gate list that names a gate the policy no longer has: its record is
  ignored (the verdict reads gates from the policy, not from the list).
- A gate whose policy entry changed after the record was written: the entry
  is part of the content hash, so the record is not used.
- A tool upgraded between the gate job and the verdict job (different
  images): the tool version is part of the hash, so the record is not used.
- A merge request that edits the policy: the policy hash differs from the
  evidence's, so no gate is skipped and no block covered at `mr`.
- A merge request branched from an old default-branch commit, while the
  evidence names a newer one: the evidence's commit is not an ancestor of
  the head, so it is stale and nothing is skipped.
- A shallow clone where ancestry cannot be checked: the evidence is not
  used.
- Evidence from an `mr` run, an `--only` run or a failed run: refused; only
  a full ci verdict that exited 0 is evidence.
- A gate that reads files its declared inputs do not name: a stale record
  or skip is then possible. The declaration is the project's claim,
  protected like the policy, and documented as such.
- Files ignored by git: never part of an input set; a gate that reads build
  output declares its sources instead.
- A `.shellcheckrc` enabling external sources: the shellcheck gate's input
  set widens to every file the walk can see.
- A fork's pull request: on GitHub its token can still read the base
  repository's run artifacts; on GitLab a fork pipeline runs in the fork,
  and a fetch that fails there means no evidence.
- A forged record with the correct content hash and a false `pass`: records
  carry no signature, so the verdict cannot tell (see Assumptions). What
  the runtime can check (a wrong hash, gate, policy, runtime or commit, a
  malformed or non-pass record) is rejected and proven by a canary.

## Requirements _(mandatory)_

### Functional Requirements

#### Content hash and records (#376)

- **FR-001**: The runtime MUST compute, for each built-in walk gate and for
  each project gate that declares inputs, a content hash over the gate's
  name and kind, its policy entry, the runtime version, for a walk gate the
  resolved tool and its version, and the path and content of every file in
  its input set.
- **FR-002**: A walk gate's input set MUST be the files the walk checks
  (selected by the same code the walk uses), the tool's configuration and
  ignore files anywhere in the project, and the project's package lockfiles
  where present.
- **FR-003**: A project gate MAY declare its inputs as a list of
  project-relative path globs; its input set is every tracked, or untracked
  and not ignored, file they match. A project gate without the declaration
  has no content hash and can never be recorded, accepted, or skipped at
  `mr`.
- **FR-004**: `verify.sh --list-gates` MUST print the gates a verdict would
  run, with `--json` as one object naming each gate, its kind and whether
  it can be recorded, and MUST run no gate, take no lock and write no
  attestation.
- **FR-005**: `verify.sh --only <gate>` (at `ci` or `mr`) MUST run that one
  gate and nothing else (no contract, spec or parity gate), MUST write no
  attestation line, and MUST exit with the gate's outcome. An unknown name,
  or a non-recordable one with `--record`, MUST be refused before any gate
  runs.
- **FR-006**: `--record <file>` (only with `--only`) MUST write one record:
  the gate, its result, its attestation entry, its content hash, the policy
  hash, the runtime version, the commit and the CI run where known.
- **FR-007**: `--records <dir>` (only at ci and `mr`, not with `--only`)
  MUST accept a record for a gate only when it is well-formed, names a
  recordable gate of the policy, was made at ci, its result is pass or
  warn, and its content hash, policy hash, runtime version and commit equal
  the verdict's own. Any other record MUST be ignored with the reason
  reported, and the gate MUST run.
- **FR-008**: The verdict MUST attest every gate: a gate accepted from a
  record with the record's result, tool fields and counts, and an
  `evidence` object naming the record's commit and run. The report MUST
  say which gates were accepted from records.
- **FR-009**: The spec, contract and parity gates MUST always run in the
  verdict; they are never recordable.

#### The `mr` boundary (#375)

- **FR-010**: `verify.sh --boundary mr` MUST run the ci gate set under the
  ci rules: the repository's policy (`GATES_POLICY_FILE` ignored), missing
  tools fail, the lock waits, failed output is scanned for secrets and
  printed in the log, the hang guards and time limits apply.
- **FR-011**: A project gate's `skip_at` and `spec.cover.at` MAY name `mr`;
  `ci` stays refused. A gate whose `skip_at` names `mr` MUST declare
  inputs, or the policy is refused.
- **FR-012**: `--evidence <file>` (only at `mr`) names the default branch's
  attestation. The run MUST use it only when it is a full ci verdict that
  exited 0, its policy hash and runtime version equal this run's, and its
  commit is an ancestor of the checked-out head. Anything else MUST be
  reported and treated as no evidence.
- **FR-013**: At `mr`, a gate whose `skip_at` names `mr` MUST be skipped
  only when the evidence holds a passing entry for it with the same content
  hash; it is then reported and attested as skipped by declaration at `mr`,
  with the evidence's commit. Otherwise it MUST run.
- **FR-014**: At `mr`, a block the covering script vouches for MUST be
  covered only when `spec.cover.at` names `mr` and the evidence holds a
  passing entry for the same feature, task, ordinal and block text hash;
  otherwise it MUST run.
- **FR-015**: At `ci`, `skip_at` and `spec.cover.at` entries naming `mr`
  MUST have no effect.
- **FR-016**: When `--boundary mr` runs in a CI job whose environment shows
  it is not a pull or merge request, the run MUST use no evidence and MUST
  warn.
- **FR-017**: The parity gate at `mr` MUST fail if any gate was skipped or
  any block covered at `mr` without accepted evidence, naming them; at `ci`
  its existing rules hold unchanged.
- **FR-018**: Attestations MUST record boundary `mr`, the run's commit and
  CI run where known, per-gate content hashes at ci and `mr`, per-block
  text hashes, and `evidence` on accepted records and on evidence-based
  skips and covers. The attestation schema MUST describe the new fields.

#### Projection, doctor, contract, canaries

- **FR-019**: `/speckit.gates.ci` MUST be able to project, for GitHub and
  GitLab, a fan-out form (a matrix from `--list-gates --json`; a GitLab
  child pipeline) and an `mr` form (the verdict at `mr` with fetched
  evidence on pull and merge requests, at `ci` with the attestation kept as
  an artifact on the default branch). The default projection stays the
  serial ci form.
- **FR-020**: Doctor MUST accept `--boundary mr` only in a step or job that
  runs for pull or merge requests alone, MUST still require a
  `--boundary ci` step that runs on the default branch, MUST NOT count an
  `--only` or `--list-gates` run as the gates step, and MUST fail a fan-out
  pipeline whose verdict can be skipped when a gate job fails.
- **FR-021**: The policy contract MUST classify `inputs` added on a gate as
  weakened, changed inputs as changed, removed inputs as strengthened, and
  `mr` gained in `skip_at` or `spec.cover.at` as weakened.
- **FR-022**: Canaries MUST prove that a verdict given a mismatched record
  for a failing gate fails, and that a run at `mr` with a gate declared to
  skip at `mr` and no valid evidence runs it and fails. The existing canary
  proving that a block covered at ci fails MUST keep passing.
- **FR-023**: Without the new flags, keys and boundary, every run MUST
  behave and print as before, apart from the new attestation fields.
- **FR-024**: A policy using the new keys or values MUST be refused by a
  0.7.x runtime (its schema rejects them); the upgrade notes MUST say so.

### Key Entities

- **Input set**: the files, configuration and versions a gate's result
  depends on; for a project gate, only what it declares.
- **Content hash**: SHA-256 over a canonical listing of the input set.
- **Record**: one gate's result in one `--only` run, with its content hash
  and the run's identity (policy hash, runtime version, commit, CI run).
- **Verdict**: the full run that decides the pipeline; accepts records,
  runs the rest, attests every gate.
- **Evidence**: the attestation of the default branch's latest successful
  ci verdict, used at `mr` only.
- **Gate list**: the JSON a pipeline fans out over; advisory, never
  authoritative.

## Success Criteria _(mandatory)_

### Measurable Outcomes

- **SC-001**: In a pipeline whose gate jobs all recorded passes for the
  checked-out content, the verdict runs none of those gates again.
- **SC-002**: In 100% of verdict runs, a gate whose record differs in
  content hash, gate, policy, runtime or commit runs; the canary proves it
  on every canary run.
- **SC-003**: At `ci`, 100% of declared gates and accept blocks run, or are
  accepted from a same-content record of the same pipeline; nothing is
  skipped or covered.
- **SC-004**: A merge request that changes only files outside a gate's
  declared inputs, with valid default-branch evidence, skips that gate at
  `mr`; one that changes any of its inputs runs it.
- **SC-005**: Every skip, cover and accepted record names its evidence in
  the report, the machine-readable output and the attestation.
- **SC-006**: Doctor rejects 100% of these pipeline shapes: no ci verdict on
  the default branch; `mr` outside a pull or merge request rule; only
  single-gate runs; a skippable verdict.
- **SC-007**: Every existing policy and pipeline, with no new keys, flags or
  boundary, produces the same report and exit code as before.

## Assumptions

- Records and evidence carry no signature. A record or attestation is as
  trustworthy as the pipeline that made it; a pull request can change its
  own pipeline, which is why `mr` is not `ci` and why the default branch's
  `ci` run still runs everything after the merge. The content hash guards
  against stale or misattributed results, not against a malicious pipeline.
- `verify.sh` never reaches the network (constitution Principle IV): the
  pipeline fetches records and evidence and passes files.
- A gate's declared inputs are a claim the project makes; they live in the
  protected policy, and a change to them is a policy change.
- An accept block's inputs cannot be declared. At `mr`, a covered block
  rests on the covering script's judgement (protected, feature 007) plus
  evidence that the same block text passed on the default branch.
- Jenkins keeps the serial ci template; `mr` and fan-out on Jenkins can be
  written by hand and are not projected.
- GitHub Actions reports a skipped job as successful to a required check,
  so a fan-out verdict job must run whatever its gate jobs did.
