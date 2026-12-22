[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidatePattern('^https://')]
    [string]$RelayUrl,
    [string]$UpdateId,
    [int]$Revision,
    [ValidateSet('en', 'de', 'ru')]
    [string]$Language,
    [switch]$CreateShortcut,
    [string]$JoinCode
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

function Get-ClientText {
    param([string]$Name)

    # Keep this file pure ASCII. Windows PowerShell 5.1 reads a local file
    # without a BOM as ANSI, and a BOM breaks the in-memory start.
    $tables = @{
        en = @{
            yes = 'YES'
            codePrompt = 'Enter the one-time support code (input is hidden)'
            codeRejected = 'This code is wrong, expired or already used. Check it with your supporter and try again.'
            codeBlocked = 'Too many wrong codes were entered. Wait 10 minutes or ask your supporter for a long code.'
            noConnection = 'No connection to the support server. Check the internet connection and try again. Details: {0}'
            connected = 'Temporary support session connected.'
            identity = 'Computer: {0} | User: {1} | Administrator: {2}'
            approvalMode = 'Every PowerShell script will be displayed and requires typing {0}. Press Ctrl+C to end access.'
            trustedMode = 'Trusted session: commands run without confirmation. Press Ctrl+C to end access.'
            updateMode = 'Windows Update always requires local approval, including in trusted sessions.'
            ended = 'The temporary support session expired or was revoked.'
            pollFailed = 'Relay request failed: {0}'
            proposed = 'Proposed PowerShell command'
            timeout = 'Timeout: {0} seconds'
            approve = 'Type {0} to execute this command. Press Enter to refuse'
            deliveryExpired = 'The result delivery window expired.'
            deliveryRetry = 'Result delivery unconfirmed. Retrying in {0} seconds. Press Ctrl+C to end access.'
            returned = 'Command result returned: {0}'
            closeFailed = 'The relay could not confirm closure; the server-side expiry still limits this session.'
            closed = 'Temporary support access ended. The relay will not restart.'
            shortcutSaved = 'Shortcut created: {0}. After a restart, double-click it and enter the new code from your supporter. Delete it when support is finished.'
            shortcutFailed = 'The desktop shortcut could not be created. Support continues without it. Details: {0}'
        }
        de = @{
            yes = 'JA'
            codePrompt = 'Geben Sie den Einmalcode Ihres Helfers ein (Eingabe ist verdeckt)'
            codeRejected = 'Der Code ist falsch, abgelaufen oder wurde schon benutzt. Fragen Sie Ihren Helfer und versuchen Sie es noch einmal.'
            codeBlocked = 'Es wurden zu viele falsche Codes eingegeben. Warten Sie 10 Minuten oder bitten Sie Ihren Helfer um einen langen Code.'
            noConnection = 'Keine Verbindung zum Support-Server. Pr\u00fcfen Sie die Internetverbindung und versuchen Sie es noch einmal. Details: {0}'
            connected = 'Die Verbindung zu Ihrem Helfer steht.'
            identity = 'Computer: {0} | Benutzer: {1} | Administrator: {2}'
            approvalMode = 'Jeder Befehl wird Ihnen angezeigt und startet erst, wenn Sie {0} eingeben. Mit Strg+C beenden Sie den Zugriff.'
            trustedMode = 'Vertrauensmodus: Befehle starten ohne R\u00fcckfrage. Mit Strg+C beenden Sie den Zugriff.'
            updateMode = 'Windows-Updates brauchen immer Ihre Zustimmung an diesem PC, auch im Vertrauensmodus.'
            ended = 'Die Sitzung ist abgelaufen oder wurde vom Helfer beendet.'
            pollFailed = 'Der Support-Server antwortet nicht, neuer Versuch folgt. Details: {0}'
            proposed = 'Ihr Helfer m\u00f6chte diesen Befehl ausf\u00fchren'
            timeout = 'Dauert h\u00f6chstens {0} Sekunden'
            approve = 'Zum Erlauben {0} eingeben. Zum Ablehnen nur Enter dr\u00fccken'
            deliveryExpired = 'Die Zeit zum Senden des Ergebnisses ist abgelaufen.'
            deliveryRetry = 'Das Ergebnis wurde noch nicht best\u00e4tigt. Neuer Versuch in {0} Sekunden. Mit Strg+C beenden Sie den Zugriff.'
            returned = 'Ergebnis wurde gesendet: {0}'
            closeFailed = 'Der Server hat das Ende nicht best\u00e4tigt. Bitte sagen Sie Ihrem Helfer, dass er die Sitzung beenden soll.'
            closed = 'Der Zugriff ist beendet. Er startet nicht von selbst neu.'
            shortcutSaved = 'Verkn\u00fcpfung erstellt: {0}. Nach einem Neustart doppelklicken Sie darauf und geben den neuen Code Ihres Helfers ein. L\u00f6schen Sie sie, wenn alles erledigt ist.'
            shortcutFailed = 'Die Verkn\u00fcpfung konnte nicht erstellt werden. Der Support geht ohne sie weiter. Details: {0}'
        }
        ru = @{
            yes = '\u0414\u0410'
            codePrompt = '\u0412\u0432\u0435\u0434\u0438\u0442\u0435 \u043e\u0434\u043d\u043e\u0440\u0430\u0437\u043e\u0432\u044b\u0439 \u043a\u043e\u0434, \u043a\u043e\u0442\u043e\u0440\u044b\u0439 \u0432\u0430\u043c \u043f\u0440\u043e\u0434\u0438\u043a\u0442\u043e\u0432\u0430\u043b\u0438 (\u0432\u0432\u043e\u0434 \u0441\u043a\u0440\u044b\u0442)'
            codeRejected = '\u041a\u043e\u0434 \u043d\u0435\u0432\u0435\u0440\u043d\u044b\u0439, \u0443\u0441\u0442\u0430\u0440\u0435\u043b \u0438\u043b\u0438 \u0443\u0436\u0435 \u0438\u0441\u043f\u043e\u043b\u044c\u0437\u043e\u0432\u0430\u043d. \u0423\u0442\u043e\u0447\u043d\u0438\u0442\u0435 \u043a\u043e\u0434 \u0443 \u0441\u043f\u0435\u0446\u0438\u0430\u043b\u0438\u0441\u0442\u0430 \u0438 \u0432\u0432\u0435\u0434\u0438\u0442\u0435 \u0435\u0449\u0451 \u0440\u0430\u0437.'
            codeBlocked = '\u0421\u043b\u0438\u0448\u043a\u043e\u043c \u043c\u043d\u043e\u0433\u043e \u043d\u0435\u0432\u0435\u0440\u043d\u044b\u0445 \u043a\u043e\u0434\u043e\u0432. \u041f\u043e\u0434\u043e\u0436\u0434\u0438\u0442\u0435 10 \u043c\u0438\u043d\u0443\u0442 \u0438\u043b\u0438 \u043f\u043e\u043f\u0440\u043e\u0441\u0438\u0442\u0435 \u0443 \u0441\u043f\u0435\u0446\u0438\u0430\u043b\u0438\u0441\u0442\u0430 \u0434\u043b\u0438\u043d\u043d\u044b\u0439 \u043a\u043e\u0434.'
            noConnection = '\u041d\u0435\u0442 \u0441\u0432\u044f\u0437\u0438 \u0441 \u0441\u0435\u0440\u0432\u0435\u0440\u043e\u043c \u043f\u043e\u0434\u0434\u0435\u0440\u0436\u043a\u0438. \u041f\u0440\u043e\u0432\u0435\u0440\u044c\u0442\u0435 \u0438\u043d\u0442\u0435\u0440\u043d\u0435\u0442 \u0438 \u043f\u043e\u043f\u0440\u043e\u0431\u0443\u0439\u0442\u0435 \u0435\u0449\u0451 \u0440\u0430\u0437. \u041f\u043e\u0434\u0440\u043e\u0431\u043d\u043e\u0441\u0442\u0438: {0}'
            connected = '\u0421\u0432\u044f\u0437\u044c \u0441\u043e \u0441\u043f\u0435\u0446\u0438\u0430\u043b\u0438\u0441\u0442\u043e\u043c \u0443\u0441\u0442\u0430\u043d\u043e\u0432\u043b\u0435\u043d\u0430.'
            identity = '\u041a\u043e\u043c\u043f\u044c\u044e\u0442\u0435\u0440: {0} | \u041f\u043e\u043b\u044c\u0437\u043e\u0432\u0430\u0442\u0435\u043b\u044c: {1} | \u0410\u0434\u043c\u0438\u043d\u0438\u0441\u0442\u0440\u0430\u0442\u043e\u0440: {2}'
            approvalMode = '\u041a\u0430\u0436\u0434\u0430\u044f \u043a\u043e\u043c\u0430\u043d\u0434\u0430 \u0431\u0443\u0434\u0435\u0442 \u043f\u043e\u043a\u0430\u0437\u0430\u043d\u0430 \u043d\u0430 \u044d\u043a\u0440\u0430\u043d\u0435 \u0438 \u0437\u0430\u043f\u0443\u0441\u0442\u0438\u0442\u0441\u044f, \u0442\u043e\u043b\u044c\u043a\u043e \u0435\u0441\u043b\u0438 \u0432\u044b \u0432\u0432\u0435\u0434\u0451\u0442\u0435 {0}. \u0427\u0442\u043e\u0431\u044b \u0437\u0430\u043a\u043e\u043d\u0447\u0438\u0442\u044c, \u043d\u0430\u0436\u043c\u0438\u0442\u0435 Ctrl+C.'
            trustedMode = '\u0414\u043e\u0432\u0435\u0440\u0435\u043d\u043d\u044b\u0439 \u0440\u0435\u0436\u0438\u043c: \u043a\u043e\u043c\u0430\u043d\u0434\u044b \u0432\u044b\u043f\u043e\u043b\u043d\u044f\u044e\u0442\u0441\u044f \u0431\u0435\u0437 \u0432\u043e\u043f\u0440\u043e\u0441\u043e\u0432. \u0427\u0442\u043e\u0431\u044b \u0437\u0430\u043a\u043e\u043d\u0447\u0438\u0442\u044c, \u043d\u0430\u0436\u043c\u0438\u0442\u0435 Ctrl+C.'
            updateMode = '\u041e\u0431\u043d\u043e\u0432\u043b\u0435\u043d\u0438\u0435 Windows \u0432\u0441\u0435\u0433\u0434\u0430 \u0442\u0440\u0435\u0431\u0443\u0435\u0442 \u0432\u0430\u0448\u0435\u0433\u043e \u0441\u043e\u0433\u043b\u0430\u0441\u0438\u044f, \u0434\u0430\u0436\u0435 \u0432 \u0434\u043e\u0432\u0435\u0440\u0435\u043d\u043d\u043e\u043c \u0440\u0435\u0436\u0438\u043c\u0435.'
            ended = '\u0412\u0440\u0435\u043c\u044f \u0441\u0435\u0430\u043d\u0441\u0430 \u0432\u044b\u0448\u043b\u043e, \u0438\u043b\u0438 \u0441\u043f\u0435\u0446\u0438\u0430\u043b\u0438\u0441\u0442 \u0437\u0430\u0432\u0435\u0440\u0448\u0438\u043b \u0435\u0433\u043e.'
            pollFailed = '\u0421\u0435\u0440\u0432\u0435\u0440 \u043f\u043e\u0434\u0434\u0435\u0440\u0436\u043a\u0438 \u043d\u0435 \u043e\u0442\u0432\u0435\u0447\u0430\u0435\u0442, \u043f\u0440\u043e\u0431\u0443\u0435\u043c \u0435\u0449\u0451 \u0440\u0430\u0437. \u041f\u043e\u0434\u0440\u043e\u0431\u043d\u043e\u0441\u0442\u0438: {0}'
            proposed = '\u0421\u043f\u0435\u0446\u0438\u0430\u043b\u0438\u0441\u0442 \u0445\u043e\u0447\u0435\u0442 \u0432\u044b\u043f\u043e\u043b\u043d\u0438\u0442\u044c \u044d\u0442\u0443 \u043a\u043e\u043c\u0430\u043d\u0434\u0443'
            timeout = '\u0417\u0430\u0439\u043c\u0451\u0442 \u043d\u0435 \u0431\u043e\u043b\u044c\u0448\u0435 {0} \u0441\u0435\u043a.'
            approve = '\u0427\u0442\u043e\u0431\u044b \u0440\u0430\u0437\u0440\u0435\u0448\u0438\u0442\u044c, \u0432\u0432\u0435\u0434\u0438\u0442\u0435 {0}. \u0427\u0442\u043e\u0431\u044b \u043e\u0442\u043a\u0430\u0437\u0430\u0442\u044c\u0441\u044f, \u043f\u0440\u043e\u0441\u0442\u043e \u043d\u0430\u0436\u043c\u0438\u0442\u0435 Enter'
            deliveryExpired = '\u0412\u0440\u0435\u043c\u044f \u043d\u0430 \u043e\u0442\u043f\u0440\u0430\u0432\u043a\u0443 \u0440\u0435\u0437\u0443\u043b\u044c\u0442\u0430\u0442\u0430 \u0432\u044b\u0448\u043b\u043e.'
            deliveryRetry = '\u0420\u0435\u0437\u0443\u043b\u044c\u0442\u0430\u0442 \u0435\u0449\u0451 \u043d\u0435 \u043f\u043e\u0434\u0442\u0432\u0435\u0440\u0436\u0434\u0451\u043d. \u041f\u043e\u0432\u0442\u043e\u0440 \u0447\u0435\u0440\u0435\u0437 {0} \u0441\u0435\u043a. \u0427\u0442\u043e\u0431\u044b \u0437\u0430\u043a\u043e\u043d\u0447\u0438\u0442\u044c, \u043d\u0430\u0436\u043c\u0438\u0442\u0435 Ctrl+C.'
            returned = '\u0420\u0435\u0437\u0443\u043b\u044c\u0442\u0430\u0442 \u043e\u0442\u043f\u0440\u0430\u0432\u043b\u0435\u043d: {0}'
            closeFailed = '\u0421\u0435\u0440\u0432\u0435\u0440 \u043d\u0435 \u043f\u043e\u0434\u0442\u0432\u0435\u0440\u0434\u0438\u043b \u0437\u0430\u0432\u0435\u0440\u0448\u0435\u043d\u0438\u0435. \u041f\u043e\u043f\u0440\u043e\u0441\u0438\u0442\u0435 \u0441\u043f\u0435\u0446\u0438\u0430\u043b\u0438\u0441\u0442\u0430 \u0437\u0430\u043a\u0440\u044b\u0442\u044c \u0441\u0435\u0430\u043d\u0441.'
            closed = '\u0414\u043e\u0441\u0442\u0443\u043f \u0437\u0430\u0432\u0435\u0440\u0448\u0451\u043d. \u0421\u0430\u043c \u043e\u043d \u043d\u0435 \u0432\u043e\u0437\u043e\u0431\u043d\u043e\u0432\u0438\u0442\u0441\u044f.'
            shortcutSaved = '\u042f\u0440\u043b\u044b\u043a \u0441\u043e\u0437\u0434\u0430\u043d: {0}. \u041f\u043e\u0441\u043b\u0435 \u043f\u0435\u0440\u0435\u0437\u0430\u0433\u0440\u0443\u0437\u043a\u0438 \u0434\u0432\u0430\u0436\u0434\u044b \u0449\u0451\u043b\u043a\u043d\u0438\u0442\u0435 \u043f\u043e \u043d\u0435\u043c\u0443 \u0438 \u0432\u0432\u0435\u0434\u0438\u0442\u0435 \u043d\u043e\u0432\u044b\u0439 \u043a\u043e\u0434 \u043e\u0442 \u0441\u043f\u0435\u0446\u0438\u0430\u043b\u0438\u0441\u0442\u0430. \u041a\u043e\u0433\u0434\u0430 \u0432\u0441\u0451 \u0431\u0443\u0434\u0435\u0442 \u0433\u043e\u0442\u043e\u0432\u043e, \u0443\u0434\u0430\u043b\u0438\u0442\u0435 \u044f\u0440\u043b\u044b\u043a.'
            shortcutFailed = '\u041d\u0435 \u0443\u0434\u0430\u043b\u043e\u0441\u044c \u0441\u043e\u0437\u0434\u0430\u0442\u044c \u044f\u0440\u043b\u044b\u043a. \u041f\u043e\u0434\u0434\u0435\u0440\u0436\u043a\u0430 \u043f\u0440\u043e\u0434\u043e\u043b\u0436\u0438\u0442\u0441\u044f \u0431\u0435\u0437 \u043d\u0435\u0433\u043e. \u041f\u043e\u0434\u0440\u043e\u0431\u043d\u043e\u0441\u0442\u0438: {0}'
        }
    }
    if (-not $Name) { $Name = [Globalization.CultureInfo]::CurrentUICulture.TwoLetterISOLanguageName }
    if (-not $tables.ContainsKey($Name)) { $Name = 'en' }
    $text = @{}
    foreach ($entry in $tables[$Name].GetEnumerator()) {
        $text[$entry.Key] = [regex]::Unescape($entry.Value)
    }
    return $text
}

