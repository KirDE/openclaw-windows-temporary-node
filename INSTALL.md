# Universal OpenClaw Installation

This procedure installs the temporary PowerShell relay on any compatible
OpenClaw Gateway. The Windows computer needs no installed support agent. Its owner runs one
foreground PowerShell command. Sessions are approval-gated and bounded by
default; an explicit trusted mode can run without confirmation until the user
closes it.

## Requirements

- OpenClaw 2026.9.4 or newer.
- Node.js 24 or newer on the OpenClaw host.
- A Gateway HTTPS URL reachable from the Windows computer, with a certificate
  trusted by Windows.
- Permission to install and enable a Gateway plugin and restart the Gateway.
- An OpenClaw agent with `exec` access to this checkout.
- The agent and Gateway must use the same operating-system account and
  `OPENCLAW_STATE_DIR`, or the agent must explicitly run `operator.mjs` with
  the Gateway's `OPENCLAW_STATE_DIR`.

No additional public service or port is required. The plugin registers routes
below the existing Gateway URL at `/temporary-powershell/*`.

## 1. Install the plugin

```bash
git clone https://github.com/KirDE/openclaw-windows-temporary-node.git
cd openclaw-windows-temporary-node
npm test
openclaw plugins install . --force --accept-capabilities
openclaw plugins enable temporary-powershell-relay
openclaw gateway restart
```

Verify the installation:

```bash
openclaw plugins inspect temporary-powershell-relay
openclaw plugins doctor
openclaw gateway status
```

If a reverse proxy terminates HTTPS, it must forward the complete
`/temporary-powershell/*` prefix to the Gateway without stripping the prefix.
Verify the public client route from outside the Gateway host:

```bash
curl --fail --show-error --silent \
  https://gateway.example.com/temporary-powershell/client.ps1 >/dev/null
```

## 2. Give the OpenClaw agent this operating rule

Use the following as agent or workspace instructions:

> For authorized temporary Windows support, use the
> `temporary-powershell-relay` plugin. Create bounded, approval-gated sessions
> by default; use `--no-expiry --no-confirmation` only when the computer owner
> explicitly authorizes trusted access. Deliver join codes and connect
> commands only to the requesting user in private;
> verify the enrolled computer, user, PowerShell version, and administrator
> status before sending commands. Put command text in an owner-only temporary
> file, never in CLI arguments. Send commands only through `operator.mjs exec`.
> In bounded mode the Windows user must see and approve every command and the
> operator revokes after the task. In trusted mode, do not revoke merely because
> one task completed; the normal shutdown path is the user pressing `Ctrl+C` or
> closing PowerShell. Keep explicit revoke available for emergency shutdown.
> Never claim screen control, background persistence, privilege escalation, or
> file transfer.

> For a repair that needs restarts, tell the user before the first one that the
> session will end and that they will reconnect themselves:
>
> 1. At the first connection, give the user the client command with
>    `-CreateShortcut`. Ask them to confirm that **Temporary Support** is on
>    the desktop.
> 2. Before each restart, note what is done and what comes next. Ask the user
>    to save their work.
> 3. After the restart, run `operator.mjs revoke` for the old session. An error
>    can mean that the client already closed it. Check that `status` fails.
> 4. When the user is back at the PC, run `operator.mjs create --simple-code`.
>    The code lasts 10 minutes. Dictate it privately as three groups of three
>    digits and ask the user to double-click the shortcut. If administrator
>    rights are needed, ask for a right-click and **Run as administrator**.
>    If the user reads your messages on that PC, you can instead run
>    `operator.mjs create --relay-url URL` and send the returned
>    `connectCommand` privately. Never put a code into the shortcut.
> 5. Use the new session ID from now on. Verify the enrolled computer and user
>    again and check the result of the restart before continuing.
> 6. When the repair is finished, ask the user to delete the shortcut.
>
> If the code is rejected, create a new one. If the client reports too many
> wrong codes, create a session without `--simple-code`. If security software
> blocks the shortcut, use the one-line command and leave that software enabled.
> Never set up automatic start or stored credentials to avoid reconnecting.

