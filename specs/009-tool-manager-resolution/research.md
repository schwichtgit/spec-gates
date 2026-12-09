# Research: Tool Manager Resolution

Decisions for [plan.md](plan.md), grounded in the runtime at `9c92241`
(0.7.0) and the maintainer's round decision 5 for 0.8.0.

## R1. The trigger: a mise config at the project root

- **Decision**: resolution through mise applies when `mise.toml` or
  `.mise.toml` exists at the project root and `mise` is on PATH.
- **Rationale**: the round decision names exactly these two files. They are
  the committed, project-wide mise configs; their presence says the project
  pins its toolchain with mise.
- **Alternatives**: every config the pin reader knows (#260:
  `mise/config.toml`, `.config/mise.toml` and the rest): wider than the
  decision, kept as pin sources only. `.tool-versions`: asdf's format and
  this repository's own pin file; switching it on would route this
  repository's gate through whatever tool manager is installed. A policy key
  (`tools.manager`): not needed, since the config's presence is the
  declaration, and a new key would make a 0.7.x runtime refuse the policy.

## R2. Asking mise: `mise which <tool>`

- **Decision**: `(cd <root> && mise which <tool> </dev/null 2>/dev/null)`;
  the first line counts only when it is an absolute path to an executable
  file. Every other outcome is no answer.
- **Rationale**: `mise which` prints the real path of the executable mise
  would run in that directory, bypassing shims, and fails for a tool the
  config does not activate or that is not installed (verified with mise
  2026.11: "shellcheck is a mise bin however it is not currently active").
  It never installs anything. Running it from the root makes the root's
  config govern, wherever verify.sh was started. Closed standard input means
  a trust prompt cannot wait for an answer.
- **Alternatives**: `mise exec -- <tool>`: installs missing tools on the
  spot (the #377 cost) and hides which binary ran. `mise env` and PATH
  surgery: changes every tool's resolution, not only the gate's. `-C <dir>`:
  a newer global flag; `cd` works with every mise version.

## R3. Order

- **Decision**: prettier and markdownlint-cli2: `node_modules/.bin`, then
  mise, then PATH. shellcheck: mise, then the 0.7.0 order (a PATH install,
  then the npm wrapper). node: mise, then PATH.
- **Rationale**: the npm tools' `node_modules/.bin` copy is pinned by
  package-lock.json, the first pin source (feature 001 R2); `mise exec --`
  would run it too (npm puts it first). Putting mise first for them would
  run a binary held to another pin than the attested one. shellcheck's npm
  package pins nothing (#274), so mise comes first for it.
- **Alternatives**: mise first for every tool: breaks the lockfile pin for
  projects that pin node in mise and prettier in package.json, the common
  case.

## R4. Node for the npm tools

- **Decision**: when mise resolves node, the directory of that node goes
  first on PATH for the prettier and markdownlint-cli2 runs (check mode, the
  post-edit formatter) and for the version query of a binary outside
  `node_modules`. Node is not a parity entry.
- **Rationale**: both tools are `#!/usr/bin/env node` scripts: the node on
  PATH runs them. Prefixing PATH for that one command changes nothing else.
  Node is no gate, so the attestation has no node entry to compare; doctor's
  node pin note (0.6.x) already compares node with its pin and now sees the
  node mise resolves, because it resolves through the same function.

## R5. Parity against the mise pin

- **Decision**: unchanged comparison, with the pin precedence of #260
  (package-lock.json for the npm tools, then the mise config and its
  mise.lock, then `.tool-versions`); a drift whose first pin source is a
  mise file names `mise install` as the fix.
- **Rationale**: the mise pin is already a pin source (#260); before this
  feature the drift it reported was usually the PATH tool, which resolution
  through mise removes. The fix text is the one command that installs the
  pinned version. Computing it reads the pin sources only when a root mise
  config exists, so other projects pay nothing.

## R6. Pending installs: `mise install --dry-run`

- **Decision**: doctor runs `mise install --dry-run` from the root with both
  streams captured. Each line with "would install" yields its
  `tool@version` token: a [rec] naming them and `mise install`. No such line
  and exit 0: an [ok]. No such line and a non-zero exit: a [rec] with mise's
  first message line. The gate's own run does not check.
- **Rationale**: the round decision names the dry run. mise prints the plan
  on standard error. `--dry-run-code` (exit 1 when anything is pending)
  would let a mise error read as "pending", and older mise versions lack it;
  reading the plan's lines and the exit code apart keeps the three outcomes
  apart. A preflight in the gate would add a mise run to every gate run for
  a [rec]-level message.

## R7. mise absent

- **Decision**: no mise on PATH: the walk resolves as 0.7.0 did, silently;
  doctor prints a [rec] naming the PATH fallback when a root mise config
  exists. The install step doctor names for a missing tool is
  `mise install` when no package.json lists it and the root config declares
  it.
- **Rationale**: the round decision ("falling back to PATH with a [rec]");
  a [rec] never changes doctor's exit code. The parity gate still fails a
  PATH tool that drifts from an exact pin, so the fallback never passes an
  unpinned version silently.

## R8. Where the code lives

- **Decision**: a small library `lib/toolmgr.sh` (`gates_mise_config`,
  `gates_mise_which`, `gates_mise_node_dir`, `gates_mise_pending`), sourced
  by `lib/formatter-dispatch.sh` and `lib/attest.sh` from their own
  directory; `_gates_tool_bin` in formatter-dispatch.sh stays the one place
  that resolves a tool (walk, post-edit formatter, doctor).
- **Rationale**: the dispatcher runs as its own process sourcing only
  `policy.sh`, and attest.sh is sourced without it; both need the mise
  helpers. The projection copies `lib/*.sh`, so a new library ships with no
  packaging change.

## R9. Tests without mise

- **Decision**: `fx_fake_mise <dir>` in `tests/lib/fixture.sh` writes a
  POSIX-sh `mise` that logs each call with its working directory, answers
  `which` from `<dir>/tools/` and prints a dry-run plan from `<dir>/pending`
  or an error from `<dir>/fail`. Fake tools print a version for `--version`
  and log every other run.
- **Rationale**: CI has no mise, and accept blocks must run anywhere. The
  call log proves both "asked from the root" and "never asked without a
  config".
