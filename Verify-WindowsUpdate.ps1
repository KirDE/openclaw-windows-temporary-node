# Fixed, local Windows PowerShell entry point for one expiring Windows Update.
# No support session, command channel, installer or external code.
[CmdletBinding(DefaultParameterSetName = 'Verify')]
param(
    [Parameter(Mandatory = $true, ParameterSetName = 'Verify')]
    [ValidatePattern('\A[a-f0-9]{24}\z')]
    [string]$TaskId,
    [Parameter(Mandatory = $true, ParameterSetName = 'Notices')]
    [switch]$NoticeFunctions
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Test-UnattendedBoot {
    # Include disconnected profiles and remote users. A type 2 logon
    # alone can be a system desktop.
    # Query errors abort the request.
    if ((Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop).UserName) { return $false }
    if (Get-CimInstance -ClassName Win32_UserProfile -Filter 'Loaded=True AND Special=False' -ErrorAction Stop) {
        return $false
    }
    $filter = 'LogonType=7 OR LogonType=10 OR LogonType=11 OR LogonType=12 OR LogonType=13'
    return (@(Get-CimInstance -ClassName Win32_LogonSession -Filter $filter -ErrorAction Stop).Count -eq 0)
}

function Initialize-LocalNotice {
    # Fixed interop declarations inside the pinned verifier. No input from
    # the network, task data or desktop is compiled. Local WTS server only.
    if ('UpdateNotice' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;

public static class UpdateNotice {
    // WTSINFOEXW level 1, through the session timestamps.
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct Session {
        public uint Id, State, Flags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 33)] public string Station;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 21)] public string User;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 18)] public string Domain;
        public long Logon, Connect, Disconnect;
    }
    [StructLayout(LayoutKind.Sequential)]
    private struct Info { public uint Level; public Session Data; }

    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    [DllImport("wtsapi32.dll", ExactSpelling = true)]
    private static extern bool WTSQuerySessionInformationW(IntPtr server, uint id,
        int field, out IntPtr buffer, out uint size);

    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    [DllImport("wtsapi32.dll")]
    private static extern void WTSFreeMemory(IntPtr buffer);

    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    [DllImport("wtsapi32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern bool WTSSendMessageW(IntPtr server, uint id, string title,
        int titleBytes, string text, int textBytes, uint style, uint timeout,
        out uint response, bool wait);

    public static Session Read(uint id) {
        IntPtr buffer;
        uint size;
        const int WTSSessionInfoEx = 25;
        if (!WTSQuerySessionInformationW(IntPtr.Zero, id, WTSSessionInfoEx, out buffer, out size))
            throw new InvalidOperationException();
        try {
            if (size < Marshal.SizeOf(typeof(Info))) throw new InvalidOperationException();
            Info info = (Info)Marshal.PtrToStructure(buffer, typeof(Info));
            if (info.Level != 1 || info.Data.Id != id) throw new InvalidOperationException();
            return info.Data;
        } finally { WTSFreeMemory(buffer); }
    }

    public static bool Warn(uint id, string text) {
        const string title = "Windows Update";
        const uint IDASYNC = 32001;
        uint response;
        return WTSSendMessageW(IntPtr.Zero, id, title, Encoding.Unicode.GetByteCount(title),
            text, Encoding.Unicode.GetByteCount(text), 0x40030, 30, out response, false)
            && response == IDASYNC;
    }
}
'@
}

function Get-LocalDesktop {
    param([uint32]$Id)
    Initialize-LocalNotice
    return [UpdateNotice]::Read($Id)
}

function Send-LocalNotice {
    param([uint32]$Id, [string]$Message)
    return [UpdateNotice]::Warn($Id, $Message)
}

