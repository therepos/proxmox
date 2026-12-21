# Log

Key updates to how this repo works, newest first.

1. **Entry:** `## yyyy-mm-dd · <title> (#<PR>)`, then numbered points for Change, Why and Watch for.
2. **Scope:** changes to CI, lint, shared blocks, layout or conventions. Feature work stays in the PR history.
3. **When:** added in the same PR as the change.

## 2026-12-21 · Lint fixes main itself (#275)

1. **Change:** after a direct edit or a merge, lint commits the safe fixes (`SCRIPT_VERSION`, bootstrap line, shared blocks) to `main` as `github-actions[bot]`, then starts a lint run and a script page build for that commit.
2. **Why:** a web edit without a new version failed lint on `main` and sent an email each time.
3. **Watch for:** pull before pushing to `main` from a clone, as the bot may have added a commit. An email now means a problem `--fix` cannot repair.
