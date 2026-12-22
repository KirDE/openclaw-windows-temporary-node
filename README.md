# Temporary PowerShell Support

Give a trusted operator a PowerShell session on a Windows computer without
installing OpenClaw, Node.js, a service, or a Relay startup entry on that computer.
The safe default is short-lived and approval-gated. An explicitly selected
trusted mode stays active until the Windows user closes it and runs commands
without per-command confirmation for ordinary scripts. The dedicated Windows
Update operation always asks for approval on the PC and ends the session.

The Windows user runs one public PowerShell command, enters a single-use code,
and keeps the console open. In the default mode every proposed command is
displayed in full and runs only after the user types `YES`. Closing the console
ends either mode; bounded sessions also have server-side expiry and every
session can still be explicitly revoked by the operator.

> [!WARNING]
> This tool provides remote command execution. Use it only with a trusted
> operator and only on computers whose owner has authorized the session. Never
> share a join code publicly.

## What is—and is not—installed on Windows

Ordinary support uses Windows PowerShell 5.1 components already
present on Windows 10/11: `Invoke-RestMethod`, one in-memory foreground script,
and temporary `Start-Job` child processes for bounded command execution.

The client keeps its session token only in process memory. Ordinary support
creates no scheduled task. A desktop shortcut is created only with
`-CreateShortcut` and never starts by itself. A separately approved Windows Update requires a
reviewed local verifier and creates an expiring task. It checks one revision
and can request further non-forced restarts only with explicit local permission.
It never runs the Relay.

Some process must still run on the target computer: an untouched computer
cannot be controlled remotely. Here that process is the visible foreground
PowerShell window started by the user.

## Architecture

1. The Gateway operator creates a session locally with `operator.mjs`.
2. The relay returns a random single-use join code valid for a bounded time.
3. The Windows user runs the public client and enters that code at a hidden prompt.
4. The relay consumes the code and gives the client a random bearer token.
5. The operator queues PowerShell through a protected local command file.
6. Windows displays the complete command and either waits for `YES` or runs it
   immediately when trusted mode was explicitly selected at session creation.
7. The command runs in a bounded PowerShell job and returns output to the relay.
8. Closing or operator revocation invalidates the bearer token; bounded
   sessions additionally expire automatically.

The relay is an OpenClaw Gateway plugin. It binds no additional port and uses
the Gateway's existing HTTPS endpoint. Client routes use plugin-managed random
tokens; operator actions are local filesystem operations and are not exposed by
HTTP.

## Windows: connect with one command

Run in Windows PowerShell 5.1 or PowerShell 7:

```powershell
$u = 'https://gateway.example.com/temporary-powershell'; & ([ScriptBlock]::Create((Invoke-RestMethod 'https://raw.githubusercontent.com/KirDE/openclaw-windows-temporary-node/main/Connect-TemporaryPowerShell.ps1'))) -RelayUrl $u
```

Replace `https://gateway.example.com` with the HTTPS URL through which the
Windows computer can reach this OpenClaw Gateway. The command downloads the
current client directly from this repository into memory and starts it; the
user does not need to clone the repository or save the script first. Relay
traffic still goes only to the explicitly supplied Gateway URL. The relay URL
is deliberately not compiled into the client, so the same client works with
every OpenClaw installation.

The script asks for the single-use code with hidden input and allows three
tries. Prompts follow the Windows display language in English, German or
Russian. Use `-Language en`, `de` or `ru` to choose one. A command can be
approved with `YES` or the displayed local word, `JA` or `ДА`. The Windows Update
consent prompts are in English only. Run PowerShell as
Administrator only when the requested repair actually needs elevation. For
maximum assurance, download and inspect `Connect-TemporaryPowerShell.ps1`
before running it instead of using the one-line form.

## Gateway installation

From this repository on the OpenClaw host:

```bash
openclaw plugins install . --force --accept-capabilities
openclaw plugins enable temporary-powershell-relay
openclaw gateway restart
```

The plugin stores ephemeral state below
`$OPENCLAW_STATE_DIR/powershell-relay` (normally
`~/.openclaw/powershell-relay`) with owner-only permissions.

For a complete installation, reverse-proxy, agent-operation, verification, and
removal procedure, see [`INSTALL.md`](INSTALL.md). Its section 2 contains the
operating rules for an OpenClaw agent. Version history is in
[`CHANGELOG.md`](CHANGELOG.md).

## Operator workflow

Create a 30-minute session:

```bash
node operator.mjs create --ttl-minutes 30 --timeout-seconds 120
```

Create a trusted session that has no runtime expiry and does not ask for
per-command confirmation:

