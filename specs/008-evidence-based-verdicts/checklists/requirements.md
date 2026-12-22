# Specification Quality Checklist: Evidence-Based Verdicts

**Purpose**: Validate specification completeness and quality before proceeding to planning
**Created**: 2026-12-03
**Feature**: [spec.md](../spec.md)

## Content Quality

- [x] No implementation details (languages, frameworks, APIs)
- [x] Focused on user value and business needs
- [x] Written for non-technical stakeholders
- [x] All mandatory sections completed

## Requirement Completeness

- [x] No [NEEDS CLARIFICATION] markers remain
- [x] Requirements are testable and unambiguous
- [x] Success criteria are measurable
- [x] Success criteria are technology-agnostic (no implementation details)
- [x] All acceptance scenarios are defined
- [x] Edge cases are identified
- [x] Scope is clearly bounded
- [x] Dependencies and assumptions identified

## Feature Readiness

- [x] All functional requirements have clear acceptance criteria
- [x] User scenarios cover primary flows
- [x] Feature meets measurable outcomes defined in Success Criteria
- [x] No implementation details leak into specification

## Notes

- The audience is maintainers of projects using spec-gates and their CI
  pipelines: boundary, attestation, record, content hash, job token,
  matrix and child pipeline are product vocabulary here. The flag names
  in the spec are the maintainer's decisions (round brief, decisions 2 and
  3), recorded under Clarifications; file formats, hash inputs and
  pipeline shapes are plan decisions (research.md).
- The clarification sessions are the maintainer's decision records of
  2026-12-03 and 2026-12-09; no question was asked interactively.
- Decided on 2026-12-09 (Clarifications (a) to (e)): `inputs` as designed
  (R3); the evidence ancestry rule dropped (R8; no requirement, scenario,
  contract row or task requires ancestry any more); records and evidence
  unsigned (R14); the Principle III wording as a separate PATCH amendment
  (R16, #407); reuse at the agent boundary added as User Stories 6 (P1)
  and 7 (P2), FR-025 to FR-034, SC-008 to SC-011, research R17,
  contracts/agent-reuse.md, tasks T048 to T059.
- Still marked "proposal" in research.md for the maintainer's review
  before implementation: input sets per gate kind (R2), the hash manifest
  (R4), record trust (R6), publish and fetch mechanics (R11), the fan-out
  forms (R12) and doctor's rules (R13).
- Decided 2026-12-10: `reuse_at` reaches new projects through the policy
  template and upgraded projects through an adoption notice (R17);
  `project.sh` never writes `policy.json` (feature 005), and a schema
  default was rejected because it would apply a weakening no reviewed
  policy declares.
- SC-008 names this repository and a time bound: it is the one criterion
  measured on a specific project, because the complaint it answers (#408)
  was measured there.
- Depends on features 006 (declared skips, `skip_at`) and 007 (covering,
  block entries), both on main. User Story 6 depends on neither records
  nor `mr` and can ship first.