function Save-SupportShortcut {
    # A plain desktop link that the user opens. It holds only the public Relay
    # address and language: no code, no token and no automatic start.
    param([string]$Relay, [string]$Name, [string]$Folder = [Environment]::GetFolderPath('Desktop'))

    # The address becomes part of a command line. Allow no quoting characters.
    if ($Relay.Length -gt 200 -or $Relay -notmatch '\Ahttps://[a-z0-9.-]+(:[0-9]{1,5})?(/[a-z0-9._~-]+)*\z') {
        throw 'Unsupported Relay URL.'
    }
    $file = Join-Path $Folder 'Temporary Support.lnk'
    $link = (New-Object -ComObject WScript.Shell).CreateShortcut($file)
    if ((Test-Path -LiteralPath $file) -and $link.Description -cne 'Temporary PowerShell Support') {
        throw "Another file already exists: $file"
    }
    $options = if ($Name) { " -Language $Name" }
    $link.TargetPath = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
    $link.Arguments = '-NoProfile -Command "try { [Net.ServicePointManager]::SecurityProtocol = ''Tls12''; ' +
        "& ([ScriptBlock]::Create((Invoke-RestMethod -UseBasicParsing -MaximumRedirection 0 -Uri '$Relay/client.ps1'))) -RelayUrl '$Relay'$options } " +
        'catch { Write-Host $_.Exception.Message -ForegroundColor Red }; Read-Host ''Enter''"'
    $link.Description = 'Temporary PowerShell Support'
    $link.Save()
    return $file
}

