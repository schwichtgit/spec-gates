# Tasks: Evidence-Based Verdicts

**Input**: Design documents from `/specs/008-evidence-based-verdicts/`

**Prerequisites**: [plan.md](plan.md), [spec.md](spec.md),
[research.md](research.md), [data-model.md](data-model.md),
[contracts/](contracts/), [quickstart.md](quickstart.md)

**Tests**: required (constitution Principle II); every new test is
mutation-checked against `main`. Each story ends with fenced `accept` blocks
the spec gate runs once this feature is Complete. Blocks that run a
fixture's `verify.sh` unset `GATES_SPEC_EXEC` (the recursion guard accept
blocks export) and, where evidence is involved, `GITHUB_ACTIONS` and
`GITLAB_CI` (so the push-pipeline guard of FR-016 does not apply to a
fixture). Every policy in a block gives each hook a `severity`. Exit codes:
0 green, 1 invalid policy, usage or internal error, 2 a gate failed.

**Organization**: by user story; US1 alone is PR 1, US2 PR 2, US3 and US4
together PR 3, US5 PR 4, US6 PR 5 (independent; it may ship first), US7
PR 6, polish last. Tasks T048 onward were appended for US6 and US7
(maintainer decision (e), 2026-12-09); T047 stays the last task.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: can run in parallel (different files, no dependency on an
  unfinished task)
- **[Story]**: US1 to US7
- Paths are repository-relative; the runtime is `extension/runtime/`

---

## Phase 1: Setup

- [ ] T001 Add `fx_commit <dir>` to `tests/lib/fixture.sh` (`git add -A` and a commit with a fixed message and date, so a fixture has a `HEAD`), and `fx_gate_counter <dir> <gate>` printing how many times a fixture gate whose command appends to `.git/<gate>-runs` ran; document both in the header comment
- [ ] T002 Create `tests/test-evidence.sh` (sourcing `tests/lib/assert.sh` or the helpers the other suites use) and register it in `tests/run.sh`

---

## Phase 2: Foundational