function Get-RestartAudience {
    # The normal unattended path does not require WTS or an interactive login.
    if (Test-UnattendedBoot) { return @{ ids = @(); key = 'empty' } }
    # Query every local and RDP desktop, including disconnected sessions.
    # An inaccessible, locked or changing desktop makes notification unsafe.
    $desktops = Get-CimInstance -ClassName Win32_Process -Filter "Name='winlogon.exe'" -ErrorAction Stop
    $ids = @()
    $keys = @()
    foreach ($desktop in ($desktops | Sort-Object SessionId)) {
        if ($desktop.SessionId -le 0) { return }
        try { $info = Get-LocalDesktop -Id $desktop.SessionId }
        catch { return } # WTS unavailable or Query Information denied.
        if ($null -eq $info -or $info.Id -ne $desktop.SessionId) { return }
        if (-not $info.User) {
            if ($info.Logon -gt 0) { return }
            continue
        }
        if ($info.State -ne 0 -or $info.Flags -ne 1 -or $info.Logon -le 0) { return }
        $ids += $info.Id
        $keys += "$($info.Id):$($info.Logon):$($info.Connect):$($info.Disconnect):$($info.User)"
    }
    if ($ids.Count) { return @{ ids = $ids; key = $keys -join ',' } }
}

function Test-RestartAudience {
    param($Previous)
    $current = Get-RestartAudience
    return ($null -ne $current -and $current.key -ceq $Previous.key)
}

function Send-RestartNotice {
    param($Audience, $Update)

    if (-not $Audience.ids.Count -or -not (Test-RestartAudience $Audience)) { return $false }
    $message = "Approved Windows Update $($Update.updateId) revision $($Update.revision) needs a restart. Save your work. Windows may restart in 30 seconds. Applications can block the restart."
    try {
        foreach ($desktopId in $Audience.ids) {
            $delivered = Send-LocalNotice -Id $desktopId -Message $message
            if ($delivered -isnot [bool] -or -not $delivered) { return $false }
        }
    }
    catch { return $false }
    return $true
}

# The foreground client loads only the notification helpers from this
# pinned file. No task, proof, restart API or verifier entry point is used.
if ($NoticeFunctions -or -not $TaskId) { return }

function Test-InstallationProgress {
    param($Searcher, $Scope, [long]$BootAt, [long]$Now)

    # History is newest first. A sticky flag across boots, an uninstall or
    # a failed servicing event must never drive another restart.
    $count = $Searcher.GetTotalHistoryCount()
    for ($index = 0; $index -lt $count; $index += 32) {
        $entries = $Searcher.QueryHistory($index, [Math]::Min(32, $count - $index))
        foreach ($entry in $entries) {
            $date = [DateTime]::SpecifyKind($entry.Date, [DateTimeKind]::Utc)
            $at = ([DateTimeOffset]$date).ToUnixTimeMilliseconds()
            if ($at -le $BootAt) { return $false }
            if ($entry.UpdateIdentity.UpdateID -eq $Scope.updateId) {
                return ($at -le $Now -and $entry.UpdateIdentity.RevisionNumber -eq $Scope.revision -and
                    $entry.Operation -eq 1 -and $entry.ResultCode -eq 2 -and $entry.HResult -eq 0)
            }
        }
    }
    return $false
}

function Request-ServicingRestart {
    param($Scope)

    # Local WMI only. Reboot (2), never Force (4), no privilege changes.
    $result = Invoke-CimMethod -InputObject (Get-CimInstance -ClassName Win32_OperatingSystem) -MethodName Win32ShutdownTracker -Arguments @{
        Flags = [int]2
        Timeout = [uint32]0
        ReasonCode = [uint32]2147614723 # Planned OS upgrade
        Comment = "Approved Windows Update $($Scope.updateId) revision $($Scope.revision)"
    }
    if ($result.ReturnValue -ne 0) { throw 'Windows rejected the restart.' }
}

