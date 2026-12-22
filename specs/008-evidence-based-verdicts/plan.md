# Implementation Plan: Evidence-Based Verdicts

**Branch**: `008-evidence-based-verdicts` | **Date**: 2026-12-03 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/008-evidence-based-verdicts/spec.md`

## Summary

A new library, `lib/evidence.sh`, computes each recordable gate's input
set and content hash (walk gates from the walk's own file selection,
project gates from a new `inputs` key), writes records, and judges records
and evidence with one acceptance rule: the entry passed and its content
hash equals the one computed now. `verify.sh` gains `--list-gates`,
`--only`, `--record`, `--records` and the `mr` boundary with `--evidence`.
At ci a verdict accepts same-pipeline records and runs the rest; at `mr` a
gate or block declared for `mr` is skipped or covered only on the default
branch's evidence. Attestations gain `mr`, the commit, per-gate content
hashes, per-block text hashes and `evidence`. The CI projection gains
opt-in fan-out and `mr` forms for GitHub and GitLab with a
`fetch-evidence.sh` helper; doctor learns those forms; two canaries prove a
mismatched record and an evidence-less skip both fail. At the agent
boundary, a policy that declares `reuse_at: ["agent"]` reuses the last
passing run when the fingerprint (a temporary-index tree, the policy, the
runtime and the tools) is unchanged, naming everything it reused; later,
single gates whose content hash is unchanged (#408). A third canary proves
a planted failure after a pass still fails. Decisions:
[research.md](research.md).

## Technical Context

**Language/Version**: bash 3.2-compatible shell (stock macOS floor), POSIX
awk/sed/grep (BSD and GNU, mawk).

**Primary Dependencies**: jq, git (unchanged; `git hash-object
--stdin-paths`, and for agent reuse `GIT_INDEX_FILE` with `git add -A` and
`git write-tree`; no `git merge-base`: the evidence ancestry rule was
dropped, research R8); in CI only, `gh`
(GitHub runners ship it) and `curl` (already installed by the GitLab
template) for `fetch-evidence.sh`.

**Storage**: `policy.json` (`inputs`, `mr` in `skip_at` and
`spec.cover.at`, `reuse_at`); record files; the evidence file;
`attestations.jsonl` (new fields); the agent reuse state under the git
directory (`gates/agent-reuse.json`); CI artifacts (`gates-record-*`,
`gates-attestation`).

**Testing**: `tests/run.sh` suites: test-policy, test-gate, test-attest,
test-parity, test-contract, test-doctor, test-manifest (doctor's CI
rules), test-project (projection), test-spec-gate, test-canary, and a new
test-evidence (input sets, hashes, records, evidence, list-gates, the
fetch helper, the reuse fingerprint and state). Every new test is
mutation-checked. The GitHub and GitLab
forms are checked by doctor in fixtures; their forge calls are stubbed.

**Target Platform**: macOS (bash 3.2) and Linux CI runners; GitHub and
GitLab pipelines (Jenkins template unchanged).

**Project Type**: Spec Kit extension (CLI runtime, CI templates, command
prose).

**Performance Goals**: a verdict with every record accepted spends only
hashing time per gate (one `git ls-files`, one `git hash-object`); git
runs compute no hash; agent runs compute none unless `reuse_at` names
`agent`, then one fingerprint per Stop (an index copy, `git add -A` into
it, `git write-tree`), and per-gate hashes only when the fingerprint
changed (User Story 7); a no-change Stop run on this repository drops from
about 110 s to a few seconds (SC-008); nothing measurable without the new
flags and keys.

**Constraints**: fail closed (anything unacceptable runs the gate); never
skip or cover at `ci`; `verify.sh` stays offline (Principle IV); evidence
hygiene (records and attestations hold hashes, never paths lists or
output); backward compatible output (FR-023).

**Scale/Scope**: up to tens of gates and thousands of files per project; 7
stories.

## Constitution Check

_GATE: Must pass before Phase 0 research. Re-check after Phase 1 design._

| Principle                         | Status                    | Notes                                                                                                                                                                                                                                                                                                                                                                                                                                                                                      |
| --------------------------------- | ------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| I. Fail Closed                    | Pass                      | A record or evidence that fails any rule is reported and the gate runs; an unreadable input file or an odd path empties the hash and the gate runs; a fetch failure means no evidence, never a skip. Agent reuse runs everything on any doubt (no state, a malformed one, a failed last run, a git error). `skip_at: ["mr"]` without `inputs` is refused at validation. Mixed versions fail closed: 0.7.x refuses the new keys and flags (exit 1).                                         |
| II. Provable Enforcement          | Pass                      | Every gate is attested in the verdict, accepted ones with `evidence`; skips and covers at `mr` carry the evidence's commit. Canaries `record` and `evidence` prove a mismatched record and a skip without evidence fail; `reuse` proves a planted failure after a passing agent run is not hidden; `covered` still proves ci never covers. Every reused gate and block is attested by name with the time of its pass. Doctor fails pipelines without a ci verdict or with a skippable one. |
| III. One Policy, Three Boundaries | Pass, with a wording note | See below.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                 |
| IV. Projection, Not Dependency    | Pass                      | `verify.sh` never reaches the network; the pipeline fetches records and evidence and passes files. `fetch-evidence.sh` is a projected copy, used by CI templates only. Without evidence every gate runs offline.                                                                                                                                                                                                                                                                           |
| V. The Spec Is a Boundary         | Pass                      | Accept blocks per story in tasks.md; Status flips to Complete last.                                                                                                                                                                                                                                                                                                                                                                                                                        |
| Portability floor                 | Pass                      | No associative arrays (records are read with jq into a JSON object keyed by gate); `git hash-object --stdin-paths` and `sort` with `LC_ALL=C`; no `timeout(1)`.                                                                                                                                                                                                                                                                                                                            |
| Evidence hygiene                  | Pass                      | Records and attestations hold hashes, versions, counts and results; the manifest of paths is hashed, never stored; the evidence artifact is the attestation line, already free of content.                                                                                                                                                                                                                                                                                                 |

**Principle III, in detail.** Decision 2 keeps Principle III unchanged, and
the design holds it as written:

- _CI runs the full policy._ At `ci` nothing is skipped or covered: the
  validator still refuses `ci` in `skip_at` and `spec.cover.at`,
  `gates_declared_skip` still returns "no skip" for `ci`, an `mr` entry has
  no effect at `ci` (FR-015), and parity at `ci` keeps failing on any skip
  or cover. A gate accepted from a record at `ci` is not a skip: it ran at
  CI, in the same pipeline, on content the verdict proves identical by
  recomputing the hash; the verdict runs every gate it cannot accept. The
  `covered` canary keeps proving a block covered at ci fails.
- _`mr` is a separate boundary, not a softer ci._ It is a pre-merge
  boundary, earlier than the default branch's ci run in the sense the
  principle gives earlier boundaries: it may run less only where the policy
  declares it (`skip_at` or `spec.cover.at` naming `mr`), and, stricter
  than agent and git, only where evidence from a passing ci verdict proves
  the result for identical inputs. Every gate or block it does not run is
  named in the summary, `--json` and the attestation, with the evidence.
- _No declaration removes anything from CI._ The default branch's push
  pipeline runs `--boundary ci`, and doctor requires that step whenever an
  `mr` step exists and accepts `mr` only under a pull or merge request
  rule (FR-020); a run at `mr` in a push pipeline uses no evidence
  (FR-016). What a merge request skipped therefore runs at ci after the
  merge.
- _Parity is verified._ Parity at `mr` fails on any skip or cover without
  evidence (FR-017), and its gate-set check treats an accepted record as
  run and a skip at `mr` as allowed only with evidence. Parity at every
  boundary but agent fails on a reused entry (FR-031).
- _Agent reuse is declared and named._ The agent boundary runs less only
  where `reuse_at` names `agent` (an absent key reuses nothing), and only
  when the fingerprint of a passing run is unchanged; every reused gate and
  block is named, with the time of its pass, in the summary, `--json` and
  the attestation (FR-027). `git`, `mr` and `ci` are refused in
  `reuse_at`, never read the state, and run everything (FR-025, FR-030).

The wording note: the principle's title and first sentence count three
boundaries (agent, git, CI). `mr` makes four. The substance above is
unchanged, so 008 makes no amendment; the maintainer decided a PATCH
amendment 1.1.0 → 1.1.1, "One Policy, Every Boundary", naming agent, git,
merge request and CI, which lands separately (#407, research R16).

Post-design re-check: unchanged, all pass.

## Project Structure

### Documentation (this feature)

```text
specs/008-evidence-based-verdicts/
├── plan.md
├── research.md              # R1-R17
├── data-model.md
├── quickstart.md
├── contracts/
│   ├── record.md            # record file, acceptance rules, evidence rules, hash manifest
│   ├── verify-cli.md        # flags, --list-gates JSON, GitLab child, report lines
│   ├── policy-evidence.md   # inputs, mr in skip_at and spec.cover.at, reuse_at, contract classes
│   ├── agent-reuse.md       # fingerprint, reuse state, reuse decision and report
│   └── ci-projection.md     # GitHub and GitLab fan-out and mr forms, fetch-evidence.sh, doctor table
├── checklists/requirements.md
└── tasks.md
```

### Source Code (repository root)

```text
extension/runtime/
├── verify.sh                # mr boundary, --list-gates, --only, --record, --records, --evidence;
│                            # record acceptance and mr skips in the gate loops; parity at mr;
│                            # commit, run and new fields in the attestation;
│                            # agent reuse (fingerprint, state, reused report); parity's reused rule
├── doctor.sh                # mr rule, fan-out forms, inputs that match nothing, evidence artifact
├── canary.sh                # canaries `record`, `evidence` and `reuse` (22nd to 24th)
├── fetch-evidence.sh        # NEW: CI-only helper (gh / curl), never called by verify.sh
├── policy.schema.json       # inputs; mr in skip_at and spec.cover.at; reuse_at (x-since, x-recommended)
├── policy-template.json     # reuse_at: ["agent"] seeded for new projects
├── project.sh               # project fetch-evidence.sh; gitignore .gates-records/, .gates-evidence/;
│                            # the new-settings notice prints x-recommended
└── lib/
    ├── evidence.sh          # NEW: input sets, content hash, record write/read, evidence judge
    ├── reuse.sh             # NEW: agent fingerprint, reuse state read/write, reuse decision
    ├── formatter-dispatch.sh# _gates_tool_files shared by the walk and the hash
    ├── policy.sh            # validator, gates_declared_skip with mr, inputs and reuse_at accessors
    ├── spec-gate.sh         # text_sha256 per block; cover at mr needs evidence
    ├── contract.sh          # inputs and reuse_at classes
    ├── attest.sh            # nothing structural (jq builds the entries in verify.sh)
    └── manifest.sh          # gates_ci_steps excludes --only/--list-gates; mr and fan-out rules

