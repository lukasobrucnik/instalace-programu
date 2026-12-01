#Requires -Version 5.1
<#
.SYNOPSIS
    Vyčištění PC: předinstalovaný Microsoft 365 v různých jazycích a nepotřebné programy
    (zkušební verze, hry, aplikace z Microsoft Store). Seznam, rozdělení do skupin a tichá odinstalace.
.DESCRIPTION
    Skupiny a pravidla: config\cleanup.json (první pravidlo, které sedí, platí).
      office  Microsoft 365 / Office – každý jazyk zvlášť (Click-to-Run)
      bloat   předinstalované a nepotřebné
      other   ostatní programy
      oem     software výrobce (aktualizace, správa)     – výrazně se nedoporučuje odinstalovat
      tech    systém, ovladače, knihovny, zabezpečení    – výrazně se nedoporučuje odinstalovat
    Povinné programy z catalog.json patří vždy do tech.
    Odinstalovat smí jen správce. Systémová úloha (broker) tuto funkci záměrně nemá.
.NOTES
    Bezpečnost: příkazy k odinstalaci z registru UŽIVATELE (HKU) může uživatel změnit, proto se nikdy
    nespouští s právy správce, ale v relaci přihlášeného uživatele (Invoke-IpAsUser).
    Okno posílá jen klíče položek; příkazy si odinstalace znovu načte z registru sama.
    Pozor: v řetězcích v uvozovkách "" nepoužívat české „“ – PowerShell je bere jako konec řetězce.
#>

Import-Module (Join-Path $PSScriptRoot 'Common.psm1')

$script:OfficeApps = @('WINWORD', 'EXCEL', 'POWERPNT', 'OUTLOOK', 'ONENOTE', 'MSACCESS', 'MSPUB', 'VISIO', 'WINPROJ')
$script:UninstallSub = 'Microsoft\Windows\CurrentVersion\Uninstall'

#region Pravidla a rozdělení

function Read-IpCleanupRules {
    param([Parameter(Mandatory)] $Settings)
    $j = Read-IpJson -Path $Settings.CleanupPath
    $rules = foreach ($r in @($j.rules)) {
        [pscustomobject]@{ Group = [string]$r.group; Name = [string](Get-IpValue $r 'name' ''); Publisher = [string](Get-IpValue $r 'publisher' ''); Appx = [string](Get-IpValue $r 'appx' ''); Why = [string](Get-IpValue $r 'why' '') }
    }
    foreach ($r in @($rules)) {
        foreach ($x in @($r.Name, $r.Publisher, $r.Appx) | Where-Object { $_ }) { try { [void][regex]::new($x) } catch { throw "cleanup.json: neplatný regulární výraz '$x'." } }
        if (@($j.groups | ForEach-Object { [string]$_.id }) -notcontains $r.Group) { throw "cleanup.json: pravidlo má neznámou skupinu '$($r.Group)'." }
    }
    $groups = foreach ($g in @($j.groups)) { [pscustomobject]@{ Id = [string]$g.id; Name = [string]$g.name; Risk = [string](Get-IpValue $g 'risk' ''); Hint = [string](Get-IpValue $g 'hint' '') } }
    return [pscustomobject]@{ Groups = @($groups); Rules = @($rules); Ignore = @(Get-IpValue $j 'ignore' @() | ForEach-Object { [string]$_ }) }
}

function Get-IpCleanupGroup {
    # Skupina a důvod pro program (Name/Publisher) nebo balíček Store (Appx). První pravidlo, které sedí.
    param([Parameter(Mandatory)] $Rules, [string] $Name = '', [string] $Publisher = '', [string] $Appx = '')
    foreach ($r in $Rules.Rules) {
        if ($Appx) { if ($r.Appx -and $Appx -match $r.Appx) { return @($r.Group, $r.Why) }; continue }
        if ($r.Name -and $Name -match $r.Name) { return @($r.Group, $r.Why) }
        if ($r.Publisher -and $Publisher -match $r.Publisher) { return @($r.Group, $r.Why) }
    }
    return @('other', '')
}

#endregion

