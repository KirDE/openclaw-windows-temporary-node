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
creates no scheduled task. A separately approved Windows Update requires a
reviewed local verifier and creates an expiring status-only task. That task
never runs the Relay.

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

The script asks for the single-use code with hidden input. Run PowerShell as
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
removal procedure, see [`INSTALL.md`](INSTALL.md).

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

Deliver the returned join code privately to the Windows user. Do not paste it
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
- `INSTALL AND RESTART` also permits one non-forced Windows restart if this
  item requires it. Save work before choosing this option.

Any other answer ends this launch. The restart choice stays in the foreground
process. The Gateway and the verifier cannot request a restart. For that same
update, the switch to Maintenance displays a notice without a second prompt.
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
revision and deadline. Only one start can succeed. The deadline is the
earliest of the session expiry, 24 hours after the request and 24 hours after
any initial approval. The default 30-minute session therefore provides at
most 30 minutes including the restart. Allow enough time when creating it.

Before starting installation the foreground client checks the cache,
license, installer and pending restart state. It registers one restricted
task and runs it immediately. That probe must find the same uninstalled
revision offline and successfully post readiness to the Gateway. Only
then can the client consume the single-use start acknowledgment and call
Windows Update Agent. A failed prerequisite blocks installation.
Revocation or expiry blocks a new start but cannot cancel work already
handed to Windows.

**Optional restart.** After a successful install that specifically requires
a restart, the console waits for the Gateway to acknowledge `reboot_required`.
With startup permission, it displays a 30-second warning. Ctrl+C cancels the
request during this interval. The console then reconfirms the pending receipt
and rechecks the task definition, readiness, local verifier and deadline.
Failure of any check skips the restart. The window must accommodate the
warning and the task's one-minute boot delay. Allow additional time for
Windows servicing, startup and network availability.

The console requests a local restart once using
[`shutdown.exe /r /t 0`](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/shutdown).
The warning runs in PowerShell because a positive Windows shutdown timeout
implicitly forces applications closed. Applications may block this request.
The console never retries it. Windows handles any further servicing.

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

The verifier only posts to `/v1/windows-update/report`. It uses a separate
random proof limited to the probe and one final report for this operation.
The Gateway checks the original boot time for readiness and a later boot
after the restart request for completion. It accepts no commands or output
on this endpoint and returns an empty success response. The proof cannot
authenticate as the Relay client. The local task removes itself on acceptance
or permanent rejection. Transient failures leave it eligible for another
attempt within the window. Task Scheduler also has a fixed expiry and deletion
policy. The operator can revoke a pending report even after session deletion.

The owner-only receipt expires at the same deadline. Lookup or the next
Gateway startup or session creation prunes expired records. A missing report,
including a restart before the Gateway receives the installation outcome,
never implies success. Verification relies on the local Windows APIs and
the trusted PC, without independent device attestation. Ordinary `exec`
remains general-purpose PowerShell outside this workflow.

## Security properties

- Join codes carry about 96 bits of randomness, are stored only as SHA-256
  hashes, are single-use, and expire.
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

Ordinary support leaves no Windows component. When retiring the update
workflow, remove the locally supplied verifier after its last task ends.

## License

MIT
