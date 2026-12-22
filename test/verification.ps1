# Exercise registration and the read-only verifier without running either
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
    throw 'Verifier must remain read-only'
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
. Import-TestFunction $worker @('Get-VerificationStatus', 'Invoke-UpdateVerification')

$now = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
$boot = $now - 1000000
$command = [pscustomobject]@{
    id = 'a' * 24
    updateId = '12345678-9abc-4def-8123-456789012345'
    revision = 42
    createdAt = $now - 100000
    expiresAt = $now + 3600000
}
function Get-CimInstance { return @{ LastBootUpTime = [DateTimeOffset]::FromUnixTimeMilliseconds($script:boot) } }
function Get-LocalVerifierPath { return 'C:\Reviewed\Verify-WindowsUpdate.ps1' }
function Join-Path { param($Path, $ChildPath) return $ChildPath }
function Start-Sleep {}
function Invoke-RelayJson {
    param($Method, $Uri, $Headers, $Body)
    if ($Method -ne 'POST' -or $Uri -ne "https://test.invalid/v1/windows-update/prepare?session=$sessionId" -or
        $Body.bootAt -ne $script:boot -or $Body.Count -ne 4) { throw 'Unexpected preparation' }
    return @{ commandId = $command.id; expiresAt = $command.expiresAt; proof = 'wu_' + ('a' * 64) }
}
function Protect-UpdateScope {
    param($Scope)
    if ($Scope.Count -ne 9 -or ($Scope | ConvertTo-Json) -match 'Authorization|Bearer|password') {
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
$wua | Add-Member ScriptMethod Search {
    param($query)
    if ($this.Online -or $this.ServerSelection -ne 2 -or $this.CanAutomaticallyUpgradeService -or
        $query -ne "UpdateID='$($command.updateId)' and RevisionNumber=42 and Type='Software' and IsInstalled=$([int]$installed)") {
        throw 'Unexpected catalog request'
    }
    $items = [Collections.ArrayList]@()
    if (-not $missing) {
        [void]$items.Add(@{
            Identity = @{ UpdateID = $command.updateId; RevisionNumber = $revision }
            IsInstalled = $installed
            Type = 1
            RebootRequired = $false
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
$service | Add-Member ScriptMethod GetTask { return @{} }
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
$pending = $false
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
Write-Output 'Mock verifier registration, boot checks, retries and cleanup passed.'
