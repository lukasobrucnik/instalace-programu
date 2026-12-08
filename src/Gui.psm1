#Requires -Version 5.1
<#
.SYNOPSIS
    Grafické rozhraní (WPF): úvodní kontrola, hlavní okno ve třech krocích, okno Stav a návod,
    Obsah NAS s výjimkami pro tuto relaci, průběh instalace.
.NOTES
    Kontroly a instalace běží v samostatných runspace na pozadí, okno nezamrzá.
    Výsledky chodí přes frontu událostí, kterou čte DispatcherTimer v UI vlákně.
    Každá obsluha události je obalená Invoke-IpSafe – chyba se zapíše do logu a ukáže,
    ale okno nespadne (poučení ze vzoru sw-install 1.0.3).
    Pozor: v řetězcích v uvozovkách "" nepoužívat české „“ – PowerShell je bere jako konec řetězce.
#>

Import-Module (Join-Path $PSScriptRoot 'Common.psm1')
Import-Module (Join-Path $PSScriptRoot 'NasIndex.psm1')
Import-Module (Join-Path $PSScriptRoot 'Health.psm1')
Import-Module (Join-Path $PSScriptRoot 'Install.psm1')
Import-Module (Join-Path $PSScriptRoot 'Language.psm1')
Import-Module (Join-Path $PSScriptRoot 'Broker.psm1')
Import-Module (Join-Path $PSScriptRoot 'Backup.psm1')
Import-Module (Join-Path $PSScriptRoot 'Cleanup.psm1')

$script:S = $null
$script:C = @{}
$script:BrushCache = @{}
$script:Col = @{
    Accent = '#0A6672'; AccentSoft = '#D8EDEF'; Bg = '#E8EDEF'; Surface = '#FFFFFF'; Surface2 = '#F3F6F7'; Line = '#D3DCDF'; Line2 = '#E5EAEC'
    Fg = '#13232A'; Muted = '#56676E'; Ok = '#1B7443'; OkSoft = '#DBF0E2'; Warn = '#9A5600'; WarnSoft = '#F8E9D1'; Err = '#B3261E'; ErrSoft = '#F8E0DD'
    LedOk = '#3DDC84'; LedWarn = '#FFA53B'; LedErr = '#FF4D42'; HdFg = '#DBE6E8'; HdMuted = '#93A9AF'
}
$script:ExCategory = 'Ručně povolené z NAS'

#region Pomocné funkce pro prvky WPF

function Get-IpBrush { param([string] $Hex)
    if (-not $script:BrushCache.ContainsKey($Hex)) { $b = (New-Object Windows.Media.BrushConverter).ConvertFromString($Hex); $b.Freeze(); $script:BrushCache[$Hex] = $b }
    return $script:BrushCache[$Hex]
}
function New-IpText {
    param([string] $Text, [double] $Size = 13.5, [string] $Weight = 'Normal', [string] $Color = '', [switch] $Wrap, [string] $Margin = '', [string] $Font = '')
    $t = New-Object Windows.Controls.TextBlock
    $t.Text = $Text; $t.FontSize = $Size; $t.FontWeight = $Weight
    if ($Color) { $t.Foreground = Get-IpBrush $Color }
    if ($Wrap) { $t.TextWrapping = 'Wrap' }
    if ($Margin) { $t.Margin = $Margin }
    if ($Font) { $t.FontFamily = $Font }
    return $t
}
function New-IpPanel { param([string] $Orientation = 'Vertical', [string] $Margin = '')
    $p = New-Object Windows.Controls.StackPanel; $p.Orientation = $Orientation; if ($Margin) { $p.Margin = $Margin }; return $p
}
function New-IpBorder {
    param($Child, [string] $Bg = '', [string] $BorderColor = '', [string] $Thickness = '0', [double] $Radius = 0, [string] $Padding = '', [string] $Margin = '')
    $b = New-Object Windows.Controls.Border
    if ($Bg) { $b.Background = Get-IpBrush $Bg }
    if ($BorderColor) { $b.BorderBrush = Get-IpBrush $BorderColor; $b.BorderThickness = $Thickness }
    $b.CornerRadius = $Radius
    if ($Padding) { $b.Padding = $Padding }
    if ($Margin) { $b.Margin = $Margin }
    if ($Child) { $b.Child = $Child }
    return $b
}
function New-IpChip { param([string] $Text, [string] $Fg, [string] $Bg, [string] $Tip = '')
    $b = New-IpBorder -Child (New-IpText $Text 11 'SemiBold' $Fg) -Bg $Bg -Radius 9 -Padding '7,1' -Margin '0,0,6,0'
    $b.HorizontalAlignment = 'Left'; $b.VerticalAlignment = 'Center'
    if ($Tip) { $b.ToolTip = $Tip }
    return $b
}
function New-IpButton { param([string] $Text, [string] $Style = 'Btn', $Tag = $null, [string] $Margin = '', [string] $Padding = '')
    $b = New-Object Windows.Controls.Button
    $b.Content = $Text; $b.Style = $script:S.Win.FindResource($Style); $b.Tag = $Tag
    if ($Margin) { $b.Margin = $Margin }
    if ($Padding) { $b.Padding = $Padding }
    return $b
}
function New-IpStateIcon { param([string] $State, [double] $Size = 26)
    $map = @{ ok = @('✓', $script:Col.Ok, $script:Col.OkSoft); warn = @('!', $script:Col.Warn, $script:Col.WarnSoft); err = @('✕', $script:Col.Err, $script:Col.ErrSoft)
        run = @('…', $script:Col.Accent, $script:Col.AccentSoft); info = @('i', $script:Col.Accent, $script:Col.AccentSoft); na = @('–', $script:Col.Muted, $script:Col.Surface2); skip = @('✓', $script:Col.Muted, $script:Col.Surface2); wait = @('', $script:Col.Muted, $script:Col.Surface) }
    $m = $map[$State]; if (-not $m) { $m = $map['na'] }
    $t = New-IpText $m[0] ($Size * 0.5) 'Bold' $m[1]; $t.HorizontalAlignment = 'Center'; $t.VerticalAlignment = 'Center'
    $b = New-IpBorder -Child $t -Bg $m[2] -Radius ($Size / 2); $b.Width = $Size; $b.Height = $Size; $b.VerticalAlignment = 'Top'
    if ($State -eq 'wait') { $b.BorderBrush = Get-IpBrush $script:Col.Line; $b.BorderThickness = '2' }
    return $b
}
function Get-IpPlural { param([int] $N, [string] $One, [string] $Few, [string] $Many)
    if ($N -eq 1) { return $One } if ($N -gt 1 -and $N -lt 5) { return $Few } return $Many
}

function Invoke-IpSafe {
    param([Parameter(Mandatory)] [scriptblock] $Script)
    try { & $Script } catch { Write-IpUiError $_ }
}
function Write-IpUiError { param($Err)
    $msg = if ($Err -is [Management.Automation.ErrorRecord]) { "$($Err.Exception.Message) ($($Err.InvocationInfo.PositionMessage -replace '\s+', ' '))" } else { "$Err" }
    try { Write-IpLog -Settings $script:S.Settings -Level Error -Message "Chyba okna: $msg" } catch { }
    $short = ($msg -split ' \(At ')[0]
    try { Show-IpToast ('Nastala chyba, okno pokračuje dál: ' + $short + ' (podrobnosti v logu)') -Seconds 15 } catch { }
}

$script:ToastTimer = $null
$script:ToastPopup = $null
function Get-IpTopWindow {
    # Otevřené doplňkové okno (je modální a hlavní okno zakrývá), jinak $null.
    foreach ($x in @($script:S.StatusWin, $script:S.NasWin, $script:S.ManualWin, $script:S.L.Win, $script:S.B.Win, $script:S.K.Win)) { if ($x -and $x.IsVisible) { return $x } }
    return $null
}
function Hide-IpToast {
    $script:C.Toast.Visibility = 'Collapsed'
    if ($script:ToastPopup) { $script:ToastPopup.IsOpen = $false }
    if ($script:ToastTimer) { $script:ToastTimer.Stop() }
}
function Show-IpToast { param([string] $Text, [double] $Seconds = 0)
    Hide-IpToast
    $top = if ($env:IP_SNAP_DIR -and -not $env:IP_TOAST_TEST) { $null } else { Get-IpTopWindow }
    if ($top) {
        if (-not $script:ToastPopup) {
            $tx = New-IpText '' 13.5 'Normal' '#FFFFFF' -Wrap
            $bd = New-IpBorder -Child $tx -Bg '#13232A' -Padding '16,12'; $bd.MaxWidth = 520
            $pp = New-Object Windows.Controls.Primitives.Popup; $pp.Child = $bd; $pp.StaysOpen = $true; $pp.Focusable = $false; $pp.Placement = 'Relative'
            $script:ToastPopup = $pp
        }
        $pp = $script:ToastPopup; $pp.Child.Child.Text = $Text
        $pp.Child.Measure((New-Object Windows.Size 520, 1000))
        if (-not [object]::ReferenceEquals($pp.PlacementTarget, $top)) { $top.Add_Closed({ Hide-IpToast }); $top.Add_Deactivated({ if ($script:ToastPopup) { $script:ToastPopup.IsOpen = $false } }) }
        $pp.PlacementTarget = $top; $pp.HorizontalOffset = 28; $pp.VerticalOffset = [Math]::Max(60, $top.ActualHeight - 100 - $pp.Child.DesiredSize.Height)
        $pp.IsOpen = $true
    }
    else { $script:C.ToastText.Text = $Text; $script:C.Toast.Visibility = 'Visible' }
    if (-not $script:ToastTimer) {
        $script:ToastTimer = New-Object Windows.Threading.DispatcherTimer
        $script:ToastTimer.Add_Tick({ Hide-IpToast })
    }
    # delší text zůstane déle
    $script:ToastTimer.Interval = [TimeSpan]::FromSeconds([Math]::Max($Seconds, [Math]::Max(5, 2 + $Text.Length / 15)))
    $script:ToastTimer.Start()
}

#endregion

#region Stav a výpočty

function Get-IpAllItems { return @($script:S.Catalog.Items) + @($script:S.Allowed.Values) }
function Get-IpHealthCheck { param([string] $Key) return @($script:S.Health | Where-Object Key -eq $Key) | Select-Object -First 1 }
function Get-IpState { param([string] $Key) $c = Get-IpHealthCheck $Key; if ($c) { return $c.State } return 'na' }

function Get-IpCtx {
    # Drží se, dokud se nezmění stav, uživatel, winget nebo přiřazené jazyky (volá se pro každou položku).
    $s0 = $script:S; $k = $s0.CtxKey
    if ($s0.Ctx -and $k -and [object]::ReferenceEquals($k[0], $s0.Health) -and [object]::ReferenceEquals($k[1], $s0.User) -and $k[2] -eq $s0.Winget -and [object]::ReferenceEquals($k[3], $s0.LangAssign)) { return $s0.Ctx }
    $s0.CtxKey = @($s0.Health, $s0.User, $s0.Winget, $s0.LangAssign)
    $s0.Ctx = @{
        NasOk = (Get-IpState 'nas') -ne 'err' -and (Get-IpState 'nas') -ne 'na'
        NetOk = (Get-IpState 'inet') -ne 'err' -and (Get-IpState 'inet') -ne 'na'
        Winget = $script:S.Winget; User = $script:S.User
        Lang = $(if ($script:S.User) { Get-IpInstallLanguage -Map $script:S.LangAssign -Sid $script:S.User.Sid } else { '' })
    }
    return $s0.Ctx
}
function Get-IpScopeOf { param($Item)
    if ($Item.Scope -eq 'machine') { return 'all' }
    if ($script:S.Scope.ContainsKey($Item.Id)) { return $script:S.Scope[$Item.Id] }
    if ($script:S.Mode -eq 'all') { return 'all' }
    if ($script:S.Mode -eq 'user' -and $script:S.User) { return 'user' }
    if ($Item.Recommended -eq 'user' -and -not $script:S.User) { return 'all' }
    return $Item.Recommended
}
function Get-IpPlan { param($Item)
    $v = if ($script:S.Ver.ContainsKey($Item.Id)) { $script:S.Ver[$Item.Id] } else { '' }
    $sc = Get-IpScopeOf $Item; $ol = [string]$script:S.OffLang[$Item.Id]; $ctx = Get-IpCtx; $ix = $script:S.Index
    if ($Item.Exception) { return Resolve-IpPlanEntry -Item $Item -Index $ix -Ctx $ctx -Version $v -Scope $sc -OfficeLang $ol }
    # Plán se při překreslení počítá mnohokrát – drží se, dokud se nezmění stav (Ctx), index NAS nebo volby položky.
    $fc = [bool]($ix -and $ix.FromCache)
    if (-not $script:S.PlanCache -or -not [object]::ReferenceEquals($script:S.PlanCtx, $ctx) -or -not [object]::ReferenceEquals($script:S.PlanIx, $ix) -or $script:S.PlanFc -ne $fc) {
        $script:S.PlanCache = @{}; $script:S.PlanCtx = $ctx; $script:S.PlanIx = $ix; $script:S.PlanFc = $fc
    }
    $key = "$($Item.Id)|$v|$sc|$ol"
    $p = $script:S.PlanCache[$key]
    if (-not $p) { $p = Resolve-IpPlanEntry -Item $Item -Index $ix -Ctx $ctx -Version $v -Scope $sc -OfficeLang $ol; $script:S.PlanCache[$key] = $p }
    return $p
}
function Get-IpStatusText { param($Item)
    if ($Item.Exception) { return @('miss', 'ruční výjimka') }
    $st = $script:S.Installed[$Item.Id]
    if (-not $st -or -not $st.Installed) { return @('miss', 'Chybí') }
    $rec = @(Get-IpCandidates -Index $script:S.Index -ItemId $Item.Id | Where-Object Recommended) | Select-Object -First 1
    $v = if ($st.Version) { " $($st.Version)" } else { '' }
    if ($rec -and $st.Version -and $rec.Version -notmatch '^\d{4}-' -and (Compare-IpVersion $rec.Version $st.Version) -gt 0) { return @('upd', "Má$v · na NAS novější") }
    $who = if ($st.Scope -eq 'user') { ' (jen uživatel)' } else { '' }
    return @('ok', "Nainstalováno$v$who")
}
function Test-IpBusy { return [bool]($script:S.Run -and -not $script:S.Run.Done) }
function Get-IpSelected { return @(Get-IpAllItems | Where-Object { $script:S.Sel.Contains($_.Id) }) }

#endregion

#region Úlohy na pozadí

function Start-IpJob {
    param([Parameter(Mandatory)] [string] $Kind, [Parameter(Mandatory)] [scriptblock] $Script, [hashtable] $Params = @{})
    # Fond runspace: moduly se načtou jednou a úlohy je sdílí (dřív nový runspace + import 7 modulů
    # při každé úloze, tj. i při kontrole stavu každou minutu – na slabších PC znatelná zátěž).
    if (-not $script:S.Pool) {
        $iss = [initialsessionstate]::CreateDefault()
        try { $iss.ExecutionPolicy = [Microsoft.PowerShell.ExecutionPolicy]::Bypass } catch { }
        $iss.ImportPSModule(@('Common', 'NasIndex', 'Health', 'Install', 'Language', 'Broker', 'Backup', 'Cleanup' | ForEach-Object { Join-Path $script:S.SrcDir "$_.psm1" }))
        $pool = [runspacefactory]::CreateRunspacePool(1, 8, $iss, $Host)
        $pool.CleanupInterval = [TimeSpan]::FromHours(12)   # nečinné runspace nezahazovat (moduly by se znovu načítaly z NAS)
        $pool.ApartmentState = 'STA'; $pool.ThreadOptions = 'ReuseThread'; $pool.Open()
        $script:S.Pool = $pool
    }
    $ps = [powershell]::Create(); $ps.RunspacePool = $script:S.Pool
    [void]$ps.AddScript($Script)
    foreach ($k in $Params.Keys) { [void]$ps.AddParameter($k, $Params[$k]) }
    [void]$script:S.Jobs.Add([pscustomobject]@{ Kind = $Kind; PS = $ps; RS = $null; Handle = $ps.BeginInvoke() })
}

$script:HealthJob = {
    param($Settings, $Catalog, $Queue, [bool] $Rescan, $OldIndex, [bool] $Broker, [hashtable] $AppxCache)
    $user = Get-IpLoggedOnUser
    $winget = Find-IpWinget
    $nas = Test-IpNas -Settings $Settings
    $net = Test-IpInternet -Settings $Settings
    $index = $OldIndex
    if ($Rescan -or -not $index -or ($index.FromCache -and $nas.Ok)) {   # NAS je zpět: uložený index nahradit čerstvým
        if ($nas.Ok) { $index = Invoke-IpNasScan -Settings $Settings -Catalog $Catalog -Queue $Queue }
        else {
            $c = Read-IpIndexCache -Path $Settings.IndexPath
            if ($c) { $index = ConvertFrom-IpIndexJson $c; $index.FromCache = $true }
        }
    }
    elseif ($index -and -not $nas.Ok) { $index.FromCache = $true }
    $installed = Get-IpInstalledState -Items $Catalog.Items -User $user -AppxCache $AppxCache
    $health = Get-IpHealth -Settings $Settings -Catalog $Catalog -Index $index -Nas $nas -Net $net -User $user -WingetPath $winget -Broker $Broker
    $Queue.Enqueue([pscustomobject]@{ Kind = 'health'; User = $user; Winget = $winget; Index = $index; Installed = $installed; Health = $health })
}

function Start-IpHealthCheck { param([bool] $Rescan = $true, [switch] $Light)
    # -Light = průběžná kontrola na pozadí: hlavní okno se překreslí, jen když se něco změnilo (dřív 2x za minutu cca 1 s)
    if (@($script:S.Jobs | Where-Object Kind -eq 'health').Count) { return }
    $script:S.Checking = $true
    if ($Rescan) { $script:S.ScanMsg = 'Ověřuji NAS, internet a obsah NAS…' }
    if ($Light -and $script:S.ViewKey) { Update-IpHeader; Update-IpStart; if ($script:C.BtnInstall.Visibility -eq 'Visible') { $script:C.BtnInstall.IsEnabled = $false } }
    else { $script:S.ViewKey = ''; Update-IpAll }
    Start-IpJob -Kind 'health' -Script $script:HealthJob -Params @{ Settings = $script:S.Settings; Catalog = $script:S.Catalog; Queue = $script:S.Queue; Rescan = $Rescan; OldIndex = $(if ($Rescan) { $null } else { $script:S.Index }); Broker = [bool]$script:S.UseBroker; AppxCache = $script:S.AppxCache }
}

$script:InstallJob = {
    param($Plan, $Ctx, $Settings, $Queue, $State)
    [void](Invoke-IpInstallBatch -Plan $Plan -Ctx $Ctx -Settings $Settings -Queue $Queue -State $State)
}

# Bez práv správce: instalaci provede systémová úloha, okno jen předává události.
$script:BrokerJob = {
    param($Plan, $Settings, $Queue, $State)
    Invoke-IpBrokerRequest -Plan $Plan -Settings $Settings -Queue $Queue -State $State
}

function Complete-IpJobs {
    foreach ($j in @($script:S.Jobs)) {
        # až po zpracování událostí úlohy z fronty
        if (-not $j.Handle.IsCompleted -or -not $script:S.Queue.IsEmpty) { continue }
        try {
            [void]$j.PS.EndInvoke($j.Handle)
            foreach ($e in $j.PS.Streams.Error) { Write-IpLog -Settings $script:S.Settings -Level Error -Message "Úloha $($j.Kind): $e" }
            # úloha skončila bez závěrečné události (např. výpadek NAS při načítání modulů) – okno by zůstalo navždy zaneprázdněné
            $same = @($script:S.Jobs | Where-Object { -not [object]::ReferenceEquals($_, $j) -and $_.Kind -eq $j.Kind }).Count
            if (-not $same -and (($j.Kind -eq 'install' -and (Test-IpBusy)) -or ($j.Kind -eq 'langsave' -and $script:S.L.Busy) -or ($j.Kind -eq 'bkrun' -and $script:S.B.Busy) -or ($j.Kind -eq 'clrun' -and $script:S.K.Busy) -or ($j.Kind -eq 'cllist' -and $script:S.K.Loading))) { throw 'úloha skončila bez výsledku (podrobnosti v logu)' }
        }
        catch {
            Write-IpLog -Settings $script:S.Settings -Level Error -Message "Úloha $($j.Kind) selhala: $($_.Exception.Message)"
            Show-IpToast "Úloha na pozadí selhala: $($_.Exception.Message)"
            if ($j.Kind -eq 'health') { $script:S.Checking = $false; Update-IpAll }
            if ($j.Kind -eq 'install' -and $script:S.Run) { $script:S.Run.Done = $true; Update-IpAll }
            if ($j.Kind -like 'lang*') { $script:S.L.ThenSave = $false; $script:S.L.PrevDone = $null; $script:S.L.Busy = $false; $script:S.L.Loading = $false; $script:S.L.Searching = $false; Update-IpLangWindow }
            if ($j.Kind -like 'bk*') {
                $B = $script:S.B; $B.UsersLoading = $false; $B.ListLoading = $false; $B.ItemsLoading.Clear()
                if ($j.Kind -eq 'bkrun') { $B.Busy = $false; $B.State = $null }
                Update-IpBackupWindow
            }
            if ($j.Kind -eq 'cllist') { $script:S.K.Loading = $false; $script:S.K.Error = $_.Exception.Message; Update-IpCleanupWindow }
            if ($j.Kind -eq 'clrun') { $script:S.K.Busy = $false; $script:S.K.State = $null; Update-IpCleanupWindow }
        }
        finally { try { $j.PS.Dispose(); if ($j.RS) { $j.RS.Dispose() } } catch { }; $script:S.Jobs.Remove($j) }
    }
}

function Invoke-IpPump {
    $m = $null; $n = 0; $dirty = $false; $runDirty = $false; $langDirty = $false; $whoDirty = $false; $bkDirty = ''; $clDirty = $false
    while ($n -lt 300 -and $script:S.Queue.TryDequeue([ref]$m)) {
        $n++
        try {
            if ([string]$m.Kind -like 'bk*') {
                $r = Receive-IpBkEvent $m
                if ($r -eq 'full') { $bkDirty = 'full' } elseif ($r -eq 'prog' -and -not $bkDirty) { $bkDirty = 'prog' }
                continue
            }
            if ([string]$m.Kind -like 'cl*') { if (Receive-IpClEvent $m) { $clDirty = $true }; continue }
            switch ($m.Kind) {
                'log' { Add-IpLogLine $m.Message }
                'scan' { $script:S.ScanMsg = $m.Message; $script:C.StartSub.Text = $m.Message }
                'health' {
                    if (-not $m.Health -or $null -eq $m.Installed) { $script:S.Checking = $false; $dirty = $true; throw 'Kontrola stavu se nedokončila (NAS nedostupný?).' }
                    $newIx = -not [object]::ReferenceEquals($m.Index, $script:S.Index)
                    $script:S.User = $m.User; $script:S.Winget = $m.Winget; $script:S.Index = $m.Index
                    $script:S.Installed = $m.Installed; $script:S.Health = @($m.Health); $script:S.Checking = $false
                    $script:S.CheckedAt = Get-Date; $dirty = $true
                    if ($newIx -and $script:S.NasWin) { Update-IpNasWindow }
                    if ($env:IP_DEBUG -and -not $script:S.DebugDone) { $script:S.DebugDone = $true; [void]$script:S.Win.Dispatcher.BeginInvoke([Action] { Invoke-IpSafe { Invoke-IpDebugView } }) }
                }
                'item' {
                    $r = $script:S.Run; if ($r) { $e = $r.Entries | Where-Object Id -eq $m.Id | Select-Object -First 1
                        if ($e) { if ($m.Status -in @('running', 'attn') -and $e.Status -notin @('running', 'attn')) { $e.Started = Get-Date }; $e.Status = $m.Status; $e.Msg = $m.Message }; $runDirty = $true }
                }
                'result' {
                    $r = $script:S.Run; $res = $m.Result
                    if ($r) {
                        $e = $r.Entries | Where-Object Id -eq $res.Id | Select-Object -First 1
                        if ($e) {
                            $e.Status = switch ($res.Result) { 'Success' { 'ok' } 'Reboot' { 'ok' } 'Manual' { 'todo' } 'Skipped' { 'skip' } 'Cancelled' { 'cancel' } default { 'err' } }
                            if ($e.Status -eq 'ok' -and [bool](Get-IpValue $res 'Verify' $false)) { $e.Status = 'todo' }
                            $e.Msg = $res.Message
                            $e.Result = $res
                        }
                        if ($res.Result -eq 'Reboot') { $r.Reboot = $true }
                        $runDirty = $true
                    }
                }
                'dialog' { if ($script:S.Run) { $script:S.Run.Dialogs.Add($m); $runDirty = $true; Show-IpToast "Instalátor zobrazil okno »$($m.Title)«. Pokud čeká na odpověď, dokončete ho." } }
                'interactive' {
                    if ($m.On) { Show-IpToast 'Otevřelo se okno instalátoru – dokončete ho. Toto okno se zatím zmenšilo.'; $script:S.Win.WindowState = 'Minimized' }
                    else { $script:S.Win.WindowState = 'Maximized'; $script:S.Win.Activate() | Out-Null }
                }
                'done' { if ($script:S.Run) { $script:S.Run.Done = $true; $runDirty = $true; $script:S.AppxCache.Clear(); Start-IpHealthCheck -Rescan $false } }
                'langusers' {
                    $L = $script:S.L; $L.Loading = $false; $L.Error = [string]$m.Error
                    if ($m.Languages) { $L.Data = $m; $script:S.Langs = $m.Languages; $script:S.LangAssign = $m.Assign }
                    $langDirty = $true; $whoDirty = $true
                }
                'langfound' { $L = $script:S.L; $L.Searching = $false; $L.Found = @($m.Users); $L.FindError = [string]$m.Error; $langDirty = $true }
                'langlog' { [void]$script:S.L.Log.Add($m); Add-IpLogLine "Jazyk: $($m.Message)"; $langDirty = $true }
                'langdone' {
                    $L = $script:S.L; $L.Busy = $false; $L.Del.Clear()
                    # výsledek smazání + následného uložení jazyka zobrazit dohromady
                    if ($L.PrevDone) { $m = [pscustomobject]@{ Kind = 'langdone'; Results = @(@($L.PrevDone.Results) + @($m.Results)); Reboot = $m.Reboot; Relogon = $m.Relogon }; $L.PrevDone = $null }
                    $L.Done = $m
                    $chain = [bool]$L.ThenSave; $L.ThenSave = $false
                    if ($chain) { Save-IpLanguage -KeepLog }
                    if (-not $L.Busy) {
                        $L.Pending = @{}; $L.MachineSel = @{ SystemLocale = ''; TimeZone = '' }; $L.Extra = [ordered]@{}; $L.Found = @()
                        $bad = @($m.Results | Where-Object { $_.State -eq 'err' }).Count
                        Show-IpToast $(if ($bad) { "$bad $(Get-IpPlural $bad 'chyba' 'chyby' 'chyb') – podrobnosti v okně Jazyk uživatelů." } else { 'Hotovo.' })
                        Start-IpLangLoad
                    }
                    $langDirty = $true
                }
            }
        }
        catch { Write-IpUiError $_ }
    }
    Complete-IpJobs
    if ($dirty -and $script:S.Health) {
        # beze změny: stačí lišta, úvodní stránka a tlačítko Instalovat
        $vk = try { Get-IpViewKey } catch { '' }
        if ($vk -and $vk -eq $script:S.ViewKey -and -not $runDirty -and -not $whoDirty -and -not $script:S.Run) {
            Update-IpHeader; Update-IpStart; $script:C.BtnInstall.IsEnabled = [bool]$script:S.CanInstall; $dirty = $false
            if ($script:S.StatusWin) { Update-IpStatusWindow }
        }
        else { $script:S.ViewKey = $vk }
    }
    if ($dirty) { Update-IpAll; if ($script:S.StatusWin) { Update-IpStatusWindow } }
    elseif ($runDirty) { Update-IpMiddle; Update-IpLeftRightEnabled }
    elseif ($whoDirty) { Update-IpBundles }
    if ($langDirty) { Update-IpLangWindow }
    if ($bkDirty -eq 'full') { Update-IpBackupWindow } elseif ($bkDirty -eq 'prog') { Update-IpBkProgress }
    if ($clDirty) { Update-IpCleanupWindow }
    Update-IpRunClock
    if ($script:S.RetryIds -and -not $script:S.Checking) {
        $rid = $script:S.RetryIds; $script:S.RetryIds = $null
        $its = @(Get-IpAllItems | Where-Object { $rid -contains $_.Id })
        if ($its.Count) { Start-IpInstall -Only $its }
        if (-not (Test-IpBusy)) { Update-IpMiddle }
    }
    # tlačítka v ostatních otevřených oknech (čekala na konec úlohy)
    if ($runDirty -or $bkDirty -eq 'full' -or $clDirty) { Update-IpLangFooter; Update-IpBkFooter; Update-IpClFooter }
}

function Add-IpLogLine { param([string] $Line)
    $b = $script:C.LogBox
    $b.AppendText($Line + "`r`n")
    if ($b.LineCount -gt 3000) { $b.Text = ($b.Text -split "`r`n" | Select-Object -Last 2000) -join "`r`n" }
    $b.ScrollToEnd()
}

#endregion

#region Horní lišta a úvodní kontrola

function Update-IpHeader {
    $p = $script:C.LedPanel; $p.Children.Clear()
    foreach ($k in 'nas', 'inet', 'sophos', 'font', 'index') {
        $c = Get-IpHealthCheck $k
        $st = if ($script:S.Checking -and -not $c) { 'na' } elseif ($c) { $c.State } else { 'na' }
        $led = switch ($st) { 'ok' { $script:Col.LedOk } 'warn' { $script:Col.LedWarn } 'err' { $script:Col.LedErr } default { '#7F949A' } }
        $sp = New-IpPanel 'Horizontal'
        $e = New-Object Windows.Shapes.Ellipse; $e.Width = 10; $e.Height = 10; $e.Fill = Get-IpBrush $led; $e.Margin = '0,0,7,0'; $e.VerticalAlignment = 'Center'
        $e.Effect = New-Object Windows.Media.Effects.DropShadowEffect -Property @{ Color = ([Windows.Media.ColorConverter]::ConvertFromString($led)); BlurRadius = 8; ShadowDepth = 0; Opacity = 0.9 }
        [void]$sp.Children.Add($e)
        $label = @{ nas = 'NAS'; inet = 'Internet'; sophos = 'Sophos'; font = 'Písmo'; index = 'Index' }[$k]
        [void]$sp.Children.Add((New-IpText $label 12.5 'SemiBold' $script:Col.HdFg))
        $word = if ($c) { $c.Word } else { 'ověřuji' }
        [void]$sp.Children.Add((New-IpText " $word" 12.5 'Normal' $script:Col.HdMuted))
        [void]$sp.Children.Add((New-IpText '  ⓘ' 12.5 'Normal' '#5CC6D1'))
        $b = New-Object Windows.Controls.Button
        $b.Style = $script:S.Win.FindResource('HdBtn'); $b.Content = $sp; $b.Tag = $k; $b.Margin = '0,0,5,0'; $b.Padding = '9,4'
        $b.ToolTip = if ($c) { "$($c.Title) – klikněte pro vysvětlení a návod" } else { 'Ověřuji…' }
        $b.Add_Click({ param($s, $e) Invoke-IpSafe { Show-IpStatusWindow -Key $s.Tag } })
        [void]$p.Children.Add($b)
    }
    $ex = $script:S.Allowed.Count
    $script:C.BtnNas.Content = if ($ex) { "Obsah NAS · $ex $(Get-IpPlural $ex 'výjimka' 'výjimky' 'výjimek')" } else { 'Obsah NAS' }
}

function Update-IpStart {
    $list = $script:C.CheckList; $list.Children.Clear()
    $checks = if ($script:S.Checking -or -not $script:S.Health) {
        foreach ($k in 'admin', 'nas', 'inet', 'sophos', 'font', 'disk', 'index') {
            $old = Get-IpHealthCheck $k
            [pscustomobject]@{ Key = $k; Long = $(if ($old) { $old.Long } else { @{ admin = 'Oprávnění správce'; nas = 'Síťová cesta NAS'; inet = 'Připojení k internetu'; sophos = 'Instalátor Sophos'; font = 'Písmo Code128'; disk = 'Volné místo na disku'; index = 'Obsah NAS (index instalátorů)' }[$k] }); State = 'run'; Title = 'Ověřuji…'; Detail = ''; Steps = @() }
        }
    } else { $script:S.Health }
    foreach ($c in $checks) {
        $g = New-Object Windows.Controls.Grid; $g.Margin = '26,10,26,10'
        foreach ($w in @('32', '*', 'Auto')) { $cd = New-Object Windows.Controls.ColumnDefinition; $cd.Width = $w; $g.ColumnDefinitions.Add($cd) }
        $ic = New-IpStateIcon $c.State; [void]$g.Children.Add($ic)
        $sp = New-IpPanel; [Windows.Controls.Grid]::SetColumn($sp, 1); $sp.Margin = '10,0,10,0'
        [void]$sp.Children.Add((New-IpText $c.Long 14.5 'SemiBold'))
        $d = if ($c.State -eq 'run') { 'Ověřuji…' } else { "$($c.Title). $($c.Detail)" }
        [void]$sp.Children.Add((New-IpText $d 13 'Normal' $script:Col.Muted -Wrap -Margin '0,2,0,0'))
        if ($c.State -in @('warn', 'err') -and @($c.Steps).Count) {
            $fx = New-IpPanel
            [void]$fx.Children.Add((New-IpText 'CO UDĚLAT' 11 'SemiBold' $script:Col.Muted -Margin '0,0,0,4'))
            $i = 0; foreach ($st in $c.Steps) { $i++; [void]$fx.Children.Add((New-IpText "$i. $($st[0])" 13 'Normal' '' -Wrap)) }
            $lnk = New-IpButton 'Podrobný návod krok za krokem →' 'Link' $c.Key '0,6,0,0'; $lnk.HorizontalAlignment = 'Left'; $lnk.Padding = '0,2'
            $lnk.Add_Click({ param($s, $e) Invoke-IpSafe { Show-IpStatusWindow -Key $s.Tag } })
            [void]$fx.Children.Add($lnk)
            [void]$sp.Children.Add((New-IpBorder -Child $fx -Bg $script:Col.Surface2 -BorderColor $script:Col.Line2 -Thickness '1' -Radius 8 -Padding '14,10' -Margin '0,10,0,0'))
        }
        [void]$g.Children.Add($sp)
        $word = @{ ok = 'V POŘÁDKU'; warn = 'PROBLÉM'; err = 'NEFUNGUJE'; run = 'OVĚŘUJI'; na = '' }[$c.State]
        $col = @{ ok = $script:Col.Ok; warn = $script:Col.Warn; err = $script:Col.Err; run = $script:Col.Muted; na = $script:Col.Muted }[$c.State]
        $wt = New-IpText $word 11.5 'Bold' $col; [Windows.Controls.Grid]::SetColumn($wt, 2); $wt.Margin = '0,4,0,0'
        [void]$g.Children.Add($wt)
        [void]$list.Children.Add($g)
        [void]$list.Children.Add((New-IpBorder -BorderColor $script:Col.Line2 -Thickness '0,1,0,0'))
    }
    $block = -not $script:S.Checking -and @($script:S.Health | Where-Object { $_.Blocking -and $_.State -eq 'err' }).Count
    $warn = -not $script:S.Checking -and @($script:S.Health | Where-Object { $_.State -ne 'ok' }).Count
    $script:C.StartMsg.Text = if ($script:S.Checking) { $script:S.ScanMsg }
    elseif ($block) { 'Povinné položky se teď nenainstalují. Otevřete návod u červené položky, opravte to a zkontrolujte znovu. Nebo pokračujte – aplikace na ně upozorní před instalací i v souhrnu.' }
    elseif (-not $script:S.Health) { 'Kontrola se nedokončila. Klikněte na Zkontrolovat znovu.' }
    elseif ($warn) { 'Můžete pokračovat. U oranžových položek je návod, jak problém odstranit.' }
    else { 'Vše je připraveno.' }
    $script:C.BtnGo.Content = if ($block) { 'Pokračovat s omezením' } else { 'Pokračovat' }
    $script:C.BtnGo.IsEnabled = -not $script:S.Checking
    $script:C.BtnRecheck.IsEnabled = -not $script:S.Checking
    $script:C.StartSub.Text = if ($script:S.Checking) { $script:S.ScanMsg } else { "$([Environment]::MachineName) · kontrola před spuštěním" + $(if ($script:S.CheckedAt) { " · $($script:S.CheckedAt.ToString('H:mm:ss'))" } else { '' }) }
}

function Set-IpPage { param([string] $Page)
    $script:S.Page = $Page
    $script:C.PageStart.Visibility = if ($Page -eq 'start') { 'Visible' } else { 'Collapsed' }
    $script:C.PageMain.Visibility = if ($Page -eq 'main') { 'Visible' } else { 'Collapsed' }
    $script:C.TabStart.IsChecked = $Page -eq 'start'; $script:C.TabMain.IsChecked = $Page -eq 'main'
}

#endregion

#region Hlavní okno – sloupec 1 (balíčky)

function Test-IpBundleChanged {
    if ($null -eq $script:S.Bundle) { return $false }
    $b = $script:S.Catalog.Bundles | Where-Object Id -eq $script:S.Bundle
    $want = @($b.Items | Where-Object { $script:S.Catalog.ById.ContainsKey($_) -and (Get-IpPlan $script:S.Catalog.ById[$_]).Ok })
    $have = @(Get-IpSelected | Where-Object { -not $_.Required } | ForEach-Object Id)
    return ($have.Count -ne $want.Count) -or @($have | Where-Object { $want -notcontains $_ }).Count
}

function Update-IpBundles {
    $p = $script:C.BundleList; $p.Children.Clear()
    $onlyReq = $null -eq $script:S.Bundle -and -not @(Get-IpSelected | Where-Object { -not $_.Required }).Count
    foreach ($b in $script:S.Catalog.Bundles) {
        $ok = @($b.Items | Where-Object { (Get-IpPlan $script:S.Catalog.ById[$_]).Ok }).Count; $miss = @($b.Items).Count - $ok
        $sp = New-IpPanel
        $hd = New-IpPanel 'Horizontal'; [void]$hd.Children.Add((New-IpText $b.Name 13.5 'SemiBold'))
        $active = $script:S.Bundle -eq $b.Id
        if ($active -and (Test-IpBundleChanged)) { [void]$hd.Children.Add((New-IpChip 'upraveno' $script:Col.Warn $script:Col.WarnSoft)) ; $hd.Children[1].Margin = '8,0,0,0' }
        [void]$sp.Children.Add($hd)
        [void]$sp.Children.Add((New-IpText $b.Description 12 'Normal' $script:Col.Muted -Wrap))
        [void]$sp.Children.Add((New-IpText ("$ok $(Get-IpPlural $ok 'program' 'programy' 'programů') + povinný základ" + $(if ($miss) { " · $miss nedostupné" } else { '' })) 11.5 'SemiBold' $script:Col.Accent -Wrap -Margin '0,4,0,0'))
        $btn = New-IpButton '' 'Btn' $b.Id '0,0,0,8' '10,9'; $btn.Content = $sp; $btn.HorizontalContentAlignment = 'Stretch'; $btn.FontWeight = 'Normal'
        if ($active) { $btn.Background = Get-IpBrush $script:Col.AccentSoft; $btn.BorderBrush = Get-IpBrush $script:Col.Accent; $btn.BorderThickness = '2' }
        $btn.Add_Click({ param($s, $e) Invoke-IpSafe { Select-IpBundle $s.Tag } })
        [void]$p.Children.Add($btn)
    }
    $sp = New-IpPanel; [void]$sp.Children.Add((New-IpText 'Jen povinný základ' 13.5 'SemiBold')); [void]$sp.Children.Add((New-IpText 'Bez balíčku, programy přidáte vpravo' 12 'Normal' $script:Col.Muted -Wrap))
    $btn = New-IpButton '' 'Btn' '' '0,0,0,8' '10,9'; $btn.Content = $sp; $btn.HorizontalContentAlignment = 'Stretch'; $btn.FontWeight = 'Normal'
    $btn.Background = Get-IpBrush $(if ($onlyReq) { $script:Col.AccentSoft } else { 'Transparent' }); if ($onlyReq) { $btn.BorderBrush = Get-IpBrush $script:Col.Accent }
    $btn.Add_Click({ param($s, $e) Invoke-IpSafe { Clear-IpSelection } })
    [void]$p.Children.Add($btn)
    $u = if ($script:S.User) { $script:S.User.Name } else { 'nikdo' }
    $lg = if ($script:S.User -and $script:S.LangAssign -and $script:S.LangAssign.ContainsKey($script:S.User.Sid)) { [string]$script:S.LangAssign[$script:S.User.Sid].Name } else { 'podle Windows' }
    $script:C.WhoText.Text = "Počítač: $([Environment]::MachineName)`nPřihlášen: $u`nSpuštěno jako: $([Environment]::UserDomainName)\$([Environment]::UserName)`nJazyk instalací: $lg"
}

function Select-IpBundle { param([string] $Id)
    $b = $script:S.Catalog.Bundles | Where-Object Id -eq $Id
    $script:S.Sel.Clear(); foreach ($i in $script:S.Catalog.Items | Where-Object Required) { [void]$script:S.Sel.Add($i.Id) }
    $add = @($b.Items | Where-Object { (Get-IpPlan $script:S.Catalog.ById[$_]).Ok }); foreach ($i in $add) { [void]$script:S.Sel.Add($i) }
    $script:S.Bundle = $Id
    $miss = @($b.Items).Count - $add.Count
    # bez nedostupných programů není co hlásit – výběr je vidět
    if ($miss) { Show-IpToast ("Balíček »$($b.Name)«: $($add.Count) $(Get-IpPlural $add.Count 'program' 'programy' 'programů') + povinný základ" + $(if ($miss) { " · $miss teď nedostupné (viz kontrolky)" } else { '' }) + '. Upravit ho můžete vpravo.') }
    Update-IpMainSel
}
function Clear-IpSelection {
    $script:S.Sel.Clear(); foreach ($i in $script:S.Catalog.Items | Where-Object Required) { [void]$script:S.Sel.Add($i.Id) }
    $script:S.Bundle = $null
    Show-IpToast 'Zůstal jen povinný základ. Programy přidáte vpravo.'
    Update-IpMain
}

#endregion

#region Hlavní okno – sloupec 2 (vybrané programy)

function Get-IpSourceChip { param($Item, $Plan)
    if (-not $Plan.Ok) { return New-IpChip 'nedostupné' $script:Col.Err $script:Col.ErrSoft $Plan.Reason }
    $ctx = Get-IpCtx
    if ($Plan.Source -eq 'nas') {
        if ($Item.Winget -and $ctx.NetOk -and $script:S.Winget) { return New-IpChip 'NAS + internet' $script:Col.Ok $script:Col.OkSoft 'Nejdřív z NAS, při chybě z internetu' }
        return New-IpChip 'jen NAS' $script:Col.Warn $script:Col.WarnSoft $(if ($Item.Winget) { 'Internet nefunguje – záloha přes winget teď není k dispozici' } else { 'Program je jen na NAS' })
    }
    $onNas = $Item.Sources -contains 'nas' -and @(Get-IpCandidates -Index $script:S.Index -ItemId $Item.Id).Count
    if ($onNas -and $Item.Sources[0] -eq 'winget') {
        # Internet je pro tento program první volba (na NAS je jen online instalátor nebo instalátor s oknem).
        return New-IpChip 'internet' $script:Col.Muted $script:Col.Surface2 'Z internetu tiše přes winget; instalátor na NAS je jen online nebo s oknem'
    }
    if ($onNas -and -not $Item.NasNeedsInternet) {
        return New-IpChip 'internet (záloha)' $script:Col.Accent $script:Col.AccentSoft 'NAS je nedostupný, použije se internet'
    }
    return New-IpChip 'jen internet' $script:Col.Muted $script:Col.Surface2 'Stáhne se z internetu přes winget'
}

function Get-IpTags { param($Item, $Plan)
    $sp = New-IpPanel 'Horizontal'
    $nt = New-IpText $Item.Name 13.5 'SemiBold' $(if ($Plan.Ok) { '' } else { $script:Col.Muted }) -Margin '0,0,8,0'; $nt.ToolTip = $Item.Name; [void]$sp.Children.Add($nt)
    if ($Item.Exception) { [void]$sp.Children.Add((New-IpChip 'NEDOPORUČENO' $script:Col.Err $script:Col.ErrSoft 'Skript tento soubor vyloučil. Povoleno ručně jen pro tuto relaci.')) }
    $inter = $Item.Interactive -or $Item.Exception -or ($Plan.Ok -and $Plan.Source -eq 'nas' -and ($Item.NasInteractive -or ($Plan.Candidate -and $Plan.Candidate.Kind -eq 'exe' -and -not (Get-IpValue $Item.Args 'exe' ''))))
    if ($inter) { [void]$sp.Children.Add((New-IpChip 'S OKNEM' $script:Col.Warn $script:Col.WarnSoft 'Instalátor neumí ověřenou tichou instalaci – otevře vlastní okno')) }
    return $sp
}

function Test-IpNarrow { return ($script:S.Win.ActualWidth -gt 0 -and $script:S.Win.ActualWidth -lt 1450) }
function Add-IpSelColumns { param($Grid)
    # Pružný je jen název. Víc poměrných sloupců s minimem se v každém řádku rozložilo jinak a na notebooku
    # (1366 px) přetekly přes okraj – nebyl vidět stav ani křížek.
    $cols = if (Test-IpNarrow) { @('*', '100', '142', '148', '108', '34') } else { @('*', '112', '165', '165', '130', '36') }
    foreach ($c in $cols) { $cd = New-Object Windows.Controls.ColumnDefinition; $cd.Width = $c; $Grid.ColumnDefinitions.Add($cd) }
}
function Set-IpColumns {
    # Na užším okně ustoupí postranní sloupce prostřední tabulce. Překreslí se jen při přechodu přes hranici.
    $n = Test-IpNarrow
    if ($script:S.Narrow -eq $n) { return }
    $script:S.Narrow = $n
    $script:C.ColLeft.Width = if ($n) { 220 } else { 250 }; $script:C.ColRight.Width = if ($n) { 340 } else { 380 }
    $script:C.SelList.Margin = if ($n) { '12,8,12,24' } else { '20,8,20,24' }
    if ($script:S.Health) { Update-IpMiddle }
}
function Confirm-IpVersion { param([string] $Id, [string] $Version)
    # Starší Sophos: upozornit, že výsledek je stejný, jen to trvá déle. Vrací $true = vybrat.
    $it = $script:S.Catalog.ById[$Id]
    if ($it -and @($it.Variants).Count) { return (Confirm-IpVariant -Item $it -Version $Version) }
    if (-not $it -or $it.Type -ne 'sophos') { return $true }
    $cands = @(Get-IpCandidates -Index $script:S.Index -ItemId $Id)
    $rec = @($cands | Where-Object Recommended)[0]
    if (-not $rec -or $rec.Version -eq $Version -or (Get-IpPlan $it).Version -eq $Version) { return $true }
    $a = Show-IpBkConfirm -Title "Použít starší instalátor Sophos $($Version)?" -WindowTitle 'Instalátor Sophos' -Owner $script:S.Win -Lines @(
        "Doporučený je $($rec.Version). Se starším instalátorem $Version se dostanete ke stejné verzi – Sophos se hned po instalaci sám aktualizuje.",
        'Jen to potrvá déle a stáhne se víc dat. Starší instalátor použijte jen když nový nefunguje.') -Buttons @(, @('go', 'Přesto použít starší', 'Btn'))
    return [bool]$a
}
function Confirm-IpVariant { param($Item, [string] $Version)
    # TeamViewer Host / Full se navzájem vylučují. Když je na PC jiná varianta než vybraná, malé okno nabídne:
    # přejít na vybranou (stávající se odinstaluje), ponechat stávající (a aktualizovat, je-li novější), nebo nic.
    # Vrací $true = vybranou verzi použít; jinak výběr nastaví samo (nebo nechá beze změny).
    $cands = @(Get-IpCandidates -Index $script:S.Index -ItemId $Item.Id)
    $sel = @($cands | Where-Object Version -eq $Version)[0]
    $sv = if ($sel) { Get-IpVariant -Item $Item -Rel $sel.Rel } else { $null }
    $iv = Get-IpInstalledVariant -Item $Item
    if (-not $sv -or -not $iv -or $iv.Id -eq $sv.Id) { return $true }
    $cur = @($cands | Where-Object { ('/' + $_.Rel) -like "*$($iv.Path)*" })[0]
    $st = $script:S.Installed[$Item.Id]; $have = if ($st -and $st.Version) { [string]$st.Version } else { '' }
    $curNum = if ($cur) { ($cur.Version -split ' · ')[0] } else { '' }
    $upd = $cur -and $have -and (Compare-IpVersion $curNum $have) -gt 0
    $short = @{ host = 'Host'; full = 'Full' }
    $lines = @(
        "Na tomto PC je $($iv.Name) – varianta $($iv.Label)$(if ($have) { ", verze $have" }). Vybrali jste variantu $($sv.Label). Obě nemohou být nainstalované zároveň.",
        '•  pro PC (Host): jen vzdálený přístup na tento počítač, běží na pozadí – pro běžné uživatele.',
        '•  pro správu (Full): plný TeamViewer pro připojování k jiným počítačům – pro IT.',
        $(if (-not $cur) { "Instalátor varianty $($iv.Label) na NAS není – ponechat ji jde jen beze změny." } elseif ($upd) { "Pro variantu $($iv.Label) je na NAS novější verze $curNum – při ponechání se aktualizuje." } else { "Varianta $($iv.Label) je v aktuální verzi ($curNum) – aktualizace není potřeba." }))
    $btn = @(, @('switch', "Přejít na $($short[$sv.Id]) ($($sv.Label))", 'Primary'))
    $btn += , @('keep', $(if ($upd) { "Ponechat $($short[$iv.Id]) a aktualizovat" } else { "Ponechat $($short[$iv.Id])" }), 'Btn')
    $a = Show-IpBkConfirm -Title "TeamViewer: přejít na variantu $($sv.Label)?" -Lines $lines -Buttons $btn -Icon 'info' -Owner $script:S.Win -WindowTitle $Item.Name -CancelText 'Nic neměnit' -Width 780
    if ($a -eq 'switch') { return $true }
    if ($a -eq 'keep' -and $cur) { $script:S.Ver[$Item.Id] = $cur.Version }
    return $false
}
function New-IpSelRow { param($Item)
    $plan = Get-IpPlan $Item
    $g = New-Object Windows.Controls.Grid; $g.Margin = '14,8,8,8'
    Add-IpSelColumns $g
    $nm = New-IpPanel; $nm.VerticalAlignment = 'Center'
    [void]$nm.Children.Add((Get-IpTags $Item $plan))
    if (-not $plan.Ok) { $sub = New-IpText "Nenainstaluje se: $($plan.Reason)" 12 'Normal' $script:Col.Err -Wrap }
    elseif ($Item.Exception) { $sub = New-IpText $Item.Why 12 'Normal' $script:Col.Warn -Wrap }
    elseif ($plan.Source -eq 'nas') { $sub = New-IpText $plan.Candidate.Rel 11.5 'Normal' $script:Col.Muted -Font 'Consolas'; $sub.TextTrimming = 'CharacterEllipsis'; $sub.ToolTip = $plan.Candidate.Path }
    else { $sub = New-IpText 'stáhne se z internetu (winget)' 12 'Normal' $script:Col.Muted }
    [void]$nm.Children.Add($sub)
    if ($plan.Ok -and $plan.Note) { [void]$nm.Children.Add((New-IpText $plan.Note 12 'Normal' $script:Col.Warn -Wrap)) }
    [void]$g.Children.Add($nm)

    $src = Get-IpSourceChip $Item $plan; [Windows.Controls.Grid]::SetColumn($src, 1); [void]$g.Children.Add($src)

    # verze: výběr jen když je na NAS víc verzí
    $cands = @(Get-IpCandidates -Index $script:S.Index -ItemId $Item.Id)
    if ($plan.Ok -and $plan.Source -eq 'nas' -and $cands.Count -gt 1 -and -not $Item.Exception) {
        $cb = New-Object Windows.Controls.ComboBox; $cb.Tag = $Item.Id; $cb.IsEnabled = -not (Test-IpBusy); $cb.VerticalAlignment = 'Center'; $cb.Margin = '0,0,12,0'
        $cb.ToolTip = "Verzí na NAS: $($cands.Count). ★ = doporučená (nejnovější)."
        foreach ($c in $cands) {
            $ci = New-Object Windows.Controls.ComboBoxItem
            $inst = $script:S.Installed[$Item.Id]
            $ci.Content = $c.Version + $(if ($c.Recommended) { ' ★' } elseif ($Item.Type -eq 'sophos') { ' · starší' } else { '' }) + $(if ($inst -and $inst.Installed -and $inst.Version -and (Compare-IpVersion $inst.Version $c.Version) -eq 0) { ' · na PC' } else { '' })
            $ci.Tag = $c.Version; $ci.ToolTip = "$($c.Rel) · $($c.Modified.ToString('d. M. yyyy'))"; [void]$cb.Items.Add($ci)
            if ($c.Version -eq $plan.Version) { $cb.SelectedItem = $ci }
        }
        $cb.Add_SelectionChanged({ param($s, $e) Invoke-IpSafe { if ($s.SelectedItem) { if (Confirm-IpVersion -Id ([string]$s.Tag) -Version ([string]$s.SelectedItem.Tag)) { $script:S.Ver[$s.Tag] = $s.SelectedItem.Tag }; Update-IpMiddle } } })
        $vEl = $cb
    }
    elseif ($plan.Ok -and $Item.Type -eq 'office' -and $plan.Source -eq 'winget') {
        # Office: výběr jazyka instalace
        $cb = New-Object Windows.Controls.ComboBox; $cb.Tag = $Item.Id; $cb.IsEnabled = -not (Test-IpBusy); $cb.VerticalAlignment = 'Center'; $cb.Margin = '0,0,12,0'
        $cb.ToolTip = 'Jazyk Office. Podle uživatele = jazyk z okna Jazyk uživatelů, jinak jazyk Windows.'
        foreach ($l in @([pscustomobject]@{ Id = ''; Name = 'podle uživatele' }) + @($script:S.Catalog.OfficeLanguages)) {
            $ci = New-Object Windows.Controls.ComboBoxItem; $ci.Content = $l.Name; $ci.Tag = $l.Id; [void]$cb.Items.Add($ci)
            if ($l.Id -eq [string]$script:S.OffLang[$Item.Id]) { $cb.SelectedItem = $ci }
        }
        $cb.Add_SelectionChanged({ param($s, $e) Invoke-IpSafe { if ($s.SelectedItem) { $script:S.OffLang[[string]$s.Tag] = [string]$s.SelectedItem.Tag; Update-IpMiddle } } })
        $vEl = $cb
    }
    elseif (-not $plan.Ok) { $vEl = New-IpText '—' 13 'Normal' $script:Col.Muted }
    elseif ($plan.Source -eq 'winget') { $vEl = New-IpText 'nejnovější z winget' 12.5 'Normal' $script:Col.Muted }
    elseif ($Item.NasNeedsInternet) { $vEl = New-IpText 'online instalátor' 12.5 'Normal' $script:Col.Muted }
    else { $vEl = New-IpText $plan.Version 12.5 'Normal' '' -Font 'Consolas'; $vEl.ToolTip = $plan.Version }
    if ($vEl -is [Windows.Controls.TextBlock]) { $vEl.TextTrimming = 'CharacterEllipsis'; $vEl.Margin = '0,0,8,0' }
    $vEl.VerticalAlignment = 'Center'; [Windows.Controls.Grid]::SetColumn($vEl, 2); [void]$g.Children.Add($vEl)

    # pro koho
    if (-not $plan.Ok) { $sEl = New-IpText '—' 13 'Normal' $script:Col.Muted }
    elseif ($Item.Scope -eq 'machine') { $sEl = New-IpText 'jen pro všechny' 12.5 'Normal' $script:Col.Muted; $sEl.ToolTip = $Item.Why }
    else {
        $sEl = New-IpPanel 'Horizontal'; $sEl.ToolTip = $Item.Why
        foreach ($k in 'all', 'user') {
            $rb = New-Object Windows.Controls.RadioButton
            $rb.Style = $script:S.Win.FindResource('Seg'); $rb.GroupName = "scope_$($Item.Id)"; $rb.Tag = "$($Item.Id)|$k"
            $cp = New-IpPanel 'Horizontal'; [void]$cp.Children.Add((New-IpText $(if ($k -eq 'all') { 'Všichni' } else { 'Uživatel' }) 12.5))
            if ($k -eq $Item.Recommended) { $el = New-Object Windows.Shapes.Ellipse; $el.Width = 6; $el.Height = 6; $el.Fill = Get-IpBrush $script:Col.Ok; $el.Margin = '6,0,0,0'; $el.VerticalAlignment = 'Center'; [void]$cp.Children.Add($el) }
            $rb.Content = $cp
            $rb.IsChecked = $plan.Scope -eq $k
            $rb.IsEnabled = -not (Test-IpBusy) -and ($k -eq 'all' -or $script:S.User)
            if ($k -eq 'user') { $rb.BorderThickness = '1' }
            $rb.Add_Checked({ param($s, $e) Invoke-IpSafe { $p = $s.Tag -split '\|'; if ((Get-IpScopeOf $script:S.Catalog.ById[$p[0]]) -ne $p[1] -or -not $script:S.Scope.ContainsKey($p[0])) { $script:S.Scope[$p[0]] = $p[1]; Update-IpMiddle } } })
            [void]$sEl.Children.Add($rb)
        }
    }
    $sEl.VerticalAlignment = 'Center'; [Windows.Controls.Grid]::SetColumn($sEl, 3); [void]$g.Children.Add($sEl)

    $stt = Get-IpStatusText $Item
    $sc = @{ miss = @($script:Col.Muted, 'Transparent'); ok = @($script:Col.Ok, $script:Col.OkSoft); upd = @($script:Col.Accent, $script:Col.AccentSoft) }[$stt[0]]
    $stEl = New-IpChip (@{ ok = 'Nainstalováno'; upd = 'Na NAS novější'; miss = 'Chybí' }[$stt[0]]) $sc[0] $sc[1] $stt[1]; [Windows.Controls.Grid]::SetColumn($stEl, 4); [void]$g.Children.Add($stEl)

    if ($Item.Required) { $rm = New-IpText ([string][char]0xE72E) 14 'Normal' $script:Col.Muted -Font 'Segoe MDL2 Assets'; $rm.ToolTip = 'Povinný program nelze odebrat' }
    else {
        $rm = New-IpButton ([string][char]0xE711) 'Link' $Item.Id; $rm.FontFamily = 'Segoe MDL2 Assets'; $rm.Foreground = Get-IpBrush $script:Col.Muted
        [Windows.Automation.AutomationProperties]::SetName($rm, "Odebrat $($Item.Name)")
        $rm.ToolTip = "Odebrat $($Item.Name) z výběru"; $rm.IsEnabled = -not (Test-IpBusy)
        $rm.Add_Click({ param($s, $e) Invoke-IpSafe { [void]$script:S.Sel.Remove($s.Tag); Show-IpToast "»$((Get-IpAllItems | Where-Object Id -eq $s.Tag).Name)« odebráno z výběru. Vrátit ho můžete vpravo."; Update-IpMainSel } })
    }
    $rm.VerticalAlignment = 'Center'; $rm.HorizontalAlignment = 'Center'; [Windows.Controls.Grid]::SetColumn($rm, 5); [void]$g.Children.Add($rm)
    return $g
}

function Get-IpRunningNames {
    # Názvy běžících procesů – jeden výpis pro všechny položky.
    $h = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($p in [Diagnostics.Process]::GetProcesses()) { try { [void]$h.Add($p.ProcessName) } catch { } finally { $p.Dispose() } }
    return , $h
}

function Get-IpViewKey {
    # Vše z průběžné kontroly, co je vidět v hlavním okně. Když se nezmění, není co překreslovat.
    $s0 = $script:S; $run = Get-IpRunningNames
    $sb = New-Object Text.StringBuilder
    [void]$sb.Append("$($s0.User.Sid)|$($s0.Winget)|$([Runtime.CompilerServices.RuntimeHelpers]::GetHashCode($s0.Index))|$([bool]($s0.Index -and $s0.Index.FromCache))|$([Runtime.CompilerServices.RuntimeHelpers]::GetHashCode($s0.LangAssign))|")
    foreach ($h in @($s0.Health)) { [void]$sb.Append("$($h.Key)=$($h.State)/$($h.Title)$(if ($h.Key -eq 'disk') { "/$($h.Detail)" });") }
    foreach ($i in @($s0.Catalog.Items)) {
        $st = $s0.Installed[$i.Id]; [void]$sb.Append("$($i.Id)=$($st.Installed)/$($st.Version)/$($st.Scope)")
        foreach ($c in $i.CloseProcesses) { if ($run.Contains([string]$c)) { [void]$sb.Append("+$c") } }
        [void]$sb.Append(';')
    }
    return $sb.ToString()
}

function Get-IpNotes {
    $n = New-Object System.Collections.Generic.List[object]
    $sel = @(Get-IpSelected); $plans = @{}; foreach ($i in $sel) { $plans[$i.Id] = Get-IpPlan $i }
    foreach ($i in $sel | Where-Object { $_.Required -and -not $plans[$_.Id].Ok }) { $n.Add(@('err', "$($i.Name) se nenainstaluje: $($plans[$i.Id].Reason). Klikněte nahoře na kontrolku – ukáže návod.")) }
    foreach ($i in $sel | Where-Object { -not $_.Required -and -not $plans[$_.Id].Ok }) { $n.Add(@('err', "$($i.Name) se nenainstaluje: $($plans[$i.Id].Reason).")) }
    foreach ($i in $sel | Where-Object Exception) { $n.Add(@($(if ($i.Risk -eq 'err') { 'err' } else { 'warn' }), "$($i.Name) – nedoporučeno: $($i.Why)")) }
    if ($script:S.UseBroker) {
        $manual = @($sel | Where-Object { $plans[$_.Id].Ok -and ($_.Exception -or (($_.Interactive -or $_.Type -eq 'office') -and $plans[$_.Id].Source -eq 'nas')) })
        if ($manual.Count) { $n.Add(@('err', ("Bez práv správce se nenainstaluje (potřebuje okno průvodce nebo je to ruční výjimka): " + (($manual | ForEach-Object Name) -join ', ') + '. Ty nainstaluje IT.'))) }
    }
    if ((Get-IpState 'nas') -eq 'warn') { $n.Add(@('warn', 'NAS odpovídá pomalu – instalace z NAS potrvají déle. Návod: kontrolka NAS.')) }
    # Pozor: v @(a, b + c) má čárka přednost před +, proto text vždy v závorce.
    if ((Get-IpState 'inet') -eq 'warn') { $n.Add(@('warn', ((Get-IpHealthCheck 'inet').Title + '. Návod: kontrolka Internet.'))) }
    if ((Get-IpState 'sophos') -eq 'warn') { $n.Add(@('warn', 'Instalátor Sophos je starý. Nainstaluje se, ale první aktualizace potrvá déle.')) }
    if ((Get-IpState 'disk') -ne 'ok') { $n.Add(@((Get-IpState 'disk'), (Get-IpHealthCheck 'disk').Detail)) }
    foreach ($i in $sel | Where-Object { $plans[$_.Id].Ok -and $plans[$_.Id].Note }) { $n.Add(@('info', "$($i.Name): $($plans[$i.Id].Note)")) }
    foreach ($i in $sel | Where-Object { $plans[$_.Id].Ok -and $plans[$_.Id].Scope -eq 'user' -and $_.Recommended -eq 'all' }) { $n.Add(@('warn', "$($i.Name) jen pro uživatele: $($i.Why)")) }
    foreach ($i in $sel | Where-Object { $p = $plans[$_.Id]; $p.Ok -and $p.Source -eq 'nas' -and $p.Candidate -and -not $p.Candidate.Recommended -and -not $_.Exception }) {
        $rec = @(Get-IpCandidates -Index $script:S.Index -ItemId $i.Id | Where-Object Recommended)[0]
        if ($i.Type -eq 'sophos') { $n.Add(@('warn', "$($i.Name): vybrán starší instalátor $($plans[$i.Id].Version). Sophos se po instalaci sám aktualizuje na stejnou verzi jako z $($rec.Version), jen to potrvá déle.")); continue }
        $n.Add(@('info', "$($i.Name): vybrána starší verze $($plans[$i.Id].Version) (doporučená je $($rec.Version))."))
    }
    foreach ($i in $sel | Where-Object { $_.Pin -and $plans[$_.Id].Ok }) { $n.Add(@('info', "$($i.Name): aplikace bývají vázané na konkrétní verzi runtime. Ověřte, kterou vaše aplikace vyžaduje.")) }
    if (@($sel | Where-Object { $plans[$_.Id].Ok -and $plans[$_.Id].Scope -eq 'user' }).Count -and $script:S.User) { $n.Add(@('info', "Instalace »Uživatel« poběží v relaci $($script:S.User.Short), ne pod účtem správce. Uživatel musí zůstat přihlášený.")) }
    $inter = @($sel | Where-Object { $plans[$_.Id].Ok -and ($_.Interactive -or $_.Exception -or ($plans[$_.Id].Source -eq 'nas' -and $_.NasInteractive)) })
    if ($inter.Count) { $n.Add(@('warn', ((($inter | ForEach-Object Name) -join ', ') + ' ' + $(if ($inter.Count -gt 1) { 'otevřou' } else { 'otevře' }) + ' vlastní okno instalátoru. Zůstaňte u počítače.'))) }
    $run = Get-IpRunningNames
    $close = @($sel | Where-Object { $plans[$_.Id].Ok -and @($_.CloseProcesses | Where-Object { $run.Contains([string]$_) }).Count })
    if ($close.Count) { $n.Add(@('warn', ('Před instalací se zavřou běžící programy: ' + (($close | ForEach-Object Name) -join ', ') + '. Uložte si práci.'))) }
    # víc vydání Office najednou nebo vedle už nainstalovaného
    $offAll = @(Get-IpAllItems | Where-Object { $_.Type -like 'office*' }); $offSel = @($sel | Where-Object { $_.Type -like 'office*' })
    if ($offSel.Count -gt 1) { $n.Add(@('err', ('Vybráno víc vydání Office najednou: ' + (($offSel | ForEach-Object Name) -join ', ') + '. Na jednom počítači má být jen jedno – další se nemusí nainstalovat nebo přepíše první.'))) }
    foreach ($i in $offSel) {
        $have = @($offAll | Where-Object { $_.Id -ne $i.Id -and $script:S.Installed[$_.Id] -and $script:S.Installed[$_.Id].Installed })
        if ($have.Count) { $n.Add(@('warn', ("$($i.Name): na počítači už je " + (($have | ForEach-Object Name) -join ', ') + '. Nejdřív ho odinstalujte (Vyčistit PC) a restartujte.'))) }
    }
    foreach ($i in @($offSel | Where-Object Category -eq 'msoffice')) { $n.Add(@('info', "$($i.Name): $($i.Why)")) }
    foreach ($i in @($sel | Where-Object { @($_.Variants).Count -and $plans[$_.Id].Ok -and $plans[$_.Id].Variant })) {
        $iv = Get-IpInstalledVariant -Item $i
        if ($iv -and $iv.Id -ne $plans[$i.Id].Variant.Id) { $n.Add(@('warn', "$($i.Name): na PC je varianta $($iv.Label) – před instalací varianty $($plans[$i.Id].Variant.Label) se odinstaluje.")) }
    }
    $skip = @($sel | Where-Object { $plans[$_.Id].Ok -and (Get-IpStatusText $_)[0] -eq 'ok' -and -not ($_.Variants -and (Get-IpInstalledVariant -Item $_) -and (Get-IpInstalledVariant -Item $_).Id -ne $plans[$_.Id].Variant.Id) -and -not $_.Exception -and -not $plans[$_.Id].OfficeLang })
    if ($skip.Count) { $n.Add(@('na', ('Už nainstalováno, přeskočí se: ' + (($skip | ForEach-Object Name) -join ', ') + '.'))) }
    # Čárka: jediné upozornění (pole dvou řetězců) by se jinak rozbalilo na dva řetězce.
    return , $n.ToArray()
}

function Update-IpMiddle {
    if ($script:S.Run) { Update-IpRun; return }
    $script:C.SelScroll.Visibility = 'Visible'; $script:C.RunPanel.Visibility = 'Collapsed'
    $script:C.ModePanel.IsEnabled = $true; $script:C.MidTitle.Text = 'Vybrané programy'
    $off = $script:C.SelScroll.VerticalOffset
    $p = $script:C.SelList; $p.Children.Clear()
    $sel = @(Get-IpSelected); $ok = @($sel | Where-Object { (Get-IpPlan $_).Ok })
    $script:C.MidCount.Text = "$($ok.Count) $(Get-IpPlural $ok.Count 'program' 'programy' 'programů') k instalaci"

    $notes = Get-IpNotes
    if ($notes.Count) {
        # nejdřív to důležité; sbalení se pamatuje (znovu se otevře, jen když přibude chyba)
        $sorted = @(foreach ($k1 in 'err', 'warn', 'info', 'na') { foreach ($nt in $notes) { if ($nt[0] -eq $k1) { , $nt } } })
        $nE = @($sorted | Where-Object { $_[0] -eq 'err' }).Count; $nW = @($sorted | Where-Object { $_[0] -eq 'warn' }).Count; $nI = $sorted.Count - $nE - $nW
        if ($nE -gt $script:S.NotesErr) { $script:S.NotesOpen = $true }; $script:S.NotesErr = $nE
        $np = New-IpPanel
        if ($script:S.NotesOpen) { foreach ($nt in $sorted) {
            $g = New-Object Windows.Controls.Grid; $g.Margin = '0,4,0,4'
            foreach ($w in @('28', '*')) { $cd = New-Object Windows.Controls.ColumnDefinition; $cd.Width = $w; $g.ColumnDefinitions.Add($cd) }
            [void]$g.Children.Add((New-IpStateIcon $nt[0] 20)); $t = New-IpText $nt[1] 13 'Normal' '' -Wrap; [Windows.Controls.Grid]::SetColumn($t, 1); [void]$g.Children.Add($t)
            [void]$np.Children.Add($g)
        } }
        $ex = New-Object Windows.Controls.Expander; $ex.IsExpanded = [bool]$script:S.NotesOpen; $ex.Content = $np
        $cnt = New-Object System.Collections.Generic.List[string]
        if ($nE) { $cnt.Add("$nE $(Get-IpPlural $nE 'chyba' 'chyby' 'chyb')") }; if ($nW) { $cnt.Add("$nW upozornění") }; if ($nI) { $cnt.Add("$nI $(Get-IpPlural $nI 'informace' 'informace' 'informací')") }
        $ex.Header = New-IpText "Před instalací · $($cnt -join ' · ')" 13.5 'SemiBold' $(if ($nE) { $script:Col.Err } else { '' })
        $ex.Add_Expanded({ Invoke-IpSafe { $script:S.NotesOpen = $true; Update-IpMiddle } }); $ex.Add_Collapsed({ $script:S.NotesOpen = $false })
        [void]$p.Children.Add((New-IpBorder -Child $ex -Bg $script:Col.Surface -BorderColor $script:Col.Line -Thickness '1' -Radius 10 -Padding '12,8' -Margin '0,8,0,4'))
    }
    $hdr = New-Object Windows.Controls.Grid; $hdr.Margin = '14,10,8,2'
    $i = 0; Add-IpSelColumns $hdr
    foreach ($h in 'PROGRAM', 'ZDROJ', 'VERZE', 'PRO KOHO', 'NA TOMTO PC') { $t = New-IpText $h 11 'SemiBold' $script:Col.Muted; [Windows.Controls.Grid]::SetColumn($t, $i); $i++; [void]$hdr.Children.Add($t) }
    [void]$p.Children.Add($hdr)

    $bIds = if ($null -ne $script:S.Bundle) { @(($script:S.Catalog.Bundles | Where-Object Id -eq $script:S.Bundle).Items) } else { @() }
    $chosen = @($sel | Where-Object { -not $_.Required })
    $groups = @(, @('Povinný základ', 'vždy se instaluje', @(Get-IpAllItems | Where-Object Required)))
    if ($null -ne $script:S.Bundle) {
        $fb = @($chosen | Where-Object { $bIds -contains $_.Id }); $bn = ($script:S.Catalog.Bundles | Where-Object Id -eq $script:S.Bundle).Name
        $groups += , @("Z balíčku »$bn«", $(if ($fb.Count) { "$($fb.Count) $(Get-IpPlural $fb.Count 'program' 'programy' 'programů')" } else { 'všechny programy balíčku jste odebrali' }), $fb)
    }
    $man = @($chosen | Where-Object { $bIds -notcontains $_.Id })
    if ($man.Count) { $groups += , @('Přidáno ručně', "$($man.Count) $(Get-IpPlural $man.Count 'program' 'programy' 'programů')", $man) }
    foreach ($gr in $groups) {
        $h = New-IpPanel 'Horizontal' '4,16,0,6'; [void]$h.Children.Add((New-IpText $gr[0] 14 'Bold')); [void]$h.Children.Add((New-IpText "  $($gr[1])" 12.5 'Normal' $script:Col.Muted))
        [void]$p.Children.Add($h)
        if (@($gr[2]).Count) {
            $box = New-IpPanel
            $first = $true
            foreach ($it in $gr[2]) {
                if (-not $first) { [void]$box.Children.Add((New-IpBorder -BorderColor $script:Col.Line2 -Thickness '0,1,0,0')) }
                $first = $false; [void]$box.Children.Add((New-IpSelRow $it))
            }
            [void]$p.Children.Add((New-IpBorder -Child $box -Bg $script:Col.Surface -BorderColor $script:Col.Line -Thickness '1' -Radius 10))
        }
    }
    if (-not $chosen.Count) { [void]$p.Children.Add((New-IpText 'Zatím jen povinný základ. Vyberte balíček vlevo nebo přidejte programy vpravo.' 13 'Normal' $script:Col.Muted -Margin '4,20,0,0')) }
    $script:C.SelScroll.ScrollToVerticalOffset($off)

    $all = @($ok | Where-Object { (Get-IpPlan $_).Scope -eq 'all' }).Count; $usr = $ok.Count - $all
    $inet = @($ok | Where-Object { (Get-IpPlan $_).Source -eq 'winget' }).Count
    $min = [Math]::Max(1, [Math]::Round((@($ok | ForEach-Object { if ($_.Id -eq 'm365') { 12 } elseif ($_.Interactive) { 4 } else { 1.2 } }) | Measure-Object -Sum).Sum))
    $uname = if ($script:S.User) { $script:S.User.Short } else { 'uživatele' }
    $script:C.SumText.Text = "$all pro všechny uživatele · $usr jen pro $uname · $inet z internetu · odhad $min min"
    $script:C.BtnInstall.Content = "Instalovat vybrané ($($ok.Count))"
    $script:S.CanInstall = $ok.Count -gt 0
    $script:C.BtnInstall.IsEnabled = $ok.Count -gt 0 -and -not $script:S.Checking
    $script:C.BtnInstall.Visibility = 'Visible'; $script:C.BtnCancel.Visibility = 'Collapsed'; $script:C.BtnNew.Visibility = 'Collapsed'; $script:C.BtnLog.Visibility = 'Collapsed'
    $script:C.BtnClear.IsEnabled = @($chosen).Count -gt 0 -or $null -ne $script:S.Bundle
    $script:C.RbUser.Content = "Jen $uname"; $script:C.RbUser.IsEnabled = [bool]$script:S.User
}

#endregion

#region Hlavní okno – sloupec 3 (přidat nebo odebrat)

function Update-IpCatalogCombo {
    $cb = $script:C.CmbCat; $cur = $script:S.Cat
    $script:S.Updating = $true
    $cb.Items.Clear(); [void]$cb.Items.Add('Všechny kategorie')
    foreach ($c in $script:S.Catalog.Categories | Where-Object id -ne 'zaklad') { [void]$cb.Items.Add([string]$c.name) }
    if ($script:S.Allowed.Count) { [void]$cb.Items.Add($script:ExCategory) }
    $cb.SelectedItem = if ($cb.Items.Contains($cur)) { $cur } else { 'Všechny kategorie' }
    $script:S.Updating = $false
}

function Get-IpCatName { param($Item)
    if ($Item.Exception) { return $script:ExCategory }
    if (-not $script:S.CatNames) { $script:S.CatNames = @{}; foreach ($c in $script:S.Catalog.Categories) { $script:S.CatNames[[string]$c.id] = [string]$c.name } }
    return [string]$script:S.CatNames[[string]$Item.Category]
}

function Update-IpCatalog {
    $off = $script:C.CatScroll.VerticalOffset
    $p = $script:C.CatList; $p.Children.Clear(); $ui = @{ Items = @{}; Cats = New-Object System.Collections.ArrayList }
    $q = $script:S.Query.Trim().ToLowerInvariant(); $busy = Test-IpBusy
    $items = @(Get-IpAllItems | Where-Object { -not $_.Required } | Where-Object {
            ($script:S.Cat -eq 'Všechny kategorie' -or (Get-IpCatName $_) -eq $script:S.Cat) -and
            (-not $q -or $_.Name.ToLowerInvariant().Contains($q)) -and
            (-not $script:S.Miss -or (Get-IpStatusText $_)[0] -ne 'ok') })
    if (-not $items.Count) { [void]$p.Children.Add((New-IpText 'Nic neodpovídá filtru. Zkuste jinou kategorii nebo smažte hledání.' 13 'Normal' $script:Col.Muted -Wrap -Margin '6,16,6,0')) }
    $cats = @($script:S.Catalog.Categories | Where-Object id -ne 'zaklad' | ForEach-Object name) + @($script:ExCategory)
    foreach ($cn in $cats) {
        $arr = @($items | Where-Object { (Get-IpCatName $_) -eq $cn }); if (-not $arr.Count) { continue }
        $avail = @($arr | Where-Object { (Get-IpPlan $_).Ok }); $sel = @($avail | Where-Object { $script:S.Sel.Contains($_.Id) }).Count
        $h = New-Object Windows.Controls.DockPanel; $h.Margin = '4,14,0,4'
        $acts = New-IpPanel 'Horizontal'; [Windows.Controls.DockPanel]::SetDock($acts, 'Right')
        $a1 = New-IpButton 'Vše' 'Link' "$cn|add"; $a1.ToolTip = "Vybrat všechny programy: $cn"; $a1.IsEnabled = -not $busy -and $sel -lt $avail.Count; $a1.FontSize = 12
        $a2 = New-IpButton 'Nic' 'Link' "$cn|del"; $a2.ToolTip = "Odebrat všechny programy: $cn"; $a2.IsEnabled = -not $busy -and $sel -gt 0; $a2.FontSize = 12
        foreach ($a in $a1, $a2) { $a.Add_Click({ param($s, $e) Invoke-IpSafe { Set-IpCategorySelection $s.Tag } }); [void]$acts.Children.Add($a) }
        [void]$h.Children.Add($acts)
        $ct = New-IpText "  $sel z $($avail.Count)" 12 'Normal' $script:Col.Muted
        $tl = New-IpPanel 'Horizontal'; [void]$tl.Children.Add((New-IpText $cn 13 'SemiBold')); [void]$tl.Children.Add($ct); $tl.VerticalAlignment = 'Center'
        [void]$ui.Cats.Add(@{ Text = $ct; A1 = $a1; A2 = $a2; Ids = @($avail | ForEach-Object Id) })
        [void]$h.Children.Add($tl)
        [void]$p.Children.Add($h)
        foreach ($it in $arr) {
            $plan = Get-IpPlan $it
            $cb = New-Object Windows.Controls.CheckBox; $cb.Tag = $it.Id; $cb.Margin = '2,0,0,0'; $cb.Padding = '8,0,0,0'
            $cb.IsChecked = $script:S.Sel.Contains($it.Id) -and $plan.Ok; $cb.IsEnabled = $plan.Ok -and -not $busy; $cb.HorizontalContentAlignment = 'Stretch'
            $cp = New-IpPanel; [void]$cp.Children.Add((Get-IpTags $it $plan))
            $line = New-IpPanel 'Horizontal' '0,3,0,0'
            if ($plan.Ok) { [void]$line.Children.Add((Get-IpSourceChip $it $plan)); [void]$line.Children.Add((New-IpText (Get-IpStatusText $it)[1] 12 'Normal' $script:Col.Muted)) }
            else { [void]$line.Children.Add((New-IpText $plan.Reason 12 'Normal' $script:Col.Err -Wrap)) }
            [void]$cp.Children.Add($line); $cb.Content = $cp
            $cb.Add_Click({ param($s, $e) Invoke-IpSafe { if ($s.IsChecked) { [void]$script:S.Sel.Add($s.Tag) } else { [void]$script:S.Sel.Remove($s.Tag) }; Update-IpMainSel } })
            $bd = New-IpBorder -Child $cb -BorderColor $script:Col.Line2 -Thickness '0,1,0,0' -Padding '6,8' -Bg $(if ($cb.IsChecked) { '#EAF5F6' } else { 'Transparent' })
            [void]$p.Children.Add($bd)
            $ui.Items[[string]$it.Id] = @{ Cb = $cb; Bd = $bd; Ok = [bool]$plan.Ok }
        }
    }
    $script:S.CatUi = $ui
    $script:C.CatScroll.ScrollToVerticalOffset($off)
}

function Update-IpCatalogSel {
    # Jen zaškrtnutí, podbarvení a počty v hotovém seznamu (zůstane i fokus klávesnice).
    $ui = $script:S.CatUi; if (-not $ui) { Update-IpCatalog; return }
    $busy = Test-IpBusy
    foreach ($id in $ui.Items.Keys) {
        $x = $ui.Items[$id]; $on = $x.Ok -and $script:S.Sel.Contains($id)
        if ([bool]$x.Cb.IsChecked -ne $on) { $x.Cb.IsChecked = $on }
        $bg = Get-IpBrush $(if ($on) { '#EAF5F6' } else { 'Transparent' }); if ($x.Bd.Background -ne $bg) { $x.Bd.Background = $bg }
    }
    foreach ($c in $ui.Cats) {
        $n = @($c.Ids | Where-Object { $script:S.Sel.Contains($_) }).Count
        $c.Text.Text = "  $n z $($c.Ids.Count)"; $c.A1.IsEnabled = -not $busy -and $n -lt $c.Ids.Count; $c.A2.IsEnabled = -not $busy -and $n -gt 0
    }
}
function Update-IpMainSel { Update-IpBundles; Update-IpMiddle; Update-IpCatalogSel }

function Set-IpCategorySelection { param([string] $Tag)
    $cn, $act = $Tag -split '\|'
    foreach ($it in @(Get-IpAllItems | Where-Object { -not $_.Required -and (Get-IpCatName $_) -eq $cn -and (Get-IpPlan $_).Ok })) {
        if ($act -eq 'add') { [void]$script:S.Sel.Add($it.Id) } else { [void]$script:S.Sel.Remove($it.Id) }
    }
    Update-IpMainSel
}

function Update-IpLeftRightEnabled {
    $busy = Test-IpBusy
    $script:C.BundleList.IsEnabled = -not $busy; $script:C.CatList.IsEnabled = -not $busy
    $script:C.TxtSearch.IsEnabled = -not $busy; $script:C.CmbCat.IsEnabled = -not $busy; $script:C.ChkMissing.IsEnabled = -not $busy
    $script:C.BusyNote.Visibility = if ($busy) { 'Visible' } else { 'Collapsed' }
}

function Update-IpMain { Update-IpBundles; Update-IpMiddle; Update-IpCatalog; Update-IpLeftRightEnabled; Update-IpHeader }
function Update-IpAll { Update-IpHeader; Update-IpStart; Update-IpCatalogCombo; Update-IpBundles; Update-IpMiddle; Update-IpCatalog; Update-IpLeftRightEnabled }

#endregion

#region Instalace

function Start-IpInstall { param([object[]] $Only)
    if ($script:S.K.Busy) { Show-IpToast 'Počkejte na dokončení odinstalace (okno Vyčištění PC).'; return }
    if ($script:S.L.Busy) { Show-IpToast 'Počkejte na dokončení nastavení jazyka / mazání profilů.'; return }
    if ($script:S.B.Busy) { Show-IpToast 'Počkejte na dokončení zálohy nebo obnovy (okno Záloha uživatele).'; return }
    if (Test-IpBusy) { return }
    $ctx = (Get-IpCtx).Clone()
    $order = if ($Only) { $Only } else { @(Get-IpAllItems | Where-Object Required) + @(Get-IpAllItems | Where-Object { -not $_.Required -and $script:S.Sel.Contains($_.Id) }) }
    $plan = New-Object System.Collections.Generic.List[object]
    if (-not $Only -or -not $script:S.Run) {
        $script:S.Run = @{ Entries = New-Object System.Collections.ArrayList; Dialogs = New-Object System.Collections.ArrayList; Done = $false; Reboot = $false; State = [hashtable]::Synchronized(@{ Cancel = $false }) }
        $script:C.LogBox.Clear()
    }
    else { $script:S.Run.Done = $false; $script:S.Run.State['Cancel'] = $false; $script:S.Run.Dialogs.Clear() }
    foreach ($it in $order) {
        $pe = Get-IpPlan $it
        $entry = $script:S.Run.Entries | Where-Object Id -eq $it.Id | Select-Object -First 1
        if (-not $entry) { $entry = [pscustomobject]@{ Id = $it.Id; Name = $it.Name; Status = 'wait'; Msg = 'čeká'; Result = $null; Started = $null }; [void]$script:S.Run.Entries.Add($entry) }
        if ($pe.Ok) { $entry.Status = 'wait'; $entry.Msg = 'čeká'; $entry.Result = $null; $plan.Add($pe) }
        else {
            $entry.Status = 'err'; $entry.Msg = "nedostupné: $($pe.Reason)"
            $key = if ($it.Id -eq 'sophos') { 'sophos' } elseif ($it.Id -eq 'font-code128') { 'font' } elseif ((Get-IpState 'nas') -eq 'err') { 'nas' } else { 'inet' }
            $hc = Get-IpHealthCheck $key
            $entry.Result = [pscustomobject]@{ Id = $it.Id; Name = $it.Name; Result = 'Failed'; Message = $pe.Reason
                Problem = [pscustomobject]@{ Title = "$($it.Name) se nenainstaluje"; What = "$($pe.Reason)."; Tried = 'Aplikace ověřila NAS i internet těsně před instalací.'; Check = @(@($hc.Steps | ForEach-Object { $_[0] }) + 'Pak klikněte na Zkusit znovu.'); Key = $key } }
        }
    }
    Write-IpLog -Settings $script:S.Settings -Message ("Výběr: " + (($order | ForEach-Object Name) -join ', '))
    Update-IpMain
    if (-not $plan.Count) { $script:S.Run.Done = $true; Update-IpMain; return }
    if ($script:S.UseBroker) {
        Start-IpJob -Kind 'install' -Script $script:BrokerJob -Params @{ Plan = $plan.ToArray(); Settings = $script:S.Settings; Queue = $script:S.Queue; State = $script:S.Run.State }
        return
    }
    Start-IpJob -Kind 'install' -Script $script:InstallJob -Params @{ Plan = $plan.ToArray(); Ctx = $ctx; Settings = $script:S.Settings; Queue = $script:S.Queue; State = $script:S.Run.State }
}

function Update-IpRun {
    $r = $script:S.Run
    $script:C.SelScroll.Visibility = 'Collapsed'; $script:C.RunPanel.Visibility = 'Visible'; $script:C.ModePanel.IsEnabled = $false
    $total = $r.Entries.Count; $done = @($r.Entries | Where-Object { $_.Status -in @('ok', 'skip', 'err', 'cancel', 'todo') }).Count
    $unN = @($r.Entries | Where-Object { $_.Status -notin @('ok', 'skip', 'err', 'todo') }).Count
    $script:C.MidTitle.Text = if (-not $r.Done) { 'Probíhá instalace' } elseif ($unN) { 'Instalace zastavena' } else { 'Instalace dokončena' }
    $script:C.MidCount.Text = "hotovo $(if ($r.Done) { $total - $unN } else { $done }) z $total"
    $script:C.Prog.Maximum = [Math]::Max(1, $total); $script:C.Prog.Value = $done
    $cur = $r.Entries | Where-Object { $_.Status -in @('running', 'attn') } | Select-Object -First 1
    $r.ProgBase = if ($r.Done) { $(if ($unN) { 'Zastaveno.' } else { 'Hotovo.' }) } elseif ($cur) { "Právě: $($cur.Name) – $($cur.Msg)" } else { 'Připravuji…' }
    $r.ClockFrom = if ($cur -and -not $r.Done) { $cur.Started } else { $null }
    $script:C.ProgText.Text = $r.ProgBase; Update-IpRunClock

    $okN = @($r.Entries | Where-Object Status -eq 'ok').Count; $skN = @($r.Entries | Where-Object Status -eq 'skip').Count; $erN = @($r.Entries | Where-Object Status -eq 'err').Count
    $tdN = @($r.Entries | Where-Object Status -eq 'todo').Count; $hsN = @($r.Entries | Where-Object { $_.Status -eq 'skip' -and -not $_.Result }).Count
    if ($r.Done) {
        $sp = $script:C.SummaryPanel; $sp.Children.Clear()
        $script:C.SummaryBox.Visibility = 'Visible'; $script:C.SummaryBox.Background = Get-IpBrush $(if ($erN -or $unN -or $tdN -or $hsN) { $script:Col.WarnSoft } else { $script:Col.OkSoft })
        [void]$sp.Children.Add((New-IpText $(if ($erN) { "Hotovo, $erN $(Get-IpPlural $erN 'položka vyžaduje' 'položky vyžadují' 'položek vyžaduje') pozornost" } elseif ($unN) { "Zastaveno, nenainstalováno: $unN" } elseif ($tdN) { "Hotovo, $tdN $(Get-IpPlural $tdN 'položku' 'položky' 'položek') dokončete ručně" } elseif ($hsN) { "Hotovo, nenainstalováno: $hsN (přeskočeno ručně)" } elseif ($r.Reboot) { 'Hotovo, vše nainstalováno – restartujte počítač' } else { 'Hotovo, vše nainstalováno' }) 16 'Bold'))
        $parts = New-Object System.Collections.Generic.List[string]; $parts.Add("$okN nainstalováno")
        if ($skN) { $parts.Add("$skN přeskočeno") }; if ($tdN) { $parts.Add("$tdN dokončit ručně") }; if ($unN) { $parts.Add("$unN neprovedeno") }; if ($erN) { $parts.Add("$erN $(Get-IpPlural $erN 'chyba' 'chyby' 'chyb')") }
        [void]$sp.Children.Add((New-IpText ($parts -join ' · ') 13 'Normal' '' -Margin '0,4,0,0'))
        if ($r.Reboot) { [void]$sp.Children.Add((New-IpText ("Restart vyžadují: " + ((@($r.Entries | Where-Object { $_.Result -and $_.Result.Result -eq 'Reboot' } | ForEach-Object Name)) -join ', ') + '. Restartujte počítač, až dokončíte práci.') 13 'SemiBold' $script:Col.Warn -Wrap -Margin '0,4,0,0')) }
        [void]$sp.Children.Add((New-IpText "Log: $(Get-IpLogFile)" 12 'Normal' $script:Col.Muted -Wrap -Margin '0,4,0,0'))
        # jedno tlačítko pro vše, co se nepovedlo nebo nestihlo
        $again = @($r.Entries | Where-Object { $_.Status -notin @('ok', 'skip', 'todo') })
        if ($again.Count) {
            $ra = New-IpButton $(if ($script:S.RetryIds) { 'Ověřuji NAS a internet…' } else { "Zkusit znovu $(if ($erN -and $unN) { 'neúspěšné a neprovedené' } elseif ($erN) { 'neúspěšné' } else { 'neprovedené' }) ($($again.Count))" }) 'Primary' $null '0,10,0,0' '14,6'
            $ra.HorizontalAlignment = 'Left'; $ra.IsEnabled = -not $script:S.RetryIds
            $ra.Add_Click({ Invoke-IpSafe { Start-IpRetry @($script:S.Run.Entries | Where-Object { $_.Status -notin @('ok', 'skip', 'todo') } | ForEach-Object Id) } })
            [void]$sp.Children.Add($ra)
        }
    }
    else { $script:C.SummaryBox.Visibility = 'Collapsed' }

    $pp = $script:C.ProbList; $pp.Children.Clear()
    foreach ($d in $r.Dialogs) {
        $card = New-IpPanel; [void]$card.Children.Add((New-IpText "Instalátor zobrazil okno »$($d.Title)«" 14 'SemiBold'))
        [void]$card.Children.Add((New-IpText 'Tichá instalace by okno zobrazit neměla. Pokud v něm instalátor čeká na odpověď, dokončete ho – jinak se po časovém limitu ukončí.' 13 'Normal' '' -Wrap -Margin '0,4,0,0'))
        $b = New-IpButton 'Přepnout do okna' 'Btn' $d.Pid '0,8,0,0' '10,4'; $b.HorizontalAlignment = 'Left'
        $b.Add_Click({ param($s, $e) Invoke-IpSafe { $sh = New-Object -ComObject WScript.Shell; if (-not $sh.AppActivate([int]$s.Tag)) { Show-IpToast 'Okno už není otevřené.' } } })
        [void]$card.Children.Add($b)
        [void]$pp.Children.Add((New-IpBorder -Child $card -Bg $script:Col.WarnSoft -BorderColor $script:Col.Warn -Thickness '1' -Radius 10 -Padding '14,12' -Margin '0,0,0,10'))
    }
    foreach ($e in @($r.Entries | Where-Object { $_.Status -eq 'err' -and $_.Result -and $_.Result.Problem })) {
        $pr = $e.Result.Problem
        $card = New-IpPanel
        $h = New-IpPanel 'Horizontal'; [void]$h.Children.Add((New-IpStateIcon 'err' 20)); $tt = New-IpText $pr.Title 14 'SemiBold' -Margin '8,0,0,0'; [void]$h.Children.Add($tt); [void]$card.Children.Add($h)
        [void]$card.Children.Add((New-IpText $pr.What 13 'Normal' '' -Wrap -Margin '0,6,0,0'))
        if ($pr.Tried) { [void]$card.Children.Add((New-IpText 'CO APLIKACE ZKUSILA' 11 'SemiBold' $script:Col.Muted -Margin '0,8,0,2')); [void]$card.Children.Add((New-IpText $pr.Tried 13 'Normal' '' -Wrap)) }
        [void]$card.Children.Add((New-IpText 'CO ZKONTROLOVAT' 11 'SemiBold' $script:Col.Muted -Margin '0,8,0,2'))
        $n = 0; foreach ($c in @($pr.Check)) { $n++; [void]$card.Children.Add((New-IpText "$n. $c" 13 'Normal' '' -Wrap)) }
        $acts = New-IpPanel 'Horizontal' '0,10,0,0'
        $b1 = New-IpButton 'Zkusit znovu' 'Primary' $e.Id '0,0,8,0' '12,5'; $b1.IsEnabled = $r.Done -and -not $script:S.RetryIds
        $b1.Add_Click({ param($s, $ev) Invoke-IpSafe { Start-IpRetry @([string]$s.Tag) } })
        $b2 = New-IpButton 'Přeskočit' 'Btn' $e.Id '0,0,8,0' '12,5'; $b2.IsEnabled = $r.Done
        $b2.Add_Click({ param($s, $ev) Invoke-IpSafe { $x = $script:S.Run.Entries | Where-Object Id -eq $s.Tag; $x.Status = 'skip'; $x.Msg = 'přeskočeno ručně – nenainstalováno'; $x.Result = $null; Write-IpLog -Settings $script:S.Settings -Message "$($x.Name) | PŘESKOČENO ručně"; Update-IpRun } })
        [void]$acts.Children.Add($b1); [void]$acts.Children.Add($b2)
        if ($pr.PSObject.Properties['Key'] -and $pr.Key) { $b3 = New-IpButton 'Návod' 'Btn' $pr.Key '' '12,5'; $b3.Add_Click({ param($s, $ev) Invoke-IpSafe { Show-IpStatusWindow -Key $s.Tag } }); [void]$acts.Children.Add($b3) }
        [void]$card.Children.Add($acts)
        [void]$pp.Children.Add((New-IpBorder -Child $card -Bg '#FCEFED' -BorderColor '#E8B4AE' -Thickness '1' -Radius 10 -Padding '14,12' -Margin '0,0,0,10'))
    }
    $rl = $script:C.RunList; $rl.Children.Clear()
    foreach ($e in $r.Entries) {
        $g = New-Object Windows.Controls.Grid; $g.Margin = '0,6,0,6'
        foreach ($w in @('30', '*')) { $cd = New-Object Windows.Controls.ColumnDefinition; $cd.Width = $w; $g.ColumnDefinitions.Add($cd) }
        $ic = switch ($e.Status) { 'ok' { 'ok' } 'err' { 'err' } 'running' { 'run' } 'attn' { 'warn' } 'todo' { 'warn' } 'skip' { 'skip' } 'wait' { 'wait' } default { 'na' } }
        [void]$g.Children.Add((New-IpStateIcon $ic 22))
        $sp = New-IpPanel; [Windows.Controls.Grid]::SetColumn($sp, 1)
        [void]$sp.Children.Add((New-IpText $e.Name 13.5 'SemiBold')); [void]$sp.Children.Add((New-IpText $e.Msg 12.5 'Normal' $script:Col.Muted -Wrap))
        [void]$g.Children.Add($sp)
        $isCur = $cur -and -not $r.Done -and [object]::ReferenceEquals($cur, $e)
        $rw = if ($isCur) { New-IpBorder -Child $g -Bg $script:Col.AccentSoft -Radius 6 -Padding '6,0' } else { $g }
        [void]$rl.Children.Add($rw); [void]$rl.Children.Add((New-IpBorder -BorderColor $script:Col.Line2 -Thickness '0,1,0,0'))
        # na právě instalovaný program odrolovat jen jednou (ne při každém hlášení)
        if ($isCur -and $r.Shown -ne $e.Id) { $r.Shown = $e.Id; $script:RunRow = $rw; [void]$rw.Dispatcher.BeginInvoke([Windows.Threading.DispatcherPriority]::Loaded, [Action] { if ($script:RunRow) { $script:RunRow.BringIntoView() } }) }
    }
    $script:C.BtnInstall.Visibility = 'Collapsed'
    $script:C.BtnCancel.Visibility = if ($r.Done) { 'Collapsed' } else { 'Visible' }
    $stop = [bool]$r.State['Cancel']; $script:C.BtnCancel.IsEnabled = -not $stop; $script:C.BtnCancel.Content = if ($stop) { "Zastaví se po: $(if ($cur) { $cur.Name } else { 'aktuální položce' })" } else { 'Zastavit po aktuální položce' }
    $script:C.BtnNew.Visibility = if ($r.Done) { 'Visible' } else { 'Collapsed' }
    $script:C.BtnLog.Visibility = 'Visible'
    $script:C.BtnClear.IsEnabled = $false
    $script:C.SumText.Text = if ($r.Done) { 'Výběr můžete upravit a spustit znovu tlačítkem Nová instalace.' } else { 'Instalace běží. Aplikaci nezavírejte – další programy by se nespustily.' }
}

function Update-IpRunClock {
    # Jak dlouho běží aktuální program – mění jen jeden text, nic nepřekresluje.
    $r = $script:S.Run; if (-not $r -or $r.Done -or -not $r.ClockFrom) { return }
    $t = (Get-Date) - $r.ClockFrom; $x = "$($r.ProgBase) · běží {0}:{1:00}" -f [int][Math]::Floor($t.TotalMinutes), $t.Seconds
    if ($script:C.ProgText.Text -ne $x) { $script:C.ProgText.Text = $x }
}

function Start-IpRetry { param([string[]] $Ids)
    # Opakování: nejdřív čerstvá kontrola NAS a internetu (jinak by opravený NAS selhal podle starého stavu), pak instalace.
    if (Test-IpBusy) { return }
    if ($script:S.RetryIds) { return }
    $ok = @(Get-IpAllItems | Where-Object { $Ids -contains $_.Id } | ForEach-Object Id)
    if (-not $ok.Count) { Show-IpToast 'Položka už není v nabídce.'; return }
    $script:S.RetryIds = $ok
    Start-IpHealthCheck -Rescan $false
    Update-IpMiddle
}

#endregion

#region Okno Stav a návod

function Show-IpStatusWindow { param([string] $Key)
    if (-not $script:S.Health) { Show-IpToast 'Kontrola ještě probíhá, za chvíli to půjde.'; return }
    $script:S.StatusKey = $Key
    if ($script:S.StatusWin) { Update-IpStatusWindow; $script:S.StatusWin.Activate() | Out-Null; return }
    $w = New-Object Windows.Window
    $w.Title = 'Stav a návod'; $w.Owner = $script:S.Win; $w.WindowStartupLocation = 'CenterOwner'
    $wa = [Windows.SystemParameters]::WorkArea
    $w.Width = [Math]::Min(1240, $wa.Width - 60); $w.Height = $wa.Height - 60
    $w.Background = Get-IpBrush $script:Col.Bg; $w.FontFamily = 'Segoe UI'; $w.FontSize = 13.5
    $w.Add_Closed({ $script:S.StatusWin = $null }); Set-IpOffscreen $w
    $w.Add_KeyDown({ param($s, $e) if ($e.Key -eq 'Escape') { $s.Close() } })
    $script:S.StatusWin = $w
    try { Update-IpStatusWindow; [void]$w.ShowDialog() } catch { if (-not $w.IsVisible) { $script:S.StatusWin = $null }; throw }
}

function Update-IpStatusWindow {
    $w = $script:S.StatusWin; if (-not $w) { return }
    $key = $script:S.StatusKey
    $c = Get-IpHealthCheck $key; if (-not $c) { $c = $script:S.Health[0]; $key = $c.Key }
    $grid = New-Object Windows.Controls.Grid
    foreach ($wd in @('300', '*')) { $cd = New-Object Windows.Controls.ColumnDefinition; $cd.Width = $wd; $grid.ColumnDefinitions.Add($cd) }

    $left = New-IpPanel -Margin '14,16,14,16'
    [void]$left.Children.Add((New-IpText 'CO SE KONTROLUJE' 11 'SemiBold' $script:Col.Muted -Margin '4,0,0,8'))
    foreach ($h in $script:S.Health) {
        $sp = New-IpPanel 'Horizontal'
        $led = switch ($h.State) { 'ok' { $script:Col.LedOk } 'warn' { $script:Col.LedWarn } default { $script:Col.LedErr } }
        $e = New-Object Windows.Shapes.Ellipse; $e.Width = 12; $e.Height = 12; $e.Fill = Get-IpBrush $led; $e.Margin = '0,0,10,0'; $e.VerticalAlignment = 'Center'
        [void]$sp.Children.Add($e)
        $tx = New-IpPanel; [void]$tx.Children.Add((New-IpText $h.Long 13.5 'SemiBold')); [void]$tx.Children.Add((New-IpText $h.Word 12 'Normal' $script:Col.Muted)); [void]$sp.Children.Add($tx)
        $b = New-IpButton '' 'Btn' $h.Key '0,0,0,6' '12,9'; $b.Content = $sp; $b.HorizontalContentAlignment = 'Left'; $b.FontWeight = 'Normal'
        if ($h.Key -eq $key) { $b.BorderBrush = Get-IpBrush $script:Col.Accent; $b.BorderThickness = '2' }
        $b.Add_Click({ param($s, $ev) Invoke-IpSafe { $script:S.StatusKey = $s.Tag; Update-IpStatusWindow } })
        [void]$left.Children.Add($b)
    }
    $lb = New-IpBorder -Child $left -Bg $script:Col.Surface2 -BorderColor $script:Col.Line -Thickness '0,0,1,0'
    [void]$grid.Children.Add($lb)

    $d = New-IpPanel -Margin '34,26,34,40'; $d.MaxWidth = 900; $d.HorizontalAlignment = 'Left'
    $top = New-IpPanel 'Horizontal'
    $led = switch ($c.State) { 'ok' { $script:Col.LedOk } 'warn' { $script:Col.LedWarn } default { $script:Col.LedErr } }
    $e = New-Object Windows.Shapes.Ellipse; $e.Width = 18; $e.Height = 18; $e.Fill = Get-IpBrush $led; $e.Margin = '0,6,14,0'; $e.VerticalAlignment = 'Top'; [void]$top.Children.Add($e)
    $tt = New-IpPanel; [void]$tt.Children.Add((New-IpText $c.Title 24 'Bold' -Wrap))
    $chipTxt = @{ ok = 'ZELENÁ · V POŘÁDKU'; warn = 'ORANŽOVÁ · PROBLÉM'; err = 'ČERVENÁ · NEFUNGUJE' }[$c.State]
    $chipCol = @{ ok = @($script:Col.Ok, $script:Col.OkSoft); warn = @($script:Col.Warn, $script:Col.WarnSoft); err = @($script:Col.Err, $script:Col.ErrSoft) }[$c.State]
    [void]$tt.Children.Add((New-IpChip $chipTxt $chipCol[0] $chipCol[1])); $tt.Children[1].Margin = '0,6,0,0'
    [void]$tt.Children.Add((New-IpText $c.Detail 15 'Normal' $script:Col.Muted -Wrap -Margin '0,10,0,0'))
    if ($script:S.CheckedAt) { [void]$tt.Children.Add((New-IpText "Zkontrolováno v $($script:S.CheckedAt.ToString('H:mm:ss'))." 12.5 'Normal' $script:Col.Muted -Margin '0,6,0,0')) }
    $tt.MaxWidth = 820; [void]$top.Children.Add($tt); [void]$d.Children.Add($top)

    [void]$d.Children.Add((New-IpText 'POSTUP KROK ZA KROKEM' 11.5 'SemiBold' $script:Col.Muted -Margin '0,26,0,10'))
    if (-not @($c.Steps).Count) { [void]$d.Children.Add((New-IpText 'Vše funguje, není potřeba nic dělat.' 14)) }
    $n = 0
    foreach ($st in $c.Steps) {
        $n++; $id = "$($c.Key)|$($c.State)|$n"; $dn = $script:S.Done.ContainsKey($id) -and $script:S.Done[$id]
        $g = New-Object Windows.Controls.Grid
        foreach ($wd in @('40', '*', 'Auto')) { $cd = New-Object Windows.Controls.ColumnDefinition; $cd.Width = $wd; $g.ColumnDefinitions.Add($cd) }
        $num = New-IpText $(if ($dn) { '✓' } else { "$n" }) 13 'Bold' $(if ($dn) { $script:Col.Ok } else { $script:Col.Accent }); $num.HorizontalAlignment = 'Center'; $num.VerticalAlignment = 'Center'
        $nb = New-IpBorder -Child $num -Bg $(if ($dn) { $script:Col.OkSoft } else { $script:Col.AccentSoft }) -Radius 14; $nb.Width = 28; $nb.Height = 28; $nb.VerticalAlignment = 'Top'
        [void]$g.Children.Add($nb)
        $tx = New-IpPanel; [Windows.Controls.Grid]::SetColumn($tx, 1); [void]$tx.Children.Add((New-IpText $st[0] 14.5 'SemiBold' -Wrap)); [void]$tx.Children.Add((New-IpText $st[1] 13.5 'Normal' $script:Col.Muted -Wrap -Margin '0,3,0,0'))
        [void]$g.Children.Add($tx)
        $chk = New-Object Windows.Controls.CheckBox; $chk.Content = 'hotovo'; $chk.IsChecked = $dn; $chk.Tag = $id; $chk.VerticalAlignment = 'Top'; $chk.Margin = '12,4,0,0'
        $chk.Add_Click({ param($s, $ev) Invoke-IpSafe { $script:S.Done[$s.Tag] = [bool]$s.IsChecked; Update-IpStatusWindow } })
        [Windows.Controls.Grid]::SetColumn($chk, 2); [void]$g.Children.Add($chk)
        $bd = New-IpBorder -Child $g -Bg $script:Col.Surface -BorderColor $script:Col.Line -Thickness '1' -Radius 10 -Padding '14,12' -Margin '0,0,0,10'
        if ($dn) { $bd.Opacity = 0.65 }
        [void]$d.Children.Add($bd)
    }
    $acts = New-IpPanel 'Horizontal' '0,12,0,0'
    $b1 = New-IpButton 'Zkontrolovat znovu' 'Primary' $null '0,0,10,0'; $b1.IsEnabled = -not $script:S.Checking -and -not (Test-IpBusy)
    $b1.Add_Click({ Invoke-IpSafe { Start-IpHealthCheck -Rescan $true; Show-IpToast 'Kontroluji znovu…'; Update-IpStatusWindow } })
    $b2 = New-IpButton 'Otevřít úvodní kontrolu' 'Btn' $null
    $b2.Add_Click({ Invoke-IpSafe { $script:S.StatusWin.Close(); Set-IpPage 'start' } })
    [void]$acts.Children.Add($b1); [void]$acts.Children.Add($b2); [void]$d.Children.Add($acts)
    if ($script:S.Checking) { [void]$d.Children.Add((New-IpText 'Probíhá kontrola…' 13 'Normal' $script:Col.Muted -Margin '0,8,0,0')) }
    [void]$d.Children.Add((New-IpBorder -Child (New-IpText "Jak to aplikace zjišťuje: $($c.How)" 13 'Normal' $script:Col.Muted -Wrap) -Bg $script:Col.Surface -BorderColor $script:Col.Line2 -Thickness '1' -Radius 8 -Padding '12,10' -Margin '0,22,0,0'))
    $sv = New-Object Windows.Controls.ScrollViewer; $sv.Content = $d; [Windows.Controls.Grid]::SetColumn($sv, 1); [void]$grid.Children.Add($sv)
    # průběžná kontrola okno překresluje – nechat odrolovanou pozici
    $old = if ($w.Content) { @($w.Content.Children)[-1] } else { $null }
    $off = if ($old -is [Windows.Controls.ScrollViewer] -and $w.Tag -eq $script:S.StatusKey) { $old.VerticalOffset } else { 0 }
    $w.Tag = $script:S.StatusKey; $w.Content = $grid
    if ($off) { $sv.ScrollToVerticalOffset($off) }
}

#endregion

#region Obsah NAS a výjimky pro relaci

function Show-IpConfirm { param([string] $Title, [string] $Text, [string] $Risk)
    $w = New-Object Windows.Window
    $w.Title = 'Povolit výjimku'; $w.Owner = $script:S.NasWin; $w.WindowStartupLocation = 'CenterOwner'; $w.SizeToContent = 'Height'; $w.Width = 560; $w.ResizeMode = 'NoResize'
    $w.FontFamily = 'Segoe UI'; $w.FontSize = 13.5; $w.Background = Get-IpBrush $script:Col.Surface
    $p = New-IpPanel -Margin '22,20,22,20'
    $h = New-IpPanel 'Horizontal'; [void]$h.Children.Add((New-IpStateIcon $Risk 24)); [void]$h.Children.Add((New-IpText $(if ($Risk -eq 'err') { 'Důrazně nedoporučeno' } else { 'Nedoporučeno' }) 17 'Bold' -Margin '10,0,0,0')); [void]$p.Children.Add($h)
    [void]$p.Children.Add((New-IpText $Title 14 'SemiBold' -Wrap -Margin '0,12,0,0'))
    [void]$p.Children.Add((New-IpText $Text 13.5 'Normal' '' -Wrap -Margin '0,6,0,0'))
    [void]$p.Children.Add((New-IpText 'Povolení platí jen do zavření instalátoru na tomto počítači. Nic se neukládá a soubor ani pravidla na NAS se nemění. Při dalším spuštění (i jiným uživatelem) bude soubor znovu vyloučený.' 12.5 'Normal' $script:Col.Muted -Wrap -Margin '0,12,0,0'))
    $acts = New-IpPanel 'Horizontal' '0,18,0,0'; $acts.HorizontalAlignment = 'Right'
    $ok = New-IpButton 'Rozumím, povolit' 'Primary' $null '0,0,8,0'
    if ($Risk -eq 'err') { $ok.Background = Get-IpBrush $script:Col.Err; $ok.BorderBrush = Get-IpBrush $script:Col.Err }
    $ok.Add_Click({ param($s, $e) $s.Tag = 'yes'; [Windows.Window]::GetWindow($s).DialogResult = $true })
    $no = New-IpButton 'Zpět' 'Btn' $null; $no.IsCancel = $true
    [void]$acts.Children.Add($ok); [void]$acts.Children.Add($no); [void]$p.Children.Add($acts)
    $w.Content = $p
    return [bool]$w.ShowDialog()
}

function New-IpExceptionItem { param($F)
    $id = 'x-' + ([BitConverter]::ToString((New-Object Security.Cryptography.SHA1Managed).ComputeHash([Text.Encoding]::UTF8.GetBytes($F.Rel))) -replace '-', '').Substring(0, 10).ToLowerInvariant()
    return [pscustomobject]@{
        Id = $id; Name = [IO.Path]::GetFileName($F.Rel); Category = 'vyjimky'; Required = $false; Type = ''; Match = ''; VersionRegex = ''; VersionFormat = '$1'
        Rank = @(); Prefer = @(); Args = [pscustomobject]@{}; Winget = ''; Sources = @('nas'); Scope = 'machine'; Recommended = 'all'
        Why = "$($F.Reason) – povoleno ručně jen pro tuto relaci"; Detect = ''; DetectAppx = ''; Interactive = $true; NasInteractive = $true
        NasNeedsInternet = $false; KeepFileName = $true; CloseProcesses = @(); Dialogs = @(); Shortcut = ''; Pin = $false; TrustCertificates = $false; Notes = ''
        Exception = $true; Risk = $F.Risk; Rel = $F.Rel
        Candidate = [pscustomobject]@{ ItemId = $id; Rel = $F.Rel; Path = $F.Path; Root = $F.Root; Size = $F.Size; Modified = $F.Modified; Ext = $F.Ext; Kind = ''; Version = 'neznámá'; Product = ''; Company = ''; PerUser = $false; Recommended = $true }
    }
}

function Show-IpNasWindow {
    if ($script:S.NasWin) { $script:S.NasWin.Activate() | Out-Null; return }
    $w = New-Object Windows.Window
    $w.Title = 'Obsah NAS'; $w.Owner = $script:S.Win; $w.WindowStartupLocation = 'CenterOwner'
    $wa = [Windows.SystemParameters]::WorkArea; $w.Width = [Math]::Min(1100, $wa.Width - 80); $w.Height = $wa.Height - 60
    $w.Background = Get-IpBrush $script:Col.Bg; $w.FontFamily = 'Segoe UI'; $w.FontSize = 13.5
    $w.Add_Closed({ $script:S.NasWin = $null; Update-IpAll }); Set-IpOffscreen $w
    $w.Add_KeyDown({ param($s, $e) if ($e.Key -eq 'Escape') { $s.Close() } })
    $script:S.NasWin = $w
    try { Update-IpNasWindow; [void]$w.ShowDialog() } catch { if (-not $w.IsVisible) { $script:S.NasWin = $null }; throw }
}

function Update-IpNasWindow {
    $w = $script:S.NasWin; if (-not $w) { return }
    $ix = $script:S.Index
    $d = New-IpPanel -Margin '26,20,26,30'
    [void]$d.Children.Add((New-IpText 'Obsah NAS' 22 'Bold'))
    [void]$d.Children.Add((New-IpText (($script:S.Settings.SourceRoots) -join ' · ') 12.5 'Normal' $script:Col.Muted -Font 'Consolas' -Margin '0,2,0,12'))
    if (-not $ix -or -not $ix.ScannedAt) { [void]$d.Children.Add((New-IpText 'Obsah NAS zatím není známý (NAS nedostupný a uložený index neexistuje).' 14 'Normal' $script:Col.Err -Wrap)) }
    else {
        if ($ix.FromCache) { [void]$d.Children.Add((New-IpBorder -Child (New-IpText ("NAS je odpojený – zobrazuji uložený index z {0:d. M. yyyy H:mm}. Z NAS teď nejde instalovat ani prohledávat." -f $ix.ScannedAt) 13.5 'Normal' $script:Col.Err -Wrap) -Bg $script:Col.ErrSoft -Radius 8 -Padding '12,10' -Margin '0,0,0,12')) }
        $stats = New-IpPanel 'Horizontal' '0,0,0,12'
        foreach ($s in @(@($ix.Stats.Files, 'souborů'), @($ix.Items.Count, 'programů rozpoznáno'), @(@($ix.Items.Values | Where-Object { @($_).Count -gt 1 }).Count, 've více verzích'), @(@($ix.Unrecognized).Count, 'nerozpoznaných'), @($script:S.Allowed.Count, 'výjimek v této relaci'))) {
            $sp = New-IpPanel; [void]$sp.Children.Add((New-IpText "$($s[0])" 22 'Bold')); [void]$sp.Children.Add((New-IpText $s[1] 12 'Normal' $script:Col.Muted))
            [void]$stats.Children.Add((New-IpBorder -Child $sp -Bg $script:Col.Surface -BorderColor $script:Col.Line -Thickness '1' -Radius 8 -Padding '14,8' -Margin '0,0,10,0'))
        }
        [void]$d.Children.Add($stats)
        $rs = New-IpPanel 'Horizontal' '0,0,0,16'
        $rb = New-IpButton 'Prohledat znovu' 'Primary' $null '0,0,12,0' '12,5'; $rb.IsEnabled = -not $script:S.Checking -and -not (Test-IpBusy) -and (Get-IpState 'nas') -ne 'err'
        $rb.Add_Click({ Invoke-IpSafe { Start-IpHealthCheck -Rescan $true; Show-IpToast 'Prohledávám NAS…' } })
        [void]$rs.Children.Add($rb)
        [void]$rs.Children.Add((New-IpText ("Prohledáno {0:d. M. yyyy H:mm}. Offline, bez spouštění souborů – čtou se jen metadata, podpis a název." -f $ix.ScannedAt) 12.5 'Normal' $script:Col.Muted -Wrap))
        $rs.Children[1].VerticalAlignment = 'Center'
        [void]$d.Children.Add($rs)

        # výjimky
        [void]$d.Children.Add((New-IpText 'Vyloučené a nerozpoznané soubory' 16 'Bold' -Margin '0,6,0,6'))
        [void]$d.Children.Add((New-IpBorder -Child (New-IpText 'Vyloučený soubor můžete jako správce povolit. Povolení platí jen do zavření instalátoru na tomto počítači – nic se neukládá a soubory ani pravidla na NAS se nemění. Při dalším spuštění (i jiným uživatelem) bude soubor znovu vyloučený.' 13 'Normal' '' -Wrap) -Bg $script:Col.Surface2 -BorderColor $script:Col.Line2 -Thickness '1' -Radius 8 -Padding '12,10' -Margin '0,0,0,8'))
        $tbl = New-IpPanel
        foreach ($grp in @(@('VYLOUČENO PRAVIDLEM', @($ix.Excluded)), @('NEROZPOZNÁNO', @($ix.Unrecognized)))) {
            [void]$tbl.Children.Add((New-IpText $grp[0] 11 'SemiBold' $script:Col.Muted -Margin '12,10,0,4'))
            foreach ($f in $grp[1]) {
                $allowed = @($script:S.Allowed.Values | Where-Object Rel -eq $f.Rel).Count -gt 0
                $g = New-Object Windows.Controls.Grid; $g.Margin = '12,6,12,6'
                foreach ($wd in @('2*', '2*', '190')) { $cd = New-Object Windows.Controls.ColumnDefinition; $cd.Width = $wd; $g.ColumnDefinitions.Add($cd) }
                $t1 = New-IpText $f.Rel 12 'Normal' '' -Font 'Consolas' -Wrap; [void]$g.Children.Add($t1)
                $t2 = New-IpPanel; [void]$t2.Children.Add((New-IpText $f.Reason 13 'Normal' '' -Wrap)); [void]$t2.Children.Add((New-IpText $(if ($f.Risk -eq 'err') { 'VYSOKÉ RIZIKO' } else { 'RIZIKO' }) 10.5 'Bold' $(if ($f.Risk -eq 'err') { $script:Col.Err } else { $script:Col.Warn })))
                $t2.Margin = '12,0,12,0'; [Windows.Controls.Grid]::SetColumn($t2, 1); [void]$g.Children.Add($t2)
                if ($allowed) {
                    $a = New-IpPanel; [void]$a.Children.Add((New-IpChip 'povoleno v této relaci' $script:Col.Warn $script:Col.WarnSoft))
                    $bb = New-IpButton 'Znovu vyloučit' 'Link' $f.Rel; $bb.HorizontalAlignment = 'Left'; $bb.Padding = '0,2'
                    $bb.Add_Click({ param($s, $e) Invoke-IpSafe {
                            $k = @($script:S.Allowed.Keys | Where-Object { $script:S.Allowed[$_].Rel -eq $s.Tag })[0]
                            [void]$script:S.Sel.Remove($k); $script:S.Allowed.Remove($k)
                            Write-IpLog -Settings $script:S.Settings -Message "Výjimka zrušena: $($s.Tag)"; Show-IpToast "»$([IO.Path]::GetFileName($s.Tag))« je znovu vyloučené."; Update-IpNasWindow; Update-IpAll } })
                    [void]$a.Children.Add($bb)
                }
                else {
                    $a = New-IpButton 'Povolit pro tuto relaci…' 'Btn' $f '' '10,4'; $a.HorizontalAlignment = 'Left'; $a.VerticalAlignment = 'Top'
                    $a.IsEnabled = (Get-IpState 'nas') -ne 'err' -and -not (Test-IpBusy)
                    $a.Add_Click({ param($s, $e) Invoke-IpSafe {
                            $f = $s.Tag
                            $txt = if ($f.Kind -eq 'unrecognized') { 'Skript soubor nerozpoznal. Nelze ověřit, co nainstaluje, ani zda je podepsaný výrobcem. Spustí se s vlastním oknem instalátoru, bez tiché instalace.' } else { "Soubor je vyloučený: $($f.Reason). Spustí se s vlastním oknem instalátoru." }
                            if (Show-IpConfirm -Title $f.Rel -Text $txt -Risk $f.Risk) {
                                $it = New-IpExceptionItem $f; $script:S.Allowed[$it.Id] = $it
                                Write-IpLog -Settings $script:S.Settings -Level Warning -Message "Výjimka povolena pro tuto relaci: $($f.Rel) ($($f.Reason))"
                                Show-IpToast "»$($it.Name)« povoleno jen pro tuto relaci. Najdete ho vpravo v kategorii $($script:ExCategory)."
                                Update-IpNasWindow; Update-IpAll
                            } } })
                }
                [Windows.Controls.Grid]::SetColumn($a, 2); [void]$g.Children.Add($a)
                [void]$tbl.Children.Add((New-IpBorder -Child $g -BorderColor $script:Col.Line2 -Thickness '0,1,0,0' -Bg $(if ($allowed) { '#FDF6EC' } else { 'Transparent' })))
            }
        }
        [void]$d.Children.Add((New-IpBorder -Child $tbl -Bg $script:Col.Surface -BorderColor $script:Col.Line -Thickness '1' -Radius 10 -Padding '0,0,0,6'))

        # rozpoznané
        [void]$d.Children.Add((New-IpText 'Rozpoznané programy' 16 'Bold' -Margin '0,20,0,6'))
        $rt = New-IpPanel
        foreach ($it in $script:S.Catalog.Items) {
            $cs = @(Get-IpCandidates -Index $ix -ItemId $it.Id); if (-not $cs.Count) { continue }
            $g = New-Object Windows.Controls.Grid; $g.Margin = '12,6,12,6'
            foreach ($wd in @('220', '*', '170')) { $cd = New-Object Windows.Controls.ColumnDefinition; $cd.Width = $wd; $g.ColumnDefinitions.Add($cd) }
            [void]$g.Children.Add((New-IpText $it.Name 13.5 'SemiBold'))
            $vs = New-IpPanel; [Windows.Controls.Grid]::SetColumn($vs, 1)
            foreach ($c in $cs) { [void]$vs.Children.Add((New-IpText ("{0}{1}   {2}" -f $c.Version, $(if ($c.Recommended -and $cs.Count -gt 1) { ' ★' } else { '' }), $c.Rel) 12 'Normal' '' -Font 'Consolas' -Wrap)) }
            [void]$g.Children.Add($vs)
            $how = switch ($cs[0].Kind) { 'msi' { 'MSI: název a verze produktu' } 'msix' { 'manifest balíčku' } 'font' { 'název rodiny písma' } default { "metadata EXE ($($cs[0].Kind))" } }
            $ht = New-IpText $how 12 'Normal' $script:Col.Muted; [Windows.Controls.Grid]::SetColumn($ht, 2); [void]$g.Children.Add($ht)
            [void]$rt.Children.Add((New-IpBorder -Child $g -BorderColor $script:Col.Line2 -Thickness '0,1,0,0'))
        }
        [void]$d.Children.Add((New-IpBorder -Child $rt -Bg $script:Col.Surface -BorderColor $script:Col.Line -Thickness '1' -Radius 10))
        [void]$d.Children.Add((New-IpText '★ doporučená verze (nejnovější stabilní)' 12 'Normal' $script:Col.Muted -Margin '4,6,0,0'))

        [void]$d.Children.Add((New-IpText 'Vynechané složky' 16 'Bold' -Margin '0,20,0,6'))
        foreach ($f in @($ix.ExcludedFolders)) { [void]$d.Children.Add((New-IpText "$($f.Rel) – $($f.Reason)" 13 'Normal' '' -Wrap -Margin '4,2,0,2')) }
    }
    $sv = New-Object Windows.Controls.ScrollViewer; $sv.Content = $d
    $w.Content = $sv
}

#endregion

#region Jazyk uživatelů (doplňkové okno z horní lišty)

$script:LangLoadJob = {
    param($Settings, $Queue)
    try {
        $langs = Read-IpLanguages -Settings $Settings
        $users = @(Get-IpUserProfiles -Settings $Settings -Languages $langs)
        $Queue.Enqueue([pscustomobject]@{ Kind = 'langusers'; Languages = $langs; Users = $users; Machine = (Get-IpMachineLanguageInfo); Assign = (Read-IpLanguageAssignments -Settings $Settings); Error = '' })
    }
    catch { $Queue.Enqueue([pscustomobject]@{ Kind = 'langusers'; Languages = $null; Users = @(); Machine = $null; Assign = @{}; Error = $_.Exception.Message }) }
}
$script:LangFindJob = {
    param($Languages, $Query, $Queue)
    try { $Queue.Enqueue([pscustomobject]@{ Kind = 'langfound'; Users = @(Find-IpAdUsers -Languages $Languages -Query $Query); Error = '' }) }
    catch { $Queue.Enqueue([pscustomobject]@{ Kind = 'langfound'; Users = @(); Error = $_.Exception.Message }) }
}
$script:LangSaveJob = {
    param($Settings, $Changes, $Parts, $Machine, $Queue)
    [void](Invoke-IpLanguageChanges -Settings $Settings -Changes $Changes -Parts $Parts -Machine $Machine -Queue $Queue)
}
$script:LangBrokerJob = {
    param($Settings, $Changes, $Parts, $Machine, $Queue)
    Invoke-IpBrokerLanguageRequest -Settings $Settings -Changes $Changes -Parts $Parts -Machine $Machine -Queue $Queue
}

function Get-IpLangMode {
    # admin  = jako správce, vše provede okno
    # broker = bez práv správce, vše přes systémovou úlohu (settings.json languageForAll = true)
    # self   = bez práv správce, jen vlastní účet (languageForAll = false)
    # view   = jen prohlížení
    if ($script:S.IsAdmin) { return 'admin' }
    if ($script:S.UseBroker) { if ($script:S.Settings.LanguageForAll) { return 'broker' } return 'self' }
    return 'view'
}
function Test-IpLangFull { return (Get-IpLangMode) -in @('admin', 'broker') }

#region Mazání profilů
$script:ProfDelJob = {
    param($Settings, $Targets, $Protect, $Queue)
    [void](Remove-IpUserProfiles -Settings $Settings -Targets $Targets -Protect $Protect -Queue $Queue)
}
$script:ProfBrokerJob = {
    param($Settings, $Body, $Queue)
    Invoke-IpBrokerLanguageRequest -Settings $Settings -Body $Body -Queue $Queue
}
function Get-IpDelMode {
    # admin = okno jako správce; broker = přes systémovou úlohu (settings.json profileDeleteForAll); none = nejde
    if ($script:S.IsAdmin) { return 'admin' }
    if ($script:S.UseBroker -and $script:S.Settings.ProfileDeleteForAll) { return 'broker' }
    return 'none'
}
function Get-IpProfileProtected { param($U)
    # Důvod, proč profil smazat nejde ('' = jde).
    $L = $script:S.L
    if ($U.Sid -eq $L.SelfSid) { return 'je to účet, pod kterým jste přihlášený' }
    if ($script:S.User -and $U.Sid -eq $script:S.User.Sid) { return 'uživatel je přihlášený u tohoto počítače' }
    if ($U.LoggedOn) { return 'uživatel je přihlášený' }
    if ($U.Loaded) { return 'profil se právě používá' }
    if (-not $U.ProfilePath) { return 'na tomto PC nemá profil' }
    return ''
}
function Show-IpDeleteConfirm { param([object[]] $Users)
    # Vrací $null (zpět) nebo @{ DeleteAccount = bool }.
    $w = New-Object Windows.Window
    $w.Title = 'Smazat profily'; $w.Owner = $script:S.L.Win; $w.WindowStartupLocation = 'CenterOwner'; $w.SizeToContent = 'Height'; $w.Width = 620; $w.ResizeMode = 'NoResize'
    $w.FontFamily = 'Segoe UI'; $w.FontSize = 13.5; $w.Background = Get-IpBrush $script:Col.Surface
    $p = New-IpPanel -Margin '22,20,22,20'
    $h = New-IpPanel 'Horizontal'; [void]$h.Children.Add((New-IpStateIcon 'err' 24)); [void]$h.Children.Add((New-IpText "Smazat $($Users.Count) $(Get-IpPlural $Users.Count 'profil' 'profily' 'profilů')?" 17 'Bold' -Margin '10,0,0,0')); [void]$p.Children.Add($h)
    [void]$p.Children.Add((New-IpText 'Z tohoto počítače se nevratně smažou dokumenty, plocha, stažené soubory a nastavení programů těchto uživatelů. Soubory uložené na serveru / OneDrive zůstanou.' 13.5 'Normal' '' -Wrap -Margin '0,12,0,8'))
    foreach ($u in $Users) {
        $k = @{ domain = 'doménový – účet v AD zůstane'; local = 'místní'; aad = 'Entra ID – účet zůstane' }[$u.Kind]
        [void]$p.Children.Add((New-IpText "•  $($u.Name)  ($k)  –  $($u.ProfilePath)" 13 'Normal' '' -Wrap -Margin '6,2,0,0'))
    }
    $ch = New-Object Windows.Controls.CheckBox; $ch.Content = 'U místních účtů smazat i samotný účet (ne jen profil)'; $ch.Margin = '0,14,0,0'
    $ch.Visibility = if (@($Users | Where-Object Kind -eq 'local').Count) { 'Visible' } else { 'Collapsed' }
    [void]$p.Children.Add($ch)
    $acts = New-IpPanel 'Horizontal' '0,18,0,0'; $acts.HorizontalAlignment = 'Right'
    $ok = New-IpButton 'Smazat' 'Primary' $null '0,0,8,0'; $ok.Background = Get-IpBrush $script:Col.Err; $ok.BorderBrush = Get-IpBrush $script:Col.Err
    $ok.Add_Click({ param($s, $e) [Windows.Window]::GetWindow($s).DialogResult = $true })
    $no = New-IpButton 'Zpět' 'Btn' $null; $no.IsCancel = $true
    [void]$acts.Children.Add($ok); [void]$acts.Children.Add($no); [void]$p.Children.Add($acts)
    $w.Content = $p
    if (-not [bool]$w.ShowDialog()) { return $null }
    return @{ DeleteAccount = [bool]$ch.IsChecked }
}
function Remove-IpSelectedProfiles {
    param([switch] $ThenSave)
    $L = $script:S.L
    if ($L.Busy) { return }
    if (Test-IpBusy) { Show-IpToast 'Počkejte na dokončení instalace programů.'; return }
    if ($script:S.B.Busy -or $script:S.K.Busy) { Show-IpToast 'Počkejte na dokončení zálohy, obnovy nebo odinstalace.'; return }
    $mode = Get-IpDelMode; if ($mode -eq 'none') { return }
    $users = @(Get-IpLangUsers | Where-Object { $L.Del.Contains($_.Sid) -and -not (Get-IpProfileProtected $_) })
    if (-not $users.Count) { $L.Del.Clear(); Update-IpLangWindow; return }
    $c = Show-IpDeleteConfirm -Users $users
    if (-not $c) { return }
    $targets = @($users | ForEach-Object { @{ Sid = $_.Sid; DeleteAccount = $c.DeleteAccount } })
    foreach ($u in $users) { [void]$L.Pending.Remove($u.Sid) }   # mazanému uživateli jazyk nenastavovat
    $L.ThenSave = [bool]$ThenSave -and ($L.Pending.Count -gt 0 -or @($L.MachineSel.Values | Where-Object { $_ }).Count -gt 0)
    $L.Log.Clear(); $L.Done = $null; $L.Scroll = $null; $L.Busy = $true
    Write-IpLog -Settings $script:S.Settings -Level Warning -Message ("Profily – mažu: " + (($users | ForEach-Object Name) -join ', ') + $(if ($c.DeleteAccount) { ' (i místní účty)' } else { '' }))
    if ($mode -eq 'admin') {
        $protect = @($L.SelfSid) + @($(if ($script:S.User) { $script:S.User.Sid }))
        Start-IpJob -Kind 'langsave' -Script $script:ProfDelJob -Params @{ Settings = $script:S.Settings; Targets = $targets; Protect = $protect; Queue = $script:S.Queue }
    }
    else {
        Start-IpJob -Kind 'langsave' -Script $script:ProfBrokerJob -Params @{ Settings = $script:S.Settings; Body = [ordered]@{ Kind = 'profiles'; Targets = $targets }; Queue = $script:S.Queue }
    }
    Update-IpLangWindow
}
#endregion
function Test-IpLangEditable { param($U)
    switch (Get-IpLangMode) { 'admin' { return $true } 'broker' { return $true } 'self' { return $U.Sid -eq $script:S.L.SelfSid } default { return $false } }
}
function Get-IpLangName { param([string] $Id)
    $d = $script:S.L.Data
    if ($d -and $d.Languages.ById.ContainsKey($Id)) { return $d.Languages.ById[$Id].Name }
    return $Id
}

function Start-IpLangLoad {
    if (@($script:S.Jobs | Where-Object Kind -eq 'langload').Count) { return }
    $script:S.L.Loading = $true
    Start-IpJob -Kind 'langload' -Script $script:LangLoadJob -Params @{ Settings = $script:S.Settings; Queue = $script:S.Queue }
}

function Show-IpLanguageWindow {
    $L = $script:S.L
    if ($L.Win) { $L.Win.Activate() | Out-Null; return }
    $w = New-Object Windows.Window
    $w.Title = 'Jazyk uživatelů'; $w.Owner = $script:S.Win; $w.WindowStartupLocation = 'CenterOwner'
    $wa = [Windows.SystemParameters]::WorkArea; $w.Width = [Math]::Min(1280, $wa.Width - 60); $w.Height = $wa.Height - 60
    $w.Background = Get-IpBrush $script:Col.Bg; $w.FontFamily = 'Segoe UI'; $w.FontSize = 13.5
    $w.Add_KeyDown({ param($s, $e) if ($e.Key -eq 'Escape') { $s.Close() } })
    $w.Add_Closed({
            $L = $script:S.L; $L.Win = $null
            if (-not $L.Busy) { $L.Pending = @{}; $L.MachineSel = @{ SystemLocale = ''; TimeZone = '' }; $L.Extra = [ordered]@{}; $L.Found = @(); $L.Done = $null; $L.Log.Clear(); $L.Del.Clear() }
        })
    $w.Add_Closing({ param($s, $e)
            $L = $script:S.L
            if ($L.Busy -or -not ($L.Pending.Count -or $L.Del.Count -or @($L.MachineSel.Values | Where-Object { $_ }).Count)) { return }
            $a = try { Show-IpBkConfirm -Title 'Zahodit neuložené změny?' -Lines @('Nastavení jazyka nebo výběr profilů ke smazání není uložený. Zavřením okna se ztratí.') -Buttons @(, @('go', 'Zahodit změny', 'Danger')) -Owner $s -WindowTitle 'Jazyk uživatelů' } catch { 'go' }
            if (-not $a) { $e.Cancel = $true } })
    Set-IpOffscreen $w
    $L.Win = $w
    if (-not $L.Loading) { Start-IpLangLoad }
    try { Update-IpLangWindow; [void]$w.ShowDialog() } catch { if (-not $w.IsVisible) { $script:S.L.Win = $null }; throw }
}

function New-IpCombo { param([object[]] $Options, [string] $Selected, $Tag, [bool] $Enabled, [scriptblock] $OnChange, [double] $Width = 230)
    # Options: @( @(hodnota, text), ... ). Hodnoty jsou vždy řetězce ('__keep' = beze změny).
    $cb = New-Object Windows.Controls.ComboBox; $cb.Padding = '6,4'; $cb.Width = $Width; $cb.VerticalAlignment = 'Top'
    $i = 0; $sel = 0
    foreach ($o in $Options) {
        $it = New-Object Windows.Controls.ComboBoxItem; $it.Content = [string]$o[1]; $it.Tag = [string]$o[0]
        [void]$cb.Items.Add($it); if ([string]$o[0] -eq $Selected) { $sel = $i }; $i++
    }
    $cb.SelectedIndex = $sel; $cb.Tag = $Tag; $cb.IsEnabled = $Enabled
    $cb.Add_SelectionChanged($OnChange)
    return $cb
}

function Get-IpLangUsers {
    # Uživatelé PC + uživatelé přidaní z AD v tomto okně.
    $L = $script:S.L
    $list = @(); if ($L.Data) { $list = @($L.Data.Users) }
    foreach ($x in $L.Extra.Values) { if (-not @($list | Where-Object Sid -eq $x.Sid).Count) { $list += $x } }
    return $list
}

function Update-IpLangFooter {
    $L = $script:S.L
    if (-not $L.SumText) { return }
    $n = $L.Pending.Count; $m = @($L.MachineSel.Values | Where-Object { $_ }).Count
    $x = if ((Get-IpDelMode) -ne 'none') { $L.Del.Count } else { 0 }
    $langOk = ($n + $m) -gt 0 -and $L.Parts.Count -gt 0 -and (Get-IpLangMode) -ne 'view'
    $what = @()
    if ($n) { $what += "jazyk: $n $(Get-IpPlural $n 'uživatel' 'uživatelé' 'uživatelů')" }
    if ($m) { $what += "celý počítač: $m" }
    if ($x) { $what += "smazat: $x $(Get-IpPlural $x 'profil' 'profily' 'profilů')" }
    $L.SumText.Text = if ($L.Busy) { 'Pracuji… (okno můžete nechat otevřené)' }
    elseif (-not $what.Count) { 'Vyberte jazyk u uživatele nebo zaškrtněte smazat profil. Nic se nezmění, dokud nekliknete na tlačítko vpravo.' }
    else { 'Změny – ' + ($what -join ' · ') + ' – zatím neuloženo.' }
    # Jedno tlačítko pro vše: smazání (s potvrzením) a/nebo uložení jazyka.
    $L.SaveBtn.Content = if ($L.Busy) { 'Pracuji…' } elseif ($x -and -not ($n + $m)) { "Smazat vybrané ($x)…" } elseif ($x) { 'Smazat a uložit…' } else { 'Uložit a nastavit' }
    $col = if ($x -and -not $L.Busy) { $script:Col.Err } else { $script:Col.Accent }
    $L.SaveBtn.Background = Get-IpBrush $col; $L.SaveBtn.BorderBrush = Get-IpBrush $col
    $L.SaveBtn.IsEnabled = -not $L.Busy -and ($x -gt 0 -or $langOk) -and -not (Test-IpBusy)
}

function Save-IpLanguage {
    param([switch] $KeepLog)
    $L = $script:S.L
    if ($L.Busy) { return }
    if (Test-IpBusy) { Show-IpToast 'Počkejte na dokončení instalace programů.'; return }
    if ($script:S.B.Busy -or $script:S.K.Busy) { Show-IpToast 'Počkejte na dokončení zálohy, obnovy nebo odinstalace.'; return }
    # Nejdřív smazání (s potvrzením); změny jazyka se pak uloží automaticky hned po něm.
    if (-not $KeepLog -and $L.Del.Count -and (Get-IpDelMode) -ne 'none') {
        $more = $L.Pending.Count -gt 0 -or @($L.MachineSel.Values | Where-Object { $_ }).Count -gt 0
        Remove-IpSelectedProfiles -ThenSave:$more
        return
    }
    $parts = @($L.Parts)
    $mode = Get-IpLangMode
    if ($mode -eq 'view') { return }
    $byId = @{}; foreach ($u in Get-IpLangUsers) { $byId[$u.Sid] = $u }
    $sids = @($L.Pending.Keys); if ($mode -eq 'self') { $sids = @($sids | Where-Object { $_ -eq $L.SelfSid }) }
    $changes = @(foreach ($sid in $sids) {
            $u = $byId[$sid]
            @{ Sid = $sid; Account = $(if ($sid -eq 'default') { 'default' } elseif ($u) { $u.Name } else { $sid }); ProfilePath = $(if ($u) { [string]$u.ProfilePath } else { '' }); Language = [string]$L.Pending[$sid] }
        })
    $machine = if ($mode -eq 'self') { @{ SystemLocale = ''; TimeZone = '' } } else { @{ SystemLocale = $L.MachineSel.SystemLocale; TimeZone = $L.MachineSel.TimeZone } }
    if (-not $changes.Count -and -not ($machine.SystemLocale -or $machine.TimeZone)) { return }
    if ($KeepLog) { $L.PrevDone = $L.Done } else { $L.Log.Clear() }
    $L.Done = $null; $L.Scroll = $null; $L.Busy = $true
    Write-IpLog -Settings $script:S.Settings -Message ('Jazyk – ukládám: ' + (($changes | ForEach-Object { "$($_.Account)=$(if ($_.Language) { $_.Language } else { 'zrušit' })" }) -join ', ') + " · části: $($parts -join ',')" + $(if ($mode -ne 'admin') { ' · přes systémovou úlohu' } else { '' }))
    # Jako správce provede změny okno samo, bez práv správce systémová úloha (ta si účty ověří sama).
    $job = if ($mode -eq 'admin') { $script:LangSaveJob } else { $script:LangBrokerJob }
    Start-IpJob -Kind 'langsave' -Script $job -Params @{ Settings = $script:S.Settings; Changes = $changes; Parts = $parts; Machine = $machine; Queue = $script:S.Queue }
    Update-IpLangWindow
}

function New-IpLangUserRow { param($U, [object[]] $LangOptions)
    $L = $script:S.L
    $edit = (Test-IpLangEditable $U) -and -not $L.Busy
    $g = New-Object Windows.Controls.Grid; $g.Margin = '14,10,14,10'
    foreach ($wd in @('2.3*', '2*', '2*', '240')) { $cd = New-Object Windows.Controls.ColumnDefinition; $cd.Width = $wd; $g.ColumnDefinitions.Add($cd) }

    # 1 uživatel
    $c1 = New-IpPanel
    $self = $U.Sid -eq $L.SelfSid
    [void]$c1.Children.Add((New-IpText ($U.Name + $(if ($self) { '  (vy)' } else { '' })) 14 'SemiBold' -Wrap))
    $ad = $U.Ad
    $sub = @(); if ($ad) { foreach ($v in @($ad.DisplayName, $ad.Department, $ad.City)) { if ($v) { $sub += $v } } }
    if ($sub.Count) { [void]$c1.Children.Add((New-IpText ($sub -join ' · ') 12.5 'Normal' $script:Col.Muted -Wrap)) }
    $chips = New-IpPanel 'Horizontal' '0,4,0,0'
    switch ($U.Kind) {
        'domain' { [void]$chips.Children.Add((New-IpChip 'DOMÉNOVÝ' $script:Col.Accent $script:Col.AccentSoft 'Účet z domény (Active Directory)')) }
        'local' { [void]$chips.Children.Add((New-IpChip 'MÍSTNÍ' $script:Col.Muted $script:Col.Surface2 'Účet jen na tomto počítači')) }
        'aad' { [void]$chips.Children.Add((New-IpChip 'ENTRA ID' $script:Col.Accent $script:Col.AccentSoft 'Účet Microsoft Entra ID (Azure AD)')) }
        default { [void]$chips.Children.Add((New-IpChip 'NEOVĚŘENÝ' $script:Col.Warn $script:Col.WarnSoft 'Typ účtu nejde zjistit')) }
    }
    if (-not $U.Resolved) { [void]$chips.Children.Add((New-IpChip 'ÚČET NEJDE OVĚŘIT' $script:Col.Warn $script:Col.WarnSoft 'Doména není dostupná nebo účet už neexistuje. Zobrazen název složky profilu.')) }
    if ($U.LoggedOn) { [void]$chips.Children.Add((New-IpChip 'PŘIHLÁŠEN' $script:Col.Ok $script:Col.OkSoft)) }
    if ($U.FromAd -and -not $U.ProfilePath) { [void]$chips.Children.Add((New-IpChip 'ZATÍM BEZ PROFILU' $script:Col.Muted $script:Col.Surface2 'Na tomto PC se ještě nepřihlásil – jazyk se nastaví při prvním přihlášení.')) }
    [void]$c1.Children.Add($chips)
    [void]$g.Children.Add($c1)

    # 2 teď
    $c2 = New-IpPanel; $c2.Margin = '12,0,12,0'; [Windows.Controls.Grid]::SetColumn($c2, 1)
    if ($U.Current) {
        $ui = if ($U.Current.Ui) { $U.Current.Ui } else { 'podle systému' }
        [void]$c2.Children.Add((New-IpText "Windows: $ui" 13))
        [void]$c2.Children.Add((New-IpText "Formáty: $($U.Current.Culture)" 13))
        if (@($U.Current.Languages).Count) { [void]$c2.Children.Add((New-IpText "Klávesnice: $(@($U.Current.Languages) -join ', ')" 13 'Normal' '' -Wrap)) }
    }
    else { [void]$c2.Children.Add((New-IpText 'Není přihlášen – aktuální jazyk nejde přečíst.' 13 'Normal' $script:Col.Muted -Wrap)) }
    if ($U.LastUse) { [void]$c2.Children.Add((New-IpText ("Naposledy: {0:d. M. yyyy}" -f $U.LastUse) 12 'Normal' $script:Col.Muted -Margin '0,2,0,0')) }
    [void]$g.Children.Add($c2)

    # 3 přiřazení a návrh
    $c3 = New-IpPanel; $c3.Margin = '0,0,12,0'; [Windows.Controls.Grid]::SetColumn($c3, 2)
    $a = $U.Assigned
    if ($a) {
        [void]$c3.Children.Add((New-IpText "Přiřazeno: $($a.Name)" 13 'SemiBold' -Wrap))
        if ($U.Current -and $U.Current.Stamp -eq $a.Stamp) {
            $when = try { ' ' + ([datetime]::Parse($U.Current.AppliedAt)).ToString('d. M. yyyy H:mm') } catch { '' }
            if ($U.Current.Result -eq 'ui-missing') { [void]$c3.Children.Add((New-IpChip 'JAZYK WINDOWS CHYBÍ' $script:Col.Warn $script:Col.WarnSoft 'Klávesnice a formáty nastaveny, jazykový balíček Windows na PC není.')) }
            else { [void]$c3.Children.Add((New-IpText "nastaveno$when" 12.5 'Normal' $script:Col.Ok)) }
        }
        else { [void]$c3.Children.Add((New-IpText 'nastaví se při příštím přihlášení' 12.5 'Normal' $script:Col.Muted -Wrap)) }
    }
    $sg = $U.Suggested
    if ($sg -and (-not $a -or $a.Language -ne $sg.Id)) {
        $sp = New-IpPanel 'Horizontal' '0,4,0,0'
        [void]$sp.Children.Add((New-IpText "Návrh: $(Get-IpLangName $sg.Id)" 13 'Normal' $script:Col.Accent))
        if ($edit) {
            $b = New-IpButton 'použít' 'Link' @($U.Sid, $sg.Id) '6,0,0,0'
            $b.Add_Click({ param($s, $e) Invoke-IpSafe { $script:S.L.Pending[[string]$s.Tag[0]] = [string]$s.Tag[1]; Update-IpLangWindow } })
            [void]$sp.Children.Add($b)
        }
        [void]$c3.Children.Add($sp)
        [void]$c3.Children.Add((New-IpText "($($sg.Why))" 12 'Normal' $script:Col.Muted -Wrap))
    }
    if (-not $a -and -not $sg) { [void]$c3.Children.Add((New-IpText 'bez přiřazení' 12.5 'Normal' $script:Col.Muted)) }
    [void]$g.Children.Add($c3)

    # 4 výběr
    $opts = @(, @('__keep', $(if ($a) { "beze změny ($($a.Language))" } else { '— beze změny —' }))) + $LangOptions
    if ($a) { $opts += , @('__none', '✕ zrušit přiřazení') }
    $selv = if ($L.Pending.ContainsKey($U.Sid)) { if ($L.Pending[$U.Sid]) { [string]$L.Pending[$U.Sid] } else { '__none' } } else { '__keep' }
    $cb = New-IpCombo -Options $opts -Selected $selv -Tag $U.Sid -Enabled $edit -OnChange { param($s, $e) Invoke-IpSafe {
            $v = [string]$s.SelectedItem.Tag; $sid = [string]$s.Tag
            if ($v -eq '__keep') { [void]$script:S.L.Pending.Remove($sid) } elseif ($v -eq '__none') { $script:S.L.Pending[$sid] = '' } else { $script:S.L.Pending[$sid] = $v }
            Update-IpLangFooter } }
    if (-not $edit -and -not $L.Busy) { $cb.ToolTip = 'Jazyk ostatních uživatelů nastaví IT (aplikace spuštěná jako správce).' }
    $c4 = New-IpPanel; [void]$c4.Children.Add($cb)
    if ((Get-IpDelMode) -ne 'none') {
        $why = Get-IpProfileProtected $U
        $dc = New-Object Windows.Controls.CheckBox; $dc.Content = 'smazat profil'; $dc.Tag = $U.Sid; $dc.Margin = '2,8,0,0'
        $dc.IsChecked = $L.Del.Contains($U.Sid); $dc.IsEnabled = -not $why -and -not $L.Busy
        $dc.ToolTip = if ($why) { "Nejde smazat: $why." } else { 'Smaže profil uživatele na tomto PC (dokumenty, plocha, nastavení). Potvrzuje se tlačítkem Smazat vybrané.' }
        $dc.Add_Click({ param($s, $e) Invoke-IpSafe { if ($s.IsChecked) { [void]$script:S.L.Del.Add([string]$s.Tag) } else { [void]$script:S.L.Del.Remove([string]$s.Tag) }; Update-IpLangWindow } })
        if ($dc.IsChecked) { $dc.Foreground = Get-IpBrush $script:Col.Err; $dc.FontWeight = 'SemiBold' }
        [void]$c4.Children.Add($dc)
    }
    [Windows.Controls.Grid]::SetColumn($c4, 3); [void]$g.Children.Add($c4)

    $bg = if ($L.Del.Contains($U.Sid)) { '#FCEFED' } elseif ($L.Pending.ContainsKey($U.Sid)) { '#F2F9FA' } else { 'Transparent' }
    return (New-IpBorder -Child $g -BorderColor $script:Col.Line2 -Thickness '0,1,0,0' -Bg $bg)
}

function Update-IpLangWindow {
    $L = $script:S.L; $w = $L.Win; if (-not $w) { return }
    $off = if ($L.Scroll) { $L.Scroll.VerticalOffset } else { 0 }
    $mode = Get-IpLangMode
    $data = $L.Data
    $mi = if ($data) { $data.Machine } else { $null }

    $d = New-IpPanel -Margin '26,20,26,24'
    [void]$d.Children.Add((New-IpText 'Jazyk a region uživatelů' 22 'Bold'))
    if ($mi) {
        $dom = if ($mi.PartOfDomain) { "v doméně $($mi.Domain)" } else { "není v doméně (pracovní skupina $($mi.Domain))" }
        [void]$d.Children.Add((New-IpText "Počítač $($mi.Computer) · $dom · jazyky Windows na PC: $(@($mi.UiLanguages) -join ', ')" 12.5 'Normal' $script:Col.Muted -Wrap -Margin '0,2,0,12'))
    }
    else { [void]$d.Children.Add((New-IpText "Počítač $([Environment]::MachineName)" 12.5 'Normal' $script:Col.Muted -Margin '0,2,0,12')) }
    # průběh a výsledek
    if ($L.Log.Count -or $L.Done) {
        [void]$d.Children.Add((New-IpText $(if ($L.Busy) { 'Probíhá nastavení' } else { 'Výsledek' }) 16 'Bold' -Margin '0,0,0,6'))
        $rp = New-IpPanel -Margin '14,10,14,10'
        if ($L.Done) {
            foreach ($r in @($L.Done.Results)) {
                $ic = switch ($r.State) { 'ok' { 'ok' } 'later' { 'info' } 'warn' { 'warn' } 'err' { 'err' } default { 'na' } }
                $h = New-IpPanel 'Horizontal' '0,0,0,6'; [void]$h.Children.Add((New-IpStateIcon $ic 20))
                $who = if ($r.Sid -eq 'default') { 'Noví uživatelé' } elseif ($r.Account) { $r.Account } else { 'Váš účet' }
                $lname = if ($r.Language) { Get-IpLangName $r.Language } else { '' }
                [void]$h.Children.Add((New-IpText "$who$(if ($lname) { " – $lname" }): $($r.Message)" 13.5 'Normal' '' -Wrap -Margin '8,1,0,0'))
                [void]$rp.Children.Add($h)
            }
            if ($L.Done.Relogon) { [void]$rp.Children.Add((New-IpText 'Jazyk Windows se změní po odhlášení a novém přihlášení uživatele.' 13 'SemiBold' $script:Col.Warn -Wrap -Margin '0,6,0,0')) }
            if ($L.Done.Reboot) { [void]$rp.Children.Add((New-IpText 'Některé změny se projeví až po restartu počítače.' 13 'SemiBold' $script:Col.Warn -Wrap -Margin '0,4,0,0')) }
        }
        foreach ($x in @($L.Log | Select-Object -Last 40)) {
            $col = switch ($x.Level) { 'Error' { $script:Col.Err } 'Warning' { $script:Col.Warn } 'Success' { $script:Col.Ok } default { $script:Col.Muted } }
            [void]$rp.Children.Add((New-IpText $x.Message 12.5 'Normal' $col -Wrap -Margin '0,2,0,0'))
        }
        [void]$d.Children.Add((New-IpBorder -Child $rp -Bg $script:Col.Surface -BorderColor $script:Col.Line -Thickness '1' -Radius 10 -Margin '0,0,0,16'))
    }

    [void]$d.Children.Add((New-IpBorder -Child (New-IpText 'Vyberte uživateli jazyk. Podle něj se nastaví klávesnice, jazyk Windows a formáty (datum, čísla, měna) a ve stejném jazyce se instalují programy z internetu (winget, Office). Přihlášenému uživateli se nastaví hned – jazyk Windows se změní po odhlášení. Ostatním při příštím přihlášení. Nastavení se použije jednou, pak si ho uživatel může změnit sám.' 13 'Normal' '' -Wrap) -Bg $script:Col.Surface2 -BorderColor $script:Col.Line2 -Thickness '1' -Radius 8 -Padding '12,10' -Margin '0,0,0,10'))
    if ($mode -eq 'self') { [void]$d.Children.Add((New-IpBorder -Child (New-IpText 'Bez práv správce můžete nastavit jen svůj účet (provede to systémová úloha, bez hesla). Ostatním uživatelům a celému počítači nastaví jazyk IT – aplikace spuštěná jako správce.' 13 'Normal' $script:Col.Warn -Wrap) -Bg $script:Col.WarnSoft -Radius 8 -Padding '12,10' -Margin '0,0,0,10')) }
    if ($mode -eq 'broker') { [void]$d.Children.Add((New-IpText 'Změny provede systémová úloha – heslo správce není potřeba.' 12.5 'Normal' $script:Col.Muted -Wrap -Margin '0,0,0,10')) }
    if ($mode -eq 'view') { [void]$d.Children.Add((New-IpBorder -Child (New-IpText 'Aplikace neběží jako správce a systémová úloha na PC není – jazyk jde jen prohlížet.' 13 'Normal' $script:Col.Err -Wrap) -Bg $script:Col.ErrSoft -Radius 8 -Padding '12,10' -Margin '0,0,0,10')) }
    if ($L.Error) { [void]$d.Children.Add((New-IpBorder -Child (New-IpText "Seznam uživatelů nejde načíst: $($L.Error)" 13 'Normal' $script:Col.Err -Wrap) -Bg $script:Col.ErrSoft -Radius 8 -Padding '12,10' -Margin '0,0,0,10')) }

    if (-not $data) {
        [void]$d.Children.Add((New-IpText $(if ($L.Loading) { 'Načítám uživatele počítače a údaje z domény…' } else { 'Údaje nejsou k dispozici.' }) 14 'Normal' $script:Col.Muted -Margin '0,10,0,0'))
    }
    else {
        $langs = $data.Languages
        $langOpts = @(foreach ($li in $langs.Items) { , @($li.Id, "$($li.Name)  ·  $($li.Id)") })

        # co nastavit
        $pp = New-IpPanel 'Horizontal' '0,4,0,12'
        [void]$pp.Children.Add((New-IpText 'Podle jazyka nastavit:' 13 'SemiBold' -Margin '0,0,14,0'))
        foreach ($p in @(@('keyboard', 'Klávesnice a jazyky zadávání'), @('ui', 'Jazyk Windows (menu, okna)'), @('region', 'Formáty a oblast (datum, čísla, měna)'))) {
            $ch = New-Object Windows.Controls.CheckBox; $ch.Content = $p[1]; $ch.Tag = $p[0]; $ch.IsChecked = $L.Parts.Contains($p[0]); $ch.Margin = '0,0,18,0'; $ch.VerticalAlignment = 'Center'
            $ch.IsEnabled = $mode -ne 'view' -and -not $L.Busy
            $ch.Add_Click({ param($s, $e) Invoke-IpSafe { if ($s.IsChecked) { [void]$script:S.L.Parts.Add([string]$s.Tag) } else { [void]$script:S.L.Parts.Remove([string]$s.Tag) }; Update-IpLangFooter } })
            [void]$pp.Children.Add($ch)
        }
        [void]$d.Children.Add($pp)

        # uživatelé
        $users = @(Get-IpLangUsers)
        $hd = New-Object Windows.Controls.DockPanel; $hd.Margin = '0,6,0,6'
        $hb = New-IpPanel 'Horizontal'; [Windows.Controls.DockPanel]::SetDock($hb, 'Right')
        if (Test-IpLangFull) {
            $nSug = @($users | Where-Object { $_.Suggested -and (-not $_.Assigned -or $_.Assigned.Language -ne $_.Suggested.Id) }).Count
            if ($nSug) {
                $bs = New-IpButton "Použít návrhy z AD ($nSug)" 'Btn' $null '0,0,8,0' '10,4'; $bs.IsEnabled = -not $L.Busy
                $bs.ToolTip = 'Každému uživateli s údaji v AD vybere jazyk podle preferovaného jazyka nebo země.'
                $bs.Add_Click({ Invoke-IpSafe { foreach ($u in Get-IpLangUsers) { if ($u.Suggested -and (-not $u.Assigned -or $u.Assigned.Language -ne $u.Suggested.Id)) { $script:S.L.Pending[$u.Sid] = $u.Suggested.Id } }; Update-IpLangWindow } })
                [void]$hb.Children.Add($bs)
            }
        }
        if ($L.Del.Count) {
            $bd = New-IpButton "Smazat vybrané profily ($($L.Del.Count))…" 'Primary' $null '0,0,8,0' '10,4'; $bd.IsEnabled = -not $L.Busy
            $bd.Background = Get-IpBrush $script:Col.Err; $bd.BorderBrush = Get-IpBrush $script:Col.Err
            $bd.Add_Click({ Invoke-IpSafe { Remove-IpSelectedProfiles } })
            [void]$hb.Children.Add($bd)
        }
        $br = New-IpButton 'Načíst znovu' 'Btn' $null '' '10,4'; $br.IsEnabled = -not $L.Loading -and -not $L.Busy
        $br.Add_Click({ Invoke-IpSafe { Start-IpLangLoad; Update-IpLangWindow } })
        [void]$hb.Children.Add($br); [void]$hd.Children.Add($hb)
        $nd = @($users | Where-Object Kind -eq 'domain').Count
        $ht = New-IpText "Uživatelé tohoto počítače  ·  $($users.Count) ($nd doménových)$(if ($L.Loading) { '  ·  načítám…' })" 16 'Bold'; $ht.VerticalAlignment = 'Center'
        [void]$hd.Children.Add($ht); [void]$d.Children.Add($hd)

        $tbl = New-IpPanel
        $hg = New-Object Windows.Controls.Grid; $hg.Margin = '14,8,14,4'
        $i = 0; foreach ($x in @(@('2.3*', 'UŽIVATEL'), @('2*', 'TEĎ'), @('2*', 'PŘIŘAZENÍ A NÁVRH'), @('240', 'NASTAVIT JAZYK'))) {
            $cd = New-Object Windows.Controls.ColumnDefinition; $cd.Width = $x[0]; $hg.ColumnDefinitions.Add($cd)
            $t = New-IpText $x[1] 11 'SemiBold' $script:Col.Muted; [Windows.Controls.Grid]::SetColumn($t, $i); if ($i -gt 0 -and $i -lt 3) { $t.Margin = '12,0,0,0' }; [void]$hg.Children.Add($t); $i++
        }
        [void]$tbl.Children.Add($hg)
        if (-not $users.Count) { [void]$tbl.Children.Add((New-IpText 'Na počítači nejsou žádné uživatelské profily.' 13 'Normal' $script:Col.Muted -Margin '14,10,14,10')) }
        foreach ($u in $users) { [void]$tbl.Children.Add((New-IpLangUserRow -U $u -LangOptions $langOpts)) }
        [void]$d.Children.Add((New-IpBorder -Child $tbl -Bg $script:Col.Surface -BorderColor $script:Col.Line -Thickness '1' -Radius 10 -Padding '0,0,0,4'))
        [void]$d.Children.Add((New-IpText 'Doménový / místní účet se pozná podle SID (místní účty mají SID počítače). Jméno, země a preferovaný jazyk se čtou z Active Directory.' 12 'Normal' $script:Col.Muted -Wrap -Margin '4,6,0,0'))

        # přidat z AD (uživatelé, kteří na PC ještě nebyli)
        if ((Test-IpLangFull) -and $mi -and $mi.PartOfDomain) {
            [void]$d.Children.Add((New-IpText 'Přidat doménového uživatele' 16 'Bold' -Margin '0,20,0,4'))
            [void]$d.Children.Add((New-IpText 'Pro uživatele, který se na tomto PC ještě nepřihlásil. Jazyk se mu nastaví při prvním přihlášení.' 12.5 'Normal' $script:Col.Muted -Wrap -Margin '0,0,0,6'))
            $sr = New-IpPanel 'Horizontal'
            $tb = New-Object Windows.Controls.TextBox; $tb.Width = 320; $tb.Padding = '8,5'; $tb.Text = [string]$L.Query; $tb.BorderBrush = Get-IpBrush $script:Col.Line
            $tb.ToolTip = 'Jméno, příjmení, login nebo e-mail'
            $tb.Add_TextChanged({ param($s, $e) $script:S.L.Query = $s.Text })
            $go = New-IpButton $(if ($L.Searching) { 'Hledám…' } else { 'Hledat v AD' }) 'Btn' $null '8,0,0,0' '12,5'; $go.IsEnabled = -not $L.Searching -and -not $L.Busy
            $go.Add_Click({ Invoke-IpSafe { Start-IpLangFind } })
            $tb.Add_KeyDown({ param($s, $e) if ($e.Key -eq 'Return') { Invoke-IpSafe { $script:S.L.Query = $s.Text; Start-IpLangFind } } })
            [void]$sr.Children.Add($tb); [void]$sr.Children.Add($go); [void]$d.Children.Add($sr)
            if ($L.FindError) { [void]$d.Children.Add((New-IpText $L.FindError 13 'Normal' $script:Col.Err -Wrap -Margin '0,6,0,0')) }
            $known = @{}; foreach ($u in $users) { $known[$u.Sid] = 1 }
            $found = @($L.Found | Where-Object { -not $known.ContainsKey($_.Sid) })
            if ($found.Count) {
                $fl = New-IpPanel
                foreach ($f in $found) {
                    $fg = New-Object Windows.Controls.DockPanel; $fg.Margin = '12,6,12,6'
                    $ab = New-IpButton 'Přidat' 'Btn' $f '' '10,3'; [Windows.Controls.DockPanel]::SetDock($ab, 'Right')
                    $ab.Add_Click({ param($s, $e) Invoke-IpSafe {
                            $u = $s.Tag; $L = $script:S.L; $L.Extra[$u.Sid] = $u
                            $L.Pending[$u.Sid] = if ($u.Suggested) { $u.Suggested.Id } elseif ($L.Data.Languages.Default) { $L.Data.Languages.Default } else { $L.Data.Languages.Items[0].Id }
                            Update-IpLangWindow } })
                    [void]$fg.Children.Add($ab)
                    $info = @($f.Ad.DisplayName, $f.Ad.Department, $f.Ad.City, $(if ($f.Ad.Country) { "země $($f.Ad.Country)" })) | Where-Object { $_ }
                    $ft = New-IpPanel; [void]$ft.Children.Add((New-IpText $f.Name 13.5 'SemiBold')); [void]$ft.Children.Add((New-IpText ($info -join ' · ') 12.5 'Normal' $script:Col.Muted -Wrap))
                    [void]$fg.Children.Add($ft)
                    [void]$fl.Children.Add((New-IpBorder -Child $fg -BorderColor $script:Col.Line2 -Thickness '0,1,0,0'))
                }
                [void]$d.Children.Add((New-IpBorder -Child $fl -Bg $script:Col.Surface -BorderColor $script:Col.Line -Thickness '1' -Radius 10 -Margin '0,8,0,0'))
            }
            elseif (@($L.Found).Count) { [void]$d.Children.Add((New-IpText 'Nalezení uživatelé už jsou v seznamu nahoře.' 13 'Normal' $script:Col.Muted -Margin '0,6,0,0')) }
        }

        # celý počítač
        if (Test-IpLangFull) {
            [void]$d.Children.Add((New-IpText 'Celý počítač' 16 'Bold' -Margin '0,22,0,6'))
            $mg = New-Object Windows.Controls.Grid
            foreach ($wd in @('330', '*')) { $cd = New-Object Windows.Controls.ColumnDefinition; $cd.Width = $wd; $mg.ColumnDefinitions.Add($cd) }
            $row = 0
            $addRow = { param($label, $hint, $ctl)
                $rd = New-Object Windows.Controls.RowDefinition; $rd.Height = 'Auto'; $mg.RowDefinitions.Add($rd)
                $tp = New-IpPanel; $tp.Margin = '14,10,12,10'; [void]$tp.Children.Add((New-IpText $label 13.5 'SemiBold' -Wrap)); [void]$tp.Children.Add((New-IpText $hint 12 'Normal' $script:Col.Muted -Wrap))
                [Windows.Controls.Grid]::SetRow($tp, $row); [void]$mg.Children.Add($tp)
                $ctl.Margin = '0,10,14,10'; $ctl.HorizontalAlignment = 'Left'
                [Windows.Controls.Grid]::SetRow($ctl, $row); [Windows.Controls.Grid]::SetColumn($ctl, 1); [void]$mg.Children.Add($ctl)
                Set-Variable -Name row -Value ($row + 1) -Scope 1 }

            $da = if ($data.Assign -and $data.Assign.ContainsKey('default')) { $data.Assign['default'] } else { $null }
            $o = @(, @('__keep', $(if ($da) { "beze změny ($($da.Language))" } else { '— beze změny (nenastaveno) —' }))) + $langOpts
            if ($da) { $o += , @('__none', '✕ zrušit') }
            $sv = if ($L.Pending.ContainsKey('default')) { if ($L.Pending['default']) { [string]$L.Pending['default'] } else { '__none' } } else { '__keep' }
            $cb = New-IpCombo -Options $o -Selected $sv -Tag 'default' -Enabled (-not $L.Busy) -Width 320 -OnChange { param($s, $e) Invoke-IpSafe {
                    $v = [string]$s.SelectedItem.Tag
                    if ($v -eq '__keep') { [void]$script:S.L.Pending.Remove('default') } elseif ($v -eq '__none') { $script:S.L.Pending['default'] = '' } else { $script:S.L.Pending['default'] = $v }
                    Update-IpLangFooter } }
            & $addRow 'Noví uživatelé' 'Jazyk pro každého, kdo se na tomto PC přihlásí poprvé a nemá vlastní přiřazení.' $cb

            $o = @(, @('__keep', "— beze změny (teď $($mi.SystemLocale)) —")) + @($langs.Items | Where-Object SystemLocale | Group-Object SystemLocale | ForEach-Object { , @($_.Name, "$($_.Name)  ·  $($_.Group[0].Name)") })
            $cb = New-IpCombo -Options $o -Selected $(if ($L.MachineSel.SystemLocale) { $L.MachineSel.SystemLocale } else { '__keep' }) -Tag 'SystemLocale' -Enabled (-not $L.Busy) -Width 320 -OnChange { param($s, $e) Invoke-IpSafe {
                    $v = [string]$s.SelectedItem.Tag; $script:S.L.MachineSel['SystemLocale'] = if ($v -eq '__keep') { '' } else { $v }; Update-IpLangFooter } }
            & $addRow 'Jazyk systému pro programy bez Unicode' 'Starší programy (diakritika, kódování souborů). Platí pro celý počítač, projeví se po restartu.' $cb

            $o = @(, @('__keep', "— beze změny (teď $($mi.TimeZone)) —")) + @($langs.Items | Where-Object TimeZone | Group-Object TimeZone | ForEach-Object { , @($_.Name, "$($_.Name)  ·  $(($_.Group | ForEach-Object Id) -join ', ')") })
            $cb = New-IpCombo -Options $o -Selected $(if ($L.MachineSel.TimeZone) { $L.MachineSel.TimeZone } else { '__keep' }) -Tag 'TimeZone' -Enabled (-not $L.Busy) -Width 320 -OnChange { param($s, $e) Invoke-IpSafe {
                    $v = [string]$s.SelectedItem.Tag; $script:S.L.MachineSel['TimeZone'] = if ($v -eq '__keep') { '' } else { $v }; Update-IpLangFooter } }
            & $addRow 'Časové pásmo' 'Platí pro celý počítač, hned.' $cb

            $need = @($L.Pending.Values | Where-Object { $_ } | ForEach-Object { $langs.ById[$_].Ui } | Where-Object { $_ -and @($mi.UiLanguages) -notcontains $_ } | Select-Object -Unique)
            $txt = if ($need.Count) { "Chybí: $($need -join ', ') – při uložení se doinstaluje " + $(if ($mi.CanInstallLanguage) { 'z Windows Update (vyžaduje internet).' } else { "z NAS ($($langs.LanguagePackRoot))." }) + ' Pak je potřeba restart.' } else { 'Všechny vybrané jazyky Windows jsou na PC nainstalované.' }
            $lp = New-IpText $txt 13 'Normal' $(if ($need.Count) { $script:Col.Warn } else { $script:Col.Ok }) -Wrap
            & $addRow 'Jazykové balíčky Windows' "Na PC: $(@($mi.UiLanguages) -join ', ')" $lp
            [void]$d.Children.Add((New-IpBorder -Child $mg -Bg $script:Col.Surface -BorderColor $script:Col.Line -Thickness '1' -Radius 10))
        }
    }

    # spodní lišta
    $grid = New-Object Windows.Controls.Grid
    foreach ($h in @('*', 'Auto')) { $rd = New-Object Windows.Controls.RowDefinition; $rd.Height = $h; $grid.RowDefinitions.Add($rd) }
    $sv = New-Object Windows.Controls.ScrollViewer; $sv.Content = $d; [void]$grid.Children.Add($sv); $L.Scroll = $sv
    $foot = New-Object Windows.Controls.DockPanel
    $bp = New-IpPanel 'Horizontal'; [Windows.Controls.DockPanel]::SetDock($bp, 'Right')
    $bc = New-IpButton 'Zavřít' 'Btn' $null '0,0,10,0'; $bc.Add_Click({ Invoke-IpSafe { $script:S.L.Win.Close() } })
    $bsv = New-IpButton 'Uložit a nastavit' 'Primary' $null '' '18,8'
    $bsv.Add_Click({ Invoke-IpSafe { Save-IpLanguage } })
    [void]$bp.Children.Add($bc); [void]$bp.Children.Add($bsv); [void]$foot.Children.Add($bp)
    $st = New-IpText '' 13 'Normal' $script:Col.Muted -Wrap; $st.VerticalAlignment = 'Center'; [void]$foot.Children.Add($st)
    $L.SumText = $st; $L.SaveBtn = $bsv
    $fb = New-IpBorder -Child $foot -Bg $script:Col.Surface -BorderColor $script:Col.Line -Thickness '0,1,0,0' -Padding '20,12'
    [Windows.Controls.Grid]::SetRow($fb, 1); [void]$grid.Children.Add($fb)
    $w.Content = $grid
    Update-IpLangFooter
    # Po překreslení zůstat na stejném místě (ne skok nahoru při každém řádku průběhu).
    $L.ScrollTo = $off
    if ($off) { [void]$sv.Dispatcher.BeginInvoke([Windows.Threading.DispatcherPriority]::Loaded, [Action] { if ($script:S.L.Scroll) { $script:S.L.Scroll.ScrollToVerticalOffset($script:S.L.ScrollTo) } }) }
}

function Start-IpLangFind {
    $L = $script:S.L; $q = ([string]$L.Query).Trim()
    if ($L.Searching) { return }
    if (-not $L.Data) { Show-IpToast 'Počkejte, až se načte seznam uživatelů.'; return }
    if ($q.Length -lt 2) { Show-IpToast 'Zadejte aspoň 2 znaky jména nebo loginu.'; return }
    $L.Searching = $true; $L.FindError = ''
    Start-IpJob -Kind 'langfind' -Script $script:LangFindJob -Params @{ Languages = $L.Data.Languages; Query = $q; Queue = $script:S.Queue }
    Update-IpLangWindow
}

#endregion

#region Záloha uživatele (doplňkové okno z horní lišty)

$script:BkUsersJob = {
    param($Queue)
    try { $Queue.Enqueue([pscustomobject]@{ Kind = 'bkusers'; Users = @(Get-IpBackupUsers); Error = '' }) }
    catch { $Queue.Enqueue([pscustomobject]@{ Kind = 'bkusers'; Users = @(); Error = $_.Exception.Message }) }
}
$script:BkItemsJob = {
    param($Sid, $ProfilePath, [bool] $NoSize, $Queue)
    try { $Queue.Enqueue([pscustomobject]@{ Kind = 'bkitems'; Sid = $Sid; NoSize = $NoSize; Items = @(Get-IpBackupItems -Sid $Sid -ProfilePath $ProfilePath -NoSize:$NoSize); Error = '' }) }
    catch { $Queue.Enqueue([pscustomobject]@{ Kind = 'bkitems'; Sid = $Sid; NoSize = $NoSize; Items = @(); Error = $_.Exception.Message }) }
}
$script:BkListJob = {
    param($Root, $Single, $Queue)
    try {
        $list = if ($Single) { @(Read-IpBackupManifest -Path $Single) } else { @(Get-IpBackups -Root $Root) }
        $Queue.Enqueue([pscustomobject]@{ Kind = 'bklist'; Root = $Root; Single = $Single; Backups = $list; Error = '' })
    }
    catch { $Queue.Enqueue([pscustomobject]@{ Kind = 'bklist'; Root = $Root; Single = $Single; Backups = @(); Error = $_.Exception.Message }) }
}
$script:BkRunJob = {
    param($Settings, $Sid, $Select, $Target, $Queue, $State, [string[]] $CloseIds)
    if ($CloseIds.Count) {
        try { $n = Stop-IpUserBrowsers -Sid $Sid -Ids $CloseIds; $Queue.Enqueue([pscustomobject]@{ Kind = 'bklog'; Level = 'Info'; Message = "Prohlížeče zavřeny ($n procesů)." }) }
        catch { $Queue.Enqueue([pscustomobject]@{ Kind = 'bklog'; Level = 'Warning'; Message = "Prohlížeče nejde zavřít: $($_.Exception.Message)" }) }
    }
    Invoke-IpUserBackup -Settings $Settings -Sid $Sid -Select $Select -Target $Target -Queue $Queue -State $State
}
$script:BkRestoreJob = {
    param($Settings, $Path, $Sid, $Ids, $Queue, $State, [string[]] $CloseIds)
    if ($CloseIds.Count) {
        try { $n = Stop-IpUserBrowsers -Sid $Sid -Ids $CloseIds; $Queue.Enqueue([pscustomobject]@{ Kind = 'bklog'; Level = 'Info'; Message = "Prohlížeče zavřeny ($n procesů)." }) }
        catch { $Queue.Enqueue([pscustomobject]@{ Kind = 'bklog'; Level = 'Warning'; Message = "Prohlížeče nejde zavřít: $($_.Exception.Message)" }) }
    }
    Invoke-IpUserRestore -Settings $Settings -BackupPath $Path -Sid $Sid -Ids $Ids -Queue $Queue -State $State
}

function Get-IpBkPrefFile { return Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'InstalaceProgramu\zaloha-cil.txt' }
function Get-IpBkRememberedTarget {
    # Naposledy použitý cíl (jen pohodlí pro toho, kdo zálohuje), jinak backupRoot ze settings.json.
    try { $f = Get-IpBkPrefFile; if (Test-Path -LiteralPath $f) { $t = ([IO.File]::ReadAllText($f)).Trim(); if ($t) { return $t } } } catch { }
    return [string]$script:S.Settings.BackupRoot
}
function Save-IpBkRememberedTarget { param([string] $Path)
    try { $f = Get-IpBkPrefFile; [void](New-Item -ItemType Directory -Path (Split-Path -Parent $f) -Force); [IO.File]::WriteAllText($f, $Path) } catch { }
}

function Get-IpBkUser { param([string] $Sid) return @($script:S.B.Users | Where-Object Sid -eq $Sid) | Select-Object -First 1 }
function Test-IpBkAllowed { param($U) return [bool]($U -and ($script:S.IsAdmin -or $U.Self)) }
function Get-IpBkItemSize { param($Item, [string] $Mode)
    if ($Item.Group -eq 'browser' -and $Mode -eq 'bookmarks') { return [long]$Item.BookmarkSize }
    return [long]$Item.Size
}
function Get-IpBkSizeText { param($Item, [string] $Mode, [bool] $Loading)
    $s = Get-IpBkItemSize $Item $Mode
    if ($s -lt 0) { if ($Loading) { return 'počítám…' } return '' }
    return $(if ($Item.Partial) { 'víc než ' } else { '' }) + (Format-IpSize $s)
}

function Select-IpFolder { param([string] $Start, [string] $Text)
    Add-Type -AssemblyName System.Windows.Forms
    $d = New-Object Windows.Forms.FolderBrowserDialog
    $d.Description = $Text; $d.ShowNewFolderButton = $true
    try { if ($Start -and ($Start -notlike '\\*' -or (Get-IpState 'nas') -in @('ok', 'warn')) -and (Test-Path -LiteralPath $Start)) { $d.SelectedPath = $Start } } catch { }
    try { if ($d.ShowDialog() -eq [Windows.Forms.DialogResult]::OK) { return $d.SelectedPath } } finally { $d.Dispose() }
    return ''
}

function Show-IpBkConfirm {
    # Buttons: @( @(hodnota, text, 'Primary'|'Btn'|'Danger'), ... ). Vrací hodnotu tlačítka, nebo $null (Zpět / Esc).
    param([string] $Title, [string[]] $Lines, [object[]] $Buttons, [string] $Icon = 'warn', $Owner = $script:S.B.Win, [string] $WindowTitle = 'Záloha uživatele', [string] $CancelText = 'Zpět', [double] $Width = 640)
    $w = New-Object Windows.Window
    $w.Title = $WindowTitle; $w.Owner = $Owner; $w.WindowStartupLocation = 'CenterOwner'; $w.SizeToContent = 'Height'; $w.Width = $Width; $w.ResizeMode = 'NoResize'
    $w.FontFamily = 'Segoe UI'; $w.FontSize = 13.5; $w.Background = Get-IpBrush $script:Col.Surface
    $p = New-IpPanel -Margin '22,20,22,20'
    $h = New-IpPanel 'Horizontal'; [void]$h.Children.Add((New-IpStateIcon $Icon 24)); [void]$h.Children.Add((New-IpText $Title 17 'Bold' -Wrap -Margin '10,0,0,0')); [void]$p.Children.Add($h)
    $first = $true
    foreach ($l in $Lines) { [void]$p.Children.Add((New-IpText $l 13.5 'Normal' $(if ($first) { '' } else { $script:Col.Muted }) -Wrap -Margin $(if ($first) { '0,12,0,4' } else { '6,3,0,0' }))); $first = $false }
    $acts = New-IpPanel 'Horizontal' '0,18,0,0'; $acts.HorizontalAlignment = 'Right'
    $w.Tag = $null
    foreach ($b in $Buttons) {
        $st = if ($b[2] -eq 'Danger') { 'Primary' } else { $b[2] }
        $bt = New-IpButton $b[1] $st $b[0] '0,0,8,0'
        if ($b[2] -eq 'Danger') { $bt.Background = Get-IpBrush $script:Col.Err; $bt.BorderBrush = Get-IpBrush $script:Col.Err }
        $bt.Add_Click({ param($s, $e) $win = [Windows.Window]::GetWindow($s); $win.Tag = $s.Tag; $win.DialogResult = $true })
        [void]$acts.Children.Add($bt)
    }
    $no = New-IpButton $CancelText 'Btn' $null; $no.IsCancel = $true; [void]$acts.Children.Add($no); [void]$p.Children.Add($acts)
    $w.Content = $p
    if (-not [bool]$w.ShowDialog()) { return $null }
    return $w.Tag
}

# Export / import hesel pro každý prohlížeč (adresa se vloží do adresního řádku prohlížeče).
$script:PwGuide = @(
    [pscustomobject]@{ Id = 'chrome'; Name = 'Google Chrome'; Exe = 'chrome.exe'; ExportUrl = 'chrome://password-manager/settings'; Export = 'Exportovat hesla → Stáhnout soubor → uložit na Plochu (např. hesla-chrome.csv)'; ImportUrl = 'chrome://password-manager/settings'; Import = 'Importovat hesla → Vybrat soubor → CSV z Plochy' }
    [pscustomobject]@{ Id = 'edge'; Name = 'Microsoft Edge'; Exe = 'msedge.exe'; ExportUrl = 'edge://settings/passwords'; Export = '⋯ (Další akce) u Uložená hesla → Exportovat hesla → uložit na Plochu (hesla-edge.csv)'; ImportUrl = 'edge://settings/importData'; Import = 'Importovat z: Soubor s hesly (CSV) → vybrat soubor z Plochy' }
    [pscustomobject]@{ Id = 'brave'; Name = 'Brave'; Exe = 'brave.exe'; ExportUrl = 'brave://password-manager/settings'; Export = 'Exportovat hesla → Stáhnout soubor → uložit na Plochu (hesla-brave.csv)'; ImportUrl = 'brave://password-manager/settings'; Import = 'Importovat hesla → Vybrat soubor → CSV z Plochy' }
    [pscustomobject]@{ Id = 'opera'; Name = 'Opera'; Exe = 'opera.exe'; ExportUrl = 'opera://settings/passwords'; Export = '⋮ u Uložená hesla → Exportovat hesla → uložit na Plochu (hesla-opera.csv)'; ImportUrl = 'opera://settings/passwords'; Import = '⋮ u Uložená hesla → Importovat → CSV z Plochy' }
    [pscustomobject]@{ Id = 'firefox'; Name = 'Mozilla Firefox'; Exe = 'firefox.exe'; ExportUrl = 'about:logins'; Export = '⋯ (vpravo nahoře) → Exportovat hesla → uložit na Plochu (hesla-firefox.csv)'; ImportUrl = 'about:logins'; Import = '⋯ (vpravo nahoře) → Importovat ze souboru → CSV z Plochy' }
)

function Find-IpBrowserExe { param([string] $Exe)
    # Cesta k prohlížeči z registru App Paths (Windows 10 i 11; instalace pro všechny i jen pro uživatele).
    foreach ($root in 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths', 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\App Paths') {
        try { $v = [string](Get-ItemProperty -LiteralPath "$root\$Exe" -ErrorAction Stop).'(default)'; $v = $v.Trim('"'); if ($v -and (Test-Path -LiteralPath $v)) { return $v } } catch { }
    }
    return ''
}

function New-IpPwGuide {
    # Návod na export (před zálohou) nebo import (po obnově) hesel pro prohlížeče uživatele.
    param([string[]] $Ids, [ValidateSet('export', 'import')] [string] $Mode, [bool] $CanOpen, [string] $Margin = '0')
    $p = New-IpPanel -Margin '14,12,14,12'
    if ($Mode -eq 'export') {
        [void]$p.Children.Add((New-IpText 'Hesla prohlížečů – export do CSV (doporučeno)' 15 'Bold' $script:Col.Warn))
        [void]$p.Children.Add((New-IpText 'Hesla Chrome / Edge / Brave / Opera šifruje Windows klíčem účtu. Záloha celého profilu je přenese jen do STEJNÉHO doménového účtu a ani tam to není zaručené – novější verze prohlížečů vážou šifrování i na počítač. Jistá cesta pro všechny prohlížeče: PŘED zálohou exportovat hesla do souboru CSV na Plochu uživatele. Záloha ho vezme s sebou a na novém PC se hesla naimportují (karta Obnovit ze zálohy). Firefox přenese hesla i se zálohou profilu – export je u něj jen pojistka.' 13 'Normal' '' -Wrap -Margin '0,4,0,8'))
        [void]$p.Children.Add((New-IpText 'Export dělá uživatel ve svém prohlížeči (prohlížeč si může vyžádat heslo / PIN Windows). Adresu vložte do adresního řádku prohlížeče.' 12.5 'Normal' $script:Col.Muted -Wrap -Margin '0,0,0,6'))
    }
    else {
        [void]$p.Children.Add((New-IpText 'Hesla prohlížečů – import z CSV' 15 'Bold' $script:Col.Accent))
        [void]$p.Children.Add((New-IpText 'Pokud uživatel před zálohou exportoval hesla do CSV (na Plochu), po obnovení Plochy je naimportujte – uživatel ve svém prohlížeči na tomto PC. Platí i když se hesla z profilu nepřenesla (jiný účet, novější prohlížeč).' 13 'Normal' '' -Wrap -Margin '0,4,0,8'))
    }
    foreach ($g in @($script:PwGuide | Where-Object { $Ids -contains $_.Id })) {
        $url = if ($Mode -eq 'export') { $g.ExportUrl } else { $g.ImportUrl }
        $how = if ($Mode -eq 'export') { $g.Export } else { $g.Import }
        $row = New-Object Windows.Controls.Grid; $row.Margin = '0,5,0,5'
        foreach ($wd in @('150', '*', 'Auto')) { $cd = New-Object Windows.Controls.ColumnDefinition; $cd.Width = $wd; $row.ColumnDefinitions.Add($cd) }
        $n = New-IpText $g.Name 13.5 'SemiBold'; [void]$row.Children.Add($n)
        $c2 = New-IpPanel; $c2.Margin = '8,0,8,0'; [Windows.Controls.Grid]::SetColumn($c2, 1)
        $tb = New-Object Windows.Controls.TextBox; $tb.Text = $url; $tb.IsReadOnly = $true; $tb.FontFamily = 'Consolas'; $tb.FontSize = 12.5; $tb.BorderThickness = '0'; $tb.Background = [Windows.Media.Brushes]::Transparent; $tb.Padding = '0'
        $tb.ToolTip = 'Označte a zkopírujte (Ctrl+C), vložte do adresního řádku prohlížeče.'
        [void]$c2.Children.Add($tb); [void]$c2.Children.Add((New-IpText $how 12.5 'Normal' $script:Col.Muted -Wrap))
        [void]$row.Children.Add($c2)
        $ob = New-IpButton 'Otevřít' 'Btn' @($g.Exe, $url, $g.Name) '' '10,3'; $ob.VerticalAlignment = 'Top'; [Windows.Controls.Grid]::SetColumn($ob, 2)
        $ob.IsEnabled = $CanOpen
        $ob.ToolTip = if ($CanOpen) { "Otevře $($g.Name) na této stránce (pod vaším účtem)." } else { 'Jen pro vlastní účet – jinému uživateli prohlížeč pod jeho účtem otevřít nejde. Ať adresu vloží do svého prohlížeče sám.' }
        $ob.Add_Click({ param($s, $e) Invoke-IpSafe {
                $exe = Find-IpBrowserExe ([string]$s.Tag[0])
                if (-not $exe) { Show-IpToast "$($s.Tag[2]) se nepodařilo najít – zkopírujte adresu a vložte ji do prohlížeče."; return }
                Start-Process -FilePath $exe -ArgumentList ([string]$s.Tag[1]) } })
        [void]$row.Children.Add($ob)
        [void]$p.Children.Add((New-IpBorder -Child $row -BorderColor $script:Col.Line2 -Thickness '0,1,0,0'))
    }
    [void]$p.Children.Add((New-IpText 'Soubor CSV obsahuje hesla v čitelné podobě. Po importu na novém PC ho smažte z Plochy i ze zálohy (složka Plocha ve složce zálohy na NAS).' 12.5 'SemiBold' $script:Col.Err -Wrap -Margin '0,8,0,0'))
    $bg = if ($Mode -eq 'export') { $script:Col.WarnSoft } else { $script:Col.Surface }
    return (New-IpBorder -Child $p -Bg $bg -BorderColor $script:Col.Line -Thickness '1' -Radius 10 -Margin $Margin)
}

function Start-IpBkUsers {
    $B = $script:S.B
    if (@($script:S.Jobs | Where-Object Kind -eq 'bkusers').Count) { return }
    $B.UsersLoading = $true
    Start-IpJob -Kind 'bkusers' -Script $script:BkUsersJob -Params @{ Queue = $script:S.Queue }
}
function Start-IpBkItems { param([string] $Sid, [bool] $NoSize = $false)
    $B = $script:S.B; $u = Get-IpBkUser $Sid; if (-not $u) { return }
    $key = "$Sid|$NoSize"
    if ($B.ItemsLoading.Contains($key)) { return }
    [void]$B.ItemsLoading.Add($key)
    Start-IpJob -Kind 'bkitems' -Script $script:BkItemsJob -Params @{ Sid = $Sid; ProfilePath = $u.ProfilePath; NoSize = $NoSize; Queue = $script:S.Queue }
}
function Start-IpBkList { param([string] $Single = '')
    $B = $script:S.B
    if ($B.ListLoading) { return }
    $root = ([string]$B.RRoot).Trim().TrimEnd('\')
    if (-not $Single -and -not $root) { $B.Backups = @(); $B.ListError = 'Zadejte nebo vyberte složku se zálohami.'; return }
    $B.ListLoading = $true; $B.ListError = ''
    Start-IpJob -Kind 'bklist' -Script $script:BkListJob -Params @{ Root = $root; Single = $Single; Queue = $script:S.Queue }
}

function Select-IpBkUser { param([string] $Sid)
    $B = $script:S.B
    $B.Sid = $Sid
    if (-not $B.Items.ContainsKey($Sid)) { Start-IpBkItems -Sid $Sid }
}
function Select-IpBkRestoreUser { param([string] $Sid)
    $B = $script:S.B
    $B.RSid = $Sid
    if ($Sid -and -not $B.Paths.ContainsKey($Sid)) { Start-IpBkItems -Sid $Sid -NoSize $true }
}
function Select-IpBkBackup { param([string] $Path)
    $B = $script:S.B
    $B.Pick = $Path; $B.RSel.Clear()
    $bk = @($B.Backups | Where-Object Path -eq $Path)[0]
    if (-not $bk) { return }
    foreach ($i in @($bk.Items)) { if ([string]$i.Id -ne 'dpapi') { [void]$B.RSel.Add([string]$i.Id) } }
    # cílový uživatel: stejný účet jako v záloze, jinak stejné jméno, jinak přihlášený / vy
    $allowed = @($B.Users | Where-Object { Test-IpBkAllowed $_ })
    $t = @($allowed | Where-Object Sid -eq $bk.Sid)[0]
    if (-not $t) { $t = @($allowed | Where-Object { $_.Short -eq $bk.Short })[0] }
    if (-not $t -and $script:S.User) { $t = @($allowed | Where-Object Sid -eq $script:S.User.Sid)[0] }
    if (-not $t) { $t = @($allowed | Where-Object Self)[0] }
    if ($t) { Select-IpBkRestoreUser $t.Sid }
}

function Show-IpBackupWindow { param([string] $Tab = '')
    $B = $script:S.B
    if ($Tab) { $B.Tab = $Tab }
    if ($B.Win) { $B.Win.Activate() | Out-Null; return }
    $w = New-Object Windows.Window
    $w.Title = 'Záloha uživatele'; $w.Owner = $script:S.Win; $w.WindowStartupLocation = 'CenterOwner'
    $wa = [Windows.SystemParameters]::WorkArea; $w.Width = [Math]::Min(1180, $wa.Width - 60); $w.Height = $wa.Height - 60
    $w.Background = Get-IpBrush $script:Col.Bg; $w.FontFamily = 'Segoe UI'; $w.FontSize = 13.5
    $w.Add_KeyDown({ param($s, $e) if ($e.Key -eq 'Escape') { $s.Close() } })
    $w.Add_Closed({
            $B = $script:S.B; $B.Win = $null; $B.ProgBar = $null; $B.ProgText = $null
            if (-not $B.Busy) { $B.Done = $null; $B.Log.Clear(); $B.ItemState = [ordered]@{}; $B.Prog = $null; $B.Items = @{}; $B.Paths = @{} }
        })
    Set-IpOffscreen $w
    $B.Win = $w
    if (-not $B.Target) { $B.Target = Get-IpBkRememberedTarget }
    if (-not $B.RRoot) { $B.RRoot = $B.Target }
    if (-not $B.Users -and -not $B.UsersLoading) { Start-IpBkUsers }
    elseif ($B.Sid -and -not $B.Items.ContainsKey($B.Sid)) { Start-IpBkItems -Sid $B.Sid }
    if ($B.RSid -and -not $B.Paths.ContainsKey($B.RSid)) { Start-IpBkItems -Sid $B.RSid -NoSize $true }
    if ($B.Tab -eq 'restore' -and $null -eq $B.Backups) { Start-IpBkList }
    try { Update-IpBackupWindow; [void]$w.ShowDialog() } catch { if (-not $w.IsVisible) { $script:S.B.Win = $null }; throw }
}

function New-IpBkHead { param([string] $Num, [string] $Text, [string] $Margin = '0,20,0,8')
    $h = New-IpPanel 'Horizontal' $Margin
    $c = New-IpText $Num 12 'Bold' '#FFFFFF'; $c.HorizontalAlignment = 'Center'; $c.VerticalAlignment = 'Center'
    $o = New-IpBorder -Child $c -Bg $script:Col.Accent -Radius 11; $o.Width = 22; $o.Height = 22
    [void]$h.Children.Add($o); $t = New-IpText $Text 16 'Bold' -Margin '10,0,0,0'; $t.VerticalAlignment = 'Center'; [void]$h.Children.Add($t)
    return $h
}
function New-IpBkNote { param([string] $Text, [string] $Kind = 'info', [string] $Margin = '0,0,0,10')
    $fg = @{ info = ''; warn = $script:Col.Warn; err = $script:Col.Err }[$Kind]
    $bg = @{ info = $script:Col.Surface2; warn = $script:Col.WarnSoft; err = $script:Col.ErrSoft }[$Kind]
    $b = New-IpBorder -Child (New-IpText $Text 13 'Normal' $fg -Wrap) -Bg $bg -Radius 8 -Padding '12,10' -Margin $Margin
    if ($Kind -eq 'info') { $b.BorderBrush = Get-IpBrush $script:Col.Line2; $b.BorderThickness = '1' }
    return $b
}
function New-IpBkUserCell { param($U)
    $c = New-IpPanel
    [void]$c.Children.Add((New-IpText ($U.Name + $(if ($U.Self) { '  (vy)' } else { '' })) 14 'SemiBold' -Wrap))
    $chips = New-IpPanel 'Horizontal' '0,3,0,0'
    switch ($U.Kind) {
        'domain' { [void]$chips.Children.Add((New-IpChip 'DOMÉNOVÝ' $script:Col.Accent $script:Col.AccentSoft)) }
        'local' { [void]$chips.Children.Add((New-IpChip 'MÍSTNÍ' $script:Col.Muted $script:Col.Surface2)) }
        'aad' { [void]$chips.Children.Add((New-IpChip 'ENTRA ID' $script:Col.Accent $script:Col.AccentSoft)) }
    }
    if ($U.LoggedOn) { [void]$chips.Children.Add((New-IpChip 'PŘIHLÁŠEN' $script:Col.Ok $script:Col.OkSoft)) }
    [void]$c.Children.Add($chips)
    return $c
}

function Update-IpBkProgress {
    # Jen průběh (časté události) – bez překreslení celého okna.
    $B = $script:S.B; $pg = $B.Prog
    if (-not $B.ProgBar -or -not $pg) { return }
    if ([long]$pg.Total -gt 0) { $B.ProgBar.IsIndeterminate = $false; $B.ProgBar.Value = [Math]::Min(100, 100.0 * [long]$pg.Done / [long]$pg.Total) }
    else { $B.ProgBar.IsIndeterminate = $true }
    $of = if ([long]$pg.Total -gt 0) { " z $(Format-IpSize ([long]$pg.Total))" } else { '' }
    $f = if ($pg.File) { "  ·  $([IO.Path]::GetFileName([string]$pg.File))" } else { '' }
    $B.ProgText.Text = "$($pg.Name)  ·  celkem $(Format-IpSize ([long]$pg.Done))$of$f"
}

function Add-IpBkProgressBlock { param($Panel)
    # Průběh a výsledek (záloha i obnova).
    $B = $script:S.B
    if (-not ($B.Busy -or $B.Done -or $B.Log.Count)) { return }
    [void]$Panel.Children.Add((New-IpText $(if ($B.Busy) { if ($B.Op -eq 'backup') { 'Probíhá záloha' } else { 'Probíhá obnova' } } else { 'Výsledek' }) 16 'Bold' -Margin '0,0,0,6'))
    $rp = New-IpPanel -Margin '14,12,14,12'
    if ($B.Busy) {
        $pt = New-IpText 'Připravuji…' 12.5 'Normal' $script:Col.Muted -Wrap -Margin '0,0,0,6'
        $pb = New-Object Windows.Controls.ProgressBar; $pb.Height = 8; $pb.Foreground = Get-IpBrush $script:Col.Accent; $pb.Background = Get-IpBrush $script:Col.Surface2; $pb.BorderThickness = '0'; $pb.IsIndeterminate = $true; $pb.Margin = '0,0,0,10'
        [void]$rp.Children.Add($pt); [void]$rp.Children.Add($pb); $B.ProgText = $pt; $B.ProgBar = $pb
        Update-IpBkProgress
    }
    else { $B.ProgBar = $null; $B.ProgText = $null }
    foreach ($k in @($B.ItemState.Keys)) {
        $st = $B.ItemState[$k]
        $ic = switch ($st[0]) { 'ok' { 'ok' } 'warn' { 'warn' } 'err' { 'err' } 'run' { 'run' } 'cancel' { 'warn' } default { 'na' } }
        $h = New-IpPanel 'Horizontal' '0,0,0,6'; [void]$h.Children.Add((New-IpStateIcon $ic 20))
        $tp = New-IpPanel -Margin '8,1,0,0'; [void]$tp.Children.Add((New-IpText $st[1] 13.5 'SemiBold' -Wrap))
        if ($st[2]) { [void]$tp.Children.Add((New-IpText $st[2] 12.5 'Normal' $(if ($ic -eq 'err') { $script:Col.Err } elseif ($ic -eq 'warn') { $script:Col.Warn } else { $script:Col.Muted }) -Wrap)) }
        [void]$h.Children.Add($tp); [void]$rp.Children.Add($h)
    }
    if ($B.Done) {
        foreach ($x in @($B.Done.Results | Where-Object { $_.Result -eq 'err' -and -not $_.Id })) { [void]$rp.Children.Add((New-IpText "Nedokončeno: $($x.Message)" 13 'SemiBold' $script:Col.Err -Wrap)) }
        $bad = @($B.Done.Results | Where-Object { $_.Result -eq 'err' }).Count
        $warn = @($B.Done.Results | Where-Object { $_.Result -in @('warn', 'cancel') }).Count
        $msg = if ($bad) { "$bad $(Get-IpPlural $bad 'položka selhala' 'položky selhaly' 'položek selhalo') – podrobnosti výše a v logu." } elseif ($warn) { 'Hotovo s upozorněním – podrobnosti výše.' } else { 'Hotovo.' }
        [void]$rp.Children.Add((New-IpText $msg 13.5 'SemiBold' $(if ($bad) { $script:Col.Err } elseif ($warn) { $script:Col.Warn } else { $script:Col.Ok }) -Wrap -Margin '0,6,0,0'))
        if ($B.Done.Path) {
            $ob = New-IpButton $(if ($B.Done.Op -eq 'backup') { 'Otevřít složku zálohy' } else { 'Otevřít zálohu' }) 'Btn' $B.Done.Path '0,10,0,0' '12,5'; $ob.HorizontalAlignment = 'Left'
            $ob.Add_Click({ param($s, $e) Invoke-IpSafe { if (Test-Path -LiteralPath $s.Tag) { Start-Process explorer.exe -ArgumentList "`"$($s.Tag)`"" } else { Show-IpToast 'Složka není dostupná.' } } })
            [void]$rp.Children.Add($ob)
        }
    }
    if ($B.Log.Count) {
        $ex = New-Object Windows.Controls.Expander; $ex.Header = 'Podrobný průběh'; $ex.Margin = '0,10,0,0'; $ex.IsExpanded = [bool]$B.LogOpen
        $ex.Add_Expanded({ $script:S.B.LogOpen = $true }); $ex.Add_Collapsed({ $script:S.B.LogOpen = $false })
        $lp = New-IpPanel -Margin '0,6,0,0'
        foreach ($x in @($B.Log | Select-Object -Last 60)) {
            $col = switch ($x.Level) { 'Error' { $script:Col.Err } 'Warning' { $script:Col.Warn } 'Success' { $script:Col.Ok } default { $script:Col.Muted } }
            [void]$lp.Children.Add((New-IpText $x.Message 12.5 'Normal' $col -Wrap -Margin '0,1,0,0'))
        }
        $ex.Content = $lp; [void]$rp.Children.Add($ex)
    }
    [void]$Panel.Children.Add((New-IpBorder -Child $rp -Bg $script:Col.Surface -BorderColor $script:Col.Line -Thickness '1' -Radius 10 -Margin '0,0,0,16'))
}

function Add-IpBkBackupTab { param($d)
    $B = $script:S.B
    [void]$d.Children.Add((New-IpBkNote 'Zkopíruje data uživatele do složky na NAS (nebo na disk / USB): plochu, dokumenty, stažené soubory a profily prohlížečů. Na novém počítači je pak obnovíte na kartě Obnovit ze zálohy. Na původním PC se nic nemaže ani nemění.'))
    if (-not $script:S.IsAdmin) { [void]$d.Children.Add((New-IpBkNote 'Aplikace neběží jako správce – zálohovat jde jen váš vlastní profil. Profily ostatních zálohuje IT (aplikace spuštěná jako správce).' 'warn')) }

    # 1 uživatel
    [void]$d.Children.Add((New-IpBkHead '1' 'Vyberte uživatele' '0,8,0,8'))
    if ($B.Error) { [void]$d.Children.Add((New-IpBkNote "Seznam uživatelů nejde načíst: $($B.Error)" 'err')) }
    $tbl = New-IpPanel
    if (-not $B.Users) { [void]$tbl.Children.Add((New-IpText $(if ($B.UsersLoading) { 'Načítám uživatele počítače…' } else { 'Na počítači nejsou žádné uživatelské profily.' }) 13 'Normal' $script:Col.Muted -Margin '14,12,14,12')) }
    foreach ($u in @($B.Users)) {
        $ok = Test-IpBkAllowed $u
        $g = New-Object Windows.Controls.Grid; $g.Margin = '10,9,14,9'
        foreach ($wd in @('34', '2*', '3*')) { $cd = New-Object Windows.Controls.ColumnDefinition; $cd.Width = $wd; $g.ColumnDefinitions.Add($cd) }
        $rb = New-Object Windows.Controls.RadioButton; $rb.GroupName = 'bkuser'; $rb.Tag = $u.Sid; $rb.VerticalAlignment = 'Top'; $rb.Margin = '4,3,0,0'
        $rb.IsChecked = $u.Sid -eq $B.Sid; $rb.IsEnabled = $ok -and -not $B.Busy
        if (-not $ok) { $rb.ToolTip = 'Bez práv správce jen vlastní profil.' }
        $rb.Add_Checked({ param($s, $e) Invoke-IpSafe { if ($script:S.B.Sid -ne [string]$s.Tag) { Select-IpBkUser ([string]$s.Tag); Update-IpBackupWindow } } })
        [void]$g.Children.Add($rb)
        $c1 = New-IpBkUserCell $u; [Windows.Controls.Grid]::SetColumn($c1, 1); [void]$g.Children.Add($c1)
        $c2 = New-IpPanel; $c2.Margin = '12,0,0,0'; [Windows.Controls.Grid]::SetColumn($c2, 2)
        [void]$c2.Children.Add((New-IpText $u.ProfilePath 12.5 'Normal' '' -Font 'Consolas' -Wrap))
        if ($u.LastUse) { [void]$c2.Children.Add((New-IpText ("Naposledy přihlášen {0:d. M. yyyy}" -f $u.LastUse) 12 'Normal' $script:Col.Muted)) }
        [void]$g.Children.Add($c2)
        $row = New-IpBorder -Child $g -BorderColor $script:Col.Line2 -Thickness '0,1,0,0' -Bg $(if ($u.Sid -eq $B.Sid) { '#F2F9FA' } else { 'Transparent' })
        if (-not $ok) { $row.Opacity = 0.55 }
        [void]$tbl.Children.Add($row)
    }
    [void]$d.Children.Add((New-IpBorder -Child $tbl -Bg $script:Col.Surface -BorderColor $script:Col.Line -Thickness '1' -Radius 10 -Padding '0,0,0,2'))

    # 2 co zálohovat
    [void]$d.Children.Add((New-IpBkHead '2' 'Co zálohovat'))
    $u = Get-IpBkUser $B.Sid
    if (-not $u) { [void]$d.Children.Add((New-IpText 'Nejdřív vyberte uživatele.' 13 'Normal' $script:Col.Muted -Margin '4,0,0,0')) }
    else {
        $entry = $B.Items[$B.Sid]
        $loading = $B.ItemsLoading.Contains("$($B.Sid)|False")
        if (-not $entry) { [void]$d.Children.Add((New-IpText 'Zjišťuji složky uživatele, prohlížeče a velikosti… (u velkých profilů to může trvat i minutu)' 13 'Normal' $script:Col.Muted -Margin '4,0,0,0')) }
        else {
            if ($entry.Error) { [void]$d.Children.Add((New-IpBkNote "Složky nejde zjistit: $($entry.Error)" 'err')) }
            $sel = $B.SelBy[$B.Sid]
            $tbl = New-IpPanel
            $hg = New-Object Windows.Controls.Grid; $hg.Margin = '14,8,14,4'
            $i = 0; foreach ($x in @(@('230', 'POLOŽKA'), @('*', 'ODKUD'), @('300', 'CO ZKOPÍROVAT'), @('110', 'VELIKOST'))) {
                $cd = New-Object Windows.Controls.ColumnDefinition; $cd.Width = $x[0]; $hg.ColumnDefinitions.Add($cd)
                $t = New-IpText $x[1] 11 'SemiBold' $script:Col.Muted; [Windows.Controls.Grid]::SetColumn($t, $i); if ($i -gt 0) { $t.Margin = '12,0,0,0' }; [void]$hg.Children.Add($t); $i++
            }
            [void]$tbl.Children.Add($hg)
            $hasBrowser = $false
            foreach ($it in @($entry.Items)) {
                $mode = if ($sel.ContainsKey($it.Id)) { [string]$sel[$it.Id] } else { '' }
                $g = New-Object Windows.Controls.Grid; $g.Margin = '14,8,14,8'
                foreach ($wd in @('230', '*', '300', '110')) { $cd = New-Object Windows.Controls.ColumnDefinition; $cd.Width = $wd; $g.ColumnDefinitions.Add($cd) }
                $c1 = New-IpPanel
                [void]$c1.Children.Add((New-IpText $it.Name 14 'SemiBold'))
                $chips = New-IpPanel 'Horizontal' '0,3,0,0'
                if ($it.Group -eq 'folder' -and -not $it.Exists) { [void]$chips.Children.Add((New-IpChip 'NEEXISTUJE' $script:Col.Muted $script:Col.Surface2)) }
                if ($it.Remote) { [void]$chips.Children.Add((New-IpChip 'NA SERVERU' $script:Col.Muted $script:Col.Surface2 'Složka je přesměrovaná na server – data jsou zálohovaná tam, není třeba je kopírovat.')) }
                if ($it.OneDrive) { [void]$chips.Children.Add((New-IpChip 'ONEDRIVE' $script:Col.Accent $script:Col.AccentSoft 'Složka se synchronizuje s OneDrive. Zkopírují se soubory uložené v PC; soubory jen v cloudu se nekopírují (jsou v OneDrive).')) }
                if ($it.Running) { [void]$chips.Children.Add((New-IpChip 'SPUŠTĚNÝ' $script:Col.Warn $script:Col.WarnSoft 'Prohlížeč je spuštěný. Před zálohou ho aplikace nabídne zavřít – otevřené soubory (hesla, historie) by nešly zkopírovat.')) }
                if ($chips.Children.Count) { [void]$c1.Children.Add($chips) }
                [void]$g.Children.Add($c1)
                $c2 = New-IpPanel; $c2.Margin = '12,0,0,0'; [Windows.Controls.Grid]::SetColumn($c2, 1)
                [void]$c2.Children.Add((New-IpText $it.Path 12 'Normal' $script:Col.Muted -Font 'Consolas' -Wrap))
                if (@($it.Profiles).Count) { [void]$c2.Children.Add((New-IpText ("Profily: " + (@($it.Profiles) -join ', ')) 12.5 'Normal' '' -Wrap -Margin '0,2,0,0')) }
                [void]$g.Children.Add($c2)
                $canUse = $it.Exists -and -not $it.Remote -and -not $B.Busy
                if ($it.Group -eq 'folder') {
                    $hasFolder = $true
                    $ch = New-Object Windows.Controls.CheckBox; $ch.Content = 'zálohovat celou složku'; $ch.Tag = $it.Id; $ch.IsChecked = [bool]$mode; $ch.IsEnabled = $canUse; $ch.VerticalAlignment = 'Top'; $ch.Margin = '12,2,0,0'
                    $ch.Add_Click({ param($s, $e) Invoke-IpSafe { $sel = $script:S.B.SelBy[$script:S.B.Sid]; if ($s.IsChecked) { $sel[[string]$s.Tag] = 'on' } else { [void]$sel.Remove([string]$s.Tag) }; Update-IpBackupWindow } })
                    [Windows.Controls.Grid]::SetColumn($ch, 2); [void]$g.Children.Add($ch)
                }
                else {
                    $hasBrowser = $true
                    $opts = @(, @('', 'Nezálohovat')) + @(, @('bookmarks', 'Jen záložky')) + @(, @('full', 'Celý profil (hesla, historie…)'))
                    $cb = New-IpCombo -Options $opts -Selected $mode -Tag $it.Id -Enabled $canUse -Width 290 -OnChange { param($s, $e) Invoke-IpSafe {
                            $sel = $script:S.B.SelBy[$script:S.B.Sid]; $v = [string]$s.SelectedItem.Tag
                            if ($v) { $sel[[string]$s.Tag] = $v } else { [void]$sel.Remove([string]$s.Tag) }; Update-IpBackupWindow } }
                    $cb.Margin = '12,0,0,0'; [Windows.Controls.Grid]::SetColumn($cb, 2); [void]$g.Children.Add($cb)
                }
                $sz = New-IpText $(if ($mode -or $it.Group -eq 'folder') { Get-IpBkSizeText $it $(if ($mode) { $mode } else { 'full' }) $loading } else { '' }) 13 'SemiBold' $(if ($mode) { '' } else { $script:Col.Muted })
                $sz.HorizontalAlignment = 'Right'; [Windows.Controls.Grid]::SetColumn($sz, 3); [void]$g.Children.Add($sz)
                [void]$tbl.Children.Add((New-IpBorder -Child $g -BorderColor $script:Col.Line2 -Thickness '0,1,0,0' -Bg $(if ($mode) { '#F2F9FA' } else { 'Transparent' })))
            }
            if (-not $hasBrowser) { [void]$tbl.Children.Add((New-IpBorder -Child (New-IpText 'Prohlížeče: u uživatele nejsou data Chrome, Edge, Brave, Opera ani Firefox.' 13 'Normal' $script:Col.Muted -Wrap) -BorderColor $script:Col.Line2 -Thickness '0,1,0,0' -Padding '14,10')) }
            [void]$d.Children.Add((New-IpBorder -Child $tbl -Bg $script:Col.Surface -BorderColor $script:Col.Line -Thickness '1' -Radius 10 -Padding '0,0,0,2'))
            if ($hasBrowser) {
                [void]$d.Children.Add((New-IpText 'Celý profil prohlížeče = záložky, uložená hesla, historie, rozšíření a nastavení (bez mezipaměti). Přihlášení na webech (cookies) se většinou nepřenese – bude potřeba se přihlásit znovu.' 12.5 'Normal' $script:Col.Muted -Wrap -Margin '4,8,0,0'))
                $bids = @($entry.Items | Where-Object Group -eq 'browser' | ForEach-Object Id)
                [void]$d.Children.Add((New-IpPwGuide -Ids $bids -Mode 'export' -CanOpen ([bool]$u.Self) -Margin '0,10,0,0'))
            }
        }
    }

    # 3 kam
    [void]$d.Children.Add((New-IpBkHead '3' 'Kam zálohu uložit'))
    $kp = New-IpPanel -Margin '14,12,14,12'
    $row = New-Object Windows.Controls.DockPanel
    $bp = New-IpPanel 'Horizontal'; [Windows.Controls.DockPanel]::SetDock($bp, 'Right')
    $bb = New-IpButton 'Vybrat složku…' 'Btn' $null '8,0,0,0' '12,5'; $bb.IsEnabled = -not $B.Busy
    $bb.Add_Click({ Invoke-IpSafe { $p = Select-IpFolder -Start $script:S.B.Target -Text 'Kam uložit zálohu uživatele (NAS, disk nebo USB)'; if ($p) { $script:S.B.Target = $p; Update-IpBackupWindow } } })
    [void]$bp.Children.Add($bb)
    if ($script:S.Settings.BackupRoot) {
        $bd = New-IpButton 'Výchozí (NAS)' 'Btn' $null '8,0,0,0' '12,5'; $bd.IsEnabled = -not $B.Busy -and $B.Target -ne $script:S.Settings.BackupRoot
        $bd.ToolTip = $script:S.Settings.BackupRoot
        $bd.Add_Click({ Invoke-IpSafe { $script:S.B.Target = $script:S.Settings.BackupRoot; Update-IpBackupWindow } })
        [void]$bp.Children.Add($bd)
    }
    [void]$row.Children.Add($bp)
    $tb = New-Object Windows.Controls.TextBox; $tb.Padding = '8,5'; $tb.Text = [string]$B.Target; $tb.FontFamily = 'Consolas'; $tb.BorderBrush = Get-IpBrush $script:Col.Line; $tb.IsEnabled = -not $B.Busy
    $tb.Add_TextChanged({ param($s, $e) $script:S.B.Target = $s.Text; Update-IpBkFooter })
    [void]$row.Children.Add($tb); [void]$kp.Children.Add($row)
    $short = if ($u) { $u.Short -replace '[\\/:*?"<>|\s]+', '-' } else { 'uzivatel' }
    $tgt = ([string]$B.Target).Trim().TrimEnd('\')
    [void]$kp.Children.Add((New-IpText $(if ($tgt) { "Vytvoří se složka:  $tgt\$([Environment]::MachineName)_$($short)_<datum-čas>" } else { 'Zadejte cestu nebo klikněte na Vybrat složku. Může to být NAS (\\server\...), jiný disk nebo USB.' }) 12.5 'Normal' $script:Col.Muted -Font $(if ($tgt) { 'Consolas' } else { '' }) -Wrap -Margin '0,8,0,0'))
    [void]$kp.Children.Add((New-IpText 'Záloha obsahuje hesla – přístup k ní se po dokončení omezí na správce, vás a vlastníka dat. Neukládejte ji tam, kam mají přístup ostatní.' 12.5 'Normal' $script:Col.Warn -Wrap -Margin '0,4,0,0'))
    [void]$d.Children.Add((New-IpBorder -Child $kp -Bg $script:Col.Surface -BorderColor $script:Col.Line -Thickness '1' -Radius 10))
}

function Add-IpBkRestoreTab { param($d)
    $B = $script:S.B
    [void]$d.Children.Add((New-IpBkNote 'Nahraje data ze zálohy do profilu uživatele na TOMTO počítači. Uživatel se tu musí aspoň jednou přihlásit (aby měl profil). Novější soubory na tomto PC se nepřepíší. Profil prohlížeče se před obnovou celého profilu jen odloží (přejmenuje na *.pred-obnovou-…), nic se nemaže.'))
    if (-not $script:S.IsAdmin) { [void]$d.Children.Add((New-IpBkNote 'Aplikace neběží jako správce – obnovit jde jen do vašeho vlastního profilu.' 'warn')) }

    # 1 záloha
    [void]$d.Children.Add((New-IpBkHead '1' 'Vyberte zálohu' '0,8,0,8'))
    $kp = New-IpPanel -Margin '14,12,14,12'
    $row = New-Object Windows.Controls.DockPanel
    $bp = New-IpPanel 'Horizontal'; [Windows.Controls.DockPanel]::SetDock($bp, 'Right')
    $bl = New-IpButton $(if ($B.ListLoading) { 'Načítám…' } else { 'Načíst' }) 'Btn' $null '8,0,0,0' '12,5'; $bl.IsEnabled = -not $B.Busy -and -not $B.ListLoading
    $bl.Add_Click({ Invoke-IpSafe { Start-IpBkList; Update-IpBackupWindow } })
    $bb = New-IpButton 'Vybrat složku…' 'Btn' $null '8,0,0,0' '12,5'; $bb.IsEnabled = -not $B.Busy -and -not $B.ListLoading
    $bb.ToolTip = 'Složku se zálohami (seznam), nebo přímo jednu zálohu (složku s backup.json)'
    $bb.Add_Click({ Invoke-IpSafe {
            $p = Select-IpFolder -Start $script:S.B.RRoot -Text 'Složka se zálohami, nebo přímo jedna záloha (složka se souborem backup.json)'
            if (-not $p) { return }
            if (Test-Path -LiteralPath (Join-Path $p 'backup.json')) { Start-IpBkList -Single $p } else { $script:S.B.RRoot = $p; Start-IpBkList }
            Update-IpBackupWindow } })
    [void]$bp.Children.Add($bl); [void]$bp.Children.Add($bb); [void]$row.Children.Add($bp)
    $tb = New-Object Windows.Controls.TextBox; $tb.Padding = '8,5'; $tb.Text = [string]$B.RRoot; $tb.FontFamily = 'Consolas'; $tb.BorderBrush = Get-IpBrush $script:Col.Line; $tb.IsEnabled = -not $B.Busy
    $tb.Add_TextChanged({ param($s, $e) $script:S.B.RRoot = $s.Text })
    $tb.Add_KeyDown({ param($s, $e) if ($e.Key -eq 'Return') { Invoke-IpSafe { $script:S.B.RRoot = $s.Text; Start-IpBkList; Update-IpBackupWindow } } })
    [void]$row.Children.Add($tb); [void]$kp.Children.Add($row)
    if ($B.ListError) { [void]$kp.Children.Add((New-IpText $B.ListError 13 'Normal' $script:Col.Err -Wrap -Margin '0,8,0,0')) }
    [void]$d.Children.Add((New-IpBorder -Child $kp -Bg $script:Col.Surface -BorderColor $script:Col.Line -Thickness '1' -Radius 10 -Margin '0,0,0,8'))

    $list = @($B.Backups)
    if ($B.ListLoading -and -not $list.Count) { [void]$d.Children.Add((New-IpText 'Hledám zálohy…' 13 'Normal' $script:Col.Muted -Margin '4,4,0,0')) }
    elseif ($null -ne $B.Backups -and -not $list.Count -and -not $B.ListError) { [void]$d.Children.Add((New-IpText 'Ve složce nejsou žádné zálohy (podsložky se souborem backup.json).' 13 'Normal' $script:Col.Muted -Margin '4,4,0,0')) }
    if ($list.Count) {
        $tbl = New-IpPanel
        foreach ($bk in @($list | Select-Object -First 60)) {
            $g = New-Object Windows.Controls.Grid; $g.Margin = '10,9,14,9'
            foreach ($wd in @('34', '2*', '3*', '100')) { $cd = New-Object Windows.Controls.ColumnDefinition; $cd.Width = $wd; $g.ColumnDefinitions.Add($cd) }
            $rb = New-Object Windows.Controls.RadioButton; $rb.GroupName = 'bkpick'; $rb.Tag = $bk.Path; $rb.VerticalAlignment = 'Top'; $rb.Margin = '4,3,0,0'
            $rb.IsChecked = $bk.Path -eq $B.Pick; $rb.IsEnabled = -not $B.Busy
            $rb.Add_Checked({ param($s, $e) Invoke-IpSafe { if ($script:S.B.Pick -ne [string]$s.Tag) { Select-IpBkBackup ([string]$s.Tag); Update-IpBackupWindow } } })
            [void]$g.Children.Add($rb)
            $c1 = New-IpPanel; [Windows.Controls.Grid]::SetColumn($c1, 1)
            [void]$c1.Children.Add((New-IpText $bk.User 14 'SemiBold' -Wrap))
            [void]$c1.Children.Add((New-IpText ("z PC {0} · {1}" -f $bk.Computer, $(if ($bk.Created) { $bk.Created.ToString('d. M. yyyy H:mm') } else { '?' })) 12.5 'Normal' $script:Col.Muted -Wrap))
            if ($bk.State -and $bk.State -ne 'ok') {
                $cp = New-IpPanel 'Horizontal' '0,3,0,0'
                $lbl = @{ warnings = @('S UPOZORNĚNÍM', $script:Col.Warn, $script:Col.WarnSoft); errors = @('NEÚPLNÁ', $script:Col.Err, $script:Col.ErrSoft); cancelled = @('ZASTAVENÁ', $script:Col.Warn, $script:Col.WarnSoft); running = @('NEDOKONČENÁ', $script:Col.Err, $script:Col.ErrSoft) }[$bk.State]
                if ($lbl) { [void]$cp.Children.Add((New-IpChip $lbl[0] $lbl[1] $lbl[2])); [void]$c1.Children.Add($cp) }
            }
            [void]$g.Children.Add($c1)
            $c2 = New-IpPanel; $c2.Margin = '12,0,0,0'; [Windows.Controls.Grid]::SetColumn($c2, 2)
            [void]$c2.Children.Add((New-IpText ((@($bk.Items | Where-Object { [string]$_.Id -ne 'dpapi' } | ForEach-Object { $n = [string]$_.Name; if ([string]$_.Mode -eq 'bookmarks') { "$n (záložky)" } else { $n } })) -join ', ') 13 'Normal' '' -Wrap))
            [void]$c2.Children.Add((New-IpText $bk.Path 11.5 'Normal' $script:Col.Muted -Font 'Consolas' -Wrap))
            [void]$g.Children.Add($c2)
            $sz = New-IpText (Format-IpSize $bk.Size) 13 'SemiBold'; $sz.HorizontalAlignment = 'Right'; [Windows.Controls.Grid]::SetColumn($sz, 3); [void]$g.Children.Add($sz)
            [void]$tbl.Children.Add((New-IpBorder -Child $g -BorderColor $script:Col.Line2 -Thickness '0,1,0,0' -Bg $(if ($bk.Path -eq $B.Pick) { '#F2F9FA' } else { 'Transparent' })))
        }
        [void]$d.Children.Add((New-IpBorder -Child $tbl -Bg $script:Col.Surface -BorderColor $script:Col.Line -Thickness '1' -Radius 10 -Padding '0,0,0,2'))
    }

    $bk = @($list | Where-Object Path -eq $B.Pick)[0]
    # 2 pro koho
    [void]$d.Children.Add((New-IpBkHead '2' 'Do profilu uživatele na tomto PC'))
    if (-not $bk) { [void]$d.Children.Add((New-IpText 'Nejdřív vyberte zálohu.' 13 'Normal' $script:Col.Muted -Margin '4,0,0,0')); return }
    $allowed = @($B.Users | Where-Object { Test-IpBkAllowed $_ })
    $opts = @(foreach ($u in $allowed) { , @($u.Sid, "$($u.Name)$(if ($u.Self) { '  (vy)' })$(if ($u.LoggedOn) { '  · přihlášen' })") })
    if (-not $opts.Count) { [void]$d.Children.Add((New-IpText 'Na tomto PC není profil, do kterého by šlo obnovit.' 13 'Normal' $script:Col.Err -Margin '4,0,0,0')); return }
    $cb = New-IpCombo -Options $opts -Selected $B.RSid -Tag 'rsid' -Enabled (-not $B.Busy) -Width 460 -OnChange { param($s, $e) Invoke-IpSafe { Select-IpBkRestoreUser ([string]$s.SelectedItem.Tag); Update-IpBackupWindow } }
    $cb.HorizontalAlignment = 'Left'
    if (-not $B.RSid -and $cb.SelectedItem) { $B.RSid = [string]$cb.SelectedItem.Tag; Select-IpBkRestoreUser $B.RSid }
    [void]$d.Children.Add($cb)
    [void]$d.Children.Add((New-IpText 'Uživatel, který tu ještě není, se musí na tomto PC jednou přihlásit a odhlásit – pak se objeví v seznamu.' 12.5 'Normal' $script:Col.Muted -Wrap -Margin '4,6,0,0'))
    $tu = Get-IpBkUser $B.RSid
    if ($tu -and $bk.Sid -and $tu.Sid -ne $bk.Sid -and @($bk.Items | Where-Object { [string]$_.Mode -eq 'full' -and [string]$_.Id -in @('chrome', 'edge', 'brave', 'opera') }).Count) {
        [void]$d.Children.Add((New-IpBkNote "Jiný účet, než ze kterého je záloha ($($bk.User)). Záložky, historie a rozšíření se přenesou, ale hesla Chrome / Edge / Brave / Opera nepůjdou přečíst – přeneste je synchronizací prohlížeče nebo exportem do CSV. Hesla Firefoxu se přenesou." 'warn' '0,8,0,0'))
    }

    # 3 co obnovit
    [void]$d.Children.Add((New-IpBkHead '3' 'Co obnovit'))
    $paths = if ($B.RSid -and $B.Paths.ContainsKey($B.RSid)) { @($B.Paths[$B.RSid].Items) } else { @() }
    $tbl = New-IpPanel
    foreach ($it in @($bk.Items | Where-Object { [string]$_.Id -ne 'dpapi' })) {
        $id = [string]$it.Id
        $g = New-Object Windows.Controls.Grid; $g.Margin = '14,8,14,8'
        foreach ($wd in @('300', '*', '110')) { $cd = New-Object Windows.Controls.ColumnDefinition; $cd.Width = $wd; $g.ColumnDefinitions.Add($cd) }
        $label = [string]$it.Name + $(if ([string]$it.Mode -eq 'bookmarks') { ' – jen záložky' } elseif ([string]$it.Group -eq 'browser') { ' – celý profil' } else { '' })
        $ch = New-Object Windows.Controls.CheckBox; $ch.Content = $label; $ch.Tag = $id; $ch.IsChecked = $B.RSel.Contains($id); $ch.IsEnabled = -not $B.Busy; $ch.FontWeight = 'SemiBold'
        $ch.Add_Click({ param($s, $e) Invoke-IpSafe { if ($s.IsChecked) { [void]$script:S.B.RSel.Add([string]$s.Tag) } else { [void]$script:S.B.RSel.Remove([string]$s.Tag) }; Update-IpBkFooter } })
        [void]$g.Children.Add($ch)
        $t = @($paths | Where-Object Id -eq $id)[0]
        $where = if ($t) { "→ $($t.Path)" } elseif ([string]$it.Group -eq 'browser' -and $tu) { '→ profil prohlížeče uživatele' } elseif ($B.RSid) { '→ zjišťuji…' } else { '' }
        $c2 = New-IpPanel; $c2.Margin = '12,0,0,0'; [Windows.Controls.Grid]::SetColumn($c2, 1)
        [void]$c2.Children.Add((New-IpText $where 12 'Normal' $script:Col.Muted -Font 'Consolas' -Wrap))
        if ([string]$it.Result -eq 'warn') { [void]$c2.Children.Add((New-IpText "Při záloze: $($it.Message)" 12 'Normal' $script:Col.Warn -Wrap)) }
        if ($t -and $t.Running) { [void]$c2.Children.Add((New-IpText 'Prohlížeč je u uživatele spuštěný – před obnovou se zavře.' 12 'Normal' $script:Col.Warn -Wrap)) }
        [void]$g.Children.Add($c2)
        $sz = New-IpText (Format-IpSize ([long](Get-IpValue $it 'Size' 0))) 13 'SemiBold'; $sz.HorizontalAlignment = 'Right'; [Windows.Controls.Grid]::SetColumn($sz, 2); [void]$g.Children.Add($sz)
        [void]$tbl.Children.Add((New-IpBorder -Child $g -BorderColor $script:Col.Line2 -Thickness '0,1,0,0'))
    }
    [void]$d.Children.Add((New-IpBorder -Child $tbl -Bg $script:Col.Surface -BorderColor $script:Col.Line -Thickness '1' -Radius 10 -Padding '0,0,0,2'))
    $bids = @($bk.Items | Where-Object { [string]$_.Group -eq 'browser' } | ForEach-Object { [string]$_.Id })
    if ($bids.Count) { [void]$d.Children.Add((New-IpPwGuide -Ids $bids -Mode 'import' -CanOpen ([bool]($tu -and $tu.Self)) -Margin '0,12,0,0')) }
}

function Update-IpBkFooter {
    $B = $script:S.B
    if (-not $B.SumText) { return }
    if ($B.Busy) {
        $B.SumText.Text = 'Pracuji… Okno můžete zavřít, kopírování poběží dál na pozadí.'
        $B.GoBtn.Content = 'Pracuji…'; $B.GoBtn.IsEnabled = $false; $B.StopBtn.Visibility = 'Visible'
        return
    }
    $B.StopBtn.Visibility = 'Collapsed'
    if ($B.Tab -eq 'backup') {
        $sel = if ($B.Sid -and $B.SelBy.ContainsKey($B.Sid)) { $B.SelBy[$B.Sid] } else { @{} }
        $items = if ($B.Sid -and $B.Items.ContainsKey($B.Sid)) { @($B.Items[$B.Sid].Items) } else { @() }
        $n = 0; $sum = [long]0; $unk = $false
        foreach ($it in $items) { if ($sel.ContainsKey($it.Id) -and $sel[$it.Id]) { $n++; $s = Get-IpBkItemSize $it ([string]$sel[$it.Id]); if ($s -ge 0) { $sum += $s } else { $unk = $true } } }
        $tgt = ([string]$B.Target).Trim()
        $B.SumText.Text = if (-not $B.Sid) { 'Vyberte uživatele.' } elseif (-not $n) { 'Vyberte, co zálohovat.' } elseif (-not $tgt) { 'Vyberte, kam zálohu uložit.' } else { "Vybráno: $n $(Get-IpPlural $n 'položka' 'položky' 'položek') · $(Format-IpSize $sum)$(if ($unk) { ' a víc' })" }
        $B.GoBtn.Content = 'Zálohovat'
        $B.GoBtn.IsEnabled = [bool]($B.Sid -and $n -and $tgt) -and -not (Test-IpBusy)
    }
    else {
        $n = $B.RSel.Count
        $B.SumText.Text = if (-not $B.Pick) { 'Vyberte zálohu.' } elseif (-not $B.RSid) { 'Vyberte uživatele, do jehož profilu obnovit.' } elseif (-not $n) { 'Vyberte, co obnovit.' } else { "Obnovit: $n $(Get-IpPlural $n 'položka' 'položky' 'položek')" }
        $B.GoBtn.Content = 'Obnovit'
        $B.GoBtn.IsEnabled = [bool]($B.Pick -and $B.RSid -and $n) -and -not (Test-IpBusy)
    }
}

function Update-IpBackupWindow {
    $B = $script:S.B; $w = $B.Win; if (-not $w) { return }
    $off = if ($B.Scroll) { $B.Scroll.VerticalOffset } else { 0 }
    $d = New-IpPanel -Margin '26,20,26,24'
    [void]$d.Children.Add((New-IpText 'Záloha a přenos dat uživatele' 22 'Bold'))
    $how = if ($script:S.IsAdmin) { 'jako správce – jde zálohovat a obnovit kteréhokoli uživatele' } else { 'bez práv správce – jen váš profil' }
    [void]$d.Children.Add((New-IpText "Počítač $([Environment]::MachineName) · $how · kopíruje robocopy (Windows 10 i 11)" 12.5 'Normal' $script:Col.Muted -Wrap -Margin '0,2,0,12'))
    $seg = New-IpPanel 'Horizontal' '0,0,0,14'
    foreach ($t in @(@('backup', 'Zálohovat'), @('restore', 'Obnovit ze zálohy'))) {
        $rb = New-Object Windows.Controls.RadioButton; $rb.Style = $script:S.Win.FindResource('Seg'); $rb.GroupName = 'bktab'; $rb.Content = $t[1]; $rb.Tag = $t[0]
        $rb.IsChecked = $B.Tab -eq $t[0]; $rb.IsEnabled = -not $B.Busy
        if ($t[0] -eq 'restore') { $rb.BorderThickness = '1' }
        $rb.Add_Checked({ param($s, $e) Invoke-IpSafe {
                $B = $script:S.B; if ($B.Tab -eq [string]$s.Tag) { return }
                $B.Tab = [string]$s.Tag
                if (-not $B.Busy) { $B.Done = $null; $B.Log.Clear(); $B.ItemState = [ordered]@{} }
                if ($B.Tab -eq 'restore' -and $null -eq $B.Backups) { Start-IpBkList }
                Update-IpBackupWindow } })
        [void]$seg.Children.Add($rb)
    }
    [void]$d.Children.Add($seg)
    Add-IpBkProgressBlock $d
    if ($B.Tab -eq 'backup') { Add-IpBkBackupTab $d } else { Add-IpBkRestoreTab $d }

    $grid = New-Object Windows.Controls.Grid
    foreach ($h in @('*', 'Auto')) { $rd = New-Object Windows.Controls.RowDefinition; $rd.Height = $h; $grid.RowDefinitions.Add($rd) }
    $sv = New-Object Windows.Controls.ScrollViewer; $sv.Content = $d; [void]$grid.Children.Add($sv); $B.Scroll = $sv
    $foot = New-Object Windows.Controls.DockPanel
    $bp = New-IpPanel 'Horizontal'; [Windows.Controls.DockPanel]::SetDock($bp, 'Right')
    $bc = New-IpButton 'Zavřít' 'Btn' $null '0,0,10,0'; $bc.Add_Click({ Invoke-IpSafe { $script:S.B.Win.Close() } })
    $bs = New-IpButton 'Zastavit' 'Btn' $null '0,0,10,0'; $bs.Visibility = 'Collapsed'
    $bs.Add_Click({ Invoke-IpSafe { if ($script:S.B.State) { $script:S.B.State['Cancel'] = $true; Show-IpToast 'Zastavuji kopírování…' } } })
    $bg = New-IpButton 'Zálohovat' 'Primary' $null '' '18,8'
    $bg.Add_Click({ Invoke-IpSafe { if ($script:S.B.Tab -eq 'backup') { Start-IpBackupRun } else { Start-IpRestoreRun } } })
    [void]$bp.Children.Add($bc); [void]$bp.Children.Add($bs); [void]$bp.Children.Add($bg); [void]$foot.Children.Add($bp)
    $st = New-IpText '' 13 'Normal' $script:Col.Muted -Wrap; $st.VerticalAlignment = 'Center'; [void]$foot.Children.Add($st)
    $B.SumText = $st; $B.GoBtn = $bg; $B.StopBtn = $bs
    $fb = New-IpBorder -Child $foot -Bg $script:Col.Surface -BorderColor $script:Col.Line -Thickness '0,1,0,0' -Padding '20,12'
    [Windows.Controls.Grid]::SetRow($fb, 1); [void]$grid.Children.Add($fb)
    $w.Content = $grid
    Update-IpBkFooter
    $B.ScrollTo = $off
    if ($off) { [void]$sv.Dispatcher.BeginInvoke([Windows.Threading.DispatcherPriority]::Loaded, [Action] { if ($script:S.B.Scroll) { $script:S.B.Scroll.ScrollToVerticalOffset($script:S.B.ScrollTo) } }) }
}

function Start-IpBkRunCommon { param([string] $Op, [object[]] $Steps)
    $B = $script:S.B
    $B.Scroll = $null; $B.Busy = $true; $B.Op = $Op; $B.Log.Clear(); $B.Done = $null; $B.Prog = $null
    $B.ItemState = [ordered]@{}; foreach ($s in $Steps) { $B.ItemState[[string]$s[0]] = @('na', [string]$s[1], 'čeká') }
    $B.State = [hashtable]::Synchronized(@{ Cancel = $false })
}

function Confirm-IpBkSpace {
    # Stačí v cíli místo? Když ne (nebo jen o chlup), zeptá se. Když místo nejde zjistit, pokračuje. Vrací $true = pokračovat.
    param([string] $Path, [long] $Need, [bool] $More, [string] $Action)
    if ($Need -le 0) { return $true }
    $free = Get-IpFreeSpace -Path $Path
    if ($free -lt 0 -or $free -ge [long]($Need * 1.05)) { return $true }
    $a = Show-IpBkConfirm -Title 'V cíli není dost místa' -Lines @(
        "Potřeba je $(if ($More) { 'víc než ' })$(Format-IpSize $Need), volno je $(Format-IpSize $free) ($Path).",
        'Kopírování by skončilo neúplné. Uvolněte místo, vyberte jiný cíl nebo méně položek.') -Buttons @(, @('go', $Action, 'Btn'))
    return [bool]$a
}

function Start-IpBackupRun {
    $B = $script:S.B
    if ($B.Busy) { return }
    if ((Test-IpBusy) -or $script:S.K.Busy -or $script:S.L.Busy) { Show-IpToast 'Počkejte na dokončení instalace, odinstalace nebo nastavení jazyka / mazání profilů.'; return }
    $u = Get-IpBkUser $B.Sid; if (-not (Test-IpBkAllowed $u)) { return }
    $entry = $B.Items[$B.Sid]; if (-not $entry) { Show-IpToast 'Počkejte, až se načtou složky uživatele.'; return }
    $sel = $B.SelBy[$B.Sid]
    $pick = @($entry.Items | Where-Object { $sel.ContainsKey($_.Id) -and $sel[$_.Id] })
    if (-not $pick.Count) { Show-IpToast 'Vyberte, co zálohovat.'; return }
    $target = ([string]$B.Target).Trim().TrimEnd('\')
    if (-not $target) { Show-IpToast 'Vyberte, kam zálohu uložit.'; return }
    $need = [long]0; $more = $false
    foreach ($x in $pick) { $z = Get-IpBkItemSize $x ([string]$sel[$x.Id]); if ($z -ge 0) { $need += $z }; if ($z -lt 0 -or $x.Partial) { $more = $true } }
    if (-not (Confirm-IpBkSpace -Path $target -Need $need -More $more -Action 'Přesto zálohovat')) { return }
    $browsers = @($pick | Where-Object Group -eq 'browser')
    # Upozornění na export hesel (jednou za relaci pro uživatele). Jistě přenese hesla jen export do CSV;
    # Firefox s celým profilem je přenese sám, proto se na něj neptá.
    $pwRisk = @($browsers | Where-Object { $_.Kind -ne 'firefox' -or $sel[$_.Id] -eq 'bookmarks' })
    if ($pwRisk.Count -and -not $B.PwAck.ContainsKey($u.Sid)) {
        $names = ($pwRisk | ForEach-Object Name) -join ', '
        $a = Show-IpBkConfirm -Title 'Jsou hesla prohlížečů exportovaná?' -Icon 'warn' -Lines @(
            "Hesla z $names záloha profilu přenese jen do stejného doménového účtu a ani tam to není zaručené (novější verze prohlížečů vážou šifrování i na počítač). U volby Jen záložky se hesla nezálohují vůbec.",
            'Jistá cesta: hesla exportovat do souboru CSV na Plochu uživatele – záloha ho vezme s sebou a na novém PC se naimportují. Postup pro každý prohlížeč je v části 2 (Hesla prohlížečů – export do CSV).',
            'Soubor CSV obsahuje hesla v čitelné podobě – po importu na novém PC ho smažte.') -Buttons @(, @('go', 'Hesla jsou exportovaná / nejsou potřeba – zálohovat', 'Primary'))
        if (-not $a) { return }
        $B.PwAck[$u.Sid] = $true
    }
    $running = @(if ($browsers.Count) { Get-IpRunningBrowsers -Sid $u.Sid -Ids @($browsers | ForEach-Object Id) })
    $close = @()
    if ($running.Count) {
        $names = ($running | ForEach-Object Name) -join ', '
        $who = if ($u.Self) { 'Máte' } else { "Uživatel $($u.Name) má" }
        $a = Show-IpBkConfirm -Title "Zavřít $names?" -Lines @("$who spuštěný prohlížeč $names. Otevřené soubory profilu (hesla, historie, záložky) by nešly zkopírovat.", 'Zavřením se ztratí jen neodeslané formuláře; otevřené karty prohlížeč po spuštění obnoví.') -Buttons @(@('close', 'Zavřít a zálohovat', 'Primary'), @('go', 'Zálohovat bez zavření', 'Btn'))
        if (-not $a) { return }
        if ($a -eq 'close') { $close = @($running | ForEach-Object Id) }
    }
    $select = @($pick | ForEach-Object { @{ Id = $_.Id; Mode = [string]$sel[$_.Id]; Size = (Get-IpBkItemSize $_ ([string]$sel[$_.Id])) } })
    Save-IpBkRememberedTarget $target
    $steps = @($pick | ForEach-Object { , @($_.Id, ($_.Name + $(if ($_.Group -eq 'browser') { if ($sel[$_.Id] -eq 'bookmarks') { ' – jen záložky' } else { ' – celý profil' } }))) })
    if (@($pick | Where-Object { $_.Kind -eq 'chromium' -and $sel[$_.Id] -eq 'full' }).Count) { $steps += , @('dpapi', 'Klíče Windows pro hesla prohlížečů (DPAPI)') }
    Start-IpBkRunCommon -Op 'backup' -Steps $steps
    Write-IpLog -Settings $script:S.Settings -Message ("Záloha – spouštím: $($u.Name) -> $target · " + (($select | ForEach-Object { "$($_.Id)=$($_.Mode)" }) -join ', '))
    Start-IpJob -Kind 'bkrun' -Script $script:BkRunJob -Params @{ Settings = $script:S.Settings; Sid = $u.Sid; Select = $select; Target = $target; Queue = $script:S.Queue; State = $B.State; CloseIds = [string[]]$close }
    Update-IpBackupWindow
}

function Start-IpRestoreRun {
    $B = $script:S.B
    if ($B.Busy) { return }
    if ((Test-IpBusy) -or $script:S.K.Busy -or $script:S.L.Busy) { Show-IpToast 'Počkejte na dokončení instalace, odinstalace nebo nastavení jazyka / mazání profilů.'; return }
    $bk = @($B.Backups | Where-Object Path -eq $B.Pick)[0]; if (-not $bk) { return }
    $u = Get-IpBkUser $B.RSid; if (-not (Test-IpBkAllowed $u)) { return }
    $items = @($bk.Items | Where-Object { $B.RSel.Contains([string]$_.Id) })
    if (-not $items.Count) { Show-IpToast 'Vyberte, co obnovit.'; return }
    $bids = @($items | Where-Object { [string]$_.Id -in @('chrome', 'edge', 'brave', 'opera', 'firefox') } | ForEach-Object { [string]$_.Id })
    $running = @(if ($bids.Count) { Get-IpRunningBrowsers -Sid $u.Sid -Ids $bids })
    $lines = @("Do profilu $($u.Name) ($($u.ProfilePath)) se nahraje:")
    foreach ($it in $items) { $lines += "•  $($it.Name)$(if ([string]$it.Mode -eq 'bookmarks') { ' – jen záložky' } elseif ([string]$it.Group -eq 'browser') { ' – celý profil (stávající se odloží jako *.pred-obnovou-…)' })" }
    $lines += 'Soubory, které jsou na tomto PC novější, se nepřepíší.'
    if ($running.Count) { $lines += "Spuštěný prohlížeč ($(($running | ForEach-Object Name) -join ', ')) se před obnovou zavře." }
    if ($bk.Sid -and $bk.Sid -ne $u.Sid -and @($items | Where-Object { [string]$_.Mode -eq 'full' -and [string]$_.Id -ne 'firefox' -and [string]$_.Group -eq 'browser' }).Count) { $lines += 'Jiný účet než v záloze – uložená hesla Chrome / Edge / Brave / Opera nepůjdou přečíst.' }
    $a = Show-IpBkConfirm -Title "Obnovit zálohu $($bk.User)$(if ($bk.Created) { ' z ' + $bk.Created.ToString('d. M. yyyy') })?" -Lines $lines -Buttons @(, @('go', 'Obnovit', 'Primary')) -Icon 'info'
    if (-not $a) { return }
    $need = [long]0; foreach ($x in $items) { $need += [long](Get-IpValue $x 'Size' 0) }
    if (-not (Confirm-IpBkSpace -Path $u.ProfilePath -Need $need -More $false -Action 'Přesto obnovit')) { return }
    $ids = [string[]]@($items | ForEach-Object { [string]$_.Id })
    $steps = @($items | ForEach-Object { , @([string]$_.Id, [string]$_.Name) })
    if (@($items | Where-Object { [string]$_.Mode -eq 'full' -and [string]$_.Id -in @('chrome', 'edge', 'brave', 'opera') }).Count -and @($bk.Items | Where-Object { [string]$_.Id -eq 'dpapi' }).Count) { $steps += , @('dpapi', 'Klíče Windows pro hesla prohlížečů (DPAPI)') }
    Start-IpBkRunCommon -Op 'restore' -Steps $steps
    Write-IpLog -Settings $script:S.Settings -Message ("Obnova – spouštím: $($bk.Path) -> $($u.Name) · $($ids -join ', ')")
    Start-IpJob -Kind 'bkrun' -Script $script:BkRestoreJob -Params @{ Settings = $script:S.Settings; Path = $bk.Path; Sid = $u.Sid; Ids = $ids; Queue = $script:S.Queue; State = $B.State; CloseIds = [string[]]@($running | ForEach-Object Id) }
    Update-IpBackupWindow
}

function Receive-IpBkEvent {
    # Události záloh z fronty. Vrací 'full' (překreslit okno), 'prog' (jen průběh) nebo ''.
    param($M)
    $B = $script:S.B
    switch ($M.Kind) {
        'bkusers' {
            $B.UsersLoading = $false; $B.Error = [string]$M.Error; $B.Users = @($M.Users)
            if (-not $B.Sid -or -not (Get-IpBkUser $B.Sid)) {
                $allowed = @($B.Users | Where-Object { Test-IpBkAllowed $_ })
                $pick = $null
                if ($script:S.User) { $pick = @($allowed | Where-Object Sid -eq $script:S.User.Sid)[0] }
                if (-not $pick) { $pick = @($allowed | Where-Object Self)[0] }
                if (-not $pick) { $pick = $allowed[0] }
                if ($pick) { Select-IpBkUser $pick.Sid }
            }
            if ($B.Pick) { Select-IpBkBackup $B.Pick }
            return 'full'
        }
        'bkitems' {
            [void]$B.ItemsLoading.Remove("$($M.Sid)|$($M.NoSize)")
            $e = @{ Items = @($M.Items); Error = [string]$M.Error }
            if ($M.NoSize) { $B.Paths[[string]$M.Sid] = $e; return 'full' }
            $B.Items[[string]$M.Sid] = $e
            if (-not $B.SelBy.ContainsKey([string]$M.Sid)) {
                $sel = @{}; foreach ($it in @($M.Items)) { if ($it.Default) { $sel[$it.Id] = [string]$it.Default } }
                $B.SelBy[[string]$M.Sid] = $sel
            }
            return 'full'
        }
        'bklist' {
            $B.ListLoading = $false; $B.ListError = [string]$M.Error
            if ($M.Single) {
                $one = @($M.Backups)
                if ($one.Count) { $B.Backups = @($one + @($B.Backups | Where-Object { $_.Path -ne $one[0].Path })); Select-IpBkBackup $one[0].Path }
            }
            else {
                $B.Backups = @($M.Backups)
                if ($B.Pick -and @($B.Backups | Where-Object Path -eq $B.Pick).Count) { Select-IpBkBackup $B.Pick }
                elseif (@($B.Backups).Count) { Select-IpBkBackup @($B.Backups)[0].Path } else { $B.Pick = '' }
            }
            return 'full'
        }
        'bkstart' { $B.DestPath = [string]$M.Path; return 'full' }
        'bklog' { [void]$B.Log.Add($M); Add-IpLogLine "Záloha: $($M.Message)"; if ($B.LogOpen) { return 'full' }; return '' }
        'bkprog' { $B.Prog = $M; return 'prog' }
        'bkitem' {
            $k = [string]$M.Id
            $name = if ($B.ItemState.Contains($k)) { $B.ItemState[$k][1] } else { [string]$M.Message }
            $B.ItemState[$k] = @([string]$M.State, $name, $(if ($M.State -eq 'run') { 'kopíruji…' } else { [string]$M.Message }))
            return 'full'
        }
        'bkdone' {
            $B.Busy = $false; $B.Done = $M; $B.State = $null; $B.Prog = $null
            foreach ($k in @($B.ItemState.Keys)) { if ($B.ItemState[$k][0] -in @('na', 'run')) { $B.ItemState[$k] = @('na', $B.ItemState[$k][1], 'neprovedeno') } }
            $bad = @($M.Results | Where-Object { $_.Result -eq 'err' }).Count
            Show-IpToast $(if ($bad) { "Záloha / obnova: $bad $(Get-IpPlural $bad 'chyba' 'chyby' 'chyb') – podrobnosti v okně Záloha uživatele." } elseif ($M.Op -eq 'backup') { 'Záloha dokončena.' } else { 'Obnova dokončena.' })
            if ($M.Op -eq 'backup') { $B.Backups = $null; $B.RRoot = $B.Target }
            else {
                $B.Paths = @{}; $B.Items = @{}
                if ($B.Win) { if ($B.Sid) { Start-IpBkItems -Sid $B.Sid }; if ($B.RSid) { Start-IpBkItems -Sid $B.RSid -NoSize $true } }
            }
            return 'full'
        }
    }
    return ''
}

#endregion

#region Vyčištění PC (doplňkové okno z horní lišty)

$script:ClListJob = {
    param($Settings, $Catalog, $User, $Queue)
    try { $Queue.Enqueue([pscustomobject]@{ Kind = 'cllist'; Data = (Get-IpCleanupItems -Settings $Settings -Catalog $Catalog -User $User); Error = '' }) }
    catch { $Queue.Enqueue([pscustomobject]@{ Kind = 'cllist'; Data = $null; Error = $_.Exception.Message }) }
}
$script:ClRunJob = {
    param($Settings, [string[]] $Ids, $User, $Queue, $State)
    Invoke-IpCleanup -Settings $Settings -Ids $Ids -User $User -Queue $Queue -State $State
}

function Start-IpClList {
    $K = $script:S.K
    if ($K.Loading -or $K.Busy) { return }
    $K.Loading = $true; $K.Error = ''
    Start-IpJob -Kind 'cllist' -Script $script:ClListJob -Params @{ Settings = $script:S.Settings; Catalog = $script:S.Catalog; User = $script:S.User; Queue = $script:S.Queue }
}
function Get-IpClItems { if ($script:S.K.Data) { return @($script:S.K.Data.Items) } return @() }
function Get-IpClItem { param([string] $Id) return @(Get-IpClItems | Where-Object Id -eq $Id) | Select-Object -First 1 }
function Get-IpClSelected { return @(Get-IpClItems | Where-Object { $script:S.K.Sel.Contains($_.Id) }) }

function Show-IpCleanupWindow {
    $K = $script:S.K
    if ($K.Win) { $K.Win.Activate() | Out-Null; return }
    $w = New-Object Windows.Window
    $w.Title = 'Vyčištění PC'; $w.Owner = $script:S.Win; $w.WindowStartupLocation = 'CenterOwner'
    $wa = [Windows.SystemParameters]::WorkArea; $w.Width = [Math]::Min(1180, $wa.Width - 60); $w.Height = $wa.Height - 60
    $w.Background = Get-IpBrush $script:Col.Bg; $w.FontFamily = 'Segoe UI'; $w.FontSize = 13.5
    $w.Add_KeyDown({ param($s, $e) if ($e.Key -eq 'Escape') { $s.Close() } })
    $w.Add_Closed({
            $K = $script:S.K; $K.Win = $null; $K.Scroll = $null; $K.SumText = $null
            if (-not $K.Busy) { $K.Done = $null; $K.Log.Clear(); $K.ItemState = [ordered]@{}; $K.Data = $null; $K.Sel.Clear(); $K.Init = $false }
        })
    Set-IpOffscreen $w
    $K.Win = $w
    if (-not $K.Data) { Start-IpClList }
    try { Update-IpCleanupWindow; [void]$w.ShowDialog() } catch { if (-not $w.IsVisible) { $script:S.K.Win = $null }; throw }
}

function Show-IpClConfirm { param([string] $Title, [string[]] $Lines, [object[]] $Buttons, [string] $Icon = 'warn')
    return Show-IpBkConfirm -Title $Title -Lines $Lines -Buttons $Buttons -Icon $Icon -Owner $script:S.K.Win -WindowTitle 'Vyčištění PC'
}

function Get-IpClWarning {
    # Upozornění při zaškrtnutí rizikové položky: @(nadpis, řádky), nebo $null.
    param($Item)
    if ($Item.Group -eq 'oem') {
        return @("Odinstalace $($Item.Name) se výrazně nedoporučuje", @(
                "$($Item.Name) je software výrobce počítače$(if ($script:S.K.Data.Maker) { " ($($script:S.K.Data.Maker))" }). Zajišťuje aktualizace BIOSu a ovladačů, správu systému, napájení, klávesových zkratek nebo záruční podporu.",
                '•  Po odinstalaci se nemusí instalovat opravy BIOSu a ovladačů (včetně bezpečnostních).',
                '•  U notebooku může přestat fungovat nabíjecí režim baterie, klávesy Fn nebo dokovací stanice.',
                '•  Zpět jde nainstalovat jen ze stránek výrobce nebo z Microsoft Store.'))
    }
    if ($Item.Group -eq 'tech') {
        return @("Odinstalace $($Item.Name) se výrazně nedoporučuje", @(
                "$($Item.Name) je technicky nezbytná součást. $($Item.Why)",
                '•  Ostatní programy, zvuk, grafika, síť nebo zabezpečení mohou přestat fungovat.',
                '•  Odinstalujte jen když přesně víte proč (např. oprava poškozené instalace) a máte čím ji nahradit.'))
    }
    if ($Item.Perpetual) {
        return @("$($Item.Name) je trvalá licence Office", @(
                'Nejde o předinstalovaný Microsoft 365, ale o zakoupený Office. Pro novou instalaci je potřeba účet nebo klíč, kterým byl aktivovaný.',
                '•  Ověřte, že ho na tomto počítači nikdo nepoužívá.'))
    }
    if ($Item.Business) {
        return @("$($Item.Name) je firemní Microsoft 365", @(
                'Tuto edici používá firma a uživatel v ní pravděpodobně pracuje.',
                '•  Odebrání jednoho jazyka ostatní jazyky nechá. Když odeberete všechny, Word, Excel i Outlook z počítače zmizí.'))
    }
    return $null
}

function Select-IpClItem { param([string] $Id, [bool] $On)
    $K = $script:S.K
    if (-not $On) { [void]$K.Sel.Remove($Id); return }
    $it = Get-IpClItem $Id; if (-not $it -or $it.Blocked) { return }
    $warn = Get-IpClWarning $it
    if ($warn) {
        $a = Show-IpClConfirm -Title $warn[0] -Lines $warn[1] -Icon $(if ($it.Risk) { 'err' } else { 'warn' }) -Buttons @(, @('go', 'Přesto vybrat', 'Danger'))
        if (-not $a) { return }
    }
    [void]$K.Sel.Add($Id)
}

function Set-IpClQuick { param([string] $What)
    # Rychlý výběr – nikdy nevybírá software výrobce, nezbytné součásti ani trvalý Office; firemní 365 jen cizí jazyky.
    $K = $script:S.K; $keep = [string]$K.Data.KeepLang
    switch ($What) {
        'all365' { foreach ($i in Get-IpClItems) { if ($i.Is365 -and -not $i.Business -and -not $i.Blocked) { [void]$K.Sel.Add($i.Id) } } }
        'foreign365' {
            # u každé edice nechá jazyk Windows; edici, která ho nemá, vynechá
            foreach ($g in @(Get-IpClItems | Where-Object { $_.Is365 -and $_.Lang } | Group-Object Product)) {
                if (-not @($g.Group | Where-Object Lang -eq $keep).Count) { continue }
                foreach ($i in $g.Group) { if ($i.Lang -eq $keep) { [void]$K.Sel.Remove($i.Id) } elseif (-not $i.Blocked) { [void]$K.Sel.Add($i.Id) } }
            }
        }
        'bloat' { foreach ($i in Get-IpClItems) { if ($i.Group -eq 'bloat' -and -not $i.Blocked) { [void]$K.Sel.Add($i.Id) } } }
        'none' { $K.Sel.Clear() }
    }
}

function Set-IpClGroup { param([string] $Group, [bool] $On)
    # Políčko nad skupinou: přidat / odebrat všechny programy skupiny.
    $K = $script:S.K
    foreach ($i in Get-IpClItems) { if ($i.Group -eq $Group -and -not $i.Blocked) { if ($On) { [void]$K.Sel.Add($i.Id) } else { [void]$K.Sel.Remove($i.Id) } } }
}

function New-IpClRow { param($Item)
    $K = $script:S.K; $on = $K.Sel.Contains($Item.Id)
    $g = New-Object Windows.Controls.Grid; $g.Margin = '14,7,14,7'
    foreach ($wd in @('34', '3*', '4*', '90')) { $cd = New-Object Windows.Controls.ColumnDefinition; $cd.Width = $wd; $g.ColumnDefinitions.Add($cd) }
    $ch = New-Object Windows.Controls.CheckBox; $ch.Tag = $Item.Id; $ch.IsChecked = $on; $ch.VerticalAlignment = 'Top'; $ch.Margin = '0,3,0,0'
    [Windows.Automation.AutomationProperties]::SetName($ch, [string]$Item.Name)
    $ch.IsEnabled = $script:S.IsAdmin -and -not $K.Busy -and -not $K.Loading -and -not $Item.Blocked
    if (-not $script:S.IsAdmin) { $ch.ToolTip = 'Odinstalovat smí jen správce.' } elseif ($Item.Blocked) { $ch.ToolTip = $Item.Blocked }
    $ch.Add_Click({ param($s, $e) Invoke-IpSafe { Select-IpClItem -Id ([string]$s.Tag) -On ([bool]$s.IsChecked); Update-IpCleanupWindow } })
    [void]$g.Children.Add($ch)
    $c1 = New-IpPanel; [Windows.Controls.Grid]::SetColumn($c1, 1)
    [void]$c1.Children.Add((New-IpText $Item.Name 13.5 'SemiBold' -Wrap))
    $chips = New-Object Windows.Controls.WrapPanel; $chips.Margin = '0,3,0,0'
    if ($Item.LangName) { [void]$chips.Children.Add((New-IpChip $Item.LangName.ToUpper() $script:Col.Accent $script:Col.AccentSoft "Jazyk $($Item.Lang)")) }
    if ($Item.Business) { [void]$chips.Children.Add((New-IpChip 'FIREMNÍ' $script:Col.Warn $script:Col.WarnSoft 'Edice Microsoft 365, kterou používá firma.')) }
    if ($Item.Perpetual) { [void]$chips.Children.Add((New-IpChip 'TRVALÁ LICENCE' $script:Col.Warn $script:Col.WarnSoft 'Zakoupený Office, ne předinstalovaný Microsoft 365.')) }
    if ($Item.Type -eq 'appx') { [void]$chips.Children.Add((New-IpChip 'STORE' $script:Col.Muted $script:Col.Surface2 'Aplikace z Microsoft Store – odebere se všem uživatelům i pro nové uživatele.')) }
    if ($Item.Scope -eq 'user') { [void]$chips.Children.Add((New-IpChip 'JEN UŽIVATEL' $script:Col.Muted $script:Col.Surface2 'Nainstalováno jen pro přihlášeného uživatele.')) }
    if ($Item.Kind -eq 'window') { [void]$chips.Children.Add((New-IpChip 'S OKNEM' $script:Col.Muted $script:Col.Surface2 'Odinstalátor neumí tichý režim – otevře okno, které je potřeba dokončit.')) }
    if ($Item.Risk) { [void]$chips.Children.Add((New-IpChip 'NEDOPORUČUJE SE' $script:Col.Err $script:Col.ErrSoft 'Odinstalace se výrazně nedoporučuje.')) }
    if ($chips.Children.Count) { [void]$c1.Children.Add($chips) }
    [void]$g.Children.Add($c1)
    $c2 = New-IpPanel; $c2.Margin = '12,0,0,0'; [Windows.Controls.Grid]::SetColumn($c2, 2)
    $sub = @(@($Item.Publisher, $Item.Version) | Where-Object { $_ }) -join ' · '
    if ($sub) { [void]$c2.Children.Add((New-IpText $sub 12.5 'Normal' $script:Col.Muted -Wrap)) }
    if ($Item.Why) { [void]$c2.Children.Add((New-IpText $Item.Why 12.5 'Normal' '' -Wrap)) }
    [void]$g.Children.Add($c2)
    if ($Item.SizeKb -gt 0) { $sz = New-IpText (Format-IpSize ($Item.SizeKb * 1KB)) 12.5 'Normal' $script:Col.Muted; $sz.HorizontalAlignment = 'Right'; [Windows.Controls.Grid]::SetColumn($sz, 3); [void]$g.Children.Add($sz) }
    $bg = if (-not $on) { 'Transparent' } elseif ($Item.Risk) { $script:Col.ErrSoft } else { '#F2F9FA' }
    return (New-IpBorder -Child $g -BorderColor $script:Col.Line2 -Thickness '0,1,0,0' -Bg $bg)
}

function New-IpClGroupBody { param([string] $GroupId)
    $K = $script:S.K; $can = $script:S.IsAdmin -and -not $K.Busy -and -not $K.Loading
    $gr = @($K.Data.Groups | Where-Object Id -eq $GroupId)[0]; $list = @(Get-IpClItems | Where-Object Group -eq $GroupId)
    $bp = New-IpPanel -Margin '0,8,0,0'
    [void]$bp.Children.Add((New-IpBkNote $gr.Hint $(if ($gr.Risk) { 'err' } else { 'info' })))
    if ($list.Count) {
        $tbl = New-IpPanel
        if ($gr.Id -in @('bloat', 'other')) {
            $free = @($list | Where-Object { -not $_.Blocked }); $on = @($free | Where-Object { $K.Sel.Contains($_.Id) }).Count
            $ca = New-Object Windows.Controls.CheckBox; $ca.Tag = $gr.Id; $ca.Margin = '14,9,14,9'; $ca.VerticalContentAlignment = 'Center'
            $ca.Content = New-IpText "Přidat / odebrat vše ($on z $($free.Count))" 13.5 'Bold'
            $ca.IsChecked = if (-not $on) { $false } elseif ($on -eq $free.Count) { $true } else { $null }
            $ca.IsEnabled = $can -and $free.Count -gt 0
            $ca.ToolTip = 'Zaškrtne nebo odškrtne všechny programy v této skupině.'
            # částečný výběr (čtvereček) se klikem doplní na vše
            $ca.Add_Click({ param($s, $e) Invoke-IpSafe { $g0 = [string]$s.Tag; $fr = @(Get-IpClItems | Where-Object { $_.Group -eq $g0 -and -not $_.Blocked }); $all = @($fr | Where-Object { $script:S.K.Sel.Contains($_.Id) }).Count -eq $fr.Count; Set-IpClGroup -Group $g0 -On (-not $all); Update-IpCleanupWindow } })
            [void]$tbl.Children.Add((New-IpBorder -Child $ca -Bg $script:Col.Surface2 -Radius 10))
        }
        foreach ($it in $list) { [void]$tbl.Children.Add((New-IpClRow $it)) }
        [void]$bp.Children.Add((New-IpBorder -Child $tbl -Bg $script:Col.Surface -BorderColor $script:Col.Line -Thickness '1' -Radius 10 -Padding '0,0,0,2'))
    }
    else { [void]$bp.Children.Add((New-IpText 'Na tomto počítači nic z této skupiny není.' 13 'Normal' $script:Col.Muted -Margin '4,0,0,0')) }
    return $bp
}

function Add-IpClResults { param($Panel)
    $K = $script:S.K
    if (-not ($K.Busy -or $K.Done)) { return }
    [void]$Panel.Children.Add((New-IpText $(if ($K.Busy) { 'Probíhá odinstalace' } else { 'Výsledek' }) 16 'Bold' -Margin '0,0,0,6'))
    $rp = New-IpPanel -Margin '14,12,14,12'
    $keys = @($K.ItemState.Keys)
    if ($K.Busy) {
        $fin = @($keys | Where-Object { $K.ItemState[$_][0] -notin @('na', 'run') }).Count
        $pb = New-Object Windows.Controls.ProgressBar; $pb.Height = 8; $pb.Foreground = Get-IpBrush $script:Col.Accent; $pb.Background = Get-IpBrush $script:Col.Surface2; $pb.BorderThickness = '0'; $pb.Margin = '0,0,0,10'
        $pb.Maximum = [Math]::Max(1, $keys.Count); $pb.Value = $fin
        [void]$rp.Children.Add((New-IpText "Hotovo $fin z $($keys.Count)" 12.5 'Normal' $script:Col.Muted -Margin '0,0,0,6')); [void]$rp.Children.Add($pb)
    }
    foreach ($k1 in $keys) {
        $st = $K.ItemState[$k1]
        $ic = switch ($st[0]) { 'ok' { 'ok' } 'reboot' { 'warn' } 'warn' { 'warn' } 'err' { 'err' } 'run' { 'run' } default { 'na' } }
        $h = New-IpPanel 'Horizontal' '0,0,0,6'; [void]$h.Children.Add((New-IpStateIcon $ic 20))
        $tp = New-IpPanel -Margin '8,1,0,0'; [void]$tp.Children.Add((New-IpText $st[1] 13.5 'SemiBold' -Wrap))
        if ($st[2]) { [void]$tp.Children.Add((New-IpText $st[2] 12.5 'Normal' $(if ($ic -eq 'err') { $script:Col.Err } elseif ($ic -eq 'warn') { $script:Col.Warn } else { $script:Col.Muted }) -Wrap)) }
        [void]$h.Children.Add($tp); [void]$rp.Children.Add($h)
    }
    if ($K.Done) {
        $bad = @($K.Done.Results | Where-Object Result -eq 'err')
        foreach ($b in @($bad | Where-Object { -not $_.Id })) { [void]$rp.Children.Add((New-IpText $b.Message 13 'Normal' $script:Col.Err -Wrap)) }
        $msg = if ($bad.Count) { "$($bad.Count) $(Get-IpPlural $bad.Count 'položka selhala' 'položky selhaly' 'položek selhalo') – podrobnosti výše a v logu." } else {
            $nw = @($K.Done.Results | Where-Object Result -eq 'warn').Count; $nn = @($keys | Where-Object { $K.ItemState[$_][0] -eq 'na' }).Count
            $(if ($nn) { "Zastaveno – neprovedeno: $nn." } elseif ($nw) { "Hotovo s upozorněním – $nw $(Get-IpPlural $nw 'položka mohla zůstat' 'položky mohly zůstat' 'položek mohlo zůstat') na počítači." } else { 'Hotovo.' }) + $(if ($K.Done.Reboot) { ' Restartujte počítač.' } else { '' })
        }
        $soft = -not $bad.Count -and $msg -notlike 'Hotovo.*'
        [void]$rp.Children.Add((New-IpText $msg 13.5 'SemiBold' $(if ($bad.Count) { $script:Col.Err } elseif ($soft) { $script:Col.Warn } else { $script:Col.Ok }) -Wrap -Margin '0,6,0,0'))
    }
    [void]$Panel.Children.Add((New-IpBorder -Child $rp -Bg $script:Col.Surface -BorderColor $script:Col.Line -Thickness '1' -Radius 10 -Margin '0,0,0,16'))
}

function Update-IpClFooter {
    $K = $script:S.K; if (-not $K.SumText) { return }
    $sel = @(Get-IpClSelected); $risk = @($sel | Where-Object Risk).Count
    if ($K.Busy) { $K.SumText.Text = 'Odinstalovávám… Okno můžete zavřít, odinstalace poběží dál na pozadí.' }
    elseif (-not $script:S.IsAdmin) { $K.SumText.Text = 'Jen prohlížení – odinstalovat smí správce.' }
    elseif (-not $sel.Count) { $K.SumText.Text = 'Zaškrtněte, co odinstalovat.' }
    else { $K.SumText.Text = "Vybráno: $($sel.Count) $(Get-IpPlural $sel.Count 'položka' 'položky' 'položek')$(if ($risk) { " · z toho $risk výrazně nedoporučeno" })" }
    $K.GoBtn.IsEnabled = $script:S.IsAdmin -and $sel.Count -and -not $K.Busy -and -not $K.Loading -and -not (Test-IpBusy) -and -not $script:S.B.Busy
    $K.StopBtn.Visibility = if ($K.Busy) { 'Visible' } else { 'Collapsed' }
    if ($K.Busy -and $K.State -and $K.State['Cancel']) { $K.StopBtn.IsEnabled = $false; $K.StopBtn.Content = 'Zastaví se po aktuální položce…' }
}

function Update-IpCleanupWindow {
    $K = $script:S.K; $w = $K.Win; if (-not $w) { return }
    $off = if ($K.Scroll) { $K.Scroll.VerticalOffset } else { 0 }
    $d = New-IpPanel -Margin '26,20,26,24'
    [void]$d.Children.Add((New-IpText 'Vyčištění PC' 22 'Bold'))
    $mk = if ($K.Data -and $K.Data.Maker) { " · $($K.Data.Maker)" } else { '' }
    [void]$d.Children.Add((New-IpText "Počítač $([Environment]::MachineName)$mk · předinstalovaný Microsoft 365 v různých jazycích a nepotřebné programy" 12.5 'Normal' $script:Col.Muted -Wrap -Margin '0,2,0,12'))
    Add-IpClResults $d
    [void]$d.Children.Add((New-IpBkNote 'Zaškrtněte, co odinstalovat. Předem jsou zaškrtnuté všechny nepotřebné programy – co chcete nechat, odškrtněte. Software výrobce (aktualizace, správa) a technicky nezbytné součásti jsou dole – vybrat je jde, ale aplikace upozorní, že se to výrazně nedoporučuje. Dokumenty uživatelů se nemažou, ale odinstalaci nejde vrátit zpět – jen program znovu nainstalovat.'))
    if (-not $script:S.IsAdmin) { [void]$d.Children.Add((New-IpBkNote 'Aplikace neběží jako správce – seznam je jen k prohlížení. Odinstalovat jde po spuštění aplikace jako správce (InstalaceProgramu.ps1 -Elevate).' 'warn')) }
    if ($K.Error) { [void]$d.Children.Add((New-IpBkNote "Seznam programů nejde načíst: $($K.Error)" 'err')) }
    if ($K.Loading) { [void]$d.Children.Add((New-IpText 'Načítám nainstalované programy a aplikace z Microsoft Store…' 13 'Normal' $script:Col.Muted -Margin '4,0,0,8')) }
    if ($K.Data) {
        $can = $script:S.IsAdmin -and -not $K.Busy -and -not $K.Loading
        $items = @(Get-IpClItems)
        $q = New-Object Windows.Controls.WrapPanel; $q.Margin = '0,0,0,4'
        $n365 = @($items | Where-Object { $_.Is365 -and -not $_.Business }).Count; $nBloat = @($items | Where-Object Group -eq 'bloat').Count
        $kl = [string]$K.Data.KeepLang
        $nFor = @($items | Where-Object { $kl -and $_.Is365 -and $_.Lang -and $_.Lang -ne $kl }).Count
        foreach ($x in @(
                @('foreign365', $(if ($kl) { "365: jen cizí jazyky (ponechat $kl)" } else { '365: jen cizí jazyky' }), $nFor, 'Vybere Microsoft 365 ve všech jazycích kromě jazyka Windows.'),
                @('all365', '365: všechny jazyky', $n365, 'Vybere předinstalovaný Microsoft 365 a OneNote ve všech jazycích. Firemní edici a trvalý Office nevybírá.'),
                @('bloat', 'Všechny nepotřebné', $nBloat, 'Vybere celou skupinu Předinstalované a nepotřebné programy.'),
                @('none', 'Zrušit výběr', $K.Sel.Count, ''))) {
            $b = New-IpButton $x[1] 'Btn' $x[0] '0,0,8,8' '12,5'; $b.IsEnabled = $can -and [int]$x[2] -gt 0; if ($x[3]) { $b.ToolTip = $x[3] }
            $b.Add_Click({ param($s, $e) Invoke-IpSafe { Set-IpClQuick ([string]$s.Tag); Update-IpCleanupWindow } })
            [void]$q.Children.Add($b)
        }
        $rl = New-IpButton 'Načíst znovu' 'Btn' $null '0,0,8,8' '12,5'; $rl.IsEnabled = -not $K.Busy -and -not $K.Loading
        $rl.Add_Click({ Invoke-IpSafe { Start-IpClList; Update-IpCleanupWindow } }); [void]$q.Children.Add($rl)
        [void]$d.Children.Add($q)
        foreach ($gr in @($K.Data.Groups)) {
            $list = @($items | Where-Object Group -eq $gr.Id)
            $ex = New-Object Windows.Controls.Expander; $ex.Margin = '0,10,0,0'; $ex.Tag = $gr.Id; $ex.IsExpanded = $K.Open.Contains($gr.Id)
            $cnt = @($list | Where-Object { $K.Sel.Contains($_.Id) }).Count
            $hd = New-IpPanel 'Horizontal'
            [void]$hd.Children.Add((New-IpText $gr.Name 15.5 'Bold' $(if ($gr.Risk) { $script:Col.Err } else { '' }) -Margin '4,0,10,0'))
            [void]$hd.Children.Add((New-IpText "$($list.Count)$(if ($cnt) { " · vybráno $cnt" })" 13 'Normal' $script:Col.Muted -Margin '0,2,0,0'))
            $ex.Header = $hd
            $ex.Add_Expanded({ param($s, $e) Invoke-IpSafe { [void]$script:S.K.Open.Add([string]$s.Tag); if (-not $s.Content) { $s.Content = New-IpClGroupBody ([string]$s.Tag) } } }); $ex.Add_Collapsed({ param($s, $e) [void]$script:S.K.Open.Remove([string]$s.Tag) })
            if ($ex.IsExpanded) { $ex.Content = New-IpClGroupBody ([string]$gr.Id) }   # sbalené skupiny se vytvoří až při rozbalení
            [void]$d.Children.Add($ex)
        }
    }
    $grid = New-Object Windows.Controls.Grid
    foreach ($h in @('*', 'Auto')) { $rd = New-Object Windows.Controls.RowDefinition; $rd.Height = $h; $grid.RowDefinitions.Add($rd) }
    $sv = New-Object Windows.Controls.ScrollViewer; $sv.Content = $d; [void]$grid.Children.Add($sv); $K.Scroll = $sv
    $foot = New-Object Windows.Controls.DockPanel
    $bp = New-IpPanel 'Horizontal'; [Windows.Controls.DockPanel]::SetDock($bp, 'Right')
    $bc = New-IpButton 'Zavřít' 'Btn' $null '0,0,10,0'; $bc.Add_Click({ Invoke-IpSafe { $script:S.K.Win.Close() } })
    $bs = New-IpButton 'Zastavit po aktuální položce' 'Btn' $null '0,0,10,0'
    $bs.Add_Click({ Invoke-IpSafe { if ($script:S.K.State) { $script:S.K.State['Cancel'] = $true; Update-IpClFooter } } })
    $bg = New-IpButton 'Odinstalovat vybrané' 'Primary' $null '' '18,8'; $bg.Add_Click({ Invoke-IpSafe { Start-IpCleanupRun } })
    [void]$bp.Children.Add($bc); [void]$bp.Children.Add($bs); [void]$bp.Children.Add($bg); [void]$foot.Children.Add($bp)
    $st = New-IpText '' 13 'Normal' $script:Col.Muted -Wrap; $st.VerticalAlignment = 'Center'; [void]$foot.Children.Add($st)
    $K.SumText = $st; $K.GoBtn = $bg; $K.StopBtn = $bs
    $fb = New-IpBorder -Child $foot -Bg $script:Col.Surface -BorderColor $script:Col.Line -Thickness '0,1,0,0' -Padding '20,12'
    [Windows.Controls.Grid]::SetRow($fb, 1); [void]$grid.Children.Add($fb)
    $w.Content = $grid
    Update-IpClFooter
    $K.ScrollTo = $off
    if ($off) { [void]$sv.Dispatcher.BeginInvoke([Windows.Threading.DispatcherPriority]::Loaded, [Action] { if ($script:S.K.Scroll) { $script:S.K.Scroll.ScrollToVerticalOffset($script:S.K.ScrollTo) } }) }
}

function Start-IpCleanupRun {
    $K = $script:S.K
    if ($K.Busy -or -not $script:S.IsAdmin) { return }
    if ((Test-IpBusy) -or $script:S.B.Busy -or $script:S.L.Busy) { Show-IpToast 'Počkejte na dokončení instalace, zálohy nebo nastavení jazyka.'; return }
    # rizikové položky až nakonec (kdyby se něco přerušilo, jsou ještě na místě)
    $sel = @(@(Get-IpClSelected | Where-Object { -not $_.Risk }) + @(Get-IpClSelected | Where-Object Risk))
    if (-not $sel.Count) { return }
    $risk = @($sel | Where-Object Risk)
    $lines = @("Z počítače $([Environment]::MachineName) se odinstaluje$(if (-not @($sel | Where-Object Scope -eq 'user').Count) { ' pro všechny uživatele' }):")
    foreach ($i in @($sel | Where-Object { -not $_.Risk } | Select-Object -First 15)) { $lines += "•  $($i.Name)" }
    $more = @($sel | Where-Object { -not $_.Risk }).Count - 15
    if ($more -gt 0) { $lines += "•  a dalších ${more}: " + ((@($sel | Where-Object { -not $_.Risk }) | Select-Object -Skip 15 | ForEach-Object Name) -join ', ') }
    if ($risk.Count) { $lines += "VÝRAZNĚ SE NEDOPORUČUJE ($($risk.Count)): $(($risk | ForEach-Object Name) -join ', ')" }
    $off = @($sel | Where-Object Lang); $allOff = @(Get-IpClItems | Where-Object Lang)
    if ($off.Count) {
        if ($off.Count -eq $allOff.Count) { $lines += 'Vybrali jste všechny jazyky Office – na počítači nezůstane Word, Excel ani Outlook.' }
        $run = @(Get-IpRunningOffice)
        $lines += if ($run.Count) { "Spuštěné programy Office ($($run -join ', ')) se zavřou bez uložení – nejdřív uložte rozdělanou práci." } else { 'Programy Office během odinstalace nespouštějte. Každý jazyk trvá několik minut.' }
    }
    $lines += 'Odinstalaci nejde vrátit zpět, jen program znovu nainstalovat.'
    $a = Show-IpClConfirm -Title "Odinstalovat $($sel.Count) $(Get-IpPlural $sel.Count 'položku' 'položky' 'položek')?" -Lines $lines -Icon $(if ($risk.Count) { 'err' } else { 'warn' }) -Buttons @(, @('go', 'Odinstalovat', 'Danger'))
    if (-not $a) { return }
    $K.Busy = $true; $K.Done = $null; $K.Log.Clear(); $K.State = [hashtable]::Synchronized(@{ Cancel = $false })
    $K.ItemState = [ordered]@{}; foreach ($i in $sel) { $K.ItemState[[string]$i.Id] = @('na', $i.Name, 'čeká') }
    $ids = [string[]]@($sel | ForEach-Object { [string]$_.Id })
    Write-IpLog -Settings $script:S.Settings -Message ("Vyčištění PC – spouštím ($([Environment]::UserDomainName)\$([Environment]::UserName)): " + (($sel | ForEach-Object { $_.Name + $(if ($_.Risk) { ' [nedoporučeno, potvrzeno]' } else { '' }) }) -join ', '))
    if ($K.Scroll) { $K.Scroll.ScrollToTop(); $K.Scroll = $null }
    Start-IpJob -Kind 'clrun' -Script $script:ClRunJob -Params @{ Settings = $script:S.Settings; Ids = $ids; User = $script:S.User; Queue = $script:S.Queue; State = $K.State }
    Update-IpCleanupWindow
}

function Receive-IpClEvent {
    # Události vyčištění z fronty. Vrací $true, když je potřeba překreslit okno.
    param($M)
    $K = $script:S.K
    switch ($M.Kind) {
        'cllist' {
            $K.Loading = $false; $K.Error = [string]$M.Error
            if ($M.Data) {
                $K.Data = $M.Data
                foreach ($id in @($K.Sel)) { if (-not (Get-IpClItem $id)) { [void]$K.Sel.Remove($id) } }
                # po otevření okna jsou předem zaškrtnuté všechny nepotřebné (jen poprvé, ruční změny zůstanou)
                if (-not $K.Init) { $K.Init = $true; if ($script:S.IsAdmin) { Set-IpClGroup -Group 'bloat' -On $true } }
            }
            return $true
        }
        'cllog' { [void]$K.Log.Add($M); Add-IpLogLine "Vyčištění PC: $($M.Message)"; return $false }
        'clitem' {
            $k1 = [string]$M.Id; if ($K.ItemState.Contains($k1)) { $K.ItemState[$k1] = @([string]$M.State, $K.ItemState[$k1][1], [string]$M.Message) }
            return $true
        }
        'cldone' {
            $K.Busy = $false; $K.Done = $M; $K.State = $null
            foreach ($k1 in @($K.ItemState.Keys)) { if ($K.ItemState[$k1][0] -in @('na', 'run')) { $K.ItemState[$k1] = @('na', $K.ItemState[$k1][1], 'neprovedeno') } }
            $bad = @($M.Results | Where-Object Result -eq 'err').Count
            Show-IpToast $(if ($bad) { "Vyčištění PC: $bad $(Get-IpPlural $bad 'chyba' 'chyby' 'chyb') – podrobnosti v okně Vyčištění PC." } elseif ($M.Reboot) { 'Vyčištění dokončeno – restartujte počítač.' } else { 'Vyčištění PC dokončeno.' })
            $K.Sel.Clear(); $K.Init = [bool]$K.Win; $script:S.AppxCache.Clear()
            if ($K.Win) { Start-IpClList } else { $K.Data = $null }
            Start-IpHealthCheck -Rescan $false
            return $true
        }
    }
    return $false
}

#endregion

#region Manuál

function Show-IpManual {
    $w = New-Object Windows.Window
    $w.Title = 'O instalátoru'; $w.Owner = $script:S.Win; $w.WindowStartupLocation = 'CenterOwner'
    $wa = [Windows.SystemParameters]::WorkArea; $w.Width = [Math]::Min(1000, $wa.Width - 80); $w.Height = $wa.Height - 60
    $w.Background = Get-IpBrush $script:Col.Bg; $w.FontFamily = 'Segoe UI'; $w.FontSize = 14
    $w.Add_KeyDown({ param($s, $e) if ($e.Key -eq 'Escape') { $s.Close() } })
    $script:S.ManualWin = $w; $w.Add_Closed({ $script:S.ManualWin = $null }); Set-IpOffscreen $w
    try { Update-IpManual; [void]$w.ShowDialog() } catch { if (-not $w.IsVisible) { $script:S.ManualWin = $null }; throw }
}

function Get-IpTechInfo {
    # Technické údaje pro správce: [popisek, hodnota, poznámka]. Stejný text jde zkopírovat do tiketu.
    $st = $script:S.Settings
    if (-not $script:OsText) { $script:OsText = try { $c = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop; "$($c.Caption) · verze $($c.Version) · $($c.OSArchitecture)" } catch { [Environment]::OSVersion.VersionString } }
    $os = $script:OsText
    $task = try { Get-IpBrokerTask -Settings $st } catch { $null }
    $mode = if ($script:S.IsAdmin) { 'správce – vše provádí okno' } elseif ($script:S.UseBroker) { 'běžný uživatel – instaluje systémová úloha (bez UAC)' } else { 'běžný uživatel bez systémové úlohy – jen prohlížení' }
    return @(
        , @('Verze aplikace', "Instalace programů $(Get-IpVersion)", '')
        , @('Zdrojový kód (GitHub)', (Get-IpRepoUrl), 'záloha kódu a historie všech verzí (tagy v3.0 až v3.3, …); každá nová verze se nahrává i sem')
        , @('Aplikace na NAS (backend)', $st.DeployPath, $(if ($st.DeployPathOverridden) { 'změněno v tomto okně – registr HKLM\SOFTWARE\InstalaceProgramu, hodnota NasPath' } else { 'výchozí – config\settings.json, deployPath' }))
        , @('Výchozí adresa backendu', $st.DeployPathDefault, 'settings.json deployPath a řádek set "NAS=..." ve spouštěči Instalace-programu.cmd')
        , @('Spuštěno z', $script:S.Root, $(if ($script:S.Root -like "$($st.AppDirectory)*") { 'místní kopie systémové úlohy (obnovuje se z NAS při každém spuštění úlohy)' } else { '' }))
        , @('Spouštěč na plochu', 'Instalace-programu.cmd', 'na plochu stačí jen tento soubor (1 kB). Adresu bere z registru NasPath, jinak z řádku set "NAS=..."; zbytek aplikace je jen na NAS.')
        , @('Zdroj instalátorů (NAS)', (@($st.SourceRoots) -join '; '), 'settings.json sourceRoots')
        , @('Cíl záloh uživatelů', $(if ($st.BackupRoot) { $st.BackupRoot } else { '(nenastaveno)' }), 'settings.json backupRoot – v okně Záloha uživatele jde zvolit jiný (NAS, disk, USB)')
        , @('Pravidla vyčištění PC', $st.CleanupPath, 'co je nepotřebné, co software výrobce a co nezbytné – upravuje IT na NAS (config\cleanup.json)')
        , @('Data, logy, index', $st.DataDirectory, "logy: $($st.LogDirectory) · index NAS: $($st.IndexPath)")
        , @('Místní kopie (systémová úloha)', $st.AppDirectory, '')
        , @('Systémová úloha', $st.BrokerTaskName, $(if ($task) { "nasazena · $(if ($task.Enabled) { 'zapnutá' } else { 'VYPNUTÁ' })" } else { 'na tomto PC není – bez práv správce je potřeba UAC (viz Správa a nasazení)' }))
        , @('Účet a režim', "$([Environment]::UserDomainName)\$([Environment]::UserName)", $mode)
        , @('Přihlášený u PC', $(if ($script:S.User) { $script:S.User.Name } else { '–' }), 'instalace jen pro uživatele a záloha se standardně týkají tohoto účtu')
        , @('Počítač', "$([Environment]::MachineName) · $os", "PowerShell $($PSVersionTable.PSVersion)")
    )
}

function Show-IpNasPathDialog {
    # Změna adresy backendu na NAS (registr HKLM – jen správce). Prázdná hodnota = výchozí ze settings.json.
    $st = $script:S.Settings
    $w = New-Object Windows.Window
    $w.Title = 'Adresa aplikace na NAS'; $w.Owner = $script:S.ManualWin; $w.WindowStartupLocation = 'CenterOwner'; $w.SizeToContent = 'Height'; $w.Width = 700; $w.ResizeMode = 'NoResize'
    $w.FontFamily = 'Segoe UI'; $w.FontSize = 13.5; $w.Background = Get-IpBrush $script:Col.Surface
    $p = New-IpPanel -Margin '22,20,22,20'
    [void]$p.Children.Add((New-IpText 'Kde je aplikace (backend) na NAS' 17 'Bold'))
    [void]$p.Children.Add((New-IpText 'Složka se souborem InstalaceProgramu.ps1 a podsložkami config, src, tools. Spouštěč na ploše i systémová úloha ji budou brát odsud. Uloží se do registru tohoto PC (HKLM\SOFTWARE\InstalaceProgramu, NasPath) – pro všechny PC najednou ji nastavte přes GPO (Předvolby → Registr) nebo změňte výchozí adresu v settings.json a ve spouštěči.' 13 'Normal' $script:Col.Muted -Wrap -Margin '0,8,0,10'))
    $tb = New-Object Windows.Controls.TextBox; $tb.Padding = '8,5'; $tb.FontFamily = 'Consolas'; $tb.Text = $st.DeployPath; $tb.BorderBrush = Get-IpBrush $script:Col.Line
    [void]$p.Children.Add($tb)
    $msg = New-IpText "Výchozí: $($st.DeployPathDefault)" 12.5 'Normal' $script:Col.Muted -Wrap -Margin '0,6,0,0'; [void]$p.Children.Add($msg)
    $acts = New-IpPanel 'Horizontal' '0,18,0,0'; $acts.HorizontalAlignment = 'Right'
    $save = New-IpButton 'Uložit' 'Primary' $null '0,0,8,0'
    $def = New-IpButton 'Vrátit výchozí' 'Btn' $null '0,0,8,0'; $def.IsEnabled = [bool]$st.DeployPathOverridden
    $no = New-IpButton 'Zpět' 'Btn' $null; $no.IsCancel = $true
    $w.Tag = @{ Tb = $tb; Msg = $msg; Confirm = $false }
    $save.Add_Click({ param($s, $e) Invoke-IpSafe {
            $win = [Windows.Window]::GetWindow($s); $t = $win.Tag
            $v = $t.Tb.Text.Trim().TrimEnd('\')
            if (-not $v) { return }
            $ok = $false; try { $ok = Test-Path -LiteralPath (Join-Path $v 'InstalaceProgramu.ps1') } catch { }
            if (-not $ok -and -not $t.Confirm) {
                $t.Msg.Text = "Na adrese $v není InstalaceProgramu.ps1 (nebo NAS teď neodpovídá). Spouštěč by aplikaci nenašel. Klikněte na Uložit znovu, pokud ji chcete uložit i tak."
                $t.Msg.Foreground = Get-IpBrush $script:Col.Err; $t.Confirm = $true; return
            }
            Set-IpNasOverride -Path $(if ($v -eq $script:S.Settings.DeployPathDefault) { '' } else { $v })
            Write-IpLog -Settings $script:S.Settings -Level Warning -Message "Adresa aplikace na NAS změněna na $v (registr HKLM\SOFTWARE\InstalaceProgramu\NasPath)."
            $win.DialogResult = $true } })
    $def.Add_Click({ param($s, $e) Invoke-IpSafe {
            Set-IpNasOverride -Path ''
            Write-IpLog -Settings $script:S.Settings -Level Warning -Message 'Adresa aplikace na NAS vrácena na výchozí (settings.json).'
            [Windows.Window]::GetWindow($s).DialogResult = $true } })
    [void]$acts.Children.Add($save); [void]$acts.Children.Add($def); [void]$acts.Children.Add($no); [void]$p.Children.Add($acts)
    $w.Content = $p
    if ([bool]$w.ShowDialog()) {
        $script:S.Settings = Get-IpSettings -Path (Join-Path $script:S.Root 'config\settings.json')
        Show-IpToast "Adresa aplikace na NAS: $($script:S.Settings.DeployPath). Projeví se při dalším spuštění."
        Update-IpManual
    }
}

function Update-IpManual {
    $w = $script:S.ManualWin; if (-not $w) { return }
    $st = $script:S.Settings
    $d = New-IpPanel -Margin '34,26,34,40'; $d.MaxWidth = 940; $d.HorizontalAlignment = 'Left'
    [void]$d.Children.Add((New-IpText 'O instalátoru' 22 'Bold'))
    [void]$d.Children.Add((New-IpText "Instalace programů $(Get-IpVersion) · pro správce IT · Windows 10 a 11 (PowerShell 5.1)" 12.5 'Normal' $script:Col.Muted -Margin '0,2,0,14'))

    # technické údaje
    $info = @(Get-IpTechInfo)
    $g = New-Object Windows.Controls.Grid
    foreach ($wd in @('230', '*')) { $cd = New-Object Windows.Controls.ColumnDefinition; $cd.Width = $wd; $g.ColumnDefinitions.Add($cd) }
    $r = 0
    foreach ($x in $info) {
        $rd = New-Object Windows.Controls.RowDefinition; $rd.Height = 'Auto'; $g.RowDefinitions.Add($rd)
        $l = New-IpText $x[0] 13 'SemiBold' -Wrap -Margin '14,7,12,7'; [Windows.Controls.Grid]::SetRow($l, $r); [void]$g.Children.Add($l)
        $vp = New-IpPanel; $vp.Margin = '0,7,14,7'
        $tv = New-Object Windows.Controls.TextBox; $tv.Text = [string]$x[1]; $tv.IsReadOnly = $true; $tv.BorderThickness = '0'; $tv.Background = [Windows.Media.Brushes]::Transparent
        $tv.FontFamily = 'Consolas'; $tv.FontSize = 12.5; $tv.TextWrapping = 'Wrap'; $tv.Padding = '0'
        [void]$vp.Children.Add($tv)
        if ($x[2]) { [void]$vp.Children.Add((New-IpText $x[2] 12 'Normal' $script:Col.Muted -Wrap)) }
        [Windows.Controls.Grid]::SetRow($vp, $r); [Windows.Controls.Grid]::SetColumn($vp, 1); [void]$g.Children.Add($vp)
        if ($r) { $ln = New-IpBorder -BorderColor $script:Col.Line2 -Thickness '0,1,0,0'; [Windows.Controls.Grid]::SetRow($ln, $r); [Windows.Controls.Grid]::SetColumnSpan($ln, 2); [void]$g.Children.Add($ln) }
        $r++
    }
    [void]$d.Children.Add((New-IpBorder -Child $g -Bg $script:Col.Surface -BorderColor $script:Col.Line -Thickness '1' -Radius 10))
    $acts = New-Object Windows.Controls.WrapPanel; $acts.Margin = '0,10,0,0'
    $mk = { param($text, $style, $tag, $click, [bool] $enabled = $true, [string] $tip = '')
        $b = New-IpButton $text $style $tag '0,0,8,8' '12,5'; $b.IsEnabled = $enabled; if ($tip) { $b.ToolTip = $tip }; $b.Add_Click($click); [void]$acts.Children.Add($b) }
    & $mk 'Změnit adresu na NAS…' 'Primary' $null { Invoke-IpSafe { Show-IpNasPathDialog } } $script:S.IsAdmin $(if (-not $script:S.IsAdmin) { 'Jen správce (zápis do HKLM).' } else { '' })
    & $mk 'Otevřít aplikaci na NAS' 'Btn' $st.DeployPath { param($s, $e) Invoke-IpSafe { if (Test-Path -LiteralPath $s.Tag) { Start-Process explorer.exe -ArgumentList "`"$($s.Tag)`"" } else { Show-IpToast "Nedostupné: $($s.Tag)" } } }
    & $mk 'Otevřít log' 'Btn' $null { Invoke-IpSafe { $f = Get-IpLogFile; if ($f -and (Test-Path $f)) { Start-Process notepad.exe -ArgumentList "`"$f`"" } else { Show-IpToast 'Log zatím neexistuje.' } } }
    & $mk 'GitHub (zdrojový kód)' 'Btn' (Get-IpRepoUrl) { param($s, $e) Invoke-IpSafe { Start-Process ([string]$s.Tag) } } $true 'Otevře repozitář s kódem a historií verzí v prohlížeči.'
    & $mk 'Složka logů' 'Btn' $st.LogDirectory { param($s, $e) Invoke-IpSafe { if (Test-Path -LiteralPath $s.Tag) { Start-Process explorer.exe -ArgumentList "`"$($s.Tag)`"" } } }
    & $mk 'Zkopírovat technické údaje' 'Btn' $null { Invoke-IpSafe {
            $t = (@(Get-IpTechInfo) | ForEach-Object { "{0}: {1}{2}" -f $_[0], $_[1], $(if ($_[2]) { "  ($($_[2]))" } else { '' }) }) -join "`r`n"
            $h = @($script:S.Health | ForEach-Object { "  [$($_.State)] $($_.Long): $($_.Title)" }) -join "`r`n"
            [Windows.Clipboard]::SetText("$t`r`nKontroly:`r`n$h`r`nLog: $(Get-IpLogFile)")
            Show-IpToast 'Technické údaje a stav kontrol jsou ve schránce (pro tiket / kolegu).' } } $true 'Údaje výše + stav kontrol + cesta k logu – vložte do tiketu.'
    [void]$d.Children.Add($acts)

    $sec = @(
        @('Jak s aplikací pracovat', @(
                '1 · Úvodní kontrola ověří oprávnění, NAS, internet, instalátor Sophos, písmo Code128, místo na disku a obsah NAS. U každé chyby je postup, co udělat. Pokračovat jde vždy.',
                '2 · Vlevo vyberte balíček. Klik nahradí výběr programy z balíčku, povinný základ zůstává. »Jen povinný základ« začne bez balíčku.',
                '3 · Uprostřed zkontrolujte, co se nainstaluje: verzi (výběr jen když je na NAS víc verzí, doporučená je nejnovější) a pro koho (zelená tečka = doporučení).',
                '4 · Vpravo přidejte nebo odeberte jednotlivé programy. U kategorie jsou tlačítka Vše (vybrat všechny) a Nic (odebrat všechny).',
                '5 · Instalovat vybrané. Instalace běží na pozadí. U programů se štítkem »S OKNEM« dokončete průvodce instalátoru, okno aplikace se mezitím zmenší.',
                '6 · Souhrn ukáže, co se povedlo, co bylo přeskočeno a co vyžaduje pozornost. U chyb je karta s postupem a tlačítky Zkusit znovu / Přeskočit.')),
        @('Kontrolky stavu', @(
                'Zelená = funguje. Oranžová = funguje s problémem (pomalé spojení, starý instalátor…), lze pokračovat. Červená = nefunguje nebo chybí.',
                'Klikněte na kontrolku v horní liště: otevře se okno Stav a návod s aktuálním stavem a postupem krok za krokem.',
                'Stav se kontroluje znovu každou minutu a po každé instalaci.')),
        @('Odkud se instaluje', @(
                'Nejdřív z NAS (offline, bez internetu). Když instalátor na NAS chybí nebo selže a program je ve winget, nainstaluje se z internetu.',
                'Když nefunguje internet, instaluje se jen z NAS. Když nefunguje NAS, jen z internetu.',
                'Aplikace NAS prochází sama: pozná programy podle pravidel v catalog.json, přečte verze z metadat souborů a seřadí je. Nový soubor, přejmenování nebo nová verze se projeví při dalším spuštění bez úprav skriptu.')),
        @('Tichá instalace a okna instalátorů', @(
                'Instalátory se spouštějí bez oken: MSI s /qn, Inno Setup /VERYSILENT, NSIS /S, WiX Burn /quiet, winget --silent. Restart se potlačí a jen doporučí v souhrnu.',
                'Před aktualizací se zavřou běžící programy (uvidíte upozornění). U VPN se předem důvěřuje vydavateli ovladače, aby se Windows neptala.',
                'Když tichý instalátor přesto otevře okno, aplikace to do 25 s zjistí a ukáže kartu s tlačítkem Přepnout do okna. Známá okna odklikne podle pravidla v katalogu.',
                'Programy, které tichou instalaci neumí, se spustí s oknem – musíte je dokončit (případně se v nich přihlásit).')),
        @('Microsoft Office a jazyk', @(
                'Microsoft 365 a Office 2016, 2019, 2024 a 2024 LTSC / Professional Plus se instalují originálním nástrojem Microsoftu (Office Deployment Tool přes winget). U řádku ve sloupci Verze vyberte jazyk: CZ, SK, PL, HU, ENG, nebo podle uživatele. Na příkazové řádce -OfficeLanguage cs-cz.',
                'Licence není součástí: Office 2016 až 2024 se aktivuje klíčem nebo účtem uživatele, LTSC / Professional Plus multilicenčním klíčem. Osobní instalátory na NAS (složky podle jmen) aplikace nespouští – patří konkrétním lidem.',
                'Office 2013: otevře se složka na NAS a instalátor patřící uživateli vybere IT. Office 2007: rozbalí se a spustí průvodce. Obě vydání jsou jen česky a Microsoft je nepodporuje. Instalátor Office 2024 PP z ISO se nepoužívá (nepodepsaný soubor), místo něj je originální Professional Plus.',
                'Na jednom počítači má být jen jedno vydání Office – aplikace na to upozorní. Jazyky a edice: config\catalog.json (officeLanguages, officeProduct, officeChannel).')),
        @('Obsah NAS a výjimky', @(
                'Okno Obsah NAS ukazuje rozpoznané programy a verze, vyloučené soubory (odinstalátory, jazykové balíčky, jiné varianty) a nerozpoznané soubory.',
                'Vyloučený nebo nerozpoznaný soubor jde povolit. Aplikace nejdřív ukáže, proč je vyloučený a co hrozí. Povolení platí jen do zavření instalátoru, nic se neukládá a na NAS se nic nemění.')),
        @('Záloha a přenos dat uživatele', @(
                "Tlačítko Záloha uživatele v horní liště. Karta Zálohovat: vyberte uživatele, co zálohovat (plocha, dokumenty, stažené soubory, obrázky, prohlížeče) a kam. Výchozí cíl: $(if ($st.BackupRoot) { $st.BackupRoot } else { '(nenastaveno)' }) (settings.json backupRoot); poslední zvolený cíl si okno pamatuje pro vás (%LOCALAPPDATA%\InstalaceProgramu\zaloha-cil.txt).",
                'Struktura: <cíl>\<POČÍTAČ>_<login>_<rrrrMMdd-HHmm>\ s podsložkami Plocha, Dokumenty, Stazene, Obrazky, Prohlizece\<prohlížeč>, DPAPI. backup.json popisuje, co je v záloze a s jakým výsledkem, _robocopy.log je podrobný log kopírování.',
                'Složky se hledají podle registru uživatele (User Shell Folders), takže najde i plochu / dokumenty přesměrované do OneDrive nebo jinam. Složka přesměrovaná na server se nezálohuje (data už jsou tam). Soubory jen v cloudu (OneDrive) se nestahují.',
                'Prohlížeče Chrome, Edge, Brave, Opera, Firefox: Jen záložky, nebo Celý profil (záložky, hesla, historie, rozšíření, nastavení – bez mezipaměti). Spuštěný prohlížeč okno nabídne zavřít, jinak by otevřené soubory nešly zkopírovat.',
                'Hesla Chrome / Edge / Brave / Opera šifruje Windows (DPAPI) klíčem účtu. S celým profilem se proto zálohují i klíče DPAPI (AppData\Roaming\Microsoft\Protect). Na novém PC je přečte jen STEJNÝ doménový účet a ani to není zaručené (novější verze prohlížečů vážou šifrování i na počítač). Proto okno před zálohou upozorní na export hesel do CSV na Plochu (návod a tlačítko Otevřít pro každý prohlížeč v části 2) a karta Obnovit ukáže postup importu. CSV je čitelné – po importu smazat. Firefox nese hesla v profilu – přenesou se vždy. Přihlášení na webech (cookies) se většinou nepřenese.',
                'Firefox: po obnově se upraví profiles.ini / installs.ini – obnovený profil se nastaví jako výchozí a přiřadí instalaci Firefoxu na tomto PC (jinak by Firefox nainstalovaný v jiné složce založil nový prázdný profil).',
                'Kopíruje robocopy (/E /XJ /COPY:DAT /MT:8, jako správce /B – čte i profily ostatních bez změny oprávnění). Na původním PC se nic nemění. Po dokončení se oprávnění složky zálohy omezí na SYSTEM, správce, toho, kdo zálohoval, a vlastníka dat (záloha obsahuje hesla).',
                'Karta Obnovit ze zálohy: vyberte zálohu, uživatele na tomto PC (musí se tu aspoň jednou přihlásit) a co obnovit. Novější soubory se nepřepisují (/XO). Celý profil prohlížeče: stávající se přejmenuje na *.pred-obnovou-<datum>, nic se nemaže. Jen záložky: nahradí se jen soubor Bookmarks / places.sqlite (původní se odloží). Klíče DPAPI se jen doplní, stávající se nikdy nepřepíší.',
                'Před zálohou a obnovou se ověří volné místo v cíli; když nestačí, okno upozorní. Během zálohy nebo obnovy nejde spustit instalaci.',
                'Bez práv správce jde zálohovat a obnovit jen vlastní profil (pod vlastním účtem, se svými právy na NAS).')),
        @('Vyčištění PC', @(
                'Tlačítko Vyčistit PC v horní liště. Ukáže, co je na počítači nainstalované, rozdělené do skupin: Microsoft 365 a Office (každý jazyk zvlášť), předinstalované a nepotřebné programy, ostatní programy, software výrobce a technicky nezbytné součásti. Předem jsou zaškrtnuté všechny nepotřebné programy, ostatní skupiny ne. Políčko Přidat / odebrat vše nad skupinou Předinstalované a nepotřebné a nad skupinou Ostatní programy zaškrtne nebo odškrtne celou skupinu. Bez závěrečného potvrzení se nic neodinstaluje.',
                'Rychlý výběr: 365 jen cizí jazyky (ponechá jazyk Windows), 365 všechny jazyky, Všechny nepotřebné. Rychlý výběr nikdy nevybere software výrobce, nezbytné součásti ani trvalou licenci Office; všechny jazyky a nepotřebné nevyberou ani firemní Microsoft 365.',
                'Software výrobce (Lenovo Vantage, Dell Command / SupportAssist, HP Support Assistant, MyASUS…) a technicky nezbytné součásti (ovladače, Visual C++, .NET, Edge, Store, Sophos a další povinné programy) odinstalovat jde, ale při zaškrtnutí vyskočí upozornění, že se to výrazně nedoporučuje, a znovu je vypíše závěrečné potvrzení. Volba se zapíše do logu.',
                'Odinstaluje se tiše: Microsoft 365 přes Click-to-Run, MSI přes msiexec /x /qn, Inno Setup, NSIS a příkaz QuietUninstallString. Odinstalátor bez tichého režimu má štítek S OKNEM – okno je potřeba dokončit. Když tichý režim odmítne (např. Lenovo Smart Meeting), otevře se jeho okno na konci, po ostatních programech. Aplikace ze Store se odeberou všem uživatelům a zruší se i jejich předzřízení pro nové uživatele.',
                'Spuštěné programy Office se před odinstalací 365 zavřou bez uložení (potvrzení na to upozorní). Restart se nespouští, jen doporučí.',
                'Smí jen správce. Běžný uživatel vidí seznam jen k prohlížení a systémová úloha tuto funkci nemá. Program nainstalovaný jen pro uživatele se odinstaluje pod přihlášeným uživatelem, bez práv správce.',
                'Pravidla, co do které skupiny patří: config\cleanup.json (názvy, výrobci, balíčky Store – první pravidlo, které sedí, platí). Výpis bez okna: InstalaceProgramu.ps1 -CleanupReport.')),
        @('Správa a nasazení', @(
                "Backend (celá aplikace) je na NAS: $($st.DeployPath). Nová verze = nakopírovat celou složku (config, src, tools, InstalaceProgramu.ps1, spouštěče) na toto místo. Na PC se nic neinstaluje.",
                'Na plochu stačí jen Instalace-programu.cmd (nebo zástupce Instalace programů.lnk z NAS – má ikonu). Spouštěč hledá aplikaci: vedle sebe → registr HKLM\SOFTWARE\InstalaceProgramu NasPath → řádek set "NAS=..." ve spouštěči.',
                'Změna adresy backendu: tlačítko Změnit adresu na NAS (zapíše NasPath do HKLM tohoto PC, jen správce). Pro všechny PC: GPO Předvolby → Registr, nebo změnit deployPath v settings.json a řádek set "NAS=..." ve spouštěči. Adresu v HKLM nemůže změnit běžný uživatel – jinak by mohl podstrčit skript, který se spustí s právy správce.',
                'Instalace bez UAC pro běžné uživatele: systémová úloha InstalaceProgramu-Broker (nasazení GPO, tools\Install-Broker.ps1 jako SYSTEM – postup v README.md). Ověření na PC: tools\Test-Broker.ps1 jako běžný uživatel.',
                'Nastavení: config\settings.json (cesty, limity, backupRoot, languageForAll, profileDeleteForAll), config\catalog.json (programy, pravidla rozpoznání, balíčky), config\languages.json (jazyky poboček), config\cleanup.json (pravidla vyčištění PC).',
                'Příkazová řádka (bez okna): InstalaceProgramu.ps1 -NoGui, -Bundle, -Items, -DryRun, -Scan, -LanguageReport, -SetLanguage, -CleanupReport – přehled v README.md.')),
        @('Řešení problémů', @(
                'Po dvojkliku se nic neotevře → Diagnostika.cmd (viditelná konzole: PowerShell, práva, ExecutionPolicy, chybějící soubory, systémová úloha). Chybové hlášení se ukládá i do %TEMP%\InstalaceProgramu-chyba-*.txt.',
                'Spouštěč hlásí, že skript nenašel → NAS / VPN nedostupná, nebo špatná adresa backendu: zkontrolujte řádek Aplikace na NAS výše a registr NasPath (reg query HKLM\SOFTWARE\InstalaceProgramu).',
                'Červená kontrolka NAS / Internet → klikněte na ni, okno Stav a návod má postup krok za krokem.',
                'Instalace bez UAC nefunguje (úloha neodpovídá) → restart PC, pak tools\Test-Broker.ps1; když chybí úloha, nasaďte GPO nebo spusťte tools\Install-Broker.ps1 jako správce.',
                'Záloha: položka s upozorněním = některé soubory byly otevřené nebo bez oprávnění (seznam v _robocopy.log v záloze). Zavřete programy uživatele (Outlook, prohlížeč) a zálohujte znovu – nová záloha je vždy samostatná složka.',
                'Záloha na NAS selže s přístupem odepřeným → účet, pod kterým okno běží (u UAC účet správce), nemá zápis do cílové složky. Zvolte jinou složku, nebo nastavte práva na NAS.',
                'Po obnově Chrome / Edge / Brave / Opera nezná hesla → jiný účet, novější prohlížeč, nebo záloha jen záložek. Naimportujte CSV exportované před zálohou (karta Obnovit, Hesla prohlížečů – import), případně synchronizace prohlížeče.',
                'Firefox po obnově ukazuje prázdný profil → about:profiles, u obnoveného profilu Nastavit jako výchozí a restart Firefoxu (původní profil je odložený jako *.pred-obnovou-…).',
                'Vyčištění PC: program po odinstalaci zůstal v seznamu → restartujte PC a klikněte na Načíst znovu. Sophos a podobné zabezpečení má ochranu proti odinstalaci – vypíná ji IT v konzoli.',
                'Kolegovi nebo do tiketu pošlete: tlačítko Zkopírovat technické údaje (nahoře) + log (tlačítko Otevřít log).')),
        @('Kde jsou logy', @(
                "Log: $($st.LogDirectory) (jeden soubor na den, PC_rrrrMMdd.log). Podrobné logy MSI jsou ve stejné složce. Index NAS: $($st.IndexPath). Bez práv správce jsou logy v %LOCALAPPDATA%\InstalaceProgramu\Logs, systémová úloha píše do C:\ProgramData\InstalaceProgramu\Logs.",
                'Záloha: backup.json a _robocopy.log ve složce zálohy. Obnova: log kopírování v %TEMP%\InstalaceProgramu-obnova-*.log (cesta je i ve výsledku obnovy).',
                "Úklid: při spuštění jako správce se mažou logy starší než $($st.LogKeepDays) dní a zbytky pracovních složek instalací starší než $($st.TempKeepDays) dny (settings.json logKeepDays, tempKeepDays; 0 = nemazat).",
                'Vyčištění PC: průběh je v hlavním logu, podrobné logy MSI ve stejné složce (odinstalace_*.log).',
                'Když se aplikace vůbec nespustí, použijte Diagnostika.cmd – vypíše, co chybí.'))
    )
    foreach ($s in $sec) {
        [void]$d.Children.Add((New-IpText $s[0] 19 'Bold' -Margin '0,22,0,8'))
        foreach ($t in $s[1]) { [void]$d.Children.Add((New-IpText $t 14 'Normal' '' -Wrap -Margin '0,0,0,8')) }
    }
    $sv = New-Object Windows.Controls.ScrollViewer; $sv.Content = $d; $w.Content = $sv
}

#endregion

#region Spuštění okna

function Save-IpSnapshot { param($Window, [string] $Name)
    # Vykreslí obsah okna do PNG (i když je okno mimo obrazovku).
    $el = $Window.Content; if (-not $el) { return }
    $w = [int][Math]::Max(1, $el.ActualWidth); $h = [int][Math]::Max(1, $el.ActualHeight)
    $rtb = New-Object Windows.Media.Imaging.RenderTargetBitmap($w, $h, 96, 96, [Windows.Media.PixelFormats]::Pbgra32)
    $rtb.Render($el)
    $enc = New-Object Windows.Media.Imaging.PngBitmapEncoder; $enc.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($rtb))
    $fs = [IO.File]::Create((Join-Path $env:IP_SNAP_DIR "ip-$Name.png")); try { $enc.Save($fs) } finally { $fs.Dispose() }
}

function Set-IpOffscreen { param($Window)
    # Testovací režim: okno mimo viditelnou plochu, aby nerušilo práci na počítači.
    if (-not $env:IP_SNAP_DIR) { return }
    $Window.WindowState = 'Normal'; $Window.WindowStartupLocation = 'Manual'; $Window.Left = -32000; $Window.Top = -32000
    # IP_SNAP_W = šířka hlavního okna pro test (např. 1366 – běžný notebook)
    $mw = if ($env:IP_SNAP_W) { [int]$env:IP_SNAP_W } else { 1680 }
    $dh = if ($env:IP_SNAP_H) { [int]$env:IP_SNAP_H } else { 900 }
    if ($Window -eq $script:S.Win) { $Window.Width = $mw; $Window.Height = 960 } else { $Window.Width = 1240; $Window.Height = $dh }
    $Window.ShowInTaskbar = $false
}

function Invoke-IpDebugView {
    # Jen pro vývoj: IP_DEBUG=start|main|status|nas|manual otevře po první kontrole danou obrazovku;
    # s IP_SNAP_DIR uloží obsah oken do PNG a aplikaci zavře.
    if ($env:IP_SNAP_DIR) {
        $t = New-Object Windows.Threading.DispatcherTimer; $t.Interval = [TimeSpan]::FromSeconds($(if ($env:IP_SNAP_WAIT) { [int]$env:IP_SNAP_WAIT } elseif ($env:IP_DEBUG -in @('backup', 'restore', 'clean')) { 14 } else { 3 }))
        $t.Add_Tick({ param($s, $e) $s.Stop(); Invoke-IpSafe {
                    Save-IpSnapshot $script:S.Win "$($env:IP_DEBUG)-main"
                    foreach ($x in @($script:S.StatusWin, $script:S.NasWin, $script:S.ManualWin, $script:S.L.Win, $script:S.B.Win, $script:S.K.Win)) { if ($x) { Save-IpSnapshot $x "$($env:IP_DEBUG)-dialog"; $x.Close() } }
                    $script:S.Win.Close() } })
        $t.Start()
    }
    switch ($env:IP_DEBUG) {
        'start' { }
        'main' { Set-IpPage 'main'; Select-IpBundle 'kancelar' }
        'status' { Set-IpPage 'main'; Show-IpStatusWindow -Key 'sophos' }
        'nas' { Show-IpNasWindow }
        'manual' { Show-IpManual }
        'lang' { Show-IpLanguageWindow }
        'backup' { Show-IpBackupWindow -Tab 'backup' }
        'restore' { Show-IpBackupWindow -Tab 'restore' }
        'clean' { Show-IpCleanupWindow }
    }
}

function Show-IpApp {
    param([Parameter(Mandatory)] $Settings, [Parameter(Mandatory)] $Catalog, [Parameter(Mandatory)] [string] $SrcDir, [switch] $SelfTest, [switch] $UseBroker)
    Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
    # nápovědu ukázat i u zakázaného prvku – říká, proč je zakázaný
    try { [Windows.Controls.ToolTipService]::ShowOnDisabledProperty.OverrideMetadata([Windows.FrameworkElement], (New-Object Windows.FrameworkPropertyMetadata $true)) } catch { }
    $xaml = [IO.File]::ReadAllText((Join-Path $SrcDir 'MainWindow.xaml'), [Text.Encoding]::UTF8)
    $win = [Windows.Markup.XamlReader]::Load([Xml.XmlReader]::Create((New-Object IO.StringReader $xaml)))
    $script:C = @{}
    foreach ($n in 'HdSub', 'TabStart', 'TabMain', 'LedPanel', 'BtnBackup', 'BtnClean', 'BtnLang', 'BtnNas', 'BtnManual', 'PageStart', 'ColLeft', 'ColRight', 'StartSub', 'CheckList', 'BtnRecheck', 'BtnGo', 'StartMsg', 'PageMain',
        'WhoText', 'BundleList', 'BtnClear', 'MidTitle', 'MidCount', 'ModePanel', 'RbRec', 'RbAll', 'RbUser', 'SelScroll', 'SelList', 'RunPanel', 'SummaryBox', 'SummaryPanel',
        'ProgText', 'Prog', 'ProbList', 'RunList', 'LogBox', 'BtnLog', 'BtnCancel', 'BtnNew', 'BtnInstall', 'SumText', 'TxtSearch', 'SearchHint', 'ChkMissing', 'CmbCat',
        'BusyNote', 'CatScroll', 'CatList', 'Toast', 'ToastText') {
        $script:C[$n] = $win.FindName($n)
        if (-not $script:C[$n]) { throw "V MainWindow.xaml chybí prvek '$n'." }
    }
    $sel = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($i in $Catalog.Items | Where-Object Required) { [void]$sel.Add($i.Id) }
    $script:S = @{
        Settings = $Settings; Catalog = $Catalog; SrcDir = $SrcDir; Win = $win; Queue = New-Object 'System.Collections.Concurrent.ConcurrentQueue[object]'
        Jobs = New-Object System.Collections.ArrayList; Health = @(); Index = $null; Installed = @{}; User = $null; Winget = $null
        Ctx = $null; CtxKey = $null; PlanCache = $null; PlanCtx = $null; PlanIx = $null; PlanFc = $false; CatNames = $null; ViewKey = ''; CanInstall = $false
        CatUi = $null; NotesOpen = $true; NotesErr = 0; Narrow = $false; RetryIds = $null
        OffLang = @{}; Sel = $sel; Bundle = $null; Mode = 'rec'; Scope = @{}; Ver = @{}; Cat = 'Všechny kategorie'; Query = ''; Miss = $false; Run = $null
        Allowed = [ordered]@{}; Done = @{}; Checking = $true; ScanMsg = 'Ověřuji NAS, internet a obsah NAS…'; CheckedAt = $null; Page = 'start'
        StatusWin = $null; StatusKey = 'nas'; NasWin = $null; ManualWin = $null; DebugDone = $false; Updating = $false
        UseBroker = [bool]$UseBroker; IsAdmin = (Test-IpAdmin)
        LangAssign = $(try { Read-IpLanguageAssignments -Settings $Settings } catch { @{} }); Langs = $null
        L = @{
            Win = $null; Data = $null; Loading = $false; Error = ''; Busy = $false; Pending = @{}; Extra = [ordered]@{}; Found = @(); Query = ''; Searching = $false; FindError = ''
            Parts = (New-Object 'System.Collections.Generic.HashSet[string]' (, [string[]]@('keyboard', 'ui', 'region'))); MachineSel = @{ SystemLocale = ''; TimeZone = '' }
            Log = New-Object System.Collections.ArrayList; Done = $null; SelfSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
            Scroll = $null; ScrollTo = 0; SumText = $null; SaveBtn = $null; Del = (New-Object 'System.Collections.Generic.HashSet[string]'); ThenSave = $false; PrevDone = $null
        }
        # okno Záloha uživatele
        B = @{
            Win = $null; Tab = 'backup'; Users = $null; UsersLoading = $false; Error = ''; Sid = ''; Items = @{}; Paths = @{}; SelBy = @{}
            ItemsLoading = (New-Object 'System.Collections.Generic.HashSet[string]'); Target = ''; Busy = $false; Op = ''; State = $null
            Log = New-Object System.Collections.ArrayList; LogOpen = $false; Prog = $null; ItemState = [ordered]@{}; Done = $null; DestPath = ''
            RRoot = ''; Backups = $null; ListLoading = $false; ListError = ''; Pick = ''; RSid = ''; RSel = (New-Object 'System.Collections.Generic.HashSet[string]'); PwAck = @{}
            Scroll = $null; ScrollTo = 0; SumText = $null; GoBtn = $null; StopBtn = $null; ProgBar = $null; ProgText = $null
        }
        # okno Vyčištění PC
        K = @{
            Win = $null; Data = $null; Init = $false; Loading = $false; Error = ''; Busy = $false; State = $null; Done = $null; ItemState = [ordered]@{}
            Sel = (New-Object 'System.Collections.Generic.HashSet[string]'); Open = (New-Object 'System.Collections.Generic.HashSet[string]' (, [string[]]@('office', 'bloat')))
            Log = New-Object System.Collections.ArrayList; Scroll = $null; ScrollTo = 0; SumText = $null; GoBtn = $null; StopBtn = $null
        }
        Root = (Split-Path -Parent $SrcDir)
        Pool = $null; AppxCache = [hashtable]::Synchronized(@{})
    }
    $script:C.HdSub.Text = "$([Environment]::MachineName) · v$(Get-IpVersion)"

    $win.Dispatcher.Add_UnhandledException({ param($s, $e) $e.Handled = $true; Write-IpUiError $e.Exception })
    $win.Add_SizeChanged({ Invoke-IpSafe { Set-IpColumns } })
    $script:C.TabStart.Add_Click({ Invoke-IpSafe { Set-IpPage 'start' } })
    $script:C.TabMain.Add_Click({ Invoke-IpSafe { Set-IpPage 'main' } })
    $script:C.BtnGo.Add_Click({ Invoke-IpSafe { Set-IpPage 'main' } })
    $script:C.BtnRecheck.Add_Click({ Invoke-IpSafe { Start-IpHealthCheck -Rescan $true } })
    $script:C.BtnBackup.Add_Click({ Invoke-IpSafe { Show-IpBackupWindow } })
    $script:C.BtnClean.Add_Click({ Invoke-IpSafe { Show-IpCleanupWindow } })
    $script:C.BtnLang.Add_Click({ Invoke-IpSafe { Show-IpLanguageWindow } })
    $script:C.BtnNas.Add_Click({ Invoke-IpSafe { Show-IpNasWindow } })
    $script:C.BtnManual.Add_Click({ Invoke-IpSafe { Show-IpManual } })
    $script:C.BtnClear.Add_Click({ Invoke-IpSafe { Clear-IpSelection } })
    $script:C.BtnInstall.Add_Click({ Invoke-IpSafe { Start-IpInstall } })
    $script:C.BtnCancel.Add_Click({ Invoke-IpSafe { $script:S.Run.State['Cancel'] = $true; Update-IpRun } })
    $script:C.BtnNew.Add_Click({ Invoke-IpSafe { $script:S.Run = $null; Update-IpAll } })
    $script:C.BtnLog.Add_Click({ Invoke-IpSafe { $f = Get-IpLogFile; if ($f -and (Test-Path $f)) { Start-Process notepad.exe -ArgumentList "`"$f`"" } } })
    foreach ($rb in 'RbRec', 'RbAll', 'RbUser') { $script:C[$rb].Add_Checked({ param($s, $e) Invoke-IpSafe { $script:S.Mode = @{ RbRec = 'rec'; RbAll = 'all'; RbUser = 'user' }[$s.Name]; $script:S.Scope = @{}; if ($script:S.Health) { Update-IpMiddle } } }) }
    # seznam se překreslí až po krátké odmlce v psaní, ne po každém písmenu
    $script:SearchTimer = New-Object Windows.Threading.DispatcherTimer; $script:SearchTimer.Interval = [TimeSpan]::FromMilliseconds(200)
    $script:SearchTimer.Add_Tick({ $script:SearchTimer.Stop(); Invoke-IpSafe { Update-IpCatalog } })
    $script:C.TxtSearch.Add_TextChanged({ param($s, $e) Invoke-IpSafe { $script:S.Query = $s.Text; $script:C.SearchHint.Visibility = if ($s.Text) { 'Collapsed' } else { 'Visible' }; $script:SearchTimer.Stop(); $script:SearchTimer.Start() } })
    $script:C.ChkMissing.Add_Click({ param($s, $e) Invoke-IpSafe { $script:S.Miss = [bool]$s.IsChecked; Update-IpCatalog } })
    $script:C.CmbCat.Add_SelectionChanged({ param($s, $e) Invoke-IpSafe { if (-not $script:S.Updating -and $s.SelectedItem) { $script:S.Cat = [string]$s.SelectedItem; Update-IpCatalog } } })
    $win.Add_Closing({ param($s, $e)
            if (Test-IpBusy) {
                $a = [Windows.MessageBox]::Show('Instalace stále běží. Opravdu zavřít? Právě instalovaný program se dokončí na pozadí, další se už nespustí.', 'Instalace programů', 'YesNo', 'Warning')
                if ($a -ne 'Yes') { $e.Cancel = $true; return }
            }
            if ($script:S.B.Busy) {
                $a = [Windows.MessageBox]::Show('Záloha nebo obnova dat uživatele stále běží. Opravdu zavřít? Kopírování se zastaví a záloha zůstane neúplná.', 'Instalace programů', 'YesNo', 'Warning')
                if ($a -ne 'Yes') { $e.Cancel = $true; return }
            }
            if ($script:S.K.Busy) {
                $a = [Windows.MessageBox]::Show('Odinstalace programů stále běží. Opravdu zavřít? Právě spuštěný odinstalátor doběhne, další se už nespustí.', 'Instalace programů', 'YesNo', 'Warning')
                if ($a -ne 'Yes') { $e.Cancel = $true; return }
            }
            if ($script:S.L.Busy) {
                $a = [Windows.MessageBox]::Show('Nastavení jazyka nebo mazání profilů stále běží. Opravdu zavřít? Může zůstat nedokončené.', 'Instalace programů', 'YesNo', 'Warning')
                if ($a -ne 'Yes') { $e.Cancel = $true; return }
            }
            # až po všech dotazech – Ne u kteréhokoli nechá vše běžet
            foreach ($st in @($(if (Test-IpBusy) { $script:S.Run.State }), $script:S.B.State, $script:S.K.State)) { if ($st) { $st['Cancel'] = $true } } })

    $timer = New-Object Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(250)
    $timer.Add_Tick({ Invoke-IpSafe { Invoke-IpPump } })
    $timer.Start()
    $pulse = New-Object Windows.Threading.DispatcherTimer
    $pulse.Interval = [TimeSpan]::FromSeconds(60)
    # Průběžná kontrola jen když je aplikace v popředí (na pozadí by zbytečně zatěžovala PC);
    # po návratu do okna se hned doběhne, pokud je poslední kontrola starší než minuta.
    $pulse.Add_Tick({ Invoke-IpSafe {
                $active = @(@($script:S.Win, $script:S.L.Win, $script:S.B.Win, $script:S.K.Win, $script:S.NasWin, $script:S.StatusWin, $script:S.ManualWin) | Where-Object { $_ -and $_.IsActive }).Count
                if ($active -and $script:S.Win.WindowState -ne 'Minimized' -and -not (Test-IpBusy) -and -not $script:S.Checking -and -not $script:S.B.Busy -and -not $script:S.K.Busy) { Start-IpHealthCheck -Rescan $false -Light } } })
    $pulse.Start()
    $win.Add_Activated({ Invoke-IpSafe {
                if ($script:S.CheckedAt -and ((Get-Date) - $script:S.CheckedAt).TotalSeconds -gt 70 -and -not (Test-IpBusy) -and -not $script:S.Checking -and -not $script:S.B.Busy -and -not $script:S.K.Busy) { Start-IpHealthCheck -Rescan $false -Light } } })

    Write-IpLog -Settings $Settings -Message "=== Start Instalace programů v3 na $([Environment]::MachineName) jako $([Environment]::UserDomainName)\$([Environment]::UserName) ==="
    Update-IpAll
    Start-IpHealthCheck -Rescan $true
    if (-not $SelfTest -and $script:S.IsAdmin) { Start-IpJob -Kind 'tidy' -Script { param($Settings) Clear-IpOldFiles -Settings $Settings } -Params @{ Settings = $Settings } }
    if ($SelfTest) {
        # Test bez zobrazení: dokončí kontrolu na pozadí, vykreslí všechny části a zavře se.
        $sw = [Diagnostics.Stopwatch]::StartNew()
        while ($script:S.Checking -and $sw.Elapsed.TotalSeconds -lt 180) {
            $win.Dispatcher.Invoke([Action] { Invoke-IpPump }, 'Background'); Start-Sleep -Milliseconds 200
        }
        Set-IpPage 'main'; Select-IpBundle 'kancelar'; Update-IpAll
        $script:S.StatusKey = 'nas'
        $timer.Stop(); $pulse.Stop()
        return [pscustomobject]@{ Health = $script:S.Health; Selected = @(Get-IpSelected | ForEach-Object Id); Rows = $script:C.SelList.Children.Count; Catalog = $script:C.CatList.Children.Count; Notes = (Get-IpNotes) }
    }
    Set-IpOffscreen $win
    [void]$win.ShowDialog()
    $timer.Stop(); $pulse.Stop()
    # zastavená záloha: počkat, až úloha ukončí robocopy (jinak by kopíroval dál)
    if ($script:S.B.State -and $script:S.B.State['Cancel']) {
        $sw = [Diagnostics.Stopwatch]::StartNew()
        while ($sw.Elapsed.TotalSeconds -lt 15 -and @($script:S.Jobs | Where-Object { $_.Kind -eq 'bkrun' -and -not $_.Handle.IsCompleted }).Count) { Start-Sleep -Milliseconds 200 }
    }
    if ($script:S.Pool -and -not @($script:S.Jobs | Where-Object { -not $_.Handle.IsCompleted }).Count) { try { $script:S.Pool.Dispose() } catch { } }
}

#endregion

Export-ModuleMember -Function 'Show-IpApp'
