# Agent sessions in Kosmo

Choose **File › Show Agent Sessions** or press `primary-Shift-K` to open
Claude Code and Codex chats for the current project. You can read local
history without signing in or running either client.

Each project root has its own tab. Kosmo picks the root you selected in the
file browser, or the root that holds the active tab's file or repository.
Choose **Agent Sessions** from a root's context menu in the file browser to
open that root's tab directly.

## Chats over SSH

On macOS and Linux, open the agent and profile menu.

- **SSH Hosts** lists named `Host` aliases from `~/.ssh/config` and local
  `Include` files. Choose an alias, enter an existing folder such as
  `~/src/merenda`, then click **Connect**.
- **Connect via SSH…** lets you enter an alias or `user@host` manually.
- **Recent Remote Projects** reopens a host and folder with the saved
  connection preference. Kosmo remembers up to ten successful connections
  per local workspace. Uncheck **Remember this destination for this workspace**
  to omit that project, or choose **Clear Recent Projects** to forget the
  workspace's list.

Opening the menu never contacts hosts or runs SSH commands. Kosmo skips
wildcard and negated patterns. A filled circle (●) means a tab in this
window is connected. A hollow circle (○) means there is no such connection.
It says nothing about whether the host is reachable.

Kosmo opens a separate tab labeled with the host. Choose a remote agent
and profile, then click **New** or open an existing conversation.

### Prepare the host

1. Check that `ssh -T -o BatchMode=yes myhost true` succeeds from your
   desktop. Complete initial host verification and SSH authentication
   outside Kosmo.
2. Install and sign in to Codex or Claude Code on the host. The helper
   uses that machine's profiles, tools, working directory and transcripts.
   Kosmo adds `~/.local/bin`, `/opt/homebrew/bin` and `/usr/local/bin` to
   the noninteractive SSH command's search path.
3. Run the [remote installer](../install_remote.sh) on the host. It supports
   Linux and macOS on amd64 and arm64, and FreeBSD on amd64. From a Merenda
   checkout on your desktop, you can send the script over SSH.

   ```sh
   ssh myhost 'sh -s' < install_remote.sh
   ```

   The script downloads the latest Kosmo archive for the host, verifies
   its SHA-256 checksum and installs only `~/.local/bin/kosmo-remote`.
   To match a specific desktop release, use
   `ssh myhost 'KOSMO_VERSION=v0.38.6 sh -s' < install_remote.sh`.
   You can also extract `kosmo-remote` from the matching archive manually.

   To build it from a checkout with Atlas dependencies installed, run
   `nim c --out:kosmo-remote apps/kosmo_remote/kosmo_remote.nim`
   before installing. Use the same version as the desktop.

### Disconnecting and reconnecting

- **Persistent** is the default. A helper for the project keeps active turns,
  background work and unanswered approvals running across SSH disconnects.
  It accepts one attached tab at a time through a private Unix socket under
  `~/.kosmo-agent`. It exits after five minutes detached with no work left.
  Reopen the same host and folder to reattach. A host logout policy or
  restart can still end the process.
- **Direct** ties the helper to the SSH connection. Clear **Keep agents
  running after disconnect when available** to request it. Kosmo also
  uses it when the host cannot set up persistence, for example when it
  cannot create a private socket directory. Hover over the connection
  status for details. Closing a direct connection can interrupt the turn.
- After an unexpected disconnect, click **Refresh** to reconnect. Kosmo
  pauses the tab's queue and never automatically resends a prompt. Check the
  chat before retrying. Drafts and queued prompts stay in the desktop tab
  and disappear if you close it. SSH authentication failures, a missing
  helper, and a busy project are reported as errors.

The remote tab shows agent history and recorded diffs. The file browser
and editor stay local. **Continue in Terminal** runs the remote client
through SSH.

## Sending a message

The message box receives keyboard focus when you open the tab.
Choose an agent and profile in the toolbar, then click **New** (**+** in a
narrow window). The menu offers both Claude Code and Codex even when the
history is filtered to one agent. Select an existing chat to continue it.
If the project has no chats, the composer starts with Codex unless you
filtered to Claude Code.

- Type in the box below the conversation. Press Return or click **Send** to
  send. Press Ctrl+Return or Option+Return (Alt+Enter) to insert a line
  break. Drafts stay with their chat while the tab is open.
- Drag the handle between the conversation and the message box to resize
  the box. In a long draft, the box scrolls as you move the caret.