extension/ci/github/gates.yml, gates-fanout.yml (NEW), gates-mr fragments
extension/ci/gitlab/gates.gitlab-ci.yml, gates-fanout.gitlab-ci.yml (NEW), gates-base.yml (NEW)
extension/commands/speckit.gates.ci.md, speckit.gates.verify.md, speckit.gates.doctor.md,
speckit.gates.init.md (reuse_at in the seed), speckit.gates.upgrade.md (offer reuse_at)

specs/001-provable-enforcement-gate/contracts/attestation-record.schema.json

tests/                       # test-evidence (NEW), test-reuse (NEW), test-policy, test-gate,
                             # test-attest, test-parity, test-contract, test-doctor,
                             # test-spec-gate, test-canary, test-hooks, projection tests

docs/how-it-works.md, README.md, CHANGELOG.md
```

**Structure Decision**: one new library (`lib/evidence.sh`) holds the
hash and both acceptance rules, so records and `mr` evidence cannot drift
apart; one new CI-only helper keeps network calls out of `verify.sh`. Agent
reuse gets its own library (`lib/reuse.sh`) so whole-run reuse can ship
without `lib/evidence.sh`; per-gate reuse calls `gates_input_sha256` from
it.

## Story order and PR plan

1. **US1 (P1)**, PR 1: `lib/evidence.sh` (input sets, hashes, records,
   record acceptance), `inputs`, `--list-gates`, `--only`, `--record`,
   `--records`, attestation fields (`commit`, `run`, `input_sha256`,
   `evidence`), contract classes for `inputs`, canary `record`. Ships alone
   first: it changes nothing for a pipeline that does not use the flags.
2. **US2 (P1)**, PR 2: fan-out templates for GitHub and GitLab
   (`--gitlab-child`), `/speckit.gates.ci --fan-out`, doctor's fan-out and
   `--only` rules.
3. **US3 + US4 (P2)**, PR 3: the `mr` boundary, `--evidence`, `mr` in
   `skip_at` and `spec.cover.at`, `text_sha256`, parity at `mr`, doctor's
   `mr` rule, canary `evidence`. They ship together: the boundary alone
   saves nothing, and the skip must never ship without its parity rule and
   canary.
4. **US5 (P3)**, PR 4: `fetch-evidence.sh`, the `--mr` projection forms,
   doctor's evidence-artifact advice.
5. **US6 (P1)**, PR 5: `reuse_at` (schema, validator, template, contract
   classes, upgrade notice), `lib/reuse.sh`, whole-run reuse at the agent
   boundary, the `reused` result, parity's reused rule, canary `reuse`. It
   needs nothing from the Foundational phase or US1 to US5 (its tasks
   carry their own schema and validator changes), so it may ship first,
   before PR 1: it answers the most frequent downstream complaint (#408).
6. **US7 (P2)**, PR 6: per-gate reuse at the agent boundary; needs US1's
   content hash and US6.
7. **Polish**: docs, CHANGELOG (`### Added`, `### Upgrading`), quickstart
   walk, Status Complete.

## Complexity Tracking

| Item                                                    | Why needed                                                                 | Simpler alternative rejected because                                                                                                              |
| ------------------------------------------------------- | -------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------- |
| Principle III counts three boundaries; `mr` is a fourth | decision 2 names `mr` a boundary of its own so `ci` keeps every rule       | running merge requests as `ci` with skips would break "no declaration removes anything from CI"; the PATCH amendment lands separately (#407, R16) |
| Agent reuse state the agent can write                   | the Stop hook costs 30 to 110 s per turn even when nothing changed (#408)  | signing the state needs a secret the agent cannot read; a forged state only skips the agent's own check, and git and ci never read it (R14)       |
| GitLab verdict inside a child pipeline                  | the job token cannot list a child pipeline's jobs to fetch their artifacts | a parent-side verdict would need a project access token, which fork pipelines lack                                                                |