function Read-SupportCode {
    $secureCode = Read-Host $text.codePrompt -AsSecureString
    try { return ConvertFrom-SecureText -Value $secureCode }
    finally { $secureCode.Dispose() }
}

function ConvertFrom-SecureText {
    param([Parameter(Mandatory)][Security.SecureString]$Value)
    $pointer = [IntPtr]::Zero
    try {
        $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Value)
        return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer)
    }
    finally {
        if ($pointer -ne [IntPtr]::Zero) {
            [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer)
        }
    }
}

function Invoke-RelayJson {
    param(
        [Parameter(Mandatory)][ValidateSet('GET', 'POST')][string]$Method,
        [Parameter(Mandatory)][string]$Uri,
        [Parameter()][hashtable]$Headers,
        [Parameter()]$Body
    )
    $parameters = @{
        Method = $Method
        Uri = $Uri
        UseBasicParsing = $true
        TimeoutSec = 35
        MaximumRedirection = 0
        ErrorAction = 'Stop'
    }
    if ($Headers) { $parameters.Headers = $Headers }
    if ($null -ne $Body) {
        $parameters.ContentType = 'application/json; charset=utf-8'
        $parameters.Body = $Body | ConvertTo-Json -Depth 6 -Compress
    }
    return Invoke-RestMethod @parameters
}