```bash
node operator.mjs create --no-expiry --no-confirmation --timeout-seconds 900
```

The single-use join code still expires after 30 minutes if it is not consumed.
After enrollment, the trusted session remains active until the Windows user
presses `Ctrl+C` or closes PowerShell. `revoke` remains available for emergency
operator shutdown, but normal task completion does not require it.

If the user reads messages on the same computer, create a command that already
contains the code:

```bash
node operator.mjs create --ttl-minutes 60 --relay-url https://gateway.example.com/temporary-powershell
```

Send the returned `connectCommand` in a private message. The user pastes it into
PowerShell and types no code. To create the desktop shortcut as well, add
`-CreateShortcut` to the end. The shortcut does not store the code.

The code is not encrypted, because a key in the same command would protect
nothing. It works once and expires after 30 minutes at most. It stays in the
chat and in the PowerShell history, where it is useless after connecting.
Someone who gets the command first can connect their own computer in place of
the user's. They get no access to the user's computer, but they would see your
commands. Always check the computer name before sending the first one.

Deliver a join code or command privately to the Windows user. Do not paste it
into a group chat or ticket. Check whether the client connected:

```bash
node operator.mjs status --session <session-id>
```

Write the proposed PowerShell into an owner-only local file, then queue it:

```bash
node operator.mjs exec \
  --session <session-id> \
  --command-file /secure/local/diagnostic.ps1 \
  --timeout-seconds 120 \
  --wait-seconds 180
```

Command text is deliberately not accepted as a CLI argument, preventing it
from leaking into process listings and shell history. End access even if the
Windows console is still open:

```bash
node operator.mjs revoke --session <session-id>
```

## Repairs with several restarts

A restart always ends the session. Access never resumes by itself. For a user
who finds the long command difficult, create a desktop shortcut during the
first connection:

```powershell
$u = 'https://gateway.example.com/temporary-powershell'; & ([ScriptBlock]::Create((Invoke-RestMethod "$u/client.ps1"))) -RelayUrl $u -CreateShortcut
```

After each restart:

1. The operator revokes the old session, because a restart may prevent the
   client from closing it. Then the operator creates a new one with a code
   that is easy to dictate:

   ```bash
   node operator.mjs revoke --session <old-session-id>
   node operator.mjs create --simple-code --ttl-minutes 60
   ```

2. The user double-clicks **Temporary Support** on the desktop.
3. The user types the nine digits, with or without spaces or dashes.

The shortcut contains only the Relay address and an optional language. It
downloads the current client from that Gateway and holds no code or token.
It opens without administrator rights. If the repair needs them, the user
right-clicks it and selects **Run as administrator**. Create it from a normal
PowerShell window: an elevated window of another account uses that account's
desktop. Security software may block shortcuts that start PowerShell. Do not
disable it. Use the one-line command instead. The user deletes the shortcut
when support is finished.

A numeric code carries about 30 bits, so it expires after 10 minutes and all
numeric codes share a limit of 20 wrong entries in 10 minutes. Beyond that the
Gateway answers 429 even to a correct numeric code. Someone who can reach the
Gateway can trigger this limit on purpose. Long codes keep working then. Create
the code when the user is ready to type it.

## Auto Reconnect

In bounded, approval-gated sessions the open console retries an unacknowledged
script result before polling again. It keeps the result in memory and backs
off up to 30 seconds between attempts. If the Gateway accepted it just before
a Windows Update reservation, an identical retry still receives an ACK.
There is no second execution or approval. This retry ends on expiry, revocation
or console exit and never resumes across a restart.

The open console also retries delivery of `reboot_required` until the
Maintenance deadline, including in trusted sessions. It sends the same result
without polling or running the update again. If the Gateway already saved it
and closed the session, a private authentication tag lets it acknowledge only
that exact duplicate while the restart report is pending. This neither restores
access nor changes the deadline. The Gateway must receive the handoff before
Windows restarts for the verifier to report completion.

## One Windows Update from a temporary session