- [ ] T003 Extend `extension/runtime/policy.schema.json` per contracts/policy-evidence.md: project gate `inputs` (array, minItems 1, uniqueItems, items string minLength 1, pattern refusing a leading `/` and a `..` segment); `skip_at` and `spec.cover.at` item enums gain `mr`; update the descriptions (ci never; `mr` only with evidence; `skip_at` `mr` needs `inputs`)
- [ ] T004 Extend `gates_validate_policy` in `extension/runtime/lib/policy.sh` with the same rules, each naming its key path: `inputs` shape; `mr` accepted in `skip_at` and `spec.cover.at`; `ci` still refused naming Principle III; `skip_at` naming `mr` on a gate without `inputs` refused with "skip_at mr needs inputs: without a content hash no evidence can match"; add `inputs` to `gate_keys`
- [ ] T005 Add accessors to `extension/runtime/lib/policy.sh`: `gates_project_gate_inputs <name>` (compact JSON array or empty) and `gates_project_gate_entry <name>` (the gate's object, `jq -S -c`)
- [ ] T006 [P] Refactor `extension/runtime/lib/formatter-dispatch.sh` so the walk's file selection is one function, `_gates_tool_files <tool> <root>` (NUL-separated paths), used by `_gates_check_tool` and by the hash (research R2); the walk's behavior and output are unchanged
- [ ] T007 Create `extension/runtime/lib/evidence.sh` (bash 3.2): `gates_input_files <gate> <root>` (the input set per research R2 and R3, NUL-separated, including config files, lockfiles and the external-sources widening for shellcheck), `gates_input_sha256 <gate> <root>` (the manifest of contracts/record.md through one `git hash-object --stdin-paths`, `gates_sha256` of it; prints nothing and returns 1 for a non-recordable gate, an odd path or an unreadable file), `gates_gate_recordable <gate>` (0, or prints why on stdout and returns 1), `gates_run_commit <root>` and `gates_run_id` (research R10)
- [ ] T008 [P] Tests in `tests/test-policy.sh` (each T004 rule accepts the valid and refuses the invalid form naming the key; a policy without the new keys validates as before) and `tests/test-evidence.sh` (input sets for each walk tool include their config and lockfiles; a project gate's set is exactly its `inputs` matches, untracked files included, ignored ones left out; the hash changes when a listed file, the policy entry, the tool version or the runtime version changes and not when an unrelated file does; a path with a tab yields no hash; external sources widen shellcheck's set); mutation-check

**Checkpoint**: keys validate and hashes compute; no run behaves differently.

---

## Phase 3: User Story 1 - Accept a recorded pass for identical content (P1) #376

**Goal**: `--only` with `--record` writes a record; a verdict with
`--records` accepts same-content records, runs the rest, attests all.

**Independent Test**: quickstart sections 1 and 2.

- [ ] T009 [US1] Argument parsing in `extension/runtime/verify.sh` per contracts/verify-cli.md: `--only <gate>`, `--record <file>`, `--records <dir>`, `--list-gates`; every combination the table refuses exits 1 before any gate runs (and before the lock), with the `--json` refusal object; the usage text lists the new forms
- [ ] T010 [US1] `--only` in `extension/runtime/verify.sh`: after validation and the lock, run only the named gate through the existing dispatch (a walk tool through `run_gate` with formatter-dispatch, a task, custom or project gate through its own path); skip the contract, spec and parity sections; write no attestation line; exit with the gate's outcome; an unknown name or `contract`, `spec`, `parity` is refused (exit 1)
- [ ] T011 [US1] `--record` in `extension/runtime/verify.sh` and `lib/evidence.sh` (`gates_record_write`): refuse a non-recordable gate before it runs, naming why; after the gate, compute `input_sha256` and write the record of contracts/record.md (mkdir -p of its directory, temp file and `mv`), whatever the result; a write failure warns and keeps the gate's exit code
- [ ] T012 [US1] Attestation fields in `extension/runtime/verify.sh` (`att_gate` and the record builder): top-level `commit` and `run`; `input_sha256` on every recordable gate's entry at `ci` and `mr` (no hashing at git or without `--boundary`; at agent only when `reuse_at` names `agent`, for per-gate reuse, T057); optional `evidence` on an entry; extend `specs/001-provable-enforcement-gate/contracts/attestation-record.schema.json` with `commit`, `run`, `input_sha256`, `evidence` (both kinds) as optional properties
- [ ] T013 [US1] `--records <dir>` in `extension/runtime/verify.sh` and `lib/evidence.sh` (`gates_records_load <dir>` into one JSON object keyed by gate, `gates_record_accept <gate> <hash>` returning the accepted record or the reason, rules 1 to 8 of contracts/record.md): before running each recordable gate of the verdict, accept its record if it passes every rule and record the gate from it (result, tool fields and counts from `entry`, `duration_s: 0`, `evidence.kind: "record"`), with report detail `accepted from record (job run <run>, <n>s)`; otherwise print `record for <gate> not used: <reason>` and run the gate; a missing directory or no records is one notice; a record for a gate outside the gate set is named once
- [ ] T014 [US1] Parity in `extension/runtime/verify.sh`: an entry with `evidence.kind == "record"` counts as run in the gate-set check (`gates_declared_not_run`) and its `bin`, `version`, `pinned` take part in the pin comparison and `PIN_TOOLS`, as a run gate's do
- [ ] T015 [US1] In `gates_contract_deviations` (`extension/runtime/lib/contract.sh`): `inputs` added on a gate is weakened ("gate made reusable"), changed is changed, removed is strengthened (contracts/policy-evidence.md)
- [ ] T016 [US1] Add canary `record` to `extension/runtime/canary.sh` (research R14): a sandbox whose project gate declares `inputs`, records a pass, then a planted change to an input makes the gate fail; blocked when `verify.sh --boundary ci --records` exits 2 naming the input hash; accepted otherwise; add it to `CANARY_SET`, the header comment, and the counts in README.md and docs/how-it-works.md; a test in `tests/test-canary.sh` where the canary is accepted (stub `gates_record_accept` to accept any record, as the covered canary test stubs its decision)
- [ ] T017 [P] [US1] Tests: `tests/test-evidence.sh` (each acceptance rule rejects with its reason and the gate runs; two records for one gate both rejected; a fail record reruns the gate; an accepted record copies tool fields and counts; `--only` writes no attestation; `--record` on a gate without `inputs`, on `task-lint` and on `spec` refused), `tests/test-gate.sh` (argument refusals of T009 with `--json`), `tests/test-parity.sh` (an accepted record counts as run; its pins are compared), `tests/test-contract.sh` (one case per `inputs` row), `tests/test-attest.sh` (the new fields validate against the schema); a regression case in `tests/test-gate.sh` that a policy with no new keys, run without the new flags at agent, git and ci, prints the same report and exit code as on `main` apart from the new attestation fields (FR-023, SC-007); mutation-check

  ```accept
  # verifies: FR-005, FR-006, FR-007, FR-008
  set -eu
  . tests/lib/fixture.sh
  d="$(fx_gates_project '{"hooks":{"verify-quality":{"orchestrator":"none","severity":"error","gates":{"unit":{"command":"echo x >>.git/unit-runs; test -f src/a.txt","inputs":["src/**"]}}}},"spec":{"enabled":false}}')"
  trap 'fx_cleanup "$d"' EXIT
  mkdir -p "$d/src" "$d/.git/rec"
  echo a >"$d/src/a.txt"
  fx_commit "$d"
  v="$d/.specify/gates/verify.sh"
  CLAUDE_PROJECT_DIR="$d" env -u GATES_SPEC_EXEC bash "$v" --boundary ci --only unit --record "$d/.git/rec/unit.json" >/dev/null 2>&1
  test ! -e "$d/.specify/gates/attestations.jsonl"
  jq -e '.kind == "gates-record" and .gate == "unit" and .result == "pass" and (.input_sha256 | length) == 64' "$d/.git/rec/unit.json" >/dev/null
  CLAUDE_PROJECT_DIR="$d" env -u GATES_SPEC_EXEC bash "$v" --boundary ci --records "$d/.git/rec" >/dev/null 2>&1
  test "$(wc -l <"$d/.git/unit-runs")" -eq 1
  tail -n 1 "$d/.specify/gates/attestations.jsonl" | jq -e '.gates[] | select(.name == "unit") | .result == "pass" and .evidence.kind == "record"' >/dev/null
  echo b >"$d/src/a.txt"
  out="$(CLAUDE_PROJECT_DIR="$d" env -u GATES_SPEC_EXEC bash "$v" --boundary ci --records "$d/.git/rec" 2>&1)"
  grep -q 'record for unit not used: input hash differs' <<<"$out"
  test "$(wc -l <"$d/.git/unit-runs")" -eq 2
  ```

  ```accept
  # verifies: FR-003, FR-005
  set -eu
  . tests/lib/fixture.sh
  d="$(fx_gates_project '{"hooks":{"verify-quality":{"orchestrator":"none","severity":"error","gates":{"e2e":{"command":"echo x >>.git/e2e-runs"}}}},"spec":{"enabled":false}}')"
  trap 'fx_cleanup "$d"' EXIT
  fx_commit "$d"
  rc=0; out="$(CLAUDE_PROJECT_DIR="$d" env -u GATES_SPEC_EXEC bash "$d/.specify/gates/verify.sh" --boundary ci --only e2e --record "$d/.git/e2e.json" 2>&1)" || rc=$?
  test "$rc" -eq 1
  grep -q 'inputs' <<<"$out"
  test ! -e "$d/.git/e2e-runs"
  ```

  ```accept
  # verifies: FR-022, SC-002
  set -eu
  bash extension/runtime/canary.sh --only record
  ```

**Checkpoint**: PR 1 (US1). Nothing changes for a pipeline that does not
pass the new flags.

---

## Phase 4: User Story 2 - Fan out in CI from the gate list (P1) #376

**Goal**: the gate list for pipelines, the GitHub and GitLab fan-out
templates, and doctor's rules for them.

**Independent Test**: quickstart section 3.

- [ ] T018 [US2] `--list-gates` in `extension/runtime/verify.sh`: no lock, no gate, no attestation; text mode one name per line; `--json` the object of contracts/verify-cli.md (`v`, `policy_sha256`, `gates[]` with `name`, `kind`, `recordable`, `why`, `skip_at_mr`; `verdict_only`), in run order, from the same policy reading the run uses
- [ ] T019 [US2] `--list-gates --gitlab-child <base-file> [--mr]` in `extension/runtime/verify.sh` (or a function in `lib/evidence.sh` it calls): print the child pipeline of contracts/verify-cli.md; gate names are already job-name safe (`^[a-z0-9][a-z0-9_-]{0,39}$`); every child job carries `rules: [{if: '$CI_PIPELINE_SOURCE == "parent_pipeline"'}]`; with `--mr`, when `CI_MERGE_REQUEST_ID` is set, `gates-verdict` first runs `fetch-evidence.sh gitlab` and then `--boundary mr --evidence`, and otherwise runs `--boundary ci` and keeps `.gates-evidence/attestation.json` as an artifact (`when: on_success`, 30 days)
- [ ] T020 [P] [US2] Add `extension/ci/github/gates-fanout.yml` (the `gates-plan`, `gates-run` and `gates` jobs of contracts/ci-projection.md, keeping the serial template's hardening, tooling and pr step) and `extension/ci/gitlab/gates-fanout.gitlab-ci.yml` plus `extension/ci/gitlab/gates-base.yml` (`.gates-base`); the serial templates stay as they are
- [ ] T021 [US2] `/speckit.gates.ci` (`extension/commands/speckit.gates.ci.md`) gains `--fan-out` for github and gitlab (projects the fan-out files; on GitLab also `.gitlab/gates-base.yml`); jenkins refuses it with a sentence; `extension/runtime/project.sh` adds `.gates-records/` to the projected `.gitignore` lines
- [ ] T022 [US2] Doctor's CI rules in `extension/runtime/lib/manifest.sh`: the gates step regex in `gates_ci_steps` never matches a `verify.sh` call carrying `--only` or `--list-gates`; `gates_ci_unproven` accepts the GitLab fan-out form (a job running `verify.sh --list-gates --gitlab-child` and a trigger job including its artifact with `strategy: depend`, neither dropped by `_gates_ci_yaml_drop`) and names the trigger without `strategy: depend`; a new `gates_ci_verdict_skippable <root>` prints `<file>\t<why>` for a GitHub job that runs the gates step with `needs:` and whose `if:` lacks `!cancelled()` or `always()`, which `extension/runtime/doctor.sh` reports as `[fail]`
- [ ] T023 [P] [US2] Tests: `tests/test-gate.sh` (`--list-gates` text and JSON for a walk, project, task and custom policy; it writes no attestation and takes no lock), `tests/test-evidence.sh` (the GitLab child for zero, one and two recordable gates parses as YAML where `python3 -c 'import yaml'` is available, else by structure; `--mr` honors `CI_PIPELINE_SOURCE`), `tests/test-manifest.sh` and `tests/test-doctor.sh` (both fan-out templates projected into fixtures are proven; a pipeline of only `--only` steps is not; the GitHub verdict without `!cancelled()` fails; the GitLab trigger without `strategy: depend` fails); mutation-check

  ```accept
  # verifies: FR-004, FR-009
  set -eu
  . tests/lib/fixture.sh
  d="$(fx_gates_project '{"hooks":{"verify-quality":{"orchestrator":"none","severity":"error","gates":{"unit":{"command":"true","inputs":["src/**"]},"e2e":{"command":"true"}}}},"spec":{"severity":"error"}}')"
  trap 'fx_cleanup "$d"' EXIT
  out="$(CLAUDE_PROJECT_DIR="$d" bash "$d/.specify/gates/verify.sh" --list-gates --json)"
  jq -e '[.gates[] | select(.recordable) | .name] == ["unit"]' <<<"$out" >/dev/null
  jq -e '(.gates[] | select(.name == "e2e") | .recordable) == false' <<<"$out" >/dev/null
  jq -e '.verdict_only | index("spec") != null' <<<"$out" >/dev/null
  test ! -e "$d/.specify/gates/attestations.jsonl"
  ```

  ```accept
  # verifies: FR-020, SC-006
  set -eu
  . tests/lib/fixture.sh
  d="$(fx_gates_project '{"hooks":{"verify-quality":{"orchestrator":"none","severity":"error"}}}')"
  trap 'fx_cleanup "$d"' EXIT
  mkdir -p "$d/.github/workflows"
  cp extension/ci/github/gates-fanout.yml "$d/.github/workflows/gates.yml"
  ( export CLAUDE_PROJECT_DIR="$d"; source "$d/.specify/gates/lib/manifest.sh" && gates_ci_files "$d" >/dev/null )
  test -z "$(export CLAUDE_PROJECT_DIR="$d"; source "$d/.specify/gates/lib/manifest.sh" && gates_ci_verdict_skippable "$d")"
  grep -v 'cancelled()' extension/ci/github/gates-fanout.yml >"$d/.github/workflows/gates.yml"
  test -n "$(export CLAUDE_PROJECT_DIR="$d"; source "$d/.specify/gates/lib/manifest.sh" && gates_ci_verdict_skippable "$d")"
  ```

**Checkpoint**: PR 2 (US2).

---

## Phase 5: User Story 3 - A merge-request boundary that runs the CI set (P2) #375

**Goal**: `--boundary mr` runs the ci set under every ci rule; attestations
record it; doctor places it.

**Independent Test**: quickstart section 4.

- [ ] T024 [US3] In `extension/runtime/verify.sh`, accept `--boundary mr` and apply every ci rule of research R7: the `GATES_POLICY_FILE` ignore case, `MISSING_TOOL_FAILS`, the walk's `OUTER_BOUNDARY` rule, the lock (wait, not skip), `gates_output_keep`'s secret scan and the report's output log, the attestation boundary whitelist; update the usage text, the boundary error message and the header comment
- [ ] T025 [US3] The push-pipeline guard (FR-016) in `extension/runtime/verify.sh`: at `mr`, when `GITHUB_ACTIONS=true` and `GITHUB_EVENT_NAME` is neither `pull_request` nor `pull_request_target`, or `GITLAB_CI=true` and `CI_MERGE_REQUEST_ID` is empty (a child of a merge request pipeline has `CI_PIPELINE_SOURCE=parent_pipeline` but keeps the parent's `CI_MERGE_REQUEST_*` variables, research R7), use no evidence and warn once (`gates: --boundary mr outside a pull or merge request pipeline: no evidence is used, every gate runs`)
- [ ] T026 [US3] Attestation schema (`specs/001-provable-enforcement-gate/contracts/attestation-record.schema.json`): `boundary` and both `declared_skip` enums gain `mr`; doctor's attestation readers in `extension/runtime/doctor.sh` accept `mr` records (the no-op signature check treats them like ci)
- [ ] T027 [US3] Doctor's `mr` rule in `extension/runtime/lib/manifest.sh` and `extension/runtime/doctor.sh` (research R13): `gates_ci_mr_misplaced <root>` prints `<file>\t<why>` for a `verify.sh --boundary mr` step not limited to pull or merge requests (GitHub: no `github.event_name == 'pull_request'` condition on the step or job and a workflow with another trigger; GitLab: a job whose running rules do not all test `$CI_PIPELINE_SOURCE == "merge_request_event"`), reported `[fail]`; an `mr` step never proves the gates step, so a pipeline with only `mr` steps keeps failing as "no ci verdict"; `gates_verify_unbounded`'s advice names `agent|git|mr|ci`
- [ ] T028 [P] [US3] Tests: `tests/test-gate.sh` (`mr` and `ci` run the same gates with the same exit codes; `GATES_POLICY_FILE` ignored at `mr`; a missing walk tool fails at `mr`; the lock waits at `mr`; failed output is scanned at `mr`), `tests/test-attest.sh` (boundary `mr` recorded and schema-valid), `tests/test-manifest.sh` and `tests/test-doctor.sh` (an `mr` step under a pull request condition next to a ci step is accepted; an unconditioned `mr` step fails; only `mr` and no ci fails; the GitLab job forms likewise); mutation-check

  ```accept
  # verifies: FR-010
  set -eu
  . tests/lib/fixture.sh
  d="$(fx_gates_project '{"hooks":{"verify-quality":{"orchestrator":"none","severity":"error","gates":{"unit":{"command":"false"}}}},"spec":{"enabled":false}}')"
  trap 'fx_cleanup "$d"' EXIT
  fx_commit "$d"
  printf '{"hooks":{}}\n' >"$d/.git/other-policy.json"
  rc=0; GATES_POLICY_FILE="$d/.git/other-policy.json" CLAUDE_PROJECT_DIR="$d" env -u GATES_SPEC_EXEC -u GITHUB_ACTIONS -u GITLAB_CI bash "$d/.specify/gates/verify.sh" --boundary mr >/dev/null 2>&1 || rc=$?
  test "$rc" -eq 2
  tail -n 1 "$d/.specify/gates/attestations.jsonl" | jq -e '.boundary == "mr"' >/dev/null
  ```

  ```accept
  # verifies: FR-016
  set -eu
  . tests/lib/fixture.sh
  d="$(fx_gates_project '{"hooks":{"verify-quality":{"orchestrator":"none","severity":"error"}},"spec":{"enabled":false}}')"
  trap 'fx_cleanup "$d"' EXIT
  fx_commit "$d"
  out="$(GITHUB_ACTIONS=true GITHUB_EVENT_NAME=push CLAUDE_PROJECT_DIR="$d" env -u GATES_SPEC_EXEC bash "$d/.specify/gates/verify.sh" --boundary mr 2>&1)"
  grep -q 'outside a pull or merge request pipeline' <<<"$out"
  ```

---

## Phase 6: User Story 4 - Skip at mr only on the default branch's evidence (P2) #375

**Goal**: `mr` in `skip_at` and `spec.cover.at` takes effect only with
usable evidence and a matching content hash; parity proves it; canary
`evidence`.

**Independent Test**: quickstart section 5.

- [ ] T029 [US4] `--evidence <file>` in `extension/runtime/verify.sh` and `lib/evidence.sh` (`gates_evidence_load <file> <root>`: rules 1 to 5 of contracts/record.md's evidence table (no ancestry rule: `commit` must be present and is reported, never compared, research R8); sets the usable evidence or the one reason, printed once in the report and carried in `--json` in the top-level `notes` array of contracts/verify-cli.md); a missing file is a notice, not a refusal
- [ ] T030 [US4] `gates_declared_skip` in `extension/runtime/lib/policy.sh` accepts `mr` only through a new caller-supplied check: at `mr` it returns "skip" only when the item's declaration names `mr` and `gates_evidence_gate_passed <gate> <hash>` (`lib/evidence.sh`) holds; the reason reads `skipped by declaration at mr (evidence <short commit>)`; `ci` and `none` still never skip; update its comment block
- [ ] T031 [US4] Project gates at `mr` in `extension/runtime/verify.sh`: a gate whose `skip_at` names `mr` is skipped with `declared_skip: "mr"` and `evidence: {kind: "default-branch", commit, ts}` when T030 says so; otherwise it runs (after the record check of T013), with `no evidence for <gate>: <why>` in the report
- [ ] T032 [US4] Blocks at `mr` in `extension/runtime/lib/spec-gate.sh`: add `text_sha256` (SHA-256 of the block file) to every block entry; at `mr`, ask the covering script only when `spec.cover.at` names `mr`, and mark a vouched block covered only when `gates_evidence_block_passed <feature> <task> <ordinal> <text_sha256>` holds, with `declared_skip: "mr"` and the evidence object; otherwise the block runs; at `ci` nothing changes (`gates_spec_covered_at_ci` untouched)
- [ ] T033 [US4] Parity at `mr` in `extension/runtime/verify.sh` (research R9): fail naming each gate entry with `declared_skip: "mr"` and each covered block without an `evidence` object; `gates_declared_not_run` allows a gate absent at `mr` only when its entry is skipped with evidence; ci rules unchanged
- [ ] T034 [US4] Attestation schema: block entries gain `text_sha256` and `evidence` (`specs/001-provable-enforcement-gate/contracts/attestation-record.schema.json`); `extension/runtime/lib/contract.sh` needs no change for `mr` (the gained-boundary rule covers it): add the test rows only
- [ ] T035 [US4] Add canary `evidence` to `extension/runtime/canary.sh` (research R14): a sandbox with a failing project gate declaring `inputs` and `skip_at: ["mr"]`; blocked when `verify.sh --boundary mr` exits 2 both with no evidence and with evidence whose entry for the gate has another `input_sha256`, and `--boundary ci` (without `--evidence`, which ci refuses with exit 1) also exits 2; update `CANARY_SET`, the header, README.md and docs/how-it-works.md counts; a test in `tests/test-canary.sh` where the canary is accepted (stub `gates_evidence_gate_passed` to always hold)
- [ ] T036 [P] [US4] Tests: `tests/test-evidence.sh` (each evidence rule refuses with its reason and every declared item runs; evidence whose commit is not an ancestor of `HEAD` (a merge request behind the default branch) is used when the hashes match, and no `git merge-base` call is made; an evidence-based skip and cover are attested with the evidence; a changed input runs the gate; a changed block text runs the block), `tests/test-spec-gate.sh` (`mr` covering needs evidence; ci never covers), `tests/test-parity.sh` (a skip or cover at `mr` without evidence fails parity through the seam), `tests/test-policy.sh` (`skip_at` `mr` without `inputs` refused), `tests/test-contract.sh` (`mr` gained is weakened); mutation-check

  ```accept
  # verifies: FR-012, FR-013, FR-015, SC-004
  set -eu
  . tests/lib/fixture.sh
  d="$(fx_gates_project '{"hooks":{"verify-quality":{"orchestrator":"none","severity":"error","gates":{"unit":{"command":"echo x >>.git/unit-runs; test ! -f .git/fail-unit","inputs":["src/**"],"skip_at":["mr"]}}}},"spec":{"enabled":false}}')"
  trap 'fx_cleanup "$d"' EXIT
  mkdir -p "$d/src"
  echo a >"$d/src/a.txt"
  fx_commit "$d"
  v="$d/.specify/gates/verify.sh"
  run() { CLAUDE_PROJECT_DIR="$d" env -u GATES_SPEC_EXEC -u GITHUB_ACTIONS -u GITLAB_CI bash "$v" "$@" >/dev/null 2>&1; }
  run --boundary ci
  tail -n 1 "$d/.specify/gates/attestations.jsonl" >"$d/.git/evidence.json"
  echo doc >"$d/README.md"
  fx_commit "$d"
  touch "$d/.git/fail-unit"
  run --boundary mr --evidence "$d/.git/evidence.json"
  tail -n 1 "$d/.specify/gates/attestations.jsonl" | jq -e '.gates[] | select(.name == "unit") | .declared_skip == "mr" and .evidence.kind == "default-branch"' >/dev/null
  rc=0; run --boundary mr || rc=$?
  test "$rc" -eq 2
  rc=0; run --boundary ci --evidence "$d/.git/evidence.json" || rc=$?
  test "$rc" -eq 1
  rc=0; run --boundary ci || rc=$?
  test "$rc" -eq 2
  echo b >"$d/src/a.txt"
  rc=0; run --boundary mr --evidence "$d/.git/evidence.json" || rc=$?
  test "$rc" -eq 2
  ```

  ```accept
  # verifies: FR-011
  set -eu
  . tests/lib/fixture.sh
  d="$(fx_gates_project '{"hooks":{"verify-quality":{"orchestrator":"none","severity":"error","gates":{"unit":{"command":"true","skip_at":["mr"]}}}}}')"
  trap 'fx_cleanup "$d"' EXIT
  rc=0; out="$(CLAUDE_PROJECT_DIR="$d" bash "$d/.specify/gates/verify.sh" --boundary git 2>&1)" || rc=$?
  test "$rc" -eq 1
  grep -q 'skip_at mr needs inputs' <<<"$out"
  ```

  ```accept
  # verifies: FR-022, FR-017
  set -eu
  bash extension/runtime/canary.sh --only evidence
  bash extension/runtime/canary.sh --only covered
  ```

**Checkpoint**: PR 3 (US3, US4).

---

## Phase 7: User Story 5 - Publish and fetch the evidence in CI (P3) #375

**Goal**: the `mr` projection forms and the fetch helper.

**Independent Test**: quickstart section 6.

- [ ] T037 [US5] Create `extension/runtime/fetch-evidence.sh` (bash 3.2, CI only) per contracts/ci-projection.md: `github` (`gh run list` for this workflow file, the default branch, `push`, `success`, limit 1; `gh run download --name gates-attestation`) and `gitlab` (`curl --fail --header "JOB-TOKEN: $CI_JOB_TOKEN"` on the by-ref raw artifact endpoint, job name from `GATES_EVIDENCE_JOB`, default `gates`; the fan-out form's child sets it to `gates-verdict`, the job that keeps the artifact; the by-ref endpoint searches child pipelines); writes `<out-file>` only on success, otherwise prints `gates: no default-branch evidence: <why>`; always exits 0; never runs a gate; `extension/runtime/project.sh` projects it and adds `.gates-evidence/` to the projected `.gitignore` lines
- [ ] T038 [US5] The `--mr` forms: GitHub steps of contracts/ci-projection.md (fetch, `--boundary mr` under `github.event_name == 'pull_request'`, `--boundary ci` otherwise, keep the attestation on default-branch pushes; `permissions: actions: read`), GitLab jobs `gates` (default branch, `--boundary ci`, keeps the artifact) and `gates-mr` (merge requests, fetch then `--boundary mr`), in new template files `extension/ci/github/gates-mr.yml` and `extension/ci/gitlab/gates-mr.gitlab-ci.yml`, and combined with `--fan-out` (the verdict job or `gates-verdict` gets the same split); `/speckit.gates.ci` gains `--mr` (`extension/commands/speckit.gates.ci.md`)
- [ ] T039 [US5] Doctor in `extension/runtime/doctor.sh`: `[rec]` when a pipeline has an `mr` step but its ci job keeps no `gates-attestation` (GitHub) or `.gates-evidence/attestation.json` artifact (GitLab), "pull requests will never find evidence; every gate runs"
- [ ] T040 [P] [US5] Tests: `tests/test-evidence.sh` (`fetch-evidence.sh` with stub `gh` and `curl` on `PATH`: success writes the file; each failure prints its reason, writes nothing, exits 0), `tests/test-manifest.sh` and `tests/test-doctor.sh` (both `--mr` templates, alone and with `--fan-out`, are proven and place `mr` correctly; the evidence-artifact advice), `tests/test-project.sh` (the helper is projected and executable; the `.gitignore` lines); mutation-check

  ```accept
  # verifies: FR-019
  set -eu
  s="$(mktemp -d)"
  trap 'rm -rf "$s"' EXIT
  printf '#!/bin/sh\nexit 1\n' >"$s/gh"
  chmod +x "$s/gh"
  out="$(PATH="$s:$PATH" GH_TOKEN=x GITHUB_REPOSITORY=o/r GITHUB_WORKFLOW_REF=o/r/.github/workflows/gates.yml@refs/heads/x bash extension/runtime/fetch-evidence.sh github "$s/att.json" 2>&1)"
  grep -q 'no default-branch evidence' <<<"$out"
  test ! -e "$s/att.json"
  ```

  ```accept
  # verifies: FR-020
  set -eu
  . tests/lib/fixture.sh
  d="$(fx_gates_project '{"hooks":{"verify-quality":{"orchestrator":"none","severity":"error"}}}')"
  trap 'fx_cleanup "$d"' EXIT
  mkdir -p "$d/.github/workflows"
  cp extension/ci/github/gates-mr.yml "$d/.github/workflows/gates.yml"
  test -z "$(export CLAUDE_PROJECT_DIR="$d"; source "$d/.specify/gates/lib/manifest.sh" && gates_ci_mr_misplaced "$d")"
  sed "s/github.event_name == 'pull_request'/true/" extension/ci/github/gates-mr.yml >"$d/.github/workflows/gates.yml"
  test -n "$(export CLAUDE_PROJECT_DIR="$d"; source "$d/.specify/gates/lib/manifest.sh" && gates_ci_mr_misplaced "$d")"
  ```

**Checkpoint**: PR 4 (US5).

---

## Phase 8: User Story 6 - Reuse a passing agent run when nothing changed (P1) #408

**Goal**: with `reuse_at: ["agent"]`, a Stop run whose fingerprint equals
the last passing agent run's runs nothing and names everything as
reused; any change, doubt or failure runs everything; git, mr and ci
never reuse.

**Independent Test**: quickstart section 7 (without the Story 7 item).
Needs no task of Phases 2 to 7: it may ship first.

- [ ] T048 [US6] Extend `extension/runtime/policy.schema.json` per contracts/policy-evidence.md: `reuse_at` on the hook definition (array, uniqueItems, items enum `["agent"]`), `x-since: "0.8.0"`, `x-recommended: ["agent"]`, no `default`; the description says absent means no reuse, names what the fingerprint cannot see and that git and ci never read the state
- [ ] T049 [US6] Extend `gates_validate_policy` in `extension/runtime/lib/policy.sh`: `reuse_at` only on `verify-quality`; each refused value with its reason from contracts/policy-evidence.md (`ci` naming Principle III); add `reuse_at` to the hook keys; accessor `gates_reuse_at_agent` (0 when `verify-quality.reuse_at` names `agent`)
- [ ] T050 [US6] Seeding (research R17): `extension/runtime/policy-template.json` declares `"reuse_at": ["agent"]` on `verify-quality` (so `/speckit.gates.init` seeds it; check `lib/policy-infer.sh` keeps it); `extension/runtime/project.sh`'s new-settings notice prints `x-recommended` when present (`reuse_at (since 0.8.0, default none, recommended ["agent"])`); `extension/commands/speckit.gates.init.md` presents the key and `extension/commands/speckit.gates.upgrade.md` offers it as the user's reviewed protected-file change, never writing the policy
- [ ] T051 [US6] In `gates_contract_deviations` (`extension/runtime/lib/contract.sh`): `reuse_at` gaining `agent` is weakened ("agent run made reusable"), losing it or removing the key is strengthened
- [ ] T052 [US6] Create `extension/runtime/lib/reuse.sh` (bash 3.2) per contracts/agent-reuse.md: `gates_reuse_fingerprint <root>` (copy the real index to a temporary file, `GIT_INDEX_FILE` set to it for `git add -A` and `git write-tree`, remove it on every path; the manifest of contracts/agent-reuse.md through `gates_sha256`; prints nothing and returns 1 on any git error, an unmerged index included), `gates_reuse_state_path <root>` (`git rev-parse --git-path gates/agent-reuse.json`), `gates_reuse_state_read <path> <fingerprint>` (prints the state when valid and equal, else the reason on stderr and returns 1), `gates_reuse_state_write <path> <json>` (mkdir -p, temp file and `mv`), `gates_reuse_state_clear <path>`
- [ ] T053 [US6] Whole-run reuse in `extension/runtime/verify.sh`: at `--boundary agent` with `gates_reuse_at_agent`, compute the fingerprint before the lock and any gate; a valid equal state reports every stored gate and block as reused, one line each (an item the stored run skipped or covered keeps that status and reason; `[reused] <gate> -- passed at <ts>, nothing changed since`, `--json` status `reused`, attestation entries `result: "reused"` with `reused: {ts, result}` and top-level `reuse: {fingerprint, ts}`) and exits 0 without running the contract, spec, parity or any other gate; otherwise one `reuse: <why>` note and everything runs; after a run that ran its full gate set and exited 0, write the state with the fingerprint taken before the gates; exit 2 or 3 clears it; lock-deferred, `--dry-run`, `--accept`, `--only`, `--walk` and reused runs write nothing; `git`, `mr`, `ci` and runs without `--boundary` never call `lib/reuse.sh`
- [ ] T054 [US6] Attestation and parity: `specs/001-provable-enforcement-gate/contracts/attestation-record.schema.json` gains `reused` in the gate and block `result` enums, the `reused` object and the top-level `reuse` object; parity in `extension/runtime/verify.sh` fails at any boundary but `agent` on a `reused` entry, naming it (FR-031); doctor's attestation readers in `extension/runtime/doctor.sh` (the no-op signature check) skip reused entries instead of reading them as fresh passes
- [ ] T055 [US6] Add canary `reuse` to `extension/runtime/canary.sh` (research R14): a sandbox with `reuse_at: ["agent"]` and a passing project gate; an agent run passes and writes the state, then a planted change to a tracked file makes the gate fail; blocked when the next `verify.sh --boundary agent` exits 2; accepted otherwise; add it to `CANARY_SET`, the header comment, and the counts in README.md and docs/how-it-works.md; a test in `tests/test-canary.sh` where the canary is accepted (stub `gates_reuse_fingerprint` to print a constant, so every run looks unchanged)
- [ ] T056 [P] [US6] Tests: a new `tests/test-reuse.sh` registered in `tests/run.sh` (the fingerprint changes on a tracked edit, an untracked file, a mode change, the policy, the runtime version and a tool version, and not on an ignored file or a file under `.git`; the user's index and `git status` are unchanged after a run; an unmerged index yields no fingerprint; each reuse decision row of contracts/agent-reuse.md with its note; the state is written only after a full passing run, cleared by exit 2 and 3, not written by `--dry-run`, `--accept` or a lock-deferred run; separate worktrees keep separate states; git, mr and ci ignore a valid state), `tests/test-policy.sh` (each `reuse_at` refusal naming its reason; `reuse_at` on another hook refused), `tests/test-contract.sh` (the two `reuse_at` rows), `tests/test-parity.sh` (a reused entry at git or ci fails parity), `tests/test-attest.sh` (reused entries validate), `tests/test-hooks.sh` (two Stop hook runs with no change in between: the second runs no gate), `tests/test-project.sh` (the template seeds `reuse_at`; an upgrade from 0.7.x names it with the recommended value and leaves `policy.json` byte-identical); measure SC-008 on this repository (Stop run with no change, before and after) and record the numbers in the PR; mutation-check

  ```accept
  # verifies: FR-026, FR-027, FR-028, FR-029, SC-009
  set -eu
  . tests/lib/fixture.sh
  d="$(fx_gates_project '{"hooks":{"verify-quality":{"orchestrator":"none","severity":"error","reuse_at":["agent"],"gates":{"unit":{"command":"echo x >>.git/unit-runs; test ! -f src/fail"}}}},"spec":{"enabled":false}}')"
  trap 'fx_cleanup "$d"' EXIT
  mkdir -p "$d/src"
  echo a >"$d/src/a.txt"
  printf 'attestations.jsonl\n.lock/\noutput/\n' >"$d/.specify/gates/.gitignore"
  fx_commit "$d"
  run() { CLAUDE_PROJECT_DIR="$d" env -u GATES_SPEC_EXEC -u GATES_POLICY_FILE bash "$d/.specify/gates/verify.sh" --boundary agent 2>&1; }
  run >/dev/null
  test "$(wc -l <"$d/.git/unit-runs")" -eq 1
  out="$(run)"
  test "$(wc -l <"$d/.git/unit-runs")" -eq 1
  grep -q '\[reused\] unit' <<<"$out"
  tail -n 1 "$d/.specify/gates/attestations.jsonl" | jq -e '.gates[] | select(.name == "unit") | .result == "reused" and (.reused.ts | length) > 0' >/dev/null
  test -z "$(git -C "$d" diff --cached --name-only)"
  touch "$d/src/fail"
  rc=0; run >/dev/null || rc=$?
  test "$rc" -eq 2
  test "$(wc -l <"$d/.git/unit-runs")" -eq 2
  ```

  ```accept
  # verifies: FR-030, SC-010
  set -eu
  . tests/lib/fixture.sh
  d="$(fx_gates_project '{"hooks":{"verify-quality":{"orchestrator":"none","severity":"error","reuse_at":["agent"],"gates":{"unit":{"command":"echo x >>.git/unit-runs"}}}},"spec":{"enabled":false}}')"
  trap 'fx_cleanup "$d"' EXIT
  printf 'attestations.jsonl\n.lock/\noutput/\n' >"$d/.specify/gates/.gitignore"
  fx_commit "$d"
  v="$d/.specify/gates/verify.sh"
  CLAUDE_PROJECT_DIR="$d" env -u GATES_SPEC_EXEC -u GATES_POLICY_FILE bash "$v" --boundary agent >/dev/null 2>&1
  CLAUDE_PROJECT_DIR="$d" env -u GATES_SPEC_EXEC bash "$v" --boundary git >/dev/null 2>&1
  CLAUDE_PROJECT_DIR="$d" env -u GATES_SPEC_EXEC -u GITHUB_ACTIONS -u GITLAB_CI bash "$v" --boundary ci >/dev/null 2>&1
  test "$(wc -l <"$d/.git/unit-runs")" -eq 3
  ```

  ```accept
  # verifies: FR-025
  set -eu
  . tests/lib/fixture.sh
  d="$(fx_gates_project '{"hooks":{"verify-quality":{"orchestrator":"none","severity":"error","reuse_at":["ci"]}}}')"
  trap 'fx_cleanup "$d"' EXIT
  rc=0; out="$(CLAUDE_PROJECT_DIR="$d" bash "$d/.specify/gates/verify.sh" --boundary git 2>&1)" || rc=$?
  test "$rc" -eq 1
  grep -q 'Principle III' <<<"$out"
  ```

  ```accept
  # verifies: FR-034, SC-009
  set -eu
  bash extension/runtime/canary.sh --only reuse
  ```

**Checkpoint**: PR 5 (US6). Without `reuse_at` nothing changes; git and
ci never reuse.

---

## Phase 9: User Story 7 - Reuse unchanged gates at the agent boundary (P2) #408

**Goal**: with a changed fingerprint, recordable gates whose content hash
is unchanged since the last passing agent run are reused; accept blocks
are never reused one by one.

**Independent Test**: quickstart section 7, the Story 7 item.

- [ ] T057 [US7] Store per-gate hashes: at `--boundary agent` with `gates_reuse_at_agent`, compute `gates_input_sha256` (T007) for each recordable gate and keep it in the state's `gates[]` entries (T053); this amends T012's "no hashing at agent" for this case only
- [ ] T058 [US7] Per-gate reuse in `extension/runtime/verify.sh` and `lib/reuse.sh`: when the fingerprint differs and the state is otherwise valid, a recordable gate whose hash equals the stored one and whose stored result is pass or warn is reported as reused with its stored `ts` (`[reused] <gate> -- passed at <ts>, inputs unchanged`); every other gate, the contract, spec and parity gates and every accept block run; a passing run writes a new state in which a reused gate keeps its original `ts`
- [ ] T059 [P] [US7] Tests: `tests/test-reuse.sh` (two gates with disjoint `inputs`: an edit to one reruns only it; an edit to a walk tool's config reruns that tool; a project gate without `inputs`, a task gate and the spec gate always rerun; every accept block reruns when the fingerprint changed; a stored `fail` is never reused); mutation-check

  ```accept
  # verifies: FR-032, SC-011
  set -eu
  . tests/lib/fixture.sh
  d="$(fx_gates_project '{"hooks":{"verify-quality":{"orchestrator":"none","severity":"error","reuse_at":["agent"],"gates":{"unit":{"command":"echo x >>.git/unit-runs","inputs":["src/**"]},"docs":{"command":"echo x >>.git/docs-runs","inputs":["docs/**"]}}}},"spec":{"enabled":false}}')"
  trap 'fx_cleanup "$d"' EXIT
  mkdir -p "$d/src" "$d/docs"
  echo a >"$d/src/a.txt"
  echo a >"$d/docs/a.md"
  printf 'attestations.jsonl\n.lock/\noutput/\n' >"$d/.specify/gates/.gitignore"
  fx_commit "$d"
  run() { CLAUDE_PROJECT_DIR="$d" env -u GATES_SPEC_EXEC -u GATES_POLICY_FILE bash "$d/.specify/gates/verify.sh" --boundary agent 2>&1; }
  run >/dev/null
  echo b >"$d/docs/a.md"
  out="$(run)"
  test "$(wc -l <"$d/.git/docs-runs")" -eq 2
  test "$(wc -l <"$d/.git/unit-runs")" -eq 1
  grep -q '\[reused\] unit' <<<"$out"
  ```

**Checkpoint**: PR 6 (US7).

---

## Phase 10: Polish & cross-cutting concerns

- [ ] T041 [P] Document in `docs/how-it-works.md` and `README.md`: the content hash and input sets per gate kind, `inputs`, records and the verdict's acceptance rules, the threat model (records and evidence are as trustworthy as the pipeline; the default branch's ci run still runs everything; the agent can write its reuse state, which only skips its own check), the `mr` boundary and its rules table (data-model.md), evidence and its rules (no ancestry rule, and why), the fan-out and `mr` projections, Jenkins left serial, agent reuse (`reuse_at`, the fingerprint, what it cannot see, the `[reused]` report), the canary counts
- [ ] T042 [P] Update `extension/commands/speckit.gates.verify.md` (new flags, `mr`, report lines), `extension/commands/speckit.gates.doctor.md` (the new doctor lines) and `extension/commands/speckit.gates.ci.md` (already extended by T021 and T038: review together)
- [ ] T043 [P] `CHANGELOG.md` `## [Unreleased]`: `### Added` entries for recorded passes and the gate list (#376), the `mr` boundary with evidence (#375) and agent-boundary reuse (#408); `### Upgrading` bullets: a 0.7.x runtime refuses a policy with `inputs`, `mr` or `reuse_at` and the new flags (upgrade the runtime before the policy or the projected pipeline; a 0.7.x Stop hook reports such a policy as invalid); adding `inputs`, `mr` or `reuse_at: ["agent"]` is a weakening contract deviation; upgraded projects adopt `reuse_at` themselves (`project.sh` names it, never writes it); the `--mr` form needs `actions: read` on GitHub; the canary count
- [ ] T044 Run the suites this feature touches one at a time (test-evidence, test-reuse, test-policy, test-gate, test-attest, test-parity, test-contract, test-doctor, test-manifest, test-project, test-spec-gate, test-hooks, test-canary), `bash .specify/gates/verify.sh --boundary ci` and the canaries `record`, `evidence`, `reuse` and `covered`; run test-evidence, test-reuse and test-gate under `/bin/bash` 3.2; note for the maintainer which checks need a Linux run (mawk, GNU tools)
- [ ] T045 Walk quickstart.md sections 1 to 7 in fixtures and record any deviation as a fix or a spec update
- [ ] T046 The Principle III wording (research R16): the maintainer approved a PATCH amendment 1.1.0 → 1.1.1, "One Policy, Every Boundary", naming agent, git, merge request and CI; it is tracked as #407 and lands as its own protected change, not in this feature's commits. Before T047, confirm #407 has landed or is scheduled, and that docs written in T041 match its wording
- [ ] T047 Set `**Status**: Complete` in `specs/008-evidence-based-verdicts/spec.md` last

---

## Dependencies & Execution Order

- **Setup (T001, T002)**: first; T001 is used by every accept block.
- **Foundational (T003 to T008)**: after Setup; block every story. T003
  and T004 together; T006 before T007; T008 after them.
- **US1 (T009 to T017)**: after Foundational. T009 before T010 to T013;
  T014 after T013; T016 after T013.
- **US2 (T018 to T023)**: after US1 (the fan-out runs `--only` and
  `--records`). T020 in parallel with T018 and T019.
- **US3 (T024 to T028)**: after Foundational; independent of US2.
- **US4 (T029 to T036)**: after US1 (hashes, records) and US3 (the
  boundary). T032 after T029; T035 after T031.
- **US5 (T037 to T040)**: after US4; T037 can start after US3.
- **US6 (T048 to T056)**: independent of every other phase (it may ship
  first) except T001's `fx_commit`. T048 and T049 together; T052 before
  T053; T054 and T055 after T053.
- **US7 (T057 to T059)**: after US6 and Foundational (T007's
  `gates_input_sha256`).
- **Polish (T041 to T047)**: after the stories; T046 tracks #407; T047
  last.

## Parallel Examples

```text
Foundational: T003 (schema)  ||  T006 (dispatch refactor)
US1:          T015 (contract)  ||  T016 (canary) after T013
US2:          T020 (templates)  ||  T018-T019 (list-gates)
US3:          T027 (doctor rule)  ||  T024-T025 (verify.sh)
US6:          T050-T051 (template, contract)  ||  T052 (lib/reuse.sh)
Polish:       T041  ||  T042  ||  T043
```

## Implementation Strategy

- **PR 1**: Setup, Foundational, US1. Records and the content hash ship
  first and alone: no pipeline changes until it passes the new flags.
- **PR 2**: US2 (fan-out projection and doctor).
- **PR 3**: US3 and US4. The `mr` skip never ships without its parity rule
  and its canary.
- **PR 4**: US5 (evidence plumbing in CI).
- **PR 5**: US6 (whole-run agent reuse, with its parity rule and canary).
  It does not depend on PRs 1 to 4 and may be merged before them.
- **PR 6**: US7 (per-gate agent reuse), after PR 1 and PR 5.
- **PR 7**: Polish; Status Complete last.
