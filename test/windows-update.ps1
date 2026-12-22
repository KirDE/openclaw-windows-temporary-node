# Isolated contract tests. Parse the client and load only the update functions.
# No client bootstrap, real COM object, network, install or reboot is used.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$tokens = $null
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile(
    (Resolve-Path "$PSScriptRoot/../Connect-TemporaryPowerShell.ps1"), [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors | Out-String) }
foreach ($name in 'Get-ClientText', 'Confirm-UpdateScope', 'Get-WindowsUpdateItem', 'Assert-WindowsUpdateReady', 'Invoke-ApprovedWindowsUpdate', 'Invoke-ApprovedUpdateRestart') {
    $definition = $ast.Find({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name
    }, $true)
    . ([scriptblock]::Create($definition.Extent.Text))
}

$text = Get-ClientText -Name en

$mockFolder = [pscustomobject]@{}
$mockFolder | Add-Member ScriptMethod DeleteTask {
    param($name, $flags)
    $script:deleted++
}
function Register-UpdateVerifier {
    param($Command, $Base, $SessionId, $Headers)
    if ($case -eq 'probeFailed') { throw 'Readiness failure' }
    return @{ folder = $mockFolder; name = $Command.id }
}
function Test-LocalConsole { return $case -ne 'redirected' }
function Get-LocalVerifierPath { return 'mock' }
function Read-Host {
    $script:prompts++
    if ($case -eq 'oldConsent') { return 'INSTALL AND RESTART' }
    if ($case -in 'deny', 'declineStartup') { return 'YES' }
    return 'INSTALL'
}
function Invoke-RelayJson {
    param($Method, $Uri, $Headers, $Body)
    $script:approvals++
    if ($Method -ne 'POST' -or $Uri -ne 'https://test.invalid/v1/windows-update/start?session=test' -or
        $Body.commandId -ne $command.id -or $Body.updateId -ne $command.updateId -or
        $Body.revision -ne $command.revision -or $Body.Count -ne 3) { throw 'Unexpected request' }
    if ($case -eq 'revoked') { throw 'Session revoked' }
    if ($case -eq 'wrongAck') { return @{ commandId = 'wrong'; expiresAt = $command.expiresAt } }
    if ($case -eq 'busyAfterApproval') { $fakeInstaller.IsBusy = $true }
    return @{ commandId = $command.id; expiresAt = $command.expiresAt }
}
function New-Object {
    param($ComObject)
    switch ($ComObject) {
        'Microsoft.Update.Session' { return $fakeSession }
        'Microsoft.Update.SystemInfo' { return @{ RebootRequired = $case -eq 'pending' -or ($case -eq 'systemOnly' -and $script:installs -gt 0) } }
        'Microsoft.Update.UpdateColl' { return ,([Collections.ArrayList]@()) }
        default { throw 'Unexpected COM object' }
    }
}

