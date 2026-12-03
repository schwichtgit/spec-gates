# Feature Specification: Tool Manager Resolution

**Feature Branch**: `009-tool-manager-resolution`

**Created**: 2026-12-03

**Status**: Complete

**Input**: User description: "Tool manager resolution (GitHub issues #374
and #377). When the project declares its toolchain in mise.toml or
.mise.toml, resolve the built-in walk's tools (prettier, markdownlint-cli2,
shellcheck, and node for the npm tools) through `mise which`, falling back
to PATH with a doctor [rec] when mise is absent; the parity gate compares
against the mise pin; doctor gives a [rec] when mise reports pending
installs (`mise install --dry-run`). mise only; no new policy key; bash
3.2."

## Clarifications

### Session 2026-12-03

The maintainer's round decisions for 0.8.0 (decision 5) answer the open
questions; nothing was asked beyond them.

- Q: Which tool managers are supported? → A: mise only. asdf,
  `.tool-versions` alone, Volta and the like are out of scope; a
  `.tool-versions` file is still read as a pin source, as today, but never
  triggers resolution through a tool manager.
- Q: What declares that the project uses mise? → A: a `mise.toml` or
  `.mise.toml` file at the project root. The other mise config locations
  the pin reader knows (`mise/config.toml`, `.config/mise.toml` and so on)
  stay pin sources only; they do not switch resolution on.
- Q: How is a tool resolved? → A: with `mise which <tool>`, run from the
  project root. When it gives no executable path (mise not installed, the
  tool not declared or not installed, the config untrusted, any error), the
  gate resolves the tool exactly as before (project `node_modules/.bin`,
  then PATH).
- Q: What does the walk do when the project declares mise but mise is not
  installed? → A: it falls back to PATH; doctor reports a [rec] naming the
  fallback. The gate itself prints nothing new.
- Q: What does parity compare against? → A: the pin, with the existing
  precedence (package-lock.json for the node linters, then the mise config
  and its mise.lock, then `.tool-versions`); a tool resolved through mise is
  therefore held to the mise pin whenever the lockfile does not pin it.
- Q: How are pending installs (#377) reported? → A: as a doctor [rec] when
  `mise install --dry-run` lists tools it would install, naming each one and
  the fix (`mise install`). The gate's own run does not check.
- Q: A new policy key? → A: none. Resolution through mise is switched on by
  the mise config alone.

Decided conservatively here (not covered by the round decisions):

- Which tools: the built-in walk's three (prettier, markdownlint-cli2,
  shellcheck) and node, the runtime of the two npm tools. Project gates,
  task and custom commands resolve their own tools.