> For Windows Update, use the [single-update workflow](README.md#one-windows-update-from-a-temporary-session)
> with the local client and verifier and the dedicated `windows-update` action.
> Never queue an update as a script. The PC user can approve the exact
> revision once at startup or when requested. Only the initial local answer
> `INSTALL AND ALLOW MULTIPLE RESTARTS` permits non-forced restarts for
> this revision. `INSTALL` alone never does. The first restart requires a
> confirmed handoff. Each later request needs fresh item-specific evidence,
> a warning to any signed-in users and a new status ACK. No login or
> repeat consent is required. Maintenance expires 24 hours
> after consent regardless of restart count. Temporary access keeps its
> original limit and must be active at start. Check `windows-update-status`
> before the deadline. Only `verified` confirms installation.
> Treat `reboot_required` as pending.

The agent needs `exec` permission for `node`, access to this checkout, and
read/write access to the relay state directory. Do not expose that directory,
session files, join codes, or command files through chat or HTTP.

## 3. Create a temporary session

Run from this checkout under the Gateway account:

```bash
node operator.mjs create --ttl-minutes 30 --timeout-seconds 120
```

The output contains a session ID and a single-use join code. Keep the session
ID local. Send the join code only through a private channel to the authorized
Windows user; never post it in a group, issue, ticket, or log.

Add `--relay-url https://gateway.example.com/temporary-powershell` to also get
`connectCommand`, a complete command with the code inside. Treat it like the
code itself. Compare the computer name in `status` with the user before sending
commands, because whoever runs the command first is connected.

For an explicitly authorized trusted session that has no runtime expiry and
runs commands without `YES`, use:

```bash
node operator.mjs create --no-expiry --no-confirmation --timeout-seconds 900
```

Its join code still expires after 30 minutes if unused. Once enrolled, the
session remains active until the Windows user presses `Ctrl+C` or closes the
PowerShell window. Explicit operator revocation remains available for emergency
shutdown.

### Local verifier prerequisites

These apply only to the [Windows Update workflow](README.md#one-windows-update-from-a-temporary-session).
Before the first connection, make the reviewed `Verify-WindowsUpdate.ps1`
from this same revision available at
`%ProgramFiles%\TemporaryPowerShell\Verify-WindowsUpdate.ps1` on the PC.
Keep its exact bytes and LF endings. The foreground client checks the pinned
SHA-256 digest. The directory and file must be local, free of reparse points,
owned and writable only by Administrators, SYSTEM or TrustedInstaller.
Local Service needs read access. With multiple-restart consent the foreground
client loads only the notification functions from this pinned file. This
does not start the boot task or read its proof.
Neither the client nor the verifier fetches executable code for maintenance.

Use the reviewed local client in an interactive console with existing
administrator rights. The normal Windows PowerShell execution policy must
permit the verifier. Do not bypass policy or UAC. The client never elevates.
Windows Update Agent must already have the exact item cached with its license
accepted. The Gateway and PC clocks should be synchronized.

The temporary task uses Local Service with limited run level, no password and
one fixed file action. Its access list restricts configuration to administrators
and SYSTEM. Its machine-protected data includes only the destination, update
scope, local restart choice, identifiers, times and report proof. Protect the task ACL and exclude
`X-Update-Proof` and authorization headers from logs. A proxy must forward
that header unchanged and allow HTTPS POST from Local Service without redirects.
A failed task probe prevents installation. No Relay token enters the task.

Use matching client and verifier files. Wait for older tasks to finish or
expire before replacing the verifier. Later automatic restarts depend on
local WUA history, logon visibility and the existing Local Service rights
for non-forced Windows restarts. With users signed in, both the foreground
client and the task use fixed local WTS declarations via `Add-Type` to
query session state and send warnings. This requires existing Query Information and Message
permissions. If policy prevents this, the automatic restart is skipped. Leave
restrictive policy in place. The task can still verify after a native restart.

## 4. Connect the Windows computer

Replace the example origin with the externally reachable Gateway origin and
run this single line in Windows PowerShell 5.1 or PowerShell 7:

```powershell
$u = 'https://gateway.example.com/temporary-powershell'; & ([ScriptBlock]::Create((Invoke-RestMethod "$u/client.ps1"))) -RelayUrl $u
```

For a repair with several restarts, add `-CreateShortcut` to the end of this
line and follow [the restart steps](README.md#repairs-with-several-restarts).

The user enters the one-time code at the hidden prompt and keeps the visible
PowerShell window open. Run PowerShell as Administrator only when the agreed
diagnostic or repair needs elevation.

Verify the enrolled identity before doing anything:

```bash
node operator.mjs status --session SESSION_ID
```

## 5. Run an approved diagnostic

Create the PowerShell in an owner-only local file so it does not appear in the
process list or shell history:

```bash
umask 077
COMMAND_FILE="$(mktemp)"
```

Write the intended diagnostic to that file using a protected editor or the
agent's safe file-writing tool, then queue it:

```bash
node operator.mjs exec \
  --session SESSION_ID \
  --command-file "$COMMAND_FILE" \
  --timeout-seconds 120 \
  --wait-seconds 180
```

In bounded mode the Windows user sees the complete command and must type
exactly `YES` before it runs. In trusted mode the command is still displayed
but starts immediately. Remove the local command file after the result is
captured.

## 6. Revoke and verify cleanup

For bounded sessions, revoke server-side access after the task, including after
a denied command, timeout, network failure, or interrupted agent turn:

```bash
node operator.mjs revoke --session SESSION_ID
```

After revocation, `status` must fail because the session directory has been
destroyed. For an explicitly authorized trusted session, leave access active
after task completion and let the user close it; then verify that `status`
fails. Trusted mode intentionally has no expiry fallback after enrollment, so
use explicit revoke if the client disappears without completing its close
request.

## Removal

Revoke all active sessions, then run:

```bash
openclaw plugins disable temporary-powershell-relay
openclaw plugins uninstall temporary-powershell-relay
openclaw gateway restart
```

Ordinary support installs no Windows component. Delete the optional
**Temporary Support** desktop shortcut if it was created. The optional local verifier may be removed after the last update task expires.
