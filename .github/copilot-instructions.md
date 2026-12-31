# Repository Agent Instructions

## Cost & Efficiency Rules
- Always use the lowest-cost, fastest available model/agent configuration when spawning sub-tasks or delegating work.
- Keep responses brief and focused—no unnecessary explanations, summaries, or extra refactoring.
- Only read and edit the exact files needed for the requested change. Do not scan the whole repository unnecessarily.

## After Making Changes
- **Do NOT run tests.** Skip all unit tests, integration tests, and automated test suites.
- **Do NOT run builds or compile.** Skip build commands (e.g., `flutter build`, `npm run build`, `ng build`, etc.).
- **Do NOT deploy.** Never trigger deployment scripts, releases, or CI/CD workflows.

## Git Workflow
- After completing each change, **stage, commit, and push** your changes directly to the **current active branch** you are working on.
- Use a clear, concise commit message describing the change.
- Do not switch branches or create a new branch unless explicitly instructed to do so.
