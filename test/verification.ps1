# Exercise registration and the limited verifier without running either
# entry point. All local services, COM, network, boot clock and timers are fake.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Join-Path $PSScriptRoot '..'
$client = Join-Path $root 'Connect-TemporaryPowerShell.ps1'
$worker = Join-Path $root 'Verify-WindowsUpdate.ps1'
$pin = (Get-FileHash $worker -Algorithm SHA256).Hash
if ((Get-Content $client -Raw) -notmatch $pin) { throw 'Verifier pin mismatch' }
$code = Get-Content $worker -Raw
if ($code -match 'Invoke-Expression|ScriptBlock|Start-Process|Start-Job|CreateUpdateInstaller|Download|/commands|clientToken|Bearer|Restart-Computer|shutdown\.exe|Request-LocalWindowsRestart') {
    throw 'Verifier must not install, execute commands or receive a Relay token'
}

function Import-TestFunction {
    param($Path, $Names)
    $errors = $tokens = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
    if ($errors.Count) { throw ($errors | Out-String) }
    foreach ($name in $Names) {
        $node = $ast.Find({
            param($part)
            $part -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $part.Name -eq $name
        }, $true)
        . ([scriptblock]::Create($node.Extent.Text))
    }
}
. Import-TestFunction $client @('Register-UpdateVerifier')
. Import-TestFunction $worker @('Get-VerificationStatus', 'Invoke-UpdateVerification', 'Test-InstallationProgress',
    'Test-UnattendedBoot', 'Get-RestartAudience', 'Test-RestartAudience', 'Send-RestartNotice')
# Never load the native restart function. Check its only method call as text.
if ([regex]::Matches($code, 'Invoke-CimMethod').Count -ne 1 -or
    $code -notmatch 'Invoke-CimMethod -InputObject \(Get-CimInstance -ClassName Win32_OperatingSystem\) -MethodName Win32ShutdownTracker -Arguments @\{\s+Flags = \[int\]2\s+Timeout = \[uint32\]0' -or
    $code -match 'EnablePrivileges|EnableAllPrivileges|ComputerName|CimSession|Invoke-Command') {
    throw 'Only the fixed local non-forced OS request is allowed'
}
function Request-ServicingRestart {
    param($Scope)
    if (-not $Scope.allowMultipleRestarts -or $Scope.commandId -ne $command.id) { throw 'Wrong restart scope' }
    $script:restarts++
}
# Only compile the pinned declarations. No WTS function or native wrapper
# runs in this test, even on Windows.
$errors = $tokens = $null
$null = [System.Management.Automation.Language.Parser]::ParseFile($worker, [ref]$tokens, [ref]$errors)
$binding = ($tokens | Where-Object Kind -eq HereStringLiteral).Value
if ($binding -notmatch 'WTSSendMessageW\(IntPtr.Zero' -or $binding -notmatch '30, out response, false' -or
    $binding -notmatch 'response == IDASYNC') { throw 'Expected a local informational WTS notification' }
Add-Type -TypeDefinition $binding

$script:restarts = 0
$script:desktops = @()
$script:trace = [Collections.Generic.List[string]]::new()
$noticeReply = 204
$failNoticeId = 0
$wtsFailure = ''
$changeAt = ''
function Get-LocalDesktop {
    param([uint32]$Id)
    if ($wtsFailure -eq 'query') { throw 'Query Information denied' }
    return $script:desktops | Where-Object Id -eq $Id
}
function Send-LocalNotice {
    param([uint32]$Id, [string]$Message)
    if (-not $Message.Contains($command.updateId) -or $Message -notmatch 'revision 42' -or
        $Message -notmatch '30 seconds' -or $Message -match 'wu_|Bearer') { throw 'Invalid warning' }
    $script:trace.Add("notice-$Id")
    if ($wtsFailure -eq 'message') { throw 'Message denied' }
    return $Id -ne $failNoticeId
}
$interactive = $false
$consoleUser = $null
$loadedProfile = $false
$expireOnAck = $false
$itemPending = $false
$taskEnabled = $true

