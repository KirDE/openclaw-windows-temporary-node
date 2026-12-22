# Texts, code entry and the desktop shortcut. No network, prompt or real desktop.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$path = Join-Path $PSScriptRoot '../Connect-TemporaryPowerShell.ps1'
$source = [IO.File]::ReadAllText((Resolve-Path $path).ProviderPath)
if ($source -cmatch '[^\x00-\x7F]') { throw 'The client must stay pure ASCII for Windows PowerShell 5.1.' }
$tokens = $null
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseInput($source, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors | Out-String) }
foreach ($name in 'Get-ClientText', 'Save-SupportShortcut') {
    $definition = $ast.Find({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name
    }, $true)
    . ([ScriptBlock]::Create($definition.Extent.Text))
}

# Every language has the same keys and placeholders.
$english = Get-ClientText -Name en
foreach ($language in 'de', 'ru') {
    $other = Get-ClientText -Name $language
    if (Compare-Object @($english.Keys) @($other.Keys)) { throw "Different keys: $language" }
    foreach ($key in $english.Keys) {
        $expected = @([regex]::Matches($english[$key], '\{\d\}') | ForEach-Object { $_.Value }) -join ' '
        $actual = @([regex]::Matches($other[$key], '\{\d\}') | ForEach-Object { $_.Value }) -join ' '
        if ($expected -cne $actual -or $other[$key].Contains('\')) { throw "Broken text: $language $key" }
    }
}
$russianYes = [string][char]0x0414 + [char]0x0410
if ((Get-ClientText -Name ru).yes -cne $russianYes -or (Get-ClientText -Name de).yes -cne 'JA') { throw 'Wrong approval word' }
if ((Get-ClientText -Name fr).yes -cne 'YES') { throw 'Unknown languages must fall back to English' }

# Code entry: three tries, and no retry when a new code cannot help.
$enroll = $source.Substring($source.IndexOf('if (-not $JoinCode)', [StringComparison]::Ordinal))
$enroll = $enroll.Substring(0, $enroll.IndexOf('$sessionId = [string]', [StringComparison]::Ordinal))
$enroll = [ScriptBlock]::Create($enroll + '; $enrollment')
function Test-CodeEntry {
    param([string[]]$Replies, [int]$Prompts, [string]$Failure, $Consent, [string]$JoinCode)
    $text = $english
    $base = 'https://relay.invalid'
    $clientInfo = @{}
    $updateConsent = $Consent
    $count = @{ prompts = 0; posts = 0 }
    function Read-SupportCode { $count.prompts++; return "code $($count.prompts)" }
    function Invoke-RelayJson {
        param($Method, $Uri, $Body)
        if ($Method -ne 'POST' -or $Uri -ne "$base/v1/enroll" -or 
            $Body.joinCode -ne $(if ($count.prompts) { "code $($count.prompts)" } else { 'from command' })) { throw 'Bad request' }
        $reply = $Replies[$count.posts++]
        if ($reply -eq 'ok') { return @{ sessionId = 'test' } }
        $exception = [Exception]::new("status $reply")
        if ($reply -ne 'offline') { $exception | Add-Member NoteProperty Response ([pscustomobject]@{ StatusCode = [int]$reply }) }
        throw $exception
    }
    $message = ''
    $result = $null
    try { $result = & $enroll 3>$null } catch { $message = $_.Exception.Message }
    if ($count.prompts -ne $Prompts -or $count.posts -ne $Replies.Count -or $message -cne $Failure -or
        ($null -eq $result) -ne [bool]$Failure) { throw "Code entry [$Replies]: $($count.prompts) prompts, '$message'" }
}
Test-CodeEntry -Replies ok -Prompts 1
Test-CodeEntry -Replies 400, 400, ok -Prompts 3
Test-CodeEntry -Replies 400, 400, 400 -Prompts 3 -Failure $english.codeRejected
Test-CodeEntry -JoinCode 'from command' -Replies ok -Prompts 0
Test-CodeEntry -JoinCode 'from command' -Replies 400, ok -Prompts 1
Test-CodeEntry -JoinCode 'from command' -Replies 400, 400, 400 -Prompts 2 -Failure $english.codeRejected
Test-CodeEntry -Replies 400, 429 -Prompts 2 -Failure $english.codeBlocked
Test-CodeEntry -Replies offline -Prompts 1 -Failure ($english.noConnection -f 'status offline')
Test-CodeEntry -Replies 400 -Prompts 1 -Consent @{ revision = 1 } -Failure 'status 400'

if ($env:OS -ne 'Windows_NT') { return }

$folder = Join-Path ([IO.Path]::GetTempPath()) ([Guid]::NewGuid().ToString())
$null = New-Item -ItemType Directory -Path $folder
try {
    $relay = 'https://gateway.example.com:8443/temporary-powershell'
    foreach ($bad in 'http://gateway.example.com', "$relay'; calc; '", "$relay`"", "${relay}?x=1", "$relay`n", 'https://u:p@gateway.example.com', "$relay/%TEMP%") {
        $rejected = $false
        try { $null = Save-SupportShortcut -Relay $bad -Folder $folder } catch { $rejected = $true }
        if (-not $rejected) { throw "Unsafe address accepted: $bad" }
    }
    if (@(Get-ChildItem $folder).Count) { throw 'A rejected address left a file' }

    $null = Save-SupportShortcut -Relay $relay -Folder $folder
    $file = Save-SupportShortcut -Relay $relay -Name ru -Folder $folder # Refreshing our own shortcut is fine.
    $shell = New-Object -ComObject WScript.Shell
    $link = $shell.CreateShortcut($file)
    if (@(Get-ChildItem $folder).Count -ne 1 -or $link.TargetPath -notlike '*\WindowsPowerShell\v1.0\powershell.exe') { throw 'Wrong target' }
    if ($link.Arguments -notmatch '\A-NoProfile -Command "([^"]+)"\z') { throw 'Wrong arguments' }
    $command = $Matches[1]
    $null = [System.Management.Automation.Language.Parser]::ParseInput($command, [ref]$tokens, [ref]$errors)
    if ($errors.Count -or -not $command.Contains("-RelayUrl '$relay' -Language ru }")) { throw "Wrong command: $command" }
    if ($link.Arguments -match 'ExecutionPolicy|Hidden|Encoded|Token|joinCode') { throw 'Unexpected shortcut option' }

    $link.Description = 'Something else'
    $link.Save()
    $kept = $false
    try { $null = Save-SupportShortcut -Relay $relay -Folder $folder } catch { $kept = $true }
    if (-not $kept -or $shell.CreateShortcut($file).Description -ne 'Something else') { throw 'Foreign shortcut overwritten' }
}
finally { Remove-Item -LiteralPath $folder -Recurse -Force }