#region Příkazy k odinstalaci

function Split-IpCommandLine {
    # Příkaz z registru -> program a parametry ("C:\a b\x.exe" /S i C:\a b\x.exe /S).
    param([string] $Line)
    $t = [Environment]::ExpandEnvironmentVariables(([string]$Line).Trim())
    if ($t -match '^"([^"]+)"\s*(.*)$') { return [pscustomobject]@{ File = $Matches[1]; Args = $Matches[2].Trim() } }
    if ($t -match '^(.+?\.(?:exe|com|cmd|bat))(?:\s+(.*))?$') { return [pscustomobject]@{ File = $Matches[1].Trim(); Args = ([string]$Matches[2]).Trim() } }
    return $null
}

function Test-IpNsis {
    # Odinstalátor NSIS (tichý přepínač /S) se pozná podle textu v souboru.
    param([string] $File)
    try {
        # síťovou cestu (může být z registru uživatele) jako správce neotvírat
        if ($File -match '^[\\/]{2}' -or -not [IO.File]::Exists($File) -or (New-Object IO.FileInfo $File).Length -gt 20MB) { return $false }
        return [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($File)).Contains('Nullsoft')
    } catch { return $false }
}

function Get-IpUninstallCommand {
    <#
    .SYNOPSIS
        Jak program odinstalovat. Kind: c2r | msi | quiet | inno | nsis | window (odinstalátor s oknem). $null = nejde.
    #>
    param([string] $Key, [string] $Uninstall, [string] $Quiet, [bool] $Msi, [switch] $NoProbe)
    if ($Uninstall -match 'OfficeClickToRun\.exe' -and $Uninstall -match 'productstoremove=') {
        $c = Split-IpCommandLine $Uninstall
        if ($c) { return [pscustomobject]@{ Kind = 'c2r'; File = $c.File; Args = "$($c.Args) DisplayLevel=False forceappshutdown=True" } }
    }
    $guid = ''
    if ($Uninstall -match 'msiexec(\.exe)?"?\s.*?(\{[0-9A-Fa-f-]{36}\})') { $guid = $Matches[2] }
    elseif ($Msi -and $Key -match '^\{[0-9A-Fa-f-]{36}\}$') { $guid = $Key }
    if ($guid) { return [pscustomobject]@{ Kind = 'msi'; File = (Join-Path $env:SystemRoot 'System32\msiexec.exe'); Args = "/x $guid /qn /norestart" } }
    $u = if ($Uninstall) { Split-IpCommandLine $Uninstall } else { $null }
    if ($u -and $u.File -match '(^|\\)unins\d{3}\.exe$') {   # ne GetFileName: u poškozeného příkazu by shodilo celý seznam
        return [pscustomobject]@{ Kind = 'inno'; File = $u.File; Args = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' }
    }
    if ($Quiet) {
        $c = Split-IpCommandLine $Quiet
        if ($c) {
            $x = $c.Args
            if ($x -match '(?i)(^|\s)/silent\b' -and $Key -match '_is1$') { $x = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' }
            # WiX Burn by v tichém režimu mohl sám restartovat počítač
            if ($c.File -match '\\Package Cache\\\{[0-9A-Fa-f-]{36}\}\\' -and $x -notmatch 'norestart') { $x = "$x /norestart".Trim() }
            return [pscustomobject]@{ Kind = 'quiet'; File = $c.File; Args = $x }
        }
    }
    if (-not $u) { return $null }
    if ($u.Args -match '(^|\s)/S(\s|$)') { return [pscustomobject]@{ Kind = 'nsis'; File = $u.File; Args = $u.Args } }
    if (-not $NoProbe -and (Test-IpNsis $u.File)) { return [pscustomobject]@{ Kind = 'nsis'; File = $u.File; Args = ("/S $($u.Args)").Trim() } }
    return [pscustomobject]@{ Kind = 'window'; File = $u.File; Args = $u.Args }
}

#endregion

#region Seznam

function Get-IpCleanupUninstallKeys {
    # Záznamy Uninstall z registru: pro všechny (64/32 bit) a pro přihlášeného uživatele.
    param([string] $UserSid)
    $roots = @(@{ Scope = 'all'; Path = "HKLM:\SOFTWARE\$script:UninstallSub"; Id = 'hklm64' }, @{ Scope = 'all'; Path = "HKLM:\SOFTWARE\WOW6432Node\$script:UninstallSub"; Id = 'hklm32' })
    if ($UserSid -match '^S-1-(5-21|12-1)-[\d-]+$') { $roots += @{ Scope = 'user'; Path = "Registry::HKEY_USERS\$UserSid\Software\$script:UninstallSub"; Id = 'user' } }
    # proměnné v registru uživatele patří jemu, ne účtu, pod kterým aplikace běží
    $home2 = if ($UserSid) { try { [Environment]::ExpandEnvironmentVariables([string](Get-ItemProperty -LiteralPath "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\$UserSid" -ErrorAction Stop).ProfileImagePath) } catch { '' } } else { '' }
    $raw = [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames
    foreach ($r in $roots) {
        foreach ($k in @(Get-ChildItem -LiteralPath $r.Path -ErrorAction SilentlyContinue)) {
            $v = {
                param($n)
                if ($r.Scope -ne 'user' -or -not $home2) { return [string]$k.GetValue($n, '') }
                return ([string]$k.GetValue($n, '', $raw)).Replace('%LOCALAPPDATA%', "$home2\AppData\Local").Replace('%APPDATA%', "$home2\AppData\Roaming").Replace('%USERPROFILE%', $home2)
            }
            $name = (& $v 'DisplayName').Trim()
            if (-not $name) { continue }
            [pscustomobject]@{
                Id = "reg|$($r.Id)|$($k.PSChildName)"; Scope = $r.Scope; Key = $k.PSChildName; RegPath = "$($r.Path)\$($k.PSChildName)"; Name = $name
                Version = (& $v 'DisplayVersion'); Publisher = (& $v 'Publisher'); SizeKb = $(try { [long]$k.GetValue('EstimatedSize', 0) } catch { 0 })
                Hidden = ((& $v 'SystemComponent') -eq '1' -or (& $v 'ParentKeyName') -or (& $v 'ReleaseType') -match 'Update|Hotfix')
                NoRemove = ((& $v 'NoRemove') -eq '1'); Msi = ((& $v 'WindowsInstaller') -eq '1'); Uninstall = (& $v 'UninstallString'); Quiet = (& $v 'QuietUninstallString')
            }
        }
    }
}

function Get-IpOfficeLanguageName { param([string] $Tag)
    try { return (New-Object Globalization.CultureInfo $Tag).DisplayName } catch { return $Tag }
}

function Get-IpAppxDisplayName {
    # Srozumitelný název aplikace ze Store. Název z manifestu bývá jen odkaz ms-resource, proto se zkrátí název balíčku.
    param($Package)
    try {
        $f = Join-Path $Package.InstallLocation 'AppxManifest.xml'
        if ($Package.InstallLocation -and [IO.File]::Exists($f)) {
            $x = New-Object Xml.XmlDocument; $x.XmlResolver = $null; $x.Load($f)
            $n = [string]$x.Package.Properties.DisplayName
            if ($n -and $n -notlike 'ms-resource:*') { return $n }
        }
    } catch { }
    $s = ($Package.Name -replace '^(Microsoft\.Windows\.|Microsoft\.|MicrosoftWindows\.|MicrosoftCorporationII\.|[0-9A-F]{8}\.|[A-Za-z0-9]+\.(?=[A-Z]))', '')
    return ($s -creplace '([a-z])([A-Z])', '$1 $2')
}

function Get-IpCleanupAppx {
    # Balíčky Store (jako správce pro všechny uživatele) + předzřízené pro nové uživatele. Bez součástí, které Windows odebrat nedovolí.
    # -Name = jen jeden balíček (rychlé, při odebírání), -NoProvisioned = bez pomalého výpisu předzřízených.
    param([string] $Name = '', [switch] $NoProvisioned)
    $admin = Test-IpAdmin
    $flt = @{ ErrorAction = 'Stop' }; if ($admin) { $flt.AllUsers = $true }; if ($Name) { $flt.Name = $Name }
    $pk = @(Get-AppxPackage @flt)
    $prov = @{}
    if ($admin -and -not $NoProvisioned) { try { foreach ($p in @(Get-AppxProvisionedPackage -Online -ErrorAction Stop | Where-Object { -not $Name -or $_.DisplayName -eq $Name })) { $prov[[string]$p.DisplayName] = [string]$p.PackageName } } catch { } }
    $main = @($pk | Where-Object { -not $_.IsFramework -and -not $_.IsResourcePackage -and -not $_.NonRemovable -and [string]$_.SignatureKind -ne 'System' })
    foreach ($g in @($main | Group-Object Name)) {
        $p = @($g.Group | Sort-Object { try { [version]$_.Version } catch { [version]'0.0' } } -Descending)[0]
        [pscustomobject]@{ Name = [string]$p.Name; Title = (Get-IpAppxDisplayName $p); Version = [string]$p.Version; Full = @($g.Group | ForEach-Object { [string]$_.PackageFullName } | Select-Object -Unique); Provisioned = [string]$prov[[string]$p.Name] }
    }
    foreach ($n in @($prov.Keys | Where-Object { $k = $_; -not @($pk | Where-Object { [string]$_.Name -eq $k }).Count })) {
        [pscustomobject]@{ Name = $n; Title = (Get-IpAppxDisplayName ([pscustomobject]@{ Name = $n; InstallLocation = '' })); Version = ''; Full = @(); Provisioned = $prov[$n] }
    }
}

function Get-IpCleanupItems {
    <#
    .SYNOPSIS
        Co jde z počítače odinstalovat, rozdělené do skupin. Jen čte, nic nemění.
    #>
    param([Parameter(Mandatory)] $Settings, [Parameter(Mandatory)] $Catalog, $User, [switch] $NoProbe)
    $rules = Read-IpCleanupRules -Settings $Settings
    $risk = @{}; foreach ($g in $rules.Groups) { $risk[$g.Id] = $g.Risk }
    $sid = if ($User) { [string]$User.Sid } else { '' }
    $out = New-Object System.Collections.Generic.List[object]
    $seen = @{}
    foreach ($e in @(Get-IpCleanupUninstallKeys -UserSid $sid)) {
        if ($e.Hidden) { continue }
        if (@($rules.Ignore | Where-Object { $e.Name -match $_ }).Count) { continue }
        $cmd = Get-IpUninstallCommand -Key $e.Key -Uninstall $e.Uninstall -Quiet $e.Quiet -Msi $e.Msi -NoProbe:$NoProbe
        if (-not $cmd) { continue }
        $lang = ''; $product = ''
        if ($cmd.Kind -eq 'c2r') {
            if ($e.Key -match '^(?<p>\w+) - (?<l>[A-Za-z]{2,3}(?:-[A-Za-z0-9]+)+)$') { $product = $Matches['p']; $lang = $Matches['l'].ToLowerInvariant() }
            $group = 'office'; $why = 'Kancelářský balík Microsoft.'
        }
        else { $group, $why = Get-IpCleanupGroup -Rules $rules -Name $e.Name -Publisher $e.Publisher }
        $req = @($Catalog.Items | Where-Object { $_.Required -and $_.Detect -and $e.Name -match $_.Detect })[0]
        if ($req) { $group = 'tech'; $why = 'Povinný firemní program (základ instalace).' }
        $dup = "$($e.Scope)|$($e.Name)|$($e.Version)|$($cmd.Args)"
        if ($seen.ContainsKey($dup)) { continue }; $seen[$dup] = 1
        $out.Add([pscustomobject]@{
                Id = $e.Id; Type = 'program'; Group = $group; Risk = [string]$risk[$group]; Why = $why; Name = $e.Name; Version = $e.Version; Publisher = $e.Publisher
                Scope = $e.Scope; Kind = $cmd.Kind; SizeKb = $e.SizeKb; Blocked = $(if ($e.NoRemove) { 'výrobce odinstalaci zakázal' } else { '' }); Product = $product; Lang = $lang
                LangName = $(if ($lang) { Get-IpOfficeLanguageName $lang } else { '' })
                Is365 = [bool]($product -match '^(O365|OneNoteFree)'); Business = [bool]($product -match '^O365(Business|ProPlus)'); Perpetual = [bool](($product -and $product -notmatch '^(O365|OneNoteFree)') -or ($cmd.Kind -ne 'c2r' -and $e.Name -match '^Microsoft Office\b.*\b20\d\d\b'))
            })
    }
    try {
        foreach ($a in @(Get-IpCleanupAppx)) {
            $group, $why = Get-IpCleanupGroup -Rules $rules -Appx $a.Name
            $out.Add([pscustomobject]@{
                    Id = "appx|$($a.Name)"; Type = 'appx'; Group = $group; Risk = [string]$risk[$group]; Why = $why; Name = $a.Title; Version = $a.Version; Publisher = $a.Name
                    Scope = 'all'; Kind = 'appx'; SizeKb = [long]0; Blocked = ''; Product = ''; Lang = ''; LangName = ''; Is365 = $false; Business = $false; Perpetual = $false
                })
        }
    } catch { Write-IpLog -Settings $Settings -Level Warning -Message "Vyčištění PC: aplikace z Microsoft Store nejde načíst: $($_.Exception.Message)" }
    $order = @{}; $n = 0; foreach ($g in $rules.Groups) { $order[$g.Id] = $n++ }
    return [pscustomobject]@{
        Groups = $rules.Groups
        Items  = @($out | Sort-Object @{ Expression = { $order[$_.Group] } }, @{ Expression = { $_.Type -eq 'appx' } }, Product, Name)
        Maker  = $(try { $c = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop; "$($c.Manufacturer) $($c.Model)".Trim() } catch { '' })
        KeepLang = (Get-IpCleanupKeepLang -Items $out.ToArray())
        Office = @(Get-Process -Name $script:OfficeApps -ErrorAction SilentlyContinue | ForEach-Object ProcessName | Select-Object -Unique)
    }
}

function Get-IpCleanupKeepLang {
    # Jazyk Microsoft 365, který se při volbě jen cizí jazyky ponechá: jazyk Windows, jinak čeština. '' = žádný z nich není nainstalovaný.
    param([object[]] $Items)
    $langs = @($Items | Where-Object { $_.Lang -and $_.Is365 } | ForEach-Object Lang | Select-Object -Unique)
    foreach ($c in @([Globalization.CultureInfo]::InstalledUICulture.Name.ToLowerInvariant(), [Globalization.CultureInfo]::CurrentUICulture.Name.ToLowerInvariant(), 'cs-cz')) { if ($langs -contains $c) { return $c } }
    return ''
}

function Get-IpRunningOffice { return @(Get-Process -Name $script:OfficeApps -ErrorAction SilentlyContinue | ForEach-Object ProcessName | Select-Object -Unique) }

#endregion

#region Odinstalace

function Wait-IpUninstalled {
    # Odinstalátor často skončí dřív, než doběhne (spustí svou kopii). Čeká, až zmizí záznam z registru.
    param([string] $RegPath, [int] $Seconds)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        if (-not (Test-Path -LiteralPath $RegPath)) { return $true }
        if ($sw.Elapsed.TotalSeconds -ge $Seconds) { return $false }   # Zastavit platí až po aktuální položce
        Start-Sleep -Seconds 2
    }
}

function Wait-IpCleanupMsiIdle {
    # Chyba 1618 = běží jiná instalace. Počká, až skončí (nejvýš 10 minut).
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalMinutes -lt 10) {
        $m = $null
        if (-not [Threading.Mutex]::TryOpenExisting('Global\_MSIExecute', [ref]$m)) { return }
        $m.Dispose(); Start-Sleep -Seconds 5
    }
}

function Invoke-IpCleanupProcess {
    # Spustí odinstalátor a počká. Vrací návratový kód, $null = časový limit (proces se nechá běžet).
    param([string] $File, [string] $Arguments, [bool] $Visible, [int] $Minutes)
    $sa = @{ FilePath = $File; PassThru = $true; WindowStyle = $(if ($Visible) { 'Normal' } else { 'Hidden' }) }
    if ($Arguments) { $sa.ArgumentList = $Arguments }
    $p = Start-Process @sa
    $null = $p.Handle
    if ($Visible) {
        # okno odinstalátoru dopředu (Inno ho otevírá z kopie – podproces)
        for ($i = 0; $i -lt 10 -and -not $p.WaitForExit(1000); $i++) {
            try { $win = @(Get-IpTreeWindows -RootPid $p.Id)[0]; if ($win) { [void](New-Object -ComObject WScript.Shell).AppActivate([int]$win.Pid); break } } catch { break }
        }
    }
    if (-not $p.WaitForExit($Minutes * 60000)) { return $null }
    $p.WaitForExit()
    return [int]$p.ExitCode
}

function Uninstall-IpProgram {
    # Jeden program z registru. Vrací @(stav, zpráva). Stav retry = tichý režim selhal, zkusit s oknem (-Interactive).
    param([Parameter(Mandatory)] $Entry, [Parameter(Mandatory)] $Settings, $User, $State, [scriptblock] $OnNote, [switch] $Interactive)
    $cmd = if ($Interactive) { $c = Split-IpCommandLine $Entry.Uninstall; if ($c) { [pscustomobject]@{ Kind = 'window'; File = $c.File; Args = $c.Args } } }
    else { Get-IpUninstallCommand -Key $Entry.Key -Uninstall $Entry.Uninstall -Quiet $Entry.Quiet -Msi $Entry.Msi }
    if (-not $cmd) { return @('err', 'Program nemá odinstalátor.') }
    if ($Entry.NoRemove) { return @('err', 'Výrobce odinstalaci zakázal (NoRemove).') }
    # síťovou cestu z registru uživatele jako správce neotvírat (přihlášení k cizímu serveru) – spustí se jen pod uživatelem
    if ($cmd.Kind -ne 'msi' -and [IO.Path]::IsPathRooted($cmd.File) -and -not ($Entry.Scope -eq 'user' -and $cmd.File -match '^[\\/]{2}') -and -not (Test-Path -LiteralPath $cmd.File)) { return @('err', "Odinstalátor chybí: $($cmd.File)") }
    # program bez cesty (rundll32.exe) jen ze System32, ne z aktuální složky
    if (-not [IO.Path]::IsPathRooted($cmd.File)) { $sys = Join-Path $env:SystemRoot "System32\$($cmd.File)"; if (Test-Path -LiteralPath $sys) { $cmd.File = $sys } else { return @('err', "Odinstalátor nejde najít: $($cmd.File)") } }
    $visible = $cmd.Kind -eq 'window'
    $mins = if ($visible) { $Settings.InteractiveTimeoutMinutes } else { $Settings.SilentTimeoutMinutes }
    $code = $null
    if ($Entry.Scope -eq 'user') {
        # příkaz z registru uživatele nikdy s právy správce
        if (-not $User) { return @('err', 'Program je jen pro uživatele, ale nikdo není přihlášený.') }
        if ($visible -and $OnNote) { & $OnNote 'Otevře se okno odinstalátoru – dokončete ho.' }
        $code = Invoke-IpAsUser -User $User -FilePath $cmd.File -Arguments $cmd.Args -TimeoutMinutes $mins
    }
    else {
        if ($cmd.Kind -in @('msi', 'inno')) {
            if ($cmd.Kind -eq 'msi') { Wait-IpCleanupMsiIdle }
            $lf = Join-Path $Settings.LogDirectory ('odinstalace_{0:yyyyMMdd-HHmmss}_{1}.log' -f (Get-Date), (($Entry.Name -replace '[^\w\-]+', '_') -replace '^(.{60}).+$', '$1'))
            $cmd.Args += if ($cmd.Kind -eq 'msi') { " /l*v `"$lf`"" } else { " /LOG=`"$lf`"" }
        }
        if ($visible -and $OnNote) { & $OnNote 'Otevře se okno odinstalátoru – dokončete ho.' }
        $code = Invoke-IpCleanupProcess -File $cmd.File -Arguments $cmd.Args -Visible $visible -Minutes $mins
    }
    if ($null -eq $code) { return @('err', "Odinstalace nedoběhla do $mins minut.") }
    if ($code -in @(1602, 1223)) { return @('warn', 'Odinstalace byla zrušena v okně odinstalátoru.') }
    $bad = $code -notin @(0, 3010, 1641, 1605, 1614)
    $gone = Wait-IpUninstalled -RegPath $Entry.RegPath -Seconds $(if ($bad) { 5 } elseif ($cmd.Kind -eq 'c2r') { 900 } elseif ($visible) { 120 } else { 90 })
    if ($gone) { return $(if ($code -in @(3010, 1641)) { @('reboot', 'Odinstalováno – dokončí se po restartu.') } else { @('ok', 'Odinstalováno.') }) }
    if ($code -in @(3010, 1641)) { return @('reboot', 'Dokončí se po restartu počítače.') }
    if ($bad -and $Interactive) { return @('warn', "Odinstalace v okně nebyla dokončena (kód $code) – program zůstal na počítači.") }
    # některé odinstalátory tichý režim odmítnou (Lenovo Smart Meeting: kód 1) – potřebují odpověď ve vlastním okně
    if ($bad -and $cmd.Kind -in @('inno', 'nsis', 'quiet') -and $Entry.Uninstall -and $Entry.Name -notmatch 'Sophos|Safetica') { return @('retry', "Tichá odinstalace nejde (kód $code) – na konci se otevře okno odinstalátoru.") }
    if ($bad) { return @('err', "Odinstalátor skončil chybou $code.$(if ($Entry.Name -match 'Sophos|Safetica') { ' Zabezpečení bývá chráněné proti odinstalaci – řeší IT v konzoli.' })") }
    return @('warn', 'Odinstalátor skončil, ale program je stále v seznamu – možná čeká na restart, nebo ho uživatel zrušil.')
}

function Uninstall-IpAppx {
    # Aplikace ze Store: odebere ji všem uživatelům a zruší předzřízení pro nové uživatele. Vrací @(stav, zpráva).
    param([Parameter(Mandatory)] [string] $Name)
    $a = @(Get-IpCleanupAppx -Name $Name | Where-Object Name -eq $Name)[0]
    if (-not $a) { return @('ok', 'Aplikace už na počítači není.') }
    $err = @(); $provOk = $true
    if ($a.Provisioned) { try { [void](Remove-AppxProvisionedPackage -Online -PackageName $a.Provisioned -ErrorAction Stop) } catch { $err += $_.Exception.Message; $provOk = $false } }
    foreach ($f in $a.Full) { try { Remove-AppxPackage -Package $f -AllUsers -ErrorAction Stop } catch { $err += $_.Exception.Message } }
    $left = @(Get-IpCleanupAppx -Name $Name -NoProvisioned:$provOk | Where-Object Name -eq $Name)[0]
    if (-not $left) { return @('ok', 'Odebráno všem uživatelům i pro nové uživatele.') }
    $e = if ($err.Count) { ($err[0] -split "`r?`n")[0] } else { 'aplikace je stále v seznamu' }
    if (-not $left.Full.Count -or (-not $left.Provisioned -and -not $err.Count)) { return @('warn', "Odebráno částečně: $e") }
    return @('err', "Nejde odebrat: $e")
}

function Invoke-IpCleanup {
    <#
    .SYNOPSIS
        Odinstaluje vybrané položky (Id z Get-IpCleanupItems). Spouští okno jako úlohu na pozadí. Jen správce.
    #>
    param([Parameter(Mandatory)] $Settings, [Parameter(Mandatory)] [string[]] $Ids, $User, $Queue, $State)
    $ev = { param([hashtable] $d) Send-IpEvent -Queue $Queue -Data $d }
    $log = { param([string] $Level, [string] $Message)
        Write-IpLog -Settings $Settings -Level $Level -Message "Vyčištění PC: $Message"
        & $ev @{ Kind = 'cllog'; Level = $Level; Message = $Message } }
    $results = New-Object System.Collections.Generic.List[object]
    try {
        if (-not (Test-IpAdmin)) { throw 'Odinstalovat programy smí jen správce. Spusťte aplikaci jako správce (IT).' }
        [void](Initialize-IpSecureDirectory -Path $Settings.LogDirectory)
        $sid = if ($User) { [string]$User.Sid } else { '' }
        $n = 0; $again = New-Object System.Collections.Generic.List[string]
        # nejdřív vše potichu, pak s oknem ty, které tichý režim odmítly (okno nezdrží ostatní)
        $queue2 = New-Object System.Collections.Generic.Queue[string]; foreach ($id in $Ids) { $queue2.Enqueue($id) }
        while ($queue2.Count -or $again.Count) {
            if ($State -and $State['Cancel']) { break }
            $inter = -not $queue2.Count
            if ($inter) { $id = $again[0]; $again.RemoveAt(0) } else { $id = $queue2.Dequeue(); $n++ }
            $name = $id; $st = 'err'; $msg = ''
            try {
                & $ev @{ Kind = 'clitem'; Id = $id; State = 'run'; Message = 'odinstaluji…' }
                if ($id -like 'appx|*') {
                    $name = $id.Substring(5)
                    & $log 'Info' "($n/$($Ids.Count)) odebírám aplikaci $name"
                    $st, $msg = Uninstall-IpAppx -Name $name
                }
                else {
                    # klíč a příkaz se čtou znovu z registru – z okna přichází jen Id
                    $e = @(Get-IpCleanupUninstallKeys -UserSid $sid | Where-Object Id -eq $id)[0]
                    if (-not $e) { $st = 'ok'; $msg = 'Program už na počítači není.' }
                    else {
                        $name = $e.Name
                        & $log 'Info' "($n/$($Ids.Count)) odinstaluji $name $($e.Version)$(if ($inter) { ' – s oknem odinstalátoru' })"
                        $note = { param([string] $t) & $ev @{ Kind = 'clitem'; Id = $id; State = 'run'; Message = $t } }
                        $st, $msg = Uninstall-IpProgram -Entry $e -Settings $Settings -User $User -State $State -OnNote $note -Interactive:$inter
                    }
                }
            }
            catch { $st = 'err'; $msg = $_.Exception.Message }
            if ($st -eq 'retry') { $again.Add($id); & $log 'Warning' "$name – $msg"; & $ev @{ Kind = 'clitem'; Id = $id; State = 'na'; Message = $msg }; continue }
            & $log (@{ ok = 'Success'; reboot = 'Warning'; warn = 'Warning'; err = 'Error' }[$st]) "$name – $msg"
            & $ev @{ Kind = 'clitem'; Id = $id; State = $st; Message = $msg }
            $results.Add([pscustomobject]@{ Id = $id; Name = $name; Result = $st; Message = $msg })
        }
        foreach ($id in $again) { $results.Add([pscustomobject]@{ Id = $id; Name = $id; Result = 'warn'; Message = 'Zastaveno – okno odinstalátoru se neotevřelo.' }) }
        & $log 'Info' "Hotovo: $(@($results | Where-Object { $_.Result -in @('ok', 'reboot') }).Count) z $($Ids.Count) odinstalováno."
    }
    catch { & $log 'Error' $_.Exception.Message; $results.Add([pscustomobject]@{ Id = ''; Name = 'Vyčištění PC'; Result = 'err'; Message = $_.Exception.Message }) }
    & $ev @{ Kind = 'cldone'; Results = $results.ToArray(); Reboot = [bool]@($results | Where-Object Result -eq 'reboot').Count }
}

#endregion

Export-ModuleMember -Function @(
    'Read-IpCleanupRules', 'Get-IpCleanupGroup', 'Split-IpCommandLine', 'Get-IpUninstallCommand', 'Get-IpCleanupItems', 'Get-IpRunningOffice', 'Invoke-IpCleanup'
)
