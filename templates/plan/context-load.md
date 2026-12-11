# Context Load: <feature> (<TICKET-KEY> <title>)

## Ticket
- **<KEY>** "<title>" (<type>) · Parent: <key> · Blocked by: <key> · Blocks: <key>   (omit what doesn't apply; no tracker = the brief)
- Requirement in one or two lines. Spec: `spec.md` (R1 to Rn).

## Context files loaded
- `context/<file>.md`: why it matters (fresh). Stale files are listed under gaps, never used as fact.

## Codebase findings (verified, file:line)
| Component | Location | Key API / why it matters |
| --- | --- | --- |
| `<Symbol>` | `path/File.kt:12-30` | <one line> |

### <Area or entry point>
- Pattern to mirror: `path/File.kt:40-60`. Constraints: <DI scope, module deps, gating>.

## How it flows
<Two or three lines: data and control flow through the pieces above.>

## Context gaps
- <what could not be determined, and what would resolve it (design, another repo, the user)>
