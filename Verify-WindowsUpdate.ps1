# Fixed, local Windows PowerShell entry point for one expiring status check.
# No support session, command channel, installer or dynamic code.
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidatePattern('\A[a-f0-9]{24}\z')]
    [string]$TaskId
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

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
    $criteria = "UpdateID='$($Scope.updateId)' and RevisionNumber=$($Scope.revision) and Type='Software' and IsInstalled=$installed"
    $result = $searcher.Search($criteria)
    if ($result.ResultCode -eq 2 -and $result.Updates.Count -eq 1) {
        $item = $result.Updates.Item(0)
        if ($item.Identity.UpdateID -eq $Scope.updateId -and $item.Identity.RevisionNumber -eq $Scope.revision -and
            $item.Type -eq 1 -and $item.IsInstalled -eq [bool]$installed -and -not $item.RebootRequired -and
            -not (New-Object -ComObject Microsoft.Update.SystemInfo).RebootRequired) {
            if ($probe) { return 'ready' }
            return 'verified'
        }
    }
    # Windows may still be servicing the item or require another restart.
    if (-not $probe -and $Scope.expiresAt - $Now -le 300000) { return 'unverified' }
}

function Send-VerificationStatus {
    param($Scope, [long]$BootAt, [ValidateSet('ready', 'verified', 'unverified')][string]$Status)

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
    $code = Send-VerificationStatus -Scope $scope -BootAt $bootAt -Status $status
    if ($status -eq 'ready') {
        if ($code -ne 204) { throw 'Verifier probe rejected.' }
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
