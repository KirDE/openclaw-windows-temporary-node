# Exercise the real enrollment, command and cleanup loop without Windows APIs,
# network requests, user input, jobs or timers.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$source = Get-Content (Join-Path $PSScriptRoot '../Connect-TemporaryPowerShell.ps1') -Raw
$tokens = $null
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseInput($source, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors | Out-String) }
$definition = $ast.Find({
    param($node)
    $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Get-ClientText'
}, $true)
. ([ScriptBlock]::Create($definition.Extent.Text))
$text = Get-ClientText -Name en
$start = $source.IndexOf('$enrollment = $null', [StringComparison]::Ordinal)
$client = [ScriptBlock]::Create($source.Substring($start))

function Invoke-DeliveryTest {
    param(
        [string[]]$Replies,
        [string]$Expected,
        [string]$Answer = 'YES',
        [bool]$Approval = $true,
        [switch]$ExpireDuringWait,
        [switch]$NoExpiry
    )
    $base = 'https://relay.invalid'
    $clientInfo = @{}
    $isAdmin = $false
    $joinCode = 'fixture'
    $events = [Collections.Generic.List[string]]::new()
    $posts = [Collections.Generic.List[string]]::new()
    $session = [pscustomobject]@{
        sessionId = 'test'
        clientToken = 'fixture'
        requiresApproval = $Approval
        expiresAt = [DateTimeOffset]::UtcNow.AddMinutes(5).ToUnixTimeMilliseconds()
        pollSeconds = 2
    }
    if ($NoExpiry) { $session.expiresAt = $null }

    function Read-Host { $events.Add('prompt'); return $Answer }
    function Start-Job { $events.Add('run'); return @{ State = 'Completed' } }
    function Wait-Job { return $true }
    function Receive-Job { return 'sample output' }
    function Remove-Job {}
    function Start-Sleep {
        param($Seconds)
        if ($Seconds -lt 1 -or $Seconds -gt 30 -or $events.Count -gt 20) { throw 'Unexpected retry loop' }
        $events.Add('wait')
        if ($ExpireDuringWait) { $session.expiresAt = 1 }
    }
    function Invoke-RelayJson {
        param($Method, $Uri, $Headers, $Body)
        if ($Uri -eq "$base/v1/enroll") {
            $events.Add('enroll')
            return $session
        }
        if ($Headers.Authorization -ne 'Bearer fixture') { throw 'Wrong session credential' }
        if ($Uri -eq "$base/v1/close?session=test") { $events.Add('close'); return }
        if ($Method -eq 'GET' -and $Uri -eq "$base/v1/commands?session=test") {
            $events.Add('poll')
            if (!$posts.Count) {
                return [pscustomobject]@{ id = 'command'; script = "'sample output'"; timeoutSeconds = 5 }
            }
            $reply = '401' # End a successful test through normal session revocation.
        }
        elseif ($Method -eq 'POST' -and $Uri -eq "$base/v1/results?session=test") {
            $events.Add('post')
            $posts.Add(($Body | ConvertTo-Json -Compress))
            $reply = $Replies[$posts.Count - 1]
            if ($reply -eq 'ok') { return [pscustomobject]@{ ok = $true } }
            if ($reply -eq 'empty') { return }
            if ($reply -eq 'offline') { throw [Net.WebException]::new('Connection lost') }
            if ($reply -eq 'timeout') { throw [TimeoutException]::new('Request timed out') }
            if ($reply -eq 'local') { throw 'Local error' }
        }
        else { throw 'Unexpected request' }
        $failure = [Exception]::new('Relay error')
        $failure | Add-Member NoteProperty Response ([pscustomobject]@{ StatusCode = [int]$reply })
        throw $failure
    }

    $failureMessage = ''
    try { & $client 3>$null 6>$null }
    catch { $failureMessage = $_.Exception.Message }
    if (($events -join ' ') -ne $Expected) {
        throw "Expected [$Expected], got [$events]. $failureMessage"
    }
    $first = $posts[0] | ConvertFrom-Json
    $status = if ($Answer -ceq 'YES') { 'ok' } else { 'denied' }
    if ($first.commandId -ne 'command' -or $first.status -ne $status) { throw 'Wrong result' }
    if ($status -eq 'ok' -and $first.output.Trim() -ne 'sample output') { throw 'Wrong output' }
    foreach ($post in $posts) {
        if ($post -cne $posts[0]) { throw 'Result changed during retry' }
    }
}