$fakeSession = [pscustomobject]@{}
$fakeSession | Add-Member ScriptMethod CreateUpdateInstaller { return $fakeInstaller }
$fakeSession | Add-Member ScriptMethod CreateUpdateSearcher { return $fakeSearcher }
$fakeSearcher = [pscustomobject]@{ Online = $true; CanAutomaticallyUpgradeService = $true; ServerSelection = 0 }
$fakeSearcher | Add-Member ScriptMethod Search {
    param($criteria)
    $script:searches++
    $installed = $script:installs -eq 1
    if ($this.Online -or $this.CanAutomaticallyUpgradeService -or $this.ServerSelection -ne 2 -or
        $criteria -ne "UpdateID='$($command.updateId)' and RevisionNumber=42 and Type='Software' and IsInstalled=$([int]$installed)") {
        throw 'Unexpected search'
    }
    $revision = if (($case -eq 'changed' -and $script:searches -eq 2) -or
        ($case -eq 'mismatch' -and $installed)) { 43 } else { 42 }
    $item = [pscustomobject]@{
        Identity = @{ UpdateID = $command.updateId; RevisionNumber = $revision }
        IsInstalled = $installed
        Type = 1
        IsHidden = $false
        Title = 'Mock update'
        RebootRequired = $false
        CanRequireSource = $false
        IsDownloaded = $case -ne 'uncached'
        EulaAccepted = $case -ne 'eula'
        InstallationBehavior = @{ CanRequestUserInput = $false }
    }
    $items = [Collections.ArrayList]@($item)
    if ($case -eq 'ambiguous') { [void]$items.Add($item) }
    return @{ ResultCode = 2; Updates = $items }
}
$fakeInstaller = [pscustomobject]@{
    Updates = $null; IsBusy = $false; RebootRequiredBeforeInstallation = $false; AllowSourcePrompts = $true
}
$fakeInstaller | Add-Member ScriptMethod Install {
    $script:installs++
    if ($script:approvals -ne 1 -or $script:prompts -ne 1 -or $this.AllowSourcePrompts -or
        $this.Updates.Count -ne 1 -or $this.Updates[0].Identity.UpdateID -ne $command.updateId) {
        throw 'Invalid installation'
    }
    $result = [pscustomobject]@{ ResultCode = 2; HResult = 0; RebootRequired = $case -eq 'restart' }
    if ($case -eq 'hresult') { $result.HResult = -1 }
    $result | Add-Member ScriptMethod GetUpdateResult {
        param($index)
        if ($index -ne 0) { throw 'Unexpected item' }
        $code = if ($case -eq 'partial') { 3 } else { 2 }
        return @{ ResultCode = $code; HResult = 0; RebootRequired = $case -eq 'itemRestart' }
    }
    return $result
}

function Test-Scenario {
    param($Case, $Expected, $PromptsExpected = 0, $StartsExpected = 0, $InstallsExpected = 0)
    $script:deleted = $script:installs = $script:prompts = $script:approvals = $script:searches = 0
    $fakeInstaller.IsBusy = $false
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    $command = [pscustomobject]@{
        id = 'a' * 24
        kind = 'windows-update'
        updateId = '12345678-9abc-4def-8123-456789012345'
        revision = 42
        createdAt = $now - 1000
        expiresAt = $now + 60000
    }
    if ($case -eq 'expired') { $command.expiresAt = $now }
    if ($case -eq 'oversize') { $command.expiresAt = $now + 86400000 }
    if ($case -eq 'extra') { $command | Add-Member NoteProperty script 'unexpected' }
    if ($case -eq 'remoteRestart') { $command | Add-Member NoteProperty allowRestart $true }
    if ($case -eq 'invalid') { $command.updateId = "bad' or IsInstalled=0" }
    $consent = $null
    if ($case -in 'declineStartup', 'oldConsent') {
        try {
            $null = Confirm-UpdateScope $command.updateId 42 $true 'https://test.invalid' 6>$null
            throw 'Unexpected approval'
        }
        catch {
            if ($_.Exception.Message -ne 'Initial Windows Update approval declined.' -or $script:prompts -ne 1) { throw }
        }
        return
    }
    if ($case -in 'startup', 'differentRevision', 'differentId', 'shortConsent') {
        $consent = Confirm-UpdateScope $command.updateId 42 $true 'https://test.invalid' 6>$null
        $command.expiresAt = $consent.until
        $command.createdAt = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        if ($command.expiresAt -lt $now + 86400000 -or $consent.allowMultipleRestarts) { throw 'Incorrect installation scope' }
        if ($case -eq 'differentRevision') { $consent.revision++ }
        if ($case -eq 'differentId') { $consent.updateId = '12345678-9abc-4def-8123-456789012346' }
        if ($case -eq 'shortConsent') { $consent.until = $now }
    }
    $outcome = Invoke-ApprovedWindowsUpdate $command ($case -ne 'standard') 'https://test.invalid' 'test' @{} $consent 6>$null 3>$null
    if ($script:deleted -ne [int]($StartsExpected -gt 0 -and $Expected -ne 'reboot_required')) {
        throw "$case failed to retain only a pending reboot verifier"
    }
    if ($outcome.status -ne $Expected -or $outcome.commandId -ne $command.id -or $outcome.Count -ne 2 -or
        $script:installs -ne $InstallsExpected -or $script:prompts -ne $PromptsExpected -or
        $script:approvals -ne $StartsExpected) {
        throw "$case returned $($outcome.status), prompts $script:prompts, approvals $script:approvals, installs $script:installs"
    }
}