function Test-LocalConsole {
    return [Environment]::UserInteractive -and -not [Console]::IsInputRedirected
}

function Get-WindowsUpdateItem {
    param($Session, $Command, [bool]$Installed)

    $searcher = $Session.CreateUpdateSearcher()
    $searcher.Online = $false
    $searcher.CanAutomaticallyUpgradeService = $false
    $searcher.ServerSelection = 2 # ssWindowsUpdate, offline cache only
    $criteria = "UpdateID='$($Command.updateId)' and RevisionNumber=$($Command.revision) and Type='Software' and IsInstalled=$([int]$Installed)"
    $result = $searcher.Search($criteria)
    if ($result.ResultCode -ne 2 -or $result.Updates.Count -ne 1) {
        throw 'No unique matching Windows Update item.'
    }
    $item = $result.Updates.Item(0)
    if ($item.Identity.UpdateID -ne $Command.updateId -or $item.Identity.RevisionNumber -ne $Command.revision -or
        $item.Type -ne 1 -or $item.IsInstalled -ne $Installed) {
        throw 'Windows Update identity or state mismatch.'
    }
    return $item
}

function Assert-WindowsUpdateReady {
    param($Installer, $Item, $Deadline)

    $systemInfo = New-Object -ComObject Microsoft.Update.SystemInfo
    if ($Installer.IsBusy -or $Installer.RebootRequiredBeforeInstallation -or $systemInfo.RebootRequired -or
        $Item.RebootRequired -or $Item.IsHidden -or -not $Item.IsDownloaded -or -not $Item.EulaAccepted -or
        $Item.CanRequireSource -or $Item.InstallationBehavior.CanRequestUserInput -or
        [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() -ge $Deadline) {
        throw 'Windows Update is not ready.'
    }
}

function Confirm-UpdateScope {
    param([string]$Id, [int]$Number, [bool]$Administrator, [string]$Base)

    if (-not $Id -and -not $Number) { return }
    if ($Id -notmatch '\A[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}\z' -or $Number -lt 1 -or
        -not $Administrator -or -not (Test-LocalConsole)) {
        throw 'Initial approval needs an exact update ID, revision and existing interactive administrator rights.'
    }
    $scope = @{
        updateId = $Id.ToLowerInvariant()
        revision = $Number
    }
    # Surface missing local prerequisites while the user is still at the PC.
    $null = Get-LocalVerifierPath
    $session = New-Object -ComObject Microsoft.Update.Session
    $item = Get-WindowsUpdateItem -Session $session -Command $scope -Installed $false
    Assert-WindowsUpdateReady -Installer ($session.CreateUpdateInstaller()) -Item $item -Deadline ([long]::MaxValue)
    $title = $item.Title -replace '[\p{Cc}\p{Cf}]', ' '
    Write-Host "Optional one-time Windows Update approval: $title" -ForegroundColor Cyan
    Write-Host "ID: $Id | Revision: $Number | Destination: $Base"
    Write-Host 'Maintenance ends 24 hours after approval. Temporary access keeps its own deadline.'
    Write-Host 'A limited Local Service task checks this revision after each boot. It cannot receive commands.'
    Write-Host 'Support ends after this request. Windows may finish an installation after access ends.'
    Write-Host 'Optional multiple restarts: save your work now. This revision may require any number of non-forced restarts within 24 hours.' -ForegroundColor Yellow
    Write-Host 'Each restart requires fresh update evidence. Signed-in users must be warned at least 30 seconds before a request.' -ForegroundColor Yellow
    $answer = Read-Host 'Type INSTALL for this update only, or INSTALL AND ALLOW MULTIPLE RESTARTS'
    if ($answer -cnotin 'INSTALL', 'INSTALL AND ALLOW MULTIPLE RESTARTS') {
        throw 'Initial Windows Update approval declined.'
    }
    $scope.until = [DateTimeOffset]::UtcNow.AddHours(24).ToUnixTimeMilliseconds()
    $scope.allowMultipleRestarts = $answer -ceq 'INSTALL AND ALLOW MULTIPLE RESTARTS'
    return $scope
}

function Get-LocalVerifierPath {
    # Never accept a path, executable, task action or script from the Gateway.
    $dir = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'TemporaryPowerShell'
    $file = Join-Path $dir 'Verify-WindowsUpdate.ps1'
    $owners = @('S-1-5-18', 'S-1-5-32-544', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')
    foreach ($path in $dir, $file) {
        if ((Get-Item -LiteralPath $path).Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw 'Verifier path cannot be redirected.'
        }
        $acl = Get-Acl -LiteralPath $path
        $sid = [Security.Principal.SecurityIdentifier]
        if ($acl.GetOwner($sid).Value -notin $owners) { throw 'Untrusted verifier owner.' }
        foreach ($rule in $acl.GetAccessRules($true, $true, $sid)) {
            if ($rule.AccessControlType -eq 'Allow' -and $rule.IdentityReference.Value -notin $owners -and
                -not ($rule.PropagationFlags -band [Security.AccessControl.PropagationFlags]::InheritOnly) -and
                ([int]$rule.FileSystemRights -band 0xD0156)) { throw 'Writable verifier path.' }
        }
    }
    if ((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ne '598cfda516d6047891a7b99099e7aa81cf8d96f39ad573ce57ae06f8db374140') {
        throw 'Unrecognized local verifier.'
    }
    return $file
}

function Protect-UpdateScope {
    param([hashtable]$Scope)

    Add-Type -AssemblyName System.Security
    $data = [Text.Encoding]::UTF8.GetBytes(($scope | ConvertTo-Json -Compress))
    $encrypted = [Security.Cryptography.ProtectedData]::Protect($data, $null, 'LocalMachine')
    return [Convert]::ToBase64String($encrypted)
}

function Register-UpdateVerifier {
    param($Command, [string]$Base, [string]$SessionId, [hashtable]$Headers,
        [bool]$AllowMultipleRestarts = $false, [long]$ConsentedAt = 0)

    $file = Get-LocalVerifierPath
    $origin = [uri]$Base
    if ($origin.Scheme -ne 'https' -or $origin.UserInfo -or $origin.Query -or $origin.Fragment -or
        $SessionId -cnotmatch '\A[a-f0-9]{24}\z') { throw 'Invalid verifier destination.' }
    $boot = (Get-CimInstance -ClassName Win32_OperatingSystem).LastBootUpTime
    $bootAt = ([DateTimeOffset]$boot).ToUnixTimeMilliseconds()
    $scope = @{
        commandId = $Command.id
        updateId = $Command.updateId
        revision = $Command.revision
        bootAt = $bootAt
    }
    if ($ConsentedAt) { $scope.consentedAt = $ConsentedAt }
    $prepared = Invoke-RelayJson -Method POST -Uri "$Base/v1/windows-update/prepare?session=$SessionId" -Headers $Headers -Body $scope
    if ($prepared.commandId -cne $Command.id -or $prepared.expiresAt -ne $Command.expiresAt -or
        $prepared.proof -isnot [string] -or $prepared.proof -cnotmatch '\Awu_[a-f0-9]{64}\z') {
        throw 'Invalid verifier preparation.'
    }
    $scope.origin = $Base
    $scope.sessionId = $SessionId
    $scope.createdAt = if ($ConsentedAt) { $ConsentedAt } else { $Command.createdAt }
    $scope.Remove('consentedAt')
    $scope.allowMultipleRestarts = $AllowMultipleRestarts
    $scope.expiresAt = $Command.expiresAt
    $scope.proof = $prepared.proof
    $scheduler = New-Object -ComObject Schedule.Service
    $scheduler.Connect()
    $folder = $scheduler.GetFolder('\')
    $name = "Temporary-WindowsUpdate-$($Command.id)"
    $task = $scheduler.NewTask(0)
    $task.Data = Protect-UpdateScope -Scope $scope
    $task.RegistrationInfo.Description = "Verify Windows Update $($Command.updateId) revision $($Command.revision) after restart."
    $task.Principal.UserId = 'S-1-5-19' # Local Service
    $task.Principal.LogonType = 5
    $task.Principal.RunLevel = 0
    $task.Settings.ExecutionTimeLimit = 'PT3M'
    $task.Settings.MultipleInstances = 2 # Ignore overlapping triggers
    $task.Settings.DisallowStartIfOnBatteries = $false
    $task.Settings.StopIfGoingOnBatteries = $false
    $task.Settings.DeleteExpiredTaskAfter = 'PT1M'
    $trigger = $task.Triggers.Create(8) # Only a boot trigger, plus the immediate readiness test
    $trigger.Delay = 'PT1M'
    $end = [DateTimeOffset]::FromUnixTimeMilliseconds($Command.expiresAt)
    $trigger.EndBoundary = $end.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ', [Globalization.CultureInfo]::InvariantCulture)
    $trigger.Repetition.Interval = 'PT5M'
    $minutes = [Math]::Max(1.0, [Math]::Ceiling(($end - [DateTimeOffset]::UtcNow).TotalMinutes))
    $trigger.Repetition.Duration = "PT${minutes}M"
    $action = $task.Actions.Create(0)
    $action.Path = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
    $action.Arguments = '-NoProfile -NonInteractive -File "' + $file + '" -TaskId ' + $Command.id
    # Create only. Administrators and SYSTEM own configuration. Local Service
    # can read, run and delete this task but cannot change its action or data.
    $permissions = 'D:P(A;;FA;;;SY)(A;;FA;;;BA)(A;;FRFXSD;;;LS)'
    $registered = $folder.RegisterTaskDefinition($name, $task, 18, 'S-1-5-19', $null, 5, $permissions)
    try {
        $definition = $registered.Definition
        $actualEnd = [DateTimeOffset]::Parse($definition.Triggers.Item(1).EndBoundary, [Globalization.CultureInfo]::InvariantCulture)
        if (-not $registered.Enabled -or $definition.Actions.Count -ne 1 -or $definition.Data -cne $task.Data -or
            $definition.Actions.Item(1).Path -ne $action.Path -or $definition.Actions.Item(1).Arguments -cne $action.Arguments -or
            $definition.Triggers.Count -ne 1 -or $definition.Triggers.Item(1).Type -ne 8 -or
            $actualEnd.ToUnixTimeSeconds() -ne $end.ToUnixTimeSeconds() -or
            [Xml.XmlConvert]::ToTimeSpan($definition.Settings.DeleteExpiredTaskAfter).TotalSeconds -ne 60 -or
            $definition.Principal.RunLevel -ne 0 -or $definition.Principal.LogonType -ne 5) {
            throw 'Invalid verifier task registration.'
        }
        [void]$registered.Run($null)
        $wait = [Diagnostics.Stopwatch]::StartNew()
        do {
            Start-Sleep -Milliseconds 500
            if ($wait.Elapsed.TotalSeconds -ge 120 -or [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() -ge $Command.expiresAt) {
                throw 'Verifier readiness timed out.'
            }
        } while ($registered.State -in 2, 4)
        if ($registered.LastTaskResult -ne 0) { throw 'Verifier probe failed.' }
        # The Gateway also requires the verifier's own authenticated readiness
        # report before it will acknowledge /start.
        return @{ folder = $folder; name = $name; xml = $definition.XmlText; file = $file }
    }
    catch {
        $folder.DeleteTask($name, 0)
        throw
    }
}

function Invoke-ApprovedWindowsUpdate {
    param($Command, [bool]$IsAdmin, [string]$Base, [string]$SessionId, [hashtable]$Headers, $Consent, [hashtable]$RestartContext)

    $verifier = $null

    $outcome = @{ commandId = $Command.id; status = 'not_ready' }
    try {
        # Reject extensions, including scripts, URLs, and alternative update sources.
        if ((@($Command.PSObject.Properties.Name | Sort-Object) -join ',') -cne 'createdAt,expiresAt,id,kind,revision,updateId' -or
            $Command.kind -cne 'windows-update' -or $Command.kind -isnot [string] -or
            $Command.id -isnot [string] -or $Command.id -cnotmatch '\A[a-f0-9]{24}\z' -or
            $Command.updateId -isnot [string] -or $Command.updateId -cnotmatch '\A[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}\z' -or
            ($Command.revision -isnot [int] -and $Command.revision -isnot [long]) -or
            $Command.revision -lt 1 -or $Command.revision -gt [int]::MaxValue -or
            $Command.createdAt -isnot [long] -or $Command.expiresAt -isnot [long] -or
            $Command.createdAt -gt [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() -or
            $Command.expiresAt -le [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() -or
            ($Command.expiresAt - $Command.createdAt) -gt 86400000) {
            throw 'Invalid Windows Update request.'
        }
        Write-Host "`nTemporary support is reserved for one Windows Update." -ForegroundColor Cyan
        if (-not $IsAdmin -or -not (Test-LocalConsole)) {
            Write-Warning 'An interactive console with existing administrator rights is required. No elevation will be attempted.'
            return $outcome
        }
        $session = New-Object -ComObject Microsoft.Update.Session
        $installer = $session.CreateUpdateInstaller()
        $item = Get-WindowsUpdateItem -Session $session -Command $Command -Installed $false
        Assert-WindowsUpdateReady -Installer $installer -Item $item -Deadline $Command.expiresAt

        $title = $item.Title -replace '[\p{Cc}\p{Cf}]', ' '
        $consentedAt = 0
        Write-Host "Windows Update: $title" -ForegroundColor Cyan
        Write-Host "ID: $($Command.updateId) | Revision: $($Command.revision)"
        Write-Host "Approval switches Temporary to Maintenance for this item only, for 24 hours from consent."
        Write-Host 'A temporary Local Service task checks this revision after each boot and reports its status.' -ForegroundColor Yellow
        $allowMultipleRestarts = $false
        Write-Host 'Support ends after this request. Closing the window cannot cancel an install already handed to Windows.'
        if ($null -ne $Consent) {
            if ($Consent.updateId -cne $Command.updateId -or $Consent.revision -ne $Command.revision -or
                $Consent.until -ne $Command.expiresAt) {
                $outcome.status = 'denied'
                return $outcome
            }
            Write-Host 'Using your one-time approval from session startup.' -ForegroundColor Cyan
            $allowMultipleRestarts = $Consent.ContainsKey('allowMultipleRestarts') -and $Consent.allowMultipleRestarts -is [bool] -and $Consent.allowMultipleRestarts
            if ($allowMultipleRestarts) {
                Write-Host 'You approved multiple non-forced restarts if this revision needs them. Save your work.' -ForegroundColor Yellow
            }
        }
        elseif ((Read-Host 'Type INSTALL to approve this update on this PC') -cne 'INSTALL') {
            $outcome.status = 'denied'
            return $outcome
        }
        else {
            $consentedAt = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
            $Command.expiresAt = $consentedAt + 86400000
        }
        $deadline = [DateTimeOffset]::FromUnixTimeMilliseconds($Command.expiresAt).ToLocalTime()

        # The local prompt may have been open for a long time. Recheck the
        # exact revision, then consume a one-time server approval before Install.
        $item = Get-WindowsUpdateItem -Session $session -Command $Command -Installed $false
        $collection = New-Object -ComObject Microsoft.Update.UpdateColl
        [void]$collection.Add($item)
        $installer.Updates = $collection
        $installer.AllowSourcePrompts = $false
        Assert-WindowsUpdateReady -Installer $installer -Item $item -Deadline $Command.expiresAt
        $verifier = Register-UpdateVerifier -Command $Command -Base $Base -SessionId $SessionId -Headers $Headers `
            -AllowMultipleRestarts $allowMultipleRestarts -ConsentedAt $consentedAt
        $approval = Invoke-RelayJson -Method POST -Uri "$Base/v1/windows-update/start?session=$SessionId" -Headers $Headers -Body @{
            commandId = $Command.id
            updateId = $Command.updateId
            revision = $Command.revision
        }
        if ($approval.commandId -isnot [string] -or $approval.commandId -cne $Command.id -or
            $approval.expiresAt -isnot [long] -or $approval.expiresAt -ne $Command.expiresAt) {
            throw 'Invalid Windows Update confirmation.'
        }
        Write-Host "Maintenance active until $deadline at the latest. No further commands will be accepted." -ForegroundColor Yellow
        Assert-WindowsUpdateReady -Installer $installer -Item $item -Deadline $Command.expiresAt

        $outcome.status = 'unverified'
        $result = $installer.Install()
        $detail = $result.GetUpdateResult(0)
        if ($result.ResultCode -ne 2 -or $detail.ResultCode -ne 2 -or
            $result.HResult -ne 0 -or $detail.HResult -ne 0) {
            $outcome.status = 'failed'
        }
        elseif ($result.RebootRequired -or $detail.RebootRequired) {
            $outcome.status = 'reboot_required'
            if ($allowMultipleRestarts) { $RestartContext.verifier = $verifier }
        }
        elseif ((New-Object -ComObject Microsoft.Update.SystemInfo).RebootRequired) {
            # A system-wide flag alone cannot authorize a restart for this item.
            $outcome.status = 'reboot_required'
        }
        elseif ([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() -lt $Command.expiresAt) {
            $installed = Get-WindowsUpdateItem -Session $session -Command $Command -Installed $true
            if ($installed.RebootRequired) {
                $outcome.status = 'reboot_required'
                if ($allowMultipleRestarts) { $RestartContext.verifier = $verifier }
            }
            elseif ([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() -lt $Command.expiresAt) {
                $outcome.status = 'verified'
            }
        }
        if ($outcome.status -eq 'reboot_required') {
            Write-Warning 'Restart required. Installation is unverified until the temporary task checks this revision after restart.'
        }
    }
    catch {
        Write-Warning 'Windows Update could not be started or verified. Check Windows Update locally.'
    }
    finally {
        if ($verifier -and $outcome.status -ne 'reboot_required') {
            try { $verifier.folder.DeleteTask($verifier.name, 0) }
            catch { Write-Warning 'Verifier cleanup failed. The task has a fixed expiry.' }
        }
    }
    return $outcome
}

function Get-ConsoleSessionId {
    return [Diagnostics.Process]::GetCurrentProcess().SessionId
}

function Request-LocalWindowsRestart {
    # A positive shutdown.exe timeout implicitly forces applications closed.
    # Keep the entire warning period in the foreground console.
    & (Join-Path ([Environment]::SystemDirectory) 'shutdown.exe') /r /t 0
    if ($LASTEXITCODE -ne 0) { throw 'Windows rejected the restart request.' }
}

function Invoke-ApprovedUpdateRestart {
    param($Command, $Consent, $Verifier, $Result, [string]$Base, [string]$SessionId, [hashtable]$Headers)

    try {
        if ($null -eq $Consent -or $Consent.allowMultipleRestarts -isnot [bool] -or -not $Consent.allowMultipleRestarts -or
            $Consent.updateId -cne $Command.updateId -or $Consent.revision -ne $Command.revision -or
            $Consent.until -ne $Command.expiresAt -or $Result.commandId -cne $Command.id -or
            $Result.status -cne 'reboot_required' -or $Verifier.name -cne "Temporary-WindowsUpdate-$($Command.id)") {
            throw 'Invalid restart consent or handoff.'
        }
        # Leave time for both the warning and the verifier's one-minute boot delay.
        if ([DateTimeOffset]::UtcNow.AddSeconds(90).ToUnixTimeMilliseconds() -ge $Command.expiresAt) {
            throw 'Insufficient verification time.'
        }
        # A foreground console must have its own visible desktop. The
        # unattended path is reserved for the limited post-boot task.
        $audience = Get-RestartAudience
        if ($null -eq $audience -or $audience.ids -notcontains (Get-ConsoleSessionId) -or
            -not (Send-RestartNotice -Audience $audience -Update $Command)) {
            throw 'Cannot warn all signed-in users.'
        }
        Write-Host "Windows Update $($Command.updateId) revision $($Command.revision) needs a restart." -ForegroundColor Yellow
        Write-Host 'Windows will be asked to restart in 30 seconds. Save your work. Press Ctrl+C to cancel this request.' -ForegroundColor Yellow
        Start-Sleep -Seconds 30

        # Reconfirm the same receipt in case the operator revoked it during
        # the warning. No command polling, new credentials or restart retries.
        if ([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() -ge $Command.expiresAt -or
            -not (Test-RestartAudience $audience)) { throw 'Window expired or login sessions changed.' }
        $ack = Invoke-RelayJson -Method POST -Uri "$Base/v1/results?session=$SessionId" -Headers $Headers -Body $Result
        if ($ack.ok -isnot [bool] -or -not $ack.ok) { throw 'Missing receipt.' }
        $task = $Verifier.folder.GetTask($Verifier.name)
        if (-not $task.Enabled -or $task.State -ne 3 -or $task.LastTaskResult -ne 0 -or
            [string]::IsNullOrEmpty($Verifier.xml) -or $task.Definition.XmlText -cne $Verifier.xml -or
            (Get-LocalVerifierPath) -cne $Verifier.file -or
            -not (Test-RestartAudience $audience) -or
            [DateTimeOffset]::UtcNow.AddMinutes(1).ToUnixTimeMilliseconds() -ge $Command.expiresAt) {
            throw 'Verifier unavailable.'
        }
        Request-LocalWindowsRestart
    }
    catch {
        Write-Warning 'Automatic restart could not be confirmed. No retry on this boot. Installation remains unverified.'
    }
}

if ($env:OS -ne 'Windows_NT') {
    throw 'This client must run on Windows.'
}

$text = Get-ClientText -Name $Language
$base = $RelayUrl.TrimEnd('/')
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
$isAdmin = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$clientInfo = @{
    computerName = $env:COMPUTERNAME
    userName = $env:USERNAME
    isAdmin = $isAdmin
    windowsUpdate = $true
    psVersion = $PSVersionTable.PSVersion.ToString()
}

$updateConsent = Confirm-UpdateScope -Id $UpdateId -Number $Revision -Administrator $isAdmin -Base $base
if ($updateConsent) {
    if ($updateConsent.allowMultipleRestarts) {
        # Only the protected local file whose SHA-256 matches this client.
        . (Get-LocalVerifierPath) -NoticeFunctions
    }
    # Restart consent stays on this PC and cannot be supplied by the Gateway.
    $clientInfo.updateConsent = @{
        updateId = $updateConsent.updateId
        revision = $updateConsent.revision
        until = $updateConsent.until
    }
}

if ($CreateShortcut) {
    try {
        $shortcut = Save-SupportShortcut -Relay $base -Name $Language
        Write-Host ($text.shortcutSaved -f $shortcut) -ForegroundColor Cyan
    }
    catch { Write-Warning ($text.shortcutFailed -f $_.Exception.Message) }
}

# A code from the operator's ready-made command works once, like a typed one.
# If it is rejected, the user can still type a new code below.
if (-not $JoinCode) { $JoinCode = Read-SupportCode }

$enrollment = $null
try {
    for ($attempt = 1; $null -eq $enrollment; $attempt++) {
        try {
            $enrollment = Invoke-RelayJson -Method POST -Uri "$base/v1/enroll" -Body @{
                joinCode = $joinCode
                client = $clientInfo
            }
            if ($null -eq $enrollment) { throw 'Empty response.' }
        }
        catch {
            $statusCode = 0
            try { $statusCode = [int]$_.Exception.Response.StatusCode } catch { $statusCode = 0 }
            if ($statusCode -eq 429) { throw $text.codeBlocked }
            if ($statusCode -ne 400) { throw ($text.noConnection -f $_.Exception.Message) }
            # With update consent, 400 can also mean a rejected scope.
            if ($updateConsent) { throw }
            if ($attempt -ge 3) { throw $text.codeRejected }
            Write-Warning $text.codeRejected
            $joinCode = Read-SupportCode
        }
    }
}
finally {
    $joinCode = $null
}

$sessionId = [string]$enrollment.sessionId
$clientToken = [string]$enrollment.clientToken
$pollSeconds = [Math]::Max(1, [int]$enrollment.pollSeconds)
$approvalProperty = $enrollment.PSObject.Properties['requiresApproval']
$requiresApproval = if ($null -eq $approvalProperty) { $true } else { [bool]$approvalProperty.Value }
$headers = @{ Authorization = "Bearer $clientToken" }
$retryResults = $requiresApproval -and $null -ne $enrollment.expiresAt

Write-Host "`n$($text.connected)" -ForegroundColor Green
Write-Host ($text.identity -f $env:COMPUTERNAME, $env:USERNAME, $isAdmin)
if ($requiresApproval) {
    Write-Host ($text.approvalMode -f $text.yes) -ForegroundColor Yellow
}
else {
    Write-Host $text.trustedMode -ForegroundColor Yellow
}

Write-Host $text.updateMode
try {
    while ($true) {
        $command = $null
        try {
            $command = Invoke-RelayJson -Method GET -Uri "$base/v1/commands?session=$sessionId" -Headers $headers
        }
        catch {
            $statusCode = 0
            try { $statusCode = [int]$_.Exception.Response.StatusCode } catch { $statusCode = 0 }
            if ($statusCode -eq 400 -or $statusCode -eq 401) {
                throw $text.ended
            }
            Write-Warning ($text.pollFailed -f $_.Exception.Message)
            Start-Sleep -Seconds $pollSeconds
            continue
        }
        $commandIdProperty = if ($null -ne $command) {
            $command.PSObject.Properties['id']
        }
        else {
            $null
        }
        if ($null -eq $commandIdProperty -or [string]::IsNullOrWhiteSpace([string]$commandIdProperty.Value)) {
            Start-Sleep -Seconds $pollSeconds
            continue
        }

        $commandId = [string]$commandIdProperty.Value
        $isUpdate = $null -ne $command.PSObject.Properties['kind']
        if ($isUpdate) {
            if ($command.kind -cne 'windows-update') { throw 'Unknown operation.' }
            $restartContext = @{}
            $result = Invoke-ApprovedWindowsUpdate -Command $command -IsAdmin $isAdmin -Base $base -SessionId $sessionId -Headers $headers -Consent $updateConsent -RestartContext $restartContext
            Write-Host "Windows Update outcome: $($result.status)"
            # The handoff has its own finite deadline even in a trusted session.
            $deliveryWindow = if ($result.status -ceq 'reboot_required') { $command }
        }
        else {
            $deliveryWindow = if ($retryResults) { $enrollment }
            Write-Host "`n----- $($text.proposed) -----" -ForegroundColor Cyan
            Write-Host ([string]$command.script)
            Write-Host "----- $($text.timeout -f [int]$command.timeoutSeconds) -----" -ForegroundColor Cyan
            $approval = if ($requiresApproval) { Read-Host ($text.approve -f $text.yes) } else { 'YES' }
            if ($approval -cnotin 'YES', $text.yes) {
                $result = @{ commandId = $commandId; status = 'denied'; output = 'The Windows user denied this command.' }
            }
            else {
                $job = $null
                try {
                    $scriptBlock = [ScriptBlock]::Create([string]$command.script)
                    $job = Start-Job -ScriptBlock $scriptBlock
                    $completed = Wait-Job -Job $job -Timeout ([int]$command.timeoutSeconds)
                    if ($null -eq $completed) {
                        Stop-Job -Job $job -ErrorAction SilentlyContinue
                        $output = Receive-Job -Job $job -ErrorAction SilentlyContinue 2>&1 | Out-String
                        $result = @{ commandId = $commandId; status = 'timeout'; output = $output }
                    }
                    else {
                        $output = Receive-Job -Job $job -ErrorAction SilentlyContinue 2>&1 | Out-String
                        $status = if ($job.State -eq 'Completed') { 'ok' } else { 'error' }
                        $result = @{ commandId = $commandId; status = $status; output = $output }
                    }
                }
                catch {
                    $result = @{ commandId = $commandId; status = 'error'; output = ($_ | Out-String) }
                }
                finally {
                    if ($job) { Remove-Job -Job $job -Force -ErrorAction SilentlyContinue }
                }
            }

            if ([Text.Encoding]::UTF8.GetByteCount([string]$result.output) -gt 900KB) {
                $result.output = ([string]$result.output).Substring(0, 800000) + "`n[output truncated by client]"
            }
        }

        # Retry only this in-memory result. Never re-enter the install or script path.
        $retrySeconds = [Math]::Min(30, $pollSeconds)
        while ($true) {
            if ($null -ne $deliveryWindow -and [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() -ge $deliveryWindow.expiresAt) {
                throw $text.deliveryExpired
            }
            try {
                $ack = Invoke-RelayJson -Method POST -Uri "$base/v1/results?session=$sessionId" -Headers $headers -Body $result
                if ($null -eq $deliveryWindow) { break }
                if ($null -ne $ack -and $ack.PSObject.Properties['ok'] -and $ack.ok -is [bool] -and $ack.ok) {
                    break
                }
            }
            catch {
                if ($null -eq $deliveryWindow) { throw }
                try { $statusCode = [int]$_.Exception.Response.StatusCode } catch { $statusCode = 0 }
                if ($statusCode -in 400, 401, 403) {
                    throw $text.ended
                }
                if ($statusCode -eq 0) {
                    if ($_.Exception -isnot [Net.WebException] -and
                        $_.Exception -isnot [IO.IOException] -and
                        $_.Exception -isnot [OperationCanceledException] -and
                        $_.Exception -isnot [TimeoutException] -and
                        $_.Exception -isnot [Net.Http.HttpRequestException]) { throw }
                }
                elseif ($statusCode -notin 408, 429 -and $statusCode -lt 500) {
                    throw 'The relay rejected the command result.'
                }
            }
            if ([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() -ge $deliveryWindow.expiresAt) {
                throw $text.deliveryExpired
            }
            Write-Warning ($text.deliveryRetry -f $retrySeconds)
            Start-Sleep -Seconds $retrySeconds
            $retrySeconds = [Math]::Min(30, 2 * $retrySeconds)
        }
        if ($isUpdate) {
            # The Gateway closes the session when it stores the update outcome.
            $clientToken = $null
            if ($result.status -ceq 'reboot_required' -and $restartContext.ContainsKey('verifier')) {
                Invoke-ApprovedUpdateRestart -Command $command -Consent $updateConsent -Verifier $restartContext.verifier -Result $result -Base $base -SessionId $sessionId -Headers $headers
            }
            break
        }
        Write-Host ($text.returned -f $result.status) -ForegroundColor Gray
    }
}
finally {
    if ($sessionId -and $clientToken) {
        try {
            Invoke-RelayJson -Method POST -Uri "$base/v1/close?session=$sessionId" -Headers $headers -Body @{} | Out-Null
        }
        catch {
            try { $statusCode = [int]$_.Exception.Response.StatusCode } catch { $statusCode = 0 }
            # 400 and 401 mean that the session is already gone.
            if ($statusCode -notin 400, 401) { Write-Warning $text.closeFailed }
        }
    }
    $clientToken = $null
    $headers.Clear()
    Write-Host $text.closed -ForegroundColor Green
}
