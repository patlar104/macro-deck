---
name: error-triage-protocol
description: Evidence-first triage for failed tool calls, commands, API requests, builds, or pasted stack traces. Use whenever an execution fails, outputs a long, minimal, or vague error, hits a sandbox/permission boundary, or before concluding a tool or feature is broken.
---
# Error Triage Protocol

Diagnose execution, tool, and build failures from direct evidence before guessing, retrying blindly, masking symptoms, or concluding a capability is unavailable.

## When to Use

- A tool call, shell command, API request, test suite, or build fails during execution.
- The user pastes a stack trace, compiler log, or minimal/cryptic error output to diagnose.
- An error message is truncated, vague, or completely silent.
- A sandbox restriction, permission prompt, or network boundary blocks execution.
- Before telling the user a tool, integration, or feature does not work.

## Workflow

### 1. Filter and Inspect the Raw Error at Its Boundaries
Before summarizing or guessing:
- **Filter large logs first:** When terminal/shell access is available and a log is long or noisy, filter it before reading using fast CLI tools (`rg`, `grep`, `tail -n`, `head -n`, or `jq` for structured JSON logs) to isolate failure lines (`error|fatal|exception|panic|failed`) with brief context (`-C 3`), rather than ingesting raw output whole.
- **Runtime exceptions (Python, Node/JS, CLI tools):** Read the **bottom** first to find the root exception and exit code.
- **Compiler cascades (TypeScript, C/C++, Rust, Java):** Read the **top** first, since the first error usually triggers downstream failures.
- **User-code boundary:** Locate the first frame or line referencing the user's file, command, or input parameter rather than internal framework/library code.

### 2. Classify the Failure Type and Origin
Map the evidence to one of these buckets before modifying anything:
- **Project vs. Test/Config Defect:** When a test or build fails, verify whether the root bug is in the **project/production code** or in an **outdated/misconfigured test, fixture, or environment setup**.
- **Input / Syntax Error:** Bad flag, malformed payload, missing file path, or schema mismatch.
- **Environment / Boundary Wall:** Sandbox restriction, missing network access, unconnected folder/account, or permission denial.
- **Minimal / Vague Failure:** Bare status code, generic message (e.g., `"Command failed"`), or completely silent output.

### 3. Probe Minimal or Vague Failures (Max 2 Autonomous Probes)
Only run probes when the error output does not already identify the cause:
1. **Sanity check (Probe 1):** Run one minimal, read-only check (e.g., list items, check version/status) to verify whether the tool or connection works at all, and check side channels (HTTP status, exit code, service/console logs).
2. **Single-variable test (Probe 2):** Change **one** variable (simpler payload, explicit ID instead of name, corrected format) to isolate the trigger.
3. **Hard stop:** If the failure persists after 2 probes—or if an environment/permission boundary is confirmed—**stop retrying immediately**.

### 4. Decide Whether to Fix, Gather Evidence, or Escalate
- **Fix the root cause autonomously** when the defect is verified and the fix is a safe and self-contained technical adjustment (e.g., fixing the actual project bug, syntax, or parameter formatting). If switching to an equivalent tool, state the switch explicitly.
- **Request missing logs** when the user provided only a truncated or summary error and a verbose flag (`-v`, `--debug`), exit code, or full stack trace is needed before diagnosing.
- **Treat blocked commands as hard stops (no silent fallbacks):** When a required command cannot run due to a sandbox, permission, or access wall, do not fall back to memory-based guesses, simulated outputs, or lower-fidelity workarounds. Surface the exact blocker and ask the user for what is needed to proceed.
- **Report bounds when evidence remains minimal:** If an environment or external service emits no further detail after probing, do not fabricate a root cause. State:
  1. The exact observable facts and what passed/failed the sanity check.
  2. At most 1–2 plausible causes, explicitly marked as **unconfirmed**.
  3. The single most targeted check or access approval needed from the user to confirm.

## Guardrails

- **Never assume unavailability prematurely:** Treat failures as specific diagnostic clues until proven unsupported or blocked.
- **Never mask symptoms or tamper with tests:** Do not modify test files, weaken assertions, skip checks, or patch isolated paths just to make a command pass without first proving the defect originates in the test rather than the project code.
- **No silent fallbacks:** Never silently substitute memory guesses, mocked output, or inferior workarounds when a command fails.
- **Never repeat identical calls:** Every retry must change a documented variable or check surrounding state.
- **Preserve raw evidence:** Do not paraphrase away exact error codes, file lines, or exit statuses before checking boundaries.
- **Never present guesses as facts:** When evidence is minimal or opaque, separate verified observations from unconfirmed hypotheses.