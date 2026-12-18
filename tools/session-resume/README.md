# Session resume gate (development tooling, not part of Plateau)

**Status: built and mock-tested, not enabled.** No schedule exists. Enabling one is the owner's call.

## What it would do
A session-only scheduled prompt (the `CronCreate` tool, available in this Claude Code session)
fires about once an hour, only while the session is open and idle. Each firing runs
`resume_gate.py`. Work resumes only if the gate prints `RESUME`.

The gate says `RESUME` only when **all** of these hold:
- the work's state file says `in_progress`. Before ending any turn normally, the session sets it to
  `awaiting_user`, `complete` or `stopped_by_user`, so those never resume;
- the firing turn saw positive evidence in the conversation that the last turn ended on a usage
  limit. Anything else, including "not sure", counts as ambiguous idle and never resumes;
- the deadline hasn't passed, fewer than `max_resumes` resumes have happened, and the last resume
  was more than 45 minutes ago (no double firing).

It cannot bypass a limit. A firing before the reset just fails at the API, as the owner's other
sessions reported; the next hourly firing after the reset is the one that can pass the gate.

## Tests
`python3 -I tools/session-resume/test_resume_gate.py`: 13 mock-state tests.
- **Refusals:** completion, a handoff to the user, a user stop, ambiguous or unknown evidence, an
  unknown status, an incomplete or corrupt state file, the deadline, the resume budget, a double fire.
- **No write on refusal:** a refusal never writes; `--commit` records exactly one resume.
- **Breakage checks:** with the evidence, deadline or double-fire check disabled, a test fails. The
  final-status check overlaps with "unknown status"; the exact-reason test catches its removal.

## Documented alternatives (from Claude Code's docs; none tried here)
- **Built-in wait-and-continue:** interactive sessions signed in with a claude.ai subscription wait for a
  usage limit to reset and then continue on their own (`autoContinueAtUsageLimit`). This needs the
  session open and the Mac awake, stops after three automatic continuations, and isn't offered for
  `claude -p` runs. Whether this IDE extension shows it isn't documented.
- **`CLAUDE_CODE_RETRY_WATCHDOG=1`** for unattended `claude -p` runs keeps retrying through rate and usage
  limits instead of failing. That makes it a wait, not a bypass. It applies to a new headless run, not
  to this open IDE session.
- **Resuming from a script:** `claude -p --resume <session-id>` resumes a session. The docs warn that
  two processes resuming one session can lose messages, and suggest `--fork-session`.
Sources: code.claude.com/docs/en/interactive-mode.md, env-vars.md, headless.md, sessions.md, errors.md.

## What is not verified (why it stays off)
1. **Seeing the stop reason.** Whether a usage-limit stop leaves a message visible to the model in
   the next turn is not documented. If it doesn't, the gate never resumes. That is safe, but useless.
2. **This IDE.** The other sessions' reports come from different surfaces. Whether the Antigravity
   extension fires session cron jobs while its panel is idle hasn't been observed here.
3. **Weekly limits.** The reset can be days away. The deadline ends the attempt, matching the one
   weekly-limit run that didn't resume.
4. **Session lifetime.** The jobs are in memory only. They are gone if the IDE window, the session
   or the Mac (sleep) stops; nothing restarts the session itself.
5. **A user stop.** Pressing Esc doesn't run any code, so the state stays `in_progress`. A user stop
   is ruled out only by the evidence rule: a user interruption is not a usage-limit message.

## How it would be enabled (owner's decision)
1. The session writes `state.json` next to this file, for example:
   `{"status":"in_progress","deadline":"2026-12-18T09:00:00+05:30","resumes_used":0,"max_resumes":3,"last_resume_at":null}`
2. One recurring `CronCreate` job at an off-minute, for example `17 * * * *`, with this prompt:

   > Scheduled resume check for the Plateau session (sent by a timer, not typed by the user).
   > 1. From this conversation only: did my previous turn end because of a usage-limit error shown
   >    after my last update to tools/session-resume/state.json? If it isn't clearly visible, use `none`.
   > 2. Run `python3 -I tools/session-resume/resume_gate.py --state tools/session-resume/state.json --evidence <usage_limit|none> --commit`.
   > 3. If it prints RESUME: continue the code-only Plateau work from docs/HANDOFF-NEXT.md, under
   >    the same rules (no install, root, settings change, hardware write, live test or
   >    adapterControl). Set the state file to awaiting_user or complete before ending the turn.
   > 4. Otherwise reply with the gate's one line and stop. If it says complete, awaiting_user,
   >    stopped_by_user, past the deadline or budget used, delete this job with CronDelete.
3. Remove it with `CronDelete` once the work is done, or close the session.
