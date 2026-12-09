# Contract: policy keys for evidence

## Project gate `inputs`

```json
"hooks": {
  "verify-quality": {
    "gates": {
      "unit": {
        "command": "npm test",
        "inputs": ["src/**", "test/**", "package.json", "package-lock.json"],
        "skip_at": ["mr"]
      }
    }
  }
}
```

- `inputs`: optional; non-empty array; unique; each a non-empty string,
  not starting with `/`, without a `..` segment. Matched as git pathspecs
  with the `glob` magic against tracked files and untracked files git does
  not ignore.
- Without `inputs` the gate is not recordable, is never accepted from a
  record and is never skipped at `mr`.

## `reuse_at` on `verify-quality`

```json
"hooks": {
  "verify-quality": {
    "orchestrator": "none",
    "severity": "error",
    "reuse_at": ["agent"]
  }
}
```

- `reuse_at`: optional; array; unique; items enum `["agent"]`. Only on
  `verify-quality`; on any other hook it is refused. Absent means nothing
  is reused. The state, fingerprint and report are in
  [agent-reuse.md](agent-reuse.md).
- Refused values, each naming why:

  | Value   | Refusal                                                                       |
  | ------- | ----------------------------------------------------------------------------- |
  | `git`   | the git boundary never reuses: pre-commit is the backstop for the agent state |
  | `mr`    | mr reuses only on default-branch evidence: use skip_at or spec.cover.at       |
  | `ci`    | CI runs the full policy (constitution, Principle III)                         |
  | unknown | not a boundary                                                                |

- Seeding: `policy-template.json` declares `"reuse_at": ["agent"]`, so a
  policy `/speckit.gates.init` seeds has it on. The schema marks it
  `x-since: "0.8.0"` with `x-recommended: ["agent"]` and no default, so on
  upgrade `project.sh` lists it among the new policy settings with the
  line to adopt; it never writes the policy (feature 005).

## Boundaries

| Key                    | Allowed values (0.8.0) | Refused                                     |
| ---------------------- | ---------------------- | ------------------------------------------- |
| `gates.<name>.skip_at` | `agent`, `git`, `mr`   | `ci` (Principle III); `mr` without `inputs` |
| `spec.cover.at`        | `agent`, `git`, `mr`   | `ci` (Principle III)                        |

At `mr` a declared item is skipped or covered only with usable evidence
(contracts/record.md); at `ci` an `mr` entry has no effect.

## Policy contract (feature 003)

| Change in the effective policy vs the baseline | Class                              |
| ---------------------------------------------- | ---------------------------------- |
| `inputs` added on a gate                       | weakened (gate made reusable)      |
| `inputs` changed                               | changed                            |
| `inputs` removed                               | strengthened                       |
| `skip_at` gains `mr`                           | weakened (existing boundary rule)  |
| `spec.cover.at` gains `mr`                     | weakened (existing boundary rule)  |
| `reuse_at` gains `agent`                       | weakened (agent run made reusable) |
| `reuse_at` loses `agent` (or is removed)       | strengthened                       |

## Older runtimes

A 0.7.x runtime's schema and validator reject `inputs` and `reuse_at`
(unknown keys) and `mr` (invalid boundary): every boundary refuses the
policy with exit 1, the agent boundary's Stop hook included. Its
`verify.sh` refuses `--boundary mr` and the new flags as usage errors.