function Get-VerificationStatus {
    param($Scope, [long]$BootAt, [long]$Now)

    if ($BootAt -le 0 -or $BootAt -gt $Now -or $Now -ge $Scope.expiresAt) { return }
    $probe = $BootAt -eq $Scope.bootAt
    if (-not $probe -and $BootAt -le $Scope.createdAt) { return }
    $session = New-Object -ComObject Microsoft.Update.Session
    $searcher = $session.CreateUpdateSearcher()
    $searcher.Online = $false
    $searcher.CanAutomaticallyUpgradeService = $false
    $searcher.ServerSelection = 2
    $installed = [int](-not $probe)
    $criteria = "UpdateID='$($Scope.updateId)' and RevisionNumber=$($Scope.revision) and Type='Software'"
    $result = $searcher.Search("$criteria and IsInstalled=$installed")
    if (-not $probe -and $Scope.allowMultipleRestarts -and $result.ResultCode -eq 2 -and $result.Updates.Count -eq 0) {
        # A servicing phase may still expose the item as pending. This path
        # can never report it installed.
        $installed = 0
        $result = $searcher.Search("$criteria and IsInstalled=0")
    }
    if ($result.ResultCode -eq 2 -and $result.Updates.Count -eq 1) {
        $item = $result.Updates.Item(0)
        if ($item.Identity.UpdateID -eq $Scope.updateId -and $item.Identity.RevisionNumber -eq $Scope.revision -and
            $item.Type -eq 1 -and $item.IsInstalled -eq [bool]$installed) {
            $pending = (New-Object -ComObject Microsoft.Update.SystemInfo).RebootRequired
            if (-not $item.RebootRequired -and -not $pending) {
                if ($probe) { return 'ready' }
                if ($installed) { return 'verified' }
            }
            if (-not $probe -and $Scope.allowMultipleRestarts -and $item.RebootRequired -and $pending -and
                $Scope.expiresAt - $Now -gt 60000 -and
                (Test-InstallationProgress -Searcher $searcher -Scope $Scope -BootAt $BootAt -Now $Now)) {
                return 'restart_pending'
            }
        }
    }
    # Windows may still be servicing the item or require another restart.
    if (-not $probe -and $Scope.expiresAt - $Now -le 60000) { return 'unverified' }
}

function Send-VerificationStatus {
    param($Scope, [long]$BootAt, [ValidateSet('ready', 'verified', 'unverified', 'restart_notice', 'restart_pending')][string]$Status)

    $body = @{
        sessionId = $Scope.sessionId
        commandId = $Scope.commandId
        updateId = $Scope.updateId
        revision = $Scope.revision
        bootAt = $BootAt
        status = $Status
    } | ConvertTo-Json -Compress
    $bytes = [Text.Encoding]::UTF8.GetBytes($body)
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $request = [Net.WebRequest]::Create("$($Scope.origin)/v1/windows-update/report")
    $request.Method = 'POST'
    $request.AllowAutoRedirect = $false
    $request.UseDefaultCredentials = $false
    $request.Timeout = 20000
    $request.ReadWriteTimeout = 20000
    $request.ContentType = 'application/json'
    $request.ContentLength = $bytes.Length
    $request.Headers.Add('X-Update-Proof', $Scope.proof)
    $stream = $request.GetRequestStream()
    try { $stream.Write($bytes, 0, $bytes.Length) }
    finally { $stream.Dispose() }
    # No response body or instructions are consumed.
    try { $response = $request.GetResponse() }
    catch [Net.WebException] {
        $response = $_.Exception.Response
        if ($null -eq $response) { throw }
    }
    try { return [int]$response.StatusCode }
    finally { $response.Dispose() }
}

function Read-VerificationScope {
    param($Task)

    $encrypted = [Convert]::FromBase64String($task.Definition.Data)
    $data = [Security.Cryptography.ProtectedData]::Unprotect($encrypted, $null, 'LocalMachine')
    return [Text.Encoding]::UTF8.GetString($data) | ConvertFrom-Json
}