Use the reviewed local copy of `Connect-TemporaryPowerShell.ps1` with
`-RelayUrl` for this workflow. The client and Gateway must both support the
operation. Check `client.windowsUpdate` in operator status. The visible console
must already have administrator rights obtained through normal Windows policy.
Administrator rights alone never authorize an update. Before the initial
connection, follow the [local verifier prerequisites](INSTALL.md#local-verifier-prerequisites).

Agree on **one** cached Windows Update software item. Use its Windows Update
ID and revision, since a KB number alone cannot select a specific revision.
The PC user can inspect the local catalog in PowerShell without an online scan.

```powershell
$searcher = (New-Object -ComObject Microsoft.Update.Session).CreateUpdateSearcher()
$searcher.Online = $false
$searcher.CanAutomaticallyUpgradeService = $false
$searcher.ServerSelection = 2
$searcher.Search("Type='Software' and IsInstalled=0 and IsHidden=0").Updates |
    Where-Object { $_.IsDownloaded -and $_.EulaAccepted } |
    Select-Object Title, @{Name='ID'; Expression={$_.Identity.UpdateID}}, @{Name='Revision'; Expression={$_.Identity.RevisionNumber}}
```

If the user will be unavailable later, select the exact item at initial
connection. Replace the sample GUID and revision with the agreed values.

```powershell
.\Connect-TemporaryPowerShell.ps1 -RelayUrl 'https://gateway.example.com/temporary-powershell' -UpdateId '12345678-9abc-4def-8123-456789012345' -Revision 42
```

The user checks the locally resolved title, GUID, revision and destination,
then chooses one of two exact answers at this first local prompt.

- `INSTALL` approves only the installation.
- `INSTALL AND ALLOW MULTIPLE RESTARTS` also permits as many non-forced
  Windows restarts as this revision demonstrably needs during the original
  24 hours. Save work before choosing this option.

Any other answer, including the former single-restart phrase, ends this
launch. The restart choice stays on the PC. The Gateway cannot supply it.
The console announces the switch to Maintenance without a second prompt.
If the initial selection is omitted, the PC prompts at request time, even
in a trusted session. That later prompt offers installation only. Neither
path authorizes another revision.

With the command queue empty, request the agreed item and check its status
locally on the Gateway.

```bash
node operator.mjs windows-update --session SESSION_ID --update-id UPDATE_GUID --revision REVISION
node operator.mjs windows-update-status --session SESSION_ID
```

The request reserves the session immediately. The Gateway rejects scripts,
URLs, additional updates and subsequent commands. A lost GET can be retried
until the single-use start acknowledgment. Each GET offers the same ID,
revision and proposal deadline. Only one start can succeed.

Temporary access must still be active at start. Maintenance ends 24 hours
after the original local consent. With startup approval, time spent waiting
for the operator counts against those 24 hours. With a later `INSTALL`,
the one-time preparation anchors the window to that answer. No boot,
retry or status report moves the deadline. The default 30-minute session
still expires after 30 minutes. If installation runs longer, only its
specific foreground result can still be submitted. Polling, new starts
and command access remain closed.

Before starting installation the foreground client checks the cache,
license, installer and pending restart state. It registers one restricted
task and runs it immediately. That probe must find the same uninstalled
revision offline and successfully post readiness to the Gateway. Only
then can the client consume the single-use start acknowledgment and call
Windows Update Agent. A failed prerequisite blocks installation.
Revocation or expiry blocks a new start but cannot cancel work already
handed to Windows.

**First optional restart.** After a successful install that specifically requires
a restart, the console waits for the Gateway to acknowledge `reboot_required`.
With startup permission, it must find its own active, unlocked session and
deliver a Windows warning to every signed-in desktop. The 30-second wait
starts after Windows accepts all warnings. Ctrl+C in the console cancels
the request during this interval. The console checks the same sessions
after the wait and again after reconfirming the pending receipt, task
definition, readiness and local verifier. A lock, disconnect, login change
or failed warning defers the restart to Windows or the user. The verifier
remains available until the deadline. The window must accommodate the
warning and the task's one-minute boot delay. Allow additional time for
Windows servicing, startup and network availability.

The console requests a local restart once using
[`shutdown.exe /r /t 0`](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/shutdown).
The warning runs in PowerShell because a positive Windows shutdown timeout
implicitly forces applications closed. Applications may block this request.
The console never retries it. Windows handles all further servicing.

| Operator status | Meaning |
| --- | --- |
| `pending` | Reserved, awaiting local checks and approval |
| `maintenance` | Start authorized once, no final report received |
| `denied` / `not_ready` | User declined or a prerequisite failed |
| `failed` / `unverified` | Installer reported an error or the final state could not be confirmed |
| `reboot_required` | Restart needed, installation remains unverified |
| `verified` | Both installation results succeeded, a fresh local search found the exact installed revision and no restart was indicated |
| `interrupted` | Session closed or revoked before a report arrived |

**After a restart.** Submitting the installation outcome destroys the Relay
session and its token hash. Only `reboot_required` keeps the task active.
After each boot, Local Service checks the exact installed revision offline
and checks both system and item restart flags. It needs no user login or
new code. If Windows is still servicing the item, it can check again every
five minutes until the deadline. The verifier cannot install anything.

**Further restarts.** With explicit multiple-restart consent the task
checks both the system flag and the exact item's
[`RebootRequired`](https://learn.microsoft.com/en-us/windows/win32/api/wuapi/nf-wuapi-iupdate2-get_rebootrequired).
It also requires a fresh successful installation entry for that GUID and
revision since this boot in [Windows Update history](https://learn.microsoft.com/en-us/windows/win32/api/wuapi/nf-wuapi-iupdatesearcher-queryhistory).
An unchanged flag, a different revision or a new boot alone cannot drive a
loop. If Windows exposes no fresh evidence, verification waits for Windows
or a user to restart. A pending item can never produce `verified`.

With nobody signed in, the task can proceed without a login. Otherwise it
checks the local and remote desktops. Before displaying warnings it posts
`restart_notice` to check for revocation or a previously consumed boot.
This observation cannot authorize a restart. Each active, unlocked session
must accept a local [Windows notification](https://learn.microsoft.com/en-us/windows/win32/api/wtsapi32/nf-wtsapi32-wtssendmessagew)
identifying the revision and the 30-second warning period. Acceptance means
Windows accepted the message for display. It does not prove a person read
it. The task requires no reply. A locked, disconnected or inaccessible
session, a failed notification or a change of login defers the request.

After waiting at least 30 seconds the task checks update progress and
the session list again. It posts `restart_pending` and must receive an
empty 204 while the original handoff is pending. The Gateway serializes
this decision, final reports and revocation under the same per-update
SQLite lock. A boot can permit a restart or confirm completion, never both.
A duplicate request returns 409 even if the first ACK was lost. A subsequent
boot can report completion or another required restart within the same
deadline.

The task rechecks the evidence, task registration, login sessions and
remaining time before asking local Windows for a non-forced restart
with [Win32ShutdownTracker](https://learn.microsoft.com/en-us/windows/win32/cimwin32prov/win32shutdowntracker-method-in-class-win32-operatingsystem)
(flags 2, timeout 0, update identity in the event comment). Windows policy
can block the request. No rights are added and no fallback forces it.

The task only posts to `/v1/windows-update/report`. Its separate random
proof covers readiness, pending observations and one final report for this
operation. The Gateway checks the original boot time for readiness and a
later boot after the handoff for progress or completion. It accepts no
commands or output on this endpoint. The task never reads a response body.
The proof cannot authenticate as the Relay client. The task removes itself
on final acceptance or permanent rejection. Transient failures leave it
eligible for another check within the window. Task Scheduler also has a
fixed expiry and deletion policy. Operator revocation blocks further ACKs
even after session deletion. It cannot recall a request already handed to
Windows.

The owner-only receipt expires at the same deadline. Lookup or the next
Gateway startup or session creation prunes expired records. A missing report,
including a restart before the Gateway receives the installation outcome,
never implies success. Verification relies on the local Windows APIs and
the trusted PC, without independent device attestation. Ordinary `exec`
remains general-purpose PowerShell outside this workflow.

## Security properties

- Join codes are single-use, expire and are stored only as SHA-256 hashes.
  Numeric codes from `--simple-code` are weaker. They last 10 minutes and share
  a limit on wrong entries. Their hashes can be reversed by anyone who can read
  the owner-only state directory.
- Client bearer tokens are random, stored only as SHA-256 hashes, and revoked
  on close or operator action; bounded sessions also revoke on expiry.
- Operator command submission is not available over HTTP.
- Every command requires visible target-user approval by default. Trusted mode
  disables this only when `--no-confirmation` was explicitly selected.
- Ordinary scripts have a 5–900 second timeout and run in separate PowerShell jobs.
- Commands are limited to 256 KiB and returned output to 1 MiB.
- HTTP request bodies are limited to 2 MiB and responses disable caching.
- The client never disables TLS certificate validation.
- No secrets, join codes, or bearer tokens belong in the repository.

The Relay provides no screen control, unattended command execution,
dedicated file transfer or privilege escalation.

## Verification

```bash
npm test
pwsh -NoProfile -File test/windows-update.ps1
pwsh -NoProfile -File test/verification.ps1
```

GitHub Actions parses the client with Windows PowerShell 5.1, runs
PSScriptAnalyzer, and executes the Node.js relay tests. These checks do not
replace a real end-to-end Windows session test.

## Removal

Revoke every active session, then disable and uninstall the plugin:

```bash
openclaw plugins disable temporary-powershell-relay
openclaw plugins uninstall temporary-powershell-relay
openclaw gateway restart
```

Ordinary support leaves no Windows component except the optional **Temporary
Support** desktop shortcut, which the user can delete. When retiring the update
workflow, remove the locally supplied verifier after its last task ends.

## License

MIT