$now = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
$boot = $now - 1000000
$command = [pscustomobject]@{
    id = 'a' * 24
    updateId = '12345678-9abc-4def-8123-456789012345'
    revision = 42
    createdAt = $now - 100000
    expiresAt = $now + 3600000
}
function Get-CimInstance {
    param($ClassName, $Filter)
    if ($ClassName -eq 'Win32_Process') {
        if ($Filter -ne "Name='winlogon.exe'") { throw 'Unexpected desktop query' }
        # Windows PowerShell 5.1 sorts properties, not hashtable keys.
        # Match the CIM property and deliberately enumerate in reverse order.
        for ($i = $script:desktops.Count - 1; $i -ge 0; $i--) {
            [pscustomobject]@{ SessionId = [uint32]$script:desktops[$i].Id }
        }
        return
    }
    if ($ClassName -eq 'Win32_ComputerSystem') { return @{ UserName = $consoleUser } }
    if ($ClassName -eq 'Win32_UserProfile') {
        if ($loadedProfile) { return @{ Loaded = $true } }
        return
    }
    if ($ClassName -eq 'Win32_LogonSession') {
        if (-not $Filter) { throw 'Missing interactive logon filter' }
        if ($interactive) { return @{ LogonType = 10 } }
        return
    }
    if ($ClassName -ne 'Win32_OperatingSystem') { throw 'Unexpected CIM query' }
    return @{ LastBootUpTime = [DateTimeOffset]::FromUnixTimeMilliseconds($script:boot) }
}
function Get-LocalVerifierPath { return 'C:\Reviewed\Verify-WindowsUpdate.ps1' }
function Join-Path { param($Path, $ChildPath) return $ChildPath }
function Start-Sleep {
    param($Seconds, $Milliseconds)
    if ($Milliseconds) { return }
    if ($Seconds -ne 30) { throw 'Unexpected warning interval' }
    $script:trace.Add('wait')
    if ($changeAt -eq 'warning') { $script:desktops[0].Logon++ }
    if ($changeAt -eq 'login') { $script:consoleUser = 'new' }
}
$lateAt = 0
function Invoke-RelayJson {
    param($Method, $Uri, $Headers, $Body)
    if ($Method -ne 'POST' -or $Uri -ne "https://test.invalid/v1/windows-update/prepare?session=$sessionId" -or
        $Body.bootAt -ne $script:boot -or $Body.ContainsKey('allowMultipleRestarts') -or
        $Body.Count -ne (4 + [int][bool]$lateAt) -or
        ($lateAt -and $Body.consentedAt -ne $lateAt)) { throw 'Unexpected preparation' }
    return @{ commandId = $command.id; expiresAt = $command.expiresAt; proof = 'wu_' + ('a' * 64) }
}
function Protect-UpdateScope {
    param($Scope)
    if ($Scope.Count -ne 10 -or ($Scope | ConvertTo-Json) -match 'Authorization|Bearer|password') {
        throw 'Relay data leaked'
    }
    $script:stored = $Scope
    return 'protected'
}
function Read-VerificationScope { return $script:stored }
function Send-VerificationStatus {
    param($Scope, $BootAt, $Status)
    if ($BootAt -ne $script:boot -or $Scope.commandId -ne $command.id) { throw 'Unexpected report' }
    $script:sent = $Status
    $script:trace.Add($Status)
    if ($Status -eq 'restart_notice') { return $noticeReply }
    if ($changeAt -eq 'ack') { $script:desktops[0].Flags = 0 }
    if ($changeAt -eq 'serviced') { $script:itemPending = $false }
    if ($expireOnAck) { $script:stored.expiresAt = $now }
    return $script:reply
}
function New-Object {
    param($ComObject)
    switch ($ComObject) {
        'Schedule.Service' { return $service }
        'Microsoft.Update.Session' { return $wua }
        'Microsoft.Update.SystemInfo' { return @{ RebootRequired = $pending } }
        default { throw 'Unexpected object' }
    }
}