function Invoke-UpdateVerification {
    param($Folder, [string]$Id)

    $name = "Temporary-WindowsUpdate-$Id"
    $task = $Folder.GetTask($name)
    $scope = Read-VerificationScope -Task $task
    $origin = [uri]$scope.origin
    if ($scope.commandId -cne $Id -or $scope.sessionId -cnotmatch '\A[a-f0-9]{24}\z' -or
        $scope.updateId -cnotmatch '\A[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}\z' -or
        $scope.revision -notmatch '\A[1-9][0-9]{0,9}\z' -or $scope.proof -cnotmatch '\Awu_[a-f0-9]{64}\z' -or
        $origin.Scheme -ne 'https' -or $origin.UserInfo -or $origin.Query -or $origin.Fragment -or
        $scope.allowMultipleRestarts -isnot [bool] -or
        $scope.bootAt -ge $scope.createdAt -or $scope.expiresAt -le $scope.createdAt -or
        $scope.expiresAt - $scope.createdAt -gt 86400000) { throw 'Invalid verifier scope.' }

    $now = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    if ($now -ge $scope.expiresAt) { $Folder.DeleteTask($name, 0); return }
    $boot = (Get-CimInstance -ClassName Win32_OperatingSystem).LastBootUpTime
    $bootAt = ([DateTimeOffset]$boot).ToUnixTimeMilliseconds()
    $status = Get-VerificationStatus -Scope $scope -BootAt $bootAt -Now $now
    if (-not $status -or [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() -ge $scope.expiresAt) {
        if ($bootAt -eq $scope.bootAt) { throw 'Verifier probe failed.' }
        return
    }
    if ($status -eq 'restart_pending') {
        if ($scope.expiresAt - $now -le 90000) { return }
        $audience = Get-RestartAudience
        if ($null -eq $audience) { return }
        if ($audience.ids.Count) {
            $notice = Send-VerificationStatus -Scope $scope -BootAt $bootAt -Status 'restart_notice'
            if ($notice -in 400, 401, 403, 410) { $Folder.DeleteTask($name, 0); return }
            if ($notice -ne 204 -or [DateTimeOffset]::UtcNow.AddSeconds(90).ToUnixTimeMilliseconds() -ge $scope.expiresAt -or
                -not (Send-RestartNotice -Audience $audience -Update $scope)) { return }
        }
        Start-Sleep -Seconds 30
        $now = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        $status = Get-VerificationStatus -Scope $scope -BootAt $bootAt -Now $now
        if ($status -ne 'restart_pending' -or -not (Test-RestartAudience $audience) -or
            [DateTimeOffset]::UtcNow.AddMinutes(1).ToUnixTimeMilliseconds() -ge $scope.expiresAt) { return }
    }
    $code = Send-VerificationStatus -Scope $scope -BootAt $bootAt -Status $status
    if ($status -eq 'ready') {
        if ($code -ne 204) { throw 'Verifier probe rejected.' }
    }
    elseif ($status -eq 'restart_pending' -and $code -eq 204) {
        # The empty ACK confirms the handoff is pending and consumes this
        # boot's observation. Never retry a blocked or ambiguous OS request.
        $now = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        if ((Get-VerificationStatus -Scope $scope -BootAt $bootAt -Now $now) -ne 'restart_pending') { return }
        $current = $Folder.GetTask($name)
        if ($current.Enabled -and $current.Definition.Data -ceq $task.Definition.Data -and
            (Test-RestartAudience $audience) -and [DateTimeOffset]::UtcNow.AddMinutes(1).ToUnixTimeMilliseconds() -lt $scope.expiresAt) {
            Request-ServicingRestart -Scope $scope
        }
    }
    elseif ($code -in 204, 400, 401, 403, 410) {
        $Folder.DeleteTask($name, 0)
    }
}

try {
    if ([Security.Principal.WindowsIdentity]::GetCurrent().User.Value -ne 'S-1-5-19') { exit 1 }
    Add-Type -AssemblyName System.Security
    $scheduler = New-Object -ComObject Schedule.Service
    $scheduler.Connect()
    Invoke-UpdateVerification -Folder ($scheduler.GetFolder('\')) -Id $TaskId
}
catch { exit 1 }
