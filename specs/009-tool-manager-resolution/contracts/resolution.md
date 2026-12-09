# Contract: Tool Resolution Through mise

## When

A `.mise.toml` or `mise.toml` file at the project root, and `mise` on PATH.
Otherwise mise is never called and every line below that names mise is
absent (the doctor [rec] for a missing mise excepted).

## Resolution order

| Tool              | Order                                                       |
| ----------------- | ----------------------------------------------------------- |
| prettier          | `node_modules/.bin/prettier`, mise, PATH                    |
| markdownlint-cli2 | `node_modules/.bin/markdownlint-cli2`, mise, PATH           |
| shellcheck        | mise, a PATH shellcheck that is no npm wrapper, the wrapper |
| node              | mise, PATH                                                  |

mise is asked as `mise which <tool>`, from the project root, with standard
input closed and standard error discarded. An answer is the first output
line when it is an absolute path to an executable file; anything else is
no answer and the next source in the order is tried.

The post-edit formatter asks the same way; from a sub-package without its
own config, the project root's config governs.

## Node

When mise answers for node, its directory is put first on PATH for the
command that runs prettier or markdownlint-cli2 (check mode and the
post-edit formatter) and for the `--version` query of either tool outside
`node_modules`. No other command's PATH changes.

## Parity

The comparison is feature 001's with #260's pin precedence. A drift whose
first pin source is a mise config or mise.lock reads:

```text
<tool>: resolved <version>, pinned <pin> (install the pinned version: mise install)
```

Every other drift keeps its 0.7.0 text.

## Doctor

Under "Recommended (optional)", only with a root mise config:

```text
  [rec] <config> declares the project's toolchain, but mise is not installed: the gates resolve prettier, markdownlint-cli2, shellcheck and node from node_modules/.bin and PATH instead — install mise (https://mise.jdx.dev), then run mise install
  [rec] mise has pending installs (<tool@version>, ...): the first gate that runs one installs it on the spot, and the time counts against the gate or accept block — run mise install
  [rec] mise could not check for pending installs: <mise's first line> — the gates resolve a tool mise cannot answer for from node_modules/.bin and PATH
  [ok]  mise (<config> resolves the gates' tools; nothing pending to install)
```

None changes the exit code. The pending check runs
`mise install --dry-run` from the project root, standard input closed,
both output streams read.

A policy-enabled tool that is not installed names `mise install` as its
install step when no package.json lists it and the root config declares it
in `[tools]` (a key ending in the tool's name: `shellcheck`,
`"npm:prettier"`, `"aqua:koalaman/shellcheck"`).