- On Linux, macOS, and Windows, Kosmo uses ACPort for live chats when
  `codex-acp` or `claude-agent-acp` is installed. Install the corresponding
  `@agentclientprotocol` package and put its executable on `PATH`, or set
  `KOSMO_CODEX_ACP` or `KOSMO_CLAUDE_ACP` to its path. Without an adapter,
  Kosmo uses the native client. A new chat
  starts in the tab's project root. A continued chat runs in the directory
  it started in, if that directory still exists. Sign in to the client
  first. Sending a message uses that client's account and settings.
- When the agent asks to run a command or edit a file that its permissions
  don't cover, the request appears at the end of the chat. Choose **Allow**,
  **Allow for this session**, or **Deny**. The turn waits until you answer.
  Kosmo asks you to answer questions such as Claude's multiple-choice
  prompts in your next message instead. If Claude withdraws a request
  during a turn, its approval controls disappear.
- Kosmo sends each prompt through standard input and resumes by session ID.
  The tab shows progress and displays text as the client emits it. Expand a command
  while it runs to see the input. Its output appears in the same row when
  the client reports the result. Kosmo checks the saved transcript for
  commands and diffs after each turn.
- With the native Codex client on macOS and Linux, if Codex refuses to resume a chat because another
  client owns it, Kosmo tries the shared local Codex server once. It only
  retries when the refusal happens before the thread starts.

## Model, effort, and permissions

Choose **Model**, **Effort**, and **Permissions** below the message box to
override the client's settings for new turns in this chat. **Provider
default** leaves that option up to the client and shows what the client
would use. Kosmo remembers your choices per chat while the tab stays open.

Opening an existing chat selects the model and effort of its latest turn.
The menus follow later turns until you choose something else. Permissions
always start from the client's configuration.

Codex also offers **Priority**. ACPort passes this choice to the adapter's
Fast mode control when the selected model supports it. Queued prompts keep
their settings until they are sent.

Kosmo asks each installed client for the same model list as its command
line interface, including versions and older models under **More models**.
**Refresh** asks again, for example after you upgrade a client. A client
that has never run under its configuration directory isn't started. Kosmo
then shows Claude Code's model aliases or the Codex model cache.

- For Claude Code, **Permissions** selects the permission mode: Ask, Accept
  edits, Plan, Auto, Don't ask, or Bypass permissions.
- For Codex, it selects the sandbox: Read only, Workspace write, or Full
  access. Kosmo asks for approval when a command needs more access, except
  with Full access.

Queued prompts keep their own model and effort. **Edit** lets you change
both settings along with the text. Steering uses the running turn's settings.

## While a task is running

Next to the message box, Kosmo shows what the agent is doing, how long the
turn has run, and how many tokens it has generated, such as
`Using Bash… (4m 6s · ↓ 38.1k tokens)`. For a Claude Code turn running in
another client, the count comes from its transcript.

Click **Steer** to send immediately, or open its arrow menu and choose
**Queue**. Hover over the button to see both shortcuts. When the client
only allows queuing, the button shows **Queue**.

