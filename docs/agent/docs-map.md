# Which doc each audience reads, and when to touch it

Long form for § Documentation Map in `AGENTS.md`.

| Doc | Audience | When to touch |
|---|---|---|
| `AGENTS.md` (root) | Agent, every session | a convention or architecture fact drifted; keep lines accurate, add nothing dated |
| `Sources/ocoreai/{Engine,UI,Handlers}/AGENTS.md` | Agent, inside that subtree | a rule that only bites inside one area belongs there, so it costs context only there |
| `docs/agent/*.md` | Human + Agent, one hop away | when a verdict needs more than three lines, move it here and leave a pointer |
| `docs/agent/archive/` | Historical only | preserved host-local or decision records; not current project evidence |
| `docs/agent/coreai-consumption-refactor.md` | Human + Agent | proposal (owner decision, not implemented): consume coreai-models via trait-gated SPM instead of forking; change surface + phases |
| `docs/agent/references-problem-map.md` | Human + Agent | the problem-first corpus view (owner ruling 11-20): asked "what problem does tree X solve, and do we have it"; the per-tree content axis stays in `comparator-repos.md`, never re-typed here |
| `docs/agent/harness-blueprint.md` | Human + Agent | the harness axis (owner directive 12-22): what ocoreai's harness is, which piece came from which tree, what is adopted and what is refused; the corpus's per-tree and consensus axes stay in their own files |
| `docs/agent/apple-product-practice.md` | Human + Agent | the mature-native-Apple-product practice read at corpus objects (owner ruling chain 12-03): release transaction, updater, demotion ledger, support paths, engineered installer, splash-grammar first screen; the P1-P7 delta this tree owes |
| `CHANGELOG.md` | Human | every user-visible change, with its commit |
| `README.md` | Human | the product as it ships today; keep its promises re-greppable against the code that serves (the P10 diff retired 11-16 with the bespoke docs gates) |
| `README.zh.md` | Human | the faithful Chinese mirror of `README.md`; the only permitted Chinese file (P18) |
| `ARCHITECTURE.md` | Human | the shape of the layers, for a reader who will not read the code first |
| `CONTRIBUTING.md` | Human + Agent | the three questions, floor/ceiling semantics |
| `scripts/probes/README.md` | Human + Agent | one row per live probe: what it asserts, what it measured, which shape goes red |
| `openapi.json` | Machine (a generated client, an agent harness) | never by hand, `make openapi` writes it from the built binary, and `OpenAPIContractTests` fails the suite when git and the render differ |