$wua = [pscustomobject]@{ Online = $true; ServerSelection = 0; CanAutomaticallyUpgradeService = $true }
$wua | Add-Member ScriptMethod CreateUpdateSearcher { return $this }
$wua | Add-Member ScriptMethod GetTotalHistoryCount { return 1 }
$wua | Add-Member ScriptMethod QueryHistory {
    param($index, $count)
    if ($index -ne 0 -or $count -ne 1) { throw 'Unexpected history query' }
    return $historyEntry
}
$wua | Add-Member ScriptMethod Search {
    param($query)
    $prefix = "UpdateID='$($command.updateId)' and RevisionNumber=42 and Type='Software' and IsInstalled="
    if ($this.Online -or $this.ServerSelection -ne 2 -or $this.CanAutomaticallyUpgradeService -or
        $query -notin ("${prefix}0", "${prefix}1")) {
        throw 'Unexpected catalog request'
    }
    $items = [Collections.ArrayList]@()
    if (-not $missing -and $query -eq "$prefix$([int]$script:installed)") {
        [void]$items.Add(@{
            Identity = @{ UpdateID = $command.updateId; RevisionNumber = $revision }
            IsInstalled = $script:installed
            Type = 1
            RebootRequired = $itemPending
        })
    }
    return @{ ResultCode = 2; Updates = $items }
}
function New-FakeCollection {
    $collection = [pscustomobject]@{ Count = 1; entry = $null }
    $collection | Add-Member ScriptMethod Create {
        param($kind)
        $this.entry = @{ Type = $kind; Repetition = @{} }
        return $this.entry
    }
    $collection | Add-Member ScriptMethod Item { param($index) if ($index -ne 1) { throw 'Index' }; return $this.entry }
    return $collection
}
$service = [pscustomobject]@{}
$service | Add-Member ScriptMethod Connect {}
$service | Add-Member ScriptMethod GetFolder { return $this }
$service | Add-Member ScriptMethod NewTask {
    return @{ Actions = New-FakeCollection; Triggers = New-FakeCollection; Settings = @{}; RegistrationInfo = @{}; Principal = @{}; XmlText = 'mock-definition' }
}
$service | Add-Member ScriptMethod RegisterTaskDefinition {
    param($name, $definition, $flags, $principal, $password, $logon, $acl)
    if ($flags -ne 18 -or $principal -ne 'S-1-5-19' -or $null -ne $password -or $logon -ne 5 -or
        $acl -ne 'D:P(A;;FA;;;SY)(A;;FA;;;BA)(A;;FRFXSD;;;LS)' -or $definition.Data -ne 'protected' -or
        $definition.Settings.DeleteExpiredTaskAfter -ne 'PT1M' -or
        $definition.Actions.Item(1).Arguments -cne ('-NoProfile -NonInteractive -File "C:\Reviewed\Verify-WindowsUpdate.ps1" -TaskId ' + $command.id)) {
        throw 'Unexpected task registration'
    }
    $registered = [pscustomobject]@{ Definition = $definition; Enabled = $true; State = 3; LastTaskResult = $probeResult }
    $registered | Add-Member ScriptMethod Run { $script:runs++ }
    return $registered
}
$service | Add-Member ScriptMethod GetTask {
    return @{ Enabled = $taskEnabled; Definition = @{ Data = 'protected' } }
}
$service | Add-Member ScriptMethod DeleteTask { $script:removed++ }

$sessionId = 'b' * 24
$script:runs = $script:removed = 0
foreach ($probeResult in 1, 0) {
    try {
        $task = Register-UpdateVerifier $command 'https://test.invalid' $sessionId @{ Authorization = 'Bearer mock' }
        if ($probeResult -ne 0) { throw 'Accepted failed task probe' }
    }
    catch {
        if ($_.Exception.Message -ne 'Verifier probe failed.' -or $probeResult -eq 0) { throw }
    }
}
if ($script:runs -ne 2 -or $script:removed -ne 1 -or $task.xml -ne 'mock-definition') { throw 'Readiness or cleanup failed' }

