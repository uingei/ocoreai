# ocoreai

An agent for open models, native to Apple silicon: it sees, hears, speaks and codes in one binary.
Swift 6.2 · SwiftPM · SwiftUI · SQLite + FTS5; two engines (MLX Metal GPU, CoreAI). The product is
the agent app; faces in order: GUI → ACP → wire → CLI.

```bash
swift build -c release   # production build
make test                # full suite; needs Metal, names $OCOREAI_METALLIB first
bash scripts/eval/run.sh # task-success scoreboard: verifies the WORKSPACE, not the prose
```

1. **A claim is worth exactly the gate that goes red when it breaks.** A fix with no gate is a claim.
2. **The surface never claims more than the engine delivered.** Anything a user can read must be
   measured, and must degrade honestly where the backend is absent.