- Order for the npm tools: the project's `node_modules/.bin` copy (pinned by
  package-lock.json, the first pin source) is still taken first, as
  `mise exec --` would also take it; mise comes before PATH. For shellcheck,
  mise comes first: the npm package of that name pins nothing (#274).
- A dry run that fails without listing anything (an untrusted config, a
  mise too old for `--dry-run`) is reported as its own [rec] with mise's
  message, never read as "nothing pending" and never as "pending".
- Node is not a parity entry; doctor keeps its node pin note, which now
  sees the node mise resolves, and reports node as present when mise
  resolves one that PATH lacks.
- `mise which` answers from the project root with mise's whole
  configuration, the user's global config included: a tool only the
  global config provides is resolved through mise too, as `mise exec --`
  would. Its pin, if any, is still read from the project's files only.

## User Scenarios & Testing _(mandatory)_

### User Story 1 - The gates run the toolchain the project pins (Priority: P1) #374

A project pins shellcheck, prettier and node in `mise.toml`. Agent and hook
shells do not always have mise activated, so today the walk gets whatever
shellcheck or node is first on PATH, or none, and the project works around
it by running the whole walk inside a custom command under `mise exec --`.
With this feature the walk asks mise where each tool is and runs that
binary, and runs the npm tools with the node mise resolves.

**Why this priority**: it is the defect the issue reports; without it a
pinned toolchain is not what the gate runs.

**Independent Test**: in a project with a `mise.toml`, put a fake `mise` on
PATH that resolves shellcheck to a wrapper which records its call, and a
different shellcheck first on PATH; run the gate and see the wrapper run and
its path in the attestation.

**Acceptance Scenarios**:

1. **Given** a `mise.toml` at the project root and mise resolving
   shellcheck, **When** the gate runs at any boundary, **Then** the
   shellcheck mise names is the one that checks the files, whatever is first
   on PATH.
2. **Given** the same project with prettier in `node_modules/.bin` and mise
   resolving node, **When** the gate runs prettier, **Then** the
   `node_modules` copy runs, with mise's node first on PATH.
3. **Given** mise that cannot resolve a tool (not declared, not installed,
   untrusted config, any error), **When** the gate runs, **Then** the tool
   is resolved exactly as before.
4. **Given** no `mise.toml` or `.mise.toml` at the project root, **When**
   the gate runs, **Then** mise is never called and the run is as before.
5. **Given** the post-edit formatter formats a file with prettier in a
   project with a `mise.toml`, **When** it runs, **Then** it resolves
   prettier and node the way the gate does.

---

### User Story 2 - Parity holds the tool to the mise pin (Priority: P1) #374

The maintainer wants the parity gate to prove that the tool the gate ran is
the one mise pins, and to say how to fix a drift.

**Why this priority**: resolution alone could still run an unpinned
fallback; parity is what proves the boundary ran the pinned tool.

**Independent Test**: pin shellcheck in `mise.toml` at one version; have the
resolved shellcheck report another; the parity gate fails naming both
versions and `mise install`; with matching versions it passes.

**Acceptance Scenarios**:

1. **Given** a tool resolved through mise whose version equals its mise
   pin, **When** the gate runs, **Then** parity passes.
2. **Given** a tool whose version differs from a pin that comes from a mise
   file, **When** the gate runs, **Then** parity fails naming the tool, both
   versions and `mise install` as the fix.
3. **Given** a drift whose pin comes from package-lock.json or
   `.tool-versions`, **When** the gate runs, **Then** the fix named is the
   one named today.

---

### User Story 3 - Doctor says when mise cannot serve the gates (Priority: P2) #374 #377

A developer runs doctor. When the project declares mise but mise is not
installed, doctor says the gates fall back to PATH. When mise has tools to
install, doctor names them before the first gate run spends its time
installing them.

**Why this priority**: both situations are silent today and cost a slow or
wrong first gate run, but neither changes a verdict.

**Independent Test**: in a project with a `mise.toml`, run doctor with no
mise on PATH (a [rec] about the PATH fallback), with a fake mise reporting a
pending install (a [rec] naming it and `mise install`), with one whose dry
run fails (a [rec] with its message) and with one reporting nothing (an
[ok]); doctor's exit code never changes.

**Acceptance Scenarios**:

1. **Given** a `mise.toml` and no mise on PATH, **When** doctor runs,
   **Then** it prints a [rec] saying the gates resolve their tools from PATH
   and how to install mise; the exit code is unchanged.
2. **Given** mise whose dry run lists tools it would install, **When**
   doctor runs, **Then** it prints a [rec] naming each `tool@version` and
   `mise install`.
3. **Given** mise whose dry run fails without listing anything, **When**
   doctor runs, **Then** it prints a [rec] with mise's first message line.
4. **Given** mise with nothing pending, **When** doctor runs, **Then** it
   prints an [ok] line for mise.
5. **Given** no mise config at the project root, **When** doctor runs,
   **Then** it prints nothing about mise and never calls it.
6. **Given** a policy-enabled tool that is missing and declared in the mise
   config, **When** doctor or the gate names the install step, **Then** the
   step is `mise install`.

---

### Edge Cases

- `mise which` prints something that is not an executable file (a message,
  a path that no longer exists): treated as no answer; the old order
  applies.
- mise asks for input (a trust prompt): its standard input is closed, so it
  cannot wait; the error counts as no answer.
- The formatter runs from a sub-package whose own directory has no mise
  config: the project root's config applies.
- A mise config that declares only other tools: `mise which` names a gate
  tool only when mise provides it some other way (the user's global
  config); otherwise nothing changes for it.
- A tool declared in mise and in package.json: the `node_modules/.bin` copy
  runs and package-lock.json is its pin; a mise pin at another version is
  the conflicting-pin failure parity already reports (#260).
- A project whose `.tool-versions` pins tools and has no mise config: no
  change (this repository is one).

## Requirements _(mandatory)_

### Functional Requirements

- **FR-001**: Resolution through mise MUST apply exactly when a `mise.toml`
  or `.mise.toml` exists at the project root and `mise` is on PATH.
- **FR-002**: When it applies, each of prettier, markdownlint-cli2,
  shellcheck and node MUST be resolved with `mise which <tool>`, run from
  the project root with standard input closed; an answer counts only when
  it is the path of an executable file.
- **FR-003**: Resolution order: for prettier and markdownlint-cli2, the
  project's `node_modules/.bin` copy, then mise, then PATH; for shellcheck,
  mise, then the existing order (a PATH install, then the npm wrapper).
- **FR-004**: When mise gives no answer for a tool, the tool MUST be
  resolved exactly as before this feature; mise's failure never fails or
  skips a gate by itself.
- **FR-005**: prettier and markdownlint-cli2 MUST run, and have their
  version read, with the directory of the node mise resolves first on PATH,
  when mise resolves node.
- **FR-006**: The formatter the agent hooks use MUST resolve prettier and
  node as the gate does.
- **FR-007**: Without a mise config at the project root, or without mise on
  PATH, mise MUST NOT be called, and every run MUST behave and print exactly
  as before.
- **FR-008**: The attestation MUST record the resolved binary and its
  version as today; parity MUST compare that version against the pin with
  the existing precedence.
- **FR-009**: A parity drift whose pin comes from a mise config or mise.lock
  MUST name `mise install` as the fix; other drifts keep today's fix.
- **FR-010**: With a mise config and no mise on PATH, doctor MUST print a
  [rec] saying the gates resolve their tools from PATH, without counting it
  as missing.
- **FR-011**: With a mise config and mise on PATH, doctor MUST run
  `mise install --dry-run` from the project root and print a [rec] naming
  each `tool@version` it would install and `mise install`; an [ok] when it
  lists nothing and succeeds; a [rec] with mise's first message line when it
  fails without listing anything. None of these changes doctor's exit code.
- **FR-012**: The install step named for a missing tool MUST be
  `mise install` when no package.json lists it and the root mise config
  declares it.
- **FR-013**: No policy key is added; the runtime stays bash 3.2
  compatible.

### Key Entities

- **Mise config**: `mise.toml` or `.mise.toml` at the project root; its
  presence switches resolution through mise on.
- **Resolved tool**: the binary a gate runs, with its path and version as
  the attestation records them.
- **Pending install**: a `tool@version` the mise config requests that is
  not installed, as `mise install --dry-run` lists it.

## Success Criteria _(mandatory)_

### Measurable Outcomes

- **SC-001**: In a project that pins its tools in a mise config, the gate
  runs the pinned binaries in 100% of runs where mise is installed and the
  tools are, whatever the shell's PATH holds.
- **SC-002**: A project with no mise config sees no mise call and the same
  report and exit code as before, in every run.
- **SC-003**: Every pending install is named by doctor before a gate run
  installs it.
- **SC-004**: A drift from a mise pin names the one command that fixes it.

## Assumptions

- `mise which` prints the real path of a tool's executable for the
  directory it runs in, bypassing shims, and fails for a tool the config
  does not activate (verified with mise 2026.11).
- `mise install --dry-run` prints one line per tool it would install, with
  `tool@version` and the words "would install" (on standard error); doctor
  reads both streams.
- The gate tolerates one `mise which` call per tool per run (tens of
  milliseconds each).
- Tests use a fake `mise` on PATH; no test needs a real mise.