foreach ($testCase in 'standard', 'redirected', 'expired', 'oversize', 'extra', 'remoteRestart', 'invalid', 'uncached', 'pending', 'eula', 'ambiguous') {
    Test-Scenario $testCase not_ready
}
Test-Scenario deny denied 1
Test-Scenario declineStartup denied 1
Test-Scenario oldConsent denied 1
Test-Scenario startup verified 1 1 1
Test-Scenario differentRevision denied 1
Test-Scenario differentId denied 1
Test-Scenario shortConsent denied 1
Test-Scenario probeFailed not_ready 1
Test-Scenario changed not_ready 1
Test-Scenario revoked not_ready 1 1
Test-Scenario wrongAck not_ready 1 1
Test-Scenario busyAfterApproval not_ready 1 1
Test-Scenario partial failed 1 1 1
Test-Scenario hresult failed 1 1 1
Test-Scenario restart reboot_required 1 1 1
Test-Scenario itemRestart reboot_required 1 1 1
Test-Scenario mismatch unverified 1 1 1
Test-Scenario success verified 1 1 1
Write-Output 'Windows Update mock scenarios passed.'

# Exercise the real polling loop in trusted mode with only in-memory endpoints.
$pollLoop = $ast.EndBlock.Statements[-1]
if ($pollLoop -isnot [System.Management.Automation.Language.TryStatementAst]) { throw 'Missing client loop' }
$loop = [scriptblock]::Create($pollLoop.Extent.Text)
function Start-Job { throw 'Script execution is forbidden in this test' }
function Start-Sleep { throw 'Unexpected poll retry' }
function Invoke-RelayJson {
    param($Method, $Uri, $Headers, $Body)
    if ($Uri -eq "$base/v1/commands?session=test" -and $Method -eq 'GET') {
        $script:polls++
        if ($script:polls -gt 1) { throw 'Repeated poll' }
        return $proposal
    }
    if ($Uri -eq "$base/v1/results?session=test" -and $Method -eq 'POST') {
        $script:reported = $Body
        if ($failReport) { throw 'Report failed' }
        return
    }
    if ($Uri -eq "$base/v1/close?session=test" -and $Method -eq 'POST') {
        $script:closed++
        return
    }
    throw 'Unexpected endpoint'
}

foreach ($failReport in $false, $true) {
    $case = 'deny'
    $script:polls = $script:closed = $script:prompts = $script:installs = 0
    $script:reported = $null
    $base = 'https://test.invalid'
    $sessionId = 'test'
    $clientToken = 'mock'
    $headers = @{}
    $isAdmin = $true
    $requiresApproval = $false
    $pollSeconds = 1
    $updateConsent = $null
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    $proposal = [pscustomobject]@{
        id = 'a' * 24
        kind = 'windows-update'
        updateId = '12345678-9abc-4def-8123-456789012345'
        revision = 42
        createdAt = $now - 1000
        expiresAt = $now + 60000
    }
    try { & $loop 6>$null 3>$null }
    catch {
        if (-not $failReport -or $_.Exception.Message -ne 'Report failed') { throw }
    }
    if ($script:reported.status -ne 'denied' -or $script:prompts -ne 1 -or $script:installs -ne 0 -or
        $script:polls -ne 1 -or $script:closed -ne [int]$failReport) { throw 'Trusted session did not fail closed' }
}
Write-Output 'Trusted session approval and cleanup passed.'

