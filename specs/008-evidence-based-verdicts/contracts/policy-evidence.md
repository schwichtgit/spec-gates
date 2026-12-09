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

## Boundaries

| Key                    | Allowed values (0.8.0) | Refused                                     |
| ---------------------- | ---------------------- | ------------------------------------------- |
| `gates.<name>.skip_at` | `agent`, `git`, `mr`   | `ci` (Principle III); `mr` without `inputs` |
| `spec.cover.at`        | `agent`, `git`, `mr`   | `ci` (Principle III)                        |

At `mr` a declared item is skipped or covered only with usable evidence
(contracts/record.md); at `ci` an `mr` entry has no effect.

## Policy contract (feature 003)

| Change in the effective policy vs the baseline | Class                             |
| ---------------------------------------------- | --------------------------------- |
| `inputs` added on a gate                       | weakened (gate made reusable)     |
| `inputs` changed                               | changed                           |
| `inputs` removed                               | strengthened                      |
| `skip_at` gains `mr`                           | weakened (existing boundary rule) |
| `spec.cover.at` gains `mr`                     | weakened (existing boundary rule) |

## Older runtimes

A 0.7.x runtime's schema and validator reject `inputs` (unknown key) and
`mr` (invalid boundary): every boundary refuses the policy with exit 1. Its
`verify.sh` refuses `--boundary mr` and the new flags as usage errors.
