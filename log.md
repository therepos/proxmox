# Log

Problems solved, newest first, so the reasoning can be revisited.

1. **Entry:** `## yyyy-mm-dd · <what was solved> (#<PR>)`, then numbered points for Problem, Fix and Watch for.
2. **Scope:** a problem that took a decision to solve. Routine feature work stays in the PR history.
3. **When:** added in the same PR as the fix.

## 2026-12-21 · Lint failed on main after every web edit (#275)

1. **Problem:** a script edited on `main` in the browser kept its old `SCRIPT_VERSION`, so lint failed and emailed each time. Lint only fixed PR branches. A PR merged with an out-of-date version failed the same way.
2. **Fix:** lint now commits the safe fixes (`SCRIPT_VERSION`, bootstrap line, shared blocks) to `main` as `github-actions[bot]`, then starts a lint run and a script page build for that commit. An email now means a problem `--fix` cannot repair.
3. **Watch for:** pull before pushing to `main` from a clone, as the bot may have added a commit.