Invoke-DeliveryTest -Replies ok -Expected 'enroll poll prompt run post poll close'
Invoke-DeliveryTest -Replies offline,503,ok -Expected 'enroll poll prompt run post wait post wait post poll close'
Invoke-DeliveryTest -Replies timeout,408,429,ok -Expected 'enroll poll prompt run post wait post wait post wait post poll close'
Invoke-DeliveryTest -Answer 'NO' -Replies offline,ok -Expected 'enroll poll prompt post wait post poll close'
Invoke-DeliveryTest -Replies empty,ok -Expected 'enroll poll prompt run post wait post poll close'
foreach ($code in '400','401','403','404') {
    Invoke-DeliveryTest -Replies offline,$code -Expected 'enroll poll prompt run post wait post close'
}
Invoke-DeliveryTest -ExpireDuringWait -Replies offline -Expected 'enroll poll prompt run post wait close'
Invoke-DeliveryTest -Replies local -Expected 'enroll poll prompt run post close'
Invoke-DeliveryTest -NoExpiry -Replies offline -Expected 'enroll poll prompt run post close'
Invoke-DeliveryTest -Approval $false -Replies offline -Expected 'enroll poll run post close'
Invoke-DeliveryTest -Approval $false -NoExpiry -Replies offline -Expected 'enroll poll run post close'

# Run the real foreground loop with a stub for the approved installation.
# The receipt survives loss of its ACK, even though saving it ends the session.
function Invoke-RebootDeliveryTest {
    param([string]$Loss, [bool]$Trusted = $true)

    $base = 'https://relay.invalid'
    $clientInfo = @{}
    $isAdmin = $true
    $joinCode = 'fixture'
    $updateConsent = @{}
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    $session = [pscustomobject]@{
        sessionId = 'test'
        clientToken = 'fixture'
        requiresApproval = -not $Trusted
        expiresAt = if ($Trusted) { $null } else { $now + 120000 }
        pollSeconds = 2
    }
    $update = [pscustomobject]@{ id = 'a' * 24; kind = 'windows-update'; expiresAt = $now + 60000 }
    $events = [Collections.Generic.List[string]]::new()
    $posts = [Collections.Generic.List[string]]::new()
    $state = @{ saved = 0 }
    function Read-Host { throw 'Unexpected second prompt' }
    function Invoke-ApprovedWindowsUpdate {
        param($Command, $IsAdmin, $Base, $SessionId, $Headers, $Consent)
        $events.Add('install')
        return @{ commandId = $Command.id; status = 'reboot_required' }
    }
    function Start-Sleep {
        param($Seconds)
        if ($Seconds -ne 2 -or $posts.Count -ne 1) { throw 'Unexpected wait' }
        $events.Add('wait')
        if ($Loss -eq 'expired') { $update.expiresAt = 1 }
    }
    function Invoke-RelayJson {
        param($Method, $Uri, $Headers, $Body)
        if ($Uri -eq "$base/v1/enroll") { return $session }
        if ($Headers.Authorization -ne 'Bearer fixture') { throw 'Changed credential' }
        if ($Uri -eq "$base/v1/commands?session=test" -and $Method -eq 'GET') {
            $events.Add('poll')
            if ($events.Count -gt 1) { throw 'Unexpected poll' }
            return $update
        }
        if ($Uri -eq "$base/v1/close?session=test") { $events.Add('close'); return }
        if ($Uri -ne "$base/v1/results?session=test" -or $Method -ne 'POST') { throw 'Unexpected HTTP call' }
        $events.Add('post')
        $posts.Add(($Body | ConvertTo-Json -Compress))
        if ($posts.Count -eq 1) {
            if ($Loss -eq 'after') { $state.saved++; throw [TimeoutException]::new('ACK lost') }
            if ($Loss -eq 'empty') { return }
            throw [Net.WebException]::new('Request lost')
        }
        if ($Loss -eq 'revoked') {
            $failure = [Exception]::new('Revoked')
            $failure | Add-Member NoteProperty Response ([pscustomobject]@{ StatusCode = 401 })
            throw $failure
        }
        if (!$state.saved) { $state.saved++ }
        return [pscustomobject]@{ ok = $true }
    }

    $failureMessage = ''
    try { & $client 3>$null 6>$null }
    catch { $failureMessage = $_.Exception.Message }
    $expected = 'poll install post wait post'
    if ($Loss -eq 'expired') { $expected = 'poll install post wait close' }
    if ($Loss -eq 'revoked') { $expected += ' close' }
    $stopped = $Loss -in 'expired', 'revoked'
    if (($events -join ' ') -ne $expected -or $state.saved -ne [int](-not $stopped) -or
        [bool]$failureMessage -ne $stopped) {
        throw "$Loss, trusted=$Trusted, events [$events], saved $($state.saved). $failureMessage"
    }
    $first = $posts[0] | ConvertFrom-Json
    if ($first.status -ne 'reboot_required' -or $first.commandId -ne $update.id) { throw 'Wrong handoff' }
    foreach ($post in $posts) {
        if ($post -cne $posts[0]) { throw 'Changed handoff' }
    }
}

foreach ($trusted in $true, $false) {
    foreach ($loss in 'before', 'after', 'empty', 'expired', 'revoked') {
        Invoke-RebootDeliveryTest -Loss $loss -Trusted $trusted
    }
}
