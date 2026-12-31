#requires -version 5.1
<#
    Jordan's PC Optimizer
    ----------------------
    A single-file Windows optimizer with a WinUI-style WPF interface.
    Pending changes have a checkbox and a risk tag; active changes show a
    status label. Changes marked EXPERIMENTAL can break things on some
    machines, so try them one at a time.

    Run:  Right-click "Start Jordans PC Optimizer.cmd" -> Run, or use the one line in README.md
    Test: powershell -File PcOptimizer.ps1 -SelfTest
#>
[CmdletBinding()]
param([switch]$SelfTest, [switch]$SmokeTest, [switch]$NoElevate, [switch]$SliderTest, [switch]$SearchTest, [switch]$FeatureTest, [switch]$BackupTest, [switch]$RestoreTest, [switch]$ApplyTest, [switch]$TakeOver, [string]$StartTab = 'All')

$ErrorActionPreference = 'Stop'

# The one-line launch runs this text in memory, with no script file. Keep the
# source so the app can hand itself to an elevated or reopened window, and put
# the saved state in a per-user folder for that case.
$script:ScriptPath = $PSCommandPath
$script:InMemory = -not $script:ScriptPath
$script:TempRoot = [IO.Path]::GetFullPath($env:TEMP).TrimEnd('\')
$script:TempRun = $false
$script:AppText = $null
$script:TempRunFile = $null
$script:KeepTempFile = $false
if ($script:InMemory) {
    # The short one-liner passes the downloaded text in $j. iex does not set Definition.
    if (-not $script:AppText -and $j -is [string] -and $j.Length -gt 1000 -and $j.Contains('Jordans PC Optimizer')) { $script:AppText = $j }
    $definition = $MyInvocation.MyCommand.Definition
    if ($definition -and $definition.Length -gt 1000 -and $definition.Contains('Jordans PC Optimizer')) { $script:AppText = $definition }
} else {
    $script:TempRun = ([IO.Path]::GetDirectoryName($script:ScriptPath) -eq $script:TempRoot) -and ([IO.Path]::GetFileName($script:ScriptPath) -like 'jpo-run-*.ps1')
    if ($script:TempRun) {
        $script:TempRunFile = $script:ScriptPath
        # Keep the text so a temp cleanup can never leave this window without a file to reopen.
        try { $script:AppText = Get-Content -LiteralPath $script:ScriptPath -Raw } catch { }
    }
}
$script:Root = $PSScriptRoot
if (-not $script:Root -or $script:TempRun) { $script:Root = Join-Path $env:LOCALAPPDATA 'JordansPCOptimizer' }
if (-not (Test-Path -LiteralPath $script:Root)) { New-Item -ItemType Directory -Path $script:Root -Force | Out-Null }
if ($script:InMemory -or $script:TempRun) {
    # A window that was killed can leave its launch copy behind. Remove old ones.
    try {
        $stale = (Get-Date).AddDays(-1)
        Get-ChildItem -LiteralPath $script:TempRoot -Filter 'jpo-run-*.ps1' -File -ErrorAction SilentlyContinue |
            Where-Object { $_.LastWriteTime -lt $stale -and $_.FullName -ne $script:TempRunFile } | Remove-Item -Force -ErrorAction SilentlyContinue
    } catch { }
}

function Get-AppText {
    if ($script:AppText) { return $script:AppText }
    if ($script:ScriptPath) { return (Get-Content -LiteralPath $script:ScriptPath -Raw) }
    return $null
}

function Get-RunFile {
    # The admin prompt and the theme switch need a file to start. In memory mode
    # write the exact running text to one temporary file, then delete it on close.
    if ($script:TempRunFile -and (Test-Path -LiteralPath $script:TempRunFile)) { return $script:TempRunFile }
    if ($script:ScriptPath -and (Test-Path -LiteralPath $script:ScriptPath)) { return $script:ScriptPath }
    if (-not $script:AppText) { return $null }
    $file = Join-Path $script:TempRoot ('jpo-run-' + [guid]::NewGuid().ToString('N') + '.ps1')
    [IO.File]::WriteAllText($file, $script:AppText, [Text.Encoding]::ASCII)
    $script:TempRunFile = $file
    return $script:TempRunFile
}

$script:LogDir = Join-Path $script:Root 'logs'
if (-not (Test-Path -LiteralPath $script:LogDir)) { New-Item -ItemType Directory -Path $script:LogDir -Force | Out-Null }
$script:LogPath = Join-Path $script:LogDir ('optimizer-{0}.log' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))

$script:State = @{}      # checkbox state, id -> bool
$script:Search = ''
$script:DetectCache = @{}   # tweak id -> applied (true/false)
$script:DebloatAppsCache = $null
$script:DebloatChecks = @()
$script:DebloatCount = $null
$script:DebloatRemove = $null
$script:AllTasks = $null
$script:MpExclusions = @()
$script:QosPolicies = @()
$script:DetectPrefetch = $null
$script:DetectSnapshot = $null
$script:ServiceStart = $null
$script:NetProps = $null
$script:DohServers = $null
$script:DnsClientAddresses = $null
$script:NetshTcp = $null
$script:NetshTeredo = $null
$script:MmAgent = $null
$script:CompatFlags = @{}
$script:GpuPrefs = @{}
$script:Ifeo = @{}
$script:NetPropPattern = 'Interrupt Moderation|Energy-Efficient|Green Ethernet|Large Send Offload|Flow Control'
$script:PrefetchServices = @('SysMain', 'WSearch', 'WerSvc', 'XblAuthManager', 'MapsBroker')
$script:Applied = @{}    # detected state, id -> bool
$script:Filter = 'All'
$script:StateFilter = 'All'
$script:TestAutoOk = $false
$script:Busy = $false
$script:LogBox = $null
$script:Status = $null
$script:FastestDns = $null

# ---------------------------------------------------------------- logging

function Write-Log {
    param([string]$Message, [string]$Level = 'info')
    $line = '[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $Message
    try { Add-Content -LiteralPath $script:LogPath -Value $line -Encoding UTF8 } catch { }
    if ($script:LogBox) {
        try {
            $script:LogBox.AppendText($line + "`r`n")
            $script:LogBox.ScrollToEnd()
        } catch { }
    }
    Write-Verbose $line
}

# ---------------------------------------------------------------- helpers

function Set-RegValue {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Name,
        $Value,
        [string]$Kind = 'DWord'
    )
    if ($script:Recording) { Add-BackupReg -Path $Path -Name $Name }
    if (-not (Test-Path -LiteralPath $Path)) { New-Item -Path $Path -Force | Out-Null }
    New-ItemProperty -LiteralPath $Path -Name $Name -Value $Value -PropertyType $Kind -Force | Out-Null
}

function Get-RegValue {
    param([string]$Path, [string]$Name)
    try {
        $key = Get-ItemProperty -LiteralPath $Path -ErrorAction Stop
        if ($key.PSObject.Properties.Name -contains $Name) { return $key.$Name }
    } catch { }
    return $null
}

function Remove-RegValue {
    param([string]$Path, [string]$Name)
    try { Remove-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction Stop } catch { }
}

function Test-DefenderTamper {
    try { return [bool](Get-MpComputerStatus -ErrorAction Stop).IsTamperProtected } catch { return $null }
}

function Get-SampleConsent {
    # The effective value is what Defender will do, so a policy that Windows blocked cannot look active.
    try { return [int](Get-MpPreference -ErrorAction Stop).SubmitSamplesConsent } catch { }
    $policy = Get-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Spynet' 'SubmitSamplesConsent'
    if ($null -ne $policy) { return [int]$policy }
    return Get-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows Defender\Spynet' 'SubmitSamplesConsent'
}

function Set-SampleConsent {
    param([int]$Value = 2, [switch]$Default)
    if ((Test-DefenderTamper) -eq $true) {
        throw 'Windows tamper protection blocks this change from an app. Open Windows Security, select Virus and threat protection, then Manage settings, and change Automatic sample submission there.'
    }
    $policy = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Spynet'
    $before = Get-RegValue $policy 'SubmitSamplesConsent'
    if ($Default) { Remove-RegValue $policy 'SubmitSamplesConsent' } else { Set-RegValue $policy 'SubmitSamplesConsent' $Value }
    for ($i = 0; $i -lt 6; $i++) {
        $now = Get-SampleConsent
        if ($null -ne $now) {
            if ($Default -and [int]$now -ne 2) { return }
            if (-not $Default -and [int]$now -eq $Value) { return }
        }
        Start-Sleep -Milliseconds 400
    }
    try {
        if ($null -eq $before) { Remove-RegValue $policy 'SubmitSamplesConsent' } else { Set-RegValue $policy 'SubmitSamplesConsent' $before }
    } catch { }
    throw 'Windows did not keep the new sample setting. Change Automatic sample submission in Windows Security instead.'
}

function Set-Svc {
    param([string]$Name, [string]$StartupType, [switch]$Stop)
    if ($script:Recording) { Add-BackupService -Name $Name }
    $svc = Get-Service -Name $Name -ErrorAction SilentlyContinue
    if (-not $svc) { return }
    Set-Service -Name $Name -StartupType $StartupType -ErrorAction SilentlyContinue | Out-Null
    if ($Stop -and $svc.Status -eq 'Running') {
        Stop-Service -Name $Name -Force -ErrorAction SilentlyContinue
    }
}

function Test-RegSpec {
    param($r)
    $v = Get-RegValue $r.Path $r.Name
    if ($null -eq $v) { return $false }
    return ([string]$v -eq [string]$r.Value)
}

function Test-RegSpecList {
    param($Specs)
    foreach ($r in @($Specs)) { if (-not (Test-RegSpec $r)) { return $false } }
    return $true
}

function Set-RegSpec {
    param($r)
    $kind = if ($r.Kind) { $r.Kind } else { 'DWord' }
    Set-RegValue -Path $r.Path -Name $r.Name -Value $r.Value -Kind $kind
}

function Reset-RegSpec {
    param($r)
    $kind = if ($r.Kind) { $r.Kind } else { 'DWord' }
    if ($null -eq $r.Original -or "$($r.Original)" -eq '<RemoveEntry>') { Remove-RegValue $r.Path $r.Name }
    else { Set-RegValue -Path $r.Path -Name $r.Name -Value $r.Original -Kind $kind }
}

# Some debloat changes remove a whole registry key instead of setting a value.
# reg.exe handles the '*' key names in the sharing handlers, which a PowerShell
# drive path can treat as a wildcard. Input paths use the HKLM:\ form for
# Test-Path and are converted for reg.exe.

function ConvertTo-RegExePath {
    param([string]$Path)
    return ($Path -replace '^HK(LM|CU|U|CR):', 'HK$1')
}

function Remove-RegKey {
    param([string]$Path)
    if (Test-Path -LiteralPath $Path) {
        & reg.exe delete (ConvertTo-RegExePath $Path) /f 2>&1 | Out-Null
    }
}

function New-RegKey {
    param([string]$Path, [string]$Default)
    $p = ConvertTo-RegExePath $Path
    if ($PSBoundParameters.ContainsKey('Default')) { & reg.exe add $p /ve /d $Default /f 2>&1 | Out-Null }
    else { & reg.exe add $p /f 2>&1 | Out-Null }
    if ($LASTEXITCODE -ne 0) { throw "The registry key could not be created: $Path" }
}

function Test-RegKeyAbsent {
    param([string[]]$Paths)
    foreach ($p in @($Paths)) { if (Test-Path -LiteralPath $p) { return $false } }
    return $true
}

function Test-FolderDeny {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    try {
        $acl = Get-Acl -LiteralPath $Path -ErrorAction Stop
        foreach ($a in @($acl.Access)) {
            if ($a.AccessControlType -ne 'Deny') { continue }
            $sid = $a.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value
            if ($sid -eq 'S-1-1-0') { return $true }
        }
    } catch { }
    return $false
}

function Set-FolderDeny {
    param([string]$Path, [switch]$Remove)
    if (-not (Test-Path -LiteralPath $Path)) { New-Item -ItemType Directory -Path $Path -Force | Out-Null }
    if ($Remove) { & icacls.exe $Path /remove:d '*S-1-1-0' 2>&1 | Out-Null }
    else { & icacls.exe $Path /deny '*S-1-1-0:(W)' 2>&1 | Out-Null }
    if ($LASTEXITCODE -ne 0) { throw "The folder permissions could not be changed: $Path" }
}

function DoEvents {
    try { [System.Windows.Forms.Application]::DoEvents() } catch { }
}

# ---------------------------------------------------------------- tweak model

function New-Tweak {
    param(
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Cat,
        [Parameter(Mandatory)][string]$Desc,
        [string]$Risk = 'Low',
        [switch]$Exp,
        [switch]$OneShot,
        [string]$Note = '',
        [string]$Group = '',
        $Reg = $null,
        [scriptblock]$Detect,
        [scriptblock]$Apply,
        [scriptblock]$Undo
    )
    if ($Reg -and -not $Detect) {
        $Detect = { param($t) Test-RegSpecList $t.Reg }
        $Apply = { param($t) foreach ($r in $t.Reg) { Set-RegSpec $r } }
        $Undo = { param($t) foreach ($r in $t.Reg) { Reset-RegSpec $r } }
    }
    [pscustomobject]@{
        Id      = $Id
        Name    = $Name
        Cat     = $Cat
        Desc    = $Desc
        Risk    = $Risk
        Exp     = [bool]$Exp
        OneShot = [bool]$OneShot
        Note    = $Note
        Group   = $Group
        Reg     = $Reg
        Detect  = $Detect
        Apply   = $Apply
        Undo    = $Undo
    }
}

function New-RegTweak {
    param(
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Group,
        [Parameter(Mandatory)][string]$Desc,
        [string]$Risk = 'Low',
        [switch]$Exp,
        [string]$Note = '',
        [array]$Reg
    )
    New-Tweak -Id $Id -Name $Name -Cat 'Debloat' -Group $Group -Desc $Desc -Risk $Risk -Exp:$Exp -Note $Note -Reg $Reg
}

# ---------------------------------------------------------------- startup prefetch
#
# These checks ask Windows for state through CIM and netsh. On a cold start
# each call can take a second, so read them once in a background runspace
# while the window is being built. The Detect blocks still decide the state;
# this only fills the values they read.

function Start-DetectPrefetch {
    if ($script:DetectPrefetch) { return }
    try {
        $rs = [runspacefactory]::CreateRunspace()
        $rs.ApartmentState = 'MTA'
        $rs.ThreadOptions = 'ReuseThread'
        $rs.Open()
        $ps = [powershell]::Create()
        $ps.Runspace = $rs
        [void]$ps.AddScript({
            param($pattern, $names)
            $ErrorActionPreference = 'SilentlyContinue'
            $snap = [ordered]@{
                Services = @{}
                NetProps = @()
                Doh = @()
                Dns = @()
                Mp = @()
                Qos = @()
                Mm = $null
                Tcp = ''
                Teredo = ''
            }
            foreach ($name in $names) {
                try { $snap.Services[$name] = "$((Get-Service -Name $name -ErrorAction Stop).StartType)" } catch { $snap.Services[$name] = '' }
            }
            try {
                $snap.NetProps = @(Get-CimInstance -Namespace root/StandardCimv2 -ClassName MSFT_NetAdapterAdvancedPropertySettingData -ErrorAction Stop |
                    Where-Object { $_.DisplayName -match $pattern } |
                    ForEach-Object { [pscustomobject]@{ DisplayName = $_.DisplayName; DisplayValue = "$($_.DisplayValue)"; ValidDisplayValues = @($_.ValidDisplayValues) } })
            } catch { }
            try {
                $snap.Doh = @(Get-CimInstance -Namespace root/StandardCimv2 -ClassName MSFT_DNSClientDohServerAddress -ErrorAction Stop |
                    ForEach-Object { [pscustomobject]@{ ServerAddress = "$($_.ServerAddress)"; AutoUpgrade = [bool]$_.AutoUpgrade } })
            } catch { }
            try {
                $snap.Dns = @(Get-CimInstance -Namespace root/StandardCimv2 -ClassName MSFT_DNSClientServerAddress -ErrorAction Stop |
                    Where-Object { $_.AddressFamily -eq 2 } | ForEach-Object { ,@($_.ServerAddresses) })
            } catch { }
            try {
                $m = Get-CimInstance -Namespace root/Microsoft/Windows/Defender -ClassName MSFT_MpPreference -ErrorAction Stop
                $snap.Mp = @($m.ExclusionPath | Where-Object { $_ -and "$_" -notlike 'N/A*' })
            } catch { }
            try {
                $snap.Qos = @(Get-CimInstance -Namespace root/StandardCimv2 -ClassName MSFT_NetQosPolicySettingData -ErrorAction Stop | ForEach-Object { "$($_.Name)" })
            } catch { }
            try {
                $mm = Get-CimInstance -Namespace root/Microsoft/Windows/MemoryCompression -ClassName MSFT_MMAgent -ErrorAction Stop
                if ($null -ne $mm) { $snap.Mm = [bool]$mm.MemoryCompression }
            } catch { }
            try { $snap.Tcp = ((netsh int tcp show global) -join "`n") } catch { }
            try { $snap.Teredo = ((netsh interface teredo show state) -join "`n") } catch { }
            $snap | ConvertTo-Json -Depth 5 -Compress
        }, $script:NetPropPattern, $script:PrefetchServices)
        $handle = $ps.BeginInvoke()
        $script:DetectPrefetch = [pscustomobject]@{ PowerShell = $ps; Handle = $handle; Runspace = $rs }
    } catch {
        $script:DetectPrefetch = $null
    }
}

function Get-DetectSnapshot {
    if ($script:DetectSnapshot) { return $script:DetectSnapshot }
    if (-not $script:DetectPrefetch) { Start-DetectPrefetch }
    if (-not $script:DetectPrefetch) { return $null }
    $job = $script:DetectPrefetch
    $script:DetectPrefetch = $null
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $raw = $null
    try {
        if ($job.Handle.AsyncWaitHandle.WaitOne(6000)) {
            $out = @($job.PowerShell.EndInvoke($job.Handle))
            if ($out.Count -gt 0) { $raw = $out[-1] }
        } else {
            try { $job.PowerShell.Stop() } catch { }
        }
    } catch { }
    finally {
        try { $job.PowerShell.Dispose() } catch { }
        try { $job.Runspace.Dispose() } catch { }
    }
    if ($raw) {
        try { $script:DetectSnapshot = $raw | ConvertFrom-Json } catch { $script:DetectSnapshot = $null }
    }
    $sw.Stop()
    if (-not $script:DetectSnapshot) { Write-Log 'State snapshot was not ready. Falling back to direct checks.' 'warn' }
    elseif ($sw.ElapsedMilliseconds -gt 250) { Write-Log ("State snapshot ready in {0} ms" -f $sw.ElapsedMilliseconds) }
    return $script:DetectSnapshot
}

function Start-GameScan {
    if ($script:GameScan) { return }
    try {
        $rs = [runspacefactory]::CreateRunspace()
        $rs.ApartmentState = 'MTA'
        $rs.ThreadOptions = 'ReuseThread'
        $rs.Open()
        $ps = [powershell]::Create()
        $ps.Runspace = $rs
        [void]$ps.AddScript({
            $ErrorActionPreference = 'SilentlyContinue'
            $roots = @(
                'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
                'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
            )
            $hints = 'steamapps', 'Epic Games', 'Ubisoft Game Launcher\games', 'Riot Games', 'Battle.net', 'Origin Games', 'GOG Games', 'XboxGames'
            $list = New-Object System.Collections.ArrayList
            $seen = @{}
            foreach ($r in $roots) {
                foreach ($app in @(Get-ItemProperty $r -ErrorAction SilentlyContinue)) {
                    if (-not $app.InstallLocation -or -not $app.DisplayName) { continue }
                    $loc = "$($app.InstallLocation)".TrimEnd('\')
                    $isGame = $false
                    foreach ($h in $hints) { if ($loc -like "*$h*") { $isGame = $true; break } }
                    if (-not $isGame) { continue }
                    $key = "$($app.DisplayName)".ToLower()
                    if ($seen.ContainsKey($key)) { continue }
                    $seen[$key] = $true
                    $launcher = 'Launcher'
                    if ($loc -like '*steamapps*') { $launcher = 'Steam' }
                    elseif ($loc -like '*Epic*') { $launcher = 'Epic' }
                    elseif ($loc -like '*Ubisoft*') { $launcher = 'Ubisoft' }
                    elseif ($loc -like '*Riot*') { $launcher = 'Riot' }
                    [void]$list.Add([pscustomobject]@{ Name = "$($app.DisplayName)"; Folder = $loc; Launcher = $launcher; AppId = '' })
                }
            }
            ConvertTo-Json -InputObject @($list) -Depth 3 -Compress
        })
        $handle = $ps.BeginInvoke()
        $script:GameScan = [pscustomobject]@{ PowerShell = $ps; Handle = $handle; Runspace = $rs }
    } catch {
        Write-Log ('Game scan start failed: ' + $_.Exception.Message) 'warn'
        $script:GameScan = $null
    }
}

function Get-GameScanCandidates {
    param([int]$WaitMs = 10000)
    if (-not $script:GameScan) { Start-GameScan }
    if (-not $script:GameScan) { return @() }
    $job = $script:GameScan
    $script:GameScan = $null
    $raw = $null
    try {
        if ($job.Handle.AsyncWaitHandle.WaitOne($WaitMs)) {
            $out = @($job.PowerShell.EndInvoke($job.Handle))
            if ($out.Count -gt 0) { $raw = $out[-1] }
        } else {
            Write-Log 'Game scan timed out.' 'warn'
            try { $job.PowerShell.Stop() } catch { }
        }
    } catch { Write-Log ('Game scan read failed: ' + $_.Exception.Message) 'warn' }
    finally {
        try { $job.PowerShell.Dispose() } catch { }
        try { $job.Runspace.Dispose() } catch { }
    }
    if (-not $raw) { return @() }
    try {
        # Windows PowerShell returns a top-level JSON array as one object here.
        # Flatten it once so callers can loop over the games.
        $parsed = New-Object System.Collections.ArrayList
        foreach ($item in ($raw | ConvertFrom-Json)) { [void]$parsed.Add($item) }
        return @($parsed)
    } catch { Write-Log ('Game scan parse failed: ' + $_.Exception.Message) 'warn'; return @() }
}

$script:GameScan = $null
if (-not $SelfTest) { Start-DetectPrefetch; Start-GameScan }

# ---------------------------------------------------------------- the tweaks

$script:DebloatAppList = @(
    @{ Id = 'Microsoft.3DBuilder'; Safe = $true; Name = '3D Builder' }
    @{ Id = 'Microsoft.Microsoft3DViewer'; Safe = $true; Name = '3D Viewer' }
    @{ Id = 'Microsoft.Print3D'; Safe = $true; Name = '3D Viewer' }
    @{ Id = 'ACGMediaPlayer'; Safe = $true; Name = 'ACG Media Player' }
    @{ Id = 'ActiproSoftwareLLC'; Safe = $true; Name = 'Actipro Software LLC' }
    @{ Id = 'AdobeSystemsIncorporated.AdobePhotoshopExpress'; Safe = $true; Name = 'Adobe Photoshop Express' }
    @{ Id = 'Microsoft.Windows.AIHub'; Safe = $true; Name = 'AI Hub' }
    @{ Id = 'Amazon.com.Amazon'; Safe = $true; Name = 'Amazon' }
    @{ Id = 'Asphalt8Airborne'; Safe = $true; Name = 'Asphalt 8 Airborne' }
    @{ Id = 'AutodeskSketchBook'; Safe = $true; Name = 'Autodesk Sketch Book' }
    @{ Id = 'Microsoft.BingFinance'; Safe = $true; Name = 'Bing Finance' }
    @{ Id = 'Microsoft.BingFoodAndDrink'; Safe = $true; Name = 'Bing Food & Drink' }
    @{ Id = 'Microsoft.BingHealthAndFitness'; Safe = $true; Name = 'Bing Health & Fitness' }
    @{ Id = 'Microsoft.BingSports'; Safe = $true; Name = 'Bing Sports' }
    @{ Id = 'Microsoft.BingTranslator'; Safe = $true; Name = 'Bing Translator' }
    @{ Id = 'Microsoft.BingTravel'; Safe = $true; Name = 'Bing Travel' }
    @{ Id = 'king.com.BubbleWitch3Saga'; Safe = $true; Name = 'Bubble Witch 3 Saga' }
    @{ Id = 'CaesarsSlotsFreeCasino'; Safe = $true; Name = 'Caesars Slots Free Casino' }
    @{ Id = 'king.com.CandyCrushSaga'; Safe = $true; Name = 'Candy Crush Saga' }
    @{ Id = 'king.com.CandyCrushSodaSaga'; Safe = $true; Name = 'Candy Crush Soda Saga' }
    @{ Id = 'Clipchamp.Clipchamp'; Safe = $true; Name = 'Clipchamp' }
    @{ Id = 'Microsoft.WindowsAlarms'; Safe = $true; Name = 'Clock' }
    @{ Id = 'COOKINGFEVER'; Safe = $true; Name = 'COOKINGFEVER' }
    @{ Id = 'Microsoft.Copilot'; Safe = $true; Name = 'Copilot' }
    @{ Id = 'Microsoft.549981C3F5F10'; Safe = $true; Name = 'Cortana' }
    @{ Id = 'CyberLinkMediaSuiteEssentials'; Safe = $true; Name = 'Cyber Link Media Suite Essentials' }
    @{ Id = 'Microsoft.Windows.DevHome'; Safe = $true; Name = 'Dev Home' }
    @{ Id = 'DisneyMagicKingdoms'; Safe = $true; Name = 'Disney Magic Kingdoms' }
    @{ Id = 'Disney.37853FC22B2CE'; Safe = $true; Name = 'Disney.37853FC22B2CE' }
    @{ Id = 'DrawboardPDF'; Safe = $true; Name = 'Drawboard PDF' }
    @{ Id = 'Duolingo-LearnLanguagesforFree'; Safe = $true; Name = 'Duolingo-Learn Languagesfor Free' }
    @{ Id = 'FACEBOOK.FACEBOOK'; Safe = $true; Name = 'FACEBOOK' }
    @{ Id = 'MicrosoftCorporationII.MicrosoftFamily'; Safe = $true; Name = 'Family' }
    @{ Id = 'FarmVille2CountryEscape'; Safe = $true; Name = 'Farm Ville 2 Country Escape' }
    @{ Id = 'Microsoft.WindowsFeedbackHub'; Safe = $true; Name = 'Feedback Hub' }
    @{ Id = 'Flipboard'; Safe = $true; Name = 'Flipboard' }
    @{ Id = 'HiddenCity'; Safe = $true; Name = 'Hidden City' }
    @{ Id = 'HULULLC.HULUPLUS'; Safe = $true; Name = 'HULUPLUS' }
    @{ Id = 'iHeartRadio'; Safe = $true; Name = 'i Heart Radio' }
    @{ Id = 'Facebook.Instagram'; Safe = $true; Name = 'Instagram' }
    @{ Id = 'Microsoft.MicrosoftJournal'; Safe = $true; Name = 'Journal' }
    @{ Id = 'LinkedInforWindows'; Safe = $true; Name = 'Linked Infor Windows' }
    @{ Id = 'Sidia.LiveWallpaper'; Safe = $true; Name = 'Live Wallpaper' }
    @{ Id = 'Microsoft.WindowsMaps'; Safe = $true; Name = 'Maps' }
    @{ Id = 'MarchofEmpires'; Safe = $true; Name = 'Marchof Empires' }
    @{ Id = 'Microsoft.Messaging'; Safe = $true; Name = 'Messaging' }
    @{ Id = 'Microsoft.MicrosoftOfficeHub'; Safe = $true; Name = 'Microsoft 365' }
    @{ Id = 'MSTeams'; Safe = $true; Name = 'Microsoft Teams' }
    @{ Id = 'Microsoft.MixedReality.Portal'; Safe = $true; Name = 'Mixed Reality Portal' }
    @{ Id = 'Microsoft.OneConnect'; Safe = $true; Name = 'Mobile Plans' }
    @{ Id = 'Microsoft.ZuneVideo'; Safe = $true; Name = 'Movies & TV' }
    @{ Id = '4DF9E0F8.Netflix'; Safe = $true; Name = 'Netflix' }
    @{ Id = 'Microsoft.NetworkSpeedTest'; Safe = $true; Name = 'Network Speed Test' }
    @{ Id = 'Microsoft.BingNews'; Safe = $true; Name = 'News' }
    @{ Id = 'NYTCrossword'; Safe = $true; Name = 'NYTCrossword' }
    @{ Id = 'OneCalendar'; Safe = $true; Name = 'One Calendar' }
    @{ Id = 'Microsoft.Office.OneNote'; Safe = $true; Name = 'OneNote' }
    @{ Id = 'PandoraMediaInc'; Safe = $true; Name = 'Pandora Media Inc' }
    @{ Id = 'Microsoft.MicrosoftPCManager'; Safe = $true; Name = 'PC Manager' }
    @{ Id = 'Microsoft.PCManager'; Safe = $true; Name = 'PC Manager' }
    @{ Id = 'Microsoft.People'; Safe = $true; Name = 'People' }
    @{ Id = 'PhototasticCollage'; Safe = $true; Name = 'Phototastic Collage' }
    @{ Id = 'PicsArt-PhotoStudio'; Safe = $true; Name = 'Pics Art-Photo Studio' }
    @{ Id = 'PolarrPhotoEditorAcademicEdition'; Safe = $true; Name = 'Polarr Photo Editor Academic Edition' }
    @{ Id = 'Microsoft.PowerAutomateDesktop'; Safe = $true; Name = 'Power Automate' }
    @{ Id = 'Microsoft.MicrosoftPowerBIForWindows'; Safe = $true; Name = 'Power BI' }
    @{ Id = 'AmazonVideo.PrimeVideo'; Safe = $true; Name = 'Prime Video' }
    @{ Id = 'MicrosoftCorporationII.QuickAssist'; Safe = $true; Name = 'Quick Assist' }
    @{ Id = 'flaregamesGmbH.RoyalRevolt'; Safe = $true; Name = 'Royal Revolt' }
    @{ Id = 'Microsoft.SkypeApp'; Safe = $true; Name = 'Skype' }
    @{ Id = 'SlingTV'; Safe = $true; Name = 'Sling TV' }
    @{ Id = 'Microsoft.MicrosoftSolitaireCollection'; Safe = $true; Name = 'Solitaire Collection' }
    @{ Id = 'Microsoft.WindowsSoundRecorder'; Safe = $true; Name = 'Sound Recorder' }
    @{ Id = 'SpotifyAB.SpotifyMusic'; Safe = $true; Name = 'Spotify Music' }
    @{ Id = 'Microsoft.MicrosoftStickyNotes'; Safe = $true; Name = 'Sticky Notes' }
    @{ Id = 'Microsoft.Office.Sway'; Safe = $true; Name = 'Sway' }
    @{ Id = 'MicrosoftTeams'; Safe = $true; Name = 'Teams (classic)' }
    @{ Id = 'BytedancePte.Ltd.TikTok'; Safe = $true; Name = 'Tik Tok' }
    @{ Id = 'Microsoft.Getstarted'; Safe = $true; Name = 'Tips' }
    @{ Id = 'Microsoft.Todos'; Safe = $true; Name = 'To Do' }
    @{ Id = 'TuneInRadio'; Safe = $true; Name = 'Tune In Radio' }
    @{ Id = 'Microsoft.BingWeather'; Safe = $true; Name = 'Weather' }
    @{ Id = 'WinZipUniversal'; Safe = $true; Name = 'Win Zip Universal' }
    @{ Id = 'Microsoft.windowscommunicationsapps'; Safe = $true; Name = 'windowscommunicationsapps' }
    @{ Id = 'Microsoft.XboxApp'; Safe = $true; Name = 'Xbox' }
    @{ Id = 'XP9CXNGPPJ97XX'; Safe = $true; Name = 'XP9CXNGPPJ97XX' }
    @{ Id = 'AcerIncorporated.AcerCareCenterS'; Safe = $false; Name = 'Acer Care Center S' }
    @{ Id = 'AcerIncorporated.AcerRegistration'; Safe = $false; Name = 'Acer Registration' }
    @{ Id = 'B9ECED6F.ASUSPCAssistant'; Safe = $false; Name = 'ASUSPCAssistant' }
    @{ Id = 'Microsoft.BingSearch'; Safe = $false; Name = 'Bing Search' }
    @{ Id = 'SAMSUNGELECTRONICSCO.LTD.Bixby'; Safe = $false; Name = 'Bixby' }
    @{ Id = '9426MICRO-STARINTERNATION.BusinessCenter'; Safe = $false; Name = 'Business Center' }
    @{ Id = 'Microsoft.WindowsCalculator'; Safe = $false; Name = 'Calculator' }
    @{ Id = 'Microsoft.WindowsCamera'; Safe = $false; Name = 'Camera' }
    @{ Id = 'DellInc.DellDigitalDelivery'; Safe = $false; Name = 'Dell Digital Delivery' }
    @{ Id = 'DellInc.DellMobileConnect'; Safe = $false; Name = 'Dell Mobile Connect' }
    @{ Id = 'DellInc.DellSupportAssistforPCs'; Safe = $false; Name = 'Dell Support Assistfor PCs' }
    @{ Id = 'Microsoft.GetHelp'; Safe = $false; Name = 'Get Help' }
    @{ Id = 'B9ECED6F.Glidex'; Safe = $false; Name = 'Glidex' }
    @{ Id = 'AD2F1837.HPAIExperienceCenter'; Safe = $false; Name = 'HPAIExperience Center' }
    @{ Id = 'AD2F1837.HPConnectedMusic'; Safe = $false; Name = 'HPConnected Music' }
    @{ Id = 'AD2F1837.HPConnectedPhotopoweredbySnapfish'; Safe = $false; Name = 'HPConnected Photopoweredby Snapfish' }
    @{ Id = 'AD2F1837.HPDesktopSupportUtilities'; Safe = $false; Name = 'HPDesktop Support Utilities' }
    @{ Id = 'AD2F1837.HPEasyClean'; Safe = $false; Name = 'HPEasy Clean' }
    @{ Id = 'AD2F1837.HPFileViewer'; Safe = $false; Name = 'HPFile Viewer' }
    @{ Id = 'AD2F1837.HPJumpStarts'; Safe = $false; Name = 'HPJump Starts' }
    @{ Id = 'AD2F1837.HPPCHardwareDiagnosticsWindows'; Safe = $false; Name = 'HPPCHardware Diagnostics Windows' }
    @{ Id = 'AD2F1837.HPPowerManager'; Safe = $false; Name = 'HPPower Manager' }
    @{ Id = 'AD2F1837.HPPrinterControl'; Safe = $false; Name = 'HPPrinter Control' }
    @{ Id = 'AD2F1837.HPPrivacySettings'; Safe = $false; Name = 'HPPrivacy Settings' }
    @{ Id = 'AD2F1837.HPQuickDrop'; Safe = $false; Name = 'HPQuick Drop' }
    @{ Id = 'AD2F1837.HPQuickTouch'; Safe = $false; Name = 'HPQuick Touch' }
    @{ Id = 'AD2F1837.HPRegistration'; Safe = $false; Name = 'HPRegistration' }
    @{ Id = 'AD2F1837.HPSupportAssistant'; Safe = $false; Name = 'HPSupport Assistant' }
    @{ Id = 'AD2F1837.HPSureShieldAI'; Safe = $false; Name = 'HPSure Shield AI' }
    @{ Id = 'AD2F1837.HPSystemInformation'; Safe = $false; Name = 'HPSystem Information' }
    @{ Id = 'AD2F1837.HPWelcome'; Safe = $false; Name = 'HPWelcome' }
    @{ Id = 'AD2F1837.HPWorkWell'; Safe = $false; Name = 'HPWork Well' }
    @{ Id = 'E046963F.LenovoCompanion'; Safe = $false; Name = 'Lenovo Companion' }
    @{ Id = 'LenovoCompanyLimited.LenovoVantageService'; Safe = $false; Name = 'Lenovo Vantage Service' }
    @{ Id = 'LGElectronics.LGMonitorApp'; Safe = $false; Name = 'LGMonitor App' }
    @{ Id = 'Microsoft.M365Companions'; Safe = $false; Name = 'M 365 Companions' }
    @{ Id = 'Microsoft.ZuneMusic'; Safe = $false; Name = 'Media Player' }
    @{ Id = 'Microsoft.Edge'; Safe = $false; Name = 'Microsoft Edge' }
    @{ Id = 'MicrosoftWindows.CrossDevice'; Safe = $false; Name = 'Mobile Devices' }
    @{ Id = '9426MICRO-STARINTERNATION.MSICenter'; Safe = $false; Name = 'MSICenter' }
    @{ Id = 'Microsoft.MSPaint'; Safe = $false; Name = 'MSPaint' }
    @{ Id = 'SAMSUNGELECTRONICSCoLtd.MultiControl'; Safe = $false; Name = 'Multi Control' }
    @{ Id = 'AD2F1837.myHP'; Safe = $false; Name = 'my HP' }
    @{ Id = 'Microsoft.WindowsNotepad'; Safe = $false; Name = 'Notepad' }
    @{ Id = 'AD2F1837.OMENCommandCenter'; Safe = $false; Name = 'OMENCommand Center' }
    @{ Id = 'Microsoft.OneDrive'; Safe = $false; Name = 'One Drive' }
    @{ Id = 'Microsoft.OutlookForWindows'; Safe = $false; Name = 'Outlook for Windows' }
    @{ Id = 'Microsoft.Paint'; Safe = $false; Name = 'Paint' }
    @{ Id = 'SAMSUNGELECTRONICSCO.LTD.PCGallery'; Safe = $false; Name = 'PCGallery' }
    @{ Id = 'SAMSUNGELECTRONICSCO.LTD.PENUP'; Safe = $false; Name = 'PENUP' }
    @{ Id = 'Microsoft.YourPhone'; Safe = $false; Name = 'Phone Link' }
    @{ Id = 'Microsoft.Windows.Photos'; Safe = $false; Name = 'Photos' }
    @{ Id = 'Microsoft.RemoteDesktop'; Safe = $false; Name = 'Remote Desktop' }
    @{ Id = 'SAMSUNGELECTRONICSCoLtd.SamsungFlux'; Safe = $false; Name = 'Samsung Flux' }
    @{ Id = 'SAMSUNGELECTRONICSCoLtd.SamsungNotes'; Safe = $false; Name = 'Samsung Notes' }
    @{ Id = 'SAMSUNGELECTRONICSCoLtd.SamsungQuickShare'; Safe = $false; Name = 'Samsung Quick Share' }
    @{ Id = 'SAMSUNGELECTRONICSCO.LTD.SamsungScreenRecording'; Safe = $false; Name = 'Samsung Screen Recording' }
    @{ Id = 'SAMSUNGELECTRONICSCO.LTD.SamsungStudio'; Safe = $false; Name = 'Samsung Studio' }
    @{ Id = 'SAMSUNGELECTRONICSCO.LTD.SamsungWelcome'; Safe = $false; Name = 'Samsung Welcome' }
    @{ Id = 'B9ECED6F.ScreenPadMaster'; Safe = $false; Name = 'Screen Pad Master' }
    @{ Id = 'SAMSUNGELECTRONICSCoLtd.SecondScreen'; Safe = $false; Name = 'Second Screen' }
    @{ Id = 'E0469640.SmartAppearance'; Safe = $false; Name = 'Smart Appearance' }
    @{ Id = 'SAMSUNGELECTRONICSCO.LTD.SmartThingsWindows'; Safe = $false; Name = 'Smart Things Windows' }
    @{ Id = 'Microsoft.ScreenSketch'; Safe = $false; Name = 'Snipping Tool' }
    @{ Id = 'Microsoft.StartExperiencesApp'; Safe = $false; Name = 'Start Experiences App' }
    @{ Id = 'Microsoft.SurfaceHub'; Safe = $false; Name = 'Surface Hub' }
    @{ Id = 'Microsoft.WindowsTerminal'; Safe = $false; Name = 'Terminal' }
    @{ Id = 'Microsoft.Whiteboard'; Safe = $false; Name = 'Whiteboard' }
    @{ Id = 'Microsoft.WidgetsPlatformRuntime'; Safe = $false; Name = 'Widgets Platform Runtime' }
    @{ Id = 'MicrosoftCorporationII.Windows365'; Safe = $false; Name = 'Windows 365' }
    @{ Id = 'Microsoft.GamingApp'; Safe = $false; Name = 'Xbox App' }
    @{ Id = 'Microsoft.XboxGamingOverlay'; Safe = $false; Name = 'Xbox Game Bar' }
    @{ Id = 'Microsoft.XboxGameOverlay'; Safe = $false; Name = 'Xbox Game Overlay' }
    @{ Id = 'Microsoft.XboxIdentityProvider'; Safe = $false; Name = 'Xbox Identity Provider' }
    @{ Id = 'Microsoft.XboxSpeechToTextOverlay'; Safe = $false; Name = 'Xbox Speech To Text Overlay' }
    @{ Id = 'Microsoft.Xbox.TCUI'; Safe = $false; Name = 'Xbox TCUI' }
    @{ Id = 'XPFFTQ037JWMHS'; Safe = $false; Name = 'XPFFTQ037JWMHS' }
    @{ Id = 'Microsoft.WindowsStore'; Safe = $false; Name = 'Microsoft Store' }
    @{ Id = 'MicrosoftWindows.Client.WebExperience'; Safe = $false; Name = 'Windows Web Experience' }
)
# 165 apps, 86 marked safe

# Display order for the Debloat tab groups.
$script:DebloatGroupOrder = @('Ads and suggestions', 'AI', 'Start and taskbar', 'Gaming', 'Explorer', 'Appearance', 'Updates and system', 'Vendor apps', 'Big removals')

$script:Tweaks = @(

    # ---------------- System ----------------
    New-Tweak -Id 'ultimate-plan' -Name 'Ultimate Performance power plan' -Cat 'System' -Risk 'Low' -Desc 'Unlocks the hidden power plan that keeps CPU and disk at full speed. Biased toward speed, not battery life.' -Note 'Laptops on battery will drain faster.' -Detect {
        (powercfg /getactivescheme) -match 'e9a42b02'
    } -Apply {
        $g = 'e9a42b02-d5df-448d-aa00-03f14749eb61'
        & powercfg /setactive $g 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) {
            & powercfg -duplicatescheme $g 2>&1 | Out-Null
            & powercfg /setactive $g 2>&1 | Out-Null
        }
        if ((powercfg /getactivescheme) -notmatch 'e9a42b02') { throw 'This Windows build refused the Ultimate Performance plan.' }
    } -Undo {
        & powercfg /setactive '381b4222-f694-41f0-9685-ff5bb260df2e' 2>&1 | Out-Null
    }

    New-Tweak -Id 'game-dvr' -Name 'Turn off Game DVR background recording' -Cat 'System' -Risk 'Low' -Desc 'Stops the Xbox recorder from capturing the screen in the background. Frees some GPU and disk time during games.' -Detect {
        (Get-RegValue 'HKCU:\System\GameConfigStore' 'GameDVR_Enabled') -eq 0
    } -Apply {
        Set-RegValue 'HKCU:\System\GameConfigStore' 'GameDVR_Enabled' 0
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\GameDVR' 'AppCaptureEnabled' 0
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR' 'AllowGameDVR' 0
    } -Undo {
        Set-RegValue 'HKCU:\System\GameConfigStore' 'GameDVR_Enabled' 1
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\GameDVR' 'AppCaptureEnabled' 1
        Remove-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR' 'AllowGameDVR'
    }

    New-Tweak -Id 'visual-fx' -Name 'Windows effects tuned for speed' -Cat 'System' -Risk 'Low' -Desc 'Switches window animations and shadows to the performance preset. Menus open faster on slow machines.' -Note 'Sign out to see the full effect.' -Detect {
        (Get-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects' 'VisualFXSetting') -eq 2
    } -Apply {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects' 'VisualFXSetting' 2
    } -Undo {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects' 'VisualFXSetting' 0
    }

    New-Tweak -Id 'menu-delay' -Name 'Instant right-click menus' -Cat 'Visual' -Risk 'Low' -Desc 'Removes the pause before Start menus and context menus appear. Small change, easy to feel.' -Detect {
        "$(Get-RegValue 'HKCU:\Control Panel\Desktop' 'MenuShowDelay')" -eq '0'
    } -Apply {
        Set-RegValue 'HKCU:\Control Panel\Desktop' 'MenuShowDelay' '0' -Kind String
    } -Undo {
        Set-RegValue 'HKCU:\Control Panel\Desktop' 'MenuShowDelay' '400' -Kind String
    }

    New-Tweak -Id 'startup-delay' -Name 'Remove startup app delay' -Cat 'System' -Risk 'Low' -Desc 'Windows waits about 10 seconds before it starts your startup programs. This removes that wait.' -Detect {
        (Get-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Serialize' 'StartupDelayInMSec') -eq 0
    } -Apply {
        Set-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Serialize' 'StartupDelayInMSec' 0
    } -Undo {
        Set-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Serialize' 'StartupDelayInMSec' 10000
    }

    New-Tweak -Id 'hibernate-off' -Name 'Turn off hibernation (frees disk space)' -Cat 'System' -Risk 'Low' -Desc 'Deletes hiberfil.sys, which is often many GB, and also turns off Fast Startup.' -Note 'Fast Startup is a cause of "shutdown did not really shut down" bugs.' -Detect {
        (Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Power' 'HibernateEnabled') -eq 0
    } -Apply {
        & powercfg /h off 2>&1 | Out-Null
    } -Undo {
        & powercfg /h on 2>&1 | Out-Null
    }

    New-Tweak -Id 'sysmain-off' -Name 'Disable SysMain (Superfetch) service' -Cat 'System' -Risk 'Medium' -Exp -Desc 'SysMain preloads programs into RAM. On an SSD many people say it is not needed and it uses CPU and disk.' -Note 'Experimental: can make app launches slower on a slow HDD.' -Detect {
        (Get-SvcStart 'SysMain') -eq 'Disabled'
    } -Apply {
        Set-Svc -Name 'SysMain' -StartupType Disabled -Stop
    } -Undo {
        Set-Svc -Name 'SysMain' -StartupType Automatic
        Start-Service SysMain -ErrorAction SilentlyContinue
    }

    New-Tweak -Id 'search-index-off' -Name 'Disable Windows Search indexing' -Cat 'System' -Risk 'Medium' -Exp -Desc 'Stops the indexer from reading files in the background. Cuts disk writes on busy machines.' -Note 'Experimental: Start menu and Explorer search become slower and may miss files.' -Detect {
        (Get-SvcStart 'WSearch') -eq 'Disabled'
    } -Apply {
        Set-Svc -Name 'WSearch' -StartupType Disabled -Stop
    } -Undo {
        Set-Svc -Name 'WSearch' -StartupType Automatic
        Start-Service WSearch -ErrorAction SilentlyContinue
    }

    # ---------------- Privacy ----------------
    New-Tweak -Id 'telemetry' -Name 'Stop Windows telemetry' -Cat 'Privacy' -Risk 'Low' -Desc 'Sets the diagnostic data level to the minimum, stops the telemetry services and turns off typing, speech and feedback collection.' -Detect {
        (Get-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'AllowTelemetry') -eq 0 -and
        (Get-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Privacy' 'TailoredExperiencesWithDiagnosticDataEnabled') -eq 0 -and
        (Get-RegValue 'HKCU:\Software\Microsoft\Input\TIPC' 'Enabled') -eq 0 -and
        [Environment]::GetEnvironmentVariable('POWERSHELL_TELEMETRY_OPTOUT', 'Machine') -eq '1'
    } -Apply {
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'AllowTelemetry' 0
        Set-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Privacy' 'TailoredExperiencesWithDiagnosticDataEnabled' 0
        Set-RegValue 'HKCU:\Software\Microsoft\Speech_OneCore\Settings\OnlineSpeechPrivacy' 'HasAccepted' 0
        Set-RegValue 'HKCU:\Software\Microsoft\Input\TIPC' 'Enabled' 0
        Set-RegValue 'HKCU:\Software\Microsoft\InputPersonalization' 'RestrictImplicitInkCollection' 1
        Set-RegValue 'HKCU:\Software\Microsoft\InputPersonalization' 'RestrictImplicitTextCollection' 1
        Set-RegValue 'HKCU:\Software\Microsoft\InputPersonalization\TrainedDataStore' 'HarvestContacts' 0
        Set-RegValue 'HKCU:\Software\Microsoft\Personalization\Settings' 'AcceptedPrivacyPolicy' 0
        Set-RegValue 'HKCU:\Software\Microsoft\Siuf\Rules' 'NumberOfSIUFInPeriod' 0
        Remove-RegValue 'HKCU:\Software\Microsoft\Siuf\Rules' 'PeriodInNanoSeconds'
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'DoNotShowFeedbackNotifications' 1
        Set-RegValue 'HKCU:\Control Panel\International\User Profile' 'HttpAcceptLanguageOptOut' 1
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AppCompat' 'AITEnable' 0
        [Environment]::SetEnvironmentVariable('POWERSHELL_TELEMETRY_OPTOUT', '1', 'Machine')
        Set-Svc -Name 'DiagTrack' -StartupType Disabled -Stop
        Set-Svc -Name 'dmwappushservice' -StartupType Disabled -Stop
    } -Undo {
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'AllowTelemetry' 1
        Set-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Privacy' 'TailoredExperiencesWithDiagnosticDataEnabled' 1
        Set-RegValue 'HKCU:\Software\Microsoft\Speech_OneCore\Settings\OnlineSpeechPrivacy' 'HasAccepted' 1
        Set-RegValue 'HKCU:\Software\Microsoft\Input\TIPC' 'Enabled' 1
        Remove-RegValue 'HKCU:\Software\Microsoft\InputPersonalization' 'RestrictImplicitInkCollection'
        Remove-RegValue 'HKCU:\Software\Microsoft\InputPersonalization' 'RestrictImplicitTextCollection'
        Set-RegValue 'HKCU:\Software\Microsoft\InputPersonalization\TrainedDataStore' 'HarvestContacts' 1
        Set-RegValue 'HKCU:\Software\Microsoft\Personalization\Settings' 'AcceptedPrivacyPolicy' 1
        Remove-RegValue 'HKCU:\Software\Microsoft\Siuf\Rules' 'NumberOfSIUFInPeriod'
        Remove-RegValue 'HKCU:\Software\Microsoft\Siuf\Rules' 'PeriodInNanoSeconds'
        Remove-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'DoNotShowFeedbackNotifications'
        Remove-RegValue 'HKCU:\Control Panel\International\User Profile' 'HttpAcceptLanguageOptOut'
        Remove-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AppCompat' 'AITEnable'
        [Environment]::SetEnvironmentVariable('POWERSHELL_TELEMETRY_OPTOUT', $null, 'Machine')
        Set-Svc -Name 'DiagTrack' -StartupType Automatic
        Start-Service DiagTrack -ErrorAction SilentlyContinue
        Set-Svc -Name 'dmwappushservice' -StartupType Manual
    }

    New-Tweak -Id 'ad-id' -Name 'Turn off the advertising ID' -Cat 'Privacy' -Risk 'Low' -Desc 'Apps can no longer use one shared ID to follow you between apps.' -Detect {
        (Get-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\AdvertisingInfo' 'Enabled') -eq 0
    } -Apply {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\AdvertisingInfo' 'Enabled' 0
    } -Undo {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\AdvertisingInfo' 'Enabled' 1
    }

    New-Tweak -Id 'web-search' -Name 'Remove web results from Start search' -Cat 'Privacy' -Risk 'Low' -Desc 'Start search stops sending what you type to Bing. Local results only.' -Note 'Search becomes faster because it needs no network round trip.' -Detect {
        (Get-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Search' 'BingSearchEnabled') -eq 0 -and
        (Get-RegValue 'HKCU:\SOFTWARE\Policies\Microsoft\Windows\Explorer' 'DisableSearchBoxSuggestions') -eq 1
    } -Apply {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Search' 'BingSearchEnabled' 0
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Search' 'CortanaConsent' 0
        Set-RegValue 'HKCU:\SOFTWARE\Policies\Microsoft\Windows\Explorer' 'DisableSearchBoxSuggestions' 1
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search' 'DisableWebSearch' 1
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search' 'ConnectedSearchUseWeb' 0
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search' 'AllowCortana' 0
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search' 'CortanaConsent' 0
    } -Undo {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Search' 'BingSearchEnabled' 1
        Set-RegValue 'HKCU:\SOFTWARE\Policies\Microsoft\Windows\Explorer' 'DisableSearchBoxSuggestions' 0
        Remove-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search' 'DisableWebSearch'
        Remove-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search' 'ConnectedSearchUseWeb'
        Remove-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search' 'AllowCortana'
        Remove-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search' 'CortanaConsent'
    }

    New-Tweak -Id 'activity-history' -Name 'Turn off activity history' -Cat 'Privacy' -Risk 'Low' -Desc 'Windows stops collecting and uploading a log of the apps you open.' -Detect {
        (Get-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System' 'EnableActivityFeed') -eq 0
    } -Apply {
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System' 'EnableActivityFeed' 0
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System' 'PublishUserActivities' 0
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System' 'UploadUserActivities' 0
    } -Undo {
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System' 'EnableActivityFeed' 1
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System' 'PublishUserActivities' 1
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System' 'UploadUserActivities' 1
    }

    New-Tweak -Id 'suggestions' -Name 'Stop suggested apps and tips' -Cat 'Privacy' -Risk 'Low' -Desc 'Windows stops installing promoted apps and showing tips, recommendations and settings suggestions.' -Detect {
        (Get-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SystemPaneSuggestionsEnabled') -eq 0 -and
        (Get-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'Start_IrisRecommendations') -eq 0
    } -Apply {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SubscribedContent-310093Enabled' 0
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SubscribedContent-338388Enabled' 0
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SubscribedContent-338389Enabled' 0
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SubscribedContent-338393Enabled' 0
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SubscribedContent-353694Enabled' 0
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SubscribedContent-353696Enabled' 0
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SubscribedContent-353698Enabled' 0
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SystemPaneSuggestionsEnabled' 0
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SoftLandingEnabled' 0
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SilentInstalledAppsEnabled' 0
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'PreInstalledAppsEnabled' 0
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'OemPreInstalledAppsEnabled' 0
        Set-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'Start_IrisRecommendations' 0
        Set-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'ShowSyncProviderNotifications' 0
        Set-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'Start_AccountNotifications' 0
        Set-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\SystemSettings\AccountNotifications' 'EnableAccountNotifications' 0
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\UserProfileEngagement' 'ScoobeSystemSettingEnabled' 0
        Set-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Notifications\Settings\Windows.SystemToast.Suggested' 'Enabled' 0
        Set-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Mobility' 'OptedIn' 0
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Notifications\Settings\Windows.SystemToast.BackupReminder' 'Enabled' 0
        Set-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsBackup' 'DisableMonitoring' 1
        Set-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\CDP' 'EnablePromotionalAppsForShare' 0
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent' 'DisableCopilotPinScreen' 1
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent' 'DisableGetStarted' 1
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Explorer' 'HideRecommendedPersonalizedSites' 1
    } -Undo {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SubscribedContent-310093Enabled' 1
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SubscribedContent-338388Enabled' 1
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SubscribedContent-338389Enabled' 1
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SubscribedContent-338393Enabled' 1
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SubscribedContent-353694Enabled' 1
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SubscribedContent-353696Enabled' 1
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SubscribedContent-353698Enabled' 1
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SystemPaneSuggestionsEnabled' 1
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SoftLandingEnabled' 1
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SilentInstalledAppsEnabled' 1
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'PreInstalledAppsEnabled' 1
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'OemPreInstalledAppsEnabled' 1
        Set-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'Start_IrisRecommendations' 1
        Set-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'ShowSyncProviderNotifications' 1
        Set-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'Start_AccountNotifications' 1
        Set-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\SystemSettings\AccountNotifications' 'EnableAccountNotifications' 1
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\UserProfileEngagement' 'ScoobeSystemSettingEnabled' 1
        Set-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Notifications\Settings\Windows.SystemToast.Suggested' 'Enabled' 1
        Set-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Mobility' 'OptedIn' 1
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Notifications\Settings\Windows.SystemToast.BackupReminder' 'Enabled' 1
        Set-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsBackup' 'DisableMonitoring' 0
        Remove-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\CDP' 'EnablePromotionalAppsForShare'
        Remove-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent' 'DisableCopilotPinScreen'
        Remove-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent' 'DisableGetStarted'
        Remove-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Explorer' 'HideRecommendedPersonalizedSites'
    }

    New-Tweak -Id 'delivery-opt' -Name 'Stop update uploads to other PCs' -Cat 'Privacy' -Risk 'Low' -Desc 'Windows Update stops using your upload speed to send updates to strangers.' -Detect {
        (Get-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\DeliveryOptimization\Config' 'DODownloadMode') -eq 0
    } -Apply {
        Set-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\DeliveryOptimization\Config' 'DODownloadMode' 0
    } -Undo {
        Set-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\DeliveryOptimization\Config' 'DODownloadMode' 1
    }

    # ---------------- Network ----------------
    New-Tweak -Id 'dns-cloudflare' -Name 'Use Cloudflare DNS (1.1.1.1)' -Cat 'Network' -Risk 'Medium' -Desc 'Sets every connected adapter to Cloudflare DNS. Often faster resolution than the router default.' -Note 'Undo puts the adapters back to automatic (DHCP) DNS. Use one DNS choice at a time.' -Detect {
        if ($script:DnsClientAddresses) {
            @($script:DnsClientAddresses | Where-Object { @($_) -contains '1.1.1.1' }).Count -gt 0
        } else {
            @(Get-DnsClientServerAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
                Where-Object { $_.ServerAddresses -contains '1.1.1.1' }).Count -gt 0
        }
    } -Apply {
        $adapters = @(Get-NetAdapter -Physical -ErrorAction Stop | Where-Object { $_.Status -eq 'Up' })
        if ($adapters.Count -eq 0) { throw 'No connected network adapter was found.' }
        foreach ($a in $adapters) {
            Set-DnsClientServerAddress -InterfaceIndex $a.ifIndex -ServerAddresses @('1.1.1.1', '1.0.0.1') -ErrorAction Stop
        }
        Clear-DnsClientCache
    } -Undo {
        foreach ($a in @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' })) {
            Set-DnsClientServerAddress -InterfaceIndex $a.ifIndex -ResetServerAddresses -ErrorAction SilentlyContinue
        }
        Clear-DnsClientCache
    }

    New-Tweak -Id 'qos-reserve' -Name 'Release the QoS reserved bandwidth' -Cat 'Network' -Risk 'Low' -Desc 'Windows keeps 20 percent of the link for QoS. Real traffic rarely needs it.' -Note 'Matters most on slow links.' -Detect {
        (Get-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Psched' 'NonBestEffortLimit') -eq 0
    } -Apply {
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Psched' 'NonBestEffortLimit' 0
    } -Undo {
        Remove-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Psched' 'NonBestEffortLimit'
    }

    New-Tweak -Id 'ipv6-off' -Name 'Disable IPv6' -Cat 'Network' -Risk 'High' -Exp -Desc 'Removes IPv6. Some people see lower latency, mostly through DNS lookups that no longer wait for IPv6.' -Note 'Experimental: breaks IPv6-only networks and some VPNs. Needs a restart.' -Detect {
        (Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip6\Parameters' 'DisabledComponents') -eq 255
    } -Apply {
        Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip6\Parameters' 'DisabledComponents' 255
    } -Undo {
        Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip6\Parameters' 'DisabledComponents' 0
    }

    # ---------------- Ping ----------------
    New-Tweak -Id 'nagle-off' -Name 'Turn off Nagle (send small packets at once)' -Cat 'Ping' -Risk 'Medium' -Exp -Desc 'Stops Windows from grouping small packets. Cuts delay in games and remote desktop.' -Note 'Experimental: can lower throughput on file copies. Test your game before you keep it. Needs a restart.' -Detect {
        @(Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces' -ErrorAction SilentlyContinue |
            Where-Object { (Get-RegValue $_.PSPath 'TcpAckFrequency') -eq 1 }).Count -gt 0
    } -Apply {
        $base = 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces'
        $keys = @(Get-ChildItem $base -ErrorAction Stop)
        if ($keys.Count -eq 0) { throw 'No TCP/IP interface keys were found.' }
        foreach ($k in $keys) {
            Set-RegValue $k.PSPath 'TcpAckFrequency' 1
            Set-RegValue $k.PSPath 'TCPNoDelay' 1
        }
    } -Undo {
        $base = 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces'
        foreach ($k in @(Get-ChildItem $base -ErrorAction SilentlyContinue)) {
            Remove-RegValue $k.PSPath 'TcpAckFrequency'
            Remove-RegValue $k.PSPath 'TCPNoDelay'
        }
    }

    New-Tweak -Id 'net-throttle' -Name 'Remove network throttling limit' -Cat 'Ping' -Risk 'Medium' -Exp -Desc 'Windows slows network traffic while media plays. This turns that limit off.' -Note 'Experimental: also raises multimedia scheduling priority.' -Detect {
        $v = Get-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile' 'NetworkThrottlingIndex'
        ($v -eq -1) -or ($v -eq 4294967295)
    } -Apply {
        Set-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile' 'NetworkThrottlingIndex' -1
        Set-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile' 'SystemResponsiveness' 0
    } -Undo {
        Set-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile' 'NetworkThrottlingIndex' 10
        Set-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile' 'SystemResponsiveness' 20
    }

    # ---------------- Maintenance (actions) ----------------
    New-Tweak -Id 'flush-dns' -Name 'Flush DNS and ARP caches' -Cat 'Maintenance' -OneShot -Risk 'Low' -Desc 'Clears old name lookups. Run this after a DNS change or a stuck website.' -Apply {
        Clear-DnsClientCache
        & ipconfig /flushdns 2>&1 | Out-Null
        & arp -d * 2>&1 | Out-Null
    }

    New-Tweak -Id 'clear-temp' -Name 'Delete temporary files' -Cat 'Maintenance' -OneShot -Risk 'Low' -Desc 'Removes files from your temp folder and the Windows temp folder. Reports how much space came back.' -Apply {
        $drive = [System.IO.Path]::GetPathRoot($env:SystemDrive + '\')
        $free1 = (Get-PSDrive -Name ($env:SystemDrive.TrimEnd(':'))).Free
        foreach ($p in @($env:TEMP, "$env:SystemRoot\Temp")) {
            if (-not $p -or -not (Test-Path -LiteralPath $p)) { continue }
            Get-ChildItem -LiteralPath $p -Force -ErrorAction SilentlyContinue | ForEach-Object {
                if ($script:TempRunFile -and [string]::Equals($_.FullName, $script:TempRunFile, [StringComparison]::OrdinalIgnoreCase)) { return }
                try { Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction Stop } catch { }
            }
        }
        $free2 = (Get-PSDrive -Name ($env:SystemDrive.TrimEnd(':'))).Free
        $mb = [math]::Round(($free2 - $free1) / 1MB, 1)
        Write-Log ("Temp cleanup freed about {0} MB." -f $mb)
    }

    New-Tweak -Id 'restore-point' -Name 'Create a System Restore point' -Cat 'Maintenance' -OneShot -Risk 'Low' -Desc 'Saves the current Windows settings so you can roll back. Do this before you apply a big batch.' -Apply {
        Enable-ComputerRestore -Drive "$env:SystemDrive\" -ErrorAction Stop
        Checkpoint-Computer -Description 'Jordan''s PC Optimizer' -RestorePointType 'MODIFY_SETTINGS' -ErrorAction Stop
    }

    # ---------------- more System options ----------------
    New-Tweak -Id 'transparency-off' -Name 'Turn off window transparency' -Cat 'Visual' -Risk 'Low' -Desc 'Removes the see-through Start menu and taskbar effect. Less GPU work on weak cards.' -Detect {
        (Get-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize' 'EnableTransparency') -eq 0
    } -Apply {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize' 'EnableTransparency' 0
    } -Undo {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize' 'EnableTransparency' 1
    }

    New-Tweak -Id 'background-apps-off' -Name 'Stop apps running in the background' -Cat 'System' -Risk 'Medium' -Desc 'Stops Store apps from waking up after you close the window. Frees RAM and some CPU.' -Note 'Some apps stop syncing until you open them again.' -Detect {
        (Get-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications' 'GlobalUserDisabled') -eq 1
    } -Apply {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications' 'GlobalUserDisabled' 1
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AppPrivacy' 'LetAppsRunInBackground' 2
    } -Undo {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications' 'GlobalUserDisabled' 0
        Remove-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AppPrivacy' 'LetAppsRunInBackground'
    }

    New-Tweak -Id 'game-mode-on' -Name 'Turn on Game Mode' -Cat 'System' -Risk 'Low' -Desc 'Gives the running game more CPU time and holds back some background work while you play.' -Detect {
        (Get-RegValue 'HKCU:\SOFTWARE\Microsoft\GameBar' 'AutoGameModeEnabled') -eq 1
    } -Apply {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\GameBar' 'AutoGameModeEnabled' 1
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\GameBar' 'AllowAutoGameMode' 1
    } -Undo {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\GameBar' 'AutoGameModeEnabled' 0
    }

    New-Tweak -Id 'widgets-off' -Name 'Remove the Widgets button' -Cat 'System' -Risk 'Low' -Desc 'The Widgets panel loads a web page in the background. Removing it saves RAM and data.' -Detect {
        (Get-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'TaskbarDa') -eq 0
    } -Apply {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'TaskbarDa' 0
    } -Undo {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'TaskbarDa' 1
    }

    New-Tweak -Id 'classic-menu' -Name 'Restore the old right-click menu' -Cat 'Visual' -Risk 'Low' -Desc 'Brings back the long Windows 10 right-click menu instead of the short Windows 11 one.' -Note 'Restart Explorer, or sign out, to see the change.' -Detect {
        Test-Path -LiteralPath 'HKCU:\SOFTWARE\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32'
    } -Apply {
        $k = 'HKCU:\SOFTWARE\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32'
        if (-not (Test-Path -LiteralPath $k)) { New-Item -Path $k -Force | Out-Null }
        $item = Get-Item -LiteralPath $k
        $item.SetValue('', '')
        $item.Close()
    } -Undo {
        Remove-Item -LiteralPath 'HKCU:\SOFTWARE\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}' -Recurse -Force -ErrorAction SilentlyContinue
    }

    New-Tweak -Id 'min-animate-off' -Name 'Turn off window open and close animation' -Cat 'Visual' -Risk 'Medium' -Exp -Desc 'Windows stops animating windows as they open. It can feel faster on a slow PC.' -Note 'Experimental: many people think the desktop then feels less smooth.' -Detect {
        "$(Get-RegValue 'HKCU:\Control Panel\Desktop\WindowMetrics' 'MinAnimate')" -eq '0'
    } -Apply {
        Set-RegValue 'HKCU:\Control Panel\Desktop\WindowMetrics' 'MinAnimate' '0' -Kind String
    } -Undo {
        Set-RegValue 'HKCU:\Control Panel\Desktop\WindowMetrics' 'MinAnimate' '1' -Kind String
    }

    New-Tweak -Id 'wer-off' -Name 'Turn off Windows Error Reporting' -Cat 'System' -Risk 'Medium' -Desc 'Stops the service that collects crash reports and sends them to Microsoft.' -Detect {
        (Get-SvcStart 'WerSvc') -eq 'Disabled'
    } -Apply {
        Set-Svc -Name 'WerSvc' -StartupType Disabled -Stop
    } -Undo {
        Set-Svc -Name 'WerSvc' -StartupType Manual
    }

    # ---------------- more Privacy options ----------------
    New-Tweak -Id 'location-off' -Name 'Turn off location tracking' -Cat 'Privacy' -Risk 'Medium' -Exp -Desc 'Stops Windows, apps and the device finder from asking for your location.' -Note 'Experimental: Find My Device and weather in the lock screen stop working.' -Detect {
        (Get-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\LocationAndSensors' 'DisableLocation') -eq 1
    } -Apply {
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\LocationAndSensors' 'DisableLocation' 1
    } -Undo {
        Remove-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\LocationAndSensors' 'DisableLocation'
    }

    New-Tweak -Id 'copilot-off' -Name 'Turn off Copilot' -Cat 'Privacy' -Risk 'Low' -Desc 'Removes the Copilot button, taskbar pin and nudges, stops the Copilot process from starting and blocks the right-click entry.' -Detect {
        (Get-RegValue 'HKCU:\SOFTWARE\Policies\Microsoft\Windows\WindowsCopilot' 'TurnOffWindowsCopilot') -eq 1 -and
        (Get-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'ShowCopilotButton') -eq 0
    } -Apply {
        Set-RegValue 'HKCU:\SOFTWARE\Policies\Microsoft\Windows\WindowsCopilot' 'TurnOffWindowsCopilot' 1
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsCopilot' 'TurnOffWindowsCopilot' 1
        Set-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'ShowCopilotButton' 0
        Set-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'CopilotPWAPin' 0
        Set-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'TaskbarCompanion' 0
        Set-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'ShowCopilotNudges' 0
        Set-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Shell Extensions\Blocked' '{CB3B0003-8088-4EDE-8769-8B354AB2FF8C}' '' -Kind String
    } -Undo {
        Remove-RegValue 'HKCU:\SOFTWARE\Policies\Microsoft\Windows\WindowsCopilot' 'TurnOffWindowsCopilot'
        Remove-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsCopilot' 'TurnOffWindowsCopilot'
        Set-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'ShowCopilotButton' 1
        Remove-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'CopilotPWAPin'
        Remove-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'TaskbarCompanion'
        Remove-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'ShowCopilotNudges'
        Remove-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Shell Extensions\Blocked' '{CB3B0003-8088-4EDE-8769-8B354AB2FF8C}'
    }

    New-Tweak -Id 'spotlight-off' -Name 'Turn off lock screen tips and ads' -Cat 'Privacy' -Risk 'Low' -Desc 'Stops Windows Spotlight from downloading pictures and promoted text to the lock screen.' -Detect {
        (Get-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'RotatingLockScreenOverlayEnabled') -eq 0
    } -Apply {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'RotatingLockScreenOverlayEnabled' 0
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SubscribedContent-338387Enabled' 0
    } -Undo {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'RotatingLockScreenOverlayEnabled' 1
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SubscribedContent-338387Enabled' 1
    }

    New-Tweak -Id 'search-highlights-off' -Name 'Turn off search highlights' -Cat 'Privacy' -Risk 'Low' -Desc 'Removes the daily picture and promoted links from the Start menu search box.' -Detect {
        (Get-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\SearchSettings' 'IsDynamicSearchBoxEnabled') -eq 0
    } -Apply {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\SearchSettings' 'IsDynamicSearchBoxEnabled' 0
    } -Undo {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\SearchSettings' 'IsDynamicSearchBoxEnabled' 1
    }

    # ---------------- more Network options ----------------
    New-Tweak -Id 'llmnr-off' -Name 'Turn off LLMNR name lookups' -Cat 'Network' -Risk 'Medium' -Exp -Desc 'Windows stops shouting name requests to the whole local network. Fewer wasted lookups.' -Note 'Experimental: some old home shares stop being found by name. IP addresses still work.' -Detect {
        (Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Services\Dnscache\Parameters' 'EnableMulticast') -eq 0
    } -Apply {
        Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Services\Dnscache\Parameters' 'EnableMulticast' 0
    } -Undo {
        Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Services\Dnscache\Parameters' 'EnableMulticast' 1
    }

    New-Tweak -Id 'teredo-off' -Name 'Turn off Teredo (old IPv6 tunnel)' -Cat 'Network' -Risk 'Medium' -Exp -Desc 'Stops an extra IPv6 tunnel service that is not needed on most home networks.' -Detect {
        $state = if ($script:NetshTeredo) { $script:NetshTeredo } else { (netsh interface teredo show state) -join "`n" }
        $state -match 'disabled'
    } -Apply {
        & netsh interface teredo set state disabled 2>&1 | Out-Null
    } -Undo {
        & netsh interface teredo set state default 2>&1 | Out-Null
    }

    New-Tweak -Id 'tcp-tune' -Name 'Set standard TCP tuning' -Cat 'Network' -Risk 'Low' -Desc 'Sets receive window auto-tuning to normal and turns on receive scaling. Good default for a home link.' -Detect {
        $g = if ($script:NetshTcp) { $script:NetshTcp } else { (netsh int tcp show global) -join "`n" }
        ($g -match 'Receive Window Auto-Tuning Level\s*:\s*normal') -and ($g -match 'Receive-Side Scaling State\s*:\s*enabled')
    } -Apply {
        & netsh int tcp set global autotuninglevel=normal 2>&1 | Out-Null
        & netsh int tcp set global rss=enabled 2>&1 | Out-Null
        & netsh int tcp set global rsc=enabled 2>&1 | Out-Null
        & netsh int tcp set global ecn=disabled 2>&1 | Out-Null
    } -Undo {
        & netsh int tcp set global autotuninglevel=normal 2>&1 | Out-Null
        & netsh int tcp set global ecn=default 2>&1 | Out-Null
    }

    New-Tweak -Id 'renew-ip' -Name 'Renew the IP address' -Cat 'Network' -Risk 'Medium' -OneShot -Desc 'Releases and asks the router for a new address. Fixes some no-internet cases after a sleep.' -Note 'Your connection drops for a few seconds.' -Apply {
        & ipconfig /release 2>&1 | Out-Null
        Start-Sleep -Seconds 2
        & ipconfig /renew 2>&1 | Out-Null
        Write-Log 'IP address renewed.'
    }

    New-Tweak -Id 'reset-network' -Name 'Reset the whole network stack' -Cat 'Network' -Risk 'High' -Exp -OneShot -Desc 'Rewrites the Winsock and TCP/IP settings. Use this when nothing else fixes the network.' -Note 'Experimental and heavy: every adapter restarts and you must reboot. VPN and custom adapter settings can be lost.' -Apply {
        & netsh winsock reset 2>&1 | ForEach-Object { Write-Log "  $_" }
        & netsh int ip reset 2>&1 | ForEach-Object { Write-Log "  $_" }
        Write-Log 'Network stack reset. Restart the PC to finish.'
    }

    # ---------------- more Ping options ----------------
    New-Tweak -Id 'power-throttling-off' -Name 'Turn off CPU power throttling' -Cat 'Ping' -Risk 'Medium' -Exp -Desc 'Stops Windows from slowing background processes to save power. Helps keep a game at full speed.' -Note 'Experimental: uses more power and makes the fans louder on a laptop.' -Detect {
        (Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling' 'PowerThrottlingOff') -eq 1
    } -Apply {
        Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling' 'PowerThrottlingOff' 1
    } -Undo {
        Remove-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling' 'PowerThrottlingOff'
    }

    # ---------------- more Maintenance actions ----------------
    New-Tweak -Id 'empty-bin' -Name 'Empty the recycle bin' -Cat 'Maintenance' -OneShot -Risk 'Low' -Desc 'Deletes everything you put in the recycle bin. It cannot be undone.' -Apply {
        Clear-RecycleBin -Force -ErrorAction SilentlyContinue
        Write-Log 'Recycle bin emptied.'
    }

    New-Tweak -Id 'trim-ssd' -Name 'Trim the SSD' -Cat 'Maintenance' -OneShot -Risk 'Low' -Desc 'Tells the SSD which blocks are free, which keeps write speed steady over time.' -Apply {
        Optimize-Volume -DriveLetter ($env:SystemDrive.TrimEnd(':')) -ReTrim -ErrorAction Stop
        Write-Log 'SSD trim finished.'
    }

    New-Tweak -Id 'clear-update-cache' -Name 'Delete the Windows Update download cache' -Cat 'Maintenance' -OneShot -Risk 'Medium' -Exp -Desc 'Stops the update services and removes downloaded update files. Frees space when an update is stuck.' -Note 'Experimental: the next update downloads again. Needs a restart of the update service.' -Apply {
        foreach ($s in 'wuauserv', 'bits') { Stop-Service $s -Force -ErrorAction SilentlyContinue }
        $p = Join-Path $env:SystemRoot 'SoftwareDistribution\Download'
        if (Test-Path -LiteralPath $p) {
            Get-ChildItem -LiteralPath $p -Force -ErrorAction SilentlyContinue | ForEach-Object {
                try { Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction Stop } catch { }
            }
        }
        foreach ($s in 'wuauserv', 'bits') { Start-Service $s -ErrorAction SilentlyContinue }
        Write-Log 'Update download cache cleared.'
    }

    New-Tweak -Id 'dism-cleanup' -Name 'Clean the Windows component store' -Cat 'Maintenance' -OneShot -Risk 'Medium' -Exp -Desc 'Runs DISM component cleanup. Frees several GB after many updates.' -Note 'Experimental: it can take 10 to 20 minutes and you cannot cancel it easily.' -Apply {
        & dism.exe /Online /Cleanup-Image /StartComponentCleanup 2>&1 | ForEach-Object { Write-Log "  $_" }
    }

    # ---------------- options seen in Hone and other optimizers ----------------
    New-Tweak -Id 'mouse-accel-off' -Name 'Turn off mouse acceleration' -Cat 'System' -Risk 'Low' -Desc 'Aim moves with the mouse, not with the speed of the mouse. Most people want this for games.' -Detect {
        "$(Get-RegValue 'HKCU:\Control Panel\Mouse' 'MouseSpeed')" -eq '0'
    } -Apply {
        Set-RegValue 'HKCU:\Control Panel\Mouse' 'MouseSpeed' '0' -Kind String
        Set-RegValue 'HKCU:\Control Panel\Mouse' 'MouseThreshold1' '0' -Kind String
        Set-RegValue 'HKCU:\Control Panel\Mouse' 'MouseThreshold2' '0' -Kind String
    } -Undo {
        Set-RegValue 'HKCU:\Control Panel\Mouse' 'MouseSpeed' '1' -Kind String
        Set-RegValue 'HKCU:\Control Panel\Mouse' 'MouseThreshold1' '6' -Kind String
        Set-RegValue 'HKCU:\Control Panel\Mouse' 'MouseThreshold2' '10' -Kind String
    }

    New-Tweak -Id 'hags' -Name 'Hardware-accelerated GPU scheduling' -Cat 'System' -Risk 'Medium' -Exp -Desc 'The graphics card manages its own memory queue. Helps some games and hurts others.' -Note 'Experimental: needs a restart. Old cards ignore it.' -Detect {
        (Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers' 'HwSchMode') -eq 2
    } -Apply {
        Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers' 'HwSchMode' 2
    } -Undo {
        Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers' 'HwSchMode' 1
    }

    New-Tweak -Id 'sticky-keys-off' -Name 'Turn off Sticky Keys shortcut' -Cat 'System' -Risk 'Low' -Desc 'Stops the five-Shift prompt and the beep that can appear in the middle of a game.' -Detect {
        "$(Get-RegValue 'HKCU:\Control Panel\Accessibility\StickyKeys' 'Flags')" -eq '506'
    } -Apply {
        Set-RegValue 'HKCU:\Control Panel\Accessibility\StickyKeys' 'Flags' '506' -Kind String
    } -Undo {
        Set-RegValue 'HKCU:\Control Panel\Accessibility\StickyKeys' 'Flags' '510' -Kind String
    }

    New-Tweak -Id 'win32-priority' -Name 'Favour the app in front' -Cat 'System' -Risk 'Medium' -Exp -Desc 'Windows gives the foreground program longer CPU turns. Many gaming guides use this value.' -Note 'Experimental: background jobs get less CPU while you work.' -Detect {
        (Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl' 'Win32PrioritySeparation') -eq 38
    } -Apply {
        Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl' 'Win32PrioritySeparation' 38
    } -Undo {
        Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl' 'Win32PrioritySeparation' 2
    }

    New-Tweak -Id 'prefetch-off' -Name 'Turn off prefetch' -Cat 'System' -Risk 'Medium' -Exp -Desc 'Windows stops pre-reading program files into RAM. Little value on an SSD.' -Note 'Experimental: app launch on a slow hard disk gets slower.' -Detect {
        (Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management\PrefetchParameters' 'EnablePrefetcher') -eq 0
    } -Apply {
        Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management\PrefetchParameters' 'EnablePrefetcher' 0
    } -Undo {
        Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management\PrefetchParameters' 'EnablePrefetcher' 3
    }

    New-Tweak -Id 'large-cache' -Name 'Use a large file cache' -Cat 'System' -Risk 'Medium' -Exp -Desc 'Windows keeps more file data in RAM for programs that read the same files often.' -Note 'Experimental: needs a restart and uses more RAM.' -Detect {
        (Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management' 'LargeSystemCache') -eq 1
    } -Apply {
        Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management' 'LargeSystemCache' 1
    } -Undo {
        Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management' 'LargeSystemCache' 0
    }

    New-Tweak -Id 'fse-global' -Name 'Turn off fullscreen optimizations for every game' -Cat 'System' -Risk 'Medium' -Desc 'The global version of the per-game setting. One switch for all games.' -Detect {
        (Get-RegValue 'HKCU:\System\GameConfigStore' 'GameDVR_FSEBehaviorMode') -eq 2
    } -Apply {
        Set-RegValue 'HKCU:\System\GameConfigStore' 'GameDVR_FSEBehaviorMode' 2
        Set-RegValue 'HKCU:\System\GameConfigStore' 'GameDVR_HonorUserFSEBehaviorMode' 1
        Set-RegValue 'HKCU:\System\GameConfigStore' 'GameDVR_DXGIHonorFSEWindowsCompatible' 1
    } -Undo {
        Set-RegValue 'HKCU:\System\GameConfigStore' 'GameDVR_FSEBehaviorMode' 0
        Set-RegValue 'HKCU:\System\GameConfigStore' 'GameDVR_HonorUserFSEBehaviorMode' 0
        Set-RegValue 'HKCU:\System\GameConfigStore' 'GameDVR_DXGIHonorFSEWindowsCompatible' 0
    }

    New-Tweak -Id 'xbox-services-off' -Name 'Disable the Xbox background services' -Cat 'System' -Risk 'Medium' -Exp -Desc 'Stops the Xbox authentication, save and network services. Less RAM and fewer wake-ups.' -Note 'Experimental: breaks Game Pass games, Xbox controller pairing and some social features.' -Detect {
        (Get-SvcStart 'XblAuthManager') -eq 'Disabled'
    } -Apply {
        foreach ($s in 'XblAuthManager', 'XblGameSave', 'XboxNetApiSvc', 'XboxGipSvc') { Set-Svc -Name $s -StartupType Disabled -Stop }
    } -Undo {
        foreach ($s in 'XblAuthManager', 'XblGameSave', 'XboxNetApiSvc', 'XboxGipSvc') { Set-Svc -Name $s -StartupType Manual }
    }

    New-Tweak -Id 'defender-samples' -Name 'Stop sending file samples to Microsoft' -Cat 'Privacy' -Risk 'Low' -Desc 'Windows Defender still scans, but it stops uploading files it is unsure about.' -Note 'Windows blocks app changes while tamper protection is on. Use the Automatic sample submission switch in Windows Security.' -Detect {
        $v = Get-SampleConsent
        ($null -ne $v) -and ([int]$v -eq 2)
    } -Apply {
        Set-SampleConsent -Value 2
    } -Undo {
        Set-SampleConsent -Default
    }

    New-Tweak -Id 'telemetry-tasks' -Name 'Disable the telemetry scheduled tasks' -Cat 'Privacy' -Risk 'Medium' -Desc 'Stops the background jobs under Application Experience that report usage to Microsoft.' -Detect {
        $tasks = @(Get-ReportTasks | Where-Object { $_.TaskPath -like '\Microsoft\Windows\Application Experience\*' })
        ($tasks.Count -gt 0) -and (@($tasks | Where-Object { $_.State -ne 'Disabled' }).Count -eq 0)
    } -Apply {
        foreach ($task in @(Get-ScheduledTask -TaskPath '\Microsoft\Windows\Application Experience\*' -ErrorAction SilentlyContinue)) {
            Disable-ScheduledTask -TaskName $task.TaskName -TaskPath $task.TaskPath -ErrorAction SilentlyContinue | Out-Null
        }
    } -Undo {
        foreach ($task in @(Get-ScheduledTask -TaskPath '\Microsoft\Windows\Application Experience\*' -ErrorAction SilentlyContinue)) {
            Enable-ScheduledTask -TaskName $task.TaskName -TaskPath $task.TaskPath -ErrorAction SilentlyContinue | Out-Null
        }
    }

        New-Tweak -Id 'min-processor-state' -Name 'Keep the CPU at full clock' -Cat 'Ping' -Risk 'Medium' -Exp -Desc 'Minimum processor state goes to 100 percent, so the CPU does not down-clock just before a game needs it.' -Note 'Experimental: runs hotter and drains the battery faster.' -Detect {
        $scheme = [regex]::Match((powercfg /getactivescheme), '[0-9a-fA-F-]{36}').Value
        if (-not $scheme) { return $false }
        $q = (powercfg /query $scheme 54533251-82be-4824-96c1-47b60b740d00 893dee8e-2bef-41e0-89c6-b55d0929964c) -join "`n"
        $q -match '0x00000064'
    } -Apply {
        $scheme = [regex]::Match((powercfg /getactivescheme), '[0-9a-fA-F-]{36}').Value
        if (-not $scheme) { throw 'Could not read the active power plan.' }
        & powercfg /setacvalueindex $scheme 54533251-82be-4824-96c1-47b60b740d00 893dee8e-2bef-41e0-89c6-b55d0929964c 100 2>&1 | Out-Null
        & powercfg /setdcvalueindex $scheme 54533251-82be-4824-96c1-47b60b740d00 893dee8e-2bef-41e0-89c6-b55d0929964c 100 2>&1 | Out-Null
        & powercfg /setactive $scheme 2>&1 | Out-Null
        if ((powercfg /query $scheme 54533251-82be-4824-96c1-47b60b740d00 893dee8e-2bef-41e0-89c6-b55d0929964c) -notmatch '0x00000064') { throw 'The power plan refused the change.' }
    } -Undo {
        $scheme = [regex]::Match((powercfg /getactivescheme), '[0-9a-fA-F-]{36}').Value
        if (-not $scheme) { return }
        & powercfg /setacvalueindex $scheme 54533251-82be-4824-96c1-47b60b740d00 893dee8e-2bef-41e0-89c6-b55d0929964c 5 2>&1 | Out-Null
        & powercfg /setdcvalueindex $scheme 54533251-82be-4824-96c1-47b60b740d00 893dee8e-2bef-41e0-89c6-b55d0929964c 5 2>&1 | Out-Null
        & powercfg /setactive $scheme 2>&1 | Out-Null
    }

    # ---------------- Visual ----------------
    New-Tweak -Id 'instant-previews' -Name 'Instant taskbar previews' -Cat 'Visual' -Risk 'Low' -Desc 'The hover preview over a taskbar button appears at once, not after half a second.' -Detect {
        (Get-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'ExtendedUIHoverTime') -eq 1
    } -Apply {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'ExtendedUIHoverTime' 1
    } -Undo {
        Remove-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'ExtendedUIHoverTime'
    }

    New-Tweak -Id 'taskbar-anim-off' -Name 'No taskbar button animation' -Cat 'Visual' -Risk 'Low' -Desc 'Taskbar buttons stop sliding and fading when they open or close.' -Detect {
        (Get-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'TaskbarAnimations') -eq 0
    } -Apply {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'TaskbarAnimations' 0
    } -Undo {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'TaskbarAnimations' 1
    }

    New-Tweak -Id 'no-aero-shake' -Name 'Stop Aero Shake' -Cat 'Visual' -Risk 'Low' -Desc 'Shaking a window no longer minimises every other window.' -Detect {
        (Get-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'DisallowShaking') -eq 1
    } -Apply {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'DisallowShaking' 1
    } -Undo {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'DisallowShaking' 0
    }

    New-Tweak -Id 'no-recent-files' -Name 'Hide recent and frequent files' -Cat 'Visual' -Risk 'Low' -Desc 'File Explorer stops listing the files you used last at the top of Quick access.' -Detect {
        (Get-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer' 'ShowRecent') -eq 0
    } -Apply {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer' 'ShowRecent' 0
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer' 'ShowFrequent' 0
    } -Undo {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer' 'ShowRecent' 1
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer' 'ShowFrequent' 1
    }

    New-Tweak -Id 'this-pc' -Name 'Explorer opens to This PC' -Cat 'Visual' -Risk 'Low' -Desc 'File Explorer starts at This PC instead of the Quick access list.' -Detect {
        (Get-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'LaunchTo') -eq 1
    } -Apply {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'LaunchTo' 1
    } -Undo {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'LaunchTo' 2
    }

    New-Tweak -Id 'file-extensions' -Name 'Show file extensions' -Cat 'Visual' -Risk 'Low' -Desc 'Every file shows its real ending such as .jpg or .exe. Fewer surprises with attachments.' -Detect {
        (Get-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'HideFileExt') -eq 0
    } -Apply {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'HideFileExt' 0
    } -Undo {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'HideFileExt' 1
    }

    New-Tweak -Id 'classic-alt-tab' -Name 'Classic instant Alt+Tab' -Cat 'Visual' -Risk 'Low' -Exp -Desc 'The old flat Alt+Tab list that appears at once, without thumbnails.' -Note 'Experimental: you lose the window previews in Alt+Tab.' -Detect {
        (Get-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer' 'AltTabSettings') -eq 1
    } -Apply {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer' 'AltTabSettings' 1
    } -Undo {
        Remove-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer' 'AltTabSettings'
    }

    New-Tweak -Id 'no-lock-screen' -Name 'Skip the lock screen' -Cat 'Visual' -Risk 'Medium' -Exp -Desc 'The PC goes from sleep or sign-in straight to the password box.' -Note 'Experimental: you no longer see the clock and lock screen pictures.' -Detect {
        (Get-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Personalization' 'NoLockScreen') -eq 1
    } -Apply {
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Personalization' 'NoLockScreen' 1
    } -Undo {
        Remove-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Personalization' 'NoLockScreen'
    }

    # ---------------- Registry ----------------
    New-Tweak -Id 'fast-shutdown' -Name 'Shorter shutdown wait' -Cat 'Registry' -Risk 'Medium' -Exp -Desc 'Windows waits 2 seconds for a service to stop instead of 5 during shutdown.' -Note 'Experimental: a slow service can be cut off, so save your work first.' -Detect {
        "$(Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control' 'WaitToKillServiceTimeout')" -eq '2000'
    } -Apply {
        Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control' 'WaitToKillServiceTimeout' '2000' -Kind String
    } -Undo {
        Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control' 'WaitToKillServiceTimeout' '5000' -Kind String
    }

    New-Tweak -Id 'ntfs-last-access' -Name 'Stop NTFS last-access updates' -Cat 'Registry' -Risk 'Medium' -Desc 'Windows stops writing a time stamp every time a file is read. Fewer small disk writes.' -Detect {
        (Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' 'NtfsDisableLastAccessUpdate') -eq 1
    } -Apply {
        Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' 'NtfsDisableLastAccessUpdate' 1
    } -Undo {
        Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' 'NtfsDisableLastAccessUpdate' 0
    }

    New-Tweak -Id 'ntfs-8dot3' -Name 'Disable old 8.3 file names' -Cat 'Registry' -Risk 'Medium' -Exp -Desc 'NTFS stops making a short old-style name for every new file. Less work on big folders.' -Note 'Experimental: a very old program can fail to find its files.' -Detect {
        (Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' 'NtfsDisable8dot3NameCreation') -eq 1
    } -Apply {
        Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' 'NtfsDisable8dot3NameCreation' 1
    } -Undo {
        Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' 'NtfsDisable8dot3NameCreation' 0
    }

    New-Tweak -Id 'long-paths' -Name 'Allow long file paths' -Cat 'Registry' -Risk 'Low' -Desc 'Programs can use paths longer than 260 characters. Some installers and games need it.' -Detect {
        (Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' 'LongPathsEnabled') -eq 1
    } -Apply {
        Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' 'LongPathsEnabled' 1
    } -Undo {
        Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' 'LongPathsEnabled' 0
    }

    New-Tweak -Id 'icon-cache' -Name 'Bigger icon cache' -Cat 'Registry' -Risk 'Low' -Desc 'Explorer keeps more icons in its cache, so folders with many files draw faster.' -Detect {
        "$(Get-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer' 'Max Cached Icons')" -eq '8192'
    } -Apply {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer' 'Max Cached Icons' '8192' -Kind String
    } -Undo {
        Remove-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer' 'Max Cached Icons'
    }

    New-Tweak -Id 'no-low-disk-check' -Name 'Stop low disk space checks' -Cat 'Registry' -Risk 'Low' -Desc 'Windows stops checking free space on every drive during normal use.' -Detect {
        (Get-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer' 'NoLowDiskSpaceChecks') -eq 1
    } -Apply {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer' 'NoLowDiskSpaceChecks' 1
    } -Undo {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer' 'NoLowDiskSpaceChecks' 0
    }

    New-Tweak -Id 'no-recent-docs' -Name 'Stop tracking recent documents' -Cat 'Registry' -Risk 'Low' -Desc 'Start and Explorer stop keeping a list of the documents you open.' -Detect {
        (Get-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'Start_TrackDocs') -eq 0
    } -Apply {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'Start_TrackDocs' 0
    } -Undo {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'Start_TrackDocs' 1
    }

    New-Tweak -Id 'no-prog-tracking' -Name 'Stop tracking program launches' -Cat 'Registry' -Risk 'Low' -Desc 'Windows stops recording which programs you start, which makes Start a little quicker.' -Detect {
        (Get-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'Start_TrackProgs') -eq 0
    } -Apply {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'Start_TrackProgs' 0
    } -Undo {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'Start_TrackProgs' 1
    }

    # ---------------- extra System options ----------------
    New-Tweak -Id 'mmcss-games' -Name 'Game task priority in the media scheduler' -Cat 'System' -Risk 'Low' -Desc 'Tells the Windows media scheduler to treat games as a high priority task.' -Detect {
        $p = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games'
        ((Get-RegValue $p 'GPU Priority') -eq 8) -and ("$(Get-RegValue $p 'Scheduling Category')" -eq 'High')
    } -Apply {
        $p = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games'
        Set-RegValue $p 'GPU Priority' 8
        Set-RegValue $p 'Priority' 6
        Set-RegValue $p 'Scheduling Category' 'High' -Kind String
        Set-RegValue $p 'SFIO Priority' 'High' -Kind String
        Set-RegValue $p 'Clock Rate' 10000
        Set-RegValue $p 'Affinity' 0
        Set-RegValue $p 'Background Only' 'False' -Kind String
    } -Undo {
        $p = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games'
        Set-RegValue $p 'Priority' 2
        Set-RegValue $p 'Scheduling Category' 'Medium' -Kind String
        Set-RegValue $p 'SFIO Priority' 'Normal' -Kind String
    }

    New-Tweak -Id 'fast-startup-off' -Name 'Turn off Fast Startup' -Cat 'System' -Risk 'Low' -Desc 'Shutdown becomes a real shutdown, so drivers and updates start clean every time.' -Note 'Startup can take a few seconds longer.' -Detect {
        (Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' 'HiberbootEnabled') -eq 0
    } -Apply {
        Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' 'HiberbootEnabled' 0
    } -Undo {
        Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' 'HiberbootEnabled' 1
    }

    New-Tweak -Id 'paging-executive' -Name 'Keep the kernel in RAM' -Cat 'System' -Risk 'Medium' -Exp -Desc 'Windows stops paging its own kernel code to disk. Meant for PCs with 16 GB or more.' -Note 'Experimental: on a small-RAM PC it can cause stutter instead.' -Detect {
        (Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management' 'DisablePagingExecutive') -eq 1
    } -Apply {
        Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management' 'DisablePagingExecutive' 1
    } -Undo {
        Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management' 'DisablePagingExecutive' 0
    }

    New-Tweak -Id 'app-timeouts' -Name 'Close slow apps instead of waiting' -Cat 'System' -Risk 'Low' -Desc 'Windows ends a hung program faster and stops waiting so long when you shut down.' -Detect {
        "$(Get-RegValue 'HKCU:\Control Panel\Desktop' 'WaitToKillAppTimeout')" -eq '2000'
    } -Apply {
        Set-RegValue 'HKCU:\Control Panel\Desktop' 'WaitToKillAppTimeout' '2000' -Kind String
        Set-RegValue 'HKCU:\Control Panel\Desktop' 'HungAppTimeout' '1000' -Kind String
        Set-RegValue 'HKCU:\Control Panel\Desktop' 'LowLevelHooksTimeout' '1000' -Kind String
        Set-RegValue 'HKCU:\Control Panel\Desktop' 'AutoEndTasks' '1' -Kind String
    } -Undo {
        Set-RegValue 'HKCU:\Control Panel\Desktop' 'WaitToKillAppTimeout' '5000' -Kind String
        Set-RegValue 'HKCU:\Control Panel\Desktop' 'HungAppTimeout' '5000' -Kind String
        Set-RegValue 'HKCU:\Control Panel\Desktop' 'LowLevelHooksTimeout' '5000' -Kind String
        Set-RegValue 'HKCU:\Control Panel\Desktop' 'AutoEndTasks' '0' -Kind String
    }

    New-Tweak -Id 'foreground-lock' -Name 'Let a clicked window come forward at once' -Cat 'System' -Risk 'Medium' -Desc 'Stops the short delay Windows adds before it gives focus to a background window.' -Detect {
        (Get-RegValue 'HKCU:\Control Panel\Desktop' 'ForegroundLockTimeout') -eq 0
    } -Apply {
        Set-RegValue 'HKCU:\Control Panel\Desktop' 'ForegroundLockTimeout' 0
    } -Undo {
        Set-RegValue 'HKCU:\Control Panel\Desktop' 'ForegroundLockTimeout' 200000
    }

    New-Tweak -Id 'memory-compression-off' -Name 'Turn off memory compression' -Cat 'System' -Risk 'Medium' -Exp -Desc 'Windows stops squeezing idle pages. Frees CPU time on machines with enough RAM.' -Note 'Experimental: on a PC with 8 GB or less it can make things slower.' -Detect {
        if ($null -ne $script:MmAgent) { -not $script:MmAgent }
        else { (Get-MMAgent -ErrorAction SilentlyContinue).MemoryCompression -eq $false }
    } -Apply {
        Disable-MMAgent -MemoryCompression -ErrorAction Stop
    } -Undo {
        Enable-MMAgent -MemoryCompression -ErrorAction Stop
    }

    New-Tweak -Id 'tdr-delay' -Name 'Give the graphics driver longer before a reset' -Cat 'System' -Risk 'Medium' -Exp -Desc 'Raises the timeout before Windows restarts a stuck display driver from 2 to 10 seconds.' -Note 'Experimental: a real hang now shows a freeze before the reset instead of a quick recovery.' -Detect {
        (Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers' 'TdrDelay') -eq 10
    } -Apply {
        Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers' 'TdrDelay' 10
    } -Undo {
        Remove-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers' 'TdrDelay'
    }

    New-Tweak -Id 'recall-off' -Name 'Turn off Recall snapshots' -Cat 'Privacy' -Risk 'Low' -Desc 'Windows stops saving pictures of your screen for Recall and stops the related click-to-do feature.' -Detect {
        (Get-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI' 'DisableAIDataAnalysis') -eq 1 -and
        (Get-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI' 'DisableClickToDo') -eq 1
    } -Apply {
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI' 'DisableAIDataAnalysis' 1
        Set-RegValue 'HKCU:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI' 'DisableAIDataAnalysis' 1
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI' 'AllowRecallEnablement' 0
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI' 'TurnOffSavingSnapshots' 1
        Set-RegValue 'HKCU:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI' 'DisableClickToDo' 1
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI' 'DisableClickToDo' 1
        Set-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'RecallPin' 0
    } -Undo {
        Remove-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI' 'DisableAIDataAnalysis'
        Remove-RegValue 'HKCU:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI' 'DisableAIDataAnalysis'
        Remove-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI' 'AllowRecallEnablement'
        Remove-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI' 'TurnOffSavingSnapshots'
        Remove-RegValue 'HKCU:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI' 'DisableClickToDo'
        Remove-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI' 'DisableClickToDo'
        Remove-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'RecallPin'
    }

    New-Tweak -Id 'update-no-reboot' -Name 'Stop Windows Update restarting you' -Cat 'Registry' -Risk 'Medium' -Desc 'Updates still install, but Windows no longer restarts while you are signed in.' -Note 'Install the update yourself at a time that suits you.' -Detect {
        (Get-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' 'NoAutoRebootWithLoggedOnUsers') -eq 1
    } -Apply {
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' 'NoAutoRebootWithLoggedOnUsers' 1
    } -Undo {
        Remove-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' 'NoAutoRebootWithLoggedOnUsers'
    }

    New-Tweak -Id 'update-no-drivers' -Name 'Keep driver updates out of Windows Update' -Cat 'Registry' -Risk 'Medium' -Desc 'Feature and security updates still arrive. Automatic driver installs stop.' -Note 'Update drivers from the maker of the PC or card instead.' -Detect {
        (Get-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate' 'ExcludeWUDriversInQualityUpdate') -eq 1 -and
        (Get-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\DriverSearching' 'SearchOrderConfig') -eq 3 -and
        (Get-RegValue 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UpdatePolicy\PolicyState' 'ExcludeWUDrivers') -eq 1
    } -Apply {
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate' 'ExcludeWUDriversInQualityUpdate' 1
        Set-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\DriverSearching' 'SearchOrderConfig' 3
        Set-RegValue 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UpdatePolicy\PolicyState' 'ExcludeWUDrivers' 1
    } -Undo {
        Remove-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate' 'ExcludeWUDriversInQualityUpdate'
        Set-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\DriverSearching' 'SearchOrderConfig' 1
        Set-RegValue 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UpdatePolicy\PolicyState' 'ExcludeWUDrivers' 0
    }

    New-Tweak -Id 'ntfs-memory' -Name 'Give NTFS more RAM for file work' -Cat 'Registry' -Risk 'Low' -Desc 'Windows keeps more file system data in memory, which helps big folders and game installs.' -Detect {
        (Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' 'NtfsMemoryUsage') -eq 2
    } -Apply {
        Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' 'NtfsMemoryUsage' 2
    } -Undo {
        Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' 'NtfsMemoryUsage' 1
    }

    New-Tweak -Id 'bloat-services' -Name 'Stop unused background services' -Cat 'System' -Risk 'Medium' -Desc 'Turns off Maps, Fax, Retail Demo and Remote Registry. A normal home PC does not need them.' -Detect {
        (Get-SvcStart 'MapsBroker') -eq 'Disabled'
    } -Apply {
        foreach ($s in 'MapsBroker', 'Fax', 'RetailDemo', 'RemoteRegistry') { Set-Svc -Name $s -StartupType Disabled -Stop }
    } -Undo {
        foreach ($s in 'MapsBroker', 'Fax', 'RetailDemo', 'RemoteRegistry') { Set-Svc -Name $s -StartupType Manual }
    }

    New-Tweak -Id 'more-private-tasks' -Name 'Disable more reporting tasks' -Cat 'Privacy' -Risk 'Medium' -Desc 'Turns off the customer experience, disk diagnostic and error queue tasks.' -Detect {
        $t = @(Get-ReportTasks | Where-Object { $_.TaskPath -like '\Microsoft\Windows\Customer Experience Improvement Program\*' })
        ($t.Count -gt 0) -and (@($t | Where-Object { $_.State -ne 'Disabled' }).Count -eq 0)
    } -Apply {
        foreach ($path in '\Microsoft\Windows\Customer Experience Improvement Program\*', '\Microsoft\Windows\DiskDiagnostic\*', '\Microsoft\Windows\Windows Error Reporting\QueueReporting') {
            foreach ($task in @(Get-ScheduledTask -TaskPath $path -ErrorAction SilentlyContinue)) {
                Disable-ScheduledTask -TaskName $task.TaskName -TaskPath $task.TaskPath -ErrorAction SilentlyContinue | Out-Null
            }
        }
    } -Undo {
        foreach ($path in '\Microsoft\Windows\Customer Experience Improvement Program\*', '\Microsoft\Windows\DiskDiagnostic\*', '\Microsoft\Windows\Windows Error Reporting\QueueReporting') {
            foreach ($task in @(Get-ScheduledTask -TaskPath $path -ErrorAction SilentlyContinue)) {
                Enable-ScheduledTask -TaskName $task.TaskName -TaskPath $task.TaskPath -ErrorAction SilentlyContinue | Out-Null
            }
        }
    }

    # ---------------- more Visual options ----------------
    New-Tweak -Id 'aero-peek-off' -Name 'Turn off Aero Peek' -Cat 'Visual' -Risk 'Low' -Desc 'Hovering over the far right of the taskbar no longer turns every window into glass.' -Detect {
        (Get-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\DWM' 'EnableAeroPeek') -eq 0
    } -Apply {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\DWM' 'EnableAeroPeek' 0
    } -Undo {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\DWM' 'EnableAeroPeek' 1
    }

    New-Tweak -Id 'listview-flat' -Name 'Flat file lists' -Cat 'Visual' -Risk 'Low' -Desc 'File lists stop drawing drop shadows and alpha fades. Big folders scroll quicker.' -Detect {
        (Get-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'ListviewAlphaSelect') -eq 0
    } -Apply {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'ListviewAlphaSelect' 0
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'ListviewShadow' 0
    } -Undo {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'ListviewAlphaSelect' 1
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'ListviewShadow' 1
    }

    New-Tweak -Id 'taskview-off' -Name 'Remove the Task View button' -Cat 'Visual' -Risk 'Low' -Desc 'The taskbar loses the Task View button and its extra icon to draw.' -Detect {
        (Get-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'ShowTaskViewButton') -eq 0
    } -Apply {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'ShowTaskViewButton' 0
    } -Undo {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'ShowTaskViewButton' 1
    }

    New-Tweak -Id 'chat-off' -Name 'Remove the Chat button' -Cat 'Visual' -Risk 'Low' -Desc 'Takes the Chat icon off the taskbar.' -Detect {
        (Get-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'TaskbarMn') -eq 0
    } -Apply {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'TaskbarMn' 0
    } -Undo {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'TaskbarMn' 1
    }

    New-Tweak -Id 'icons-only' -Name 'Show icons instead of thumbnails' -Cat 'Visual' -Risk 'Medium' -Exp -Desc 'Folders stop building picture previews. Much faster on a slow disk, but you lose previews.' -Note 'Experimental: photo folders lose their previews.' -Detect {
        (Get-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'IconsOnly') -eq 1
    } -Apply {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'IconsOnly' 1
    } -Undo {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'IconsOnly' 0
    }

    New-Tweak -Id 'keyboard-fast' -Name 'Instant keyboard repeat' -Cat 'Visual' -Risk 'Low' -Desc 'Keys start repeating with no delay at the fastest rate.' -Detect {
        "$(Get-RegValue 'HKCU:\Control Panel\Keyboard' 'KeyboardDelay')" -eq '0'
    } -Apply {
        Set-RegValue 'HKCU:\Control Panel\Keyboard' 'KeyboardDelay' '0' -Kind String
        Set-RegValue 'HKCU:\Control Panel\Keyboard' 'KeyboardSpeed' '31' -Kind String
    } -Undo {
        Set-RegValue 'HKCU:\Control Panel\Keyboard' 'KeyboardDelay' '1' -Kind String
        Set-RegValue 'HKCU:\Control Panel\Keyboard' 'KeyboardSpeed' '31' -Kind String
    }

    New-Tweak -Id 'drag-full-off' -Name 'Show only the window outline while dragging' -Cat 'Visual' -Risk 'Low' -Exp -Desc 'Windows stops redrawing the whole window content as you drag it. Feels faster on weak graphics.' -Note 'Experimental: many people dislike the outline.' -Detect {
        "$(Get-RegValue 'HKCU:\Control Panel\Desktop' 'DragFullWindows')" -eq '0'
    } -Apply {
        Set-RegValue 'HKCU:\Control Panel\Desktop' 'DragFullWindows' '0' -Kind String
    } -Undo {
        Set-RegValue 'HKCU:\Control Panel\Desktop' 'DragFullWindows' '1' -Kind String
    }

    New-Tweak -Id 'separate-process' -Name 'Run each Explorer window in its own process' -Cat 'Visual' -Risk 'Medium' -Exp -Desc 'A hung folder no longer freezes the whole shell. Costs a little more RAM.' -Note 'Experimental: right-click menus can feel slower on a low-RAM PC.' -Detect {
        (Get-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'SeparateProcess') -eq 1
    } -Apply {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'SeparateProcess' 1
    } -Undo {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'SeparateProcess' 0
    }

    # ---------------- more Network options ----------------
    New-Tweak -Id 'doh-cloudflare' -Name 'Encrypt DNS with Cloudflare DoH' -Cat 'Network' -Risk 'Medium' -Desc 'DNS questions travel inside HTTPS when the resolver supports it. No extra program needed.' -Note 'Windows 11 and late Windows 10 builds only.' -Detect {
        if ($script:DohServers) {
            @($script:DohServers | Where-Object { $_.ServerAddress -eq '1.1.1.1' -and $_.AutoUpgrade }).Count -gt 0
        } else {
            @(Get-DnsClientDohServerAddress -ErrorAction SilentlyContinue | Where-Object { $_.ServerAddress -eq '1.1.1.1' -and $_.AutoUpgrade }).Count -gt 0
        }
    } -Apply {
        Add-DnsClientDohServerAddress -ServerAddress '1.1.1.1' -DohTemplate 'https://cloudflare-dns.com/dns-query' -AllowFallbackToUdp $false -AutoUpgrade $true -ErrorAction Stop | Out-Null
        Add-DnsClientDohServerAddress -ServerAddress '1.0.0.1' -DohTemplate 'https://cloudflare-dns.com/dns-query' -AllowFallbackToUdp $false -AutoUpgrade $true -ErrorAction SilentlyContinue | Out-Null
    } -Undo {
        Set-DnsClientDohServerAddress -ServerAddress '1.1.1.1' -AllowFallbackToUdp $true -AutoUpgrade $false -ErrorAction SilentlyContinue
        Set-DnsClientDohServerAddress -ServerAddress '1.0.0.1' -AllowFallbackToUdp $true -AutoUpgrade $false -ErrorAction SilentlyContinue
    }

    New-Tweak -Id 'tcp-extra' -Name 'Lower TCP retry wait' -Cat 'Network' -Risk 'Medium' -Exp -Desc 'A lost packet is resent after 2 seconds instead of 3 and timestamps are off.' -Note 'Experimental: a bad line can retry harder and feel heavier.' -Detect {
        $g = if ($script:NetshTcp) { $script:NetshTcp } else { (netsh int tcp show global) -join "`n" }
        $g -match 'Timestamps\s*:\s*disabled'
    } -Apply {
        & netsh int tcp set global timestamps=disabled 2>&1 | Out-Null
        & netsh int tcp set global initialRto=2000 2>&1 | Out-Null
    } -Undo {
        & netsh int tcp set global timestamps=enabled 2>&1 | Out-Null
        & netsh int tcp set global initialRto=3000 2>&1 | Out-Null
    }

    New-Tweak -Id 'nic-low-latency' -Name 'Network card low latency mode' -Cat 'Network' -Risk 'Medium' -Exp -Desc 'Turns off interrupt moderation, flow control, large send offload and green Ethernet where the card allows it.' -Note 'Experimental: the link drops for about a second while the card restarts. Wi-Fi may reconnect.' -Detect {
        $all = if ($script:NetProps) { @($script:NetProps) } else { @(Get-NetAdapterAdvancedProperty -ErrorAction SilentlyContinue) }
        $props = @($all | Where-Object { $_.DisplayName -match $script:NetPropPattern -and (@($_.ValidDisplayValues) -contains 'Disabled') })
        ($props.Count -gt 0) -and (@($props | Where-Object { $_.DisplayValue -eq 'Disabled' }).Count -eq $props.Count)
    } -Apply {
        $props = @(Get-NetAdapterAdvancedProperty -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -match 'Interrupt Moderation|Energy-Efficient|Green Ethernet|Large Send Offload|Flow Control' })
        if ($props.Count -eq 0) { throw 'This network card does not offer these settings.' }
        $n = 0
        foreach ($p in $props) {
            if (@($p.ValidDisplayValues) -contains 'Disabled') {
                try { Set-NetAdapterAdvancedProperty -Name $p.Name -DisplayName $p.DisplayName -DisplayValue 'Disabled' -NoRestart -ErrorAction Stop | Out-Null; $n++ } catch { }
            }
        }
        if ($n -eq 0) { throw 'No supported setting could be changed on this card.' }
        Write-Log "Changed $n network card setting(s)."
    } -Undo {
        $props = @(Get-NetAdapterAdvancedProperty -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -match 'Interrupt Moderation|Energy-Efficient|Green Ethernet|Large Send Offload|Flow Control' })
        foreach ($p in $props) {
            if (@($p.ValidDisplayValues) -contains 'Enabled') {
                try { Set-NetAdapterAdvancedProperty -Name $p.Name -DisplayName $p.DisplayName -DisplayValue 'Enabled' -NoRestart -ErrorAction Stop | Out-Null } catch { }
            }
        }
    }

    # ---------------- more Registry options ----------------
    New-Tweak -Id 'mpo-off' -Name 'Turn off Multi-Plane Overlay' -Cat 'Registry' -Risk 'Medium' -Exp -Desc 'A known trick for flicker and stutter on some graphics cards.' -Note 'Experimental: needs a restart, and a few cards lose a little performance.' -Detect {
        (Get-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows\Dwm' 'OverlayTestMode') -eq 5
    } -Apply {
        Set-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows\Dwm' 'OverlayTestMode' 5
    } -Undo {
        Remove-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows\Dwm' 'OverlayTestMode'
    }

    New-Tweak -Id 'vrr-optimize' -Name 'Optimise windowed variable refresh' -Cat 'Registry' -Risk 'Low' -Desc 'Lets Windows keep a variable refresh screen smooth when a game runs in a window.' -Detect {
        "$(Get-RegValue 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences' 'DirectXUserGlobalSettings')" -match 'VRROptimizeEnable=1'
    } -Apply {
        Set-RegValue 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences' 'DirectXUserGlobalSettings' 'VRROptimizeEnable=1;SwapEffectUpgradeEnable=1;' -Kind String
    } -Undo {
        Set-RegValue 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences' 'DirectXUserGlobalSettings' 'SwapEffectUpgradeEnable=1;' -Kind String
    }

    New-Tweak -Id 'timer-requests' -Name 'Honour per-program timer requests' -Cat 'Registry' -Risk 'Medium' -Exp -Desc 'Windows accepts a fine timer request from a program instead of forcing 15.6 ms.' -Note 'Experimental: needs Windows 10 2004 or newer and a restart.' -Detect {
        (Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\kernel' 'GlobalTimerResolutionRequests') -eq 1
    } -Apply {
        Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\kernel' 'GlobalTimerResolutionRequests' 1
    } -Undo {
        Remove-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\kernel' 'GlobalTimerResolutionRequests'
    }

    # ---------------- more Maintenance actions ----------------
    New-Tweak -Id 'standby-purge' -Name 'Free the standby memory list' -Cat 'Maintenance' -OneShot -Risk 'Low' -Desc 'Drops cached file data from RAM. It can stop a stutter on an 8 GB PC. Windows refills the cache when needed.' -Apply {
        if (-not ('MemUtil' -as [type])) {
            Add-Type @'
using System;
using System.Runtime.InteropServices;
public class MemUtil {
    [DllImport("ntdll.dll")]
    private static extern int NtSetSystemInformation(int InfoClass, IntPtr Info, int Length);
    public static bool Purge() {
        IntPtr p = Marshal.AllocHGlobal(4);
        Marshal.WriteInt32(p, 4);
        int r = NtSetSystemInformation(80, p, 4);
        Marshal.FreeHGlobal(p);
        return r == 0;
    }
}
'@
        }
        if ([MemUtil]::Purge()) { Write-Log 'Standby memory list purged.' } else { Write-Log 'The system refused the purge. Run the app as administrator.' 'warn' }
    }

    New-Tweak -Id 'shader-cache' -Name 'Clear the GPU shader caches' -Cat 'Maintenance' -OneShot -Risk 'Low' -Desc 'Deletes old compiled shaders. A game takes a minute longer to start once, then runs the same.' -Apply {
        $paths = @(
            (Join-Path $env:LOCALAPPDATA 'D3DSCache'),
            (Join-Path $env:LOCALAPPDATA 'NVIDIA\DXCache'),
            (Join-Path $env:LOCALAPPDATA 'NVIDIA\GLCache'),
            (Join-Path $env:LOCALAPPDATA 'AMD\DxCache'),
            (Join-Path $env:LOCALAPPDATA 'AMD\GLCache')
        )
        $n = 0
        foreach ($p in $paths) {
            if (Test-Path -LiteralPath $p) {
                Get-ChildItem -LiteralPath $p -Force -ErrorAction SilentlyContinue | ForEach-Object {
                    try { Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction Stop; $n++ } catch { }
                }
            }
        }
        Write-Log "Cleared $n shader cache item(s)."
    }

    New-Tweak -Id 'logs-dumps' -Name 'Delete crash dumps and error reports' -Cat 'Maintenance' -OneShot -Risk 'Medium' -Desc 'Removes old memory dumps and Windows error report files. This can free gigabytes.' -Apply {
        $paths = @("$env:SystemRoot\Minidump", "$env:SystemRoot\LiveKernelReports", "$env:ProgramData\Microsoft\Windows\WER\ReportArchive", "$env:ProgramData\Microsoft\Windows\WER\ReportQueue")
        $n = 0
        foreach ($p in $paths) {
            if (Test-Path -LiteralPath $p) {
                Get-ChildItem -LiteralPath $p -Force -ErrorAction SilentlyContinue | ForEach-Object {
                    try { Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction Stop; $n++ } catch { }
                }
            }
        }
        if (Test-Path -LiteralPath "$env:SystemRoot\MEMORY.DMP") { Remove-Item -LiteralPath "$env:SystemRoot\MEMORY.DMP" -Force -ErrorAction SilentlyContinue }
        Write-Log "Removed $n dump or report item(s)."
    }

    New-Tweak -Id 'icon-cache-clear' -Name 'Rebuild the icon and thumbnail cache' -Cat 'Maintenance' -OneShot -Risk 'Low' -Desc 'Deletes the icon and preview cache files. Explorer builds fresh ones on the next start.' -Apply {
        $p = Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\Explorer'
        Get-ChildItem -LiteralPath $p -Filter 'iconcache*' -Force -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
        Get-ChildItem -LiteralPath $p -Filter 'thumbcache*' -Force -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
        Write-Log 'Icon and thumbnail cache cleared. Restart Explorer to see it.'
    }

    # ---------------- Debloat (Win11Debloat + WinUtil) ----------------

    New-RegTweak -Id 'debloat-notifications' -Name 'Turn off notifications and the calendar flyout' -Group 'Ads and suggestions' -Risk 'Medium' -Desc 'Stops app and system toasts, including the calendar panel. The Action Center stops showing new items.' -Note 'Alarms and some app alerts are silent too.' -Reg @(
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\PushNotifications'; Name = 'ToastEnabled'; Value = 0; Original = 1 }
        @{ Path = 'HKCU:\Software\Policies\Microsoft\Windows\Explorer'; Name = 'DisableNotificationCenter'; Value = 1 }
    )

    New-RegTweak -Id 'debloat-365-ads' -Name 'Remove Microsoft 365 ads from Settings' -Group 'Ads and suggestions' -Desc 'Stops the Microsoft 365 promotion card on the Settings home page.' -Reg @(
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent'; Name = 'DisableConsumerAccountStateContent'; Value = 1 }
    )

    New-RegTweak -Id 'debloat-start-recommended' -Name 'Hide the Recommended section in Start' -Group 'Ads and suggestions' -Desc 'Removes the block of suggested apps and files under the pinned tiles.' -Note 'Windows Spotlight on the lock screen may stop as a side effect.' -Reg @(
        @{ Path = 'HKCU:\SOFTWARE\Policies\Microsoft\Windows\Explorer'; Name = 'HideRecommendedSection'; Value = 1 }
    )

    New-RegTweak -Id 'debloat-start-allapps' -Name 'Hide the All Apps list in Start' -Group 'Ads and suggestions' -Risk 'Medium' -Desc 'Removes the All Apps button and list from the Start menu. Search still finds installed apps.' -Note 'This is an unusual layout. Undo puts the list back.' -Reg @(
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer'; Name = 'NoStartMenuMorePrograms'; Value = 1 }
    )

    New-RegTweak -Id 'debloat-start-phone' -Name 'Remove the phone from Start' -Group 'Ads and suggestions' -Desc 'Hides the Phone Link device panel in the Start menu.' -Reg @(
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Start\Companions\Microsoft.YourPhone_8wekyb3d8bbwe'; Name = 'IsEnabled'; Value = 0 }
    )

    New-RegTweak -Id 'debloat-settings-home' -Name 'Hide the Settings home page' -Group 'Ads and suggestions' -Desc 'Settings opens on the System page instead of the home page with its promo cards.' -Reg @(
        @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer'; Name = 'SettingsPageVisibility'; Value = 'hide:home'; Kind = 'String' }
    )

    New-RegTweak -Id 'debloat-desktop-spotlight' -Name 'Turn off Windows Spotlight on the desktop' -Group 'Ads and suggestions' -Desc 'Stops the rotating desktop pictures and the Learn about this picture icon.' -Reg @(
        @{ Path = 'HKCU:\Software\Policies\Microsoft\Windows\CloudContent'; Name = 'DisableSpotlightCollectionOnDesktop'; Value = 1 }
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\HideDesktopIcons\NewStartPanel'; Name = '{2cc5ca98-6485-489a-920e-b3e88a6ccce3}'; Value = 1 }
    )

    New-RegTweak -Id 'debloat-find-my-device' -Name 'Turn off Find My Device' -Group 'Ads and suggestions' -Risk 'Medium' -Desc 'Stops Windows from using your account and location to find this PC.' -Note 'The Find My Device website can no longer locate it.' -Reg @(
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\FindMyDevice'; Name = 'AllowFindMyDevice'; Value = 0 }
    )

    New-RegTweak -Id 'debloat-edge-ai' -Name 'Turn off AI in Microsoft Edge' -Group 'AI' -Desc 'Removes the Copilot sidebar, page context, AI history search, AI themes and the built-in AI APIs.' -Note 'Edge keeps working. Some AI buttons disappear.' -Reg @(
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'CopilotCDPPageContext'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'CopilotPageContext'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'HubsSidebarEnabled'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'Microsoft365CopilotChatIconEnabled'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'EdgeEntraCopilotPageContext'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'EdgeHistoryAISearchEnabled'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'ComposeInlineEnabled'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'GenAILocalFoundationalModelSettings'; Value = 1 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'NewTabPageBingChatEnabled'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'BuiltInAIAPIsEnabled'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'AIGenThemesEnabled'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'ShareBrowsingHistoryWithCopilotSearchAllowed'; Value = 0 }
    )

    New-RegTweak -Id 'debloat-chrome-ai' -Name 'Turn off AI in Google Chrome' -Group 'AI' -Desc 'Switches off Gemini, Help me write, AI themes, tab compare and the other Chrome AI features.' -Note 'Chrome keeps working. Some menu items disappear.' -Reg @(
        @{ Path = 'HKLM:\SOFTWARE\Policies\Google\Chrome'; Name = 'AIModeSettings'; Value = 1 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Google\Chrome'; Name = 'AutofillPredictionSettings'; Value = 2 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Google\Chrome'; Name = 'ChromeSuggestionsSettings'; Value = 1 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Google\Chrome'; Name = 'CreateThemesSettings'; Value = 2 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Google\Chrome'; Name = 'DevToolsGenAiSettings'; Value = 2 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Google\Chrome'; Name = 'FindAndFillWithGeminiSettings'; Value = 2 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Google\Chrome'; Name = 'GeminiSettings'; Value = 1 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Google\Chrome'; Name = 'GeminiSparkSettings'; Value = 1 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Google\Chrome'; Name = 'GenAILocalFoundationalModelSettings'; Value = 1 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Google\Chrome'; Name = 'HelpMeWriteSettings'; Value = 2 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Google\Chrome'; Name = 'HistorySearchSettings'; Value = 2 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Google\Chrome'; Name = 'SearchContentSharingSettings'; Value = 1 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Google\Chrome'; Name = 'SmartTabSharingSettings'; Value = 1 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Google\Chrome'; Name = 'TabCompareSettings'; Value = 2 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Google\Chrome'; Name = 'ThirdPartyAiChatSettings'; Value = 1 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Google\Chrome'; Name = 'VoiceTypingSettings'; Value = 2 }
    )

    New-RegTweak -Id 'debloat-paint-ai' -Name 'Turn off AI in Paint' -Group 'AI' -Desc 'Removes Cocreator, generative fill, image creator, generative erase and background removal.' -Reg @(
        @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Paint'; Name = 'DisableCocreator'; Value = 1 }
        @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Paint'; Name = 'DisableGenerativeFill'; Value = 1 }
        @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Paint'; Name = 'DisableImageCreator'; Value = 1 }
        @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Paint'; Name = 'DisableGenerativeErase'; Value = 1 }
        @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Paint'; Name = 'DisableRemoveBackground'; Value = 1 }
    )

    New-RegTweak -Id 'debloat-notepad-ai' -Name 'Turn off AI in Notepad' -Group 'AI' -Desc 'Removes the AI writing tools from Notepad.' -Reg @(
        @{ Path = 'HKLM:\SOFTWARE\Policies\WindowsNotepad'; Name = 'DisableAIFeatures'; Value = 1 }
    )

    New-Tweak -Id 'debloat-ai-service' -Name 'Stop the AI Fabric service from starting' -Cat 'Debloat' -Group 'AI' -Risk 'Medium' -Desc 'Sets the Windows AI Fabric service to Manual so it does not start with Windows.' -Note 'Some new AI features stop working. Windows can still start it on demand.' -Detect {
        $s = Get-Service -Name 'WSAIFabricSvc' -ErrorAction SilentlyContinue
        $s -and $s.StartType -eq 'Manual'
    } -Apply {
        Set-Svc 'WSAIFabricSvc' 'Manual' -Stop
        Write-Log 'WSAIFabricSvc set to Manual.'
    } -Undo {
        Set-Svc 'WSAIFabricSvc' 'Automatic'
    }

    New-Tweak -Id 'debloat-windows-ai' -Name 'Remove Windows AI apps and turn off Recall' -Cat 'Debloat' -Group 'AI' -Risk 'High' -Exp -OneShot -Desc 'Removes the Copilot app and the Windows AI hub, disables the AI Fabric service, and turns off the optional Recall feature.' -Note 'This cannot be undone offline. Windows Update can bring back some AI parts.' -Apply {
        foreach ($name in 'MicrosoftWindows.Client.CoreAI', 'Microsoft.Windows.AIHub') {
            try {
                $p = @(Get-AppxPackage -Name $name -ErrorAction SilentlyContinue)
                foreach ($one in $p) { Remove-AppxPackage -Package $one.PackageFullName -ErrorAction SilentlyContinue }
            } catch { }
        }
        try {
            $p = @(Get-AppxPackage -AllUsers '*Copilot*' -ErrorAction SilentlyContinue)
            foreach ($one in $p) { Remove-AppxPackage -Package $one.PackageFullName -AllUsers -ErrorAction SilentlyContinue }
        } catch { }
        try { Set-Svc 'WSAIFabricSvc' 'Disabled' -Stop } catch { }
        try { Disable-WindowsOptionalFeature -FeatureName Recall -Online -NoRestart -ErrorAction SilentlyContinue | Out-Null } catch { }
        Write-Log 'Windows AI apps, the AI service and Recall are off.'
    }

    New-RegTweak -Id 'debloat-taskbar-left' -Name 'Align the taskbar to the left' -Group 'Start and taskbar' -Desc 'Moves the Start button and app icons to the left edge of the taskbar.' -Note 'A layout choice, not a privacy change.' -Reg @(
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'TaskbarAl'; Value = 0; Original = 1 }
    )

    New-RegTweak -Id 'debloat-hide-search' -Name 'Hide the search box from the taskbar' -Group 'Start and taskbar' -Desc 'Removes the search box from the taskbar. Win+S still opens search.' -Reg @(
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Search'; Name = 'SearchboxTaskbarMode'; Value = 0; Original = 2 }
    )

    New-RegTweak -Id 'debloat-combine-never' -Name 'Never combine taskbar buttons' -Group 'Start and taskbar' -Desc 'Shows every window as its own taskbar button with a label.' -Reg @(
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'TaskbarGlomLevel'; Value = 2; Original = 0 }
    )

    New-RegTweak -Id 'debloat-end-task' -Name 'Add End Task to the taskbar right-click menu' -Group 'Start and taskbar' -Desc 'Lets you close a program from its taskbar button, even when the window is stuck.' -Reg @(
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced\TaskbarDeveloperSettings'; Name = 'TaskbarEndTask'; Value = 1 }
    )

    New-RegTweak -Id 'debloat-last-active' -Name 'Click a taskbar group to focus the last window' -Group 'Start and taskbar' -Desc 'One click on a grouped taskbar button goes to the last active window instead of opening a list.' -Reg @(
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'LastActiveClick'; Value = 1 }
    )

    New-RegTweak -Id 'debloat-old-start' -Name 'Restore the older Start menu layout' -Group 'Start and taskbar' -Risk 'Medium' -Desc 'Turns on the feature flag for the Start menu layout that came before the 25H2 rollout.' -Note 'This does nothing on builds without that flag.' -Reg @(
        @{ Path = 'HKLM:\SYSTEM\ControlSet001\Control\FeatureManagement\Overrides\8\3036241548'; Name = 'EnabledState'; Value = 1 }
    )

    New-RegTweak -Id 'debloat-hidden-files' -Name 'Show hidden files and folders' -Group 'Explorer' -Risk 'Medium' -Desc 'Makes hidden files and folders visible in File Explorer.' -Note 'System files are still hidden. Remove this when you finish looking.' -Reg @(
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'Hidden'; Value = 1; Original = 2 }
    )

    New-RegTweak -Id 'debloat-hide-home' -Name 'Hide Home from the Explorer sidebar' -Group 'Explorer' -Desc 'Removes the Home entry from the File Explorer navigation pane.' -Reg @(
        @{ Path = 'HKCU:\Software\Classes\CLSID\{f874310e-b6b7-47dc-bc84-b9e6b38f5903}'; Name = 'System.IsPinnedToNameSpaceTree'; Value = 0; Original = 1 }
    )

    New-RegTweak -Id 'debloat-hide-gallery' -Name 'Hide Gallery from the Explorer sidebar' -Group 'Explorer' -Desc 'Removes the Gallery entry from the File Explorer navigation pane.' -Reg @(
        @{ Path = 'HKCU:\Software\Classes\CLSID\{e88865ea-0e1c-4e20-9aa6-edcd0212c87c}'; Name = 'System.IsPinnedToNameSpaceTree'; Value = 0; Original = 1 }
    )

    New-RegTweak -Id 'debloat-hide-onedrive' -Name 'Hide OneDrive from the Explorer sidebar' -Group 'Explorer' -Desc 'Removes the OneDrive entry from the navigation pane. The OneDrive folder and sync are not changed.' -Reg @(
        @{ Path = 'HKCU:\Software\Classes\CLSID\{018D5C66-4533-4307-9B53-224DE2ED1FE6}'; Name = 'System.IsPinnedToNameSpaceTree'; Value = 0; Original = 1 }
    )

    New-RegTweak -Id 'debloat-snap-off' -Name 'Turn off window snapping and Snap layouts' -Group 'Explorer' -Risk 'Low' -Desc 'Stops windows from snapping to edges and the layout flyout from appearing.' -Reg @(
        @{ Path = 'HKCU:\Control Panel\Desktop'; Name = 'WindowArrangementActive'; Value = '0'; Kind = 'String'; Original = '1' }
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'SnapAssist'; Value = 0; Original = 1 }
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'EnableSnapBar'; Value = 0; Original = 1 }
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'EnableSnapAssistFlyout'; Value = 0; Original = 1 }
    )

    New-RegTweak -Id 'debloat-storage-sense' -Name 'Turn off Storage Sense' -Group 'Explorer' -Desc 'Stops Windows from deleting temporary files automatically.' -Note 'You then clear temp files yourself with the Maintenance tab.' -Reg @(
        @{ Path = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\StorageSense\Parameters\StoragePolicy'; Name = '01'; Value = 0; Original = 1 }
    )

    New-RegTweak -Id 'debloat-modern-standby' -Name 'Turn off network in Modern Standby' -Group 'Explorer' -Risk 'Medium' -Desc 'Stops Windows from keeping the network alive while the PC sleeps.' -Note 'Downloads and remote access stop during sleep.' -Reg @(
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Power\PowerSettings\f15576e8-98b7-4186-b944-eafa664402d9'; Name = 'ACSettingIndex'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Power\PowerSettings\f15576e8-98b7-4186-b944-eafa664402d9'; Name = 'DCSettingIndex'; Value = 0 }
    )

    New-RegTweak -Id 'debloat-update-asap' -Name 'Stop getting updates as soon as they are ready' -Group 'Updates and system' -Desc 'Turns off the continuous innovation option for Windows Update.' -Reg @(
        @{ Path = 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'; Name = 'IsContinuousInnovationOptedIn'; Value = 0; Original = 1 }
    )

    New-RegTweak -Id 'debloat-device-apps' -Name 'Block device companion app installs' -Group 'Updates and system' -Desc 'Stops Windows from downloading the vendor app when you plug in a device, and stops vendor co-installers during driver setup.' -Reg @(
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Device Metadata'; Name = 'PreventDeviceMetadataFromNetwork'; Value = 1 }
        @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Device Installer'; Name = 'DisableCoInstallers'; Value = 1; Original = 0 }
    )

    New-RegTweak -Id 'debloat-wpbt' -Name 'Block firmware apps that run at boot' -Group 'Updates and system' -Risk 'Medium' -Desc 'Stops the Windows Platform Binary Table from running vendor programs before Windows starts.' -Note 'Some vendor anti-theft tools stop working.' -Reg @(
        @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager'; Name = 'DisableWpbtExecution'; Value = 1 }
    )

    New-Tweak -Id 'debloat-reserved-storage' -Name 'Turn off reserved storage' -Cat 'Debloat' -Group 'Updates and system' -Risk 'Medium' -OneShot -Desc 'Releases the 7 to 10 GB that Windows keeps for updates and temporary files.' -Note 'Feature updates can need that space back. Run the same Windows command to turn it on.' -Apply {
        $out = & dism.exe /Online /Set-ReservedStorageState /State:Disabled 2>&1
        $out | ForEach-Object { Write-Log "  $_" }
        if ($LASTEXITCODE -ne 0) { throw 'DISM could not change reserved storage.' }
    }

    New-Tweak -Id 'debloat-svchost' -Name 'Stop svchost.exe from splitting' -Cat 'Debloat' -Group 'Updates and system' -Risk 'Medium' -Desc 'Keeps service hosts in fewer processes. This can lower memory use on PCs with 12 GB or less.' -Note 'Xbox services can be affected. Restart Windows to see the change.' -Detect {
        $v = Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control' 'SvcHostSplitThresholdInKB'
        $v -and ([int64]$v -gt 16777216)
    } -Apply {
        $mem = (Get-CimInstance Win32_ComputerSystem -ErrorAction Stop).TotalPhysicalMemory
        $kb = [int64][math]::Ceiling($mem / 1KB)
        Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control' 'SvcHostSplitThresholdInKB' $kb 'DWord'
        Write-Log ("SvcHostSplitThresholdInKB set to {0} KB." -f $kb)
    } -Undo {
        Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control' 'SvcHostSplitThresholdInKB' 3670016 'DWord'
    }

    New-RegTweak -Id 'debloat-bitlocker-auto' -Name 'Stop automatic BitLocker encryption' -Group 'Updates and system' -Risk 'High' -Desc 'Stops Windows from encrypting new drives automatically when you sign in with a Microsoft account.' -Note 'Existing encrypted drives stay encrypted. Most people should leave automatic encryption on.' -Reg @(
        @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\BitLocker'; Name = 'PreventDeviceEncryption'; Value = 1 }
    )

    New-RegTweak -Id 'debloat-ipv4-preferred' -Name 'Prefer IPv4 over IPv6' -Group 'Updates and system' -Risk 'Medium' -Desc 'Lowers the IPv6 preference instead of disabling it. Some home networks open pages faster.' -Note 'IPv6 still works for addresses that need it.' -Reg @(
        @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip6\Parameters'; Name = 'DisabledComponents'; Value = 32; Original = 0 }
    )

    New-RegTweak -Id 'debloat-edge-debloat' -Name 'Debloat Microsoft Edge' -Group 'Vendor apps' -Desc 'Turns off the first-run tour, desktop shortcut, shopping assistant, rewards, sponsored top sites, personalization reports and the AI sidebar.' -Note 'Some settings are managed by policy and cannot be changed in Edge.' -Reg @(
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\EdgeUpdate'; Name = 'CreateDesktopShortcutDefault'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'PersonalizationReportingEnabled'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'ShowRecommendationsEnabled'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'HideFirstRunExperience'; Value = 1 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'UserFeedbackAllowed'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'ConfigureDoNotTrack'; Value = 1 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'AlternateErrorPagesEnabled'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'EdgeCollectionsEnabled'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'EdgeShoppingAssistantEnabled'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'MicrosoftEdgeInsiderPromotionEnabled'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'ShowMicrosoftRewards'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'WebWidgetAllowed'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'DiagnosticData'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'EdgeAssetDeliveryServiceEnabled'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'WalletDonationEnabled'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'DefaultBrowserSettingsCampaignEnabled'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'NewTabPageContentEnabled'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'NewTabPageHideDefaultTopSites'; Value = 1 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'TabServicesEnabled'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'DefaultBrowserSettingEnabled'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'SpotlightExperiencesAndRecommendationsEnabled'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'ShowAcrobatSubscriptionButton'; Value = 0 }
    )

    New-RegTweak -Id 'debloat-brave-debloat' -Name 'Debloat Brave' -Group 'Vendor apps' -Desc 'Turns off Brave Rewards, Wallet, VPN, Talk, News, AI chat, telemetry and the Tor button.' -Note 'The browser still works. Some menu items disappear.' -Reg @(
        @{ Path = 'HKLM:\SOFTWARE\Policies\BraveSoftware\Brave'; Name = 'BraveRewardsDisabled'; Value = 1 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\BraveSoftware\Brave'; Name = 'BraveWalletDisabled'; Value = 1 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\BraveSoftware\Brave'; Name = 'BraveVPNDisabled'; Value = 1 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\BraveSoftware\Brave'; Name = 'BraveAIChatEnabled'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\BraveSoftware\Brave'; Name = 'BraveStatsPingEnabled'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\BraveSoftware\Brave'; Name = 'BraveNewsDisabled'; Value = 1 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\BraveSoftware\Brave'; Name = 'BraveTalkDisabled'; Value = 1 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\BraveSoftware\Brave'; Name = 'TorDisabled'; Value = 1 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\BraveSoftware\Brave'; Name = 'BraveP3AEnabled'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\BraveSoftware\Brave'; Name = 'UrlKeyedAnonymizedDataCollectionEnabled'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\BraveSoftware\Brave'; Name = 'SafeBrowsingExtendedReportingEnabled'; Value = 0 }
        @{ Path = 'HKLM:\SOFTWARE\Policies\BraveSoftware\Brave'; Name = 'MetricsReportingEnabled'; Value = 0 }
    )

    New-Tweak -Id 'debloat-remove-edge' -Name 'Remove Microsoft Edge' -Cat 'Debloat' -Group 'Big removals' -Risk 'High' -Exp -OneShot -Desc 'Runs the Edge uninstaller for all users. The app is removed from this PC.' -Note 'This cannot be undone offline. Windows Update can put Edge back, and some apps open links with it.' -Apply {
        $appDir = Join-Path $env:ProgramFiles 'Microsoft\Edge\Application'
        if (-not (Test-Path -LiteralPath $appDir)) { $appDir = Join-Path ${env:ProgramFiles(x86)} 'Microsoft\Edge\Application' }
        $setup = @(Get-ChildItem -LiteralPath $appDir -Filter 'setup.exe' -Recurse -ErrorAction SilentlyContinue | Where-Object { $_.DirectoryName -like '*Installer*' }) | Select-Object -Last 1
        if (-not $setup) { throw 'The Edge installer was not found. Edge is not removed.' }
        $dummy = Join-Path $env:SystemRoot 'SystemApps\Microsoft.MicrosoftEdge_8wekyb3d8bbwe'
        if (-not (Test-Path -LiteralPath $dummy)) { New-Item -ItemType Directory -Path $dummy -Force | Out-Null }
        New-Item -ItemType File -Path (Join-Path $dummy 'MicrosoftEdge.exe') -Force | Out-Null
        Start-Process -FilePath $setup.FullName -ArgumentList '--uninstall --system-level --force-uninstall --delete-profile' -Wait
        Write-Log 'Microsoft Edge was removed.'
    }

    New-Tweak -Id 'debloat-remove-onedrive' -Name 'Remove Microsoft OneDrive' -Cat 'Debloat' -Group 'Big removals' -Risk 'High' -OneShot -Desc 'Runs the OneDrive uninstaller. Your OneDrive folder and its files are left on disk.' -Note 'This cannot be undone offline. The Store or the OneDrive site can install it again, but that needs a download.' -Apply {
        $setup = Join-Path $env:SystemRoot 'System32\OneDriveSetup.exe'
        if (-not (Test-Path -LiteralPath $setup)) { $setup = Join-Path $env:SystemRoot 'SysWOW64\OneDriveSetup.exe' }
        if (-not (Test-Path -LiteralPath $setup)) { throw 'The OneDrive uninstaller was not found. Nothing was removed.' }
        Start-Process -FilePath $setup -ArgumentList '/uninstall' -Wait
        Write-Log 'OneDrive was removed. The OneDrive folder and files were not deleted.'
    }

    # ---- added after the Win11Debloat and WinUtil coverage audit. Offline only. ----

    New-RegTweak -Id 'debloat-consumer-features' -Name 'Stop Windows from installing promoted apps' -Group 'Ads and suggestions' -Desc 'Stops Windows from installing suggested Store apps by itself and from showing promoted app suggestions.' -Reg @(
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent'; Name = 'DisableWindowsConsumerFeatures'; Value = 1 }
    )

    New-RegTweak -Id 'debloat-lockscreen-tips' -Name 'Remove tips and ads from the lock screen' -Group 'Ads and suggestions' -Desc 'Stops the fun facts, tips and rotating overlay text on the lock screen. The lock screen picture stays.' -Reg @(
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'; Name = 'SubscribedContent-338387Enabled'; Value = 0; Original = 1 }
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'; Name = 'RotatingLockScreenOverlayEnabled'; Value = 0; Original = 1 }
    )

    New-RegTweak -Id 'debloat-start-webview2' -Name 'Turn off the web content in Start' -Group 'Start and taskbar' -Risk 'Medium' -Desc 'Turns on the Windows feature flag that stops the newest Start menu from loading web content.' -Note 'This does nothing on builds without that flag. Restart Explorer to see the change.' -Reg @(
        @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\FeatureManagement\Overrides\8\1694661260'; Name = 'EnabledState'; Value = 1 }
    )

    New-RegTweak -Id 'debloat-alt-tab-tabs' -Name 'Hide browser tabs in Alt+Tab' -Group 'Start and taskbar' -Desc 'Alt+Tab shows one window per app instead of every open browser tab.' -Reg @(
        @{ Path = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'MultiTaskingAltTabFilter'; Value = 3 }
    )

    New-RegTweak -Id 'debloat-combine-mm-never' -Name 'Never combine buttons on other taskbars' -Group 'Start and taskbar' -Desc 'Keeps a separate button with a label for every window on secondary monitors.' -Note 'The main taskbar has its own card, "Never combine taskbar buttons".' -Reg @(
        @{ Path = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'MMTaskbarGlomLevel'; Value = 2; Original = 0 }
    )

    New-RegTweak -Id 'debloat-battery-percent' -Name 'Show the battery percentage in the tray' -Group 'Start and taskbar' -Desc 'Shows a number next to the battery icon instead of only the icon.' -Reg @(
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'IsBatteryPercentageEnabled'; Value = 1 }
    )

    New-Tweak -Id 'debloat-gamebar' -Name 'Stop Game Bar from opening for a controller' -Cat 'Debloat' -Group 'Gaming' -Risk 'Medium' -Desc 'Stops the controller shortcut from opening Game Bar and stops the Game Bar popup links from starting it.' -Note 'Game Bar can still be opened with Win+G. Undo puts the links back.' -Detect {
        (Get-RegValue 'HKCU:\SOFTWARE\Microsoft\GameBar' 'UseNexusForGameBarEnabled') -eq 0 -and
        "$(Get-RegValue 'HKLM:\SOFTWARE\Classes\ms-gamebar\shell\open\command' '(default)')" -eq '%SystemRoot%/System32/systray.exe'
    } -Apply {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\GameBar' 'UseNexusForGameBarEnabled' 0
        foreach ($n in 'ms-gamebar', 'ms-gamebarservices') {
            $root = "HKLM:\SOFTWARE\Classes\$n"
            New-RegKey -Path $root -Default "URL:$n"
            Set-RegValue $root 'URL Protocol' '' -Kind String
            Set-RegValue $root 'NoOpenWith' '' -Kind String
            New-RegKey -Path (Join-Path $root 'shell\open\command') -Default '%SystemRoot%/System32/systray.exe'
        }
        Write-Log 'Game Bar popup links point at systray.exe.'
    } -Undo {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\GameBar' 'UseNexusForGameBarEnabled' 1
        foreach ($n in 'ms-gamebar', 'ms-gamebarservices') {
            $root = "HKLM:\SOFTWARE\Classes\$n"
            New-RegKey -Path $root -Default "URL:$n"
            Set-RegValue $root 'URL Protocol' '' -Kind String
            Remove-RegValue $root 'NoOpenWith'
            Remove-RegKey (Join-Path $root 'shell\open\command')
        }
    }

    New-Tweak -Id 'debloat-hide-3d-objects' -Name 'Hide the 3D Objects folder' -Cat 'Debloat' -Group 'Explorer' -Desc 'Removes the 3D Objects folder from This PC for all users. The folder and its files are not deleted.' -Detect {
        Test-RegKeyAbsent @(
            'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\MyComputer\NameSpace\{0DB7E03F-FC29-4DC6-9020-FF41B59E513A}'
            'HKLM:\SOFTWARE\Wow6432Node\Microsoft\Windows\CurrentVersion\Explorer\MyComputer\NameSpace\{0DB7E03F-FC29-4DC6-9020-FF41B59E513A}'
        )
    } -Apply {
        foreach ($k in @(
            'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\MyComputer\NameSpace\{0DB7E03F-FC29-4DC6-9020-FF41B59E513A}'
            'HKLM:\SOFTWARE\Wow6432Node\Microsoft\Windows\CurrentVersion\Explorer\MyComputer\NameSpace\{0DB7E03F-FC29-4DC6-9020-FF41B59E513A}'
        )) { Remove-RegKey $k }
        Write-Log 'The 3D Objects folder is hidden.'
    } -Undo {
        foreach ($k in @(
            'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\MyComputer\NameSpace\{0DB7E03F-FC29-4DC6-9020-FF41B59E513A}'
            'HKLM:\SOFTWARE\Wow6432Node\Microsoft\Windows\CurrentVersion\Explorer\MyComputer\NameSpace\{0DB7E03F-FC29-4DC6-9020-FF41B59E513A}'
        )) { New-RegKey $k }
    }

    New-Tweak -Id 'debloat-hide-music' -Name 'Hide the Music folder' -Cat 'Debloat' -Group 'Explorer' -Desc 'Removes the Music folder from This PC for all users. The folder and its files are not deleted.' -Detect {
        Test-RegKeyAbsent @(
            'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\MyComputer\NameSpace\{3dfdf296-dbec-4fb4-81d1-6a3438bcf4de}'
            'HKLM:\SOFTWARE\Wow6432Node\Microsoft\Windows\CurrentVersion\Explorer\MyComputer\NameSpace\{3dfdf296-dbec-4fb4-81d1-6a3438bcf4de}'
        )
    } -Apply {
        foreach ($k in @(
            'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\MyComputer\NameSpace\{3dfdf296-dbec-4fb4-81d1-6a3438bcf4de}'
            'HKLM:\SOFTWARE\Wow6432Node\Microsoft\Windows\CurrentVersion\Explorer\MyComputer\NameSpace\{3dfdf296-dbec-4fb4-81d1-6a3438bcf4de}'
        )) { Remove-RegKey $k }
        Write-Log 'The Music folder is hidden.'
    } -Undo {
        $k64 = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\MyComputer\NameSpace\{3dfdf296-dbec-4fb4-81d1-6a3438bcf4de}'
        New-RegKey $k64 -Default 'CLSID_ThisPCLocalMusicRegFolder'
        Set-RegValue $k64 'HiddenByDefault' 1
        New-RegKey 'HKLM:\SOFTWARE\Wow6432Node\Microsoft\Windows\CurrentVersion\Explorer\MyComputer\NameSpace\{3dfdf296-dbec-4fb4-81d1-6a3438bcf4de}'
    }

    New-Tweak -Id 'debloat-hide-duplicate-drives' -Name 'Hide duplicate removable drives' -Cat 'Debloat' -Group 'Explorer' -Desc 'Stops the same USB drive from appearing twice in the Explorer sidebar.' -Detect {
        Test-RegKeyAbsent 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Desktop\NameSpace\DelegateFolders\{F5FB2C77-0E2F-4A16-A381-3E560C68BC83}'
    } -Apply {
        Remove-RegKey 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Desktop\NameSpace\DelegateFolders\{F5FB2C77-0E2F-4A16-A381-3E560C68BC83}'
    } -Undo {
        New-RegKey 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Desktop\NameSpace\DelegateFolders\{F5FB2C77-0E2F-4A16-A381-3E560C68BC83}' -Default 'Removable Drives'
    }

    New-Tweak -Id 'debloat-context-library' -Name 'Remove Include in library from the right-click menu' -Cat 'Debloat' -Group 'Explorer' -Desc 'Takes the Include in library entry out of the folder right-click menu.' -Detect {
        Test-RegKeyAbsent 'HKLM:\SOFTWARE\Classes\Folder\ShellEx\ContextMenuHandlers\Library Location'
    } -Apply {
        Remove-RegKey 'HKLM:\SOFTWARE\Classes\Folder\ShellEx\ContextMenuHandlers\Library Location'
    } -Undo {
        New-RegKey 'HKLM:\SOFTWARE\Classes\Folder\ShellEx\ContextMenuHandlers\Library Location' -Default '{3dad6c5d-2167-4cae-9914-f99e41c12cfa}'
    }

    New-Tweak -Id 'debloat-context-sharing' -Name 'Remove Give access to from the right-click menu' -Cat 'Debloat' -Group 'Explorer' -Desc 'Takes the Give access to entry out of the right-click menu for files, folders and drives.' -Detect {
        Test-RegKeyAbsent @(
            'HKLM:\SOFTWARE\Classes\*\shellex\ContextMenuHandlers\Sharing'
            'HKLM:\SOFTWARE\Classes\Directory\Background\shellex\ContextMenuHandlers\Sharing'
            'HKLM:\SOFTWARE\Classes\Directory\shellex\ContextMenuHandlers\Sharing'
            'HKLM:\SOFTWARE\Classes\Drive\shellex\ContextMenuHandlers\Sharing'
            'HKLM:\SOFTWARE\Classes\LibraryFolder\background\shellex\ContextMenuHandlers\Sharing'
            'HKLM:\SOFTWARE\Classes\UserLibraryFolder\shellex\ContextMenuHandlers\Sharing'
        )
    } -Apply {
        foreach ($k in @(
            'HKLM:\SOFTWARE\Classes\*\shellex\ContextMenuHandlers\Sharing'
            'HKLM:\SOFTWARE\Classes\Directory\Background\shellex\ContextMenuHandlers\Sharing'
            'HKLM:\SOFTWARE\Classes\Directory\shellex\ContextMenuHandlers\Sharing'
            'HKLM:\SOFTWARE\Classes\Drive\shellex\ContextMenuHandlers\Sharing'
            'HKLM:\SOFTWARE\Classes\LibraryFolder\background\shellex\ContextMenuHandlers\Sharing'
            'HKLM:\SOFTWARE\Classes\UserLibraryFolder\shellex\ContextMenuHandlers\Sharing'
        )) { Remove-RegKey $k }
        Write-Log 'The Give access to menu entry is removed.'
    } -Undo {
        foreach ($k in @(
            'HKLM:\SOFTWARE\Classes\*\shellex\ContextMenuHandlers\Sharing'
            'HKLM:\SOFTWARE\Classes\Directory\Background\shellex\ContextMenuHandlers\Sharing'
            'HKLM:\SOFTWARE\Classes\Directory\shellex\ContextMenuHandlers\Sharing'
            'HKLM:\SOFTWARE\Classes\Drive\shellex\ContextMenuHandlers\Sharing'
            'HKLM:\SOFTWARE\Classes\LibraryFolder\background\shellex\ContextMenuHandlers\Sharing'
            'HKLM:\SOFTWARE\Classes\UserLibraryFolder\shellex\ContextMenuHandlers\Sharing'
        )) { New-RegKey $k -Default '{f81e9010-6ea4-11ce-a7ff-00aa003ca9f6}' }
    }

    New-Tweak -Id 'debloat-context-share' -Name 'Remove Share from the right-click menu' -Cat 'Debloat' -Group 'Explorer' -Desc 'Takes the Share entry out of the file right-click menu.' -Detect {
        Test-RegKeyAbsent 'HKLM:\SOFTWARE\Classes\*\shellex\ContextMenuHandlers\ModernSharing'
    } -Apply {
        Remove-RegKey 'HKLM:\SOFTWARE\Classes\*\shellex\ContextMenuHandlers\ModernSharing'
    } -Undo {
        New-RegKey 'HKLM:\SOFTWARE\Classes\*\shellex\ContextMenuHandlers\ModernSharing' -Default '{e2bf9676-5f8f-435c-97eb-11607a5bedf7}'
    }

    New-RegTweak -Id 'debloat-hide-drive-letters' -Name 'Hide drive letters in Explorer' -Group 'Explorer' -Desc 'Shows drive names without the letter before them. The drives still work.' -Reg @(
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer'; Name = 'ShowDriveLettersFirst'; Value = 2; Original = 0 }
    )

    New-RegTweak -Id 'debloat-dark-mode' -Name 'Use dark mode for Windows' -Group 'Appearance' -Desc 'Turns on dark mode for Windows and for apps that follow the Windows theme.' -Reg @(
        @{ Path = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize'; Name = 'AppsUseLightTheme'; Value = 0; Original = 1 }
        @{ Path = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize'; Name = 'SystemUsesLightTheme'; Value = 0; Original = 1 }
    )

    New-RegTweak -Id 'debloat-scrollbars' -Name 'Always show scrollbars' -Group 'Appearance' -Desc 'Stops Windows from hiding scrollbars when you do not use them.' -Reg @(
        @{ Path = 'HKCU:\Control Panel\Accessibility'; Name = 'DynamicScrollbars'; Value = 0; Original = 1 }
    )

    New-RegTweak -Id 'debloat-utc-clock' -Name 'Store the clock in UTC' -Group 'Updates and system' -Risk 'Medium' -Desc 'Makes Windows keep the hardware clock in UTC so a Linux install on the same PC shows the correct time.' -Note 'Only useful on a PC that also runs Linux. Windows still shows your local time.' -Reg @(
        @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\TimeZoneInformation'; Name = 'RealTimeIsUniversal'; Value = 1; Kind = 'QWord'; Original = 0 }
    )

    New-RegTweak -Id 'debloat-unsigned-rdp' -Name 'Stop the unsigned RDP warning' -Group 'Updates and system' -Risk 'Medium' -Desc 'Stops the warning that appears when you open a Remote Desktop file from an unknown publisher.' -Note 'Only do this for RDP files that you trust.' -Reg @(
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Terminal Services\Client'; Name = 'RedirectionWarningDialogVersion'; Value = 1 }
        @{ Path = 'HKCU:\SOFTWARE\Microsoft\Terminal Server Client'; Name = 'RdpLaunchConsentAccepted'; Value = 1 }
    )

    New-RegTweak -Id 'debloat-detailed-bsod' -Name 'Show details on a blue screen' -Group 'Updates and system' -Desc 'Shows the stop code and the failing driver on a blue screen instead of only the sad face.' -Reg @(
        @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\CrashControl'; Name = 'DisplayParameters'; Value = 1; Original = 0 }
        @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\CrashControl'; Name = 'DisableEmoticon'; Value = 1; Original = 0 }
    )

    New-RegTweak -Id 'debloat-verbose-logon' -Name 'Show detailed startup messages' -Group 'Updates and system' -Risk 'Medium' -Desc 'Shows each startup and shutdown step instead of only the spinning circle.' -Note 'This does not speed up the start. It only shows what Windows is doing.' -Reg @(
        @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'; Name = 'VerboseStatus'; Value = 1; Original = 0 }
    )

    New-RegTweak -Id 'debloat-numlock' -Name 'Turn Num Lock on at startup' -Group 'Updates and system' -Desc 'Sets Num Lock on for the current user and for new users.' -Reg @(
        @{ Path = 'HKCU:\Control Panel\Keyboard'; Name = 'InitialKeyboardIndicators'; Value = '2'; Kind = 'String'; Original = '0' }
        @{ Path = 'HKU:\.Default\Control Panel\Keyboard'; Name = 'InitialKeyboardIndicators'; Value = '2'; Kind = 'String'; Original = '0' }
    )

    New-Tweak -Id 'debloat-winutil-services' -Name 'Stop Offline Files, Internet Sharing and Storage Service' -Cat 'Debloat' -Group 'Updates and system' -Risk 'Medium' -Desc 'Turns off Offline Files and Internet Connection Sharing, and sets the Storage Service to manual.' -Note 'Mobile hotspot and Offline Files stop working. Normal file sharing still works.' -Detect {
        (Get-SvcStart 'CscService') -eq 'Disabled' -and (Get-SvcStart 'SharedAccess') -eq 'Disabled'
    } -Apply {
        foreach ($s in 'CscService', 'SharedAccess') { Set-Svc -Name $s -StartupType Disabled -Stop }
        Set-Svc -Name 'StorSvc' -StartupType Manual
        Write-Log 'Offline Files and Internet Connection Sharing are off.'
    } -Undo {
        Set-Svc -Name 'CscService' -StartupType Manual
        Set-Svc -Name 'SharedAccess' -StartupType Automatic
        Set-Svc -Name 'StorSvc' -StartupType Automatic
    }

    New-Tweak -Id 'debloat-razer-block' -Name 'Block Razer software installs' -Cat 'Debloat' -Group 'Vendor apps' -Risk 'Medium' -Desc 'Denies write access to the Razer installer folder and stops device co-installers, so Windows cannot add Razer software.' -Note 'Razer hardware still works without the software. This also stops automatic driver search from Windows Update.' -Detect {
        Test-FolderDeny (Join-Path $env:SystemRoot 'Installer\Razer') -and
        (Get-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\DriverSearching' 'SearchOrderConfig') -eq 0 -and
        (Get-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Device Installer' 'DisableCoInstallers') -eq 1
    } -Apply {
        $path = Join-Path $env:SystemRoot 'Installer\Razer'
        Set-FolderDeny $path
        Set-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\DriverSearching' 'SearchOrderConfig' 0
        Set-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Device Installer' 'DisableCoInstallers' 1
        Write-Log 'Razer installs are blocked.'
    } -Undo {
        $path = Join-Path $env:SystemRoot 'Installer\Razer'
        Set-FolderDeny $path -Remove
        Set-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\DriverSearching' 'SearchOrderConfig' 1
        Set-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Device Installer' 'DisableCoInstallers' 0
    }

    New-Tweak -Id 'debloat-logi-block' -Name 'Block the Logitech Download Assistant' -Cat 'Debloat' -Group 'Vendor apps' -Risk 'Medium' -Desc 'Stops the Logitech Download Assistant process and denies write access to its folder, so Windows Update cannot reinstall it.' -Note 'Logitech hardware still works without the assistant.' -Detect {
        $base = if ($env:ProgramW6432) { $env:ProgramW6432 } else { $env:ProgramFiles }
        Test-FolderDeny (Join-Path $base 'LogiDownloadAssistant')
    } -Apply {
        Get-Process -Name 'logi_download_assistant' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        $base = if ($env:ProgramW6432) { $env:ProgramW6432 } else { $env:ProgramFiles }
        Set-FolderDeny (Join-Path $base 'LogiDownloadAssistant')
        Write-Log 'Logitech Download Assistant installs are blocked.'
    } -Undo {
        $base = if ($env:ProgramW6432) { $env:ProgramW6432 } else { $env:ProgramFiles }
        Set-FolderDeny (Join-Path $base 'LogiDownloadAssistant') -Remove
    }

    # ---------------- extra System options ----------------
    New-Tweak -Id 'autoplay-off' -Name 'Turn off AutoPlay' -Cat 'System' -Risk 'Low' -Desc 'Stops Windows from asking what to do when you plug in a drive, a phone or a disc.' -Reg @(@{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\AutoplayHandlers'; Name = 'DisableAutoplay'; Value = 1 })

    New-Tweak -Id 'autorun-drives-off' -Name 'Turn off AutoRun on every drive' -Cat 'System' -Risk 'Low' -Desc 'Stops programs on a USB drive or a disc from starting by themselves. A common way for malware to spread.' -Reg @(@{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer'; Name = 'NoDriveTypeAutoRun'; Value = 255 })

    New-Tweak -Id 'remote-assistance-off' -Name 'Turn off Remote Assistance' -Cat 'System' -Risk 'Low' -Desc 'Stops another person from taking control of this PC through the old Remote Assistance invite or an unsolicited offer.' -Note 'Remote Desktop is a different feature and is not changed.' -Reg @(@{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\Remote Assistance'; Name = 'fAllowToGetHelp'; Value = 0 }, @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\Remote Assistance'; Name = 'fAllowUnsolicited'; Value = 0 })

    New-Tweak -Id 'store-auto-updates-off' -Name 'Stop the Store from updating apps by itself' -Cat 'System' -Risk 'Low' -Desc 'Apps update only when you open the Store and press Update. Good on a metered link or a small drive.' -Note 'An old app can miss security fixes. Update now and then.' -Reg @(@{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\WindowsStore'; Name = 'AutoDownload'; Value = 2 })

    New-Tweak -Id 'gamebar-tips-off' -Name 'Stop the Game Bar start-up tips' -Cat 'System' -Risk 'Low' -Desc 'The Game Bar no longer opens a tips panel the first time you start a game.' -Reg @(@{ Path = 'HKCU:\Software\Microsoft\GameBar'; Name = 'ShowStartupPanel'; Value = 0 })

    New-Tweak -Id 'restart-apps-off' -Name 'Do not reopen apps after sign-in' -Cat 'System' -Risk 'Low' -Desc 'Windows stops reopening the apps you had open before a restart. A sign-in is quieter and faster.' -Reg @(@{ Path = 'HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Winlogon'; Name = 'RestartApps'; Value = 0 })

    New-Tweak -Id 'signin-auto-restart-off' -Name 'Do not finish updates after sign-in' -Cat 'System' -Risk 'Low' -Desc 'Stops Windows from using your sign-in details to finish setting up a device after an update.' -Reg @(@{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'; Name = 'DisableAutomaticRestartSignOn'; Value = 1 })

    New-Tweak -Id 'insider-service-off' -Name 'Disable the Windows Insider service' -Cat 'System' -Risk 'Low' -Desc 'Stops the service that checks for Windows Insider builds. A release build does not need it.' -Detect { (Get-SvcStart 'wisvc') -eq 'Disabled' } -Apply { Set-Svc -Name 'wisvc' -StartupType Disabled -Stop } -Undo { Set-Svc -Name 'wisvc' -StartupType Manual }

    New-Tweak -Id 'pca-service-off' -Name 'Disable the Program Compatibility Assistant' -Cat 'System' -Risk 'Low' -Desc 'Stops the helper that watches for old programs and offers a compatibility fix. It saves a little RAM.' -Note 'A very old program may need Compatibility mode set by hand.' -Detect { (Get-SvcStart 'PcaSvc') -eq 'Disabled' } -Apply { Set-Svc -Name 'PcaSvc' -StartupType Disabled -Stop } -Undo { Set-Svc -Name 'PcaSvc' -StartupType Manual }

    # ---------------- extra Privacy options ----------------
    New-Tweak -Id 'clipboard-sync-off' -Name 'Stop clipboard sync between devices' -Cat 'Privacy' -Risk 'Low' -Desc 'Text you copy stays on this PC and is not sent to other devices signed in to the same account.' -Reg @(@{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System'; Name = 'AllowCrossDeviceClipboard'; Value = 0 })

    New-Tweak -Id 'clipboard-history-off' -Name 'Turn off clipboard history' -Cat 'Privacy' -Risk 'Low' -Desc 'Windows stops keeping a list of the last items you copied. Fewer copies stay in memory and on disk.' -Reg @(@{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System'; Name = 'AllowClipboardHistory'; Value = 0 })

    New-Tweak -Id 'app-diagnostics-off' -Name 'Stop apps from reading diagnostics' -Cat 'Privacy' -Risk 'Low' -Desc 'Apps can no longer read this PC diagnostic data through the Windows privacy switch.' -Note 'Some support tools lose a data source. Windows Update and Defender still work.' -Reg @(@{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\appDiagnostics'; Name = 'Value'; Value = 'Deny'; Kind = 'String' })

    # ---------------- extra Visual options ----------------
    New-Tweak -Id 'clock-seconds-on' -Name 'Show seconds in the clock' -Cat 'Visual' -Risk 'Low' -Desc 'The taskbar clock shows hours, minutes and seconds.' -Reg @(@{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'ShowSecondsInSystemClock'; Value = 1 })

    New-Tweak -Id 'meet-now-off' -Name 'Hide the Meet Now icon' -Cat 'Visual' -Risk 'Low' -Desc 'Removes the Meet Now camera icon from the taskbar notification area.' -Reg @(@{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'HideSCAMeetNow'; Value = 1 })

    New-Tweak -Id 'ink-workspace-off' -Name 'Turn off the Windows Ink Workspace' -Cat 'Visual' -Risk 'Low' -Desc 'The pen menu no longer opens from the taskbar. Pen input still works in apps.' -Reg @(@{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\WindowsInkWorkspace'; Name = 'AllowWindowsInkWorkspace'; Value = 0 })

    New-Tweak -Id 'touch-keyboard-off' -Name 'Stop the touch keyboard from opening by itself' -Cat 'Visual' -Risk 'Low' -Desc 'The touch keyboard no longer appears when Windows thinks you need it. Open it from the taskbar when you do.' -Reg @(@{ Path = 'HKCU:\Software\Microsoft\TabletTip\1.7'; Name = 'EnableDesktopModeAutoInvoke'; Value = 0 })

    New-Tweak -Id 'lock-camera-off' -Name 'Turn off the lock screen camera' -Cat 'Visual' -Risk 'Low' -Desc 'Removes the camera button from the lock screen, so a passer-by cannot take a photo from there.' -Reg @(@{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Personalization'; Name = 'NoLockScreenCamera'; Value = 1 })

    New-Tweak -Id 'lock-slideshow-off' -Name 'Turn off the lock screen slide show' -Cat 'Visual' -Risk 'Low' -Desc 'The lock screen shows one picture instead of a slide show.' -Reg @(@{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Personalization'; Name = 'NoLockScreenSlideshow'; Value = 1 })

    New-Tweak -Id 'lock-spotlight-off' -Name 'Use a picture instead of Spotlight on the lock screen' -Cat 'Visual' -Risk 'Low' -Desc 'Windows stops downloading new lock screen pictures from Microsoft.' -Reg @(@{ Path = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'; Name = 'RotatingLockScreenEnabled'; Value = 0 })

    New-Tweak -Id 'startup-sound-off' -Name 'Turn off the Windows start-up sound' -Cat 'Visual' -Risk 'Low' -Desc 'Windows starts without the short chime.' -Reg @(@{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Authentication\LogonUI\BootAnimation'; Name = 'DisableStartupSound'; Value = 1 })

    # ---------------- extra Registry options ----------------
    New-Tweak -Id 'balloon-tips-off' -Name 'Turn off balloon tips' -Cat 'Registry' -Risk 'Low' -Desc 'Stops the small pop-up tips that appear above the notification area.' -Reg @(@{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'EnableBalloonTips'; Value = 0 })

    New-Tweak -Id 'cd-burning-off' -Name 'Turn off built-in CD burning' -Cat 'Registry' -Risk 'Low' -Desc 'Windows stops offering to write files to a blank disc. Use another burning app if you need one.' -Reg @(@{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer'; Name = 'NoCDBurning'; Value = 1 })

    New-Tweak -Id 'thumbnail-cache-off' -Name 'Stop Windows from caching thumbnails' -Cat 'Registry' -Risk 'Low' -Desc 'Explorer builds each picture preview again instead of keeping a cache. Saves disk writes on a small SSD.' -Note 'Big photo folders scroll slower.' -Reg @(@{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'DisableThumbnailCache'; Value = 1 })

    New-Tweak -Id 'clear-pagefile-shutdown' -Name 'Clear the page file at shutdown' -Cat 'Registry' -Risk 'Medium' -Desc 'Windows overwrites the page file when it shuts down, so old memory content is not left on disk.' -Note 'Shutdown can take longer on a slow drive.' -Reg @(@{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management'; Name = 'ClearPageFileAtShutdown'; Value = 1 })

    # ---------------- extra Network options ----------------
    New-Tweak -Id 'dns-google' -Name 'Use Google DNS (8.8.8.8)' -Cat 'Network' -Risk 'Medium' -Desc 'Sets every connected adapter to Google DNS. A fallback when Cloudflare is slow on your link.' -Note 'Undo puts the adapters back to automatic (DHCP) DNS. Use one DNS choice at a time.' -Detect {
        if ($script:DnsClientAddresses) {
            @($script:DnsClientAddresses | Where-Object { @($_) -contains '8.8.8.8' }).Count -gt 0
        } else {
            @(Get-DnsClientServerAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.ServerAddresses -contains '8.8.8.8' }).Count -gt 0
        }
    } -Apply {
        Set-DnsPreset '8.8.8.8' '8.8.4.4'
    } -Undo {
        foreach ($a in @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' })) {
            Set-DnsClientServerAddress -InterfaceIndex $a.ifIndex -ResetServerAddresses -ErrorAction SilentlyContinue
        }
        Clear-DnsClientCache
    }

    New-Tweak -Id 'dns-quad9' -Name 'Use Quad9 DNS (9.9.9.9)' -Cat 'Network' -Risk 'Medium' -Desc 'Sets every connected adapter to Quad9 DNS. Quad9 blocks known malicious domains.' -Note 'Undo puts the adapters back to automatic (DHCP) DNS. Use one DNS choice at a time.' -Detect {
        if ($script:DnsClientAddresses) {
            @($script:DnsClientAddresses | Where-Object { @($_) -contains '9.9.9.9' }).Count -gt 0
        } else {
            @(Get-DnsClientServerAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.ServerAddresses -contains '9.9.9.9' }).Count -gt 0
        }
    } -Apply {
        Set-DnsPreset '9.9.9.9' '149.112.112.112'
    } -Undo {
        foreach ($a in @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' })) {
            Set-DnsClientServerAddress -InterfaceIndex $a.ifIndex -ResetServerAddresses -ErrorAction SilentlyContinue
        }
        Clear-DnsClientCache
    }

    # ---------------- extra Maintenance actions ----------------
    New-Tweak -Id 'sfc-scan' -Name 'Check and repair Windows system files' -Cat 'Maintenance' -OneShot -Risk 'Medium' -Exp -Desc 'Runs sfc /scannow. It reads every protected system file and repairs a damaged one.' -Note 'This can take 5 to 15 minutes. Keep the window open until it finishes.' -Apply {
        $out = @(& sfc.exe /scannow 2>&1)
        foreach ($line in $out) { if ("$line".Trim()) { Write-Log "  $line" } }
        if ($LASTEXITCODE -ne 0) { throw "sfc finished with code $LASTEXITCODE. See the Activity log." }
        Write-Log 'System file check finished.'
    }

    New-Tweak -Id 'chkdsk-scan' -Name 'Scan the system drive for errors' -Cat 'Maintenance' -OneShot -Risk 'Medium' -Exp -Desc 'Runs chkdsk /scan in read-only mode. It finds file system errors and does not change the drive.' -Note 'This can take several minutes on a full drive. A repair needs a restart and is not done here.' -Apply {
        if (-not $env:SystemDrive) { throw 'The system drive was not found.' }
        $out = @(& chkdsk.exe $env:SystemDrive /scan 2>&1)
        foreach ($line in $out) { if ("$line".Trim()) { Write-Log "  $line" } }
        if ($out.Count -eq 0) { throw 'chkdsk returned no result.' }
        Write-Log 'Drive scan finished.'
    }

    New-Tweak -Id 'do-cache-clear' -Name 'Clear the Delivery Optimization cache' -Cat 'Maintenance' -OneShot -Risk 'Low' -Desc 'Deletes update files that Windows keeps to share with other PCs. Frees space when updates are done.' -Apply {
        Delete-DeliveryOptimizationCache -Force -ErrorAction Stop
        Write-Log 'The Delivery Optimization cache was cleared.'
    }

    New-Tweak -Id 'wer-queue-clear' -Name 'Clear queued error reports' -Cat 'Maintenance' -OneShot -Risk 'Low' -Desc 'Deletes error reports that wait to be sent or read. Frees some space and clears old crash data.' -Note 'This covers the report queue and temp folders, not the Windows event log.' -Apply {
        $dirs = @((Join-Path $env:ProgramData 'Microsoft\Windows\WER\ReportQueue'), (Join-Path $env:ProgramData 'Microsoft\Windows\WER\Temp'))
        $n = 0
        foreach ($d in $dirs) {
            if (-not (Test-Path -LiteralPath $d)) { continue }
            foreach ($f in @(Get-ChildItem -LiteralPath $d -Force -ErrorAction SilentlyContinue)) {
                try { Remove-Item -LiteralPath $f.FullName -Recurse -Force -ErrorAction Stop; $n++ } catch { }
            }
        }
        Write-Log "Cleared $n items from the error report queue."
    }

    # ---------------- more Visual options (look) ----------------
    New-Tweak -Id 'accent-titlebars-on' -Name 'Use your accent colour on title bars and the taskbar' -Cat 'Visual' -Risk 'Low' -Desc 'Paints open window title bars and the taskbar in the accent colour you picked in Settings.' -Note 'The colour itself comes from Settings, Personalisation, Colours.' -Detect {
        (Get-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\DWM' 'ColorPrevalence') -eq 1
    } -Apply {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\DWM' 'ColorPrevalence' 1
    } -Undo {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\DWM' 'ColorPrevalence' 0
    }

    New-Tweak -Id 'small-taskbar-icons' -Name 'Small taskbar icons' -Cat 'Visual' -Risk 'Low' -Desc 'Shrinks the taskbar buttons and gives the open windows more room on a small screen.' -Note 'Restart Explorer, or sign out, to see the change.' -Detect {
        (Get-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'TaskbarSi') -eq 0
    } -Apply {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'TaskbarSi' 0
    } -Undo {
        Set-RegValue 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'TaskbarSi' 1
    }

)

$script:Active = @($script:Tweaks)
$script:Games = @()
$script:GamesReady = $false
$script:GameTweaks = @()
$script:SteamRoot = $null
$script:GameChecks = @{}
$script:GameSelLabels = @{}
$script:GameSliders = @{}
$script:SliderGuard = $false
$script:GameBlocklist = @(
    'wallpaperengine', 'steamtools', 'bakkesmod', 'easyanticheat', 'ubisoftanticheat',
    'cheatengine', 'battleye', 'steamworks', 'discord', 'medal', 'playit', '3dmark',
    'epicgameslauncher', 'epicgames', 'ubisoftconnect', 'battlenet', 'riotclient',
    'origin', 'eadesktop', 'steam', 'steamvr', 'protonvpn'
)

$script:GameOptions = @(
    [pscustomobject]@{
        Id = 'dpi'; Name = 'Ignore display scaling'; Level = 25; Risk = 'Medium'; Exp = $true
        Desc = 'The game draws at its own size. Windows stops stretching it for your desktop scale.'
        Detect = { param($g) "$($script:CompatFlags[$g.Exe])" -match 'HIGHDPIAWARE' }
        Apply = { param($g) Set-AppCompatFlag -Exe $g.Exe -Flag 'HIGHDPIAWARE' }
        Undo = { param($g) Remove-AppCompatFlag -Exe $g.Exe -Flag 'HIGHDPIAWARE' }
    }
    [pscustomobject]@{
        Id = 'fsopt'; Name = 'Fullscreen optimizations off'; Level = 40; Risk = 'Low'; Exp = $false
        Desc = 'Stops Windows from stretching the game window. Many games feel sharper and alt-tab faster.'
        Detect = { param($g) "$($script:CompatFlags[$g.Exe])" -match 'DISABLEDXMAXIMIZEDWINDOWEDMODE' }
        Apply = { param($g) Set-AppCompatFlag -Exe $g.Exe -Flag 'DISABLEDXMAXIMIZEDWINDOWEDMODE' }
        Undo = { param($g) Remove-AppCompatFlag -Exe $g.Exe -Flag 'DISABLEDXMAXIMIZEDWINDOWEDMODE' }
    }
    [pscustomobject]@{
        Id = 'gpu-pref'; Name = 'High performance GPU'; Level = 55; Risk = 'Low'; Exp = $false
        Desc = 'On a laptop with two graphics chips, this game always uses the stronger one.'
        Detect = { param($g) "$($script:GpuPrefs[$g.Exe])" -match 'GpuPreference=2' }
        Apply = { param($g) Set-RegValue 'HKCU:\SOFTWARE\Microsoft\DirectX\UserGpuPreferences' $g.Exe 'GpuPreference=2;' -Kind String }
        Undo = { param($g) Remove-RegValue 'HKCU:\SOFTWARE\Microsoft\DirectX\UserGpuPreferences' $g.Exe }
    }
    [pscustomobject]@{
        Id = 'av-exclude'; Name = 'Antivirus exclusion'; Level = 65; Risk = 'Medium'; Exp = $false
        Desc = 'Windows Defender stops scanning this game folder. Fewer stutters while the game loads files.'
        Detect = { param($g) $script:MpExclusions -contains $g.Folder }
        Apply = {
            param($g)
            if ((Test-DefenderTamper) -eq $true) { throw 'Windows tamper protection blocks new antivirus exclusions from apps. Add the folder in Windows Security, or turn tamper protection off, then try again.' }
            Add-MpPreference -ExclusionPath $g.Folder -ErrorAction Stop
        }
        Undo = { param($g) Remove-MpPreference -ExclusionPath $g.Folder -ErrorAction SilentlyContinue }
    }
    [pscustomobject]@{
        Id = 'qos-dscp'; Name = 'QoS priority tag'; Level = 70; Risk = 'Medium'; Exp = $false
        Desc = 'Windows tags this game traffic so the router can put it ahead of downloads.'
        Detect = { param($g) @($script:QosPolicies | Where-Object { $_.Name -eq ('Jordans ' + $g.Id) -or $_.Name -eq ('Pulse ' + $g.Id) }).Count -gt 0 }
        Apply = { param($g) New-NetQosPolicy -Name ('Jordans ' + $g.Id) -AppPathNameMatchCondition $g.Exe -DSCPAction 46 -ErrorAction Stop | Out-Null }
        Undo = {
            param($g)
            Remove-NetQosPolicy -Name ('Jordans ' + $g.Id) -ErrorAction SilentlyContinue | Out-Null
            Remove-NetQosPolicy -Name ('Pulse ' + $g.Id) -ErrorAction SilentlyContinue | Out-Null
        }
    }
    [pscustomobject]@{
        Id = 'cpu-priority'; Name = 'High CPU priority'; Level = 80; Risk = 'Medium'; Exp = $true
        Desc = 'Windows gives this game more CPU time than your other apps.'
        Detect = { param($g) $script:Ifeo[$g.ExeName]['CpuPriorityClass'] -eq 3 }
        Apply = { param($g) Set-RegValue ("HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\{0}\PerfOptions" -f $g.ExeName) 'CpuPriorityClass' 3 }
        Undo = { param($g) Remove-RegValue ("HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\{0}\PerfOptions" -f $g.ExeName) 'CpuPriorityClass' }
    }
    [pscustomobject]@{
        Id = 'io-priority'; Name = 'High disk priority'; Level = 88; Risk = 'Medium'; Exp = $true
        Desc = 'The game gets disk access before background work, which cuts loading hitches.'
        Detect = { param($g) $script:Ifeo[$g.ExeName]['IoPriority'] -eq 3 }
        Apply = { param($g) Set-RegValue ("HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\{0}\PerfOptions" -f $g.ExeName) 'IoPriority' 3 }
        Undo = { param($g) Remove-RegValue ("HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\{0}\PerfOptions" -f $g.ExeName) 'IoPriority' }
    }
    [pscustomobject]@{
        Id = 'mem-priority'; Name = 'Keep in memory'; Level = 92; Risk = 'Medium'; Exp = $true
        Desc = 'Windows is less likely to push the game out of RAM while you play.'
        Detect = { param($g) $script:Ifeo[$g.ExeName]['PagePriority'] -eq 5 }
        Apply = { param($g) Set-RegValue ("HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\{0}\PerfOptions" -f $g.ExeName) 'PagePriority' 5 }
        Undo = { param($g) Remove-RegValue ("HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\{0}\PerfOptions" -f $g.ExeName) 'PagePriority' }
    }
    [pscustomobject]@{
        Id = 'run-as-admin'; Name = 'Run as administrator'; Level = 100; Risk = 'Medium'; Exp = $true
        Desc = 'The game starts with full rights. Some anti-cheats and overlay tools stop working when you do this.'
        Detect = { param($g) "$($script:CompatFlags[$g.Exe])" -match 'RUNASADMIN' }
        Apply = { param($g) Set-AppCompatFlag -Exe $g.Exe -Flag 'RUNASADMIN' }
        Undo = { param($g) Remove-AppCompatFlag -Exe $g.Exe -Flag 'RUNASADMIN' }
    }
)

$script:DnsServers = @(
    [pscustomobject]@{ Name = 'Cloudflare'; Primary = '1.1.1.1'; Secondary = '1.0.0.1' }
    [pscustomobject]@{ Name = 'Google'; Primary = '8.8.8.8'; Secondary = '8.8.4.4' }
    [pscustomobject]@{ Name = 'Quad9'; Primary = '9.9.9.9'; Secondary = '149.112.112.112' }
    [pscustomobject]@{ Name = 'AdGuard'; Primary = '94.140.14.14'; Secondary = '94.140.15.15' }
)

# ---------------------------------------------------------------- design system
#
# WinUI-style Fluent surface: a NavigationView pane, flat content rows,
# Segoe UI Variable, and one blue accent. Dark and light themes use the
# same token names, so the rest of the app does not care which one is active.

$script:Tokens = @{
    Panel = @{
        bg0 = '#131518'; bg1 = '#1A1D21'; bg2 = '#23272C'; bg3 = '#2C3137'
        line = '#2C3137'; line2 = '#464D55'
        ink = '#ECEEF1'; ink2 = '#C3C8CE'; ink3 = '#9AA2AB'
        accent = '#6EA8FF'; accent2 = '#8FBCFF'; accentInk = '#0B1524'
        danger = '#F2A7A0'; ok = '#8CCB92'; warn = '#E3BC63'
    }
    Paper = @{
        bg0 = '#F4F6F8'; bg1 = '#FFFFFF'; bg2 = '#F0F2F5'; bg3 = '#E6E9EE'
        line = '#E0E4EA'; line2 = '#B9C0C9'
        ink = '#17191C'; ink2 = '#3D434A'; ink3 = '#5F6873'
        accent = '#1E5FCC'; accent2 = '#2E70DE'; accentInk = '#FFFFFF'
        danger = '#B3261E'; ok = '#1B6E2E'; warn = '#7A5200'
    }
}

$script:FDisplay = 'Segoe UI Variable Display, Segoe UI'
$script:FBody = 'Segoe UI Variable Text, Segoe UI'
$script:FMono = 'Cascadia Mono, Consolas, Courier New'

$script:SettingsPath = Join-Path $script:Root 'settings.json'
$script:Settings = @{}
try {
    if (Test-Path -LiteralPath $script:SettingsPath) {
        $script:Settings = Get-Content -LiteralPath $script:SettingsPath -Raw -ErrorAction Stop | ConvertFrom-Json
    }
} catch { $script:Settings = @{} }

function Get-Setting {
    param([string]$Name, $Default = $null)
    if ($script:Settings -and ($script:Settings.PSObject.Properties.Name -contains $Name)) {
        $v = $script:Settings.$Name
        if ($null -ne $v -and "$v" -ne '') { return $v }
    }
    return $Default
}

# Keep the saved ticks in memory: the first tab switch saves settings again,
# before the game scan has rebuilt the per-game rows.
$script:SavedTickIds = @(Get-Setting 'Checked' @())

# Values saved before the app changes them, so they can be put back.
# A registry key or a service is stored once: the oldest value wins, the way
# the macOS and Linux tools keep their first backup.
$script:BackupPath = Join-Path $script:Root 'backup.json'
$script:Backup = [ordered]@{}
$script:Recording = $false

function Get-BackupKey {
    param([string]$Kind, [string]$Path, [string]$Name)
    return ($Kind + '|' + $Path + '|' + $Name).ToLowerInvariant()
}

function Add-BackupReg {
    param([string]$Path, [string]$Name)
    if (-not $script:Recording) { return }
    $key = Get-BackupKey 'reg' $Path $Name
    if ($script:Backup.Contains($key)) { return }
    $existed = $false
    $value = $null
    $kind = 'DWord'
    try {
        $k = Get-Item -LiteralPath $Path -ErrorAction Stop
        if (@($k.GetValueNames()) -contains $Name) {
            $existed = $true
            $kind = "$($k.GetValueKind($Name))"
            $value = $k.GetValue($Name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        }
    } catch { }
    $script:Backup[$key] = [pscustomobject]@{ Type = 'reg'; Path = $Path; Name = $Name; Existed = $existed; Kind = $kind; Value = $value }
}

function Add-BackupService {
    param([string]$Name)
    if (-not $script:Recording) { return }
    $key = Get-BackupKey 'svc' '' $Name
    if ($script:Backup.Contains($key)) { return }
    try {
        $s = Get-Service -Name $Name -ErrorAction Stop
        $delayed = 0
        try { $delayed = [int](Get-RegValue "HKLM:\SYSTEM\CurrentControlSet\Services\$Name" 'DelayedAutostart') } catch { }
        $script:Backup[$key] = [pscustomobject]@{ Type = 'svc'; Name = $Name; StartType = "$($s.StartType)"; Status = "$($s.Status)"; Delayed = $delayed }
    } catch { }
}

function Restore-BackupEntry {
    param($e)
    if ($e.Type -eq 'reg') {
        if ($e.Existed) {
            $kind = if ($e.Kind) { "$($e.Kind)" } else { 'DWord' }
            $val = $e.Value
            switch ($kind) {
                'Binary' { $val = [byte[]]@($val) }
                'MultiString' { $val = [string[]]@($val) }
                'DWord' { $val = [int]$val }
                'QWord' { $val = [long]$val }
            }
            Set-RegValue -Path $e.Path -Name $e.Name -Value $val -Kind $kind
        } else {
            Remove-RegValue -Path $e.Path -Name $e.Name
        }
        Write-Log "PUTBACK  $($e.Path) | $($e.Name)"
    } elseif ($e.Type -eq 'svc') {
        if ($e.StartType -and $e.StartType -ne 'Unknown') {
            Set-Service -Name $e.Name -StartupType $e.StartType -ErrorAction Stop | Out-Null
        }
        if ($e.Status -eq 'Running') { Start-Service -Name $e.Name -ErrorAction SilentlyContinue }
        if ($null -ne $e.Delayed) {
            $svcKey = "HKLM:\SYSTEM\CurrentControlSet\Services\$($e.Name)"
            if ([int]$e.Delayed -eq 1) { Set-RegValue -Path $svcKey -Name 'DelayedAutostart' -Value 1 }
            else { Remove-RegValue -Path $svcKey -Name 'DelayedAutostart' }
        }
        Write-Log "PUTBACK  service $($e.Name) -> $($e.StartType), $($e.Status)"
    }
    return $true
}

function Save-Backup {
    try {
        $items = @($script:Backup.Values)
        if ($items.Count -eq 0) {
            if (Test-Path -LiteralPath $script:BackupPath) { Remove-Item -LiteralPath $script:BackupPath -Force -ErrorAction SilentlyContinue }
            return
        }
        ([pscustomobject]@{ Items = $items } | ConvertTo-Json -Depth 5 -Compress) | Set-Content -LiteralPath $script:BackupPath -Encoding UTF8 -ErrorAction Stop
    } catch { Write-Log ('Could not save the value backup: ' + $_.Exception.Message) 'warn' }
}

function Import-Backup {
    $script:Backup = [ordered]@{}
    try {
        if (-not (Test-Path -LiteralPath $script:BackupPath)) { return }
        $raw = Get-Content -LiteralPath $script:BackupPath -Raw -ErrorAction Stop
        if (-not $raw) { return }
        $data = $raw | ConvertFrom-Json
        $list = if ($data -and $data.PSObject.Properties.Name -contains 'Items') { @($data.Items) } else { @($data) }
        foreach ($e in $list) {
            if (-not $e -or -not $e.Type) { continue }
            if ($e.Type -eq 'reg') { $key = Get-BackupKey 'reg' $e.Path $e.Name }
            elseif ($e.Type -eq 'svc') { $key = Get-BackupKey 'svc' '' $e.Name }
            else { continue }
            $script:Backup[$key] = $e
        }
    } catch { $script:Backup = [ordered]@{} }
}

Import-Backup

# Every change the person runs is kept in applied.json next to settings.json.
# The app creates it on the first open and reads it on every run. A one-time
# action that already ran shows a green Done tag and a Run again button, so
# you can see what you have already done on this PC.
$script:AppliedPath = Join-Path $script:Root 'applied.json'
$script:AppliedLog = [ordered]@{}

function Save-AppliedLog {
    try {
        $items = @($script:AppliedLog.Values)
        ([pscustomobject]@{ Items = $items } | ConvertTo-Json -Depth 5) | Set-Content -LiteralPath $script:AppliedPath -Encoding UTF8 -ErrorAction Stop
    } catch { Write-Log ('Could not save the run history: ' + $_.Exception.Message) 'warn' }
}

function Import-AppliedLog {
    $script:AppliedLog = [ordered]@{}
    try {
        if (Test-Path -LiteralPath $script:AppliedPath) {
            $raw = Get-Content -LiteralPath $script:AppliedPath -Raw -ErrorAction Stop
            if ($raw) {
                $data = $raw | ConvertFrom-Json
                $list = if ($data -and $data.PSObject.Properties.Name -contains 'Items') { @($data.Items) } else { @($data) }
                foreach ($e in $list) {
                    if (-not $e -or -not $e.Id) { continue }
                    $script:AppliedLog[[string]$e.Id] = $e
                }
            }
        }
    } catch { $script:AppliedLog = [ordered]@{} }
    if (-not (Test-Path -LiteralPath $script:AppliedPath)) { Save-AppliedLog }
}

function Add-AppliedLog {
    param($Tweak)
    if (-not $Tweak -or -not $Tweak.Id) { return }
    $now = (Get-Date).ToString('yyyy-MM-dd HH:mm')
    $old = $null
    if ($script:AppliedLog.Contains($Tweak.Id)) { $old = $script:AppliedLog[$Tweak.Id] }
    $script:AppliedLog[$Tweak.Id] = [pscustomobject]@{
        Id = $Tweak.Id
        Name = $Tweak.Name
        First = if ($old -and $old.First) { [string]$old.First } else { $now }
        Last = $now
        Times = if ($old) { [int]$old.Times + 1 } else { 1 }
        Done = $true
    }
    Save-AppliedLog
}

function Set-AppliedUndone {
    param([string]$Id)
    if (-not $Id -or -not $script:AppliedLog.Contains($Id)) { return }
    $old = $script:AppliedLog[$Id]
    $script:AppliedLog[$Id] = [pscustomobject]@{
        Id = $old.Id
        Name = $old.Name
        First = [string]$old.First
        Last = [string]$old.Last
        Times = [int]$old.Times
        Done = $false
    }
    Save-AppliedLog
}

Import-AppliedLog

function Save-Settings {
    if ($ApplyTest) { return }
    try {
        $tickedIds = @($script:Active | Where-Object { -not $_.OneShot -and $script:State[$_.Id] -and -not $script:Applied[$_.Id] } | ForEach-Object { $_.Id })
        foreach ($savedId in @($script:SavedTickIds)) {
            if ($savedId -like 'game|*' -and $tickedIds -notcontains $savedId) { $tickedIds += $savedId }
        }
        $data = [ordered]@{
            Theme = $script:Theme
            Tab = $script:Filter
            View = $script:StateFilter
            ReduceMotion = [bool]$script:ReduceMotion
            RestorePoint = [bool]$window -and [bool]$window.FindName('RestoreChk') -and [bool]$window.FindName('RestoreChk').IsChecked
            Checked = $tickedIds
        }
        if ($window -and $window.IsLoaded -and -not $script:Closing) {
            $r = $window.RestoreBounds
            if ($r.Width -gt 200 -and $r.Height -gt 200) {
                $data.Width = [int]$r.Width
                $data.Height = [int]$r.Height
                $data.Left = [int]$r.Left
                $data.Top = [int]$r.Top
                $data.Maximized = ($window.WindowState -eq 'Maximized')
            }
        } elseif ($script:Settings) {
            foreach ($k in 'Width', 'Height', 'Left', 'Top', 'Maximized') {
                if ($script:Settings.PSObject.Properties.Name -contains $k) { $data[$k] = $script:Settings.$k }
            }
        }
        ($data | ConvertTo-Json -Compress) | Set-Content -LiteralPath $script:SettingsPath -Encoding UTF8 -ErrorAction Stop
        $script:Settings = [pscustomobject]$data
    } catch { Write-Log ('Could not save settings: ' + $_.Exception.Message) 'warn' }
}

function Set-XamlPalette {
    param([string]$Xaml, [string]$Name)
    $pal = $script:Tokens[$Name]
    foreach ($k in $pal.Keys) {
        $Xaml = [regex]::Replace($Xaml, '(x:Key="' + $k + '"\s+Color=")#[0-9A-Fa-f]{6}"', ('${1}' + $pal[$k] + '"'))
    }
    return $Xaml
}

function Set-Theme {
    param([string]$Name)
    if (-not $script:Tokens.ContainsKey($Name)) { $Name = 'Panel' }
    if ($Name -eq $script:Theme) { return }
    if (-not $window -or -not $window.IsLoaded) { $script:Theme = $Name; Save-Settings; return }
    $label = if ($Name -eq 'Panel') { 'dark' } else { 'light' }
    $ok = Show-AppDialog -Title ("Switch to the {0} theme?" -f $label) -Body 'The app closes and opens again in a second so every color is redrawn. Selected changes and window position are kept.' -OkText 'Reopen now' -CancelText 'Keep this theme'
    if ($ok) {
        $script:Theme = $Name
        Save-Settings
        Update-Chrome
        try {
            $runFile = Get-RunFile
            if (-not $runFile) { throw 'The app text is not available.' }
            $relaunch = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', ('"{0}"' -f $runFile))
            if (-not $isAdmin) { $relaunch += '-NoElevate' }
            $relaunch += '-TakeOver'
            # The new window owns the temporary copy and removes it on close.
            if ($runFile -eq $script:TempRunFile) { $script:KeepTempFile = $true }
            Start-Process -FilePath 'powershell.exe' -ArgumentList $relaunch | Out-Null
            $window.Close()
        } catch {
            Show-Toast 'Could not reopen. Start the app again by hand.' 'danger'
        }
    }
}

function Br {
    param([string]$Key)
    $script:Br[$Key]
}

function New-AppIcon {
    try {
        $s = 64
        $dv = New-Object System.Windows.Media.DrawingVisual
        $dc = $dv.RenderOpen()
        $pal = $script:Tokens[$script:Theme]
        $amber = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString($pal['accent']))
        $graph = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString($pal['accentInk']))
        $dc.DrawRoundedRectangle($amber, $null, [System.Windows.Rect]::new(0, 0, $s, $s), 13, 13)
        $pen = New-Object System.Windows.Media.Pen $graph, 2.6
        foreach ($x in 12, 20, 28) { $dc.DrawLine($pen, [System.Windows.Point]::new($x, 46), [System.Windows.Point]::new($x, 53)) }
        $tf = New-Object System.Windows.Media.Typeface ($script:FDisplay, [System.Windows.FontStyles]::Normal, [System.Windows.FontWeights]::Bold, [System.Windows.FontStretches]::Normal)
        $ft = New-Object System.Windows.Media.FormattedText ('J', [Globalization.CultureInfo]::InvariantCulture, [Windows.FlowDirection]::LeftToRight, $tf, 38, $graph, 1.0)
        $dc.DrawText($ft, [System.Windows.Point]::new(13, -1))
        $dc.Close()
        $bmp = New-Object System.Windows.Media.Imaging.RenderTargetBitmap ($s, $s, 96, 96, [Windows.Media.PixelFormats]::Pbgra32)
        $bmp.Render($dv)
        $bmp.Freeze()
        return $bmp
    } catch { return $null }
}

function Set-DarkTitleBar {
    try {
        if (-not ('JordansWin' -as [type])) {
            Add-Type @'
using System;
using System.Runtime.InteropServices;
public class JordansWin {
    [DllImport("dwmapi.dll", EntryPoint = "DwmSetWindowAttribute")]
    public static extern int SetInt(IntPtr hwnd, int attr, ref int value, int size);
    [DllImport("dwmapi.dll", EntryPoint = "DwmSetWindowAttribute")]
    public static extern int SetUint(IntPtr hwnd, int attr, ref uint value, int size);
}
'@
        }
        $h = (New-Object System.Windows.Interop.WindowInteropHelper $window).Handle
        if ($h -eq [IntPtr]::Zero) { return }
        $dark = if ($script:Theme -eq 'Panel') { 1 } else { 0 }
        $v = [int]$dark
        [void][JordansWin]::SetInt($h, 20, [ref]$v, 4)
        $pal = $script:Tokens[$script:Theme]
        $bg = $pal['bg0'].TrimStart('#')
        $rr = [Convert]::ToUInt32($bg.Substring(0, 2), 16)
        $gg = [Convert]::ToUInt32($bg.Substring(2, 2), 16)
        $bb = [Convert]::ToUInt32($bg.Substring(4, 2), 16)
        $colorref = [uint32]($rr -bor ($gg -shl 8) -bor ($bb -shl 16))
        [void][JordansWin]::SetUint($h, 35, [ref]$colorref, 4)
        $ink = $pal['ink'].TrimStart('#')
        $tr = [Convert]::ToUInt32($ink.Substring(0, 2), 16)
        $tg = [Convert]::ToUInt32($ink.Substring(2, 2), 16)
        $tb = [Convert]::ToUInt32($ink.Substring(4, 2), 16)
        $textref = [uint32]($tr -bor ($tg -shl 8) -bor ($tb -shl 16))
        [void][JordansWin]::SetUint($h, 36, [ref]$textref, 4)
    } catch { }
}

# ---------------------------------------------------------------- XAML

$script:Xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        x:Name="Root" Title="Jordan's PC Optimizer" Height="880" Width="1320"
        MinHeight="640" MinWidth="1000" WindowStartupLocation="CenterScreen"
        Background="{DynamicResource bg0}" Foreground="{DynamicResource ink}"
        FontFamily="Segoe UI Variable Text, Segoe UI" FontSize="14" UseLayoutRounding="True"
        TextOptions.TextFormattingMode="Display">
  <Window.Resources>
    <SolidColorBrush x:Key="bg0" Color="#1C1A17"/>
    <SolidColorBrush x:Key="bg1" Color="#24211D"/>
    <SolidColorBrush x:Key="bg2" Color="#2C2823"/>
    <SolidColorBrush x:Key="bg3" Color="#35302A"/>
    <SolidColorBrush x:Key="line" Color="#3A352E"/>
    <SolidColorBrush x:Key="line2" Color="#5C554A"/>
    <SolidColorBrush x:Key="ink" Color="#F1EBE0"/>
    <SolidColorBrush x:Key="ink2" Color="#D0C8B9"/>
    <SolidColorBrush x:Key="ink3" Color="#A19889"/>
    <SolidColorBrush x:Key="accent" Color="#E8AC4E"/>
    <SolidColorBrush x:Key="accent2" Color="#F4C268"/>
    <SolidColorBrush x:Key="accentInk" Color="#1C1408"/>
    <SolidColorBrush x:Key="danger" Color="#F09A8C"/>
    <SolidColorBrush x:Key="ok" Color="#9BCB86"/>
    <SolidColorBrush x:Key="warn" Color="#E2C06A"/>

    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="{DynamicResource bg1}"/>
      <Setter Property="BorderBrush" Value="{DynamicResource line}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="CornerRadius" Value="6"/>
      <Setter Property="Padding" Value="16,14"/>
    </Style>

    <Style x:Key="GroupLabel" TargetType="TextBlock">
      <Setter Property="FontSize" Value="10.5"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Foreground" Value="{DynamicResource ink3}"/>
      <Setter Property="Margin" Value="10,16,0,6"/>
    </Style>

    <Style x:Key="Flat" TargetType="Button">
      <Setter Property="Foreground" Value="{DynamicResource ink2}"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="BorderBrush" Value="{DynamicResource line2}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="12,6"/>
      <Setter Property="MinHeight" Value="32"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="HorizontalContentAlignment" Value="Center"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="b" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="4" Padding="{TemplateBinding Padding}" SnapsToDevicePixels="True">
              <ContentPresenter HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}" VerticalAlignment="Center" RecognizesAccessKey="False"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="b" Property="Background" Value="{DynamicResource bg2}"/>
                <Setter Property="Foreground" Value="{DynamicResource ink}"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="b" Property="Background" Value="{DynamicResource bg3}"/>
              </Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True">
                <Setter TargetName="b" Property="BorderBrush" Value="{DynamicResource accent}"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="b" Property="Opacity" Value="0.4"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="Chip" TargetType="Button" BasedOn="{StaticResource Flat}">
      <Setter Property="Height" Value="28"/>
      <Setter Property="MinHeight" Value="28"/>
      <Setter Property="Padding" Value="11,2"/>
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="FontWeight" Value="Normal"/>
      <Setter Property="Margin" Value="0,0,6,0"/>
      <Setter Property="Foreground" Value="{DynamicResource ink3}"/>
      <Setter Property="BorderThickness" Value="0"/>
    </Style>

    <Style x:Key="MenuButton" TargetType="Button" BasedOn="{StaticResource Flat}">
      <Setter Property="Height" Value="32"/>
      <Setter Property="MinHeight" Value="32"/>
      <Setter Property="Padding" Value="10,4"/>
      <Setter Property="FontSize" Value="12.5"/>
      <Setter Property="FontWeight" Value="Normal"/>
      <Setter Property="Margin" Value="0,0,0,1"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="HorizontalContentAlignment" Value="Left"/>
    </Style>

    <Style x:Key="Primary" TargetType="Button">
      <Setter Property="Foreground" Value="{DynamicResource accentInk}"/>
      <Setter Property="Background" Value="{DynamicResource accent}"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Padding" Value="14,7"/>
      <Setter Property="MinHeight" Value="34"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="b" Background="{TemplateBinding Background}" BorderThickness="0" CornerRadius="4" Padding="{TemplateBinding Padding}" SnapsToDevicePixels="True">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center" RecognizesAccessKey="False"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="b" Property="Background" Value="{DynamicResource accent2}"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="b" Property="Opacity" Value="0.8"/>
              </Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True">
                <Setter TargetName="b" Property="BorderBrush" Value="{DynamicResource ink}"/>
                <Setter TargetName="b" Property="BorderThickness" Value="2"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="b" Property="Opacity" Value="0.35"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="Nav" TargetType="Button">
      <Setter Property="Foreground" Value="{DynamicResource ink2}"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="BorderBrush" Value="Transparent"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Padding" Value="0"/>
      <Setter Property="Margin" Value="0,1,0,1"/>
      <Setter Property="Height" Value="32"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="HorizontalContentAlignment" Value="Stretch"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="b" Background="{TemplateBinding Background}" CornerRadius="4" SnapsToDevicePixels="True">
              <Grid>
                <Rectangle x:Name="ind" Width="2" Height="16" RadiusX="1" RadiusY="1" Fill="{TemplateBinding BorderBrush}" HorizontalAlignment="Left" VerticalAlignment="Center" Margin="3,0,0,0"/>
                <ContentPresenter Margin="12,0,8,0" HorizontalAlignment="Stretch" VerticalAlignment="Center"/>
              </Grid>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="b" Property="Background" Value="{DynamicResource bg2}"/>
                <Setter Property="Foreground" Value="{DynamicResource ink}"/>
              </Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True">
                <Setter TargetName="b" Property="Background" Value="{DynamicResource bg2}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="Search" TargetType="TextBox">
      <Setter Property="Background" Value="{DynamicResource bg0}"/>
      <Setter Property="Foreground" Value="{DynamicResource ink}"/>
      <Setter Property="BorderBrush" Value="{DynamicResource line}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="32,0,8,0"/>
      <Setter Property="MinHeight" Value="34"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="VerticalContentAlignment" Value="Center"/>
      <Setter Property="CaretBrush" Value="{DynamicResource accent}"/>
      <Setter Property="SelectionBrush" Value="{DynamicResource accent}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TextBox">
            <Border x:Name="b" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="4">
              <Grid>
                <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="Center"/>
                <Border x:Name="focus" Height="2" Background="{DynamicResource accent}" VerticalAlignment="Bottom" CornerRadius="1" Visibility="Collapsed"/>
              </Grid>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsKeyboardFocused" Value="True">
                <Setter TargetName="b" Property="BorderBrush" Value="{DynamicResource line2}"/>
                <Setter TargetName="focus" Property="Visibility" Value="Visible"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="LevelSlider" TargetType="Slider">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Slider">
            <Grid Height="24" Background="Transparent">
              <Border Height="4" CornerRadius="2" Background="{DynamicResource bg3}" VerticalAlignment="Center"/>
              <Track x:Name="PART_Track">
                <Track.DecreaseRepeatButton>
                  <RepeatButton Command="Slider.DecreaseLarge" Focusable="False" Opacity="0" Background="Transparent" BorderThickness="0"/>
                </Track.DecreaseRepeatButton>
                <Track.IncreaseRepeatButton>
                  <RepeatButton Command="Slider.IncreaseLarge" Focusable="False" Opacity="0" Background="Transparent" BorderThickness="0"/>
                </Track.IncreaseRepeatButton>
                <Track.Thumb>
                  <Thumb Width="20" Height="20" Cursor="Hand">
                    <Thumb.Template>
                      <ControlTemplate TargetType="Thumb">
                        <Grid Width="20" Height="20">
                          <Ellipse Fill="{DynamicResource accent}" Stroke="{DynamicResource bg1}" StrokeThickness="2"/>
                          <Ellipse Width="6" Height="6" Fill="{DynamicResource accentInk}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Grid>
                      </ControlTemplate>
                    </Thumb.Template>
                  </Thumb>
                </Track.Thumb>
              </Track>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="TweakCheck" TargetType="CheckBox">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="CheckBox">
            <Grid Width="24" Height="24" Background="Transparent">
              <Border x:Name="Ring" Width="24" Height="24" CornerRadius="4" BorderThickness="2" BorderBrush="Transparent"/>
              <Border x:Name="Box" Width="20" Height="20" CornerRadius="4" BorderThickness="1.5" BorderBrush="{DynamicResource ink3}" Background="{DynamicResource bg0}"/>
              <Path x:Name="Tick" Data="M 2 6 L 5 9 L 11 2" Stroke="{DynamicResource accentInk}" StrokeThickness="2"
                    StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round" Width="12" Height="11"
                    HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="Box" Property="Background" Value="{DynamicResource accent}"/>
                <Setter TargetName="Box" Property="BorderBrush" Value="{DynamicResource accent}"/>
                <Setter TargetName="Tick" Property="Visibility" Value="Visible"/>
              </Trigger>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Box" Property="BorderBrush" Value="{DynamicResource accent}"/>
              </Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True">
                <Setter TargetName="Ring" Property="BorderBrush" Value="{DynamicResource accent}"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter Property="Opacity" Value="0.62"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="CheckRow" TargetType="CheckBox">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Foreground" Value="{DynamicResource ink2}"/>
      <Setter Property="FontSize" Value="12.5"/>
      <Setter Property="Margin" Value="0,0,16,8"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="CheckBox">
            <Grid Background="Transparent">
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="20"/>
                <ColumnDefinition Width="Auto"/>
              </Grid.ColumnDefinitions>
              <Border x:Name="Box" Width="18" Height="18" CornerRadius="4" BorderThickness="1.5" BorderBrush="{DynamicResource ink3}" Background="{DynamicResource bg0}" VerticalAlignment="Center"/>
              <Path x:Name="Tick" Grid.Column="0" Data="M 1 4 L 3.5 6.5 L 8.5 1" Stroke="{DynamicResource accentInk}" StrokeThickness="1.8"
                    StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round" Width="11" Height="9"
                    HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
              <ContentPresenter Grid.Column="1" Margin="9,0,0,0" VerticalAlignment="Center"/>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="Box" Property="Background" Value="{DynamicResource accent}"/>
                <Setter TargetName="Box" Property="BorderBrush" Value="{DynamicResource accent}"/>
                <Setter TargetName="Tick" Property="Visibility" Value="Visible"/>
                <Setter Property="Foreground" Value="{DynamicResource ink}"/>
              </Trigger>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Box" Property="BorderBrush" Value="{DynamicResource accent}"/>
              </Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True">
                <Setter TargetName="Box" Property="BorderBrush" Value="{DynamicResource ink}"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter Property="Opacity" Value="0.62"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="CheckBox" BasedOn="{StaticResource CheckRow}"/>

    <Style x:Key="Bar" TargetType="ProgressBar">
      <Setter Property="Foreground" Value="{DynamicResource accent}"/>
      <Setter Property="Background" Value="{DynamicResource bg3}"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ProgressBar">
            <Border Background="{TemplateBinding Background}" CornerRadius="1" ClipToBounds="True">
              <Grid>
                <Border x:Name="PART_Track" Background="Transparent"/>
                <Border x:Name="PART_Indicator" Background="{TemplateBinding Foreground}" HorizontalAlignment="Left" CornerRadius="1"/>
              </Grid>
            </Border>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="ToolTip">
      <Setter Property="Background" Value="{DynamicResource bg2}"/>
      <Setter Property="Foreground" Value="{DynamicResource ink}"/>
      <Setter Property="BorderBrush" Value="{DynamicResource line}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="10,6"/>
      <Setter Property="FontSize" Value="12.5"/>
      <Setter Property="MaxWidth" Value="380"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ToolTip">
            <Border Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="4" Padding="{TemplateBinding Padding}">
              <ContentPresenter/>
            </Border>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="ScrollBar">
      <Setter Property="Width" Value="8"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" IsDirectionReversed="True" Maximum="{TemplateBinding Maximum}" Minimum="{TemplateBinding Minimum}" Value="{TemplateBinding Value}" ViewportSize="{TemplateBinding ViewportSize}">
                <Track.DecreaseRepeatButton>
                  <RepeatButton Command="ScrollBar.PageUpCommand" Opacity="0" Focusable="False" Background="Transparent" BorderThickness="0"/>
                </Track.DecreaseRepeatButton>
                <Track.Thumb>
                  <Thumb>
                    <Thumb.Template>
                      <ControlTemplate TargetType="Thumb">
                        <Border x:Name="t" Background="{DynamicResource line2}" CornerRadius="4" Margin="2,0"/>
                        <ControlTemplate.Triggers>
                          <Trigger Property="IsMouseOver" Value="True">
                            <Setter TargetName="t" Property="Background" Value="{DynamicResource ink3}"/>
                          </Trigger>
                        </ControlTemplate.Triggers>
                      </ControlTemplate>
                    </Thumb.Template>
                  </Thumb>
                </Track.Thumb>
                <Track.IncreaseRepeatButton>
                  <RepeatButton Command="ScrollBar.PageDownCommand" Opacity="0" Focusable="False" Background="Transparent" BorderThickness="0"/>
                </Track.IncreaseRepeatButton>
              </Track>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>

  <Grid>
    <Grid.RowDefinitions>
      <RowDefinition Height="*"/>
      <RowDefinition Height="36"/>
    </Grid.RowDefinitions>

    <Grid Grid.Row="0">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="264"/>
        <ColumnDefinition Width="*"/>
      </Grid.ColumnDefinitions>

      <Border Grid.Column="0" Background="{DynamicResource bg1}" BorderBrush="{DynamicResource line}" BorderThickness="0,0,1,0">
        <ScrollViewer VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
          <StackPanel x:Name="NavPanel" Margin="12,18,12,14">
            <TextBlock Text="CHANGES" Style="{StaticResource GroupLabel}"/>
            <Button x:Name="NavAll" Tag="All" Style="{StaticResource Nav}"/>
            <Button x:Name="NavSystem" Tag="System" Style="{StaticResource Nav}"/>
            <Button x:Name="NavPrivacy" Tag="Privacy" Style="{StaticResource Nav}"/>
            <Button x:Name="NavDebloat" Tag="Debloat" Style="{StaticResource Nav}"/>
            <Button x:Name="NavTuning" Tag="Tuning" Style="{StaticResource Nav}"/>
            <Button x:Name="NavNetwork" Tag="Network" Style="{StaticResource Nav}"/>
            <Button x:Name="NavVisual" Tag="Visual" Style="{StaticResource Nav}"/>
            <Button x:Name="NavRegistry" Tag="Registry" Style="{StaticResource Nav}"/>
            <Button x:Name="NavMaintenance" Tag="Maintenance" Style="{StaticResource Nav}"/>
            <TextBlock Text="APPS AND GAMES" Style="{StaticResource GroupLabel}"/>
            <Button x:Name="NavApps" Tag="Apps" Style="{StaticResource Nav}"/>
            <Button x:Name="NavGames" Tag="Games" Style="{StaticResource Nav}"/>
            <TextBlock Text="TOOLS" Style="{StaticResource GroupLabel}"/>
            <Button x:Name="NavPing" Tag="Ping" Style="{StaticResource Nav}"/>
          </StackPanel>
        </ScrollViewer>
      </Border>

      <Grid Grid.Column="1">
        <Grid.RowDefinitions>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="*"/>
          <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <StackPanel Grid.Row="0" Margin="28,22,28,0">
          <TextBlock x:Name="PageTitle" Text="All changes" FontFamily="Segoe UI Variable Display, Segoe UI" FontSize="26" FontWeight="SemiBold" Foreground="{DynamicResource ink}" TextTrimming="CharacterEllipsis"/>
          <TextBlock x:Name="PageSub" Text="Loading this PC..." FontSize="13" Foreground="{DynamicResource ink3}" Margin="0,3,0,0" TextWrapping="Wrap"/>
        </StackPanel>

        <Grid x:Name="SearchRow" Grid.Row="1" Margin="28,14,28,0">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="340"/>
            <ColumnDefinition Width="*"/>
          </Grid.ColumnDefinitions>
          <Grid Width="340" HorizontalAlignment="Left">
            <TextBox x:Name="SearchBox" Style="{StaticResource Search}" Height="34" AutomationProperties.Name="Search changes" ToolTip="Filter changes by name or description. Shortcut: Ctrl+K."/>
            <TextBlock Text="&#xE721;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontSize="14" Foreground="{DynamicResource ink3}" Margin="12,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
            <TextBlock x:Name="SearchHint" Text="Search changes" IsHitTestVisible="False" Margin="34,0" VerticalAlignment="Center" Foreground="{DynamicResource ink3}" FontSize="13"/>
            <TextBlock Text="Ctrl K" FontFamily="Cascadia Mono, Consolas" FontSize="10.5" Foreground="{DynamicResource ink3}" HorizontalAlignment="Right" Margin="0,0,10,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
          </Grid>
          <StackPanel x:Name="ChipBar" Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center" Margin="16,0,0,0">
            <Button x:Name="ChipAll" Content="All" Style="{StaticResource Chip}" ToolTip="Show every change"/>
            <Button x:Name="ChipActive" Content="Active" Style="{StaticResource Chip}" ToolTip="Show the changes that are on now"/>
            <Button x:Name="ChipTicked" Content="Selected" Style="{StaticResource Chip}" ToolTip="Show the changes you selected but did not apply"/>
            <Button x:Name="ChipOff" Content="Off" Style="{StaticResource Chip}" ToolTip="Show the changes that are off and not selected"/>
          </StackPanel>
        </Grid>

        <Grid x:Name="ActionBar" Grid.Row="2" Margin="28,12,28,8">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <StackPanel Grid.Column="1" Orientation="Horizontal" HorizontalAlignment="Right">
            <Button x:Name="BtnClear" Content="Clear selection" Style="{StaticResource Flat}" Margin="0,0,6,0" IsEnabled="False" ToolTip="Clears every selection. Applied changes stay on until you restore the Windows defaults."/>
            <Button x:Name="BtnSafe" Content="Select safe" Style="{StaticResource Flat}" Margin="0,0,6,0" ToolTip="Selects every change that is not marked experimental. Game options stay off."/>
            <CheckBox x:Name="RestoreChk" Content="Restore point" IsChecked="True" Style="{StaticResource CheckRow}" FontSize="12.5" Margin="10,0,12,0" VerticalAlignment="Center" ToolTip="Windows saves a rollback point before the batch runs. It takes about 10 seconds and is skipped if System Protection is off or a point was made in the last 24 hours."/>
            <Button x:Name="BtnMore" Content="More" Style="{StaticResource Flat}" Margin="0,0,8,0" ToolTip="Rescan, restore Windows defaults, theme, log and About"/>
            <Button x:Name="BtnApply" Content="Apply 0 changes" Style="{StaticResource Primary}" IsEnabled="False" ToolTip="Applies the selected changes. Shortcut: Ctrl+Enter"/>
          </StackPanel>
        </Grid>

        <Border Grid.Row="3" BorderBrush="{DynamicResource line}" BorderThickness="0,1,0,0" Padding="28,10,18,8">
          <ScrollViewer x:Name="Scroll" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
            <StackPanel x:Name="ListPanel" MaxWidth="1080" HorizontalAlignment="Left"/>
          </ScrollViewer>
        </Border>

        <Border x:Name="LogDrawer" Grid.Row="4" Height="0" Visibility="Collapsed" Background="{DynamicResource bg1}" BorderBrush="{DynamicResource line}" BorderThickness="0,1,0,0" Padding="28,8,18,8">
          <Grid>
            <Grid.RowDefinitions>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="*"/>
            </Grid.RowDefinitions>
            <Grid Margin="0,0,0,4">
              <TextBlock Text="Activity" FontSize="12" FontWeight="SemiBold" Foreground="{DynamicResource ink2}" VerticalAlignment="Center"/>
              <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
                <Button x:Name="BtnCopyLog" Content="Copy" Style="{StaticResource Flat}" Padding="8,2" FontSize="11.5" MinHeight="24" BorderThickness="0" Margin="0,0,4,0" ToolTip="Copy the whole activity log"/>
                <Button x:Name="BtnOpenLog" Content="Open file" Style="{StaticResource Flat}" Padding="8,2" FontSize="11.5" MinHeight="24" BorderThickness="0" Margin="0,0,4,0" ToolTip="Open the text log in Notepad"/>
                <Button x:Name="BtnCloseLog" Content="Close" Style="{StaticResource Flat}" Padding="8,2" FontSize="11.5" MinHeight="24" BorderThickness="0" ToolTip="Hide the activity log"/>
              </StackPanel>
            </Grid>
            <TextBox Grid.Row="1" x:Name="LogBox" AutomationProperties.Name="Activity log" Background="Transparent" BorderThickness="0" Foreground="{DynamicResource ink3}"
                     FontFamily="Cascadia Mono, Consolas" FontSize="11.5" IsReadOnly="True" TextWrapping="Wrap" IsTabStop="False"
                     VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled"/>
          </Grid>
        </Border>
      </Grid>
    </Grid>

    <Border Grid.Row="1" Background="{DynamicResource bg1}" BorderBrush="{DynamicResource line}" BorderThickness="0,1,0,0" Padding="28,0,14,0">
      <Grid>
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="*"/>
          <ColumnDefinition Width="Auto"/>
        </Grid.ColumnDefinitions>
        <Grid VerticalAlignment="Center" Margin="0,0,16,0">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <TextBlock Grid.Column="0" x:Name="StatusText" Text="Ready." FontSize="12" Foreground="{DynamicResource ink2}" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
          <ProgressBar Grid.Column="1" x:Name="Bar" Style="{StaticResource Bar}" Width="80" Height="3" Minimum="0" Maximum="100" Value="0" VerticalAlignment="Center" Margin="12,0,0,0" Background="Transparent"/>
        </Grid>
        <StackPanel Grid.Column="1" Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="20,0,0,0">
          <TextBlock x:Name="EnvText" Text="" FontSize="11.5" Foreground="{DynamicResource ink3}" VerticalAlignment="Center" TextTrimming="CharacterEllipsis" MaxWidth="560"/>
          <Button x:Name="BtnLog" Content="Activity" Style="{StaticResource Flat}" Padding="8,1" FontSize="11.5" MinHeight="24" Height="24" BorderThickness="0" Margin="16,0,0,0" ToolTip="Show or hide the activity log"/>
        </StackPanel>
      </Grid>
    </Border>

    <Grid x:Name="Overlay" Grid.RowSpan="2" Background="#99000000" Visibility="Collapsed">
      <Border x:Name="DialogCard" Width="460" Background="{DynamicResource bg1}" BorderBrush="{DynamicResource line}" BorderThickness="1" CornerRadius="8" Padding="26,24" HorizontalAlignment="Center" VerticalAlignment="Center">
        <Border.Effect>
          <DropShadowEffect BlurRadius="32" ShadowDepth="8" Opacity="0.35" Color="#000000"/>
        </Border.Effect>
        <StackPanel>
          <TextBlock Text="JORDAN'S PC OPTIMIZER" FontSize="10.5" FontWeight="SemiBold" Foreground="{DynamicResource ink3}" Margin="0,0,0,8"/>
          <TextBlock x:Name="DialogTitle" Text="Confirm" FontFamily="Segoe UI Variable Display, Segoe UI" FontSize="20" FontWeight="SemiBold" Foreground="{DynamicResource ink}" TextWrapping="Wrap"/>
          <ScrollViewer MaxHeight="250" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" Margin="0,8,0,0">
            <TextBlock x:Name="DialogBody" Text="" FontSize="13.5" Foreground="{DynamicResource ink2}" TextWrapping="Wrap"/>
          </ScrollViewer>
          <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,22,0,0">
            <Button x:Name="DialogCancel" Content="Cancel" Style="{StaticResource Flat}" Margin="0,0,8,0"/>
            <Button x:Name="DialogOk" Content="Continue" Style="{StaticResource Primary}"/>
          </StackPanel>
        </StackPanel>
      </Border>
    </Grid>

    <Border x:Name="MoreMenu" Grid.RowSpan="2" Width="244" HorizontalAlignment="Right" VerticalAlignment="Top" Margin="0,210,28,0" Visibility="Collapsed" Background="{DynamicResource bg1}" BorderBrush="{DynamicResource line2}" BorderThickness="1" CornerRadius="6" Padding="6">
      <Border.Effect>
        <DropShadowEffect BlurRadius="18" ShadowDepth="4" Opacity="0.3" Color="#000000"/>
      </Border.Effect>
      <StackPanel>
        <Button x:Name="BtnScan" Content="Rescan this PC (F5)" Style="{StaticResource MenuButton}"/>
        <Button x:Name="BtnPutBack" Content="Put back my values" Style="{StaticResource MenuButton}" ToolTip="Returns the values saved before this app changed them"/>
        <Button x:Name="BtnUndo" Content="Restore Windows defaults" Style="{StaticResource MenuButton}" ToolTip="Puts the Windows defaults back for the changes marked Active"/>
        <Button x:Name="BtnThemeToggle" Content="Switch to light theme" Style="{StaticResource MenuButton}"/>
        <Border Height="1" Background="{DynamicResource line}" Margin="6,5,6,5"/>
        <Button x:Name="BtnOpenLogMenu" Content="Open log file" Style="{StaticResource MenuButton}"/>
        <Button x:Name="BtnAbout" Content="About" Style="{StaticResource MenuButton}"/>
      </StackPanel>
    </Border>

    <Border x:Name="ToastBar" Grid.RowSpan="2" VerticalAlignment="Bottom" HorizontalAlignment="Right" Margin="0,0,20,52" Background="{DynamicResource bg2}" BorderBrush="{DynamicResource line}" BorderThickness="1" CornerRadius="8" Padding="14,10" Visibility="Collapsed">
      <Border.Effect>
        <DropShadowEffect BlurRadius="20" ShadowDepth="4" Opacity="0.3" Color="#000000"/>
      </Border.Effect>
      <StackPanel Orientation="Horizontal">
        <Ellipse x:Name="ToastDot" Width="8" Height="8" Fill="{DynamicResource ok}" VerticalAlignment="Center" Margin="0,0,10,0"/>
        <TextBlock x:Name="ToastText" Text="" FontSize="12.5" Foreground="{DynamicResource ink}" VerticalAlignment="Center" MaxWidth="420" TextWrapping="Wrap"/>
      </StackPanel>
    </Border>
  </Grid>
</Window>
'@

# ---------------------------------------------------------------- self test

function Invoke-SelfTest {
    $fail = 0
    $ids = @{}
    foreach ($t in $script:Tweaks) {
        foreach ($field in 'Id', 'Name', 'Cat', 'Desc', 'Risk') {
            if (-not $t.$field) { Write-Host "FAIL: $($t.Id) is missing '$field'" -ForegroundColor Red; $fail++ }
        }
        if ($ids.ContainsKey($t.Id)) { Write-Host "FAIL: duplicate id '$($t.Id)'" -ForegroundColor Red; $fail++ }
        $ids[$t.Id] = $true
        if ($t.Cat -notin @('System', 'Privacy', 'Debloat', 'Network', 'Ping', 'Visual', 'Registry', 'Maintenance', 'Games')) { Write-Host "FAIL: $($t.Id) has bad category '$($t.Cat)'" -ForegroundColor Red; $fail++ }
        if ($t.Cat -eq 'Games') { Write-Host "FAIL: game entries must not live in the base tweak list" -ForegroundColor Red; $fail++ }
        if ($t.Risk -notin @('Low', 'Medium', 'High')) { Write-Host "FAIL: $($t.Id) has bad risk '$($t.Risk)'" -ForegroundColor Red; $fail++ }
        if (-not $t.Apply) { Write-Host "FAIL: $($t.Id) has no Apply block" -ForegroundColor Red; $fail++ }
        if (-not $t.OneShot) {
            if (-not $t.Detect) { Write-Host "FAIL: $($t.Id) has no Detect block" -ForegroundColor Red; $fail++ }
            if (-not $t.Undo) { Write-Host "FAIL: $($t.Id) has no Undo block" -ForegroundColor Red; $fail++ }
        }
    }
    foreach ($g in @($script:Tweaks | Where-Object { $_.Cat -eq 'Debloat' } | ForEach-Object { $_.Group } | Sort-Object -Unique)) {
        if ($script:DebloatGroupOrder -notcontains $g) { Write-Host "FAIL: Debloat group '$g' has no display rank" -ForegroundColor Red; $fail++ }
    }
    $gids = @{}
    foreach ($o in $script:GameOptions) {
        if (-not $o.Id -or -not $o.Name) { Write-Host 'FAIL: a game option has no id or name' -ForegroundColor Red; $fail++ }
        if ($gids.ContainsKey($o.Id)) { Write-Host "FAIL: duplicate game option '$($o.Id)'" -ForegroundColor Red; $fail++ }
        $gids[$o.Id] = $true
        foreach ($f in 'Detect', 'Apply', 'Undo') {
            if (-not $o.$f) { Write-Host "FAIL: game option $($o.Id) has no $f block" -ForegroundColor Red; $fail++ }
        }
        if ($o.Level -lt 1 -or $o.Level -gt 100) { Write-Host "FAIL: game option $($o.Id) has no useful Level" -ForegroundColor Red; $fail++ }
    }
    Write-Host ('Game options: {0}' -f $script:GameOptions.Count)
    try {
        $w = [Windows.Markup.XamlReader]::Parse($script:Xaml)
        foreach ($n in 'ListPanel', 'LogBox', 'StatusText', 'Bar', 'BtnApply', 'BtnUndo', 'BtnSafe', 'BtnClear', 'BtnScan', 'BtnMore', 'BtnAbout', 'BtnThemeToggle', 'BtnOpenLog', 'BtnOpenLogMenu', 'BtnCopyLog', 'BtnCloseLog', 'BtnLog', 'PageTitle', 'PageSub', 'EnvText', 'SearchRow', 'SearchBox', 'SearchHint', 'ChipBar', 'ChipAll', 'ChipActive', 'ChipTicked', 'ChipOff', 'NavAll', 'NavPing', 'NavGames', 'NavVisual', 'NavRegistry', 'NavMaintenance', 'NavDebloat', 'NavApps', 'NavTuning', 'ActionBar', 'RestoreChk', 'LogDrawer', 'MoreMenu', 'ToastBar', 'DialogOk', 'DialogCancel') {
            if (-not $w.FindName($n)) { Write-Host "FAIL: XAML element '$n' not found" -ForegroundColor Red; $fail++ }
        }
        $w.Close()
    } catch {
        Write-Host "FAIL: XAML did not parse: $($_.Exception.Message)" -ForegroundColor Red
        $fail++
    }
    # Check the app source, but leave out this test block so its own examples do not match.
    $pattern = '(?i)\b(?:irm|iwr|curl|wget|bitsadmin|certutil|Invoke-WebRequest|Invoke-RestMethod|Start-BitsTransfer|DownloadString|DownloadFile|WebClient|HttpClient|WebRequest|HttpWebRequest)\b'
    $src = Get-AppText
    $selfStart = $src.IndexOf('# ---------------------------------------------------------------- self test')
    $bootStart = $src.LastIndexOf('# ---------------------------------------------------------------- boot')
    if ($selfStart -lt 0 -or $bootStart -le $selfStart) {
        Write-Host 'FAIL: cannot find the markers for the download check' -ForegroundColor Red
        $fail++
    } else {
        $scan = $src.Substring(0, $selfStart) + $src.Substring($bootStart)
        $found = @([regex]::Matches($scan, $pattern) | ForEach-Object { $_.Value } | Sort-Object -Unique)
        if ($found.Count -gt 0) {
            Write-Host ("FAIL: download code found: {0}" -f ($found -join ', ')) -ForegroundColor Red
            $fail++
        } else {
            Write-Host 'Downloads: none in the app code.'
        }
    }
    # Prove the pattern catches the usual commands and leaves a plain word alone.
    $fixtures = @(
        @{ Text = 'irm https://example.com/x'; Want = $true }
        @{ Text = 'Invoke-WebRequest -Uri x'; Want = $true }
        @{ Text = 'curl.exe -o x https://example.com/x'; Want = $true }
        @{ Text = 'certutil -urlcache -f https://example.com/x x'; Want = $true }
        @{ Text = "New-Object Net.WebClient"; Want = $true }
        @{ Text = 'Write-Host "The download is done."'; Want = $false }
    )
    foreach ($f in $fixtures) {
        if ([bool]($f.Text -match $pattern) -ne $f.Want) {
            Write-Host ("FAIL: download pattern is wrong for: {0}" -f $f.Text) -ForegroundColor Red
            $fail++
        }
    }
    if ($script:InMemory) {
        # The one-line launch needs an exact temporary copy for the admin prompt.
        $copy = Get-RunFile
        if (-not $copy -or -not (Test-Path -LiteralPath $copy)) {
            Write-Host 'FAIL: the app could not write its launch copy for the admin prompt' -ForegroundColor Red
            $fail++
        } elseif ((Get-Content -LiteralPath $copy -Raw) -ne $script:AppText) {
            Write-Host 'FAIL: the launch copy does not match the running app text' -ForegroundColor Red
            $fail++
        } else {
            Remove-Item -LiteralPath $copy -Force -ErrorAction SilentlyContinue
            $again = Get-RunFile
            if (-not $again -or -not (Test-Path -LiteralPath $again) -or ((Get-Content -LiteralPath $again -Raw) -ne $script:AppText)) {
                Write-Host 'FAIL: the app did not rebuild a deleted launch copy' -ForegroundColor Red
                $fail++
            } else {
                Write-Host 'Launch copy: exact text, and rebuilt after deletion.'
            }
            if ($again -and (Test-Path -LiteralPath $again)) { Remove-Item -LiteralPath $again -Force -ErrorAction SilentlyContinue }
            $script:TempRunFile = $null
        }
    }
    Write-Host ("Tweaks: {0} checked, {1} failure(s)." -f $script:Tweaks.Count, $fail) -ForegroundColor $(if ($fail) { 'Red' } else { 'Green' })
    return $fail
}

# ---------------------------------------------------------------- boot

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Xaml

if ($SelfTest) {
    $n = Invoke-SelfTest
    $global:LASTEXITCODE = $n
    if ($script:InMemory) { return }
    exit $n
}

if ($BackupTest) {
    $fail = 0
    $temp = Join-Path ([IO.Path]::GetTempPath()) ('jpo-backup-' + [guid]::NewGuid().ToString('N') + '.json')
    $oldPath = $script:BackupPath
    try {
        $script:BackupPath = $temp
        $script:Backup = [ordered]@{}
        $script:Recording = $true
        Add-BackupReg -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -Name 'ProductName'
        Add-BackupService -Name 'Audiosrv'
        $script:Recording = $false
        if (@($script:Backup.Keys).Count -ne 2) { Write-Host 'FAIL: backup did not capture a registry value and a service'; $fail++ }
        $reg = @($script:Backup.Values | Where-Object { $_.Type -eq 'reg' })[0]
        if (-not $reg -or -not $reg.Existed -or -not $reg.Value) { Write-Host 'FAIL: registry value was not captured'; $fail++ }
        $svc = @($script:Backup.Values | Where-Object { $_.Type -eq 'svc' })[0]
        if (-not $svc -or -not $svc.StartType -or $null -eq $svc.Delayed) { Write-Host 'FAIL: service start type or delayed start was not captured'; $fail++ }
        Save-Backup
        if (-not (Test-Path -LiteralPath $temp)) { Write-Host 'FAIL: backup file was not written'; $fail++ }
        $script:Backup = [ordered]@{}
        Import-Backup
        if (@($script:Backup.Keys).Count -ne 2) { Write-Host 'FAIL: backup file did not load back'; $fail++ }
        Write-Host ("BACKUP TEST entries={0} reg={1} svc={2} fails={3}" -f @($script:Backup.Keys).Count, $(if ($reg) { $reg.Kind } else { 'none' }), $(if ($svc) { $svc.StartType } else { 'none' }), $fail)
    } catch {
        Write-Host ('FAIL: backup test crashed: ' + $_.Exception.Message)
        $fail++
    } finally {
        $script:Recording = $false
        $script:BackupPath = $oldPath
        $script:Backup = [ordered]@{}
        Import-Backup
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
    }
    $global:LASTEXITCODE = $fail
    if ($script:InMemory) { return }
    exit $fail
}

if ($RestoreTest) {
    $fail = 0
    $probe = 'HKCU:\Software\JordansPCOptimizerTest'
    $made = $false
    try {
        if (-not (Test-Path -LiteralPath $probe)) { New-Item -Path $probe -Force | Out-Null; $made = $true }
        $script:Recording = $false
        $script:Backup = [ordered]@{}
        New-ItemProperty -LiteralPath $probe -Name 'Probe' -Value 7 -PropertyType DWord -Force | Out-Null
        $script:Recording = $true
        Set-RegValue -Path $probe -Name 'Probe' -Value 1 -Kind DWord
        $script:Recording = $false
        [void](Restore-BackupEntry @($script:Backup.Values)[0])
        $after = Get-RegValue $probe 'Probe'
        if ($after -ne 7) { Write-Host "FAIL: the saved value came back as '$after', expected 7"; $fail++ }
        $script:Backup = [ordered]@{}
        Remove-RegValue $probe 'Probe'
        $script:Recording = $true
        Set-RegValue -Path $probe -Name 'Probe' -Value 5 -Kind DWord
        $script:Recording = $false
        [void](Restore-BackupEntry @($script:Backup.Values)[0])
        $gone = Get-RegValue $probe 'Probe'
        if ($null -ne $gone) { Write-Host "FAIL: a value that did not exist came back as '$gone'"; $fail++ }
        Write-Host ("RESTORE TEST value={0} absent={1} fails={2}" -f $after, $gone, $fail)
    } catch {
        Write-Host ('FAIL: restore test crashed: ' + $_.Exception.Message)
        $fail++
    } finally {
        $script:Recording = $false
        $script:Backup = [ordered]@{}
        if (Test-Path -LiteralPath $probe) {
            if ($made) { Remove-Item -LiteralPath $probe -Recurse -Force -ErrorAction SilentlyContinue }
            else { Remove-RegValue $probe 'Probe' }
        }
    }
    $global:LASTEXITCODE = $fail
    if ($script:InMemory) { return }
    exit $fail
}

# Elevation: tweaks need admin rights.
$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
$isAdmin = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

# Single instance: a second run raises the open window and exits.
if (-not $SmokeTest -and -not $SliderTest -and -not $SearchTest -and -not $FeatureTest -and -not $ApplyTest) {
    $instanceReady = $true
    try {
        if (-not ('Jordans.Focus' -as [type])) {
            Add-Type -Name Focus -Namespace Jordans -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool AllowSetForegroundWindow(int id);
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
[DllImport("user32.dll")] public static extern bool ShowWindowAsync(IntPtr h, int c);
[DllImport("user32.dll")] public static extern void SwitchToThisWindow(IntPtr h, bool alt);
[DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
'@
        }
    } catch { $instanceReady = $false }

    if ($instanceReady) {
        $keyBytes = [Text.Encoding]::UTF8.GetBytes($script:Root.ToLowerInvariant())
        $keyHash = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($keyBytes)).Replace('-', '').Substring(0, 16)
        $focusName = 'Local\JordansPCFocus-' + $keyHash
        $script:FocusEvent = $null
        $script:InstanceMutex = New-Object System.Threading.Mutex($false, ('Local\JordansPCOptimizer-' + $keyHash))
        $owns = $false
        try { $owns = $script:InstanceMutex.WaitOne(0) }
        catch [System.Threading.AbandonedMutexException] { $owns = $true }
        if (-not $owns -and $TakeOver) {
            # Theme switch: wait for the old window to release the lock.
            try { $owns = $script:InstanceMutex.WaitOne(15000) }
            catch [System.Threading.AbandonedMutexException] { $owns = $true }
        }
        if (-not $owns) {
            try {
                [void][Jordans.Focus]::AllowSetForegroundWindow(-1)
                try {
                    $evt = [System.Threading.EventWaitHandle]::OpenExisting($focusName)
                    [void]$evt.Set()
                    $evt.Dispose()
                } catch { }
                Start-Sleep -Milliseconds 500
                $open = Get-Process -Name powershell -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowTitle -eq "Jordan's PC Optimizer" } | Select-Object -First 1
                if ($open -and ([Jordans.Focus]::GetForegroundWindow() -ne $open.MainWindowHandle)) {
                    [void][Jordans.Focus]::ShowWindowAsync($open.MainWindowHandle, 9)
                    [Jordans.Focus]::SwitchToThisWindow($open.MainWindowHandle, $true)
                }
            } catch { }
            if ($script:InMemory) { return }
            exit 0
        }
        $script:FocusEvent = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::AutoReset, $focusName)
    }
}
if (-not $isAdmin -and -not $SmokeTest -and -not $FeatureTest -and -not $NoElevate -and -not $ApplyTest) {
    $runFile = $null
    try {
        $runFile = Get-RunFile
        if (-not $runFile) { throw 'The app text is not available, so it cannot ask for administrator rights.' }
        $relaunch = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', ('"{0}"' -f $runFile))
        if ($PSBoundParameters.ContainsKey('StartTab')) { $relaunch += @('-StartTab', $StartTab) }
        # The one-line parent holds this lock. The elevated copy needs it, so hand it over first.
        if ($script:InstanceMutex) {
            try { [void]$script:InstanceMutex.ReleaseMutex() } catch { }
            try { $script:InstanceMutex.Dispose() } catch { }
            $script:InstanceMutex = $null
        }
        Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList $relaunch | Out-Null
        $global:LASTEXITCODE = 0
        if ($script:InMemory) { return }
        exit 0
    } catch {
        if ($script:TempRunFile -and -not $script:KeepTempFile) { Remove-Item -LiteralPath $script:TempRunFile -Force -ErrorAction SilentlyContinue }
        $message = "Jordan's PC Optimizer needs administrator rights, and the elevation prompt was refused."
        if (-not $runFile) { $message = "Jordan's PC Optimizer needs administrator rights. Run the command again in a terminal opened as administrator." }
        [System.Windows.MessageBox]::Show($message, "Jordan's PC Optimizer") | Out-Null
        $global:LASTEXITCODE = 1
        if ($script:InMemory) { return }
        exit 1
    }
}

$themeName = Get-Setting 'Theme' 'Panel'
if (-not $script:Tokens.ContainsKey($themeName)) { $themeName = 'Panel' }
$script:Theme = $themeName
$script:Xaml = Set-XamlPalette $script:Xaml $themeName

# Per-monitor DPI: Windows scales the window; text stays crisp at 125, 150, 200%.
try {
    if (-not ('JordansDpi' -as [type])) {
        Add-Type @'
using System;
using System.Runtime.InteropServices;
public class JordansDpi {
    [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr value);
}
'@
    }
    [void][JordansDpi]::SetProcessDpiAwarenessContext([IntPtr](-4))
} catch { }

$window = [Windows.Markup.XamlReader]::Parse($script:Xaml)
$script:IsAdmin = $isAdmin
$script:ModalOpen = $false
$script:DialogFrame = $null
$script:DialogAnswer = $null

$script:ListPanel = $window.FindName('ListPanel')
$script:Scroll = $window.FindName('Scroll')
$script:LogBox = $window.FindName('LogBox')
$script:Status = $window.FindName('StatusText')
$script:Bar = $window.FindName('Bar')
$script:BtnApply = $window.FindName('BtnApply')
$script:BtnUndo = $window.FindName('BtnUndo')
$script:BtnSafe = $window.FindName('BtnSafe')
$script:BtnClear = $window.FindName('BtnClear')
$script:BtnScan = $window.FindName('BtnScan')
$script:SearchBox = $window.FindName('SearchBox')
$script:SearchHint = $window.FindName('SearchHint')

$script:Br = @{}
foreach ($k in $script:Tokens['Panel'].Keys) { $script:Br[$k] = $window.FindResource($k) }

$window.FontFamily = New-Object System.Windows.Media.FontFamily $script:FBody
$window.Icon = New-AppIcon
$window.Add_SourceInitialized({ Set-DarkTitleBar })
$window.Add_Loaded({ Set-DarkTitleBar })
$window.Add_ContentRendered({ Set-DarkTitleBar })

function Set-NavContent {
    $counts = @{ All = $script:Tweaks.Count }
    foreach ($t in $script:Tweaks) {
        if ($counts.ContainsKey($t.Cat)) { $counts[$t.Cat]++ } else { $counts[$t.Cat] = 1 }
    }
    foreach ($tag in 'All', 'System', 'Privacy', 'Debloat', 'Tuning', 'Network', 'Visual', 'Registry', 'Maintenance', 'Apps', 'Games', 'Ping') {
        $b = $window.FindName('Nav' + $tag)
        if (-not $b) { continue }
        $g = New-Object System.Windows.Controls.Grid
        foreach ($w in '*', 'Auto') {
            $cd = New-Object System.Windows.Controls.ColumnDefinition
            if ($w -eq '*') { $cd.Width = [System.Windows.GridLength]::new(1, [System.Windows.GridUnitType]::Star) }
            else { $cd.Width = [System.Windows.GridLength]::Auto }
            [void]$g.ColumnDefinitions.Add($cd)
        }
        $lab = New-Object System.Windows.Controls.TextBlock
        $lab.Text = if ($tag -eq 'All') { 'All changes' } elseif ($tag -eq 'Ping') { 'Ping lab' } else { $tag }
        $lab.FontSize = 13
        $lab.VerticalAlignment = 'Center'
        [System.Windows.Controls.Grid]::SetColumn($lab, 0)
        [void]$g.Children.Add($lab)
        if ($counts.ContainsKey($tag) -and $counts[$tag]) {
            $cnt = New-Object System.Windows.Controls.TextBlock
            $cnt.Text = "$($counts[$tag])"
            $cnt.FontFamily = New-Object System.Windows.Media.FontFamily $script:FMono
            $cnt.FontSize = 11
            $cnt.Foreground = Br 'ink3'
            $cnt.HorizontalAlignment = 'Right'
            $cnt.VerticalAlignment = 'Center'
            [System.Windows.Controls.Grid]::SetColumn($cnt, 1)
            [void]$g.Children.Add($cnt)
        }
        $b.Content = $g
        $autoName = $lab.Text
        if ($counts.ContainsKey($tag) -and $counts[$tag]) { $autoName = "$autoName, $($counts[$tag]) changes" }
        [System.Windows.Automation.AutomationProperties]::SetName($b, $autoName)
    }
}

function Update-PageHeader {
    $titles = @{ All = 'All changes'; System = 'System'; Privacy = 'Privacy'; Debloat = 'Debloat'; Apps = 'Apps'; Network = 'Network'; Games = 'Games'; Ping = 'Ping lab'; Visual = 'Visual'; Registry = 'Registry'; Maintenance = 'Maintenance'; Tuning = 'Tuning' }
    $title = if ($titles.ContainsKey($script:Filter)) { $titles[$script:Filter] } else { 'All changes' }
    $pt = $window.FindName('PageTitle')
    if ($pt) { $pt.Text = $title }
    $n = 0
    if ($script:Filter -eq 'Games') { $n = @($script:Games).Count }
    elseif ($script:Filter -eq 'Apps') { $n = $script:AppCatalog.Count }
    elseif ($script:Filter -eq 'All') { $n = $script:Tweaks.Count }
    elseif ($script:Filter -in 'Tuning', 'Ping') { $n = 0 }
    else { $n = @($script:Tweaks | Where-Object { $_.Cat -eq $script:Filter }).Count }
    if ($script:Filter -eq 'Apps') {
        $script:SearchHint.Text = 'Search apps'
        $script:SearchBox.ToolTip = 'Filter apps by name, group or package ID. Shortcut: Ctrl+K.'
    } else {
        $script:SearchHint.Text = 'Search changes'
        $script:SearchBox.ToolTip = 'Filter changes by name or description. Shortcut: Ctrl+K.'
    }
    $sub = ''
    if ($script:Filter -eq 'Apps') {
        if ($script:Search) {
            $m = @(Get-AppMatches).Count
            $word = if ($m -eq 1) { 'app' } else { 'apps' }
            $sub = ('{0} {1} for "{2}".' -f $m, $word, $script:Search)
        } else {
            $sub = "$n apps in " + $script:AppGroupOrder.Count + " groups. Winget installs only what you select."
        }
    } elseif ($script:Filter -eq 'Tuning') {
        $sub = 'NVIDIA GPU power and clocks. Everything resets when the app closes.'
    } elseif ($script:Search) {
        $needle = $script:Search.ToLower()
        $pool = if ($script:Filter -eq 'All') { $script:Tweaks } else { @($script:Tweaks | Where-Object { $_.Cat -eq $script:Filter }) }
        $n = @($pool | Where-Object { $_.Name.ToLower().Contains($needle) -or $_.Desc.ToLower().Contains($needle) }).Count
        $word = if ($n -eq 1) { 'match' } else { 'matches' }
        $sub = ('{0} {1} for "{2}".' -f $n, $word, $script:Search)
    } elseif ($script:Filter -eq 'Games') {
        $sub = if ($n -eq 1) { '1 installed game. One page per game.' } else { "$n installed games. One page per game." }
    } elseif ($script:Filter -eq 'Ping') {
        $sub = 'Latency, DNS and path tests for this PC.'
    } elseif ($script:Filter -eq 'All') {
        $sub = "$n changes. Select what you need, then Apply."
    } else {
        $sub = "$n changes in this group."
    }
    $chipsOn = $script:Filter -in 'All', 'System', 'Privacy', 'Debloat', 'Network', 'Visual', 'Registry', 'Maintenance', 'Ping'
    $chip = $window.FindName('ChipBar')
    if ($chip) {
        $chip.Visibility = if ($chipsOn) { 'Visible' } else { 'Collapsed' }
    }
    if ($chipsOn) {
        $view = switch ($script:StateFilter) {
            'Active' { 'active changes' }
            'Selected' { 'selected changes' }
            'Off' { 'changes that are off' }
            default { '' }
        }
        if ($view) { $sub = "Showing only $view." }
    }
    $ps = $window.FindName('PageSub')
    if ($ps) { $ps.Text = $sub }
}

function Update-Chrome {
    $envText = $window.FindName('EnvText')
    if ($envText) {
        $role = if ($script:IsAdmin) { 'Administrator' } else { 'Standard user - admin rights needed to apply' }
        $envText.Text = ('{0}, {1}, {2} GB RAM' -f $role, $script:OsCaption, $script:RamGb)
    }
    $themeButton = $window.FindName('BtnThemeToggle')
    if ($themeButton) {
        $themeButton.Content = if ($script:Theme -eq 'Panel') { 'Switch to light theme' } else { 'Switch to dark theme' }
    }
    if (Get-Command 'Update-ChipStyles' -ErrorAction SilentlyContinue) { Update-ChipStyles }
    Set-NavContent
    Update-PageHeader
}

Write-Log ('Jordan''s PC Optimizer started as {0} on {1}.' -f $env:USERNAME, $env:COMPUTERNAME)

$script:OsCaption = try { (Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).Caption } catch { 'Windows' }
$script:RamGb = try { [math]::Round((Get-CimInstance Win32_ComputerSystem -ErrorAction Stop).TotalPhysicalMemory / 1GB, 1) } catch { 0 }
$window.FindName('DialogOk').Add_Click({ if ($script:DialogFrame) { $script:DialogAnswer = $true; $script:DialogFrame.Continue = $false } })
$window.FindName('DialogCancel').Add_Click({ if ($script:DialogFrame) { $script:DialogAnswer = $false; $script:DialogFrame.Continue = $false } })

# Restore the window where it was last time, but only on a screen that exists now.
$savedW = [int](Get-Setting 'Width' 0); $savedH = [int](Get-Setting 'Height' 0)
$savedL = Get-Setting 'Left' $null; $savedT = Get-Setting 'Top' $null
if ($savedW -ge 1000 -and $savedH -ge 640) { $window.Width = $savedW; $window.Height = $savedH }
if ($null -ne $savedL -and $null -ne $savedT) {
    $vl = [System.Windows.SystemParameters]::VirtualScreenLeft
    $vt = [System.Windows.SystemParameters]::VirtualScreenTop
    $vw = [System.Windows.SystemParameters]::VirtualScreenWidth
    $vh = [System.Windows.SystemParameters]::VirtualScreenHeight
    $x = [int]$savedL; $y = [int]$savedT
    if ($x -ge $vl -and $x -lt ($vl + $vw - 200) -and $y -ge $vt -and $y -lt ($vt + $vh - 200)) {
        $window.WindowStartupLocation = 'Manual'
        $window.Left = $x
        $window.Top = $y
    }
}
if (Get-Setting 'Maximized' $false) { $window.WindowState = 'Maximized' }

if (Get-Setting 'ReduceMotion' $false) { $script:ReduceMotion = $true }
if (-not [System.Windows.SystemParameters]::ClientAreaAnimation) { $script:ReduceMotion = $true }
foreach ($savedId in $script:SavedTickIds) {
    if (@($script:Tweaks | Where-Object { $_.Id -eq $savedId }).Count -gt 0) { $script:State[$savedId] = $true }
}
$savedView = Get-Setting 'View' 'All'
if ($savedView -in 'All', 'Active', 'Selected', 'Off') { $script:StateFilter = [string]$savedView }
$restoreChk = $window.FindName('RestoreChk')
if ($restoreChk) { $restoreChk.IsChecked = [bool](Get-Setting 'RestorePoint' $true) }
Update-Chrome

# ---------------------------------------------------------------- ui pieces

function New-Tag {
    param([string]$Text, [string]$InkKey = 'ink3')
    $tb = New-Object System.Windows.Controls.TextBlock
    $tb.Text = $Text
    $tb.FontSize = 10.5
    $tb.FontWeight = 'SemiBold'
    $tb.Foreground = Br $InkKey
    $tb.VerticalAlignment = 'Center'
    $tb.Margin = [System.Windows.Thickness]::new(0, 0, 10, 0)
    return $tb
}

function Update-SelectionCounter {
    $n = @($script:Active | Where-Object { -not $_.OneShot -and $script:State[$_.Id] -and -not $script:Applied[$_.Id] }).Count
    $script:BtnApply.Content = if ($n -eq 1) { 'Apply 1 change' } else { "Apply $n changes" }
    $script:BtnApply.IsEnabled = ($n -gt 0) -and (-not $script:Busy)
    if ($script:BtnClear) {
        $ticked = @($script:Active | Where-Object { -not $_.OneShot -and $script:State[$_.Id] }).Count
        $script:BtnClear.IsEnabled = ($ticked -gt 0) -and (-not $script:Busy)
    }
}

function Update-ChipStyles {
    foreach ($pair in @(@('All', 'ChipAll'), @('Active', 'ChipActive'), @('Selected', 'ChipTicked'), @('Off', 'ChipOff'))) {
        $b = $window.FindName($pair[1])
        if (-not $b) { continue }
        if ($script:StateFilter -eq $pair[0]) {
            $b.Background = Br 'bg2'
            $b.Foreground = Br 'ink'
            $b.FontWeight = 'SemiBold'
            [System.Windows.Automation.AutomationProperties]::SetHelpText($b, 'Selected filter')
        } else {
            $b.Background = [System.Windows.Media.Brushes]::Transparent
            $b.Foreground = Br 'ink3'
            $b.FontWeight = 'Normal'
            [System.Windows.Automation.AutomationProperties]::SetHelpText($b, 'Not selected')
        }
    }
}

function Set-StateFilter {
    param([string]$Name)
    if ($Name -notin 'All', 'Active', 'Selected', 'Off') { $Name = 'All' }
    $script:StateFilter = $Name
    Update-ChipStyles
    Show-List
    $window.Dispatcher.BeginInvoke([Action]{ $script:Scroll.ScrollToTop() }, [System.Windows.Threading.DispatcherPriority]::Background) | Out-Null
    Save-Settings
}

function Clear-ListFilters {
    $script:StateFilter = 'All'
    $script:Search = ''
    if ($script:SearchBox) {
        $script:SuppressSearch = $true
        $script:SearchBox.Text = ''
        $script:SuppressSearch = $false
        $script:SearchHint.Visibility = 'Visible'
    }
    Update-ChipStyles
    Show-List
}

function New-RuleHeader {
    param([string]$Text, [int]$Count = -1)
    $g = New-Object System.Windows.Controls.Grid
    $g.Margin = [System.Windows.Thickness]::new(0, 18, 0, 6)
    foreach ($w in 'Auto', 'Auto', '*') {
        $cd = New-Object System.Windows.Controls.ColumnDefinition
        if ($w -eq '*') { $cd.Width = [System.Windows.GridLength]::new(1, [System.Windows.GridUnitType]::Star) } else { $cd.Width = [System.Windows.GridLength]::Auto }
        [void]$g.ColumnDefinitions.Add($cd)
    }

    $lab = New-Object System.Windows.Controls.TextBlock
    $lab.Text = $Text
    $lab.FontFamily = New-Object System.Windows.Media.FontFamily $script:FDisplay
    $lab.FontSize = 17
    $lab.FontWeight = 'SemiBold'
    $lab.Foreground = Br 'ink'
    $lab.VerticalAlignment = 'Center'
    [System.Windows.Controls.Grid]::SetColumn($lab, 0)
    [void]$g.Children.Add($lab)

    $lineColumn = 1
    if ($Count -ge 0) {
        $cnt = New-Object System.Windows.Controls.TextBlock
        $cnt.Text = "$Count"
        $cnt.FontFamily = New-Object System.Windows.Media.FontFamily $script:FMono
        $cnt.FontSize = 11.5
        $cnt.Foreground = Br 'ink3'
        $cnt.VerticalAlignment = 'Center'
        $cnt.Margin = [System.Windows.Thickness]::new(10, 0, 0, 0)
        [System.Windows.Controls.Grid]::SetColumn($cnt, 1)
        [void]$g.Children.Add($cnt)
        $lineColumn = 2
    }

    $line = New-Object System.Windows.Controls.Border
    $line.Height = 1
    $line.Background = Br 'line'
    $line.Margin = [System.Windows.Thickness]::new(14, 0, 0, 0)
    $line.VerticalAlignment = 'Center'
    [System.Windows.Controls.Grid]::SetColumn($line, $lineColumn)
    [void]$g.Children.Add($line)
    return $g
}

function Show-AppDialog {
    param([string]$Title, [string]$Body, [string]$OkText = 'Continue', [string]$CancelText = 'Cancel', [switch]$Info)
    if ($script:TestAutoOk -and $ApplyTest) { return $true }
    Hide-MoreMenu
    $window.FindName('DialogTitle').Text = $Title
    $window.FindName('DialogBody').Text = $Body
    $ok = $window.FindName('DialogOk')
    $cancel = $window.FindName('DialogCancel')
    $ok.Content = $OkText
    $cancel.Content = $CancelText
    $cancel.Visibility = if ($Info) { 'Collapsed' } else { 'Visible' }
    if ($script:ModalOpen) { return $false }
    $script:ModalOpen = $true
    $script:DialogAnswer = $null
    $frame = New-Object System.Windows.Threading.DispatcherFrame
    $script:DialogFrame = $frame
    try {
        $window.FindName('Overlay').Visibility = 'Visible'
        [void]$ok.Focus()
        [System.Windows.Threading.Dispatcher]::PushFrame($frame)
        return ($script:DialogAnswer -eq $true)
    } finally {
        $window.FindName('Overlay').Visibility = 'Collapsed'
        $script:DialogFrame = $null
        $script:ModalOpen = $false
    }
}

function Show-Toast {
    param([string]$Text, [string]$Kind = 'ok')
    $bar = $window.FindName('ToastBar')
    $window.FindName('ToastText').Text = $Text
    $window.FindName('ToastDot').Fill = Br $Kind
    $bar.Visibility = 'Visible'
    if ($script:ToastTimer) { $script:ToastTimer.Stop() }
    $script:ToastTimer = New-Object System.Windows.Threading.DispatcherTimer
    $script:ToastTimer.Interval = [TimeSpan]::FromMilliseconds($(if ($script:ReduceMotion) { 5500 } else { 4200 }))
    $script:ToastTimer.Add_Tick({ $script:ToastTimer.Stop(); $script:Window.FindName('ToastBar').Visibility = 'Collapsed' })
    $script:ToastTimer.Start()
}

function Open-LogDrawer {
    $d = $window.FindName('LogDrawer')
    if (-not $d) { return }
    $d.Visibility = 'Visible'
    $d.Height = 150
}

function Close-LogDrawer {
    $d = $window.FindName('LogDrawer')
    if (-not $d) { return }
    $d.Visibility = 'Collapsed'
    $d.Height = 0
}

function Toggle-LogDrawer {
    $d = $window.FindName('LogDrawer')
    if (-not $d) { return }
    if ($d.Visibility -eq 'Visible') { Close-LogDrawer } else { Open-LogDrawer }
}

function Get-SvcStart {
    param([string]$Name)
    if ($script:ServiceStart) {
        $p = $script:ServiceStart.PSObject.Properties[$Name]
        if ($p) { return $p.Value }
    }
    return (Get-Service -Name $Name -ErrorAction SilentlyContinue).StartType
}

function Get-ReportTasks {
    if ($null -ne $script:AllTasks) { return $script:AllTasks }
    # Reading the task XML files is much faster than the scheduled task CIM
    # query. Enabled=false is exactly what Disable-ScheduledTask writes.
    $items = New-Object System.Collections.ArrayList
    $root = Join-Path $env:SystemRoot 'System32\Tasks'
    $folders = @(
        '\Microsoft\Windows\Application Experience',
        '\Microsoft\Windows\Customer Experience Improvement Program'
    )
    $complete = $true
    foreach ($path in $folders) {
        $full = Join-Path $root $path.TrimStart('\')
        if (-not (Test-Path -LiteralPath $full)) { continue }
        foreach ($file in @(Get-ChildItem -LiteralPath $full -File -ErrorAction SilentlyContinue)) {
            $state = 'Ready'
            try {
                $doc = [xml](Get-Content -LiteralPath $file.FullName -Raw -ErrorAction Stop)
                if ("$($doc.Task.Settings.Enabled)" -eq 'false') { $state = 'Disabled' }
            } catch { $complete = $false }
            [void]$items.Add([pscustomobject]@{
                TaskName = $file.BaseName
                TaskPath = ($path + '\' + $file.BaseName)
                State = $state
            })
        }
    }
    if (-not $complete -or $items.Count -eq 0) {
        $script:AllTasks = @(Get-ScheduledTask -ErrorAction SilentlyContinue)
    } else {
        $script:AllTasks = @($items)
    }
    return $script:AllTasks
}

function Reset-DetectCache {
    $script:DetectCache = @{}
    $script:DebloatAppsCache = $null
    $script:AllTasks = $null
    $script:DetectSnapshot = $null
    $script:ServiceStart = $null
    $script:NetProps = $null
    $script:DohServers = $null
    $script:DnsClientAddresses = $null
    $script:NetshTcp = $null
    $script:NetshTeredo = $null
    $script:MmAgent = $null
    Start-DetectPrefetch
    $snap = Get-DetectSnapshot
    if ($snap) {
        $script:ServiceStart = $snap.Services
        if (@($snap.NetProps).Count -gt 0) { $script:NetProps = @($snap.NetProps) }
        if (@($snap.Doh).Count -gt 0) { $script:DohServers = @($snap.Doh) }
        if (@($snap.Dns).Count -gt 0) { $script:DnsClientAddresses = @($snap.Dns) }
        if ($null -ne $snap.Mm) { $script:MmAgent = [bool]$snap.Mm }
        if ($snap.Tcp) { $script:NetshTcp = "$($snap.Tcp)" }
        if ($snap.Teredo) { $script:NetshTeredo = "$($snap.Teredo)" }
        $script:MpExclusions = @($snap.Mp)
        $script:QosPolicies = @($snap.Qos | ForEach-Object { [pscustomobject]@{ Name = "$_" } })
    } else {
        $script:MpExclusions = @()
        try { $script:MpExclusions = @((Get-MpPreference -ErrorAction Stop).ExclusionPath) } catch { }
        $script:QosPolicies = @()
        try { $script:QosPolicies = @(Get-NetQosPolicy -ErrorAction SilentlyContinue) } catch { }
    }
    Update-GameDetectCaches
}

function Get-AppliedState {
    param($t)
    if ($script:DetectCache.ContainsKey($t.Id)) { return [bool]$script:DetectCache[$t.Id] }
    $v = $false
    try { $v = [bool](& $t.Detect $t) } catch { Write-Log "Detect failed for $($t.Id): $($_.Exception.Message)" 'warn' }
    $script:DetectCache[$t.Id] = $v
    return $v
}

function Get-DebloatApps {
    if ($null -ne $script:DebloatAppsCache) { return $script:DebloatAppsCache }
    $have = @{}
    try { foreach ($p in @(Get-AppxPackage -ErrorAction SilentlyContinue)) { $have[$p.Name] = $true } } catch { }
    $prov = @{}
    try { foreach ($p in @(Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue)) { $prov[$p.DisplayName] = $true } } catch { }
    $list = New-Object System.Collections.ArrayList
    foreach ($a in $script:DebloatAppList) {
        if ($have.ContainsKey($a.Id) -or $prov.ContainsKey($a.Id)) {
            [void]$list.Add([pscustomobject]@{ Id = $a.Id; Name = $a.Name; Safe = [bool]$a.Safe })
        }
    }
    $script:DebloatAppsCache = @($list)
    return $script:DebloatAppsCache
}

function Update-DebloatSelection {
    $n = @($script:DebloatChecks | Where-Object { $_.IsChecked }).Count
    if ($script:DebloatCount) { $script:DebloatCount.Text = if ($n) { "$n selected" } else { 'Nothing selected' } }
    if ($script:DebloatRemove) {
        $script:DebloatRemove.Content = if ($n -eq 1) { 'Remove 1 app' } else { "Remove $n apps" }
        $script:DebloatRemove.IsEnabled = ($n -gt 0) -and (-not $script:Busy)
    }
}

function Remove-DebloatApps {
    if ($script:Busy) { return }
    $picked = @($script:DebloatChecks | Where-Object { $_.IsChecked })
    if ($picked.Count -eq 0) { return }
    $names = @($picked | ForEach-Object { $_.Tag.Name })
    $shown = ($names | Select-Object -First 8) -join ', '
    if ($names.Count -gt 8) { $shown += ', ...' }
    $body = "This removes: $shown. It removes them for your user and for new users. It cannot be undone. The Store can install them again later, but that needs a download."
    $ok = Show-AppDialog -Title ("Remove {0} app(s)?" -f $picked.Count) -Body $body -OkText ("Remove {0}" -f $picked.Count) -CancelText 'Keep them'
    if (-not $ok) { return }

    $script:Busy = $true
    if ($script:DebloatRemove) { $script:DebloatRemove.IsEnabled = $false }
    $done = 0
    $failed = 0
    $i = 0
    foreach ($cb in $picked) {
        $i++
        $id = $cb.Tag.Id
        $script:Bar.Value = [math]::Round(100 * $i / $picked.Count)
        $script:Status.Text = "Removing $i of $($picked.Count): $($cb.Tag.Name)"
        DoEvents
        try {
            $found = @(Get-AppxPackage -Name $id -ErrorAction SilentlyContinue)
            foreach ($p in $found) { Remove-AppxPackage -Package $p.PackageFullName -ErrorAction Stop }
            $prov = @(Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -eq $id })
            foreach ($p in $prov) { Remove-AppxProvisionedPackage -Online -PackageName $p.PackageName -AllUsers -ErrorAction Stop | Out-Null }
            if ($found.Count -eq 0 -and $prov.Count -eq 0) {
                Write-Log "APP    $id was not found." 'warn'
            } else {
                $done++
                Write-Log "APP    removed $id"
            }
        } catch {
            $failed++
            Write-Log "APP    could not remove $id`: $($_.Exception.Message)" 'error'
        }
    }
    $script:Bar.Value = 0
    $script:Busy = $false
    $script:DebloatAppsCache = $null
    Show-List
    $script:Status.Text = "Removed $done app(s)."
    if ($failed) { Show-Toast "Removed $done app(s). $failed could not be removed." 'danger' }
    else { Show-Toast "Removed $done app(s)." }
}

function New-DebloatAppsPanel {
    $card = New-Object System.Windows.Controls.Border
    $card.Style = $window.FindResource('Card')
    $card.Margin = [System.Windows.Thickness]::new(0, 4, 0, 10)
    $card.Padding = [System.Windows.Thickness]::new(16, 14, 16, 12)
    $sp = New-Object System.Windows.Controls.StackPanel

    $title = New-Object System.Windows.Controls.TextBlock
    $title.Text = 'Remove preinstalled apps'
    $title.FontFamily = New-Object System.Windows.Media.FontFamily $script:FDisplay
    $title.FontSize = 14
    $title.FontWeight = 'SemiBold'
    $title.Foreground = Br 'ink'
    [void]$sp.Children.Add($title)

    $desc = New-Object System.Windows.Controls.TextBlock
    $desc.Text = 'Only apps installed on this PC are listed. Removal is permanent for your user and for new users; the Store can install an app again, but that needs a download.'
    $desc.FontSize = 12.5
    $desc.Foreground = Br 'ink3'
    $desc.TextWrapping = 'Wrap'
    $desc.Margin = [System.Windows.Thickness]::new(0, 3, 0, 9)
    [void]$sp.Children.Add($desc)

    $apps = @(Get-DebloatApps)
    $script:DebloatChecks = @()
    $script:DebloatCount = $null
    $script:DebloatRemove = $null
    if ($apps.Count -eq 0) {
        $none = New-Object System.Windows.Controls.TextBlock
        $none.Text = 'No app from the Win11Debloat or WinUtil list is installed here.'
        $none.FontSize = 12.5
        $none.Foreground = Br 'ink3'
        [void]$sp.Children.Add($none)
        $card.Child = $sp
        return $card
    }

    $wrap = New-Object System.Windows.Controls.WrapPanel
    foreach ($a in $apps) {
        $cb = New-Object System.Windows.Controls.CheckBox
        $cb.Content = $a.Name
        $cb.Tag = $a
        $cb.Width = 330
        $cb.Margin = [System.Windows.Thickness]::new(0, 0, 6, 5)
        $cb.FontSize = 12.5
        $cb.Foreground = Br 'ink2'
        $cb.ToolTip = $a.Id + $(if ($a.Safe) { '   (safe default)' } else { '' })
        $cb.Add_Click({ Update-DebloatSelection })
        $script:DebloatChecks += $cb
        [void]$wrap.Children.Add($cb)
    }
    [void]$sp.Children.Add($wrap)

    $row = New-Object System.Windows.Controls.StackPanel
    $row.Orientation = 'Horizontal'
    $row.Margin = [System.Windows.Thickness]::new(0, 9, 0, 0)

    $remove = New-Object System.Windows.Controls.Button
    $remove.Content = 'Remove 0 apps'
    $remove.Style = $window.FindResource('Flat')
    $remove.Padding = [System.Windows.Thickness]::new(12, 5, 12, 5)
    $remove.FontSize = 12.5
    $remove.IsEnabled = $false
    $remove.Add_Click({ Remove-DebloatApps })
    $script:DebloatRemove = $remove
    [void]$row.Children.Add($remove)

    $safe = New-Object System.Windows.Controls.Button
    $safe.Content = 'Select safe apps'
    $safe.Style = $window.FindResource('Flat')
    $safe.Padding = [System.Windows.Thickness]::new(10, 5, 10, 5)
    $safe.FontSize = 12.5
    $safe.Margin = [System.Windows.Thickness]::new(6, 0, 0, 0)
    $safe.Add_Click({
        foreach ($cb in $script:DebloatChecks) { if ($cb.Tag.Safe) { $cb.IsChecked = $true } }
        Update-DebloatSelection
    })
    [void]$row.Children.Add($safe)

    $clear = New-Object System.Windows.Controls.Button
    $clear.Content = 'Clear selection'
    $clear.Style = $window.FindResource('Flat')
    $clear.Padding = [System.Windows.Thickness]::new(10, 5, 10, 5)
    $clear.FontSize = 12.5
    $clear.Margin = [System.Windows.Thickness]::new(6, 0, 0, 0)
    $clear.Add_Click({
        foreach ($cb in $script:DebloatChecks) { $cb.IsChecked = $false }
        Update-DebloatSelection
    })
    [void]$row.Children.Add($clear)

    $count = New-Object System.Windows.Controls.TextBlock
    $count.Text = 'Nothing selected'
    $count.FontFamily = New-Object System.Windows.Media.FontFamily $script:FMono
    $count.FontSize = 11
    $count.Foreground = Br 'ink3'
    $count.VerticalAlignment = 'Center'
    $count.Margin = [System.Windows.Thickness]::new(12, 0, 0, 0)
    $script:DebloatCount = $count
    [void]$row.Children.Add($count)
    [void]$sp.Children.Add($row)

    $card.Child = $sp
    return $card
}

function New-GroupHeader {
    param([string]$Text)
    $lab = New-Object System.Windows.Controls.TextBlock
    $lab.Text = $Text
    $lab.FontSize = 12
    $lab.FontWeight = 'SemiBold'
    $lab.Foreground = Br 'ink3'
    $lab.Margin = [System.Windows.Thickness]::new(4, 18, 0, 4)
    return $lab
}

function New-Card {
    param($t)

    $applied = $false
    if ($t.Detect) { $applied = Get-AppliedState $t }
    $logged = (-not $t.Detect) -and $script:AppliedLog.Contains($t.Id) -and [bool]$script:AppliedLog[$t.Id].Done
    if ($logged) { $applied = $true }
    $script:Applied[$t.Id] = $applied

    $card = New-Object System.Windows.Controls.Border
    $card.Background = [System.Windows.Media.Brushes]::Transparent
    $card.BorderBrush = Br 'line'
    $card.BorderThickness = [System.Windows.Thickness]::new(0, 0, 0, 1)
    $card.Padding = [System.Windows.Thickness]::new(0, 9, 0, 9)
    $card.Margin = [System.Windows.Thickness]::new(0)
    $card.Add_MouseEnter({ param($s, $e) if (-not $script:Busy) { $s.Background = Br 'bg1' } })
    $card.Add_MouseLeave({ param($s, $e) $s.Background = [System.Windows.Media.Brushes]::Transparent })

    $grid = New-Object System.Windows.Controls.Grid
    foreach ($w in 26, '*', 'Auto') {
        $cd = New-Object System.Windows.Controls.ColumnDefinition
        if ($w -eq '*') { $cd.Width = [System.Windows.GridLength]::new(1, [System.Windows.GridUnitType]::Star) }
        elseif ($w -eq 'Auto') { $cd.Width = [System.Windows.GridLength]::Auto }
        else { $cd.Width = [System.Windows.GridLength]::new([double]$w) }
        [void]$grid.ColumnDefinitions.Add($cd)
    }

    $body = New-Object System.Windows.Controls.StackPanel
    [System.Windows.Controls.Grid]::SetColumn($body, 1)
    $head = New-Object System.Windows.Controls.WrapPanel
    $title = New-Object System.Windows.Controls.TextBlock
    $title.Text = $t.Name
    $title.FontSize = 13.5
    $title.FontWeight = 'SemiBold'
    $title.Foreground = Br 'ink'
    $title.Margin = [System.Windows.Thickness]::new(0, 0, 9, 0)
    $title.VerticalAlignment = 'Center'
    [void]$head.Children.Add($title)

    if ($t.Exp) { [void]$head.Children.Add((New-Tag 'Experimental' 'warn')) }
    if ($t.Risk -eq 'Medium') { [void]$head.Children.Add((New-Tag 'Medium risk' 'warn')) }
    if ($t.Risk -eq 'High') { [void]$head.Children.Add((New-Tag 'High risk' 'danger')) }
    if ($t.OneShot) { [void]$head.Children.Add((New-Tag 'Action' 'ink3')) }
    if ($logged) { [void]$head.Children.Add((New-Tag 'Done' 'ok')) }

    if ($t.Note) {
        $warn = New-Object System.Windows.Controls.TextBlock
        $warn.Text = [string][char]0xE7BA
        $warn.FontFamily = New-Object System.Windows.Media.FontFamily 'Segoe Fluent Icons, Segoe MDL2 Assets'
        $warn.FontSize = 12
        $warn.Foreground = Br 'warn'
        $warn.VerticalAlignment = 'Center'
        $warn.Margin = [System.Windows.Thickness]::new(0, 0, 10, 0)
        $warn.ToolTip = $t.Note
        [System.Windows.Automation.AutomationProperties]::SetName($warn, 'Caution')
        [void]$head.Children.Add($warn)
    }
    [void]$body.Children.Add($head)

    $desc = New-Object System.Windows.Controls.TextBlock
    $desc.Text = $t.Desc
    $desc.FontSize = 12.5
    $desc.Foreground = Br 'ink3'
    $desc.TextTrimming = 'CharacterEllipsis'
    $desc.TextWrapping = 'NoWrap'
    $desc.Margin = [System.Windows.Thickness]::new(0, 2, 0, 0)
    $desc.ToolTip = $t.Desc
    [void]$body.Children.Add($desc)

    $status = New-Object System.Windows.Controls.TextBlock
    $status.FontSize = 11.5
    $status.FontWeight = 'SemiBold'
    $status.VerticalAlignment = 'Center'
    $status.Margin = [System.Windows.Thickness]::new(12, 0, 2, 0)
    [System.Windows.Controls.Grid]::SetColumn($status, 2)

    if ($applied -and -not $t.OneShot) {
        $status.Text = 'Active'
        $status.Foreground = Br 'ok'
        $status.ToolTip = if ($t.Note) { $t.Note } else { 'This change is on now. Restore Windows defaults puts the default back.' }
        [void]$grid.Children.Add($status)
    } elseif ($t.OneShot) {
        $runBtn = New-Object System.Windows.Controls.Button
        $runBtn.Content = if ($logged) { 'Run again' } else { 'Run now' }
        if ($logged) { $runBtn.ToolTip = 'You ran this on ' + $script:AppliedLog[$t.Id].Last + '. Times run: ' + $script:AppliedLog[$t.Id].Times + '.' }
        $runBtn.Style = $window.FindResource('Flat')
        $runBtn.HorizontalAlignment = 'Right'
        $runBtn.Padding = [System.Windows.Thickness]::new(10, 4, 10, 4)
        $runBtn.FontSize = 12
        $runBtn.Tag = $t
        [System.Windows.Controls.Grid]::SetColumn($runBtn, 2)
        $runBtn.Add_Click({
            param($s, $e)
            $tweak = $s.Tag
            if ($script:Busy) { return }
            $body = $tweak.Desc
            if ($tweak.Note) { $body += "`r`n`r`n" + $tweak.Note }
            $body += "`r`n`r`nThis runs once. Nothing is saved to put back."
            $ok = Show-AppDialog -Title ("Run {0}?" -f $tweak.Name) -Body $body -OkText 'Run now' -CancelText 'Cancel'
            if (-not $ok) { return }
            $script:Busy = $true
            $script:Bar.Value = 40
            $script:Status.Text = "Running: $($tweak.Name)"
            Write-Log "RUN  $($tweak.Name)"
            try {
                & $tweak.Apply $tweak 2>&1 | ForEach-Object { Write-Log "  $_" }
                Add-AppliedLog $tweak
                Reset-DetectCache
                Show-List
                Write-Log "Done: $($tweak.Name)"
                Show-Toast "Done: $($tweak.Name)"
            } catch {
                Write-Log "ERROR in $($tweak.Name): $($_.Exception.Message)" 'error'
                Show-Toast "Did not finish: $($tweak.Name)" 'danger'
            }
            $script:Bar.Value = 0
            $script:Status.Text = 'Ready.'
            $script:Busy = $false
        })
        [void]$grid.Children.Add($runBtn)
    } else {
        $cb = New-Object System.Windows.Controls.CheckBox
        $cb.Style = $window.FindResource('TweakCheck')
        $cb.Tag = $t
        [System.Windows.Automation.AutomationProperties]::SetName($cb, $t.Name)
        if ($t.Note) {
            $cb.ToolTip = $t.Note
            [System.Windows.Automation.AutomationProperties]::SetHelpText($cb, $t.Note)
        }
        $cb.VerticalAlignment = 'Top'
        $cb.Margin = [System.Windows.Thickness]::new(0, 1, 0, 0)
        if ($script:State[$t.Id]) { $cb.IsChecked = $true }
        $cb.Add_Checked({
            param($s, $e)
            $script:State[$s.Tag.Id] = $true
            Update-SelectionCounter
        })
        $cb.Add_Unchecked({
            param($s, $e)
            $script:State[$s.Tag.Id] = $false
            Update-SelectionCounter
        })
        [System.Windows.Controls.Grid]::SetColumn($cb, 0)
        [void]$grid.Children.Add($cb)
    }

    [System.Windows.Controls.Grid]::SetColumn($body, 1)
    [void]$grid.Children.Add($body)
    $card.Child = $grid
    return $card
}

function Get-ColorBrush {
    param([string]$Color)
    if (-not $Color) { return Br 'ink' }
    if ($Color -like '#*') {
        try {
            $b = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString($Color))
            return $b
        } catch { return Br 'ink' }
    }
    return (Br $Color)
}

function Add-ResultRow {
    param($Panel, [string]$A, [string]$B, [string]$C, [string]$D, [string]$E, [string]$F, [string]$Color = 'ink', [switch]$Header, [switch]$PassThru)
    $g = New-Object System.Windows.Controls.Grid
    $g.Margin = [System.Windows.Thickness]::new(0, 0, 0, 0)
    foreach ($w in 154, 84, 80, 80, 84, 78) {
        $cd = New-Object System.Windows.Controls.ColumnDefinition
        $cd.Width = [System.Windows.GridLength]::new([double]$w)
        [void]$g.ColumnDefinitions.Add($cd)
    }
    $vals = @($A, $B, $C, $D, $E, $F)
    $tbs = @()
    for ($i = 0; $i -lt 6; $i++) {
        $tb = New-Object System.Windows.Controls.TextBlock
        $tb.Text = $vals[$i]
        $tb.FontFamily = New-Object System.Windows.Media.FontFamily $script:FMono
        $tb.FontSize = if ($Header) { 10.5 } else { 12 }
        if ($Header) { $tb.Foreground = Br 'ink3' }
        elseif ($i -eq 0) { $tb.Foreground = Br 'ink' }
        else { $tb.Foreground = Get-ColorBrush $Color }
        $tb.Margin = [System.Windows.Thickness]::new(0, 4, 0, 4)
        $tb.TextTrimming = 'CharacterEllipsis'
        [System.Windows.Controls.Grid]::SetColumn($tb, $i)
        [void]$g.Children.Add($tb)
        $tbs += $tb
    }
    [void]$Panel.Children.Add($g)
    if ($PassThru) { return $tbs }
}

function New-PingPanel {
    $card = New-Object System.Windows.Controls.Border
    $card.Style = $window.FindResource('Card')
    $card.Margin = [System.Windows.Thickness]::new(0, 0, 0, 14)
    $sp = New-Object System.Windows.Controls.StackPanel

    $h = New-Object System.Windows.Controls.TextBlock
    $h.Text = 'Ping lab'
    $h.FontFamily = New-Object System.Windows.Media.FontFamily $script:FDisplay
    $h.FontSize = 18
    $h.FontWeight = 'SemiBold'
    $h.Foreground = Br 'ink'
    [void]$sp.Children.Add($h)

    $d = New-Object System.Windows.Controls.TextBlock
    $d.Text = 'Ten pings to six targets. Jitter is the average gap between pings, so lower is smoother.'
    if (-not $script:PingRan) { $d.Text += ' No test has run yet in this session.' }
    $d.FontSize = 13
    $d.Foreground = Br 'ink3'
    $d.TextWrapping = 'Wrap'
    $d.Margin = [System.Windows.Thickness]::new(0, 4, 0, 0)
    [void]$sp.Children.Add($d)
    $script:PingDesc = $d

    $hero = New-Object System.Windows.Controls.Grid
    $hero.Margin = [System.Windows.Thickness]::new(0, 14, 0, 2)
    $hc0 = New-Object System.Windows.Controls.ColumnDefinition
    $hc1 = New-Object System.Windows.Controls.ColumnDefinition
    $hc1.Width = [System.Windows.GridLength]::new(1, [System.Windows.GridUnitType]::Star)
    [void]$hero.ColumnDefinitions.Add($hc0)
    [void]$hero.ColumnDefinitions.Add($hc1)

    $hnum = New-Object System.Windows.Controls.StackPanel
    $cap = New-Object System.Windows.Controls.TextBlock
    $cap.Text = 'Best average'
    $cap.FontSize = 12
    $cap.Foreground = Br 'ink3'
    [void]$hnum.Children.Add($cap)
    $line = New-Object System.Windows.Controls.StackPanel
    $line.Orientation = 'Horizontal'
    $big = New-Object System.Windows.Controls.TextBlock
    $big.Text = '--'
    $big.FontFamily = New-Object System.Windows.Media.FontFamily $script:FMono
    $big.FontSize = 38
    $big.Foreground = Br 'ink'
    [void]$line.Children.Add($big)
    $unit = New-Object System.Windows.Controls.TextBlock
    $unit.Text = 'ms'
    $unit.FontSize = 12
    $unit.Foreground = Br 'ink3'
    $unit.VerticalAlignment = 'Bottom'
    $unit.Margin = [System.Windows.Thickness]::new(5, 0, 0, 7)
    [void]$line.Children.Add($unit)
    [void]$hnum.Children.Add($line)
    [void]$hero.Children.Add($hnum)
    $script:PingBig = $big
    $script:PingRan = [bool]$script:PingRan

    $meta = New-Object System.Windows.Controls.TextBlock
    $meta.Text = 'Run the test to fill this in.'
    $meta.FontSize = 12.5
    $meta.Foreground = Br 'ink3'
    $meta.TextWrapping = 'Wrap'
    $meta.VerticalAlignment = 'Bottom'
    $meta.HorizontalAlignment = 'Right'
    $meta.TextAlignment = 'Right'
    $meta.Margin = [System.Windows.Thickness]::new(20, 0, 0, 6)
    [System.Windows.Controls.Grid]::SetColumn($meta, 1)
    [void]$hero.Children.Add($meta)
    $script:PingMeta = $meta
    [void]$sp.Children.Add($hero)

    $btn = New-Object System.Windows.Controls.Button
    $btn.Content = 'Run ping test'
    $btn.Style = $window.FindResource('Primary')
    $btn.HorizontalAlignment = 'Left'
    $btn.Margin = [System.Windows.Thickness]::new(0, 10, 0, 4)
    $btn.Add_Click({
        param($s, $e)
        if ($script:Busy) { return }
        $script:Busy = $true
        $s.IsEnabled = $false
        try { Invoke-LatencyTest } catch { Write-Log "Ping test failed: $($_.Exception.Message)" 'error' }
        $s.IsEnabled = $true
        $script:Busy = $false
        $script:Status.Text = 'Ready.'
    })
    [void]$sp.Children.Add($btn)

    $script:PingResults = New-Object System.Windows.Controls.StackPanel
    $script:PingResults.Margin = [System.Windows.Thickness]::new(0, 8, 0, 0)
    [void]$sp.Children.Add($script:PingResults)
    Add-ResultRow -Panel $script:PingResults -A 'target' -B 'avg' -C 'min' -D 'max' -E 'jitter' -F 'loss' -Header

    $sep = New-Object System.Windows.Controls.Border
    $sep.Height = 1
    $sep.Background = Br 'line'
    $sep.Margin = [System.Windows.Thickness]::new(0, 18, 0, 14)
    [void]$sp.Children.Add($sep)

    $h2 = New-Object System.Windows.Controls.TextBlock
    $h2.Text = 'DNS speed'
    $h2.FontFamily = New-Object System.Windows.Media.FontFamily $script:FDisplay
    $h2.FontSize = 14
    $h2.FontWeight = 'SemiBold'
    $h2.Foreground = Br 'ink'
    [void]$sp.Children.Add($h2)

    $row = New-Object System.Windows.Controls.StackPanel
    $row.Orientation = 'Horizontal'
    $row.Margin = [System.Windows.Thickness]::new(0, 9, 0, 4)

    $btn2 = New-Object System.Windows.Controls.Button
    $btn2.Content = 'Time four resolvers'
    $btn2.Style = $window.FindResource('Flat')
    $btn2.Margin = [System.Windows.Thickness]::new(0, 0, 8, 0)
    $btn2.Add_Click({
        param($s, $e)
        if ($script:Busy) { return }
        $script:Busy = $true
        $s.IsEnabled = $false
        try { Invoke-DnsBench } catch { Write-Log "DNS test failed: $($_.Exception.Message)" 'error' }
        $s.IsEnabled = $true
        $script:Busy = $false
        $script:Status.Text = 'Ready.'
    })
    [void]$row.Children.Add($btn2)

    $btnUse = New-Object System.Windows.Controls.Button
    $btnUse.Content = 'Use fastest'
    $btnUse.Style = $window.FindResource('Flat')
    $btnUse.IsEnabled = $false
    $btnUse.Add_Click({
        if (-not $script:FastestDns) { return }
        if ($script:Busy) { return }
        $script:Busy = $true
        $script:Status.Text = "Setting DNS to $($script:FastestDns.Name)"
        try {
            Set-DnsPreset -Primary $script:FastestDns.Primary -Secondary $script:FastestDns.Secondary
            Write-Log "DNS set to $($script:FastestDns.Name) ($($script:FastestDns.Primary)) on all connected adapters."
            $script:Status.Text = 'DNS updated.'
            Show-Toast "DNS set to $($script:FastestDns.Name)."
        } catch {
            Write-Log "DNS change failed: $($_.Exception.Message)" 'error'
            Show-Toast 'DNS was not changed.' 'danger'
        }
        $script:Busy = $false
    })
    $script:BtnUseDns = $btnUse
    [void]$row.Children.Add($btnUse)
    [void]$sp.Children.Add($row)

    $prow = New-Object System.Windows.Controls.StackPanel
    $prow.Orientation = 'Horizontal'
    $prow.Margin = [System.Windows.Thickness]::new(0, 8, 0, 0)
    $plabel = New-Object System.Windows.Controls.TextBlock
    $plabel.Text = 'Set DNS'
    $plabel.FontSize = 12
    $plabel.Foreground = Br 'ink3'
    $plabel.VerticalAlignment = 'Center'
    $plabel.Margin = [System.Windows.Thickness]::new(0, 0, 10, 0)
    [void]$prow.Children.Add($plabel)
    foreach ($preset in @(
        @{ Name = 'Cloudflare'; P = '1.1.1.1'; S = '1.0.0.1'; P6 = '2606:4700:4700::1111'; S6 = '2606:4700:4700::1001' },
        @{ Name = 'Google'; P = '8.8.8.8'; S = '8.8.4.4'; P6 = '2001:4860:4860::8888'; S6 = '2001:4860:4860::8844' },
        @{ Name = 'Quad9'; P = '9.9.9.9'; S = '149.112.112.112'; P6 = '2620:fe::fe'; S6 = '2620:fe::9' },
        @{ Name = 'OpenDNS'; P = '208.67.222.222'; S = '208.67.220.220'; P6 = '2620:119:35::35'; S6 = '2620:119:53::53' }
    )) {
        $pb = New-Object System.Windows.Controls.Button
        $pb.Content = $preset.Name
        $pb.Style = $window.FindResource('Flat')
        $pb.Margin = [System.Windows.Thickness]::new(0, 0, 6, 0)
        $pb.Padding = [System.Windows.Thickness]::new(9, 4, 9, 4)
        $pb.FontSize = 12.5
        $pb.ToolTip = "$($preset.P) and $($preset.S), IPv4 and IPv6"
        $pb.Add_Click({
            if ($script:Busy) { return }
            try {
                Set-DnsPreset -Primary $preset.P -Secondary $preset.S -Primary6 $preset.P6 -Secondary6 $preset.S6
                Write-Log "DNS set to $($preset.Name) ($($preset.P), $($preset.S), IPv4 and IPv6) on all connected adapters."
                $script:Status.Text = "DNS set to $($preset.Name)."
                Show-Toast "DNS set to $($preset.Name)."
                if ($script:ConnBox) { $script:ConnBox.Text = "DNS set to $($preset.Name).`r`nIPv4: $($preset.P), $($preset.S)`r`nIPv6: $($preset.P6), $($preset.S6)" }
            } catch {
                Write-Log "DNS change failed: $($_.Exception.Message)" 'error'
                Show-Toast 'DNS was not changed.' 'danger'
            }
        }.GetNewClosure())
        [void]$prow.Children.Add($pb)
    }
    $pbAuto = New-Object System.Windows.Controls.Button
    $pbAuto.Content = 'Automatic'
    $pbAuto.Style = $window.FindResource('Flat')
    $pbAuto.Padding = [System.Windows.Thickness]::new(9, 4, 9, 4)
    $pbAuto.FontSize = 12.5
    $pbAuto.ToolTip = 'Use the DNS servers that DHCP hands out.'
    $pbAuto.Add_Click({
        if ($script:Busy) { return }
        try {
            $adapters = @(Get-NetAdapter -Physical -ErrorAction Stop | Where-Object { $_.Status -eq 'Up' })
            foreach ($a in $adapters) { Set-DnsClientServerAddress -InterfaceIndex $a.ifIndex -ResetServerAddresses -ErrorAction Stop }
            Clear-DnsClientCache
            Write-Log 'DNS set back to automatic on all connected adapters.'
            $script:Status.Text = 'DNS set to automatic.'
            Show-Toast 'DNS follows DHCP again.'
        } catch {
            Write-Log "DNS reset failed: $($_.Exception.Message)" 'error'
            Show-Toast 'DNS was not changed.' 'danger'
        }
    })
    [void]$prow.Children.Add($pbAuto)
    [void]$sp.Children.Add($prow)

    $script:DnsResults = New-Object System.Windows.Controls.StackPanel
    $script:DnsResults.Margin = [System.Windows.Thickness]::new(0, 10, 0, 0)
    [void]$sp.Children.Add($script:DnsResults)
    Add-ResultRow -Panel $script:DnsResults -A 'resolver' -B 'server' -C 'query' -D '' -E '' -F '' -Header

    $sep2 = New-Object System.Windows.Controls.Border
    $sep2.Height = 1
    $sep2.Background = Br 'line'
    $sep2.Margin = [System.Windows.Thickness]::new(0, 18, 0, 14)
    [void]$sp.Children.Add($sep2)

    $h3 = New-Object System.Windows.Controls.TextBlock
    $h3.Text = 'Connection'
    $h3.FontFamily = New-Object System.Windows.Media.FontFamily $script:FDisplay
    $h3.FontSize = 14
    $h3.FontWeight = 'SemiBold'
    $h3.Foreground = Br 'ink'
    [void]$sp.Children.Add($h3)

    $crow = New-Object System.Windows.Controls.StackPanel
    $crow.Orientation = 'Horizontal'
    $crow.Margin = [System.Windows.Thickness]::new(0, 9, 0, 4)

    $b1 = New-Object System.Windows.Controls.Button
    $b1.Content = 'Read adapter'
    $b1.Style = $window.FindResource('Flat')
    $b1.Margin = [System.Windows.Thickness]::new(0, 0, 8, 0)
    $b1.Add_Click({ try { Show-Connection } catch { Write-Log ('Adapter read failed: ' + $_.Exception.Message) 'error' } })
    [void]$crow.Children.Add($b1)

    $b2 = New-Object System.Windows.Controls.Button
    $b2.Content = 'Check MTU'
    $b2.Style = $window.FindResource('Flat')
    $b2.Margin = [System.Windows.Thickness]::new(0, 0, 8, 0)
    $b2.Add_Click({ if ($script:Busy) { return }; $script:Busy = $true; try { Test-Mtu } catch { Write-Log ('MTU test failed: ' + $_.Exception.Message) 'error' }; $script:Busy = $false })
    [void]$crow.Children.Add($b2)

    $b4 = New-Object System.Windows.Controls.Button
    $b4.Content = 'Apply MTU'
    $b4.Style = $window.FindResource('Flat')
    $b4.IsEnabled = $false
    $b4.Margin = [System.Windows.Thickness]::new(0, 0, 8, 0)
    $script:BtnApplyMtu = $b4
    $script:LastMtu = 0
    $b4.Add_Click({
        if (-not $script:LastMtu) { return }
        try {
            $ad = @(Get-NetAdapter -Physical -ErrorAction Stop | Where-Object { $_.Status -eq 'Up' }) | Select-Object -First 1
            if (-not $ad) { throw 'No connected adapter.' }
            & netsh interface ipv4 set subinterface "$($ad.InterfaceAlias)" mtu=$($script:LastMtu) store=persistent 2>&1 | Out-Null
            Write-Log ("MTU set to {0} on {1}." -f $script:LastMtu, $ad.InterfaceAlias)
            if ($script:ConnBox) { $script:ConnBox.Text = "MTU set to $($script:LastMtu) on $($ad.InterfaceAlias). A reboot makes it certain." }
            Show-Toast "MTU set to $($script:LastMtu)."
        } catch {
            Write-Log ('MTU change failed: ' + $_.Exception.Message) 'error'
            Show-Toast 'MTU was not changed.' 'danger'
        }
    })
    [void]$crow.Children.Add($b4)

    $b3 = New-Object System.Windows.Controls.Button
    $b3.Content = 'Trace route'
    $b3.Style = $window.FindResource('Flat')
    $b3.Add_Click({ if ($script:Busy) { return }; $script:Busy = $true; try { Trace-Route } catch { Write-Log ('Trace failed: ' + $_.Exception.Message) 'error' }; $script:Busy = $false })
    [void]$crow.Children.Add($b3)
    [void]$sp.Children.Add($crow)

    $script:ConnBox = New-Object System.Windows.Controls.TextBox
    $script:ConnBox.Background = Br 'bg0'
    $script:ConnBox.Foreground = Br 'ink2'
    $script:ConnBox.BorderBrush = Br 'line'
    $script:ConnBox.BorderThickness = [System.Windows.Thickness]::new(1)
    $script:ConnBox.CaretBrush = Br 'accent'
    $script:ConnBox.Padding = [System.Windows.Thickness]::new(9, 7, 9, 7)
    $script:ConnBox.FontFamily = New-Object System.Windows.Media.FontFamily $script:FMono
    $script:ConnBox.FontSize = 11.5
    $script:ConnBox.Height = 116
    $script:ConnBox.IsReadOnly = $true
    $script:ConnBox.Text = 'Read the adapter to see link speed, IP, gateway and DNS. Check MTU finds the largest packet your line passes whole.'
    $script:ConnBox.TextWrapping = 'Wrap'
    $script:ConnBox.VerticalScrollBarVisibility = 'Auto'
    $script:ConnBox.Margin = [System.Windows.Thickness]::new(0, 8, 0, 0)
    [void]$sp.Children.Add($script:ConnBox)

    $card.Child = $sp
    return $card
}

$script:ListQueue = $null
$script:ListTimer = $null
$script:ListBuilding = $false
$script:ListBuildGames = $false
$script:GameInitPending = $false

function Begin-ListBuild {
    if ($script:ListTimer) { $script:ListTimer.Stop() }
    $script:ListBuilding = $false
    $script:ListQueue = New-Object System.Collections.ArrayList
    $script:ListPanel.Children.Clear()
}

function Queue-ListEntry {
    param([string]$Kind, $Value, [int]$Count = -1)
    [void]$script:ListQueue.Add([pscustomobject]@{ Kind = $Kind; Value = $Value; Count = $Count })
}

function Prepare-ListState {
    param($Items)
    foreach ($t in @($Items)) {
        if ($t.Detect) { $script:Applied[$t.Id] = Get-AppliedState $t; continue }
        $script:Applied[$t.Id] = ($script:AppliedLog.Contains($t.Id) -and [bool]$script:AppliedLog[$t.Id].Done)
    }
}

function Test-ListFilter {
    param($t)
    switch ($script:StateFilter) {
        'Active' { return [bool]$script:Applied[$t.Id] }
        'Selected' { return ([bool]$script:State[$t.Id]) -and (-not $script:Applied[$t.Id]) }
        'Off' { return (-not $script:Applied[$t.Id]) -and (-not $script:State[$t.Id]) }
        default { return $true }
    }
}

function Get-ReadyStatusText {
    return 'Ready.'
}

function Get-CountText {
    param([int]$Count, [string]$Word)
    if ($Count -eq 1) { return "1 $Word" }
    return "$Count ${Word}s"
}

function Get-ChangeText {
    param([int]$Count)
    return Get-CountText $Count 'change'
}

function Complete-ListBuild {
    if (-not $script:ListBuilding) { return }
    $script:ListBuilding = $false
    if ($script:ListTimer) { $script:ListTimer.Stop() }
    Update-SelectionCounter
    $window.Dispatcher.BeginInvoke([Action]{ $script:Scroll.ScrollToTop() }, [System.Windows.Threading.DispatcherPriority]::ContextIdle) | Out-Null
    if (-not $script:Busy -and $script:Status -and $script:Status.Text -eq 'Reading this PC...') {
        $script:Status.Text = Get-ReadyStatusText
    }
    if ($script:GameInitPending) {
        $script:GameInitPending = $false
        $window.Dispatcher.BeginInvoke([Action]{
            if (-not $script:GamesReady) {
                if ($script:Status) { $script:Status.Text = 'Looking for installed games...' }
                try { Initialize-Games } catch { Write-Log ('Game scan failed: ' + $_.Exception.Message) 'error' }
                Update-Chrome
                if ($script:Filter -eq 'Games') { Show-Games }
                if (-not $script:Busy -and $script:Status) { $script:Status.Text = Get-ReadyStatusText }
            }
        }, [System.Windows.Threading.DispatcherPriority]::Background) | Out-Null
    }
}

function Invoke-ListChunk {
    param([int]$Max = 2)
    $n = 0
    while ($script:ListBuilding -and $script:ListQueue.Count -gt 0 -and $n -lt $Max) {
        $entry = $script:ListQueue[0]
        $script:ListQueue.RemoveAt(0)
        switch ($entry.Kind) {
            'header' { [void]$script:ListPanel.Children.Add((New-RuleHeader $entry.Value $entry.Count)) }
            'group' { [void]$script:ListPanel.Children.Add((New-GroupHeader $entry.Value)) }
            'debloat-apps' { [void]$script:ListPanel.Children.Add((New-DebloatAppsPanel)) }
            'ping' { [void]$script:ListPanel.Children.Add((New-PingPanel)) }
            'card' {
                $cardObj = @(New-Card $entry.Value)
                if ($cardObj.Count -eq 0) { Write-Log "Card build returned nothing for $($entry.Value.Id)" 'warn' }
                else { [void]$script:ListPanel.Children.Add($cardObj[-1]) }
            }
            'game' { [void]$script:ListPanel.Children.Add((New-GameCard $entry.Value)) }
        }
        $n++
    }
    if ($script:ListQueue.Count -eq 0) { Complete-ListBuild; return $false }
    return $true
}

function Start-ListBuild {
    param([switch]$Games)
    $script:ListBuildGames = [bool]$Games
    $script:ListBuilding = $true
    if (-not $script:ListTimer) {
        $script:ListTimer = New-Object System.Windows.Threading.DispatcherTimer
        $script:ListTimer.Interval = [TimeSpan]::FromMilliseconds(1)
        $script:ListTimer.Add_Tick({
            $max = if ($script:ListBuildGames) { 1 } else { 8 }
            try { [void](Invoke-ListChunk -Max $max) }
            catch {
                Write-Log ('List build failed: ' + $_.Exception.Message) 'error'
                $script:ListBuilding = $false
                $script:ListTimer.Stop()
            }
        })
    }
    if ($SmokeTest -or $SliderTest -or $SearchTest) {
        [void](Invoke-ListChunk -Max 100000)
        return
    }
    if ($script:ListQueue.Count -eq 0) { Complete-ListBuild; return }
    $script:ListTimer.Start()
}

function New-EmptyView {
    param([string]$Title, [string]$Text)
    $card = New-Object System.Windows.Controls.Border
    $card.Style = $window.FindResource('Card')
    $card.Padding = [System.Windows.Thickness]::new(22, 20, 22, 20)
    $card.Margin = [System.Windows.Thickness]::new(0, 10, 0, 0)
    $sp = New-Object System.Windows.Controls.StackPanel
    $t1 = New-Object System.Windows.Controls.TextBlock
    $t1.Text = $Title
    $t1.FontFamily = New-Object System.Windows.Media.FontFamily $script:FDisplay
    $t1.FontSize = 16
    $t1.FontWeight = 'SemiBold'
    $t1.Foreground = Br 'ink'
    [void]$sp.Children.Add($t1)
    $t2 = New-Object System.Windows.Controls.TextBlock
    $t2.Text = $Text
    $t2.FontSize = 13
    $t2.Foreground = Br 'ink3'
    $t2.TextWrapping = 'Wrap'
    $t2.Margin = [System.Windows.Thickness]::new(0, 6, 0, 0)
    [void]$sp.Children.Add($t2)
    $btn = New-Object System.Windows.Controls.Button
    $btn.Content = 'Show all changes'
    $btn.Style = $window.FindResource('Flat')
    $btn.HorizontalAlignment = 'Left'
    $btn.Margin = [System.Windows.Thickness]::new(0, 14, 0, 0)
    $btn.Add_Click({ Clear-ListFilters })
    [void]$sp.Children.Add($btn)
    $card.Child = $sp
    return $card
}

function Show-List {
    Update-PageHeader
    Update-ChipStyles
    Show-List-Core
}

function Show-List-Core {
    $actions = $window.FindName('ActionBar')
    if ($actions) {
        $actions.Visibility = if ($script:Filter -eq 'Apps' -or $script:Filter -eq 'Tuning') { 'Collapsed' } else { 'Visible' }
    }
    $searchRow = $window.FindName('SearchRow')
    if ($searchRow) {
        $searchRow.Visibility = if ($script:Filter -in 'Games', 'Tuning') { 'Collapsed' } else { 'Visible' }
    }
    if ($script:Filter -eq 'Apps') {
        if ($script:Status) { $script:Status.Text = 'Building the app list...' }
        DoEvents
        Show-Apps
        if ($script:Status) { $script:Status.Text = Get-ReadyStatusText }
        return
    }
    if ($script:Filter -eq 'Tuning') {
        if ($script:Status) { $script:Status.Text = Get-ReadyStatusText }
        Show-Tuning
        return
    }
    if ($script:Filter -eq 'Games') { Show-Games; return }
    Begin-ListBuild

    if ($script:Search) {
        $needle = $script:Search.ToLower()
        $pool = if ($script:Filter -eq 'All') { $script:Tweaks } else { @($script:Tweaks | Where-Object { $_.Cat -eq $script:Filter }) }
        $candidates = @($pool | Where-Object { $_.Name.ToLower().Contains($needle) -or $_.Desc.ToLower().Contains($needle) })
        Prepare-ListState $candidates
        $hits = @($candidates | Where-Object { Test-ListFilter $_ })
        if ($hits.Count -eq 0) {
            $hint = if ($script:StateFilter -ne 'All') {
                'The ' + $script:StateFilter.ToLower() + ' filter hides every match. Show all changes to see them.'
            } else {
                'Try a shorter word, a setting name such as "telemetry", or clear the search to see all ' + $script:Tweaks.Count + ' changes.'
            }
            [void]$script:ListPanel.Children.Add((New-EmptyView ('Nothing matches "{0}".' -f $script:Search) $hint))
            Update-SelectionCounter
            return
        }
        Queue-ListEntry -Kind 'header' -Value ('Matches for "{0}"' -f $script:Search) -Count $hits.Count
        foreach ($t in $hits) { Queue-ListEntry -Kind 'card' -Value $t }
        Start-ListBuild
        return
    }

    $cats = if ($script:Filter -eq 'All') { @('System', 'Privacy', 'Debloat', 'Network', 'Ping', 'Visual', 'Registry', 'Maintenance') } else { @($script:Filter) }

    foreach ($cat in $cats) {
        if ($cat -eq 'Ping' -and ($script:StateFilter -eq 'All' -or $script:Filter -eq 'Ping')) { Queue-ListEntry -Kind 'ping' }

        $items = @($script:Tweaks | Where-Object { $_.Cat -eq $cat })
        if ($items.Count -eq 0) { continue }
        if ($items[0].Cat -eq 'Debloat') {
            # New items sit at the end of the tweak table. Show them in their
            # proper group so the tab reads in one fixed order.
            $rank = @{}
            for ($i = 0; $i -lt $script:DebloatGroupOrder.Count; $i++) { $rank[$script:DebloatGroupOrder[$i]] = $i }
            $pos = @{}
            for ($i = 0; $i -lt $script:Tweaks.Count; $i++) { $pos[$script:Tweaks[$i].Id] = $i }
            $items = @($items | Sort-Object -Property @{ Expression = { if ($rank.ContainsKey([string]$_.Group)) { $rank[[string]$_.Group] } else { 99 } } }, @{ Expression = { $pos[$_.Id] } })
        }

        Prepare-ListState $items
        $items = @($items | Where-Object { Test-ListFilter $_ })
        if ($items.Count -eq 0) { continue }
        if ($script:Filter -eq 'All' -or $script:Search) { Queue-ListEntry -Kind 'header' -Value $cat -Count $items.Count }
        elseif ($cat -eq 'Ping') { Queue-ListEntry -Kind 'header' -Value 'Ping changes' -Count $items.Count }
        if ($cat -eq 'Debloat' -and $script:StateFilter -eq 'All') { Queue-ListEntry -Kind 'debloat-apps' }
        $lastGroup = ''
        foreach ($t in $items) {
            if ($t.Group -and $t.Group -ne $lastGroup) { Queue-ListEntry -Kind 'group' -Value $t.Group; $lastGroup = $t.Group }
            Queue-ListEntry -Kind 'card' -Value $t
        }
    }
    if ($script:ListQueue.Count -eq 0) {
        [void]$script:ListPanel.Children.Add((New-EmptyView 'No changes in this view.' ('The ' + $script:StateFilter.ToLower() + ' filter hides every change here. Show all changes to see them.')))
    }
    Start-ListBuild
}

function Set-Nav {
    param([string]$Tag)
    Hide-MoreMenu
    $script:Filter = $Tag
    if ($Tag -eq 'Games' -and -not $script:GamesReady) {
        if ($script:Status) { $script:Status.Text = 'Looking for installed games...' }
        try { Initialize-Games } catch { Write-Log ('Game scan failed: ' + $_.Exception.Message) 'error' }
        Update-Chrome
    }
    foreach ($n in 'NavAll', 'NavSystem', 'NavPrivacy', 'NavDebloat', 'NavApps', 'NavNetwork', 'NavGames', 'NavPing', 'NavVisual', 'NavRegistry', 'NavMaintenance', 'NavTuning') {
        $b = $window.FindName($n)
        if ($b.Tag -eq $Tag) {
            $b.Background = Br 'bg2'
            $b.BorderBrush = Br 'accent'
            $b.Foreground = Br 'ink'
            $b.FontWeight = [System.Windows.FontWeights]::SemiBold
        } else {
            $b.Background = [System.Windows.Media.Brushes]::Transparent
            $b.BorderBrush = [System.Windows.Media.Brushes]::Transparent
            $b.Foreground = Br 'ink2'
            $b.FontWeight = [System.Windows.FontWeights]::Normal
        }
    }
    Show-List
    $window.Dispatcher.BeginInvoke([Action]{ $script:Scroll.ScrollToTop() }, [System.Windows.Threading.DispatcherPriority]::Background) | Out-Null
    Save-Settings
}

# ---------------------------------------------------------------- apply / undo

function Invoke-Apply {
    if ($script:Busy) { return }
    if ($script:Filter -eq 'Apps' -or $script:Filter -eq 'Tuning') {
        Write-Log 'Windows Apply is not available on the Apps or Tuning tab.' 'warn'
        Show-Toast "Use this tab's buttons. Windows changes apply on the tweak tabs." 'warn'
        return
    }
    $items = @($script:Active | Where-Object { -not $_.OneShot -and $script:State[$_.Id] -and -not $script:Applied[$_.Id] })
    if ($items.Count -eq 0) {
        Write-Log 'Nothing new is selected.'
        Show-Toast 'Select a change first.' 'warn'
        return
    }

    $title = if ($items.Count -eq 1) { 'Apply 1 change?' } else { "Apply $($items.Count) changes?" }
    $okText = if ($items.Count -eq 1) { 'Apply 1' } else { "Apply $($items.Count)" }
    $list = ($items | ForEach-Object { '  - ' + $_.Name }) -join "`r`n"
    $lead = if ($items.Count -eq 1) { 'This change applies now:' } else { 'These changes apply now:' }
    $noUndo = @($items | Where-Object { -not $_.Undo })
    $body = "$lead`r`n`r`n$list`r`n`r`nFor each registry value and service it writes, the app saves the current value first, and More > Put back my values returns it. Scheduled tasks, app removals, power plans and the network reset are not in that backup."
    if ($noUndo.Count -gt 0) {
        $body += "`r`n`r`nWindows has no switch back for: " + ((@($noUndo | ForEach-Object { $_.Name })) -join ', ') + '.'
    }
    $body += "`r`n`r`nRestore Windows defaults sets the Windows default instead. Some changes need a restart or sign-out."
    $ok = Show-AppDialog -Title $title -Body $body -OkText $okText
    if (-not $ok) { return }

    $script:Busy = $true
    $script:BtnApply.IsEnabled = $false
    Open-LogDrawer

    $wantedRestore = [bool]$window.FindName('RestoreChk').IsChecked
    $script:RestoreMade = $false
    if ($wantedRestore) {
        $script:Status.Text = 'Making a restore point...'
        DoEvents
        try {
            Enable-ComputerRestore -Drive "$env:SystemDrive\" -ErrorAction Stop
            Checkpoint-Computer -Description 'Jordan''s PC Optimizer before a batch' -RestorePointType 'MODIFY_SETTINGS' -ErrorAction Stop
            $script:RestoreMade = $true
            Write-Log 'Restore point created.'
        } catch {
            Write-Log ('Restore point skipped: ' + $_.Exception.Message) 'warn'
        }
    }

    $i = 0
    $script:Recording = $true
    try {
        foreach ($t in $items) {
            $i++
            $script:Bar.Value = [math]::Round(100 * $i / $items.Count)
            $script:Status.Text = "Applying $i of $($items.Count): $($t.Name)"
            DoEvents
            Write-Log "APPLY  $($t.Name)"
            try {
                & $t.Apply $t 2>&1 | ForEach-Object { Write-Log "  $_" }
                $script:State[$t.Id] = $false
                Add-AppliedLog $t
                Write-Log "OK     $($t.Name)"
            } catch {
                Write-Log "ERROR  $($t.Name): $($_.Exception.Message)" 'error'
            }
            Save-Backup
        }
    } finally {
        $script:Recording = $false
    }
    $script:Bar.Value = 0
    $fail = @($items | Where-Object { $script:State[$_.Id] }).Count
    $restoreNote = ''
    if ($wantedRestore) {
        $restoreNote = if ($script:RestoreMade) { ' Restore point made.' } else { ' No restore point was made.' }
    }
    $script:Status.Text = if ($fail -eq 0) { "Applied $(Get-ChangeText $items.Count).$restoreNote" } else { "Applied $($items.Count - $fail) of $(Get-ChangeText $items.Count). $(Get-ChangeText $fail) did not finish.$restoreNote See Activity." }
    $script:Busy = $false
    Reset-DetectCache
    Show-List
    Save-Settings
    if ($fail -eq 0) { Show-Toast ("Applied {0}.{1}" -f (Get-ChangeText $items.Count), $restoreNote) }
    else { Show-Toast ("{0} did not finish. See Activity." -f (Get-ChangeText $fail)) 'warn' }
}

function Invoke-Undo {
    if ($script:Busy) { return }
    $items = @($script:Active | Where-Object { -not $_.OneShot -and $script:Applied[$_.Id] -and $_.Undo })
    if ($items.Count -eq 0) {
        Write-Log 'No active change can be restored right now.'
        Show-Toast 'There is no active change to restore.' 'warn'
        return
    }

    $ok = Show-AppDialog -Title ("Restore Windows defaults for {0}?" -f (Get-ChangeText $items.Count)) -Body 'This puts the Windows defaults back for the changes marked Active. It does not return your own earlier values; use More > Put back my values for those.' -OkText 'Restore defaults' -CancelText 'Keep changes'
    if (-not $ok) { return }

    $script:Busy = $true
    Open-LogDrawer
    $i = 0
    $fail = 0
    foreach ($t in $items) {
        $i++
        $script:Bar.Value = [math]::Round(100 * $i / $items.Count)
        $script:Status.Text = "Restoring $i of $($items.Count): $($t.Name)"
        DoEvents
        Write-Log "RESTORE  $($t.Name)"
        try {
            & $t.Undo $t 2>&1 | ForEach-Object { Write-Log "  $_" }
            Set-AppliedUndone $t.Id
            Write-Log "OK     $($t.Name) restored"
        } catch {
            $fail++
            Write-Log "ERROR  restore $($t.Name): $($_.Exception.Message)" 'error'
        }
    }
    $script:Bar.Value = 0
    $script:Status.Text = if ($fail -eq 0) { 'Windows defaults restored.' } else { "Restored the defaults for $($items.Count - $fail) of $(Get-ChangeText $items.Count). $(Get-ChangeText $fail) did not finish. See Activity." }
    $script:Busy = $false
    Reset-DetectCache
    Show-List
    Save-Settings
    if ($fail -eq 0) { Show-Toast ("Restored the Windows defaults for {0}." -f (Get-ChangeText $items.Count)) }
    else { Show-Toast ("{0} did not finish. See Activity." -f (Get-ChangeText $fail)) 'warn' }
}

function Invoke-PutBack {
    if ($script:Busy) { return }
    if (-not $isAdmin -and -not $ApplyTest) {
        Write-Log 'Put back needs administrator rights.' 'warn'
        [void](Show-AppDialog -Title 'Put back needs administrator rights' -Body 'Close the app, then open it normally so Windows asks for administrator rights. Some saved values are under HKLM, and Windows blocks those writes without that access.' -OkText 'Close' -Info)
        return
    }
    $count = @($script:Backup.Keys).Count
    if ($count -eq 0) {
        Write-Log 'No saved values to put back.'
        Show-Toast 'No saved values yet. Apply a change first.' 'warn'
        return
    }

    $body = "This puts back {0} saved before this app changed them. It does not touch app removals, scheduled tasks, the network reset or Windows updates. Values saved by an older batch are included." -f (Get-CountText $count 'value')
    $ok = Show-AppDialog -Title 'Put back your saved values?' -Body $body -OkText 'Put back' -CancelText 'Keep as is'
    if (-not $ok) { return }

    $script:Busy = $true
    $script:Recording = $false
    Open-LogDrawer
    $script:Bar.Value = 0
    $i = 0
    $fail = 0
    foreach ($key in @($script:Backup.Keys)) {
        $e = $script:Backup[$key]
        $i++
        $script:Bar.Value = [math]::Round(100 * $i / $count)
        $label = if ($e.Type -eq 'svc') { 'service ' + $e.Name } else { $e.Name + ' in ' + $e.Path }
        $script:Status.Text = "Putting back $i of $($count): $label"
        DoEvents
        try {
            Restore-BackupEntry $e
            $script:Backup.Remove($key)
        } catch {
            $fail++
            Write-Log "ERROR  put back $label : $($_.Exception.Message)" 'error'
        }
    }
    $script:Bar.Value = 0
    Save-Backup
    $left = @($script:Backup.Keys).Count
    $script:Status.Text = if ($fail -eq 0) { 'Your saved values are back.' } else { "Put back $($count - $left) of $(Get-CountText $count 'value'). $fail did not finish. See Activity." }
    $script:Busy = $false
    Reset-DetectCache
    Show-List
    Save-Settings
    if ($fail -eq 0) { Show-Toast 'Your saved values are back.' }
    else { Show-Toast ("{0} values were not put back. See Activity." -f $left) 'warn' }
}

# ---------------------------------------------------------------- ping + dns

function Invoke-LatencyTest {
    $targets = @('1.1.1.1', '8.8.8.8', '9.9.9.9', '208.67.222.222', 'www.google.com', 'steamcommunity.com')
    $rounds = 10
    $samples = @{}
    foreach ($t in $targets) { $samples[$t] = New-Object System.Collections.ArrayList }

    $script:PingResults.Children.Clear()
    [void](Add-ResultRow -Panel $script:PingResults -A 'TARGET' -B 'AVG' -C 'MIN' -D 'MAX' -E 'JITTER' -F 'LOSS' -Color '#5B6472' -Header)
    $cells = @{}
    foreach ($t in $targets) {
        $cells[$t] = @(Add-ResultRow -Panel $script:PingResults -A $t -B '--' -C '--' -D '--' -E '--' -F '--' -Color '#5B6472' -PassThru)
    }
    if ($script:PingBig) { $script:PingBig.Text = '--' }
    if ($script:PingMeta) { $script:PingMeta.Text = "0 of $rounds rounds   |   $($targets.Count) targets" }
    Write-Log "Ping test started: $rounds rounds to $($targets.Count) targets."
    if ($script:PingDesc) { $script:PingDesc.Text = 'Ten pings to six targets. The rows fill in as each round finishes.' }
    DoEvents

    for ($r = 1; $r -le $rounds; $r++) {
        $script:Bar.Value = [math]::Round(100 * $r / $rounds)
        $script:Status.Text = "Pinging... round $r of $rounds"
        $jobs = @()
        $uiCtx = [System.Threading.SynchronizationContext]::Current
        [System.Threading.SynchronizationContext]::SetSynchronizationContext($null)
        try {
            foreach ($t in $targets) {
                $pg = New-Object System.Net.NetworkInformation.Ping
                try { $jobs += [pscustomobject]@{ Host = $t; Pinger = $pg; Task = $pg.SendPingAsync($t, 1000) } }
                catch { [void]$samples[$t].Add(-1) }
            }
        } finally {
            [System.Threading.SynchronizationContext]::SetSynchronizationContext($uiCtx)
        }
        try { [void][System.Threading.Tasks.Task]::WaitAll(@($jobs | ForEach-Object { $_.Task }), 1600) } catch { }
        foreach ($j in $jobs) {
            $ms = -1
            try {
                if ($j.Task.IsCompleted -and -not $j.Task.IsFaulted) {
                    $reply = $j.Task.Result
                    if ($reply.Status -eq 'Success') { $ms = $reply.RoundtripTime }
                }
            } catch { }
            try { $j.Pinger.Dispose() } catch { }
            [void]$samples[$j.Host].Add($ms)
        }

        $best = $null
        $bestName = ''
        foreach ($t in $targets) {
            $ok = @($samples[$t] | Where-Object { $_ -ge 0 })
            $row = $cells[$t]
            $loss = [math]::Round(100 * ($r - $ok.Count) / $r, 1)
            if ($ok.Count -eq 0) {
                $row[1].Text = '--'; $row[2].Text = '--'; $row[3].Text = '--'; $row[4].Text = '--'; $row[5].Text = "$loss%"
                continue
            }
            $avg = [math]::Round(($ok | Measure-Object -Average).Average, 1)
            $min = ($ok | Measure-Object -Minimum).Minimum
            $max = ($ok | Measure-Object -Maximum).Maximum
            $jitter = 0
            if ($ok.Count -gt 1) {
                $diffs = @()
                for ($i = 1; $i -lt $ok.Count; $i++) { $diffs += [math]::Abs($ok[$i] - $ok[$i - 1]) }
                $jitter = [math]::Round(($diffs | Measure-Object -Average).Average, 1)
            }
            $row[1].Text = "$avg ms"; $row[2].Text = "$min ms"; $row[3].Text = "$max ms"; $row[4].Text = "$jitter ms"; $row[5].Text = "$loss%"
            if ($null -eq $best -or $avg -lt $best) { $best = $avg; $bestName = $t }
        }
        if ($script:PingBig -and $null -ne $best) { $script:PingBig.Text = "$best" }
        if ($script:PingMeta) {
            $script:PingMeta.Text = if ($bestName) { "$bestName leads with $best ms   |   round $r of $rounds" } else { "Round $r of $rounds   |   no reply yet" }
        }
        DoEvents
        Start-Sleep -Milliseconds 120
        DoEvents
    }

    $script:PingRan = $true
    $script:Bar.Value = 0
    $script:PingResults.Children.Clear()
    [void](Add-ResultRow -Panel $script:PingResults -A 'TARGET' -B 'AVG' -C 'MIN' -D 'MAX' -E 'JITTER' -F 'LOSS' -Color '#5B6472' -Header)

    $bestAvg = $null
    $bestName = ''
    foreach ($t in $targets) {
        $ok = @($samples[$t] | Where-Object { $_ -ge 0 })
        $loss = [math]::Round(100 * ($rounds - $ok.Count) / $rounds, 1)
        if ($ok.Count -eq 0) {
            [void](Add-ResultRow -Panel $script:PingResults -A $t -B '-' -C '-' -D '-' -E '-' -F "$loss%" -Color '#F98A8A')
            continue
        }
        $avg = [math]::Round(($ok | Measure-Object -Average).Average, 1)
        $min = ($ok | Measure-Object -Minimum).Minimum
        $max = ($ok | Measure-Object -Maximum).Maximum
        $jitter = 0
        if ($ok.Count -gt 1) {
            $diffs = @()
            for ($i = 1; $i -lt $ok.Count; $i++) { $diffs += [math]::Abs($ok[$i] - $ok[$i - 1]) }
            $jitter = [math]::Round(($diffs | Measure-Object -Average).Average, 1)
        }
        $color = if ($avg -lt 40 -and $loss -eq 0) { '#6EE7A0' } elseif ($avg -lt 100) { '#F0C060' } else { '#F98A8A' }
        [void](Add-ResultRow -Panel $script:PingResults -A $t -B "$avg ms" -C "$min ms" -D "$max ms" -E "$jitter ms" -F "$loss%" -Color $color)
        Add-SparkRow -Panel $script:PingResults -Samples $samples[$t]
        if ($null -eq $bestAvg -or $avg -lt $bestAvg) { $bestAvg = $avg; $bestName = $t }
        Write-Log ("  {0}: avg {1} ms, jitter {2} ms, loss {3}%" -f $t, $avg, $jitter, $loss)
        DoEvents
    }

    if ($script:PingBig) {
        if ($null -ne $bestAvg) {
            $script:PingBig.Text = "$bestAvg"
            $script:PingMeta.Text = "$bestName   |   $rounds pings   |   $(Get-Date -Format 'HH:mm')"
        } else {
            $script:PingBig.Text = '--'
            $script:PingMeta.Text = 'Every target was unreachable. Check the adapter.'
        }
    }

    $grade = New-Object System.Windows.Controls.TextBlock
    $grade.FontSize = 12.5
    $grade.Foreground = Br 'ink3'
    $grade.TextWrapping = 'Wrap'
    $grade.Margin = [System.Windows.Thickness]::new(0, 8, 0, 0)
    $grade.Text = 'Green = good for games (under 40 ms, no loss). Amber = usable. Red = check your Wi-Fi or cable.'
    [void]$script:PingResults.Children.Add($grade)
}

function Add-SparkRow {
    param($Panel, $Samples)
    $bar = New-Object System.Windows.Controls.StackPanel
    $bar.Orientation = 'Horizontal'
    $bar.Margin = [System.Windows.Thickness]::new(170, 0, 0, 9)
    foreach ($ms in $Samples) {
        $b = New-Object System.Windows.Controls.Border
        $b.Width = 9
        $b.Height = 12
        $b.CornerRadius = [System.Windows.CornerRadius]::new(2)
        $b.Margin = [System.Windows.Thickness]::new(0, 0, 3, 0)
        $b.Background = if ($ms -lt 0) { Br 'line2' } elseif ($ms -lt 40) { Br 'ok' } elseif ($ms -lt 100) { Br 'warn' } else { Br 'danger' }
        $b.ToolTip = if ($ms -lt 0) { 'lost' } else { "$ms ms" }
        [void]$bar.Children.Add($b)
    }
    [void]$Panel.Children.Add($bar)
}

function Show-Connection {
    if (-not $script:ConnBox) { return }
    $lines = @()
    try {
        $ad = @(Get-NetAdapter -Physical -ErrorAction Stop | Where-Object { $_.Status -eq 'Up' }) | Select-Object -First 1
        if (-not $ad) { throw 'No connected adapter.' }
        $lines += 'Adapter : ' + $ad.Name + '  (' + $ad.InterfaceDescription + ')'
        $lines += 'Link    : ' + $ad.LinkSpeed
        $ip = @(Get-NetIPAddress -InterfaceIndex $ad.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue) | Select-Object -First 1
        if ($ip) { $lines += 'IPv4    : ' + $ip.IPAddress + '/' + $ip.PrefixLength }
        $gw = @(Get-NetRoute -InterfaceIndex $ad.ifIndex -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue) | Select-Object -First 1
        if ($gw) { $lines += 'Gateway : ' + $gw.NextHop }
        $dns = @(Get-DnsClientServerAddress -InterfaceIndex $ad.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue).ServerAddresses
        if ($dns) { $lines += 'DNS     : ' + ($dns -join ', ') }
        $w = (netsh wlan show interfaces) -join "`n"
        if ($w -match 'Signal\s*:\s*(\d+)%') { $lines += 'Wi-Fi   : ' + $Matches[1] + '% signal' }
        if ($w -match 'Receive rate \(Mbps\)\s*:\s*(\d+)') { $lines += 'Wi-Fi   : ' + $Matches[1] + ' Mbps receive rate' }
    } catch {
        $lines += 'Could not read the adapter: ' + $_.Exception.Message
    }
    $script:ConnBox.Text = ($lines -join "`r`n")
}

function Test-Mtu {
    if (-not $script:ConnBox) { return }
    $script:ConnBox.Text = 'Testing the largest packet that passes without splitting...'
    DoEvents
    $sizes = 1472, 1464, 1452, 1440, 1400, 1300
    $best = 0
    foreach ($size in $sizes) {
        $script:ConnBox.Text = "Testing $size bytes..."
        DoEvents
        & ping -n 1 -f -l $size -w 1200 1.1.1.1 2>&1 | Out-Null
        $ok = ($LASTEXITCODE -eq 0)
        if ($ok -and $best -eq 0) { $best = $size }
        Write-Log ("MTU probe {0} bytes: {1}" -f $size, $(if ($ok) { 'reply' } else { 'no reply' }))
    }
    if ($best -gt 0) {
        $script:LastMtu = $best + 28
        if ($script:BtnApplyMtu) { $script:BtnApplyMtu.IsEnabled = $true }
        $script:ConnBox.Text = "Largest clean payload: $best bytes.`r`nSuggested MTU: $($best + 28) (payload + 28 bytes of header).`r`nPress Apply MTU to use it."
    } else {
        $script:ConnBox.Text = 'No clean reply at any test size. The link may block ping or need a smaller MTU.'
    }
}

function Trace-Route {
    if (-not $script:ConnBox) { return }
    $script:ConnBox.Text = 'Tracing the path to 1.1.1.1... this can take 15 seconds.'
    $script:Status.Text = 'Trace route running...'
    DoEvents
    $job = Start-Job -ScriptBlock { tracert -d -h 12 -w 700 1.1.1.1 2>&1 | Out-String }
    while ($job.State -eq 'Running') {
        DoEvents
        Start-Sleep -Milliseconds 250
    }
    $out = Receive-Job $job -ErrorAction SilentlyContinue
    Remove-Job $job -Force -ErrorAction SilentlyContinue
    $script:ConnBox.Text = "$out".Trim()
    $script:Status.Text = 'Ready.'
    Write-Log 'Trace route to 1.1.1.1 finished.'
}

function Set-DnsPreset {
    param([string]$Primary, [string]$Secondary, [string]$Primary6 = '', [string]$Secondary6 = '')
    $adapters = @(Get-NetAdapter -Physical -ErrorAction Stop | Where-Object { $_.Status -eq 'Up' })
    if ($adapters.Count -eq 0) { throw 'No connected adapter was found.' }
    $list = @($Primary, $Secondary)
    if ($Primary6) { $list += $Primary6 }
    if ($Secondary6) { $list += $Secondary6 }
    foreach ($a in $adapters) {
        Set-DnsClientServerAddress -InterfaceIndex $a.ifIndex -ServerAddresses $list -ErrorAction Stop
    }
    Clear-DnsClientCache
}

function Invoke-DnsBench {
    $script:DnsResults.Children.Clear()
    Add-ResultRow -Panel $script:DnsResults -A 'PROVIDER' -B 'SERVER' -C 'MS' -D '' -E '' -F '' -Color '#5B6472' -Header

    $rows = @()
    Write-Log 'DNS speed test started.'

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $best = $null
    for ($i = 0; $i -lt 3; $i++) {
        $script:Status.Text = "Timing the system DNS ($($i + 1) of 3)"
        DoEvents
        $probe = 'pulse-' + [guid]::NewGuid().ToString('N').Substring(0, 10) + '.com'
        $sw.Restart()
        try { Resolve-DnsName -Name $probe -Type A -DnsOnly -ErrorAction Stop | Out-Null } catch { }
        $sw.Stop()
        if ($null -eq $best -or $sw.ElapsedMilliseconds -lt $best) { $best = $sw.ElapsedMilliseconds }
    }
    if ($null -ne $best) { $rows += [pscustomobject]@{ Name = 'System (current)'; Primary = '(automatic)'; Ms = $best; Current = $true } }

    foreach ($srv in $script:DnsServers) {
        $best = $null
        for ($i = 0; $i -lt 3; $i++) {
            $script:Status.Text = "Timing $($srv.Name) ($($i + 1) of 3)"
            DoEvents
            $probe = 'pulse-' + [guid]::NewGuid().ToString('N').Substring(0, 10) + '.com'
            $sw.Restart()
            try { Resolve-DnsName -Name $probe -Server $srv.Primary -Type A -DnsOnly -QuickTimeout -ErrorAction Stop | Out-Null } catch { }
            $sw.Stop()
            if ($null -eq $best -or $sw.ElapsedMilliseconds -lt $best) { $best = $sw.ElapsedMilliseconds }
        }
        $rows += [pscustomobject]@{ Name = $srv.Name; Primary = $srv.Primary; Ms = $best; Current = $false; Secondary = $srv.Secondary }
    }

    $fastest = $rows | Where-Object { -not $_.Current } | Sort-Object Ms | Select-Object -First 1
    foreach ($row in $rows) {
        $color = if ($row.Ms -lt 60) { 'ok' } elseif ($row.Ms -lt 150) { 'warn' } else { 'danger' }
        Add-ResultRow -Panel $script:DnsResults -A $row.Name -B $row.Primary -C "$($row.Ms) ms" -D '' -E '' -F '' -Color $color
        Write-Log ("  {0} ({1}): {2} ms" -f $row.Name, $row.Primary, $row.Ms)
    }

    $script:FastestDns = $fastest
    if ($fastest) {
        if ($script:BtnUseDns) { $script:BtnUseDns.IsEnabled = $true }
        $foot = New-Object System.Windows.Controls.TextBlock
        $foot.FontSize = 12.5
        $foot.Foreground = Br 'ink2'
        $foot.Margin = [System.Windows.Thickness]::new(0, 8, 0, 0)
        $foot.Text = "Fastest public resolver: $($fastest.Name) at $($fastest.Ms) ms."
        [void]$script:DnsResults.Children.Add($foot)
        Write-Log "Fastest DNS: $($fastest.Name) ($($fastest.Primary)) at $($fastest.Ms) ms."
    }
}

# ---------------------------------------------------------------- games

function Set-AppCompatFlag {
    param([string]$Exe, [string]$Flag)
    $key = 'HKCU:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\AppCompatFlags\Layers'
    $cur = "$(Get-RegValue $key $Exe)"
    $flags = @()
    if ($cur) { $flags = @($cur -split '\s+' | Where-Object { $_ -and $_ -ne '~' }) }
    if ($flags -notcontains $Flag) { $flags += $Flag }
    Set-RegValue $key $Exe ('~ ' + ($flags -join ' ')) -Kind String
}

function Remove-AppCompatFlag {
    param([string]$Exe, [string]$Flag)
    $key = 'HKCU:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\AppCompatFlags\Layers'
    $cur = "$(Get-RegValue $key $Exe)"
    if (-not $cur) { return }
    $flags = @($cur -split '\s+' | Where-Object { $_ -and $_ -ne '~' -and $_ -ne $Flag })
    if ($flags.Count -eq 0) { Remove-RegValue $key $Exe }
    else { Set-RegValue $key $Exe ('~ ' + ($flags -join ' ')) -Kind String }
}

function Find-GameExe {
    param([string]$Folder)
    $bad = @('unins', 'setup', 'vc_redist', 'dxsetup', 'dxwebsetup', 'crash', 'handler', 'easyanticheat', 'eac_', 'battleye', 'beservice', 'dotnet', 'oalinst', 'prereq')
    $best = $null
    foreach ($f in @(Get-ChildItem -LiteralPath $Folder -Filter *.exe -Recurse -Depth 3 -File -ErrorAction SilentlyContinue)) {
        $n = $f.Name.ToLower()
        $skip = $false
        foreach ($b in $bad) { if ($n.Contains($b)) { $skip = $true; break } }
        if ($skip) { continue }
        if (-not $best -or $f.Length -gt $best.Length) { $best = $f }
    }
    if ($best) { return $best.FullName }
    return $null
}

$script:GamesPath = Join-Path $script:Root 'games.json'

function Update-GameDetectCaches {
    $script:CompatFlags = @{}
    $script:GpuPrefs = @{}
    $script:Ifeo = @{}
    # The registry provider takes about 70 ms to open a key that does not exist.
    # The .NET registry calls below return in a few milliseconds.
    try {
        $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('SOFTWARE\Microsoft\Windows NT\CurrentVersion\AppCompatFlags\Layers')
        if ($key) {
            foreach ($n in $key.GetValueNames()) { $script:CompatFlags[$n] = "$($key.GetValue($n))" }
            $key.Dispose()
        }
    } catch { }
    try {
        $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('SOFTWARE\Microsoft\DirectX\UserGpuPreferences')
        if ($key) {
            foreach ($n in $key.GetValueNames()) { $script:GpuPrefs[$n] = "$($key.GetValue($n))" }
            $key.Dispose()
        }
    } catch { }
    $rows = @{}
    foreach ($g in @($script:Games)) {
        if (-not $g.ExeName) { continue }
        $rows[$g.ExeName.ToLower()] = @{ CpuPriorityClass = $null; IoPriority = $null; PagePriority = $null }
    }
    if ($rows.Count -gt 0) {
        try {
            $base = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options')
            if ($base) {
                foreach ($exe in @($base.GetSubKeyNames())) {
                    $key = $exe.ToLower()
                    if (-not $rows.ContainsKey($key)) { continue }
                    $perf = $base.OpenSubKey($exe + '\PerfOptions')
                    if ($perf) {
                        foreach ($n in 'CpuPriorityClass', 'IoPriority', 'PagePriority') {
                            $v = $perf.GetValue($n)
                            if ($null -ne $v) { $rows[$key][$n] = $v }
                        }
                        $perf.Dispose()
                    }
                }
                $base.Dispose()
            }
        } catch { }
    }
    foreach ($g in @($script:Games)) {
        if (-not $g.ExeName) { continue }
        $script:Ifeo[$g.ExeName] = $rows[$g.ExeName.ToLower()]
    }
}

function Save-GameCache {
    try {
        $rows = @(foreach ($g in @($script:Games)) {
            [pscustomobject]@{
                Id = $g.Id; Name = $g.Name; Folder = $g.Folder; Exe = $g.Exe
                ExeName = $g.ExeName; Launcher = $g.Launcher; AppId = $g.AppId
            }
        })
        (ConvertTo-Json -InputObject $rows -Depth 3 -Compress) | Set-Content -LiteralPath $script:GamesPath -Encoding UTF8
    } catch { }
}

function Load-GameCache {
    if (-not (Test-Path -LiteralPath $script:GamesPath)) { return $false }
    if (-not $script:SteamRoot) { $script:SteamRoot = Get-RegValue 'HKCU:\SOFTWARE\Valve\Steam' 'SteamPath' }
    try {
        $list = Get-Content -LiteralPath $script:GamesPath -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json
        $list = @($list | Where-Object { $_.Id -and $_.Name -and $_.Folder -and (Test-Path -LiteralPath $_.Folder) } | ForEach-Object {
            [pscustomobject]@{
                Id = $_.Id; Name = $_.Name; Folder = $_.Folder; Exe = $_.Exe
                ExeName = $_.ExeName; Launcher = $_.Launcher; AppId = $_.AppId
            }
        })
        if ($list.Count -eq 0) { return $false }
        $script:Games = $list
        return $true
    } catch { return $false }
}

function Initialize-Games {
    if (Load-GameCache) {
        Write-Log ("Games loaded from cache: {0}" -f $script:Games.Count)
        try {
            $check = [System.Diagnostics.Stopwatch]::StartNew()
            $newGames = @(Find-NewGames)
            if ($check.ElapsedMilliseconds -gt 250) { Write-Log ("New game check: {0} ms" -f $check.ElapsedMilliseconds) }
            if ($newGames.Count -gt 0) {
                Write-Log ("New game(s) found: {0}" -f (($newGames | ForEach-Object { $_.Name }) -join ', '))
                Show-Toast ("Found {0} new game(s)." -f $newGames.Count)
            }
        } catch {
            Write-Log ('New game check failed: ' + $_.Exception.Message) 'warn'
        }
    } else {
        $script:Games = @(Get-InstalledGames)
        Save-GameCache
        Write-Log ("Games found: {0} ({1})" -f $script:Games.Count, (($script:Games | ForEach-Object { $_.Name }) -join ', '))
    }
    Build-GameTweaks
    Restore-SavedGameTicks
    $script:GamesReady = $true
}

function Get-GameCandidates {
    param([switch]$Fast)
    $list = New-Object System.Collections.ArrayList

    # Steam libraries
    $steam = Get-RegValue 'HKCU:\SOFTWARE\Valve\Steam' 'SteamPath'
    $script:SteamRoot = $steam
    $libs = @()
    if ($steam) {
        $vdf = Join-Path $steam 'steamapps\libraryfolders.vdf'
        if (Test-Path -LiteralPath $vdf) {
            $raw = Get-Content -LiteralPath $vdf -Raw
            foreach ($m in [regex]::Matches($raw, '"path"\s+"([^"]+)"')) {
                $p = $m.Groups[1].Value -replace '\\\\', '\'
                if ($p -match 'steamapps$') { $libs += $p } else { $libs += (Join-Path $p 'steamapps') }
            }
        }
        $libs += (Join-Path $steam 'steamapps')
    } else {
        $libs += 'C:\Program Files (x86)\Steam\steamapps'
    }
    $appMap = @{}
    if (-not $Fast) {
        foreach ($lib in @($libs | Select-Object -Unique)) {
            foreach ($man in @(Get-ChildItem -Path (Join-Path $lib '*.acf') -File -ErrorAction SilentlyContinue)) {
                $txt = Get-Content -LiteralPath $man.FullName -Raw -ErrorAction SilentlyContinue
                if (-not $txt) { continue }
                $aid = if ($txt -match '"appid"\s+"(\d+)"') { $matches[1] } else { $null }
                $dir = if ($txt -match '"installdir"\s+"([^"]+)"') { $matches[1] } else { $null }
                if ($aid -and $dir) { $appMap[$dir.ToLower()] = $aid }
            }
        }
    }
    foreach ($lib in @($libs | Select-Object -Unique)) {
        $common = Join-Path $lib 'common'
        if (-not (Test-Path -LiteralPath $common)) { continue }
        foreach ($d in @(Get-ChildItem -LiteralPath $common -Directory -ErrorAction SilentlyContinue)) {
            [void]$list.Add([pscustomobject]@{
                Name = $d.Name; Folder = $d.FullName; Launcher = 'Steam'; AppId = "$($appMap[$d.Name.ToLower()])"; Library = $lib
            })
        }
    }

    # Epic
    $epic = 'C:\ProgramData\Epic\EpicGamesLauncher\Data\Manifests'
    if (Test-Path -LiteralPath $epic) {
        foreach ($f in @(Get-ChildItem -LiteralPath $epic -Filter *.item -File -ErrorAction SilentlyContinue)) {
            try {
                $j = Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
                if ($j.DisplayName -and $j.InstallLocation) {
                    [void]$list.Add([pscustomobject]@{
                        Name = $j.DisplayName; Folder = $j.InstallLocation; Launcher = 'Epic'; AppId = ''
                    })
                }
            } catch { }
        }
    }

    # Roblox
    $rl = Join-Path $env:LOCALAPPDATA 'Roblox\Versions'
    if (Test-Path -LiteralPath $rl) {
        foreach ($d in @(Get-ChildItem -LiteralPath $rl -Directory -ErrorAction SilentlyContinue)) {
            if (Test-Path -LiteralPath (Join-Path $d.FullName 'RobloxPlayerBeta.exe')) {
                [void]$list.Add([pscustomobject]@{
                    Name = 'Roblox'; Folder = $d.FullName; Launcher = 'Roblox'; AppId = ''
                })
            }
        }
    }
    return @($list)
}

function Get-SteamAppId {
    param([string]$Library, [string]$Name)
    foreach ($man in @(Get-ChildItem -LiteralPath $Library -Filter *.acf -File -ErrorAction SilentlyContinue)) {
        $txt = Get-Content -LiteralPath $man.FullName -Raw -ErrorAction SilentlyContinue
        if (-not $txt) { continue }
        $dir = if ($txt -match '"installdir"\s+"([^"]+)"') { $matches[1] } else { $null }
        if ($dir -ne $Name) { continue }
        if ($txt -match '"appid"\s+"(\d+)"') { return $matches[1] }
    }
    return ''
}

function Find-NewGames {
    $knownFolders = @{}
    $knownIds = @{}
    foreach ($g in @($script:Games)) {
        $folder = "$($g.Folder)".TrimEnd('\')
        $knownFolders[$folder.ToLower()] = $true
        $knownIds["$($g.Id)"] = $true
    }
    $added = New-Object System.Collections.ArrayList
    $candidates = @(Get-GameCandidates -Fast) + @(Get-GameScanCandidates -WaitMs 1500)
    foreach ($c in $candidates) {
        $folder = "$($c.Folder)"
        if (-not $folder -or -not (Test-Path -LiteralPath $folder)) { continue }
        try { $folder = [System.IO.Path]::GetFullPath($folder).TrimEnd('\') } catch { continue }
        if ($knownFolders.ContainsKey($folder.ToLower())) { continue }
        $id = ("$($c.Name)" -replace '[^a-zA-Z0-9]', '').ToLower()
        if (-not $id -or $script:GameBlocklist -contains $id -or $knownIds.ContainsKey($id)) { continue }
        $exe = Find-GameExe -Folder $folder
        if (-not $exe) { continue }
        $appId = "$($c.AppId)"
        if (-not $appId -and $c.Launcher -eq 'Steam' -and $c.Library) { $appId = Get-SteamAppId -Library $c.Library -Name $c.Name }
        $knownFolders[$folder.ToLower()] = $true
        $knownIds[$id] = $true
        [void]$added.Add([pscustomobject]@{
            Id = $id; Name = "$($c.Name)"; Folder = $folder; Exe = $exe
            ExeName = (Split-Path -Leaf $exe); Launcher = "$($c.Launcher)"; AppId = $appId
        })
    }
    if ($added.Count -gt 0) {
        $script:Games = @($script:Games) + @($added)
        Save-GameCache
    }
    return @($added)
}

function Get-InstalledGames {
    $found = New-Object System.Collections.ArrayList
    $seen = @{}

    function Add-Found {
        param([string]$Name, [string]$Folder, [string]$Launcher, [string]$AppId = '')
        if (-not $Name -or -not $Folder) { return }
        if (-not (Test-Path -LiteralPath $Folder)) { return }
        $key = ($Name -replace '[^a-zA-Z0-9]', '').ToLower()
        if (-not $key) { return }
        if ($script:GameBlocklist -contains $key) { return }
        if ($seen.ContainsKey($key)) { return }
        $exe = Find-GameExe -Folder $Folder
        if (-not $exe) { return }
        $seen[$key] = $true
        [void]$found.Add([pscustomobject]@{
            Id       = $key
            Name     = $Name
            Folder   = (Resolve-Path -LiteralPath $Folder).Path
            Exe      = $exe
            ExeName  = (Split-Path -Leaf $exe)
            Launcher = $Launcher
            AppId    = $AppId
        })
    }

    foreach ($c in @(Get-GameCandidates)) {
        Add-Found -Name $c.Name -Folder $c.Folder -Launcher $c.Launcher -AppId "$($c.AppId)"
    }

    foreach ($c in @(Get-GameScanCandidates)) {
        Add-Found -Name $c.Name -Folder $c.Folder -Launcher $c.Launcher -AppId "$($c.AppId)"
    }

    return @($found | Sort-Object Name)
}

function Build-GameTweaks {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $list = New-Object System.Collections.ArrayList
    foreach ($g in $script:Games) {
        foreach ($opt in $script:GameOptions) {
            $t = [pscustomobject]@{
                Id = ("game|{0}|{1}" -f $g.Id, $opt.Id)
                Name = ("{0} - {1}" -f $opt.Name, $g.Name)
                Cat = 'Games'
                Desc = $opt.Desc
                Risk = $opt.Risk
                Exp = [bool]$opt.Exp
                OneShot = $false
                Note = ''
                Game = $g
                Option = $opt
                Detect = { param($x) & $x.Option.Detect $x.Game }
                Apply = { param($x) & $x.Option.Apply $x.Game }
                Undo = { param($x) & $x.Option.Undo $x.Game }
            }
            [void]$list.Add($t)
        }
    }
    $script:GameTweaks = @($list)
    $script:Active = @($script:Tweaks) + @($script:GameTweaks)
    Update-GameDetectCaches
    if ($sw.ElapsedMilliseconds -gt 250) { Write-Log ("Game tweaks: {0} ms" -f $sw.ElapsedMilliseconds) }
}

function New-GameCard {
    param($g)
    $card = New-Object System.Windows.Controls.Border
    $card.Style = $window.FindResource('Card')
    $card.Padding = [System.Windows.Thickness]::new(14, 13, 16, 13)
    $card.Margin = [System.Windows.Thickness]::new(0, 0, 0, 10)

    $outer = New-Object System.Windows.Controls.Grid
    $oc0 = New-Object System.Windows.Controls.ColumnDefinition
    $oc0.Width = [System.Windows.GridLength]::Auto
    $oc1 = New-Object System.Windows.Controls.ColumnDefinition
    $oc1.Width = [System.Windows.GridLength]::new(1, [System.Windows.GridUnitType]::Star)
    [void]$outer.ColumnDefinitions.Add($oc0)
    [void]$outer.ColumnDefinitions.Add($oc1)

    $artBox = New-Object System.Windows.Controls.Border
    $artBox.Width = 68
    $artBox.Height = 102
    $artBox.ClipToBounds = $true
    $artBox.CornerRadius = [System.Windows.CornerRadius]::new(6)
    $artBox.Background = Br 'bg0'
    $artBox.BorderBrush = Br 'line'
    $artBox.BorderThickness = [System.Windows.Thickness]::new(1)
    $artBox.Margin = [System.Windows.Thickness]::new(0, 0, 14, 0)
    $artBox.VerticalAlignment = 'Top'
    $art = $null
    try { $art = Get-GameArt $g } catch { }
    if ($art) {
        $img = New-Object System.Windows.Controls.Image
        $img.Source = $art
        [System.Windows.Media.RenderOptions]::SetBitmapScalingMode($img, [System.Windows.Media.BitmapScalingMode]::HighQuality)
        $kind = if ($g.PSObject.Properties.Name -contains 'ArtKind') { $g.ArtKind } else { 'cover' }
        if ($kind -eq 'icon') {
            $img.Stretch = 'None'
            $img.HorizontalAlignment = 'Center'
            $img.VerticalAlignment = 'Center'
            $tile = New-Object System.Windows.Controls.Grid
            $mono = New-Object System.Windows.Controls.TextBlock
            $mono.Text = $g.Name.Substring(0, 1).ToUpper()
            $mono.FontFamily = New-Object System.Windows.Media.FontFamily $script:FDisplay
            $mono.FontSize = 54
            $mono.Foreground = Br 'line2'
            $mono.HorizontalAlignment = 'Center'
            $mono.VerticalAlignment = 'Center'
            [void]$tile.Children.Add($mono)
            [void]$tile.Children.Add($img)
            $artBox.Child = $tile
            $art = $null
        } elseif ($kind -eq 'wide') {
            $img.Stretch = 'Uniform'
            $img.Margin = [System.Windows.Thickness]::new(2)
        } else {
            $img.Stretch = 'UniformToFill'
            $img.ClipToBounds = $true
        }
        if ($art) { $artBox.Child = $img }
    } else {
        $letter = New-Object System.Windows.Controls.TextBlock
        $letter.Text = $g.Name.Substring(0, 1).ToUpper()
        $letter.FontFamily = New-Object System.Windows.Media.FontFamily $script:FDisplay
        $letter.FontSize = 28
        $letter.FontWeight = 'SemiBold'
        $letter.Foreground = Br 'accent'
        $letter.HorizontalAlignment = 'Center'
        $letter.VerticalAlignment = 'Center'
        $artBox.Child = $letter
    }
    [void]$outer.Children.Add($artBox)

    $col = New-Object System.Windows.Controls.StackPanel

    $title = New-Object System.Windows.Controls.TextBlock
    $title.Text = $g.Name
    $title.FontSize = 16
    $title.FontWeight = 'SemiBold'
    $title.Foreground = Br 'ink'
    [void]$col.Children.Add($title)

    $sub = New-Object System.Windows.Controls.TextBlock
    $sub.Text = '{0}   |   {1}' -f $g.Launcher, $g.ExeName
    $sub.FontSize = 12
    $sub.Foreground = Br 'ink3'
    $sub.Margin = [System.Windows.Thickness]::new(0, 2, 0, 0)
    [void]$col.Children.Add($sub)

    $path = New-Object System.Windows.Controls.TextBlock
    $path.Text = $g.Folder
    $path.FontFamily = New-Object System.Windows.Media.FontFamily $script:FMono
    $path.FontSize = 11
    $path.Foreground = Br 'ink3'
    $path.Opacity = 0.75
    $path.TextTrimming = 'CharacterEllipsis'
    $path.MaxWidth = 640
    $path.HorizontalAlignment = 'Left'
    $path.ToolTip = $g.Folder
    [void]$col.Children.Add($path)

    $srow = New-Object System.Windows.Controls.StackPanel
    $srow.Orientation = 'Horizontal'
    $srow.Margin = [System.Windows.Thickness]::new(0, 13, 0, 0)
    $slabel = New-Object System.Windows.Controls.TextBlock
    $slabel.Text = 'Speed level'
    $slabel.FontSize = 12.5
    $slabel.Foreground = Br 'ink3'
    $slabel.VerticalAlignment = 'Center'
    $slabel.Margin = [System.Windows.Thickness]::new(0, 0, 12, 0)
    [void]$srow.Children.Add($slabel)

    $slider = New-Object System.Windows.Controls.Slider
    $slider.Style = $window.FindResource('LevelSlider')
    $slider.Minimum = 0
    $slider.Maximum = 100
    $slider.Width = 220
    $slider.TickFrequency = 5
    $slider.IsSnapToTickEnabled = $true
    $slider.VerticalAlignment = 'Center'
    $slider.Tag = $g.Id
    $slider.ToolTip = '0 keeps Windows as it is. Each step selects the options above its level.'
    [void]$srow.Children.Add($slider)

    $sval = New-Object System.Windows.Controls.TextBlock
    $sval.Text = 'off'
    $sval.FontFamily = New-Object System.Windows.Media.FontFamily $script:FMono
    $sval.FontSize = 12
    $sval.Foreground = Br 'accent'
    $sval.VerticalAlignment = 'Center'
    $sval.Margin = [System.Windows.Thickness]::new(12, 0, 0, 0)
    [void]$srow.Children.Add($sval)
    $script:GameSelLabels[$g.Id] = $sval
    $script:GameSliders[$g.Id] = $slider
    [void]$col.Children.Add($srow)

    $hint = New-Object System.Windows.Controls.TextBlock
    $hint.Text = 'left keeps quality    |    right selects more of the nine options'
    $hint.FontSize = 11.5
    $hint.Foreground = Br 'ink3'
    $hint.Opacity = 0.8
    [void]$col.Children.Add($hint)

    $row = New-Object System.Windows.Controls.WrapPanel
    $row.Margin = [System.Windows.Thickness]::new(0, 11, 0, 0)
    $applied = 0
    $checks = @{}
    foreach ($opt in $script:GameOptions) {
        $t = $script:GameTweaks | Where-Object { $_.Game.Id -eq $g.Id -and $_.Option.Id -eq $opt.Id } | Select-Object -First 1
        if (-not $t) { continue }
        $isOn = Get-AppliedState $t
        $script:Applied[$t.Id] = $isOn
        if ($isOn) { $applied++ }

        $cb = New-Object System.Windows.Controls.CheckBox
        $cb.Style = $window.FindResource('CheckRow')
        $cb.Content = if ($opt.Exp) { '{0} (exp)' -f $opt.Name } else { $opt.Name }
        $cb.ToolTip = $opt.Desc
        $cb.Tag = $t
        $cb.IsChecked = [bool]$script:State[$t.Id]
        if ($isOn) { $cb.IsEnabled = $false }

        $cb.Add_Checked({
            param($s, $e)
            $script:State[$s.Tag.Id] = $true
            Update-SelectionCounter
        })
        $cb.Add_Unchecked({
            param($s, $e)
            $script:State[$s.Tag.Id] = $false
            Update-SelectionCounter
        })
        $checks[$opt.Id] = $cb
        [void]$row.Children.Add($cb)
    }
    $script:GameChecks[$g.Id] = $checks
    [void]$col.Children.Add($row)

    $slider.Add_ValueChanged({
        param($s, $e)
        if ($script:SliderGuard) { return }
        $script:SliderGuard = $true
        $gid = $s.Tag
        $val = [int]$s.Value
        $lbl = $script:GameSelLabels[$gid]
        if ($lbl) {
            $lbl.Text = if ($val -le 0) { 'off' } elseif ($val -lt 45) { 'light' } elseif ($val -lt 75) { 'balanced' } elseif ($val -lt 95) { 'fast' } else { 'max' }
        }
        $box = $script:GameChecks[$gid]
        foreach ($opt in $script:GameOptions) {
            $cb = $box[$opt.Id]
            if (-not $cb -or -not $cb.IsEnabled) { continue }
            $want = ([int]$opt.Level -le $val)
            if ($cb.IsChecked -ne $want) { $cb.IsChecked = $want }
        }
        Update-SelectionCounter
        $script:SliderGuard = $false
    })

    $foot = New-Object System.Windows.Controls.StackPanel
    $foot.Orientation = 'Horizontal'
    $foot.Margin = [System.Windows.Thickness]::new(0, 4, 0, 0)
    $open = New-Object System.Windows.Controls.Button
    $open.Content = 'Open game folder'
    $open.Style = $window.FindResource('Flat')
    $open.Padding = [System.Windows.Thickness]::new(10, 4, 10, 4)
    $open.FontSize = 12
    $open.Tag = $g.Folder
    $open.Add_Click({ param($s, $e) Start-Process explorer.exe $s.Tag })
    [void]$foot.Children.Add($open)

    $state = New-Object System.Windows.Controls.TextBlock
    $state.Text = '{0} of {1} options on' -f $applied, $script:GameOptions.Count
    $state.FontFamily = New-Object System.Windows.Media.FontFamily $script:FMono
    $state.FontSize = 11.5
    $state.Foreground = if ($applied -gt 0) { Br 'ok' } else { Br 'ink3' }
    $state.VerticalAlignment = 'Center'
    $state.Margin = [System.Windows.Thickness]::new(12, 0, 0, 0)
    [void]$foot.Children.Add($state)
    [void]$col.Children.Add($foot)

    [System.Windows.Controls.Grid]::SetColumn($col, 1)
    [void]$outer.Children.Add($col)
    $card.Child = $outer
    return $card
}

function Get-GameArt {
    param($g)
    if ($g.PSObject.Properties.Name -contains 'Art' -and $g.Art) { return $g.Art }
    $src = $null
    $kind = 'cover'
    if ($g.AppId -and $script:SteamRoot) {
        $base = Join-Path $script:SteamRoot ('appcache\librarycache\' + $g.AppId)
        foreach ($n in 'library_600x900.jpg', 'library_600x900_2x.jpg', 'header.jpg', 'library_header.jpg', 'library_hero.jpg') {
            $p = Join-Path $base $n
            if (Test-Path -LiteralPath $p) {
                $src = $p
                if ($n -notlike 'library_600x900*') { $kind = 'wide' }
                break
            }
        }
    }
    if (-not $src -and $g.Exe -and (Test-Path -LiteralPath $g.Exe)) {
        $kind = 'icon'
        try {
            Add-Type -AssemblyName System.Drawing
            $ico = [System.Drawing.Icon]::ExtractAssociatedIcon($g.Exe)
            if ($ico) {
                $bmp = $ico.ToBitmap()
                $tmp = Join-Path $env:TEMP ('pulse-art-{0}.png' -f $g.Id)
                $bmp.Save($tmp, [System.Drawing.Imaging.ImageFormat]::Png)
                $bmp.Dispose()
                $src = $tmp
            }
        } catch { }
    }
    if (-not $src) { return $null }
    try {
        $img = New-Object System.Windows.Media.Imaging.BitmapImage
        $img.BeginInit()
        $img.CacheOption = 'OnLoad'
        if ($kind -ne 'icon') { $img.DecodePixelWidth = 168 }
        $img.UriSource = [Uri]$src
        $img.EndInit()
        $img.Freeze()
        $g | Add-Member -NotePropertyName Art -NotePropertyValue $img -Force
        $g | Add-Member -NotePropertyName ArtKind -NotePropertyValue $kind -Force
        if ($src -like (Join-Path $env:TEMP 'pulse-art-*')) { Remove-Item -LiteralPath $src -Force -ErrorAction SilentlyContinue }
        return $img
    } catch { return $null }
}

function Show-Games {
    Begin-ListBuild

    $head = New-Object System.Windows.Controls.StackPanel
    $head.Margin = [System.Windows.Thickness]::new(0, 0, 0, 4)

    $d = New-Object System.Windows.Controls.TextBlock
    $d.Text = 'Games come from Steam, Epic, Ubisoft, Roblox and the Windows app list. These are Windows settings that help a game run. The graphics options inside a game are not touched.'
    $d.FontSize = 13
    $d.Foreground = Br 'ink3'
    $d.TextWrapping = 'Wrap'
    $d.Margin = [System.Windows.Thickness]::new(0, 2, 0, 0)
    [void]$head.Children.Add($d)

    $row = New-Object System.Windows.Controls.StackPanel
    $row.Orientation = 'Horizontal'
    $row.Margin = [System.Windows.Thickness]::new(0, 12, 0, 8)

    $rescan = New-Object System.Windows.Controls.Button
    $rescan.Content = 'Rescan games'
    $rescan.Style = $window.FindResource('Flat')
    $rescan.Margin = [System.Windows.Thickness]::new(0, 0, 8, 0)
    $rescan.Add_Click({
        if ($script:Busy) { return }
        $script:Busy = $true
        $script:Status.Text = 'Scanning for games...'
        DoEvents
        try {
            $script:Games = @(Get-InstalledGames)
            Save-GameCache
            Build-GameTweaks
            Reset-DetectCache
            Write-Log ('Game scan found {0} game(s).' -f $script:Games.Count)
            Show-Toast ("Found {0} games." -f $script:Games.Count)
        } catch {
            Write-Log ('Game scan failed: ' + $_.Exception.Message) 'error'
            Show-Toast 'The game scan failed. See the log.' 'danger'
        }
        $script:Busy = $false
        $script:Status.Text = 'Ready.'
        Update-Chrome
        Show-Games
    })
    [void]$row.Children.Add($rescan)

    $addBtn = New-Object System.Windows.Controls.Button
    $addBtn.Content = 'Add a game .exe'
    $addBtn.Style = $window.FindResource('Flat')
    $addBtn.Add_Click({
        Add-Type -AssemblyName System.Windows.Forms
        $dlg = New-Object System.Windows.Forms.OpenFileDialog
        $dlg.Filter = 'Programs (*.exe)|*.exe'
        $dlg.Title = 'Pick the game program'
        if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
        $exe = $dlg.FileName
        $name = [System.IO.Path]::GetFileNameWithoutExtension($exe)
        $folder = Split-Path -Parent $exe
        $id = ($name -replace '[^a-zA-Z0-9]', '').ToLower()
        if (@($script:Games | Where-Object { $_.Id -eq $id }).Count -gt 0) {
            Show-Toast "$name is already in the list." 'warn'
            return
        }
        $script:Games = @($script:Games) + [pscustomobject]@{
            Id = $id; Name = $name; Folder = $folder; Exe = $exe; ExeName = (Split-Path -Leaf $exe); Launcher = 'Added by you'
        }
        Save-GameCache
        Build-GameTweaks
        Write-Log "Added game: $name"
        Update-Chrome
        Show-Games
    })
    [void]$row.Children.Add($addBtn)
    [void]$head.Children.Add($row)

    [void]$script:ListPanel.Children.Add((New-RuleHeader 'Games' @($script:Games).Count))
    [void]$script:ListPanel.Children.Add($head)

    if (@($script:Games).Count -eq 0) {
        $empty = New-Object System.Windows.Controls.Border
        $empty.Style = $window.FindResource('Card')
        $empty.Padding = [System.Windows.Thickness]::new(22, 18, 22, 18)
        $empty.Margin = [System.Windows.Thickness]::new(0, 8, 0, 0)
        $es = New-Object System.Windows.Controls.StackPanel
        $e1 = New-Object System.Windows.Controls.TextBlock
        $e1.Text = 'No games were found.'
        $e1.FontSize = 15
        $e1.FontWeight = 'SemiBold'
        $e1.Foreground = Br 'ink'
        $e2 = New-Object System.Windows.Controls.TextBlock
        $e2.Text = 'Install a game through Steam or Epic and press Rescan games, or point this app at the game program with Add a game .exe.'
        $e2.FontSize = 13
        $e2.Foreground = Br 'ink3'
        $e2.TextWrapping = 'Wrap'
        $e2.Margin = [System.Windows.Thickness]::new(0, 6, 0, 0)
        [void]$es.Children.Add($e1)
        [void]$es.Children.Add($e2)
        $empty.Child = $es
        [void]$script:ListPanel.Children.Add($empty)
        Update-SelectionCounter
        return
    }

    Prepare-ListState $script:GameTweaks
    foreach ($g in $script:Games) { Queue-ListEntry -Kind 'game' -Value $g }
    Start-ListBuild -Games
}

# ---------------------------------------------------------------- apps and live graph

$script:AppCatalog = @(
    [pscustomobject]@{ Group = 'AI'; Name = 'ChatGPT'; Id = 'OpenAI.ChatGPT'; Desc = 'OpenAI desktop app for chat, files and images.' }
    [pscustomobject]@{ Group = 'AI'; Name = 'Claude'; Id = 'Anthropic.Claude'; Desc = 'Anthropic desktop app for Claude chats and files.' }
    [pscustomobject]@{ Group = 'AI'; Name = 'Microsoft Copilot'; Id = 'Microsoft.Copilot'; Desc = 'Microsoft AI assistant for Windows and the web.' }
    [pscustomobject]@{ Group = 'AI'; Name = 'Perplexity Comet'; Id = 'Perplexity.Comet'; Desc = 'Perplexity AI browser with cited answers and search.' }
    [pscustomobject]@{ Group = 'AI'; Name = 'Ollama'; Id = 'Ollama.Ollama'; Desc = 'Run local models with a simple command and API.' }
    [pscustomobject]@{ Group = 'AI'; Name = 'LM Studio'; Id = 'ElementLabs.LMStudio'; Desc = 'Desktop app to download and run local language models.' }
    [pscustomobject]@{ Group = 'AI'; Name = 'GPT4All'; Id = 'nomic.gpt4all'; Desc = 'Private local chat with open models on your PC.' }
    [pscustomobject]@{ Group = 'AI'; Name = 'Jan'; Id = 'Jan.Jan'; Desc = 'Open source desktop chat for local and remote models.' }
    [pscustomobject]@{ Group = 'AI'; Name = 'Chatbox'; Id = 'Bin-Huang.Chatbox'; Desc = 'Desktop client for many AI model providers.' }
    [pscustomobject]@{ Group = 'AI'; Name = 'Cherry Studio'; Id = 'kangfenmao.CherryStudio'; Desc = 'Desktop AI client for multiple providers and local models.' }
    [pscustomobject]@{ Group = 'AI'; Name = 'Msty'; Id = 'CloudStack.Msty'; Desc = 'Desktop chat that can use local and online models together.' }
    [pscustomobject]@{ Group = 'AI'; Name = 'Cursor'; Id = 'Anysphere.Cursor'; Desc = 'AI-first code editor built on VS Code.' }
    [pscustomobject]@{ Group = 'AI'; Name = 'ComfyUI'; Id = 'Comfy.ComfyUI-Desktop'; Desc = 'Node-based desktop editor for AI image generation.' }
    [pscustomobject]@{ Group = 'AI'; Name = 'Pinokio'; Id = 'pinokiocomputer.pinokio'; Desc = 'One-click installer and launcher for AI tools.' }
    [pscustomobject]@{ Group = 'AI'; Name = 'llama.cpp'; Id = 'ggml.llamacpp'; Desc = 'Fast local inference for GGUF language models.' }
    [pscustomobject]@{ Group = 'AI'; Name = 'Open WebUI'; Id = 'OpenWebUI.OpenWebUI'; Desc = 'Self-hosted chat interface for local and remote models.' }
    [pscustomobject]@{ Group = 'AI'; Name = 'Khoj'; Id = 'Khoj.Khoj'; Desc = 'AI second brain for notes, documents and the web.' }
    [pscustomobject]@{ Group = 'AI'; Name = 'NVIDIA Personal AI Router'; Id = 'Nvidia.PAIR'; Desc = 'NVIDIA tool that routes requests between local AI models.' }
    [pscustomobject]@{ Group = 'Browsers'; Name = 'Google Chrome'; Id = 'Google.Chrome'; Desc = 'Fast, widely supported browser with a large extension library.' }
    [pscustomobject]@{ Group = 'Browsers'; Name = 'Mozilla Firefox'; Id = 'Mozilla.Firefox'; Desc = 'Independent browser with strong privacy controls.' }
    [pscustomobject]@{ Group = 'Browsers'; Name = 'Brave'; Id = 'Brave.Brave'; Desc = 'Chromium browser that blocks ads and trackers by default.' }
    [pscustomobject]@{ Group = 'Browsers'; Name = 'Opera'; Id = 'Opera.Opera'; Desc = 'Chromium browser with a built-in ad blocker and free VPN.' }
    [pscustomobject]@{ Group = 'Browsers'; Name = 'Vivaldi'; Id = 'Vivaldi.Vivaldi'; Desc = 'Customizable Chromium browser for power users.' }
    [pscustomobject]@{ Group = 'Browsers'; Name = 'Tor Browser'; Id = 'TorProject.TorBrowser'; Desc = 'Private browser that sends traffic through the Tor network.' }
    [pscustomobject]@{ Group = 'Browsers'; Name = 'LibreWolf'; Id = 'LibreWolf.LibreWolf'; Desc = 'Privacy-focused Firefox fork with tracking protection.' }
    [pscustomobject]@{ Group = 'Browsers'; Name = 'DuckDuckGo'; Id = 'DuckDuckGo.DesktopBrowser'; Desc = 'Private browser from DuckDuckGo with tracker blocking.' }
    [pscustomobject]@{ Group = 'Development'; Name = 'Visual Studio Code'; Id = 'Microsoft.VisualStudioCode'; Desc = 'Code editor with extensions for most languages.' }
    [pscustomobject]@{ Group = 'Development'; Name = 'Git'; Id = 'Git.Git'; Desc = 'Version control for source code. Includes Git Bash.' }
    [pscustomobject]@{ Group = 'Development'; Name = 'Python 3.12'; Id = 'Python.Python.3.12'; Desc = 'Python runtime, pip and the standard library.' }
    [pscustomobject]@{ Group = 'Development'; Name = 'Node.js LTS'; Id = 'OpenJS.NodeJS.LTS'; Desc = 'Long-term support Node.js runtime and npm.' }
    [pscustomobject]@{ Group = 'Development'; Name = 'PowerShell 7'; Id = 'Microsoft.PowerShell'; Desc = 'The current PowerShell, side by side with Windows PowerShell.' }
    [pscustomobject]@{ Group = 'Development'; Name = 'Windows Terminal'; Id = 'Microsoft.WindowsTerminal'; Desc = 'Tabbed terminal for PowerShell, Command Prompt and WSL.' }
    [pscustomobject]@{ Group = 'Development'; Name = 'GitHub Desktop'; Id = 'GitHub.GitHubDesktop'; Desc = 'Desktop client for Git and GitHub repositories.' }
    [pscustomobject]@{ Group = 'Development'; Name = 'Docker Desktop'; Id = 'Docker.DockerDesktop'; Desc = 'Run containers and Linux tools on Windows.' }
    [pscustomobject]@{ Group = 'Development'; Name = 'Postman'; Id = 'Postman.Postman'; Desc = 'Test and document HTTP APIs from a desktop app.' }
    [pscustomobject]@{ Group = 'Development'; Name = 'Insomnia'; Id = 'Insomnia.Insomnia'; Desc = 'REST and GraphQL client for API testing.' }
    [pscustomobject]@{ Group = 'Development'; Name = 'JetBrains Toolbox'; Id = 'JetBrains.Toolbox'; Desc = 'Install and update JetBrains developer tools.' }
    [pscustomobject]@{ Group = 'Development'; Name = 'Android Studio'; Id = 'Google.AndroidStudio'; Desc = 'Official IDE for Android app development.' }
    [pscustomobject]@{ Group = 'Development'; Name = 'Unity Hub'; Id = 'Unity.UnityHub'; Desc = 'Manage Unity editor versions and projects.' }
    [pscustomobject]@{ Group = 'Development'; Name = 'Sublime Text 4'; Id = 'SublimeHQ.SublimeText.4'; Desc = 'Fast text editor with a large plugin ecosystem.' }
    [pscustomobject]@{ Group = 'Development'; Name = 'Neovim'; Id = 'Neovim.Neovim'; Desc = 'Terminal text editor with modern defaults and plugins.' }
    [pscustomobject]@{ Group = 'Development'; Name = 'WinMerge'; Id = 'WinMerge.WinMerge'; Desc = 'Compare and merge files and folders.' }
    [pscustomobject]@{ Group = 'Development'; Name = 'Temurin JDK 21'; Id = 'EclipseAdoptium.Temurin.21.JDK'; Desc = 'Open Java Development Kit 21 from Eclipse Adoptium.' }
    [pscustomobject]@{ Group = 'Development'; Name = 'Go'; Id = 'GoLang.Go'; Desc = 'Go programming language toolchain.' }
    [pscustomobject]@{ Group = 'Development'; Name = 'Rustup'; Id = 'Rustlang.Rustup'; Desc = 'Install and update the Rust toolchain.' }
    [pscustomobject]@{ Group = 'Development'; Name = '.NET SDK 8'; Id = 'Microsoft.DotNet.SDK.8'; Desc = 'Build and run .NET 8 apps.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = '7-Zip'; Id = '7zip.7zip'; Desc = 'Archive tool for zip, 7z, tar and many other formats.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'Notepad++'; Id = 'Notepad++.Notepad++'; Desc = 'Light text editor with syntax highlight and search.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'PowerToys'; Id = 'Microsoft.PowerToys'; Desc = 'Microsoft utilities: FancyZones, PowerRename, Run and more.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'ShareX'; Id = 'ShareX.ShareX'; Desc = 'Screen capture, recording and file sharing.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'Rufus'; Id = 'Rufus.Rufus'; Desc = 'Write a bootable USB drive from an ISO.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'Bitwarden'; Id = 'Bitwarden.Bitwarden'; Desc = 'Open source password manager with a desktop app.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'WireGuard'; Id = 'WireGuard.WireGuard'; Desc = 'Simple VPN client for WireGuard tunnels.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'qBittorrent'; Id = 'qBittorrent.qBittorrent'; Desc = 'Open source BitTorrent client with no ads.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'Everything'; Id = 'voidtools.Everything'; Desc = 'Instant file search across local drives.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'TreeSize Free'; Id = 'JAMSoftware.TreeSize.Free'; Desc = 'Show what uses space on a drive.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'Revo Uninstaller'; Id = 'RevoUninstaller.RevoUninstaller'; Desc = 'Remove apps and leftover files.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'CrystalDiskInfo'; Id = 'CrystalDewWorld.CrystalDiskInfo'; Desc = 'Read drive health, temperature and SMART data.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'HWiNFO'; Id = 'REALiX.HWiNFO'; Desc = 'Detailed hardware sensors and system information.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'CPU-Z'; Id = 'CPUID.CPU-Z'; Desc = 'Read CPU, memory and motherboard details.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'FanControl'; Id = 'Rem0o.FanControl'; Desc = 'Control fan curves for supported hardware.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'Ventoy'; Id = 'Ventoy.Ventoy'; Desc = 'Boot ISO files from a USB drive without reformatting.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'balenaEtcher'; Id = 'Balena.Etcher'; Desc = 'Write ISO images to USB drives and SD cards.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'Sysinternals Suite'; Id = 'Microsoft.Sysinternals.Suite'; Desc = 'Microsoft tools for processes, disks and Windows internals.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'QuickLook'; Id = 'QL-Win.QuickLook'; Desc = 'Preview files in Explorer with the space bar.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'Flow Launcher'; Id = 'Flow-Launcher.Flow-Launcher'; Desc = 'Keyboard launcher and search for Windows.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'AutoHotkey'; Id = 'AutoHotkey.AutoHotkey'; Desc = 'Automate Windows tasks with scripts.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'WinDirStat'; Id = 'WinDirStat.WinDirStat'; Desc = 'Show disk use as a visual map.' }
    [pscustomobject]@{ Group = 'Media'; Name = 'VLC'; Id = 'VideoLAN.VLC'; Desc = 'Plays almost every video and audio format.' }
    [pscustomobject]@{ Group = 'Media'; Name = 'OBS Studio'; Id = 'OBSProject.OBSStudio'; Desc = 'Screen recording and live streaming.' }
    [pscustomobject]@{ Group = 'Media'; Name = 'GIMP'; Id = 'GIMP.GIMP'; Desc = 'Open source image editor for photos and graphics.' }
    [pscustomobject]@{ Group = 'Media'; Name = 'LibreOffice'; Id = 'TheDocumentFoundation.LibreOffice'; Desc = 'Writer, Calc, Impress and the rest of the office suite.' }
    [pscustomobject]@{ Group = 'Media'; Name = 'Spotify'; Id = 'Spotify.Spotify'; Desc = 'Music and podcast player.' }
    [pscustomobject]@{ Group = 'Media'; Name = 'Krita'; Id = 'KDE.Krita'; Desc = 'Digital painting and illustration app.' }
    [pscustomobject]@{ Group = 'Media'; Name = 'Audacity'; Id = 'Audacity.Audacity'; Desc = 'Record and edit audio.' }
    [pscustomobject]@{ Group = 'Media'; Name = 'HandBrake'; Id = 'HandBrake.HandBrake'; Desc = 'Convert video files for devices and the web.' }
    [pscustomobject]@{ Group = 'Media'; Name = 'Blender'; Id = 'BlenderFoundation.Blender'; Desc = '3D modeling, animation and rendering.' }
    [pscustomobject]@{ Group = 'Media'; Name = 'Paint.NET'; Id = 'dotPDN.PaintDotNet'; Desc = 'Image editor for photos and simple art.' }
    [pscustomobject]@{ Group = 'Media'; Name = 'IrfanView'; Id = 'IrfanSkiljan.IrfanView'; Desc = 'Fast image viewer and basic editor.' }
    [pscustomobject]@{ Group = 'Media'; Name = 'MPC-HC'; Id = 'clsid2.mpc-hc'; Desc = 'Light video player for Windows.' }
    [pscustomobject]@{ Group = 'Media'; Name = 'foobar2000'; Id = 'PeterPawlowski.foobar2000'; Desc = 'Advanced audio player with a small footprint.' }
    [pscustomobject]@{ Group = 'Media'; Name = 'Jellyfin Media Player'; Id = 'Jellyfin.JellyfinMediaPlayer'; Desc = 'Desktop player for a Jellyfin server.' }
    [pscustomobject]@{ Group = 'Media'; Name = 'Plex'; Id = 'Plex.Plex'; Desc = 'Play your media library on this PC.' }
    [pscustomobject]@{ Group = 'Media'; Name = 'Shotcut'; Id = 'Meltytech.Shotcut'; Desc = 'Video editor for cuts, filters and export.' }
    [pscustomobject]@{ Group = 'Look'; Name = 'TranslucentTB'; Id = 'CharlesMilette.TranslucentTB'; Desc = 'Makes the taskbar clear, blurred or coloured. Small and light in RAM.' }
    [pscustomobject]@{ Group = 'Look'; Name = 'Win11 Toggle Rounded Corners'; Id = 'rich-ayr.win11-toggle-rounded-corners'; Desc = 'Tray switch for rounded or square window corners.' }
    [pscustomobject]@{ Group = 'Look'; Name = 'Lively Wallpaper'; Id = 'rocksdanister.LivelyWallpaper'; Desc = 'Animated and video desktop backgrounds, with a pause on battery.' }
    [pscustomobject]@{ Group = 'Look'; Name = 'Rainmeter'; Id = 'Rainmeter.Rainmeter'; Desc = 'Desktop widgets for clocks, weather, CPU and more. Light on a modern PC.' }
    [pscustomobject]@{ Group = 'Look'; Name = 'Windhawk'; Id = 'RamenSoftware.Windhawk'; Desc = 'Small mods for Explorer, taskbar and Start. Add one at a time and test each.' }
    [pscustomobject]@{ Group = 'Look'; Name = 'Nilesoft Shell'; Id = 'Nilesoft.Shell'; Desc = 'Restyles the right-click menu with your own colours and commands.' }
    [pscustomobject]@{ Group = 'Look'; Name = 'ModernFlyouts'; Id = 'ModernFlyouts.ModernFlyouts'; Desc = 'Modern volume, brightness and media pop-up instead of the old square one.' }
    [pscustomobject]@{ Group = 'Games'; Name = 'Steam'; Id = 'Valve.Steam'; Desc = 'Game store, library and friends list.' }
    [pscustomobject]@{ Group = 'Games'; Name = 'Epic Games Launcher'; Id = 'EpicGames.EpicGamesLauncher'; Desc = 'Epic game store and free game library.' }
    [pscustomobject]@{ Group = 'Games'; Name = 'EA app'; Id = 'ElectronicArts.EADesktop'; Desc = 'EA game store and launcher.' }
    [pscustomobject]@{ Group = 'Games'; Name = 'Battle.net'; Id = 'Blizzard.BattleNet'; Desc = 'Blizzard game launcher and store.' }
    [pscustomobject]@{ Group = 'Games'; Name = 'GOG Galaxy'; Id = 'GOG.Galaxy'; Desc = 'GOG game library and launcher.' }
    [pscustomobject]@{ Group = 'Games'; Name = 'Playnite'; Id = 'Playnite.Playnite'; Desc = 'Open source game library manager.' }
    [pscustomobject]@{ Group = 'Communication'; Name = 'Discord'; Id = 'Discord.Discord'; Desc = 'Voice, video and text chat for groups.' }
    [pscustomobject]@{ Group = 'Communication'; Name = 'Zoom'; Id = 'Zoom.Zoom'; Desc = 'Video meetings and screen sharing.' }
    [pscustomobject]@{ Group = 'Communication'; Name = 'Slack'; Id = 'SlackTechnologies.Slack'; Desc = 'Team chat and calls.' }
    [pscustomobject]@{ Group = 'Communication'; Name = 'Microsoft Teams'; Id = 'Microsoft.Teams'; Desc = 'Chat, meetings and calls for work or school.' }
    [pscustomobject]@{ Group = 'Communication'; Name = 'Telegram'; Id = 'Telegram.TelegramDesktop'; Desc = 'Messaging app with channels and file sharing.' }
    [pscustomobject]@{ Group = 'Communication'; Name = 'Signal'; Id = 'OpenWhisperSystems.Signal'; Desc = 'Private messaging and calls.' }
    [pscustomobject]@{ Group = 'Communication'; Name = 'Element'; Id = 'Element.Element'; Desc = 'Matrix chat client for secure rooms.' }
    [pscustomobject]@{ Group = 'Communication'; Name = 'Thunderbird'; Id = 'Mozilla.Thunderbird'; Desc = 'Email, calendar and contacts from Mozilla.' }
    [pscustomobject]@{ Group = 'Productivity'; Name = 'Notion'; Id = 'Notion.Notion'; Desc = 'Notes, docs, databases and project pages.' }
    [pscustomobject]@{ Group = 'Productivity'; Name = 'Obsidian'; Id = 'Obsidian.Obsidian'; Desc = 'Local Markdown notes with linked pages.' }
    [pscustomobject]@{ Group = 'Productivity'; Name = 'Todoist'; Id = 'Doist.Todoist'; Desc = 'Task lists and reminders across devices.' }
    [pscustomobject]@{ Group = 'Productivity'; Name = 'calibre'; Id = 'calibre.calibre'; Desc = 'E-book library and format converter.' }
    [pscustomobject]@{ Group = 'Productivity'; Name = 'Zotero'; Id = 'DigitalScholar.Zotero'; Desc = 'Collect and cite research sources.' }
    [pscustomobject]@{ Group = 'Productivity'; Name = 'PDF24 Creator'; Id = 'geeksoftwareGmbH.PDF24Creator'; Desc = 'Create, merge and edit PDF files.' }
    [pscustomobject]@{ Group = 'Security'; Name = 'KeePassXC'; Id = 'KeePassXCTeam.KeePassXC'; Desc = 'Offline password manager with local vaults.' }
    [pscustomobject]@{ Group = 'Security'; Name = '1Password'; Id = 'AgileBits.1Password'; Desc = 'Password manager with desktop and browser apps.' }
    [pscustomobject]@{ Group = 'Security'; Name = 'Tailscale'; Id = 'Tailscale.Tailscale'; Desc = 'Private mesh VPN based on WireGuard.' }
    [pscustomobject]@{ Group = 'Security'; Name = 'Proton VPN'; Id = 'Proton.ProtonVPN'; Desc = 'Privacy VPN from Proton.' }
    [pscustomobject]@{ Group = 'Security'; Name = 'Malwarebytes'; Id = 'Malwarebytes.Malwarebytes'; Desc = 'Malware scanner and removal tool.' }
    [pscustomobject]@{ Group = 'Development'; Name = 'Visual Studio 2022 Community'; Id = 'Microsoft.VisualStudio.2022.Community'; Desc = 'Full IDE for .NET, C++ and game code on Windows.' }
    [pscustomobject]@{ Group = 'Development'; Name = 'IntelliJ IDEA Community'; Id = 'JetBrains.IntelliJIDEA.Community'; Desc = 'Java and Kotlin IDE with refactoring and debug tools.' }
    [pscustomobject]@{ Group = 'Development'; Name = 'PyCharm Community'; Id = 'JetBrains.PyCharm.Community'; Desc = 'Python IDE with a debugger, tests and virtual environments.' }
    [pscustomobject]@{ Group = 'Development'; Name = 'DBeaver Community'; Id = 'DBeaver.DBeaver.Community'; Desc = 'Database client for PostgreSQL, MySQL, SQLite and more.' }
    [pscustomobject]@{ Group = 'Development'; Name = 'GitHub CLI'; Id = 'GitHub.cli'; Desc = 'Work with issues, pull requests and releases from a terminal.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'WinRAR'; Id = 'RARLab.WinRAR'; Desc = 'Archive tool for RAR, ZIP and many other formats.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'NanaZip'; Id = 'M2Team.NanaZip'; Desc = 'Small modern archive tool with a Windows 11 menu.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'PuTTY'; Id = 'PuTTY.PuTTY'; Desc = 'SSH and serial terminal for servers and network gear.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'Wireshark'; Id = 'WiresharkFoundation.Wireshark'; Desc = 'Read network traffic packet by packet.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'TeamViewer'; Id = 'TeamViewer.TeamViewer'; Desc = 'Remote control and support sessions.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'AnyDesk'; Id = 'AnyDesk.AnyDesk'; Desc = 'Fast remote desktop for help and work.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'Parsec'; Id = 'Parsec.Parsec'; Desc = 'Low-latency remote desktop for games and work.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'Moonlight'; Id = 'MoonlightGameStreamingProject.Moonlight'; Desc = 'Play a game from another PC on this screen.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'Sunshine'; Id = 'LizardByte.Sunshine'; Desc = 'Share this PC screen to Moonlight with low delay.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'MSI Afterburner'; Id = 'Guru3D.Afterburner'; Desc = 'GPU clock, fan and power controls with an on-screen display.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'GPU-Z'; Id = 'TechPowerUp.GPU-Z'; Desc = 'Read GPU model, clocks, temperature and sensors.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'CrystalDiskMark'; Id = 'CrystalDewWorld.CrystalDiskMark'; Desc = 'Measure drive read and write speed.' }
    [pscustomobject]@{ Group = 'Utilities'; Name = 'WinSCP'; Id = 'WinSCP.WinSCP'; Desc = 'Copy files over SFTP, FTP and SCP with a simple window.' }
    [pscustomobject]@{ Group = 'Productivity'; Name = 'ONLYOFFICE'; Id = 'ONLYOFFICE.DesktopEditors'; Desc = 'Documents, sheets and slides that open Office files.' }
    [pscustomobject]@{ Group = 'Productivity'; Name = 'Joplin'; Id = 'Joplin.Joplin'; Desc = 'Private notes and to-do lists with sync and encryption.' }
    [pscustomobject]@{ Group = 'Productivity'; Name = 'Logseq'; Id = 'Logseq.Logseq'; Desc = 'Outliner notes for daily pages and linked ideas.' }
    [pscustomobject]@{ Group = 'Productivity'; Name = 'Anki'; Id = 'Anki.Anki'; Desc = 'Flash cards with spaced repetition for study.' }
    [pscustomobject]@{ Group = 'Productivity'; Name = 'SumatraPDF'; Id = 'SumatraPDF.SumatraPDF'; Desc = 'Very light PDF, EPUB and comic reader.' }
    [pscustomobject]@{ Group = 'Productivity'; Name = 'Acrobat Reader'; Id = 'Adobe.Acrobat.Reader.64-bit'; Desc = 'Open, sign and comment on PDF files.' }
    [pscustomobject]@{ Group = 'Games'; Name = 'Ubisoft Connect'; Id = 'Ubisoft.Connect'; Desc = 'Ubisoft game library and launcher.' }
    [pscustomobject]@{ Group = 'Games'; Name = 'Rockstar Games Launcher'; Id = 'RockstarGames.Launcher'; Desc = 'Rockstar game library and launcher.' }
    [pscustomobject]@{ Group = 'Games'; Name = 'Amazon Games'; Id = 'Amazon.Games'; Desc = 'Amazon game library and launcher.' }
    [pscustomobject]@{ Group = 'Games'; Name = 'itch.io'; Id = 'ItchIo.Itch'; Desc = 'Indie game store and launcher.' }
    [pscustomobject]@{ Group = 'Security'; Name = 'VeraCrypt'; Id = 'IDRIX.VeraCrypt'; Desc = 'Encrypted disk containers and hidden volumes.' }
    [pscustomobject]@{ Group = 'Security'; Name = 'Cryptomator'; Id = 'Cryptomator.Cryptomator'; Desc = 'Encrypt files before they reach cloud storage.' }
    [pscustomobject]@{ Group = 'Security'; Name = 'Mullvad VPN'; Id = 'MullvadVPN.MullvadVPN'; Desc = 'Privacy VPN with simple accounts and no logs.' }
    [pscustomobject]@{ Group = 'Security'; Name = 'NordVPN'; Id = 'NordSecurity.NordVPN'; Desc = 'VPN client for many countries and devices.' }
)
$script:AppGroupOrder = @('AI', 'Browsers', 'Development', 'Utilities', 'Media', 'Look', 'Productivity', 'Communication', 'Games', 'Security')
$script:AppChecks = New-Object System.Collections.ArrayList
$script:AppSelected = @{}
$script:HideInstalledApps = $false
$script:AppShownIds = @()
$script:AppInstalledCache = $null
$script:AppMatchCount = 0
$script:AppsDone = @{}
$script:WingetReady = $false
$script:GpuChanged = $false
$script:GpuCurveOn = $false
$script:GpuCurveTimer = $null
$script:GpuCurveCaps = @(1500, 1350, 1200)
$script:GpuCurveLast = -1

function Get-WingetExe {
    $c = Get-Command winget.exe -ErrorAction SilentlyContinue
    if (-not $c) { $c = Get-Command winget -ErrorAction SilentlyContinue }
    if (-not $c) { return $null }
    if ($c.Path) { return $c.Path }
    return $c.Source
}

function Get-AppMatches {
    param([string]$Query = '')
    if (-not $Query) { $Query = $script:Search }
    $q = "$Query".Trim()
    if (-not $q) { return @($script:AppCatalog) }
    $rx = '(?i)(^|[^a-z0-9])' + [regex]::Escape($q) + '([^a-z0-9]|$)'
    return @($script:AppCatalog | Where-Object {
        $_.Group -ieq $q -or $_.Name -match $rx -or $_.Id -match $rx -or $_.Desc -match $rx
    })
}

function Get-WingetInstalled {
    if ($null -ne $script:AppInstalledCache) { return $script:AppInstalledCache }
    $set = @{}
    if ($SmokeTest -or $SliderTest -or $SearchTest) { $script:AppInstalledCache = $set; return $set }
    $exe = Get-WingetExe
    if (-not $exe) { $script:AppInstalledCache = $set; return $set }
    try {
        $lines = & $exe list --accept-source-agreements --disable-interactivity 2>$null
        $tokens = @{}
        foreach ($line in @($lines)) {
            foreach ($token in ("$line" -split '\s+')) {
                if ($token) { $tokens[$token] = $true }
            }
        }
        foreach ($app in $script:AppCatalog) {
            if ($tokens.ContainsKey($app.Id)) { $set[$app.Id] = $true }
        }
    } catch { }
    $script:AppInstalledCache = $set
    return $set
}

function Update-AppTicks {
    $n = @($script:AppSelected.Keys).Count
    if ($script:AppCount) { $script:AppCount.Text = "$n of $($script:AppCatalog.Count) selected" }
    if ($script:AppInstallBtn) { $script:AppInstallBtn.IsEnabled = ($n -gt 0) -and (-not $script:Busy) -and $script:WingetReady }
}

function Select-AppIds {
    param([string[]]$Ids)
    $set = @{}
    foreach ($id in @($Ids)) { if ($id) { $set[$id] = $true } }
    foreach ($cb in @($script:AppChecks)) {
        if ($cb -and $cb.Tag -and $set.ContainsKey($cb.Tag.Id)) { $cb.IsChecked = $true }
    }
    Update-AppTicks
}

function New-AppGroupHeader {
    param([string]$Group, $Apps)
    $grid = New-Object System.Windows.Controls.Grid
    $grid.Margin = [System.Windows.Thickness]::new(4, 18, 0, 4)
    $c0 = New-Object System.Windows.Controls.ColumnDefinition
    $c0.Width = [System.Windows.GridLength]::new(1, [System.Windows.GridUnitType]::Star)
    $c1 = New-Object System.Windows.Controls.ColumnDefinition
    $c1.Width = [System.Windows.GridLength]::Auto
    [void]$grid.ColumnDefinitions.Add($c0)
    [void]$grid.ColumnDefinitions.Add($c1)
    $lab = New-Object System.Windows.Controls.TextBlock
    $lab.Text = $Group + '  |  ' + (Get-CountText $Apps.Count 'app')
    $lab.FontSize = 12
    $lab.FontWeight = 'SemiBold'
    $lab.Foreground = Br 'ink3'
    $lab.VerticalAlignment = 'Center'
    [void]$grid.Children.Add($lab)
    $btn = New-Object System.Windows.Controls.Button
    $btn.Content = 'Select group'
    $btn.Style = $window.FindResource('Flat')
    $btn.FontSize = 11.5
    $btn.Padding = [System.Windows.Thickness]::new(8, 1, 8, 1)
    $btn.MinHeight = 22
    $btn.Tag = @($Apps | ForEach-Object { $_.Id })
    $btn.Add_Click({ param($s, $e) Select-AppIds $s.Tag })
    [System.Windows.Controls.Grid]::SetColumn($btn, 1)
    [void]$grid.Children.Add($btn)
    return $grid
}

function New-AppRow {
    param($App, [hashtable]$Installed)
    $row = New-Object System.Windows.Controls.Grid
    $row.Margin = [System.Windows.Thickness]::new(0, 0, 0, 7)
    foreach ($w in 24, '*', 'Auto') {
        $cd = New-Object System.Windows.Controls.ColumnDefinition
        if ($w -eq '*') { $cd.Width = [System.Windows.GridLength]::new(1, [System.Windows.GridUnitType]::Star) }
        elseif ($w -eq 'Auto') { $cd.Width = [System.Windows.GridLength]::Auto }
        else { $cd.Width = [System.Windows.GridLength]::new([double]$w) }
        [void]$row.ColumnDefinitions.Add($cd)
    }

    $cb = New-Object System.Windows.Controls.CheckBox
    $cb.Style = $window.FindResource('CheckRow')
    $cb.Margin = [System.Windows.Thickness]::new(0, 2, 0, 0)
    $cb.VerticalAlignment = 'Top'
    $cb.Tag = $App
    [System.Windows.Automation.AutomationProperties]::SetName($cb, "Install $($App.Name)")
    $cb.Add_Checked({
        param($s, $e)
        if ($s.Tag) { $script:AppSelected[$s.Tag.Id] = $true }
        Update-AppTicks
    })
    $cb.Add_Unchecked({
        param($s, $e)
        if ($s.Tag) { $script:AppSelected.Remove($s.Tag.Id) }
        Update-AppTicks
    })
    [System.Windows.Controls.Grid]::SetColumn($cb, 0)
    [void]$row.Children.Add($cb)
    [void]$script:AppChecks.Add($cb)
    if ($script:AppSelected.ContainsKey($App.Id) -and $script:AppSelected[$App.Id]) { $cb.IsChecked = $true }

    $sp = New-Object System.Windows.Controls.StackPanel
    $name = New-Object System.Windows.Controls.TextBlock
    $name.Text = $App.Name
    $name.FontSize = 13
    $name.FontWeight = 'SemiBold'
    $name.Foreground = Br 'ink'
    [void]$sp.Children.Add($name)
    $desc = New-Object System.Windows.Controls.TextBlock
    $desc.Text = $App.Desc
    $desc.FontSize = 12
    $desc.Foreground = Br 'ink3'
    $desc.TextWrapping = 'Wrap'
    $desc.Margin = [System.Windows.Thickness]::new(0, 1, 12, 0)
    [void]$sp.Children.Add($desc)
    $id = New-Object System.Windows.Controls.TextBlock
    $id.Text = 'winget: ' + $App.Id
    $id.FontFamily = New-Object System.Windows.Media.FontFamily $script:FMono
    $id.FontSize = 10.5
    $id.Foreground = Br 'ink3'
    $id.Opacity = 0.75
    [void]$sp.Children.Add($id)
    [System.Windows.Controls.Grid]::SetColumn($sp, 1)
    [void]$row.Children.Add($sp)

    if ($Installed -and $Installed[$App.Id]) {
        $tag = New-Tag 'Installed' 'ok' 'bg3'
        $tag.VerticalAlignment = 'Top'
        $tag.Margin = [System.Windows.Thickness]::new(8, 0, 0, 0)
        [System.Windows.Controls.Grid]::SetColumn($tag, 2)
        [void]$row.Children.Add($tag)
    }
    return $row
}

function New-AppsPanel {
    $root = New-Object System.Windows.Controls.StackPanel
    $script:AppChecks = New-Object System.Collections.ArrayList
    $script:WingetReady = $false
    $exe = Get-WingetExe

    $head = New-Object System.Windows.Controls.Border
    $head.Style = $window.FindResource('Card')
    $head.Margin = [System.Windows.Thickness]::new(0, 0, 0, 10)
    $hs = New-Object System.Windows.Controls.StackPanel
    $h = New-Object System.Windows.Controls.TextBlock
    $h.Text = 'App installer'
    $h.FontFamily = New-Object System.Windows.Media.FontFamily $script:FDisplay
    $h.FontSize = 20
    $h.FontWeight = 'SemiBold'
    $h.Foreground = Br 'ink'
    [void]$hs.Children.Add($h)
    $d = New-Object System.Windows.Controls.TextBlock
    $d.Text = 'Select the apps you want, or press Select essentials for a common set. Winget downloads them when you press Install selected. Search filters by app, group or package ID and keeps your selection. Hide installed takes apps Windows already has off the list. AI apps may need an account, model file or API key. The app itself downloads nothing.'
    $d.FontSize = 13
    $d.Foreground = Br 'ink3'
    $d.TextWrapping = 'Wrap'
    $d.Margin = [System.Windows.Thickness]::new(0, 4, 0, 0)
    [void]$hs.Children.Add($d)
    $meta = New-Object System.Windows.Controls.TextBlock
    $meta.Text = if ($exe) { 'winget ready: ' + $exe } else { 'winget was not found on this PC.' }
    $meta.FontFamily = New-Object System.Windows.Media.FontFamily $script:FMono
    $meta.FontSize = 11
    $meta.Foreground = if ($exe) { Br 'ok' } else { Br 'danger' }
    $meta.TextWrapping = 'Wrap'
    $meta.Margin = [System.Windows.Thickness]::new(0, 8, 0, 0)
    [void]$hs.Children.Add($meta)

    $row = New-Object System.Windows.Controls.WrapPanel
    $row.Margin = [System.Windows.Thickness]::new(0, 12, 0, 0)
    $install = New-Object System.Windows.Controls.Button
    $install.Content = 'Install selected'
    $install.Style = $window.FindResource('Primary')
    $install.IsEnabled = $false
    $install.Margin = [System.Windows.Thickness]::new(0, 0, 8, 6)
    $install.Add_Click({ Install-SelectedApps })
    [void]$row.Children.Add($install)
    $essentials = New-Object System.Windows.Controls.Button
    $essentials.Content = 'Select essentials'
    $essentials.Style = $window.FindResource('Flat')
    $essentials.Margin = [System.Windows.Thickness]::new(0, 0, 8, 6)
    $essentials.ToolTip = 'Chrome, 7-Zip, VLC, PowerToys, Discord, Steam, VS Code and other common apps in this view'
    $essentials.Add_Click({
        Select-AppIds @('Google.Chrome', 'Mozilla.Firefox', '7zip.7zip', 'VideoLAN.VLC', 'Microsoft.PowerToys', 'Notepad++.Notepad++', 'Discord.Discord', 'Valve.Steam', 'Microsoft.VisualStudioCode', 'Git.Git', 'Bitwarden.Bitwarden', 'Spotify.Spotify')
    })
    [void]$row.Children.Add($essentials)
    $shown = New-Object System.Windows.Controls.Button
    $shown.Content = 'Select shown'
    $shown.Style = $window.FindResource('Flat')
    $shown.Margin = [System.Windows.Thickness]::new(0, 0, 8, 6)
    $shown.ToolTip = 'Selects every app that this search shows'
    $shown.Add_Click({ Select-AppIds $script:AppShownIds })
    [void]$row.Children.Add($shown)
    $hide = New-Object System.Windows.Controls.CheckBox
    $hide.Content = 'Hide installed'
    $hide.FontSize = 12
    $hide.Foreground = Br 'ink2'
    $hide.VerticalAlignment = 'Center'
    $hide.Margin = [System.Windows.Thickness]::new(0, 2, 12, 6)
    $hide.IsChecked = [bool]$script:HideInstalledApps
    $hide.Add_Checked({ $script:HideInstalledApps = $true; Show-Apps })
    $hide.Add_Unchecked({ $script:HideInstalledApps = $false; Show-Apps })
    [void]$row.Children.Add($hide)
    $clear = New-Object System.Windows.Controls.Button
    $clear.Content = 'Clear selection'
    $clear.Style = $window.FindResource('Flat')
    $clear.Margin = [System.Windows.Thickness]::new(0, 0, 12, 6)
    $clear.Add_Click({
        $script:AppSelected.Clear()
        foreach ($cb in @($script:AppChecks)) { if ($cb) { $cb.IsChecked = $false } }
        Update-AppTicks
    })
    [void]$row.Children.Add($clear)
    $count = New-Object System.Windows.Controls.TextBlock
    $count.Text = '0 selected'
    $count.FontSize = 12
    $count.Foreground = Br 'ink3'
    $count.VerticalAlignment = 'Center'
    $count.Margin = [System.Windows.Thickness]::new(0, 2, 0, 6)
    [void]$row.Children.Add($count)
    $script:AppCount = $count
    $script:AppInstallBtn = $install
    [void]$hs.Children.Add($row)
    $head.Child = $hs
    [void]$root.Children.Add($head)

    if (-not $exe) {
        $warn = New-Object System.Windows.Controls.Border
        $warn.Style = $window.FindResource('Card')
        $warn.Margin = [System.Windows.Thickness]::new(0, 0, 0, 8)
        $ws = New-Object System.Windows.Controls.StackPanel
        $w1 = New-Object System.Windows.Controls.TextBlock
        $w1.Text = 'winget is missing'
        $w1.FontSize = 15
        $w1.FontWeight = 'SemiBold'
        $w1.Foreground = Br 'ink'
        [void]$ws.Children.Add($w1)
        $w2 = New-Object System.Windows.Controls.TextBlock
        $w2.Text = 'Install App Installer from Microsoft Store, then reopen this tab. This app does not download winget for you. The rest of the app still works.'
        $w2.FontSize = 12.5
        $w2.Foreground = Br 'ink3'
        $w2.TextWrapping = 'Wrap'
        $w2.Margin = [System.Windows.Thickness]::new(0, 5, 0, 0)
        [void]$ws.Children.Add($w2)
        $warn.Child = $ws
        [void]$root.Children.Add($warn)
        return $root
    }

    $script:WingetReady = $true
    if (-not $script:Search) { $script:AppInstalledCache = $null }
    $installed = Get-WingetInstalled
    foreach ($id in $script:AppsDone.Keys) { $installed[$id] = $true }
    $matches = @(Get-AppMatches)
    if ($script:HideInstalledApps) {
        $matches = @($matches | Where-Object { -not $installed[$_.Id] })
    }
    $script:AppShownIds = @($matches | ForEach-Object { $_.Id })
    $script:AppMatchCount = $matches.Count

    if ($matches.Count -eq 0) {
        $empty = New-Object System.Windows.Controls.Border
        $empty.Style = $window.FindResource('Card')
        $empty.Padding = [System.Windows.Thickness]::new(22, 20, 22, 20)
        $empty.Margin = [System.Windows.Thickness]::new(0, 10, 0, 0)
        $es = New-Object System.Windows.Controls.StackPanel
        $e1 = New-Object System.Windows.Controls.TextBlock
        $hidden = (-not $script:Search) -and $script:HideInstalledApps
        $e1.Text = if ($hidden) { 'Every app in this list is installed.' } else { ('Nothing matches "{0}" in the app list.' -f $script:Search) }
        $e1.FontFamily = New-Object System.Windows.Media.FontFamily $script:FDisplay
        $e1.FontSize = 16
        $e1.FontWeight = 'SemiBold'
        $e1.Foreground = Br 'ink'
        $e2 = New-Object System.Windows.Controls.TextBlock
        $e2.Text = if ($hidden) { 'Turn off Hide installed to see all ' + $script:AppCatalog.Count + ' apps.' } else { 'Try a shorter word, a group name such as AI, or clear the search to see all ' + $script:AppCatalog.Count + ' apps.' }
        $e2.FontSize = 13
        $e2.Foreground = Br 'ink3'
        $e2.TextWrapping = 'Wrap'
        $e2.Margin = [System.Windows.Thickness]::new(0, 6, 0, 0)
        $e3 = New-Object System.Windows.Controls.Button
        $e3.Content = 'Clear search'
        $e3.Style = $window.FindResource('Flat')
        $e3.HorizontalAlignment = 'Left'
        $e3.Margin = [System.Windows.Thickness]::new(0, 14, 0, 0)
        $e3.Add_Click({ $script:SearchBox.Text = ''; $script:Status.Text = 'Search cleared.' })
        if ($hidden) { $e3.Visibility = 'Collapsed' }
        [void]$es.Children.Add($e1)
        [void]$es.Children.Add($e2)
        [void]$es.Children.Add($e3)
        $empty.Child = $es
        [void]$root.Children.Add($empty)
        Update-AppTicks
        return $root
    }

    foreach ($group in $script:AppGroupOrder) {
        $apps = @($matches | Where-Object { $_.Group -eq $group })
        if ($apps.Count -eq 0) { continue }
        [void]$root.Children.Add((New-AppGroupHeader $group $apps))
        $card = New-Object System.Windows.Controls.Border
        $card.Style = $window.FindResource('Card')
        $card.Padding = [System.Windows.Thickness]::new(14, 10, 14, 10)
        $card.Margin = [System.Windows.Thickness]::new(0, 0, 0, 8)
        $cs = New-Object System.Windows.Controls.StackPanel
        foreach ($app in $apps) { [void]$cs.Children.Add((New-AppRow $app $installed)) }
        $card.Child = $cs
        [void]$root.Children.Add($card)
    }
    Update-AppTicks
    return $root
}

function Install-SelectedApps {
    if ($script:Busy) { return }
    if (-not $script:WingetReady) {
        Write-Log 'winget is not available, so no app was installed.' 'warn'
        Show-Toast 'winget is missing. See the note on this tab.' 'warn'
        return
    }
    $apps = @($script:AppCatalog | Where-Object { $script:AppSelected.ContainsKey($_.Id) -and $script:AppSelected[$_.Id] })
    if ($apps.Count -eq 0) {
        Show-Toast 'Tick at least one app first.' 'warn'
        return
    }
    $names = (@($apps | ForEach-Object { $_.Name }) -join ', ')
    $body = "winget downloads these apps from the internet:`r`n`r`n$names`r`n`r`nSome take several minutes. A few may ask for a restart. Keep this window open until it finishes."
    $ok = Show-AppDialog -Title ("Install $($apps.Count) app(s)?") -Body $body -OkText 'Install'
    if (-not $ok) { return }

    $script:Busy = $true
    if ($script:AppInstallBtn) { $script:AppInstallBtn.IsEnabled = $false }
    $script:Bar.Value = 0
    $good = 0
    $bad = 0
    $done = 0
    foreach ($app in $apps) {
        if ($script:Closing) { return }
        $done++
        $script:Bar.Value = [math]::Round(100 * $done / $apps.Count)
        $script:Status.Text = "Installing $done of $($apps.Count): $($app.Name)"
        Write-Log "WINGET  install $($app.Id)"
        DoEvents
        try {
            $p = Start-Process -FilePath (Get-WingetExe) -ArgumentList @('install', '--id', $app.Id, '-e', '--silent', '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity') -PassThru -WindowStyle Hidden
            while (-not $p.HasExited) {
                if ($script:Closing) { break }
                DoEvents
                Start-Sleep -Milliseconds 200
            }
            if ($script:Closing) { return }
            $p.WaitForExit()
            if ($p.ExitCode -eq 0) {
                $good++
                $script:AppsDone[$app.Id] = $true
                if ($script:AppInstalledCache) { $script:AppInstalledCache[$app.Id] = $true }
                Write-Log "OK      $($app.Name) installed"
            } else {
                $bad++
                Write-Log "WARN    $($app.Name) returned winget exit code $($p.ExitCode)" 'warn'
            }
        } catch {
            $bad++
            Write-Log "ERROR   $($app.Name): $($_.Exception.Message)" 'error'
        }
    }
    if ($script:Closing) { return }
    $script:Busy = $false
    $script:Bar.Value = 0
    $script:Status.Text = "App install finished: $good installed, $bad failed."
    Write-Log "App install finished: $good installed, $bad failed."
    $msg = if ($bad -eq 0) { "Installed $good app(s)." } else { "Installed $good app(s); $bad failed. See the log." }
    Show-Toast $msg $(if ($bad -eq 0) { 'ok' } else { 'warn' })
    if ($script:Filter -eq 'Apps') { Show-Apps }
}

function Show-Apps {
    Begin-ListBuild
    [void]$script:ListPanel.Children.Add((New-AppsPanel))
    $script:ListBuilding = $true
    Complete-ListBuild
}

# ---------------------------------------------------------------- tuning

function ConvertTo-NvidiaNumber {
    param($Text, [double]$Default = 0)
    $t = "$Text".Trim()
    if ($t -match '^\d+(\.\d+)?$') { return [double]$t }
    return $Default
}

function Get-NvidiaInfo {
    $exe = Get-Command nvidia-smi.exe -ErrorAction SilentlyContinue
    if (-not $exe) { $exe = Get-Command nvidia-smi -ErrorAction SilentlyContinue }
    if (-not $exe) { return $null }
    try {
        $raw = & nvidia-smi --query-gpu=name,driver_version,power.limit,power.default_limit,power.min_limit,power.max_limit,clocks.max.graphics,temperature.gpu,clocks.current.graphics --format=csv,noheader,nounits 2>$null
        if ($LASTEXITCODE -ne 0 -or -not $raw) { return $null }
        $line = @($raw)[0]
        $p = @($line -split ',\s*')
        if ($p.Count -lt 9) { return $null }
        $maxClock = ConvertTo-NvidiaNumber $p[6]
        if ($maxClock -le 0) { return $null }
        $powerText = "$($p[2])".Trim()
        $minPower = ConvertTo-NvidiaNumber $p[4]
        $maxPower = ConvertTo-NvidiaNumber $p[5]
        $settable = ($powerText -notmatch 'N/A') -and ($minPower -gt 0) -and ($maxPower -gt 0)
        $info = [pscustomobject]@{
            Name = "$($p[0])".Trim()
            Driver = "$($p[1])".Trim()
            PowerSettable = $settable
            PowerLimit = if ($settable) { ConvertTo-NvidiaNumber $p[2] } else { 0 }
            DefaultPower = ConvertTo-NvidiaNumber $p[3]
            MinPower = $minPower
            MaxPower = $maxPower
            MaxClock = $maxClock
            Temp = ConvertTo-NvidiaNumber $p[7]
            CurrentClock = ConvertTo-NvidiaNumber $p[8]
        }
        return $info
    } catch { return $null }
}

function Get-NvidiaTemp {
    try {
        $raw = & nvidia-smi --query-gpu=temperature.gpu --format=csv,noheader,nounits 2>$null
        if ($LASTEXITCODE -ne 0 -or -not $raw) { return $null }
        $t = "$(@($raw)[0])".Trim()
        if ($t -match '^\d+(\.\d+)?$') { return [double]$t }
    } catch { }
    return $null
}

function Invoke-Nvidia {
    param([string[]]$Arguments)
    $out = & nvidia-smi @Arguments 2>&1
    $code = $LASTEXITCODE
    $text = (@($out | ForEach-Object { "$_" }) -join "`n").Trim()
    return [pscustomobject]@{ Code = $code; Text = $text }
}

function Stop-NvidiaCurve {
    if ($script:GpuCurveTimer) { $script:GpuCurveTimer.Stop() }
    $script:GpuCurveOn = $false
    $script:GpuCurveLast = -1
    if ($script:GpuCurveState) { $script:GpuCurveState.Text = 'Curve off.' }
}

function Set-NvidiaPowerLimit {
    param([int]$Watts)
    if (-not $script:GpuInfo -or -not $script:GpuInfo.PowerSettable) { return }
    $watts = [int][math]::Max([math]::Round($script:GpuInfo.MinPower), [math]::Min([math]::Round($script:GpuInfo.MaxPower), $Watts))
    $ok = Show-AppDialog -Title 'Set the power limit?' -Body ("The GPU power limit changes to $watts W. A higher limit can raise heat and fan noise. The app puts the original limit back when you press Stop and reset or close the window.") -OkText 'Set limit'
    if (-not $ok) { return }
    $r = Invoke-Nvidia -Arguments @('-pl', "$watts")
    if ($r.Code -eq 0) {
        if ($script:GpuOriginalPower -le 0) { $script:GpuOriginalPower = [int]$script:GpuInfo.PowerLimit }
        $script:GpuChanged = $true
        Write-Log "GPU power limit set to $watts W."
        Show-Toast "GPU power limit: $watts W."
    } else {
        Write-Log "GPU power limit failed: $($r.Text)" 'warn'
        Show-Toast 'The GPU refused the power limit. See the log.' 'danger'
    }
    if ($script:Filter -eq 'Tuning') { Show-Tuning }
}

function Set-NvidiaLock {
    param([int]$Clock)
    if (-not $script:GpuInfo) { return }
    $clock = [int][math]::Max(300, [math]::Min([math]::Round($script:GpuInfo.MaxClock), $Clock))
    $ok = Show-AppDialog -Title 'Lock the GPU clock?' -Body ("The GPU clock locks at $clock MHz. It stays there until Stop and reset or until the app closes. A lock can raise heat and power use. This is not a voltage change.") -OkText 'Lock clock'
    if (-not $ok) { return }
    Stop-NvidiaCurve
    $r = Invoke-Nvidia -Arguments @('-lgc', "$clock,$clock")
    if ($r.Code -eq 0) {
        $script:GpuChanged = $true
        Write-Log "GPU clock locked at $clock MHz."
        Show-Toast "GPU clock locked at $clock MHz."
    } else {
        Write-Log "GPU clock lock failed: $($r.Text)" 'warn'
        Show-Toast 'The GPU refused the clock lock. See the log.' 'danger'
    }
    if ($script:Filter -eq 'Tuning') { Show-Tuning }
}

function Invoke-GpuCurveTick {
    if (-not $script:GpuCurveOn -or -not $script:GpuInfo) { return }
    $temp = Get-NvidiaTemp
    if ($null -eq $temp) { return }
    $caps = @($script:GpuCurveCaps)
    if ($caps.Count -lt 3) { return }
    $cap = if ($temp -le 65) { $caps[0] } elseif ($temp -le 75) { $caps[1] } else { $caps[2] }
    $cap = [int][math]::Max(300, [math]::Min([math]::Round($script:GpuInfo.MaxClock), [math]::Round($cap)))
    if ($cap -eq $script:GpuCurveLast) {
        if ($script:GpuCurveState) { $script:GpuCurveState.Text = "Curve on. Temp $([int]$temp) C, cap $cap MHz." }
        return
    }
    $r = Invoke-Nvidia -Arguments @('-lgc', "300,$cap")
    if ($r.Code -eq 0) {
        $script:GpuCurveLast = $cap
        $script:GpuChanged = $true
        Write-Log "GPU curve: $([int]$temp) C, clock cap $cap MHz."
        if ($script:GpuCurveState) { $script:GpuCurveState.Text = "Curve on. Temp $([int]$temp) C, cap $cap MHz." }
    } else {
        Write-Log "GPU curve failed: $($r.Text)" 'warn'
        Stop-NvidiaCurve
        Show-Toast 'The GPU refused the curve. See the log.' 'danger'
    }
}

function Start-NvidiaCurve {
    param([double[]]$Caps)
    if (-not $script:GpuInfo) { return }
    if (-not $Caps -or @($Caps).Count -lt 3) { return }
    $ok = Show-AppDialog -Title 'Start the GPU curve?' -Body ('The app reads the GPU temperature every 5 seconds and caps the clock at 65 C or less, 66 to 75 C, or over 75 C. It resets when you press Stop and reset or close the window. A curve can raise heat and power use.') -OkText 'Start curve'
    if (-not $ok) { return }
    $script:GpuCurveCaps = @($Caps)
    $script:GpuCurveLast = -1
    $script:GpuCurveOn = $true
    if (-not $script:GpuCurveTimer) {
        $script:GpuCurveTimer = New-Object System.Windows.Threading.DispatcherTimer
        $script:GpuCurveTimer.Interval = [TimeSpan]::FromSeconds(5)
        $script:GpuCurveTimer.Add_Tick({ Invoke-GpuCurveTick })
    }
    $script:GpuCurveTimer.Start()
    Write-Log 'GPU curve started.'
    Show-Toast 'GPU curve started. It stops when the app closes.'
    Invoke-GpuCurveTick
}

function Reset-GpuTuning {
    param([switch]$Quiet)
    Stop-NvidiaCurve
    if (-not $script:GpuChanged) {
        if (-not $Quiet) { Show-Toast 'The GPU already uses its default clocks and power limit.' }
        return
    }
    $r1 = Invoke-Nvidia -Arguments @('-rgc')
    if ($script:GpuOriginalPower -gt 0 -and $script:GpuInfo -and $script:GpuInfo.PowerSettable) {
        $r2 = Invoke-Nvidia -Arguments @('-pl', "$($script:GpuOriginalPower)")
    }
    $script:GpuChanged = $false
    Write-Log 'GPU clocks reset. The original power limit was restored if the app changed it.'
    if (-not $Quiet) {
        $script:Status.Text = 'GPU settings reset.'
        Show-Toast 'GPU clocks and power limit are back to the original values.'
        if ($script:Filter -eq 'Tuning') { Show-Tuning }
    }
}

function New-TuningSlider {
    param($Panel, [string]$Label, [double]$Min, [double]$Max, [double]$Value, [string]$Unit = '', [double]$Step = 5)
    $row = New-Object System.Windows.Controls.Grid
    $row.Margin = [System.Windows.Thickness]::new(0, 10, 0, 0)
    $c0 = New-Object System.Windows.Controls.ColumnDefinition
    $c0.Width = [System.Windows.GridLength]::new(1, [System.Windows.GridUnitType]::Star)
    $c1 = New-Object System.Windows.Controls.ColumnDefinition
    $c1.Width = [System.Windows.GridLength]::Auto
    [void]$row.ColumnDefinitions.Add($c0)
    [void]$row.ColumnDefinitions.Add($c1)
    $lab = New-Object System.Windows.Controls.TextBlock
    $lab.Text = $Label
    $lab.FontSize = 12.5
    $lab.Foreground = Br 'ink2'
    $lab.VerticalAlignment = 'Center'
    [void]$row.Children.Add($lab)
    $val = New-Object System.Windows.Controls.TextBlock
    $val.FontFamily = New-Object System.Windows.Media.FontFamily $script:FMono
    $val.FontSize = 12
    $val.Foreground = Br 'accent'
    $val.Text = ('{0:0} {1}' -f $Value, $Unit).Trim()
    $val.VerticalAlignment = 'Center'
    [System.Windows.Controls.Grid]::SetColumn($val, 1)
    [void]$row.Children.Add($val)
    [void]$Panel.Children.Add($row)

    $sl = New-Object System.Windows.Controls.Slider
    $sl.Style = $window.FindResource('LevelSlider')
    $sl.Minimum = $Min
    $sl.Maximum = [math]::Max($Min, $Max)
    $sl.Value = [math]::Max($Min, [math]::Min($Max, $Value))
    $sl.TickFrequency = $Step
    $sl.IsSnapToTickEnabled = $true
    $sl.Width = 440
    $sl.HorizontalAlignment = 'Left'
    $sl.Margin = [System.Windows.Thickness]::new(0, 3, 0, 2)
    $sl.Tag = [pscustomobject]@{ Text = $val; Unit = $Unit }
    $sl.Add_ValueChanged({
        param($s, $e)
        $s.Tag.Text.Text = ('{0:0} {1}' -f $s.Value, $s.Tag.Unit).Trim()
    })
    [void]$Panel.Children.Add($sl)
    return [pscustomobject]@{ Slider = $sl; Value = $val }
}

function New-TuningPanel {
    $root = New-Object System.Windows.Controls.StackPanel
    $script:GpuCurveState = $null
    $script:TuneCurveSliders = @()

    $info = Get-NvidiaInfo
    $script:GpuInfo = $info
    if (-not $info) {
        Stop-NvidiaCurve
    } elseif ($info.PowerSettable -and $script:GpuOriginalPower -le 0) {
        $script:GpuOriginalPower = [int]$info.PowerLimit
    }

    $intro = New-Object System.Windows.Controls.Border
    $intro.Style = $window.FindResource('Card')
    $intro.Margin = [System.Windows.Thickness]::new(0, 0, 0, 10)
    $is = New-Object System.Windows.Controls.StackPanel
    $head = New-Object System.Windows.Controls.WrapPanel
    $h = New-Object System.Windows.Controls.TextBlock
    $h.Text = 'Tuning'
    $h.FontFamily = New-Object System.Windows.Media.FontFamily $script:FDisplay
    $h.FontSize = 20
    $h.FontWeight = 'SemiBold'
    $h.Foreground = Br 'ink'
    $h.Margin = [System.Windows.Thickness]::new(0, 0, 10, 0)
    [void]$head.Children.Add($h)
    [void]$head.Children.Add((New-Tag 'NVIDIA only' 'warn' 'bg3'))
    [void]$head.Children.Add((New-Tag 'Resets on close' 'ink3' 'bg3'))
    [void]$is.Children.Add($head)
    $d = New-Object System.Windows.Controls.TextBlock
    $d.Text = 'This page changes GPU power and clock limits through the NVIDIA driver. It reads the card with nvidia-smi. It does not change voltage, fan speed or CPU clocks. Overclocking can crash the PC or damage hardware, so use small steps and watch the temperature. Closing the app resets the clock and power limit. If Windows force-closes it, press Stop and reset on the next run.'
    $d.FontSize = 13
    $d.Foreground = Br 'ink3'
    $d.TextWrapping = 'Wrap'
    $d.Margin = [System.Windows.Thickness]::new(0, 4, 0, 0)
    [void]$is.Children.Add($d)
    $intro.Child = $is
    [void]$root.Children.Add($intro)

    if ($info) {
        $gpu = New-Object System.Windows.Controls.Border
        $gpu.Style = $window.FindResource('Card')
        $gpu.Margin = [System.Windows.Thickness]::new(0, 0, 0, 10)
        $gs = New-Object System.Windows.Controls.StackPanel
        $gt = New-Object System.Windows.Controls.TextBlock
        $gt.Text = $info.Name
        $gt.FontSize = 16
        $gt.FontWeight = 'SemiBold'
        $gt.Foreground = Br 'ink'
        [void]$gs.Children.Add($gt)
        $gm = New-Object System.Windows.Controls.TextBlock
        $gm.Text = "Driver $($info.Driver)    |    Temp $([int]$info.Temp) C    |    Current $([int]$info.CurrentClock) MHz    |    Max $([int]$info.MaxClock) MHz"
        $gm.FontFamily = New-Object System.Windows.Media.FontFamily $script:FMono
        $gm.FontSize = 11.5
        $gm.Foreground = Br 'ink3'
        $gm.TextWrapping = 'Wrap'
        $gm.Margin = [System.Windows.Thickness]::new(0, 5, 0, 0)
        [void]$gs.Children.Add($gm)
        $gpu.Child = $gs
        [void]$root.Children.Add($gpu)

        if ($info.PowerSettable) {
            $pc = New-Object System.Windows.Controls.Border
            $pc.Style = $window.FindResource('Card')
            $pc.Margin = [System.Windows.Thickness]::new(0, 0, 0, 10)
            $ps = New-Object System.Windows.Controls.StackPanel
            $pt = New-Object System.Windows.Controls.TextBlock
            $pt.Text = 'Power limit'
            $pt.FontSize = 15
            $pt.FontWeight = 'SemiBold'
            $pt.Foreground = Br 'ink'
            [void]$ps.Children.Add($pt)
            $pd = New-Object System.Windows.Controls.TextBlock
            $pd.Text = "The driver allows $([int]$info.MinPower) to $([int]$info.MaxPower) W. A higher limit can raise boost and heat."
            $pd.FontSize = 12.5
            $pd.Foreground = Br 'ink3'
            $pd.TextWrapping = 'Wrap'
            $pd.Margin = [System.Windows.Thickness]::new(0, 3, 0, 0)
            [void]$ps.Children.Add($pd)
            $power = New-TuningSlider -Panel $ps -Label 'Limit' -Min ([double]$info.MinPower) -Max ([double]$info.MaxPower) -Value ([double]$info.PowerLimit) -Unit 'W' -Step 5
            $script:GpuPowerSlider = $power.Slider
            $pb = New-Object System.Windows.Controls.Button
            $pb.Content = 'Set power limit'
            $pb.Style = $window.FindResource('Primary')
            $pb.HorizontalAlignment = 'Left'
            $pb.Margin = [System.Windows.Thickness]::new(0, 8, 0, 0)
            $pb.Add_Click({ Set-NvidiaPowerLimit -Watts ([int]$script:GpuPowerSlider.Value) })
            [void]$ps.Children.Add($pb)
            $pc.Child = $ps
            [void]$root.Children.Add($pc)
        } else {
            $nc = New-Object System.Windows.Controls.Border
            $nc.Style = $window.FindResource('Card')
            $nc.Margin = [System.Windows.Thickness]::new(0, 0, 0, 10)
            $ns = New-Object System.Windows.Controls.StackPanel
            $nt = New-Object System.Windows.Controls.TextBlock
            $nt.Text = 'Power limit: not reported'
            $nt.FontSize = 15
            $nt.FontWeight = 'SemiBold'
            $nt.Foreground = Br 'ink'
            [void]$ns.Children.Add($nt)
            $nd = New-Object System.Windows.Controls.TextBlock
            $nd.Text = 'This driver does not report a settable power limit on this PC. The clock controls below still work if the driver allows them. The app does not fake a power control.'
            $nd.FontSize = 12.5
            $nd.Foreground = Br 'ink3'
            $nd.TextWrapping = 'Wrap'
            $nd.Margin = [System.Windows.Thickness]::new(0, 4, 0, 0)
            [void]$ns.Children.Add($nd)
            $nc.Child = $ns
            [void]$root.Children.Add($nc)
        }

        $cc = New-Object System.Windows.Controls.Border
        $cc.Style = $window.FindResource('Card')
        $cc.Margin = [System.Windows.Thickness]::new(0, 0, 0, 10)
        $cs = New-Object System.Windows.Controls.StackPanel
        $ct = New-Object System.Windows.Controls.TextBlock
        $ct.Text = 'Clock lock'
        $ct.FontSize = 15
        $ct.FontWeight = 'SemiBold'
        $ct.Foreground = Br 'ink'
        [void]$cs.Children.Add($ct)
        $cd = New-Object System.Windows.Controls.TextBlock
        $cd.Text = 'Lock the GPU at one clock, or leave it free. This is a clock limit, not a voltage change.'
        $cd.FontSize = 12.5
        $cd.Foreground = Br 'ink3'
        $cd.TextWrapping = 'Wrap'
        $cd.Margin = [System.Windows.Thickness]::new(0, 3, 0, 0)
        [void]$cs.Children.Add($cd)
        $defaultClock = [math]::Round(($info.MaxClock * 0.85) / 50) * 50
        $clock = New-TuningSlider -Panel $cs -Label 'Lock at' -Min 300 -Max ([double]$info.MaxClock) -Value ([double]$defaultClock) -Unit 'MHz' -Step 15
        $script:GpuClockSlider = $clock.Slider
        $cb2 = New-Object System.Windows.Controls.Button
        $cb2.Content = 'Lock clock'
        $cb2.Style = $window.FindResource('Primary')
        $cb2.HorizontalAlignment = 'Left'
        $cb2.Margin = [System.Windows.Thickness]::new(0, 8, 0, 0)
        $cb2.Add_Click({ Set-NvidiaLock -Clock ([int]$script:GpuClockSlider.Value) })
        [void]$cs.Children.Add($cb2)
        $cc.Child = $cs
        [void]$root.Children.Add($cc)

        $vc = New-Object System.Windows.Controls.Border
        $vc.Style = $window.FindResource('Card')
        $vc.Margin = [System.Windows.Thickness]::new(0, 0, 0, 10)
        $vs = New-Object System.Windows.Controls.StackPanel
        $vt = New-Object System.Windows.Controls.TextBlock
        $vt.Text = 'Temperature curve'
        $vt.FontSize = 15
        $vt.FontWeight = 'SemiBold'
        $vt.Foreground = Br 'ink'
        [void]$vs.Children.Add($vt)
        $vd = New-Object System.Windows.Controls.TextBlock
        $vd.Text = 'Set a clock cap for each temperature band. The app reads the temperature every 5 seconds and applies the matching cap. The bands are 65 C or less, 66 to 75 C, and over 75 C.'
        $vd.FontSize = 12.5
        $vd.Foreground = Br 'ink3'
        $vd.TextWrapping = 'Wrap'
        $vd.Margin = [System.Windows.Thickness]::new(0, 3, 0, 0)
        [void]$vs.Children.Add($vd)
        $bands = @('65 C or less', '66 to 75 C', 'Over 75 C')
        $defaults = @(0.80, 0.70, 0.60)
        for ($i = 0; $i -lt 3; $i++) {
            $v = [math]::Round(($info.MaxClock * $defaults[$i]) / 50) * 50
            $row = New-TuningSlider -Panel $vs -Label $bands[$i] -Min 300 -Max ([double]$info.MaxClock) -Value ([double]$v) -Unit 'MHz' -Step 15
            $script:TuneCurveSliders += $row.Slider
        }
        $state = New-Object System.Windows.Controls.TextBlock
        $state.Text = if ($script:GpuCurveOn) { 'Curve on.' } else { 'Curve off.' }
        $state.FontFamily = New-Object System.Windows.Media.FontFamily $script:FMono
        $state.FontSize = 11.5
        $state.Foreground = Br 'ink3'
        $state.Margin = [System.Windows.Thickness]::new(0, 8, 0, 0)
        [void]$vs.Children.Add($state)
        $script:GpuCurveState = $state

        $start = New-Object System.Windows.Controls.Button
        $start.Content = 'Start custom curve'
        $start.Style = $window.FindResource('Primary')
        $start.Margin = [System.Windows.Thickness]::new(0, 9, 8, 0)
        $start.Add_Click({ Start-NvidiaCurve -Caps @($script:TuneCurveSliders | ForEach-Object { [double]$_.Value }) })
        [void]$vs.Children.Add($start)

        $presets = New-Object System.Windows.Controls.StackPanel
        $presets.Orientation = 'Horizontal'
        $presets.Margin = [System.Windows.Thickness]::new(0, 8, 0, 0)
        foreach ($preset in @(
            @{ Name = 'Quiet'; Pct = @(0.60, 0.50, 0.40) }
            @{ Name = 'Balanced'; Pct = @(0.80, 0.70, 0.60) }
            @{ Name = 'Performance'; Pct = @(1.00, 0.95, 0.90) }
        )) {
            $b = New-Object System.Windows.Controls.Button
            $b.Content = $preset.Name
            $b.Style = $window.FindResource('Flat')
            $b.Margin = [System.Windows.Thickness]::new(0, 0, 8, 0)
            $vals = @($preset.Pct | ForEach-Object { [double]([math]::Round(($info.MaxClock * $_) / 50) * 50) })
            $b.Tag = $vals
            $b.Add_Click({
                param($s, $e)
                $vals = @($s.Tag)
                for ($j = 0; $j -lt $script:TuneCurveSliders.Count; $j++) {
                    $script:TuneCurveSliders[$j].Value = $vals[$j]
                }
                Start-NvidiaCurve -Caps $vals
            })
            [void]$presets.Children.Add($b)
        }
        [void]$vs.Children.Add($presets)

        $stop = New-Object System.Windows.Controls.Button
        $stop.Content = 'Stop curve'
        $stop.Style = $window.FindResource('Flat')
        $stop.Margin = [System.Windows.Thickness]::new(0, 9, 8, 0)
        $stop.Add_Click({
            Stop-NvidiaCurve
            Show-Toast 'Curve stopped. The last clock cap is still set until Stop and reset.'
        })
        [void]$vs.Children.Add($stop)
        $reset = New-Object System.Windows.Controls.Button
        $reset.Content = 'Stop and reset'
        $reset.Style = $window.FindResource('Flat')
        $reset.Margin = [System.Windows.Thickness]::new(0, 4, 0, 0)
        $reset.Add_Click({ Reset-GpuTuning })
        [void]$vs.Children.Add($reset)
        $vc.Child = $vs
        [void]$root.Children.Add($vc)
    } else {
        $none = New-Object System.Windows.Controls.Border
        $none.Style = $window.FindResource('Card')
        $none.Margin = [System.Windows.Thickness]::new(0, 0, 0, 10)
        $ns = New-Object System.Windows.Controls.StackPanel
        $nt = New-Object System.Windows.Controls.TextBlock
        $nt.Text = 'No NVIDIA card was found'
        $nt.FontSize = 15
        $nt.FontWeight = 'SemiBold'
        $nt.Foreground = Br 'ink'
        [void]$ns.Children.Add($nt)
        $nd = New-Object System.Windows.Controls.TextBlock
        $nd.Text = 'The NVIDIA driver and nvidia-smi are needed for this page. AMD and Intel tuning needs the card maker app. This app does not fake those controls.'
        $nd.FontSize = 12.5
        $nd.Foreground = Br 'ink3'
        $nd.TextWrapping = 'Wrap'
        $nd.Margin = [System.Windows.Thickness]::new(0, 4, 0, 0)
        [void]$ns.Children.Add($nd)
        $none.Child = $ns
        [void]$root.Children.Add($none)
    }

    $cpuCard = New-Object System.Windows.Controls.Border
    $cpuCard.Style = $window.FindResource('Card')
    $cpuCard.Margin = [System.Windows.Thickness]::new(0, 0, 0, 8)
    $cp = New-Object System.Windows.Controls.StackPanel
    $cpt = New-Object System.Windows.Controls.TextBlock
    $cpt.Text = 'CPU'
    $cpt.FontSize = 15
    $cpt.FontWeight = 'SemiBold'
    $cpt.Foreground = Br 'ink'
    [void]$cp.Children.Add($cpt)
    $cpu = $null
    try { $cpu = @(Get-CimInstance Win32_Processor -ErrorAction Stop)[0] } catch { }
    $cname = if ($cpu) { "$($cpu.Name)".Trim() } else { 'Not reported' }
    $cmhz = if ($cpu) { [int]$cpu.MaxClockSpeed } else { 0 }
    $cores = if ($cpu) { [int]$cpu.NumberOfCores } else { 0 }
    $cpd = New-Object System.Windows.Controls.TextBlock
    $cpd.Text = "$cname    |    $cmhz MHz    |    $cores cores"
    $cpd.FontFamily = New-Object System.Windows.Media.FontFamily $script:FMono
    $cpd.FontSize = 11.5
    $cpd.Foreground = Br 'ink3'
    $cpd.TextWrapping = 'Wrap'
    $cpd.Margin = [System.Windows.Thickness]::new(0, 4, 0, 0)
    [void]$cp.Children.Add($cpd)
    $cpn = New-Object System.Windows.Controls.TextBlock
    $cpn.Text = 'CPU overclocking is set in the BIOS. Windows cannot change CPU voltage, base clock or the CPU fan curve safely, so this page does not try.'
    $cpn.FontSize = 12.5
    $cpn.Foreground = Br 'warn'
    $cpn.TextWrapping = 'Wrap'
    $cpn.Margin = [System.Windows.Thickness]::new(0, 7, 0, 0)
    [void]$cp.Children.Add($cpn)
    $cpuCard.Child = $cp
    [void]$root.Children.Add($cpuCard)
    return $root
}

function Show-Tuning {
    Begin-ListBuild
    [void]$script:ListPanel.Children.Add((New-TuningPanel))
    $script:ListBuilding = $true
    Complete-ListBuild
}



# ---------------------------------------------------------------- wiring

function Show-MoreMenu {
    $m = $window.FindName('MoreMenu')
    if (-not $m) { return }
    $pb = $window.FindName('BtnPutBack')
    if ($pb) {
        $saved = @($script:Backup.Keys).Count
        $pb.Content = if ($saved -gt 0) { "Put back my values ($saved)" } else { 'Put back my values' }
        $pb.ToolTip = if ($saved -gt 0) { "Returns $saved values saved before this app changed them" } else { 'No saved values yet. Apply a change first.' }
        $pb.IsEnabled = $saved -gt 0
    }
    $top = 210
    $bar = $window.FindName('ActionBar')
    $parent = $m.Parent
    if ($bar -and $bar.IsVisible -and $parent) {
        $pt = $bar.TranslatePoint([System.Windows.Point]::new(0, $bar.ActualHeight), $parent)
        $top = [int][Math]::Round($pt.Y + 4)
    }
    $m.Margin = [System.Windows.Thickness]::new(0, $top, 28, 0)
    $m.Visibility = 'Visible'
    $m.UpdateLayout()
    if ($parent -and $m.ActualHeight -gt 0) {
        $maxTop = [Math]::Max(0, $parent.ActualHeight - $m.ActualHeight - 8)
        if ($top -gt $maxTop) {
            $top = [int]$maxTop
            $m.Margin = [System.Windows.Thickness]::new(0, $top, 28, 0)
        }
    }
}

function Hide-MoreMenu {
    $m = $window.FindName('MoreMenu')
    if ($m) { $m.Visibility = 'Collapsed' }
}

function Toggle-MoreMenu {
    $m = $window.FindName('MoreMenu')
    if (-not $m) { return }
    if ($m.Visibility -eq 'Visible') { Hide-MoreMenu } else { Show-MoreMenu }
}

$script:SearchTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:SearchTimer.Interval = [TimeSpan]::FromMilliseconds(400)
$script:SearchTimer.Add_Tick({
    $script:SearchTimer.Stop()
    if ($script:Filter -ne 'Games') { Show-List }
})

function Select-SafeFixes {
    $n = 0
    foreach ($t in $script:Tweaks) {
        if (-not $t.OneShot -and -not $t.Exp -and -not $script:Applied[$t.Id]) {
            if (-not $script:State[$t.Id]) { $n++ }
            $script:State[$t.Id] = $true
        }
    }
    Show-List
    $script:Status.Text = "Selected $(Get-CountText $n 'safe change')."
    Write-Log "Selected every base change without an experimental tag ($n newly selected). Game options stay off."
    Show-Toast "Selected $(Get-CountText $n 'safe change'). Review them, then press Apply."
}

function Clear-Ticks {
    $n = 0
    foreach ($t in $script:Active) {
        if (-not $t.OneShot -and $script:State[$t.Id]) { $script:State[$t.Id] = $false; $n++ }
    }
    Show-List
    $script:Status.Text = 'Selection cleared.'
    Write-Log "Cleared $(Get-CountText $n 'selection')."
    Show-Toast 'Every selection is off. Applied changes stay on until you restore the defaults.'
}

function Rescan-State {
    Reset-DetectCache
    Show-List
    $script:Status.Text = Get-ReadyStatusText
    Show-Toast 'Read the current state of this PC again.'
}

$script:SearchBox.Add_TextChanged({
    param($s, $e)
    if ($script:SuppressSearch) { return }
    $script:Search = "$($s.Text)".Trim()
    $script:SearchHint.Visibility = if ($script:Search) { 'Collapsed' } else { 'Visible' }
    $script:SearchTimer.Stop()
    $script:SearchTimer.Start()
})

$window.FindName('NavAll').Add_Click({ Set-Nav 'All' })
$window.FindName('NavSystem').Add_Click({ Set-Nav 'System' })
$window.FindName('NavPrivacy').Add_Click({ Set-Nav 'Privacy' })
$window.FindName('NavDebloat').Add_Click({ Set-Nav 'Debloat' })
$window.FindName('NavApps').Add_Click({ Set-Nav 'Apps' })
$window.FindName('NavNetwork').Add_Click({ Set-Nav 'Network' })
$window.FindName('NavPing').Add_Click({ Set-Nav 'Ping' })
$window.FindName('NavGames').Add_Click({ Set-Nav 'Games' })
$window.FindName('NavVisual').Add_Click({ Set-Nav 'Visual' })
$window.FindName('NavRegistry').Add_Click({ Set-Nav 'Registry' })
$window.FindName('NavMaintenance').Add_Click({ Set-Nav 'Maintenance' })
$window.FindName('NavTuning').Add_Click({ Set-Nav 'Tuning' })

$window.FindName('ChipAll').Add_Click({ Set-StateFilter 'All' })
$window.FindName('ChipActive').Add_Click({ Set-StateFilter 'Active' })
$window.FindName('ChipTicked').Add_Click({ Set-StateFilter 'Selected' })
$window.FindName('ChipOff').Add_Click({ Set-StateFilter 'Off' })

$script:BtnApply.Add_Click({ Invoke-Apply })
$script:BtnUndo.Add_Click({ Hide-MoreMenu; Invoke-Undo })
$window.FindName('BtnPutBack').Add_Click({ Hide-MoreMenu; Invoke-PutBack })
$script:BtnScan.Add_Click({ Hide-MoreMenu; Rescan-State })
$window.FindName('RestoreChk').Add_Checked({ Save-Settings })
$window.FindName('RestoreChk').Add_Unchecked({ Save-Settings })
$script:BtnSafe.Add_Click({ Select-SafeFixes })
$script:BtnClear.Add_Click({ Clear-Ticks })
$window.FindName('BtnMore').Add_Click({ Toggle-MoreMenu })
$window.FindName('BtnThemeToggle').Add_Click({ Hide-MoreMenu; Set-Theme $(if ($script:Theme -eq 'Panel') { 'Paper' } else { 'Panel' }) })
$window.FindName('BtnLog').Add_Click({ Toggle-LogDrawer })
$window.FindName('BtnCloseLog').Add_Click({ Close-LogDrawer })
$window.FindName('BtnCopyLog').Add_Click({
    try {
        Set-Clipboard -Value $script:LogBox.Text
        Show-Toast 'Activity log copied.'
    } catch { Show-Toast 'Could not copy the log.' 'danger' }
})
$window.FindName('BtnOpenLog').Add_Click({ try { Start-Process notepad.exe $script:LogPath } catch { Show-Toast 'Could not open the log file.' 'danger' } })
$window.FindName('BtnOpenLogMenu').Add_Click({ Hide-MoreMenu; try { Start-Process notepad.exe $script:LogPath } catch { Show-Toast 'Could not open the log file.' 'danger' } })
$window.FindName('BtnAbout').Add_Click({
    Hide-MoreMenu
    $about = "A local build, no version number. $($script:Tweaks.Count) Windows changes and $($script:GameOptions.Count) per game. No telemetry leaves this PC.`r`n`r`nBefore each change the app saves the old value, so More > Put back my values can return it.`r`n`r`nLog: $($script:LogPath)`r`nSettings: $($script:SettingsPath)`r`nValue backup: $($script:BackupPath)"
    [void](Show-AppDialog -Title 'About' -Body $about -OkText 'Close' -Info)
})
$window.Add_PreviewMouseDown({
    param($s, $e)
    $m = $window.FindName('MoreMenu')
    if (-not $m -or $m.Visibility -ne 'Visible') { return }
    $mp = $e.GetPosition($m)
    $inside = ($mp.X -ge 0 -and $mp.Y -ge 0 -and $mp.X -le $m.ActualWidth -and $mp.Y -le $m.ActualHeight)
    $b = $window.FindName('BtnMore')
    $bp = $e.GetPosition($b)
    $onButton = ($bp.X -ge 0 -and $bp.Y -ge 0 -and $bp.X -le $b.ActualWidth -and $bp.Y -le $b.ActualHeight)
    if ((-not $inside) -and (-not $onButton)) { Hide-MoreMenu }
})
$window.Add_Deactivated({ Hide-MoreMenu })
$window.FindName('SearchBox').Add_LostKeyboardFocus({
    if (-not $window.FindName('SearchBox').Text) { $script:SearchHint.Visibility = 'Visible' }
})

function Restore-SavedGameTicks {
    foreach ($savedId in $script:SavedTickIds) {
        if ($savedId -notlike 'game|*') { continue }
        if (@($script:GameTweaks | Where-Object { $_.Id -eq $savedId }).Count -gt 0) { $script:State[$savedId] = $true }
    }
    $script:SavedTickIds = @()
    Update-SelectionCounter
}

$window.Add_PreviewKeyDown({
    param($s, $e)
    $mods = [System.Windows.Input.Keyboard]::Modifiers
    if ($script:ModalOpen) {
        if ($e.Key -eq [System.Windows.Input.Key]::Escape) {
            $script:DialogAnswer = $false
            if ($script:DialogFrame) { $script:DialogFrame.Continue = $false }
            $e.Handled = $true
        }
        return
    }
    if ($e.Key -eq 'K' -and ($mods -band [System.Windows.Input.ModifierKeys]::Control)) {
        [void]$script:SearchBox.Focus()
        $script:SearchBox.SelectAll()
        $e.Handled = $true
    } elseif ($e.Key -eq 'Enter' -and ($mods -band [System.Windows.Input.ModifierKeys]::Control)) {
        Invoke-Apply
        $e.Handled = $true
    } elseif ($e.Key -eq 'Escape') {
        if ($window.FindName('MoreMenu').Visibility -eq 'Visible') { Hide-MoreMenu; $e.Handled = $true }
        elseif ($window.FindName('Overlay').Visibility -eq 'Visible') {
            $script:DialogAnswer = $false
            if ($script:DialogFrame) { $script:DialogFrame.Continue = $false }
            $e.Handled = $true
        } elseif ($script:SearchBox.Text) {
            $script:SearchBox.Text = ''
            $e.Handled = $true
        }
    } elseif ($e.Key -eq 'F5') {
        Rescan-State
        $e.Handled = $true
    }
})

$window.Add_Closing({
    try { Reset-GpuTuning -Quiet } catch { }
    Save-Settings
    $script:Closing = $true
    Write-Log 'Window closed.'
    if ($script:TempRunFile -and -not $script:KeepTempFile -and (Test-Path -LiteralPath $script:TempRunFile)) {
        Remove-Item -LiteralPath $script:TempRunFile -Force -ErrorAction SilentlyContinue
    }
})


if ($SmokeTest -or $SliderTest) {
    $script:Games = @(Get-InstalledGames)
    Build-GameTweaks
    Write-Log ("Test mode game scan: {0} game(s)" -f $script:Games.Count)
} else {
    $script:GamesLoaded = $false
    $window.Add_ContentRendered({
        if ($script:GamesLoaded) { return }
        $script:GamesLoaded = $true
        if (-not $script:ListBuilt) {
            $script:ListBuilt = $true
            $script:Status.Text = 'Reading this PC...'
            DoEvents
            Reset-DetectCache
            if ($script:StartTab -eq 'Games' -and -not $script:GamesReady) {
                try { Initialize-Games } catch { Write-Log ('Game scan failed: ' + $_.Exception.Message) 'error' }
            } elseif (-not $script:GamesReady) {
                $script:GameInitPending = $true
            }
            Set-Nav $script:StartTab
            Write-Log ("{0} tweaks ready. Log file: {1}" -f $script:Active.Count, $script:LogPath)
        }
        Update-Chrome
        $window.Dispatcher.BeginInvoke([Action]{ $script:Scroll.ScrollToTop() }, [System.Windows.Threading.DispatcherPriority]::Background) | Out-Null
        if ($script:Status -and -not $script:ListBuilding -and -not $script:GameInitPending) {
            $script:Status.Text = Get-ReadyStatusText
        }
    })
}

$savedTab = Get-Setting 'Tab' 'All'
if (-not $PSBoundParameters.ContainsKey('StartTab') -and $savedTab) { $StartTab = $savedTab }
if ($StartTab -notin 'All', 'System', 'Privacy', 'Debloat', 'Apps', 'Network', 'Games', 'Ping', 'Visual', 'Registry', 'Maintenance', 'Tuning') { $StartTab = 'All' }
$script:StartTab = $StartTab
if ($SmokeTest -or $SliderTest -or $SearchTest) {
    Reset-DetectCache
    Set-Nav $StartTab
    Write-Log ("{0} tweaks ready. Log file: {1}" -f $script:Active.Count, $script:LogPath)
} else {
    $script:Status.Text = 'Reading this PC...'
}

if ($SearchTest) {
    Set-Nav 'All'
    $allCount = $script:ListPanel.Children.Count
    $script:Search = 'dns'
    Show-List
    $hitCount = $script:ListPanel.Children.Count
    $matches = @($script:Tweaks | Where-Object { $_.Name.ToLower().Contains('dns') -or $_.Desc.ToLower().Contains('dns') }).Count
    $script:Search = 'zzzz-no-such-tweak'
    Show-List
    $zeroCount = $script:ListPanel.Children.Count
    $script:Search = ''
    Show-List
    Set-Nav 'Apps'
    $script:Search = 'Ollama'
    Show-List
    $appOne = $script:AppMatchCount
    $script:Search = 'AI'
    Show-List
    $appAi = $script:AppMatchCount
    $firstApp = @($script:AppChecks | Select-Object -First 1)
    $selectedId = if ($firstApp) { $firstApp[0].Tag.Id } else { '' }
    if ($firstApp) { $firstApp[0].IsChecked = $true }
    $script:Search = 'zzzz-no-such-app'
    Show-List
    $appZero = $script:AppMatchCount
    $script:Search = ''
    Show-List
    $restored = @($script:AppChecks | Where-Object { $_.Tag.Id -eq $selectedId -and $_.IsChecked }).Count
    $fails = 0
    if ($matches -eq 0) { Write-Host 'FAIL: no tweak matches dns'; $fails++ }
    if ($hitCount -ge $allCount) { Write-Host ("FAIL: search did not narrow the list ({0} vs {1})" -f $hitCount, $allCount); $fails++ }
    if ($zeroCount -ge $hitCount) { Write-Host ("FAIL: a missing term still shows {0} items" -f $zeroCount); $fails++ }
    if ($appOne -ne 1) { Write-Host ("FAIL: app search Ollama returned {0}" -f $appOne); $fails++ }
    if ($appAi -ne 18) { Write-Host ("FAIL: app search AI returned {0}" -f $appAi); $fails++ }
    if ($appZero -ne 0) { Write-Host ("FAIL: app search missing term returned {0}" -f $appZero); $fails++ }
    if (-not $selectedId -or $restored -ne 1) { Write-Host "FAIL: app tick was not kept across search"; $fails++ }
    Write-Host ("SEARCH TEST all={0} dns={1} matches={2} none={3} apps=ollama:{4}/ai:{5}/none:{6} kept={7} fails={8}" -f $allCount, $hitCount, $matches, $zeroCount, $appOne, $appAi, $appZero, $restored, $fails)
    $window.Close()
    $global:LASTEXITCODE = $fails
    if ($script:InMemory) { return }
    exit $fails
}

if ($SliderTest) {
    Set-Nav 'Games'
    $fails = 0
    $g = $script:Games | Select-Object -First 1
    if (-not $g) { Write-Host 'FAIL: no games found to test'; $global:LASTEXITCODE = 1; if ($script:InMemory) { return }; exit 1 }
    $sl = $script:GameSliders[$g.Id]
    if (-not $sl) { Write-Host 'FAIL: no slider was built for the first game'; $global:LASTEXITCODE = 1; if ($script:InMemory) { return }; exit 1 }
    $checks = $script:GameChecks[$g.Id]

    $sl.Value = 75
    $wantOn = 0
    foreach ($opt in $script:GameOptions) {
        $cb = $checks[$opt.Id]
        if (-not $cb -or -not $cb.IsEnabled) { continue }
        $want = ([int]$opt.Level -le 75)
        if ($want) { $wantOn++ }
        if ([bool]$cb.IsChecked -ne $want) { Write-Host ("FAIL: at 75, {0} is {1}" -f $opt.Id, $cb.IsChecked); $fails++ }
    }
    if ($wantOn -eq 0) { Write-Host 'FAIL: 75 ticked nothing'; $fails++ }

    $at75 = "$($script:BtnApply.Content)"
    $at75Label = $script:GameSelLabels[$g.Id].Text
    $stateOn = @($script:GameTweaks | Where-Object { $_.Game.Id -eq $g.Id -and $script:State[$_.Id] }).Count
    Write-Host ("DEBUG at75: state={0} btn='{1}' label='{2}' sliders={3}" -f $stateOn, $at75, $at75Label, $script:GameSliders.Count)

    if ($at75 -notmatch 'Apply (\d+) change') {
        Write-Host "FAIL: apply button has no count: $at75"
        $fails++
    } elseif ([int]$Matches[1] -lt $wantOn) {
        Write-Host ("FAIL: apply count {0} is below the {1} ticked boxes" -f $Matches[1], $wantOn)
        $fails++
    }
    if ($at75Label -eq 'off') {
        Write-Host 'FAIL: the label still says off at 75'
        $fails++
    }

    $sl.Value = 100
    foreach ($opt in $script:GameOptions) {
        $cb = $checks[$opt.Id]
        if ($cb -and $cb.IsEnabled -and -not $cb.IsChecked) { Write-Host ("FAIL: at 100, {0} is off" -f $opt.Id); $fails++ }
    }
    $sl.Value = 0
    foreach ($opt in $script:GameOptions) {
        $cb = $checks[$opt.Id]
        if ($cb -and $cb.IsEnabled -and $cb.IsChecked) { Write-Host ("FAIL: at 0, {0} is on" -f $opt.Id); $fails++ }
    }

    Write-Host ("SLIDER TEST game='{0}' ticked75={1} apply75='{2}' label75='{3}' fails={4}" -f $g.Name, $wantOn, $at75, $at75Label, $fails)
    $window.Close()
    $global:LASTEXITCODE = $fails
    if ($script:InMemory) { return }
    exit $fails
}

if ($SmokeTest) {
    foreach ($f in 'System', 'Privacy', 'Debloat', 'Apps', 'Network', 'Ping', 'Visual', 'Registry', 'Maintenance', 'Tuning', 'Games') { Set-Nav $f }
    Set-Nav 'All'
    $appliedCount = @($script:Active | Where-Object { $script:Applied[$_.Id] }).Count
    Show-MoreMenu
    $menuOpen = $window.FindName('MoreMenu').Visibility
    Hide-MoreMenu
    Set-StateFilter 'Active'
    $activeCards = $script:ListPanel.Children.Count
    Set-StateFilter 'All'
    Set-Nav 'All'
    Write-Host ("SMOKE OK: {0} cards, {1} applied, {2} log lines, more menu {3}, active view {4}." -f $script:ListPanel.Children.Count, $appliedCount, ($script:LogBox.Text -split "`n").Count, $menuOpen, $activeCards)
    $window.Close()
    $global:LASTEXITCODE = 0
    if ($script:InMemory) { return }
    exit 0
}

if ($FeatureTest) {
    $fails = 0
    $apps = @($script:AppCatalog)
    if ($apps.Count -ne 148) { Write-Host "FAIL: app catalog has $($apps.Count) entries, expected 148"; $fails++ }
    $ids = @{}
    foreach ($app in $apps) {
        foreach ($field in 'Group', 'Name', 'Id', 'Desc') {
            if (-not $app.$field) { Write-Host "FAIL: app '$($app.Name)' has no $field"; $fails++ }
        }
        if ($ids.ContainsKey($app.Id)) { Write-Host "FAIL: duplicate app id '$($app.Id)'"; $fails++ }
        $ids[$app.Id] = $true
        if ($app.Group -notin $script:AppGroupOrder) { Write-Host "FAIL: app '$($app.Name)' has bad group '$($app.Group)'"; $fails++ }
        if ($app.Id -notmatch '^[A-Za-z0-9._+-]+$') { Write-Host "FAIL: app id '$($app.Id)' has an unexpected character"; $fails++ }
    }
    foreach ($group in $script:AppGroupOrder) {
        if (@($apps | Where-Object { $_.Group -eq $group }).Count -eq 0) { Write-Host "FAIL: app group '$group' is empty"; $fails++ }
    }
    $gpu = Get-NvidiaInfo
    if ($gpu) {
        if (-not $gpu.Name -or $gpu.MaxClock -le 0) { Write-Host 'FAIL: NVIDIA info has no name or maximum clock'; $fails++ }
        if ($null -eq (Get-NvidiaTemp)) { Write-Host 'WARN: NVIDIA temperature is not readable' }
    }
    if (-not (Get-WingetExe)) { Write-Host 'WARN: winget was not found; install controls would be disabled' }
    Write-Host ("FEATURE TEST apps={0} unique={1} gpu='{2}' fails={3}" -f $apps.Count, $ids.Count, $(if ($gpu) { $gpu.Name } else { 'none' }), $fails)
    $global:LASTEXITCODE = $fails
    if ($script:InMemory) { return }
    exit $fails
}
$script:Status.Text = Get-ReadyStatusText

# A second run signals the focus event. Bring this window to the front.
$script:FocusTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:FocusTimer.Interval = [TimeSpan]::FromMilliseconds(300)
$script:FocusTimer.Add_Tick({
    if (-not $script:FocusEvent) { return }
    if (-not $script:FocusEvent.WaitOne(0)) { return }
    try {
        if ($window.WindowState -eq [System.Windows.WindowState]::Minimized) { $window.WindowState = [System.Windows.WindowState]::Normal }
        $window.Show()
        $window.Activate()
        $helper = New-Object -TypeName System.Windows.Interop.WindowInteropHelper -ArgumentList $window
        [void][Jordans.Focus]::SetForegroundWindow($helper.Handle)
    } catch { }
})
$script:FocusTimer.Start()

if ($ApplyTest) {
    $script:ApplyTestResult = 1
    $script:ApplyTestTimer = New-Object System.Windows.Threading.DispatcherTimer
    $script:ApplyTestTimer.Interval = [TimeSpan]::FromMilliseconds(4000)
    $script:ApplyTestTimer.Add_Tick({
        $script:ApplyTestTimer.Stop()
        $script:TestAutoOk = $true
        $fail = 0
        $probe = 'HKCU:\Software\JordansPCOptimizerTest'
        $testDir = Join-Path ([IO.Path]::GetTempPath()) ('jpo-e2e-' + [guid]::NewGuid().ToString('N'))
        $oldSettings = $script:SettingsPath
        $oldBackup = $script:BackupPath
        $oldApplied = $script:AppliedPath
        $oldActive = $script:Active
        try {
            New-Item -ItemType Directory -Path $testDir -Force | Out-Null
            $script:SettingsPath = Join-Path $testDir 'settings.json'
            $script:BackupPath = Join-Path $testDir 'backup.json'
            $script:AppliedPath = Join-Path $testDir 'applied.json'
            $script:AppliedLog = [ordered]@{}
            $script:Backup = [ordered]@{}
            if (Test-Path -LiteralPath $probe) { Remove-Item -LiteralPath $probe -Recurse -Force -ErrorAction SilentlyContinue }
            $test = New-Tweak -Id 'e2e-value' -Name 'E2E test value' -Cat 'System' -Desc 'Test only. Writes a value in the app test key.' -Reg @(@{ Path = $probe; Name = 'E2E'; Value = 1 })
            $script:Active = @($script:Tweaks) + @($test)
            $script:Filter = 'All'
            $script:StateFilter = 'All'
            $script:State['e2e-value'] = $true
            $script:Applied['e2e-value'] = $false
            $restore = $window.FindName('RestoreChk')
            if ($restore) { $restore.IsChecked = $false }
            New-Item -Path $probe -Force | Out-Null
            New-ItemProperty -LiteralPath $probe -Name 'E2E' -Value 7 -PropertyType DWord -Force | Out-Null

            Invoke-Apply
            $applied = Get-RegValue $probe 'E2E'
            if ($applied -ne 1) { Write-Host "FAIL: apply left '$applied', expected 1"; $fail++ }
            $saved = @($script:Backup.Keys).Count
            if ($saved -ne 1) { Write-Host "FAIL: $saved values were saved, expected 1"; $fail++ }
            $fileThere = Test-Path -LiteralPath $script:BackupPath
            if (-not $fileThere) {
                Write-Host 'FAIL: apply did not write the backup file'
                $fail++
            } else {
                try {
                    $onDisk = @((Get-Content -LiteralPath $script:BackupPath -Raw -ErrorAction Stop | ConvertFrom-Json).Items)
                    if (@($onDisk | Where-Object { $_.Name -eq 'E2E' }).Count -ne 1) {
                        Write-Host 'FAIL: the backup file does not hold the test value'
                        $fail++
                    }
                } catch {
                    Write-Host ('FAIL: the backup file cannot be read: ' + $_.Exception.Message)
                    $fail++
                }
            }

            $logThere = Test-Path -LiteralPath $script:AppliedPath
            if (-not $logThere) {
                Write-Host 'FAIL: apply did not write applied.json'
                $fail++
            } elseif ((Get-Content -LiteralPath $script:AppliedPath -Raw) -notmatch 'e2e-value') {
                Write-Host 'FAIL: applied.json does not name the test change'
                $fail++
            }

            Set-RegValue -Path $probe -Name 'E2E' -Value 5 -Kind DWord
            $outside = Get-RegValue $probe 'E2E'
            if ($outside -ne 5) { Write-Host "FAIL: the outside change left '$outside', expected 5"; $fail++ }

            Invoke-PutBack
            $back = Get-RegValue $probe 'E2E'
            if ($back -ne 7) { Write-Host "FAIL: put back left '$back', expected 7"; $fail++ }
            $left = @($script:Backup.Keys).Count
            if ($left -ne 0) { Write-Host "FAIL: $left values stayed in the backup"; $fail++ }
            if (Test-Path -LiteralPath $script:BackupPath) { Write-Host 'FAIL: the backup file stayed'; $fail++ }
            Write-Host ("APPLY TEST applied={0} saved={1} file={2} outside={3} putback={4} left={5} fails={6} history={7}" -f $applied, $saved, $fileThere, $outside, $back, $left, $fail, $logThere)
        } catch {
            Write-Host ('FAIL: apply test crashed: ' + $_.Exception.Message)
            $fail++
        } finally {
            $script:Recording = $false
            $script:TestAutoOk = $false
            if (Test-Path -LiteralPath $probe) { Remove-Item -LiteralPath $probe -Recurse -Force -ErrorAction SilentlyContinue }
            $script:SettingsPath = $oldSettings
            $script:BackupPath = $oldBackup
            $script:AppliedPath = $oldApplied
            Import-AppliedLog
            $script:Active = $oldActive
            $script:State.Remove('e2e-value')
            $script:Applied.Remove('e2e-value')
            $script:Backup = [ordered]@{}
            Import-Backup
            if (Test-Path -LiteralPath $testDir) { Remove-Item -LiteralPath $testDir -Recurse -Force -ErrorAction SilentlyContinue }
        }
        $script:ApplyTestResult = $fail
        $window.Close()
    })
    $script:ApplyTestTimer.Start()
}

[void]$window.ShowDialog()
if ($ApplyTest) { exit ([int]$script:ApplyTestResult) }
