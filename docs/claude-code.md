# Claude Code sessions in Kosmo

Kosmo can show what [Claude Code](https://claude.com/claude-code) did in a
project: each prompt you typed, and the file edits Claude made while answering
it. Run `claude` in a Kosmo terminal tab or anywhere else; Kosmo reads the
session transcripts Claude Code already writes.

## Show a project's sessions

Choose **File › Show Claude Sessions** or press `primary-Shift-K`. The tab
opens the project's most recent session:

- Prompts are listed newest first. Older prompts start collapsed; select a
  heading to expand it.
- Under each prompt, every edited file links to its diff. **open** opens the
  file itself.
- **Show this prompt's edits** and **Show all session edits** combine edits into
  one diff, with one section per file.
- Use the session menu to read an earlier session, or choose **Latest session**
  to follow whichever session changes next.

Diffs open in a **Claude Diff** tab, so they don't replace the project's Git
Diff tab. Line numbers are the ones Claude Code recorded when it made each
edit. Edits Claude could not apply, or that you rejected, are listed without a
diff.

Kosmo looks for transcripts under `~/.claude/projects/`, or under
`$CLAUDE_CONFIG_DIR/projects/` when that variable is set. It uses the folder
that holds the project's sessions: a path passed to the command, the focused
or first file-browser root, or the active repository. The tab checks for
transcript changes every second while it is open.

The transcript format is internal to Claude Code. Kosmo skips records it does
not recognize, so a format change can hide some prompts or edits but will not
break the tab.

## Live status with hooks

Claude Code [hooks](https://docs.claude.com/en/docs/claude-code/hooks) can
notify Kosmo as soon as something happens. The Claude tab then refreshes
immediately and shows whether the session is **Working**, **Needs input**
(for example, waiting for a permission prompt), or **Idle**. While Claude is
working or waiting, the tab title shows that status too.

Add this to `~/.claude/settings.json`, or to a project's
`.claude/settings.json`:

```json
{
  "hooks": {
    "SessionStart": [{ "hooks": [{ "type": "command", "command": "kosmo --claude-hook", "timeout": 5 }] }],
    "UserPromptSubmit": [{ "hooks": [{ "type": "command", "command": "kosmo --claude-hook", "timeout": 5 }] }],
    "PreToolUse": [{ "hooks": [{ "type": "command", "command": "kosmo --claude-hook", "timeout": 5 }] }],
    "PostToolUse": [{ "hooks": [{ "type": "command", "command": "kosmo --claude-hook", "timeout": 5 }] }],
    "Notification": [{ "hooks": [{ "type": "command", "command": "kosmo --claude-hook", "timeout": 5 }] }],
    "Stop": [{ "hooks": [{ "type": "command", "command": "kosmo --claude-hook", "timeout": 5 }] }],
    "SessionEnd": [{ "hooks": [{ "type": "command", "command": "kosmo --claude-hook", "timeout": 5 }] }]
  }
}
```

`kosmo --claude-hook` reads the hook's JSON from standard input. It sends only
the event name, session, working directory, tool name, edited file path,
notification type, and up to 2,000 characters of the prompt or notification message to a running Kosmo.
It never starts Kosmo, prints nothing, gives up after one second if Kosmo
doesn't respond, and always exits successfully, so it can't stall or fail a
Claude Code session. When `claude` runs inside a Kosmo
terminal, the event goes to that Kosmo process; otherwise it goes to the most
recently started one.

Hooks are optional. Without them the tab still updates from the transcript
files, but it can't show live status.