# Inspect the one native call as text only. Never load the production restart
# function into this test process, even on Windows CI.
$native = $ast.Find({
    param($node)
    $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Request-LocalWindowsRestart'
}, $true)
if ($native.Body.EndBlock.Statements[0].Extent.Text -cne "& (Join-Path ([Environment]::SystemDirectory) 'shutdown.exe') /r /t 0") {
    throw 'Only the fixed local, non-forcing Windows restart is allowed.'
}

$source = $ast.Extent.Text
$start = $source.IndexOf('$updateConsent = Confirm-UpdateScope', [StringComparison]::Ordinal)
$end = $source.IndexOf('if ($CreateShortcut)', [StringComparison]::Ordinal)
$startup = [scriptblock]::Create($source.Substring($start, $end - $start))
$noticePath = (Resolve-Path "$PSScriptRoot/../Verify-WindowsUpdate.ps1").Path
function Test-ForegroundRestart {
    param([string]$Scenario, [string]$Expected)

    function Get-LocalVerifierPath { return $noticePath }
    $case = 'restart'
    if ($Scenario -in 'success', 'systemOnly', 'itemRestart') { $case = $Scenario }
    $script:deleted = $script:installs = $script:prompts = $script:approvals = $script:searches = 0
    $fakeInstaller.IsBusy = $false
    $events = [Collections.Generic.List[string]]::new()
    $posts = [Collections.Generic.List[string]]::new()
    $sessionId = 'test'
    $base = 'https://test.invalid'
    $clientToken = 'mock'
    $headers = @{}
    $isAdmin = $true
    $pollSeconds = 2
    $clientInfo = @{}
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    $updateId = '12345678-9abc-4def-8123-456789012345'
    $revision = 42
    $proposal = [pscustomobject]@{
        id = 'a' * 24
        kind = 'windows-update'
        updateId = $updateId
        revision = $revision
        createdAt = $now - 1000
        expiresAt = $now + 600000
    }
    $command = $proposal
    function Read-Host {
        $script:prompts++
        if ($script:prompts -ne 1) { throw 'Unexpected prompt' }
        if ($Scenario -in 'installOnly', 'lateConsent') { return 'INSTALL' }
        return 'INSTALL AND ALLOW MULTIPLE RESTARTS'
    }
    function Register-UpdateVerifier {
        param($Command, $Base, $SessionId, $Headers, $AllowMultipleRestarts, $ConsentedAt)
        if ($AllowMultipleRestarts -ne ($Scenario -notin 'installOnly', 'lateConsent') -or
            ($Scenario -eq 'lateConsent' -and $Command.expiresAt -ne $ConsentedAt + 86400000)) { throw 'Wrong task scope' }
        $events.Add('probe')
        $folder = [pscustomobject]@{}
        $folder | Add-Member ScriptMethod DeleteTask { $script:deleted++ }
        $folder | Add-Member ScriptMethod GetTask {
            param($name)
            $events.Add('check')
            $xml = if ($Scenario -eq 'changedTask') { 'replacement' } else { 'original' }
            return @{ Enabled = $Scenario -ne 'disabled'; State = 3; LastTaskResult = 0; Definition = @{ XmlText = $xml } }
        }
        return @{ folder = $folder; name = "Temporary-WindowsUpdate-$($Command.id)"; xml = 'original'; file = $noticePath }
    }
    function Start-Sleep {
        param($Seconds)
        if ($Seconds -eq 30) {
            $events.Add('warning')
            if ($Scenario -eq 'changedLogon') { $sessions[1].Logon++ }
            if ($Scenario -eq 'changedUser') { $sessions[1].User = 'new' }
            if ($Scenario -eq 'lockDuringWarning') { $sessions[0].Flags = 0 }
            if ($Scenario -eq 'expired') { $proposal.expiresAt = $now - 1 }
        }
        elseif ($Seconds -eq 2) { $events.Add('retry') }
        else { throw 'Unexpected delay' }
        if ($events.Count -gt 15) { throw 'Retry loop' }
    }
    function Request-LocalWindowsRestart {
        $events.Add('restart')
        if ($Scenario -eq 'blocked') { throw 'Application blocked restart' }
    }
    function Invoke-RelayJson {
        param($Method, $Uri, $Headers, $Body)
        if ($Method -eq 'GET' -and $Uri -eq "$base/v1/commands?session=test") {
            $events.Add('get')
            if ($Scenario -eq 'lostGet' -and $events.Count -eq 1) { throw [Net.WebException]::new('GET lost') }
            return $proposal
        }
        if ($Method -ne 'POST') { throw 'Unexpected method' }
        if ($Uri -eq "$base/v1/windows-update/start?session=test") {
            $events.Add('start')
            $script:approvals++
            return @{ commandId = $proposal.id; expiresAt = $proposal.expiresAt }
        }
        if ($Uri -eq "$base/v1/close?session=test") { $events.Add('close'); return }
        if ($Uri -ne "$base/v1/results?session=test") { throw 'Unexpected POST' }
        $events.Add('post')
        $posts.Add(($Body | ConvertTo-Json -Compress))
        if ($Scenario -eq 'disconnectDuringAck' -and $posts.Count -eq 2) { $sessions[1].State = 4 }
        if ($Scenario -eq 'joinDuringAck' -and $posts.Count -eq 2) {
            $sessions.Add([pscustomobject]@{ Id = 4; State = 0; Flags = 1; Logon = 45; Connect = 46; Disconnect = 0; User = 'new' })
        }
        if ($Scenario -eq 'badReceipt' -and $posts.Count -eq 2) { return [pscustomobject]@{ ok = 'true' } }
        if ($Scenario -eq 'lostAck' -and $posts.Count -eq 1) { throw [TimeoutException]::new('Lost ACK') }
        if ($Scenario -eq 'rejected' -or ($Scenario -eq 'revoked' -and $posts.Count -eq 2)) {
            $errorResponse = [Exception]::new('Revoked')
            $errorResponse | Add-Member NoteProperty Response ([pscustomobject]@{ StatusCode = 401 })
            throw $errorResponse
        }
        return [pscustomobject]@{ ok = $true }
    }

    if ($Scenario -eq 'lateConsent') { $updateConsent = $null }
    else {
        . $startup 6>$null
        $proposal.expiresAt = $updateConsent.until
        $proposal.createdAt = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        if ($clientInfo.updateConsent.Count -ne 3 -or $clientInfo.updateConsent.ContainsKey('allowMultipleRestarts')) {
            throw 'Restart consent sent to the Gateway'
        }
    }
    # Startup imports the real notification helpers only. Replace every
    # native boundary before running the foreground loop.
    if ((Test-Path Function:Request-ServicingRestart) -or (Test-Path Function:Invoke-UpdateVerification)) {
        throw 'Notification import exposed the boot entry point'
    }
    $sessions = [Collections.Generic.List[object]]::new()
    $sessions.Add([pscustomobject]@{ Id = 1; State = 0; Flags = 1; Logon = 10; Connect = 11; Disconnect = 0; User = 'alice' })
    $sessions.Add([pscustomobject]@{ Id = 3; State = 0; Flags = 1; Logon = 12; Connect = 13; Disconnect = 0; User = 'bob' })
    if ($Scenario -eq 'locked') { $sessions[0].Flags = 0 }
    if ($Scenario -eq 'disconnected') { $sessions[1].State = 4 }
    if ($Scenario -eq 'unknownUser') { $sessions[1].User = '' }
    function Get-ConsoleSessionId {
        if ($Scenario -eq 'missingConsole') { return 7 }
        return 1
    }
    function Get-CimInstance {
        param($ClassName, $Filter)
        if ($ClassName -eq 'Win32_ComputerSystem') {
            if ($Scenario -eq 'noUsers') { return @{ UserName = $null } }
            return @{ UserName = 'alice' }
        }
        if ($ClassName -in 'Win32_UserProfile', 'Win32_LogonSession') { return }
        if ($ClassName -ne 'Win32_Process' -or $Filter -ne "Name='winlogon.exe'") { throw 'Unexpected desktop query' }
        for ($i = $sessions.Count - 1; $i -ge 0; $i--) {
            [pscustomobject]@{ SessionId = [uint32]$sessions[$i].Id }
        }
    }
    function Get-LocalDesktop {
        param([uint32]$Id)
        if ($Scenario -eq 'queryDenied') { throw 'Cannot inspect session' }
        return $sessions | Where-Object Id -eq $Id
    }
    function Send-LocalNotice {
        param([uint32]$Id, [string]$Message)
        if (-not $Message.Contains($proposal.updateId) -or $Message -notmatch 'revision 42' -or
            $Message -notmatch '30 seconds' -or $Message -match 'wu_|Bearer') { throw 'Wrong notice' }
        $events.Add("notice-$Id")
        if ($Scenario -eq 'noticeDenied') { throw 'Message denied' }
        if ($Scenario -eq 'invalidNoticeResult') { return 'false' }
        return -not ($Scenario -eq 'partial' -and $Id -eq 3)
    }
    try { & $loop 6>$null 3>$null }
    catch {
        if ($Scenario -ne 'rejected' -or $_.Exception.Message -notmatch 'revoked') { throw }
    }
    if (($events -join ' ') -ne $Expected -or $script:prompts -ne 1 -or $script:installs -ne 1 -or $script:approvals -ne 1) {
        throw "$Scenario got [$events], prompts $script:prompts, installs $script:installs, approvals $script:approvals"
    }
    foreach ($post in $posts) {
        if ($post -cne $posts[0]) { throw 'Changed result during restart confirmation' }
    }
}