function Test-Verification {
    param($Expected, $Delete, $Reply = 204)
    $script:trace.Clear()
    $script:sent = ''
    $script:reply = $Reply
    $script:removed = 0
    Invoke-UpdateVerification -Folder $service -Id $command.id
    if ($script:sent -ne $Expected -or $script:removed -ne $Delete) {
        throw "Expected [$Expected,$Delete], got [$script:sent,$script:removed]"
    }
}
$revision = 42
$installed = $pending = $missing = $false
Test-Verification ready 0
$boot = $now - 50000
$installed = $pending = $true
Test-Verification '' 0
$itemPending = $true
Test-Verification '' 0
if ($script:stored.allowMultipleRestarts -or $script:restarts) { throw 'Install-only consent expanded' }
$boot = $now - 1000000
$null = Register-UpdateVerifier $command 'https://test.invalid' $sessionId @{} $true
# Registration captures the original boot. Model several later boot triggers.
$boot = $now - 50000
$historyEntry = @{
    Date = [DateTimeOffset]::FromUnixTimeMilliseconds($boot).UtcDateTime
    UpdateIdentity = @{ UpdateID = $command.updateId; RevisionNumber = 42 }
    Operation = 1
    ResultCode = 2
    HResult = 0
}
$boot += 1000
Test-Verification '' 0
$historyEntry.Date = [DateTimeOffset]::FromUnixTimeMilliseconds($boot + 500).UtcDateTime
$historyEntry.UpdateIdentity.RevisionNumber++
Test-Verification '' 0
$historyEntry.UpdateIdentity.RevisionNumber--
$historyEntry.UpdateIdentity.UpdateID = '12345678-9abc-4def-8123-456789012346'
Test-Verification '' 0
$historyEntry.UpdateIdentity.UpdateID = $command.updateId
$historyEntry.Operation = 2
Test-Verification '' 0
$historyEntry.Operation = 1
$historyEntry.ResultCode = 4
Test-Verification '' 0
$historyEntry.ResultCode = 2
$itemPending = $false
Test-Verification '' 0
$itemPending = $true
$interactive = $true
Test-Verification '' 0
$interactive = $false
$consoleUser = 'user'
Test-Verification '' 0
$consoleUser = $null
$loadedProfile = $true
Test-Verification '' 0
$loadedProfile = $false
Test-Verification restart_pending 0 503
Test-Verification restart_pending 1 401
$expireOnAck = $true
Test-Verification restart_pending 0
$expireOnAck = $false
$script:stored.expiresAt = $command.expiresAt
$taskEnabled = $false
Test-Verification restart_pending 0
$taskEnabled = $true
if ($script:restarts) { throw 'Unsafe restart' }
# Arrival while nobody was logged in must abort that unattended request.
$changeAt = 'login'
Test-Verification '' 0
$changeAt = ''
$consoleUser = 'alice'
$script:desktops = @(
    [pscustomobject]@{ Id = 1; State = 0; Flags = 1; Logon = 10; Connect = 11; Disconnect = 0; User = 'alice' }
    [pscustomobject]@{ Id = 3; State = 0; Flags = 1; Logon = 12; Connect = 13; Disconnect = 0; User = 'bob' }
)
foreach ($desktop in (Get-CimInstance -ClassName Win32_Process -Filter "Name='winlogon.exe'")) {
    if ($null -eq $desktop.PSObject.Properties['SessionId'] -or $desktop.SessionId -isnot [uint32]) {
        throw 'CIM mock must expose SessionId as a UInt32 property for Windows PowerShell 5.1'
    }
}
$script:desktops[1].State = 4 # disconnected
Test-Verification '' 0
$script:desktops[1].State = 0
$wtsFailure = 'query'
Test-Verification '' 0
$wtsFailure = 'message'
Test-Verification restart_notice 0
$wtsFailure = ''
$noticeReply = 409
Test-Verification restart_notice 0
$noticeReply = 401
Test-Verification restart_notice 1
if (($script:trace -join ' ') -ne 'restart_notice') { throw 'Warned after revoke' }
$noticeReply = 204
$failNoticeId = 1
Test-Verification restart_notice 0
if ($script:restarts -or ($script:trace -join ' ') -ne 'restart_notice notice-1') {
    throw "First delivery failure must stop notification and restart. Got [$($script:trace -join ' ')]"
}
$failNoticeId = 3
Test-Verification restart_notice 0
if ($script:restarts -or ($script:trace -join ' ') -ne 'restart_notice notice-1 notice-3') {
    throw "Partial delivery must stop the restart. Got [$($script:trace -join ' ')]"
}
$failNoticeId = 0
$changeAt = 'warning'
Test-Verification restart_notice 0
$changeAt = 'ack'
Test-Verification restart_pending 0
$script:desktops[0].Flags = 1
$changeAt = 'serviced'
Test-Verification restart_pending 0
$script:itemPending = $true
$changeAt = ''
Test-Verification restart_pending 1 401
if ($script:restarts) { throw 'Revocation, session change or stale evidence ignored' }
Test-Verification restart_pending 0
if ($script:restarts -ne 1 -or ($script:trace -join ' ') -ne 'restart_notice notice-1 notice-3 wait restart_pending') {
    throw 'All active users must be warned before a single non-forced request'
}
$consoleUser = $null
$script:desktops = @()
$script:restarts = 0
foreach ($i in 1..8) {
    $installed = $i % 2 -eq 0
    $boot += 1000
    Test-Verification '' 0 # Previous boot's evidence cannot trigger another restart.
    $historyEntry.Date = [DateTimeOffset]::FromUnixTimeMilliseconds($boot + 500).UtcDateTime
    Test-Verification restart_pending 0
    Test-Verification restart_pending 0 409
    if ($script:restarts -ne $i -or $script:stored.expiresAt -ne $command.expiresAt) { throw 'Restart loop or window reset' }
}
$installed = $false
$itemPending = $pending = $false
Test-Verification '' 0
$installed = $true
$revision = 43
Test-Verification '' 0
$revision = 42
$missing = $true
Test-Verification '' 0
$boot = $now - 10000
$missing = $false
Test-Verification verified 0 503
Test-Verification verified 1 401
Test-Verification verified 1
$missing = $true
$script:stored.expiresAt = $now + 60000
Test-Verification unverified 1
$script:stored.expiresAt = $now - 1
Test-Verification '' 1
$boot = $now - 1000000
$lateAt = $now - 1000
$command.expiresAt = $lateAt + 86400000
$null = Register-UpdateVerifier $command 'https://test.invalid' $sessionId @{} $false $lateAt
if ($script:stored.createdAt -ne $lateAt -or $script:stored.expiresAt -ne $lateAt + 86400000 -or
    $script:stored.allowMultipleRestarts) { throw 'Late approval changed restart scope or deadline' }
Write-Output 'Mock verifier registration, boot checks, retries and cleanup passed.'