- **Steer** (Return) sends the message immediately. Codex targets the active
  turn by ID. [Claude Code streaming input](https://code.claude.com/docs/en/agent-sdk/streaming-vs-single-mode)
  lets Claude read follow-ups when it reaches the next opportunity, often
  after the current tool finishes. A message that crosses the end of a
  reply may start the next turn.
- **Queue** (Shift+Return) holds the message in Kosmo. Queued prompts run
  in order, one per turn, after the current task finishes. Steering leaves
  the queue in place.
- **Stop** shows a spinner while the agent works and stays visible while
  you type or edit a queued message.
  It interrupts the task and pauses the queue. Changes the agent has
  already made remain on disk. If the client rejects a message, Kosmo
  restores it in the composer or puts it at the front of a paused queue
  to protect a newer draft.
  When Claude confirms the interruption and finishes the turn, Kosmo can
  keep the process for the next prompt in the same chat with the same
  settings. Closing the tab releases it.
- Several chats can run at once, including Claude Code and Codex chats
  side by side. Each chat has its own client process. Open another chat or
  start a new one while a turn runs. The turn continues, and its row in the
  history shows a spinner. Select its chat again to steer or stop it.
  Prompts you queue in a chat run after that chat's turn finishes.
- Codex subagents and background commands can outlive the turn that started
  them, and so can Claude Code background tasks. Kosmo keeps the client
  running until they finish and shows what still runs next to the message
  box, such as `1 subagent working…`. A follow-up in that chat reuses the
  same client. Choose **End Background Work** from the chat's menu in the
  history to end the client early.

For chats started elsewhere, Kosmo can steer or stop a Codex turn when
the shared local server owns it and Kosmo knows its turn ID. If it is
private to another client, use that client. External Claude Code hooks
report status only. **Queue** still works for either provider when a
transcript or hook reports completion.

## Continuing in a terminal

Choose **Continue in Terminal** from the chat menu in the toolbar to open
the displayed chat in a Kosmo terminal tab with `claude --resume <id>` or
`codex resume <id>`. Claude Code's `claude --resume` picker doesn't list
chats that Kosmo started, but resuming by ID works. While the chat runs in
the terminal, Kosmo follows its transcript and shows its progress.
For a nondefault account, both **Continue in Terminal** and **Copy Resume
Command** include the chat's `CLAUDE_CONFIG_DIR` or `CODEX_HOME`.

## Chat history menu

Right-click a chat in the history to act on it without opening it:

- **Open** displays the chat.
- **Continue in Terminal** resumes it in a Kosmo terminal tab.
- **Stop** interrupts its running turn and pauses its queue.
- **End Background Work** ends the client of a finished turn whose
  subagents or background commands still run.
- **Copy Chat ID**, **Copy Resume Command** and **Copy Transcript Path**
  copy text such as `codex resume <id>`.
- **Show Transcript in Finder** reveals the transcript file on macOS.

## Accounts

Codex reads its account from `CODEX_HOME`, and Claude Code reads its account
from `CLAUDE_CONFIG_DIR`. The agent menu includes each client's current
profile. Kosmo also lists folders named `.codex-NAME` that
contain `config.toml`, `auth.json` or `sessions`, and folders named
`.claude-NAME` that contain `settings.json`, `.credentials.json` or
`projects`. To add an account, sign in once from a terminal with the folder
set, such as `CODEX_HOME=~/.codex-personal codex login` or
`CLAUDE_CONFIG_DIR=~/.claude-work claude`.

Choosing an account lists its chats and starts new chats with it. Running
chats keep the account they started with. Kosmo remembers the choice for
new Agent Sessions tabs in its settings.

## Usage limits

Two small rings to the left of the send controls show how much of the
displayed client's five-hour and weekly limits remains, such as `5h 82%` and
`wk 94%`. Hover over a ring to see when it resets. A ring turns orange
at 25% and red at 10%.

- Codex records its limits in its rollouts and reports them during a turn.
  Kosmo reads the rollouts of the chosen account when it lists chats.
- Claude Code reports its limits only during a turn, so its rings appear
  after the first turn in the tab.

## Pending prompts

- The table above the composer shows queued messages in send order. Drag
  a row to move it. Its model, effort and permissions move with it.
- Select a row and click **Edit** to load it into the message box. The
  queue waits while you edit. **Save** keeps the message in its new position.
  **Cancel** discards your edits. Both restore your previous draft.
- **Remove** drops the selected prompt. If you stop the turn, it fails, or
  you switch away from a chat with pending prompts, use **Resume** to
  continue that queue. Review failed prompts before retrying.
- Kosmo keeps pending prompts and drafts in memory for the lifetime of the
  Agent Sessions tab. Closing the tab discards unsent text.

## Reading a chat

- Pick a chat from the sidebar or the toolbar menu. A colored symbol marks
  each chat's provider: an asterisk for Claude Code and a prompt for Codex.
  Use **Search chats** to filter titles or provider names. Use the sidebar button at the left of the
  toolbar to show or hide chat history. Drag the divider to resize it.
  When the chat pane shrinks below 740 points, the sidebar closes to give
  the conversation more room. You can reopen it even in a narrow pane.
  When you widen the pane again, the sidebar returns unless you hid it
  with the button.
- **All**, **Claude Code**, and **Codex** start with the 30 most recent chats
  for that filter. Use **Show older chats** to include the next 30 in the
  list and search results.
- **Follow latest chat** switches to the most recently updated conversation.
  Choosing a chat or starting to type a reply keeps that conversation selected.
- The transcript follows Kosmo’s interface colors even when Markdown previews
  use a separate color scheme. Changing the interface theme updates open chats.
- Tinted **You** blocks mark your prompts. Replies show the agent’s name.
  Messages run from oldest to newest. A chat opens at the latest message.
  At the end of the chat, new text fades in as the conversation scrolls
  over 200 ms. Scroll up to pause following new messages. Use **Latest**
  to return to the end. Find searches the full conversation, including
  expanded command details.
- Use backticks for inline code or a fenced block with a language such as
  `bash`, `nim`, or `python` in a prompt. Kosmo highlights snippets in both
  prompts and replies. A language tag takes precedence over automatic detection.
- Shell previews show the highlighted script inside wrappers such as
  `/bin/zsh -lc` and `/bin/bash -c`. Kosmo keeps the wrapper visible if it
  passes extra arguments to the script. Select a command or tool row to
  copy the script from its code block or inspect the tool’s JSON arguments.
  Output appears separately as plain text.
  Consecutive runs of three or more appear under a summary such as
  **Ran 4 commands**. Select the summary to reveal the individual commands.
  Select an open row again to collapse it.
- Kosmo keeps the selected chat and its recorded command details in memory.
  Expanding a command needs no file access and never runs the command.
  The viewer shows up to 24 KiB each of input and output per command and
  keeps up to three commands expanded at once.
- Click an edited filename to see its recorded diff or **Open** to see the file.
  **View changes this turn** opens an **Agent Diff** tab even for a single
  file. Codex follow-ups that share a turn share one link. **View all edits**
  groups changes by file across the conversation. Rejected edits and
  unavailable patches have no diff.

### Workspace changes

Kosmo can display a live diff from Codex. For Git projects it also compares
the working tree before and after a turn, including edits made by scripts,
new files, and changes committed during the turn. The comparison uses the
shared worker pool and leaves your Git index alone.

The **Workspace** label means that the comparison covers everything that
changed in the project during that interval, including concurrent edits by
you or another tool. For a chat running elsewhere, the interval starts
when Kosmo sees the selected turn running. Keep that chat selected until
it finishes. Claude Code needs activity hooks for external turns.

Kosmo keeps up to 32 MiB of these diffs in memory per Agent Sessions tab.
Reopening a tab relies on the provider's recorded patches. Older shell edits
without a recorded diff cannot be reconstructed. The comparison skips
ignored untracked files and binary content. Large files or large changes
can exceed the comparison limits.

## Local history

- Claude Code stores project transcripts in `$CLAUDE_CONFIG_DIR/projects`
  (default `~/.claude/projects`).
- Codex stores dated rollouts under `$CODEX_HOME/sessions` (default
  `~/.codex/sessions`). Kosmo matches the starting directory and workspace
  roots, including paths reached through symlinks. A chat can also show up
  in another project when a command runs there or starts with a literal
  `cd` to that project. Kosmo checks the last 64 KiB of each rollout for
  these commands and remembers matches while the tab stays open. Older
  commands alone may not be enough to rediscover a chat after reopening.
  Mentions in messages or command output don’t count. Archived sessions
  and separate subagent transcripts are excluded.
  For several messages in one turn, each file change appears under the latest
  preceding message in that turn.

Kosmo checks for updates once a second while the tab is open. Both transcript
formats can change. Unrecognized or incomplete records can leave gaps.

## Optional live status

Each working chat shows a spinner beside its timestamp in the history list.
The open chat also shows one beside the composer actions. For Codex chats
running in another client, Kosmo reads turn starts, completions and
interruptions from the transcript, even when a different chat is open.
External Claude Code chats report activity through the hooks below.
A **Needs input** event pauses the spinner until work resumes.

Each relay reads JSON from standard input, sends a compact event
to running Kosmo, and exits silently with success. Delivery has a one-second
deadline. The relay never launches Kosmo or approves a tool request. It can
forward session and transcript identifiers, working directory, event and tool
names, file path, notification type and a short prompt or message excerpt.

## Codex hooks

Merge the events you want into `~/.codex/hooks.json`. Follow the
[Codex hooks guide](https://learn.chatgpt.com/docs/hooks) to review and
enable the commands in Codex.

```json
{
  "hooks": {
    "SessionStart": [{"hooks": [{"type": "command", "command": "kosmo --codex-hook"}]}],
    "UserPromptSubmit": [{"hooks": [{"type": "command", "command": "kosmo --codex-hook"}]}],
    "PreToolUse": [{"hooks": [{"type": "command", "command": "kosmo --codex-hook"}]}],
    "PermissionRequest": [{"hooks": [{"type": "command", "command": "kosmo --codex-hook"}]}],
    "PostToolUse": [{"hooks": [{"type": "command", "command": "kosmo --codex-hook"}]}],
    "Stop": [{"hooks": [{"type": "command", "command": "kosmo --codex-hook"}]}],
    "Interrupt": [{"hooks": [{"type": "command", "command": "kosmo --codex-hook"}]}]
  }
}
```

## Claude Code hooks

Existing `kosmo --claude-hook` commands continue to work. See the
[Claude Code hooks guide](https://docs.claude.com/en/docs/claude-code/hooks).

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

## Using the session service in another Nim app

Import `merenda/services/agentsessions` to parse transcripts or run local
chats without Kosmo or NimKit. This command-line example reads a local
Codex transcript. Reuse the reader across calls to pick up later appends.

```nim
import std/os
import merenda/services/agentsessions

var reader: CodexReader
let session = reader.readCodexSession(paramStr(1))
if session.errorMessage.len > 0:
  quit(session.errorMessage)
echo session.title
```

`session.prompts` is an `AgentHistory`. Read prompts by index or iterate
over them. Copies share unchanged prompts, so you can keep a snapshot while
the reader processes later replies, edits, and command results. To change
your own copy, use history operations such as `prompts.addReply(index, text)`.

For interactive use, call `var client = initAgentSessionClient()` once per
view. Connect to `sessionsFinished` and `transcriptsChecked` on
`client.events` with Sigils' `connectThreaded` before sending requests.
For each conversation, call `var runner = client.openChatRunner()` and
connect to `chatProgress` on `runner.events`. The client and its runners run
file and process operations on Merenda’s shared worker pool. Runners work
concurrently, and each owns one client process.

- Call `requestSessions(query)` for the listing and selected transcript.
  Ignore results when `client.isCurrent(generation)` is false. Save the
  generation of the last accepted `sessionsFinished` result and pass it
  to `checkForChanges(query, listingGeneration)`. The worker keeps the
  corresponding file stamps.
- Connect to `catalogChanged` on `client.catalogs`, then call
  `requestCatalog(query, provider)` to receive the client's models and its
  default model, effort, and permissions as an `AgentCatalog`.
  `chatSettings(catalog, session.settings)` maps a chat's recorded model and
  effort onto the catalog.
- Call `runner.sendPrompt(query, session.key, prompt, settings = TurnSettings(...))`
  to start a turn. Omit `settings` to use provider defaults. An empty
  session ID starts a new conversation. Append the provisional prompt to
  your history before applying live replies.
- For each `chatProgress` update, call `session.prompts.applyChatUpdate(update)`
  on the provisional history. This preserves the order of text and tool
  events, replaces partial paragraphs and matches results to earlier calls.
  Use `update.hasChanges()` to skip unnecessary rendering. Call
  `runner.pollChat()` from the event loop after each update until
  `update.done`, including updates that only report activity.
- When `update.background` is set, the turn ended but the client still runs
  subagents or background commands for the chat; `update.backgroundWork`
  says what. Keep polling, less often, until an update clears it. A later
  `sendPrompt` in the same chat reuses the process.
- When `update.approvalsChanged` is set, `update.approvals` lists the
  requests the turn waits on. Answer one with
  `runner.pollChat(chatApprove, approval = id, decision = adAllow)`.
- `update.rateLimits` holds the limits the client reported during the
  turn. Combine snapshots with `merge`. `client.requestRateLimits(directory)`
  reads the limits recorded in a Codex home. The result arrives through
  `rateLimitsRead` on `client.catalogs`.
- `agentProfiles(provider)` lists account folders. Pass one as
  `query.codexDirectory` or `query.claudeDirectory`.
- Call `runner.pollChat(chatStop)` to interrupt a running turn. To leave a
  conversation, disconnect your receiver and call `runner.close()`, which
  also ends background work. Call `client.close()` when done.

### Remote project connections

`merenda/services/remote/projects` owns the SSH destination, connection
lifetime and bounded JSON message stream. A `RemoteProject` pairs an SSH
host with a path interpreted on that host. Keep both when identifying a
project. A remote path can also exist on the desktop and refer to different
files.

The agent service uses the `agents.*` methods on this stream. The helper
sends a versioned greeting with the resolved folder, connection mode,
profiles and active chat snapshots. The desktop consumes typed responses
through `agentEvents()`. Each runner has a handle scoped to the host
service, so a reconnect can route controls to the original process. The
host continues polling its workers while detached. Only the desktop owns
drafts and queued prompts.

Future project services can use their own method prefixes and share the
transport. Route messages by prefix before passing them to a service
decoder. File operations and directory listings are outside the current
protocol.