foreach ($scenarioName in 'locked', 'disconnected', 'unknownUser', 'queryDenied', 'missingConsole', 'noUsers') {
    Test-ForegroundRestart $scenarioName 'get probe start post'
}
Test-ForegroundRestart noticeDenied 'get probe start post notice-1'
Test-ForegroundRestart invalidNoticeResult 'get probe start post notice-1'
Test-ForegroundRestart partial 'get probe start post notice-1 notice-3'
Test-ForegroundRestart changedLogon 'get probe start post notice-1 notice-3 warning'
Test-ForegroundRestart changedUser 'get probe start post notice-1 notice-3 warning'
Test-ForegroundRestart lockDuringWarning 'get probe start post notice-1 notice-3 warning'
Test-ForegroundRestart disconnectDuringAck 'get probe start post notice-1 notice-3 warning post check'
Test-ForegroundRestart joinDuringAck 'get probe start post notice-1 notice-3 warning post check'
Test-ForegroundRestart lostGet 'get retry get probe start post notice-1 notice-3 warning post check restart'
Test-ForegroundRestart lostAck 'get probe start post retry post notice-1 notice-3 warning post check restart'
Test-ForegroundRestart itemRestart 'get probe start post notice-1 notice-3 warning post check restart'
Test-ForegroundRestart blocked 'get probe start post notice-1 notice-3 warning post check restart'
Test-ForegroundRestart installOnly 'get probe start post'
Test-ForegroundRestart lateConsent 'get probe start post'
Test-ForegroundRestart systemOnly 'get probe start post'
Test-ForegroundRestart success 'get probe start post'
Test-ForegroundRestart rejected 'get probe start post close'
Test-ForegroundRestart revoked 'get probe start post notice-1 notice-3 warning post'
Test-ForegroundRestart badReceipt 'get probe start post notice-1 notice-3 warning post'
Test-ForegroundRestart expired 'get probe start post notice-1 notice-3 warning'
Test-ForegroundRestart disabled 'get probe start post notice-1 notice-3 warning post check'
Test-ForegroundRestart changedTask 'get probe start post notice-1 notice-3 warning post check'
Write-Output 'Local restart consent, delivery, readiness and cancellation passed.'
