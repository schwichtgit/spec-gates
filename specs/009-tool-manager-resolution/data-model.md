# Data Model: Tool Manager Resolution

Entities from [spec.md](spec.md), shapes from [research.md](research.md).
Order, calls and output lines: [contracts/resolution.md](contracts/resolution.md).

## Mise config

| Item     | Value                                                                  |
| -------- | ---------------------------------------------------------------------- |
| Files    | `.mise.toml`, then `mise.toml`, at the project root                    |
| Effect   | switches resolution through mise on (with mise on PATH)                |
| Not used | other mise config locations (pin sources only, #260), `.tool-versions` |

## Resolved tool

No new field. The attestation's GateEntry keeps its shape (feature 001):

| Field     | With mise                                                           |
| --------- | ------------------------------------------------------------------- |
| `bin`     | the absolute path `mise which` printed, when mise answered          |
| `version` | that binary's `--version`, or node_modules' package.json            |
| `pinned`  | the first pin source's version (package-lock, mise, .tool-versions) |

## Pending install

One line per entry from `gates_mise_pending <root>`:

| Kind      | Value                                                                 |
| --------- | --------------------------------------------------------------------- |
| `pending` | `tool@version`, from a "would install" line                           |
| `error`   | mise's first message line, when the dry run failed and listed nothing |

No line: nothing pending (or no config, or no mise; doctor tells those
apart before asking).
