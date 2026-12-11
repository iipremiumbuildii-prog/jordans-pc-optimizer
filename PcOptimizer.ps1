#requires -version 5.1
<#
    Jordans PC Optimizer
    --------------------
    A single-file Windows optimizer with a dark WPF interface.
    Every change is a checkbox with a risk badge. Changes marked
    EXPERIMENTAL can break things on some machines, so try them one at a time.

    Run:  Right-click "Start Jordans PC Optimizer.cmd" -> Run, or use the one line in README.md
    Test: powershell -File PcOptimizer.ps1 -SelfTest
#>
[CmdletBinding()]
param([switch]$SelfTest, [switch]$SmokeTest, [switch]$NoElevate, [switch]$SliderTest, [switch]$SearchTest, [switch]$TakeOver, [string]$StartTab = 'All')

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

function Set-Svc {
    param([string]$Name, [string]$StartupType, [switch]$Stop)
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
    New-Tweak -Id 'dns-cloudflare' -Name 'Use Cloudflare DNS (1.1.1.1)' -Cat 'Network' -Risk 'Medium' -Desc 'Sets every connected adapter to Cloudflare DNS. Often faster resolution than the router default.' -Note 'Undo puts the adapters back to automatic (DHCP) DNS.' -Detect {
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
        Checkpoint-Computer -Description 'Jordans PC Optimizer' -RestorePointType 'MODIFY_SETTINGS' -ErrorAction Stop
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

    New-Tweak -Id 'defender-samples' -Name 'Stop sending file samples to Microsoft' -Cat 'Privacy' -Risk 'Low' -Desc 'Windows Defender still scans, but it stops uploading files it is unsure about.' -Detect {
        (Get-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows Defender\Spynet' 'SubmitSamplesConsent') -eq 2
    } -Apply {
        Set-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows Defender\Spynet' 'SubmitSamplesConsent' 2
    } -Undo {
        Set-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows Defender\Spynet' 'SubmitSamplesConsent' 1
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
        Apply = { param($g) Add-MpPreference -ExclusionPath $g.Folder -ErrorAction Stop }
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
# Metaphor: a machinist's bench panel. Warm graphite, safety amber, calibration
# ticks, condensed industrial headings, mono numerals. One accent colour, used
# only for the primary action, the active tab mark and applied rows.

$script:Tokens = @{
    Panel = @{
        bg0 = '#17140F'; bg1 = '#1D1913'; bg2 = '#241F17'; bg3 = '#2C261C'
        line = '#332C20'; line2 = '#7A6A4E'
        ink = '#F0E9DA'; ink2 = '#C0B6A2'; ink3 = '#9A8F7B'
        accent = '#E7A33E'; accentInk = '#1A1409'
        danger = '#E27864'; ok = '#8FBF7F'; warn = '#D8B25E'
        tagbg = '#3A2C15'; tagink = '#F2C983'
    }
    Paper = @{
        bg0 = '#F4EFE4'; bg1 = '#ECE5D6'; bg2 = '#E3DACA'; bg3 = '#D8CDB8'
        line = '#D6CBB6'; line2 = '#8F7F66'
        ink = '#211D15'; ink2 = '#4E4736'; ink3 = '#6A6150'
        accent = '#8A520B'; accentInk = '#FFF6E6'
        danger = '#A93A28'; ok = '#3C6A34'; warn = '#7A520C'
        tagbg = '#EAD9BC'; tagink = '#6B4408'
    }
}

$script:FDisplay = 'Bahnschrift, Franklin Gothic Medium, Trebuchet MS'
$script:FBody = 'Corbel, Candara, Trebuchet MS'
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

function Save-Settings {
    try {
        $tickedIds = @($script:Active | Where-Object { -not $_.OneShot -and $script:State[$_.Id] } | ForEach-Object { $_.Id })
        foreach ($savedId in @($script:SavedTickIds)) {
            if ($savedId -like 'game|*' -and $tickedIds -notcontains $savedId) { $tickedIds += $savedId }
        }
        $data = [ordered]@{
            Theme = $script:Theme
            Tab = $script:Filter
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
    param([string]$Name, [switch]$Rebuild)
    if (-not $script:Tokens.ContainsKey($Name)) { $Name = 'Panel' }
    if ($Name -eq $script:Theme) { return }
    if (-not $window -or -not $window.IsLoaded) { $script:Theme = $Name; Save-Settings; return }
    $ok = Show-AppDialog -Title ("Switch to the {0} theme?" -f $Name) -Body 'The app closes and opens again in a second so every colour is redrawn. Ticked changes and window position are kept.' -OkText 'Reopen now' -CancelText 'Keep this theme'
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
        $amber = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString('#E7A33E'))
        $graph = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString('#17140F'))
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
        x:Name="Root" Title="Jordans PC Optimizer" Height="860" Width="1260"
        MinHeight="660" MinWidth="1080" WindowStartupLocation="CenterScreen"
        Background="{DynamicResource bg0}" Foreground="{DynamicResource ink}"
        FontFamily="Corbel, Candara" FontSize="13" UseLayoutRounding="True"
        TextOptions.TextFormattingMode="Display">
  <Window.Resources>
    <SolidColorBrush x:Key="bg0" Color="#17140F"/>
    <SolidColorBrush x:Key="bg1" Color="#1D1913"/>
    <SolidColorBrush x:Key="bg2" Color="#241F17"/>
    <SolidColorBrush x:Key="bg3" Color="#2C261C"/>
    <SolidColorBrush x:Key="line" Color="#332C20"/>
    <SolidColorBrush x:Key="line2" Color="#4A4030"/>
    <SolidColorBrush x:Key="ink" Color="#F0E9DA"/>
    <SolidColorBrush x:Key="ink2" Color="#C0B6A2"/>
    <SolidColorBrush x:Key="ink3" Color="#9A8F7B"/>
    <SolidColorBrush x:Key="accent" Color="#E7A33E"/>
    <SolidColorBrush x:Key="accentInk" Color="#1A1409"/>
    <SolidColorBrush x:Key="danger" Color="#E27864"/>
    <SolidColorBrush x:Key="ok" Color="#8FBF7F"/>
    <SolidColorBrush x:Key="warn" Color="#D8B25E"/>
    <SolidColorBrush x:Key="tagbg" Color="#3A2C15"/>
    <SolidColorBrush x:Key="tagink" Color="#F2C983"/>

    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="{DynamicResource bg1}"/>
      <Setter Property="BorderBrush" Value="{DynamicResource line}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="CornerRadius" Value="4"/>
      <Setter Property="Padding" Value="16,14"/>
    </Style>

    <Style x:Key="Flat" TargetType="Button">
      <Setter Property="Foreground" Value="{DynamicResource ink2}"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="BorderBrush" Value="{DynamicResource line2}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="13,6"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="b" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="4" Padding="{TemplateBinding Padding}" SnapsToDevicePixels="True">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center" RecognizesAccessKey="False"/>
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

    <Style x:Key="Primary" TargetType="Button">
      <Setter Property="Foreground" Value="{DynamicResource accentInk}"/>
      <Setter Property="Background" Value="{DynamicResource accent}"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Padding" Value="16,8"/>
      <Setter Property="FontFamily" Value="Bahnschrift, Franklin Gothic Medium"/>
      <Setter Property="FontSize" Value="13.5"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="b" Background="{TemplateBinding Background}" BorderThickness="1" BorderBrush="Transparent" CornerRadius="4" Padding="{TemplateBinding Padding}" SnapsToDevicePixels="True">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center" RecognizesAccessKey="False"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="b" Property="Background" Value="{DynamicResource ink}"/>
                <Setter Property="Foreground" Value="{DynamicResource bg0}"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="b" Property="Background" Value="{DynamicResource warn}"/>
              </Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True">
                <Setter TargetName="b" Property="BorderBrush" Value="{DynamicResource ink}"/>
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
      <Setter Property="BorderThickness" Value="2,0,0,0"/>
      <Setter Property="Padding" Value="10,7"/>
      <Setter Property="Margin" Value="0,0,0,1"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="HorizontalContentAlignment" Value="Stretch"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="b" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="0" Padding="{TemplateBinding Padding}" SnapsToDevicePixels="True">
              <ContentPresenter HorizontalAlignment="Stretch" VerticalAlignment="Center"/>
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
      <Setter Property="Padding" Value="9,0"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="CaretBrush" Value="{DynamicResource accent}"/>
      <Setter Property="SelectionBrush" Value="{DynamicResource accent}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TextBox">
            <Border x:Name="b" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="3">
              <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsKeyboardFocused" Value="True">
                <Setter TargetName="b" Property="BorderBrush" Value="{DynamicResource accent}"/>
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
            <Grid Height="22" Background="Transparent">
              <Border Height="3" CornerRadius="1" Background="{DynamicResource line2}" VerticalAlignment="Center"/>
              <Track x:Name="PART_Track">
                <Track.DecreaseRepeatButton>
                  <RepeatButton Command="Slider.DecreaseLarge" Focusable="False" Opacity="0" Background="Transparent" BorderThickness="0"/>
                </Track.DecreaseRepeatButton>
                <Track.IncreaseRepeatButton>
                  <RepeatButton Command="Slider.IncreaseLarge" Focusable="False" Opacity="0" Background="Transparent" BorderThickness="0"/>
                </Track.IncreaseRepeatButton>
                <Track.Thumb>
                  <Thumb Width="12" Height="18" Cursor="Hand">
                    <Thumb.Template>
                      <ControlTemplate TargetType="Thumb">
                        <Border Width="12" Height="18" CornerRadius="2" Background="{DynamicResource accent}" BorderBrush="{DynamicResource bg0}" BorderThickness="1"/>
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
              <Border x:Name="Ring" Width="24" Height="24" CornerRadius="3" BorderThickness="1" BorderBrush="Transparent"/>
              <Border x:Name="Box" Width="18" Height="18" CornerRadius="2" BorderThickness="1.5" BorderBrush="{DynamicResource line2}" Background="{DynamicResource bg0}"/>
              <Path x:Name="Tick" Data="M 1 5 L 4 8 L 9.5 1.5" Stroke="{DynamicResource accentInk}" StrokeThickness="2"
                    StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"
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
                <Setter Property="Opacity" Value="0.45"/>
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
                <ColumnDefinition Width="17"/>
                <ColumnDefinition Width="Auto"/>
              </Grid.ColumnDefinitions>
              <Border x:Name="Box" Width="15" Height="15" CornerRadius="2" BorderThickness="1.5" BorderBrush="{DynamicResource line2}" Background="{DynamicResource bg0}" VerticalAlignment="Center"/>
              <Path x:Name="Tick" Grid.Column="0" Data="M 1 4 L 3.2 6.4 L 8 1.2" Stroke="{DynamicResource accentInk}" StrokeThickness="1.8"
                    StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round" Width="10" Height="8"
                    HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
              <ContentPresenter Grid.Column="1" Margin="8,0,0,0" VerticalAlignment="Center"/>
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
                <Setter Property="Opacity" Value="0.6"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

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

    <Style x:Key="PaletteItem" TargetType="ListBoxItem">
      <Setter Property="Foreground" Value="{DynamicResource ink}"/>
      <Setter Property="Padding" Value="10,6"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ListBoxItem">
            <Border x:Name="b" Background="Transparent" BorderBrush="Transparent" BorderThickness="2,0,0,0" CornerRadius="2" Padding="{TemplateBinding Padding}">
              <ContentPresenter/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="b" Property="Background" Value="{DynamicResource bg2}"/>
              </Trigger>
              <Trigger Property="IsSelected" Value="True">
                <Setter TargetName="b" Property="Background" Value="{DynamicResource bg2}"/>
                <Setter TargetName="b" Property="BorderBrush" Value="{DynamicResource accent}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="ToolTip">
      <Setter Property="Background" Value="{DynamicResource bg3}"/>
      <Setter Property="Foreground" Value="{DynamicResource ink}"/>
      <Setter Property="BorderBrush" Value="{DynamicResource line2}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="9,6"/>
      <Setter Property="FontSize" Value="12.5"/>
      <Setter Property="MaxWidth" Value="360"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ToolTip">
            <Border Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="3" Padding="{TemplateBinding Padding}">
              <ContentPresenter/>
            </Border>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="ScrollBar">
      <Setter Property="Width" Value="10"/>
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
                        <Border Background="{DynamicResource line2}" CornerRadius="4" Margin="2,0"/>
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
      <RowDefinition Height="64"/>
      <RowDefinition Height="*"/>
      <RowDefinition Height="62"/>
    </Grid.RowDefinitions>

    <Grid Grid.Row="0" Margin="20,0">
      <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
        <Canvas Width="26" Height="22" Margin="0,0,10,0" VerticalAlignment="Center">
          <Rectangle Canvas.Left="0" Canvas.Top="9" Width="2" Height="6" Fill="{DynamicResource line2}"/>
          <Rectangle Canvas.Left="4" Canvas.Top="5" Width="2" Height="14" Fill="{DynamicResource accent}"/>
          <Rectangle Canvas.Left="8" Canvas.Top="9" Width="2" Height="6" Fill="{DynamicResource line2}"/>
          <Rectangle Canvas.Left="12" Canvas.Top="0" Width="2" Height="22" Fill="{DynamicResource accent}"/>
        </Canvas>
        <StackPanel VerticalAlignment="Center">
          <StackPanel Orientation="Horizontal">
            <TextBlock Text="Jordans" FontFamily="Bahnschrift, Franklin Gothic Medium" FontSize="19" FontWeight="SemiBold" Foreground="{DynamicResource ink}"/>
            <TextBlock Text="PC Optimizer" FontSize="13" Foreground="{DynamicResource ink3}" Margin="6,0,0,1" VerticalAlignment="Bottom"/>
          </StackPanel>
          <TextBlock x:Name="HeaderSub" FontSize="12" Foreground="{DynamicResource ink3}" Margin="0,1,0,0"/>
        </StackPanel>
      </StackPanel>
      <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center">
        <Ellipse x:Name="AdminLed" Width="7" Height="7" Fill="{DynamicResource ok}" VerticalAlignment="Center" Margin="0,0,7,0"/>
        <TextBlock x:Name="AdminText" Text="Administrator" FontSize="12" Foreground="{DynamicResource ink2}" VerticalAlignment="Center"/>
        <Border Width="1" Height="14" Background="{DynamicResource line}" Margin="14,0"/>
        <TextBlock x:Name="HeaderInfo" FontSize="12" Foreground="{DynamicResource ink3}" VerticalAlignment="Center"/>
      </StackPanel>
    </Grid>

    <Grid Grid.Row="1">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="240"/>
        <ColumnDefinition Width="*"/>
      </Grid.ColumnDefinitions>

      <Border Grid.Column="0" Background="{DynamicResource bg1}" BorderBrush="{DynamicResource line}" BorderThickness="0,0,1,0">
        <DockPanel Margin="12,14,12,12">
          <StackPanel DockPanel.Dock="Bottom">
            <Border Height="1" Background="{DynamicResource line}" Margin="0,10,0,10"/>
            <CheckBox x:Name="RestoreChk" Content="Restore point before a batch" IsChecked="True" Style="{StaticResource CheckRow}" FontSize="12" Margin="2,0,0,4" ToolTip="Windows saves a rollback point before the batch runs. It can take 10 seconds and may be skipped if System Restore is off."/>
            <TextBlock Text="Undo puts Windows defaults back, not your old custom values." FontSize="11.5" Foreground="{DynamicResource ink3}" TextWrapping="Wrap" Margin="2,0,0,10"/>
            <Border Height="1" Background="{DynamicResource line}" Margin="0,0,0,10"/>
            <StackPanel Orientation="Horizontal" Margin="0,0,0,6">
              <Button x:Name="ThemePanel" Content="Panel" Style="{StaticResource Flat}" Padding="10,4" FontSize="12" Margin="0,0,4,0"/>
              <Button x:Name="ThemePaper" Content="Paper" Style="{StaticResource Flat}" Padding="10,4" FontSize="12"/>
            </StackPanel>
            <Button x:Name="BtnKeys" Content="Command palette" Style="{StaticResource Flat}" Padding="10,5" FontSize="12" HorizontalContentAlignment="Left" ToolTip="Search every change and action. Shortcut: Ctrl+K"/>
            <TextBlock x:Name="SideFoot" Text="" FontSize="11.5" Foreground="{DynamicResource ink3}" Margin="2,8,0,0"/>
          </StackPanel>

          <StackPanel>
            <Grid>
              <TextBox x:Name="SearchBox" Style="{StaticResource Search}" Height="32" ToolTip="Filter changes by name or description. Ctrl+K opens the command palette."/>
              <TextBlock x:Name="SearchHint" Text="Search changes" IsHitTestVisible="False" Margin="10,0" VerticalAlignment="Center" Foreground="{DynamicResource ink3}" FontSize="13"/>
            </Grid>
            <StackPanel x:Name="NavPanel" Margin="0,14,0,0">
              <Button x:Name="NavAll" Tag="All" Style="{StaticResource Nav}"/>
              <Button x:Name="NavSystem" Tag="System" Style="{StaticResource Nav}"/>
              <Button x:Name="NavPrivacy" Tag="Privacy" Style="{StaticResource Nav}"/>
              <Button x:Name="NavDebloat" Tag="Debloat" Style="{StaticResource Nav}"/>
              <Button x:Name="NavNetwork" Tag="Network" Style="{StaticResource Nav}"/>
              <Button x:Name="NavGames" Tag="Games" Style="{StaticResource Nav}"/>
              <Button x:Name="NavPing" Tag="Ping" Style="{StaticResource Nav}"/>
              <Button x:Name="NavVisual" Tag="Visual" Style="{StaticResource Nav}"/>
              <Button x:Name="NavRegistry" Tag="Registry" Style="{StaticResource Nav}"/>
              <Button x:Name="NavMaintenance" Tag="Maintenance" Style="{StaticResource Nav}"/>
            </StackPanel>
          </StackPanel>
        </DockPanel>
      </Border>

      <Grid Grid.Column="1">
        <Grid.RowDefinitions>
          <RowDefinition Height="*"/>
          <RowDefinition Height="124"/>
        </Grid.RowDefinitions>

        <ScrollViewer x:Name="Scroll" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" Padding="20,14,14,6">
          <StackPanel x:Name="ListPanel" MaxWidth="1080" HorizontalAlignment="Left"/>
        </ScrollViewer>

        <Border Grid.Row="1" Background="{DynamicResource bg0}" BorderBrush="{DynamicResource line}" BorderThickness="0,1,0,0" Padding="20,7,14,8">
          <Grid>
            <Grid.RowDefinitions>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="*"/>
            </Grid.RowDefinitions>
            <Grid Grid.Row="0">
              <TextBlock Text="Activity" FontSize="11.5" Foreground="{DynamicResource ink3}"/>
              <Button x:Name="BtnOpenLog" Content="Open log file" Style="{StaticResource Flat}" Padding="8,2" FontSize="11.5" HorizontalAlignment="Right" BorderThickness="0" ToolTip="Open the text log in Notepad"/>
            </Grid>
            <TextBox Grid.Row="1" x:Name="LogBox" Background="Transparent" BorderThickness="0" Foreground="{DynamicResource ink3}"
                     FontFamily="Cascadia Mono, Consolas" FontSize="11.5" IsReadOnly="True" TextWrapping="Wrap" IsTabStop="False"
                     VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled"/>
          </Grid>
        </Border>
      </Grid>
    </Grid>

    <Grid Grid.Row="2" Margin="20,0">
      <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
        <TextBlock x:Name="StatusText" Text="Ready." FontSize="12.5" Foreground="{DynamicResource ink2}" VerticalAlignment="Center"/>
        <ProgressBar x:Name="Bar" Style="{StaticResource Bar}" Width="120" Height="3" Minimum="0" Maximum="100" Value="0" VerticalAlignment="Center" Margin="12,0,0,0"/>
      </StackPanel>
      <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center">
        <Button x:Name="BtnClear" Content="Clear ticks" Style="{StaticResource Flat}" Margin="0,0,6,0" IsEnabled="False" ToolTip="Unchecks every ticked change. Applied changes stay on until Undo."/>
        <Button x:Name="BtnSafe" Content="Select safe" Style="{StaticResource Flat}" Margin="0,0,6,0" ToolTip="Ticks every change that is not marked experimental. Game options stay off."/>
        <Button x:Name="BtnScan" Content="Rescan" Style="{StaticResource Flat}" Margin="0,0,6,0" ToolTip="Re-reads which changes are active on this PC. Shortcut: F5"/>
        <Button x:Name="BtnUndo" Content="Undo" Style="{StaticResource Flat}" Margin="0,0,10,0" ToolTip="Puts back the Windows defaults for changes marked APPLIED"/>
        <Button x:Name="BtnApply" Content="Apply 0 changes" Style="{StaticResource Primary}" ToolTip="Applies the ticked changes. Shortcut: Ctrl+Enter"/>
      </StackPanel>
    </Grid>

    <Grid x:Name="Overlay" Grid.RowSpan="3" Background="#B8000000" Visibility="Collapsed">
      <Border x:Name="DialogCard" Width="480" Background="{DynamicResource bg1}" BorderBrush="{DynamicResource line2}" BorderThickness="1" CornerRadius="4" Padding="24,20" HorizontalAlignment="Center" VerticalAlignment="Center">
        <StackPanel>
          <TextBlock x:Name="DialogTitle" Text="Confirm" FontFamily="Bahnschrift, Franklin Gothic Medium" FontSize="19" FontWeight="SemiBold" Foreground="{DynamicResource ink}" TextWrapping="Wrap"/>
          <TextBlock x:Name="DialogBody" Text="" FontSize="13" Foreground="{DynamicResource ink2}" TextWrapping="Wrap" Margin="0,9,0,0"/>
          <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,20,0,0">
            <Button x:Name="DialogCancel" Content="Cancel" Style="{StaticResource Flat}" Margin="0,0,8,0"/>
            <Button x:Name="DialogOk" Content="Continue" Style="{StaticResource Primary}"/>
          </StackPanel>
        </StackPanel>
      </Border>
    </Grid>

    <Grid x:Name="Palette" Grid.RowSpan="3" Background="#B8000000" Visibility="Collapsed">
      <Border Width="600" MaxHeight="470" VerticalAlignment="Top" HorizontalAlignment="Center" Margin="0,84,0,0" Background="{DynamicResource bg1}" BorderBrush="{DynamicResource line2}" BorderThickness="1" CornerRadius="4">
        <StackPanel>
          <Grid Margin="12,10,12,4">
            <TextBox x:Name="PaletteInput" Style="{StaticResource Search}" FontSize="15" BorderThickness="0" Background="Transparent" Height="34"/>
            <TextBlock x:Name="PaletteHint" Text="Type a change or an action" IsHitTestVisible="False" Margin="10,0" VerticalAlignment="Center" Foreground="{DynamicResource ink3}" FontSize="15"/>
          </Grid>
          <Border Height="1" Background="{DynamicResource line}"/>
          <ListBox x:Name="PaletteList" Background="Transparent" BorderThickness="0" MaxHeight="330" Margin="6,6,6,4" ItemContainerStyle="{StaticResource PaletteItem}"/>
          <TextBlock Text="Up and Down move   Enter runs   Esc closes" FontSize="11.5" Foreground="{DynamicResource ink3}" Margin="14,0,14,12"/>
        </StackPanel>
      </Border>
    </Grid>

    <Border x:Name="ToastBar" Grid.RowSpan="3" VerticalAlignment="Bottom" HorizontalAlignment="Right" Margin="0,0,20,74" Background="{DynamicResource bg3}" BorderBrush="{DynamicResource line2}" BorderThickness="1" CornerRadius="4" Padding="14,8" Visibility="Collapsed">
      <StackPanel Orientation="Horizontal">
        <Ellipse x:Name="ToastDot" Width="6" Height="6" Fill="{DynamicResource ok}" VerticalAlignment="Center" Margin="0,0,9,0"/>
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
        foreach ($n in 'ListPanel', 'LogBox', 'StatusText', 'Bar', 'BtnApply', 'BtnUndo', 'BtnSafe', 'BtnClear', 'BtnScan', 'HeaderSub', 'HeaderInfo', 'NavPing', 'NavGames', 'NavVisual', 'NavRegistry', 'NavDebloat', 'SearchBox', 'SearchHint', 'RestoreChk', 'ThemePanel', 'ThemePaper', 'BtnKeys', 'PaletteInput', 'PaletteHint', 'PaletteList', 'ToastBar', 'DialogOk', 'DialogCancel', 'AdminText', 'SideFoot') {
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

# Elevation: tweaks need admin rights.
$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
$isAdmin = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

# Single instance: a second run raises the open window and exits.
if (-not $SmokeTest -and -not $SliderTest -and -not $SearchTest) {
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
                $open = Get-Process -Name powershell -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowTitle -eq 'Jordans PC Optimizer' } | Select-Object -First 1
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
if (-not $isAdmin -and -not $SmokeTest -and -not $NoElevate) {
    $runFile = $null
    try {
        $runFile = Get-RunFile
        if (-not $runFile) { throw 'The app text is not available, so it cannot ask for administrator rights.' }
        $relaunch = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', ('"{0}"' -f $runFile))
        if ($PSBoundParameters.ContainsKey('StartTab')) { $relaunch += @('-StartTab', $StartTab) }
        Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList $relaunch | Out-Null
        $global:LASTEXITCODE = 0
        if ($script:InMemory) { return }
        exit 0
    } catch {
        if ($script:TempRunFile -and -not $script:KeepTempFile) { Remove-Item -LiteralPath $script:TempRunFile -Force -ErrorAction SilentlyContinue }
        $message = 'Jordans PC Optimizer needs administrator rights, and the elevation prompt was refused.'
        if (-not $runFile) { $message = 'Jordans PC Optimizer needs administrator rights. Run the command again in a terminal opened as administrator.' }
        [System.Windows.MessageBox]::Show($message, 'Jordans PC Optimizer') | Out-Null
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
$script:CardIndex = @{}
$script:ModalOpen = $false
$script:DialogFrame = $null
$script:DialogAnswer = $null
$script:RecentItems = @()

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

function Set-NavContent {
    $counts = @{ All = $script:Tweaks.Count }
    foreach ($t in $script:Tweaks) {
        if ($counts.ContainsKey($t.Cat)) { $counts[$t.Cat]++ } else { $counts[$t.Cat] = 1 }
    }
    $counts['Games'] = @($script:Games).Count
    foreach ($tag in 'All', 'System', 'Privacy', 'Debloat', 'Network', 'Games', 'Ping', 'Visual', 'Registry', 'Maintenance') {
        $b = $window.FindName('Nav' + $tag)
        if (-not $b) { continue }
        $g = New-Object System.Windows.Controls.Grid
        $lab = New-Object System.Windows.Controls.TextBlock
        $lab.Text = if ($tag -eq 'All') { 'All changes' } elseif ($tag -eq 'Ping') { 'Ping lab' } else { $tag }
        $lab.FontSize = 13
        $lab.VerticalAlignment = 'Center'
        [void]$g.Children.Add($lab)
        if ($counts.ContainsKey($tag) -and $counts[$tag]) {
            $cnt = New-Object System.Windows.Controls.TextBlock
            $cnt.Text = "$($counts[$tag])"
            $cnt.FontFamily = New-Object System.Windows.Media.FontFamily $script:FMono
            $cnt.FontSize = 11
            $cnt.Opacity = 0.5
            $cnt.HorizontalAlignment = 'Right'
            $cnt.VerticalAlignment = 'Center'
            [void]$g.Children.Add($cnt)
        }
        $b.Content = $g
        $autoName = $lab.Text
        if ($counts.ContainsKey($tag) -and $counts[$tag]) { $autoName = "$autoName, $($counts[$tag]) entries" }
        [System.Windows.Automation.AutomationProperties]::SetName($b, $autoName)
    }
}

function Update-Chrome {
    $adminText = $window.FindName('AdminText')
    $led = $window.FindName('AdminLed')
    if ($adminText -and $led) {
        if ($script:IsAdmin) {
            $adminText.Text = 'Administrator'
            $led.Fill = Br 'ok'
        } else {
            $adminText.Text = 'Not elevated'
            $led.Fill = Br 'danger'
        }
    }
    $side = $window.FindName('SideFoot')
    if ($side) { $side.Text = '{0} changes   |   {1} games' -f $script:Tweaks.Count, @($script:Games).Count }
    foreach ($pair in @(@('Panel', 'ThemePanel'), @('Paper', 'ThemePaper'))) {
        $b = $window.FindName($pair[1])
        if (-not $b) { continue }
        if ($script:Theme -eq $pair[0]) {
            $b.BorderBrush = Br 'accent'
            $b.Foreground = Br 'accent'
        } else {
            $b.BorderBrush = Br 'line2'
            $b.Foreground = Br 'ink3'
        }
    }
    Set-NavContent
}

Write-Log ('Jordans PC Optimizer started as {0} on {1}.' -f $env:USERNAME, $env:COMPUTERNAME)

$os = try { (Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).Caption } catch { 'Windows' }
$ram = try { [math]::Round((Get-CimInstance Win32_ComputerSystem -ErrorAction Stop).TotalPhysicalMemory / 1GB, 1) } catch { 0 }
$window.FindName('HeaderSub').Text = "$env:COMPUTERNAME    |    $ram GB RAM"
$window.FindName('HeaderInfo').Text = $os
$window.FindName('DialogOk').Add_Click({ if ($script:DialogFrame) { $script:DialogAnswer = $true; $script:DialogFrame.Continue = $false } })
$window.FindName('DialogCancel').Add_Click({ if ($script:DialogFrame) { $script:DialogAnswer = $false; $script:DialogFrame.Continue = $false } })

# Restore the window where it was last time, but only on a screen that exists now.
$savedW = [int](Get-Setting 'Width' 0); $savedH = [int](Get-Setting 'Height' 0)
$savedL = Get-Setting 'Left' $null; $savedT = Get-Setting 'Top' $null
if ($savedW -ge 1080 -and $savedH -ge 660) { $window.Width = $savedW; $window.Height = $savedH }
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
$restoreChk = $window.FindName('RestoreChk')
if ($restoreChk) { $restoreChk.IsChecked = [bool](Get-Setting 'RestorePoint' $true) }
Update-Chrome

# ---------------------------------------------------------------- ui pieces

function New-Tag {
    param([string]$Text, [string]$InkKey = 'tagink', [string]$BackKey = 'tagbg')
    $b = New-Object System.Windows.Controls.Border
    $b.Background = Br $BackKey
    $b.CornerRadius = [System.Windows.CornerRadius]::new(2)
    $b.Padding = [System.Windows.Thickness]::new(5, 1, 5, 2)
    $b.Margin = [System.Windows.Thickness]::new(0, 0, 6, 2)
    $b.VerticalAlignment = 'Center'
    $tb = New-Object System.Windows.Controls.TextBlock
    $tb.Text = $Text
    $tb.FontSize = 10
    $tb.FontWeight = 'SemiBold'
    $tb.Foreground = Br $InkKey
    $b.Child = $tb
    return $b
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

function New-RuleHeader {
    param([string]$Text, [int]$Count = -1)
    $g = New-Object System.Windows.Controls.Grid
    $g.Margin = [System.Windows.Thickness]::new(0, 16, 0, 6)
    foreach ($w in 'Auto', 'Auto', 'Auto', '*') {
        $cd = New-Object System.Windows.Controls.ColumnDefinition
        if ($w -eq '*') { $cd.Width = [System.Windows.GridLength]::new(1, [System.Windows.GridUnitType]::Star) } else { $cd.Width = [System.Windows.GridLength]::Auto }
        [void]$g.ColumnDefinitions.Add($cd)
    }
    $ticks = New-Object System.Windows.Controls.Canvas
    $ticks.Width = 14; $ticks.Height = 12
    $ticks.Margin = [System.Windows.Thickness]::new(0, 0, 9, 0)
    $ticks.VerticalAlignment = 'Center'
    foreach ($pair in @(@(1, 4), @(6, 8), @(11, 4))) {
        $r = New-Object System.Windows.Shapes.Rectangle
        $r.Width = 1.5
        $r.Height = $pair[1]
        $r.Fill = Br $(if ($pair[1] -eq 8) { 'accent' } else { 'line2' })
        [System.Windows.Controls.Canvas]::SetLeft($r, $pair[0])
        [System.Windows.Controls.Canvas]::SetTop($r, (12 - $pair[1]) / 2)
        [void]$ticks.Children.Add($r)
    }
    [System.Windows.Controls.Grid]::SetColumn($ticks, 0)
    [void]$g.Children.Add($ticks)

    $lab = New-Object System.Windows.Controls.TextBlock
    $lab.Text = $Text
    $lab.FontFamily = New-Object System.Windows.Media.FontFamily $script:FDisplay
    $lab.FontSize = 15
    $lab.FontWeight = 'SemiBold'
    $lab.Foreground = Br 'ink'
    $lab.VerticalAlignment = 'Bottom'
    [System.Windows.Controls.Grid]::SetColumn($lab, 1)
    [void]$g.Children.Add($lab)

    if ($Count -ge 0) {
        $cnt = New-Object System.Windows.Controls.TextBlock
        $cnt.Text = "$Count"
        $cnt.FontFamily = New-Object System.Windows.Media.FontFamily $script:FMono
        $cnt.FontSize = 11
        $cnt.Foreground = Br 'ink3'
        $cnt.Margin = [System.Windows.Thickness]::new(8, 0, 0, 2)
        $cnt.VerticalAlignment = 'Bottom'
        [System.Windows.Controls.Grid]::SetColumn($cnt, 2)
        [void]$g.Children.Add($cnt)
    }

    $line = New-Object System.Windows.Controls.Border
    $line.Height = 1
    $line.Background = Br 'line'
    $line.Margin = [System.Windows.Thickness]::new(10, 0, 0, 4)
    $line.VerticalAlignment = 'Bottom'
    [System.Windows.Controls.Grid]::SetColumn($line, 3)
    [void]$g.Children.Add($line)
    return $g
}

function Show-AppDialog {
    param([string]$Title, [string]$Body, [string]$OkText = 'Continue', [string]$CancelText = 'Cancel', [switch]$Info)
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

function Flash-Card {
    param($Card)
    if (-not $Card) { return }
    $old = $Card.Background
    $Card.Background = Br 'bg2'
    $cardRef = $Card
    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(950)
    $timer.Add_Tick({
        param($s, $e)
        $s.Stop()
        $cardRef.Background = $old
    }.GetNewClosure())
    $timer.Start()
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
    if ($script:DebloatCount) { $script:DebloatCount.Text = if ($n) { "$n ticked" } else { 'Nothing ticked' } }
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
    $title.FontSize = 14.5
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
    $safe.Content = 'Tick safe apps'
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
    $clear.Content = 'Clear ticks'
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
    $count.Text = 'Nothing ticked'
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
    $lab.Text = $Text.ToUpperInvariant()
    $lab.FontFamily = New-Object System.Windows.Media.FontFamily $script:FDisplay
    $lab.FontSize = 10.5
    $lab.FontWeight = 'SemiBold'
    $lab.Foreground = Br 'ink3'
    $lab.Margin = [System.Windows.Thickness]::new(2, 16, 0, 1)
    return $lab
}

function New-Card {
    param($t)

    $applied = $false
    if ($t.Detect) {
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $applied = Get-AppliedState $t
        if ($sw.ElapsedMilliseconds -ge 50) { Write-Log ("Slow detect {0}: {1} ms" -f $t.Id, $sw.ElapsedMilliseconds) 'warn' }
    }
    $script:Applied[$t.Id] = $applied

    $card = New-Object System.Windows.Controls.Border
    $card.Background = [System.Windows.Media.Brushes]::Transparent
    $card.BorderBrush = Br 'line'
    $card.BorderThickness = [System.Windows.Thickness]::new(0, 0, 0, 1)
    $card.Padding = [System.Windows.Thickness]::new(0, 10, 4, 10)
    $card.Add_MouseEnter({ param($s, $e) if (-not $script:Busy) { $s.Background = Br 'bg2' } })
    $card.Add_MouseLeave({ param($s, $e) $s.Background = [System.Windows.Media.Brushes]::Transparent })
    $script:CardIndex[$t.Id] = $card

    $grid = New-Object System.Windows.Controls.Grid
    foreach ($w in 4, 26, '*') {
        $cd = New-Object System.Windows.Controls.ColumnDefinition
        if ($w -eq '*') { $cd.Width = [System.Windows.GridLength]::new(1, [System.Windows.GridUnitType]::Star) }
        else { $cd.Width = [System.Windows.GridLength]::new([double]$w) }
        [void]$grid.ColumnDefinitions.Add($cd)
    }

    $mark = New-Object System.Windows.Controls.Border
    $mark.Width = 2
    $mark.Background = Br 'accent'
    $mark.Opacity = 0.9
    $mark.Margin = [System.Windows.Thickness]::new(0, 2, 0, 2)
    $mark.Visibility = if ($applied) { 'Visible' } else { 'Collapsed' }
    [System.Windows.Controls.Grid]::SetColumn($mark, 0)
    [void]$grid.Children.Add($mark)

    $body = New-Object System.Windows.Controls.StackPanel
    [System.Windows.Controls.Grid]::SetColumn($body, 2)

    $head = New-Object System.Windows.Controls.WrapPanel
    $title = New-Object System.Windows.Controls.TextBlock
    $title.Text = $t.Name
    $title.FontSize = 14.5
    $title.FontWeight = 'SemiBold'
    $title.Foreground = Br 'ink'
    $title.Margin = [System.Windows.Thickness]::new(0, 0, 9, 2)
    [void]$head.Children.Add($title)

    if ($t.Exp) { $head.Children.Add((New-Tag 'Experimental' 'warn' 'bg3')) }
    if ($t.Risk -eq 'Medium') { $head.Children.Add((New-Tag 'Medium risk' 'warn' 'bg3')) }
    if ($t.Risk -eq 'High') { $head.Children.Add((New-Tag 'High risk' 'danger' 'bg3')) }
    if ($t.OneShot) { $head.Children.Add((New-Tag 'Action' 'ink3' 'bg3')) }
    if ($applied) {
        $tag = New-Tag 'Active' 'accentInk' 'accent'
        $tag.ToolTip = 'This change is on now. Undo returns the Windows default.'
        $head.Children.Add($tag)
    }
    [void]$body.Children.Add($head)

    $desc = New-Object System.Windows.Controls.TextBlock
    $desc.Text = $t.Desc
    $desc.FontSize = 13
    $desc.Foreground = Br 'ink3'
    $desc.TextWrapping = 'Wrap'
    $desc.Margin = [System.Windows.Thickness]::new(0, 3, 0, 0)
    [void]$body.Children.Add($desc)

    if ($t.Note) {
        $note = New-Object System.Windows.Controls.TextBlock
        $note.Text = 'Note: ' + $t.Note
        $note.FontSize = 13
        $note.Foreground = Br 'warn'
        $note.TextWrapping = 'Wrap'
        $note.Margin = [System.Windows.Thickness]::new(0, 4, 0, 0)
        [void]$body.Children.Add($note)
    }

    if ($t.OneShot) {
        $runBtn = New-Object System.Windows.Controls.Button
        $runBtn.Content = 'Run now'
        $runBtn.Style = $window.FindResource('Flat')
        $runBtn.HorizontalAlignment = 'Left'
        $runBtn.Padding = [System.Windows.Thickness]::new(12, 5, 12, 5)
        $runBtn.FontSize = 12.5
        $runBtn.Margin = [System.Windows.Thickness]::new(0, 9, 0, 0)
        $runBtn.Tag = $t
        $runBtn.Add_Click({
            param($s, $e)
            $tweak = $s.Tag
            if ($script:Busy) { return }
            $script:Busy = $true
            $script:Bar.Value = 40
            $script:Status.Text = "Running: $($tweak.Name)"
            Write-Log "RUN  $($tweak.Name)"
            try {
                & $tweak.Apply $tweak 2>&1 | ForEach-Object { Write-Log "  $_" }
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
        [void]$body.Children.Add($runBtn)
    } else {
        $cb = New-Object System.Windows.Controls.CheckBox
        $cb.Style = $window.FindResource('TweakCheck')
        $cb.Tag = $t
        $cb.VerticalAlignment = 'Top'
        $cb.Margin = [System.Windows.Thickness]::new(0, -3, 0, 0)
        if ($applied) { $cb.IsChecked = $true; $cb.IsEnabled = $false }
        elseif ($script:State[$t.Id]) { $cb.IsChecked = $true }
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
        [System.Windows.Controls.Grid]::SetColumn($cb, 1)
        [void]$grid.Children.Add($cb)
    }

    [System.Windows.Controls.Grid]::SetColumn($body, 2)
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
    $h.FontSize = 16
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
$script:ListStart = $null
$script:GameInitPending = $false

function Begin-ListBuild {
    if ($script:ListTimer) { $script:ListTimer.Stop() }
    $script:ListBuilding = $false
    $script:ListQueue = New-Object System.Collections.ArrayList
    $script:ListPanel.Children.Clear()
    $script:CardIndex = @{}
}

function Queue-ListEntry {
    param([string]$Kind, $Value, [int]$Count = -1)
    [void]$script:ListQueue.Add([pscustomobject]@{ Kind = $Kind; Value = $Value; Count = $Count })
}

function Prepare-ListState {
    param($Items)
    foreach ($t in @($Items)) {
        if (-not $t.Detect) { continue }
        $script:Applied[$t.Id] = Get-AppliedState $t
    }
}

function Complete-ListBuild {
    if (-not $script:ListBuilding) { return }
    $script:ListBuilding = $false
    if ($script:ListTimer) { $script:ListTimer.Stop() }
    Update-SelectionCounter
    if ($script:ListStart) {
        $ms = $script:ListStart.ElapsedMilliseconds
        if ($ms -gt 250) {
            if ($script:ListBuildGames) { Write-Log ("Games built in {0} ms" -f $ms) }
            else { Write-Log ("List built in {0} ms" -f $ms) }
        }
    }
    $window.Dispatcher.BeginInvoke([Action]{ $script:Scroll.ScrollToTop() }, [System.Windows.Threading.DispatcherPriority]::ContextIdle) | Out-Null
    if (-not $script:Busy -and $script:Status -and $script:Status.Text -eq 'Reading this PC...') {
        $script:Status.Text = 'Scan done. Tick the changes you want, then press Apply.'
    }
    if ($script:GameInitPending) {
        $script:GameInitPending = $false
        $window.Dispatcher.BeginInvoke([Action]{
            if (-not $script:GamesReady) {
                if ($script:Status) { $script:Status.Text = 'Looking for installed games...' }
                try { Initialize-Games } catch { Write-Log ('Game scan failed: ' + $_.Exception.Message) 'error' }
                Update-Chrome
                if ($script:Filter -eq 'Games') { Show-Games }
                if (-not $script:Busy -and $script:Status) { $script:Status.Text = 'Scan done. Tick the changes you want, then press Apply.' }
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
    $script:ListStart = [System.Diagnostics.Stopwatch]::StartNew()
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

function Show-List {
    Show-List-Core
}

function Show-List-Core {
    if ($script:Filter -eq 'Games') { Show-Games; return }
    Begin-ListBuild

    if ($script:Search) {
        $needle = $script:Search.ToLower()
        $pool = if ($script:Filter -eq 'All') { $script:Tweaks } else { @($script:Tweaks | Where-Object { $_.Cat -eq $script:Filter }) }
        $hits = @($pool | Where-Object { $_.Name.ToLower().Contains($needle) -or $_.Desc.ToLower().Contains($needle) })
        if ($hits.Count -eq 0) {
            $empty = New-Object System.Windows.Controls.Border
            $empty.Style = $window.FindResource('Card')
            $empty.Padding = [System.Windows.Thickness]::new(22, 20, 22, 20)
            $empty.Margin = [System.Windows.Thickness]::new(0, 10, 0, 0)
            $es = New-Object System.Windows.Controls.StackPanel
            $e1 = New-Object System.Windows.Controls.TextBlock
            $e1.Text = ('Nothing matches "{0}".' -f $script:Search)
            $e1.FontFamily = New-Object System.Windows.Media.FontFamily $script:FDisplay
            $e1.FontSize = 16
            $e1.FontWeight = 'SemiBold'
            $e1.Foreground = Br 'ink'
            $e2 = New-Object System.Windows.Controls.TextBlock
            $e2.Text = 'Try a shorter word, a setting name such as "telemetry", or clear the search to see all ' + $script:Tweaks.Count + ' changes.'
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
            [void]$es.Children.Add($e1)
            [void]$es.Children.Add($e2)
            [void]$es.Children.Add($e3)
            $empty.Child = $es
            [void]$script:ListPanel.Children.Add($empty)
            Update-SelectionCounter
            return
        }
        if ($script:Filter -eq 'Ping') { Queue-ListEntry -Kind 'ping' }
        Prepare-ListState $hits
        Queue-ListEntry -Kind 'header' -Value ('Matches for "{0}"' -f $script:Search) -Count $hits.Count
        foreach ($t in $hits) { Queue-ListEntry -Kind 'card' -Value $t }
        Start-ListBuild
        return
    }

    if ($script:Filter -eq 'All') {
        $intro = New-Object System.Windows.Controls.TextBlock
        $intro.Text = 'Every Windows change this app can make, grouped by what it touches. The Games tab holds one page per installed game.'
        $intro.FontSize = 13
        $intro.Foreground = Br 'ink3'
        $intro.TextWrapping = 'Wrap'
        $intro.Margin = [System.Windows.Thickness]::new(0, 4, 0, 2)
        [void]$script:ListPanel.Children.Add($intro)
    }
    $cats = if ($script:Filter -eq 'All') { @('System', 'Privacy', 'Debloat', 'Network', 'Ping', 'Visual', 'Registry', 'Maintenance') } else { @($script:Filter) }

    foreach ($cat in $cats) {
        if ($cat -eq 'Ping') {
            Queue-ListEntry -Kind 'ping'
            continue
        }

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
        Queue-ListEntry -Kind 'header' -Value $cat -Count $items.Count
        if ($cat -eq 'Debloat') { Queue-ListEntry -Kind 'debloat-apps' }
        $lastGroup = ''
        foreach ($t in $items) {
            if ($t.Group -and $t.Group -ne $lastGroup) { Queue-ListEntry -Kind 'group' -Value $t.Group; $lastGroup = $t.Group }
            Queue-ListEntry -Kind 'card' -Value $t
        }
    }
    Start-ListBuild
}

function Set-Nav {
    param([string]$Tag)
    $script:Filter = $Tag
    if ($Tag -eq 'Games' -and -not $script:GamesReady) {
        if ($script:Status) { $script:Status.Text = 'Looking for installed games...' }
        try { Initialize-Games } catch { Write-Log ('Game scan failed: ' + $_.Exception.Message) 'error' }
        Update-Chrome
    }
    foreach ($n in 'NavAll', 'NavSystem', 'NavPrivacy', 'NavDebloat', 'NavNetwork', 'NavGames', 'NavPing', 'NavVisual', 'NavRegistry', 'NavMaintenance') {
        $b = $window.FindName($n)
        if ($b.Tag -eq $Tag) {
            $b.Background = Br 'bg2'
            $b.BorderBrush = Br 'accent'
            $b.Foreground = Br 'ink'
        } else {
            $b.Background = [System.Windows.Media.Brushes]::Transparent
            $b.BorderBrush = [System.Windows.Media.Brushes]::Transparent
            $b.Foreground = Br 'ink2'
        }
    }
    Show-List
    $window.Dispatcher.BeginInvoke([Action]{ $script:Scroll.ScrollToTop() }, [System.Windows.Threading.DispatcherPriority]::Background) | Out-Null
    Save-Settings
}

# ---------------------------------------------------------------- apply / undo

function Invoke-Apply {
    if ($script:Busy) { return }
    $items = @($script:Active | Where-Object { -not $_.OneShot -and $script:State[$_.Id] -and -not $script:Applied[$_.Id] })
    if ($items.Count -eq 0) { Write-Log 'Nothing new is selected.'; return }

    $title = if ($items.Count -eq 1) { 'Apply 1 change?' } else { "Apply $($items.Count) changes?" }
    $okText = if ($items.Count -eq 1) { 'Apply 1' } else { "Apply $($items.Count)" }
    $ok = Show-AppDialog -Title $title -Body 'The ticked changes are applied now. A few of them restart a service or need a restart. Undo puts the Windows defaults back.' -OkText $okText
    if (-not $ok) { return }

    $script:Busy = $true
    $script:BtnApply.IsEnabled = $false

    if ($window.FindName('RestoreChk').IsChecked) {
        $script:Status.Text = 'Making a restore point...'
        DoEvents
        try {
            Enable-ComputerRestore -Drive "$env:SystemDrive\" -ErrorAction Stop
            Checkpoint-Computer -Description 'Jordans before a batch' -RestorePointType 'MODIFY_SETTINGS' -ErrorAction Stop
            Write-Log 'Restore point created.'
        } catch {
            Write-Log ('Restore point skipped: ' + $_.Exception.Message) 'warn'
        }
    }

    $i = 0
    foreach ($t in $items) {
        $i++
        $script:Bar.Value = [math]::Round(100 * $i / $items.Count)
        $script:Status.Text = "Applying $i of $($items.Count): $($t.Name)"
        DoEvents
        Write-Log "APPLY  $($t.Name)"
        try {
            & $t.Apply $t 2>&1 | ForEach-Object { Write-Log "  $_" }
            $script:State[$t.Id] = $false
            Write-Log "OK     $($t.Name)"
        } catch {
            Write-Log "ERROR  $($t.Name): $($_.Exception.Message)" 'error'
        }
    }
    $script:Bar.Value = 0
    $script:Status.Text = "Applied $($items.Count) change(s)."
    $script:Busy = $false
    Reset-DetectCache
    Show-List
    Show-Toast ("Applied {0} change(s)." -f $items.Count)
}

function Invoke-Undo {
    if ($script:Busy) { return }
    $items = @($script:Active | Where-Object { -not $_.OneShot -and $script:Applied[$_.Id] -and $_.Undo })
    if ($items.Count -eq 0) { Write-Log 'No applied change can be undone right now.'; return }

    $ok = Show-AppDialog -Title ("Undo {0} change(s)?" -f $items.Count) -Body 'This puts the Windows defaults back for the changes marked Active. Values you set before this app are not restored.' -OkText ("Undo {0}" -f $items.Count) -CancelText 'Keep them'
    if (-not $ok) { return }

    $script:Busy = $true
    $script:BtnUndo.IsEnabled = $false
    $i = 0
    foreach ($t in $items) {
        $i++
        $script:Bar.Value = [math]::Round(100 * $i / $items.Count)
        $script:Status.Text = "Undoing $i of $($items.Count): $($t.Name)"
        DoEvents
        Write-Log "UNDO   $($t.Name)"
        try {
            & $t.Undo $t 2>&1 | ForEach-Object { Write-Log "  $_" }
            Write-Log "OK     $($t.Name) restored"
        } catch {
            Write-Log "ERROR  undo $($t.Name): $($_.Exception.Message)" 'error'
        }
    }
    $script:Bar.Value = 0
    $script:Status.Text = 'Undo finished.'
    $script:Busy = $false
    Reset-DetectCache
    Show-List
    Show-Toast ("Undid {0} change(s)." -f $items.Count)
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
    Write-Log ("Counts: base {0}, game {1}, active {2}, options per game {3}" -f $script:Tweaks.Count, $script:GameTweaks.Count, $script:Active.Count, $script:GameOptions.Count)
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
    $artBox.CornerRadius = [System.Windows.CornerRadius]::new(3)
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
    $title.FontSize = 15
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
    $slider.ToolTip = '0 keeps Windows as it is. Each step ticks the options above its level.'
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
    $hint.Text = 'left keeps quality    |    right ticks more of the nine options'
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

# ---------------------------------------------------------------- wiring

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
    $script:Status.Text = "Ticked $n safe change(s)."
    Write-Log "Ticked every base change without an experimental tag ($n newly ticked). Game options stay off."
    Show-Toast "Ticked $n safe change(s). Review them, then press Apply."
}

function Clear-Ticks {
    $n = 0
    foreach ($t in $script:Active) {
        if (-not $t.OneShot -and $script:State[$t.Id]) { $script:State[$t.Id] = $false; $n++ }
    }
    Show-List
    $script:Status.Text = 'Ticks cleared.'
    Write-Log "Cleared $n ticked change(s)."
    Show-Toast 'Every tick is off. Applied changes stay on until you press Undo.'
}

function Rescan-State {
    Reset-DetectCache
    Show-List
    $script:Status.Text = 'Scan done.'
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
$window.FindName('NavNetwork').Add_Click({ Set-Nav 'Network' })
$window.FindName('NavPing').Add_Click({ Set-Nav 'Ping' })
$window.FindName('NavGames').Add_Click({ Set-Nav 'Games' })
$window.FindName('NavVisual').Add_Click({ Set-Nav 'Visual' })
$window.FindName('NavRegistry').Add_Click({ Set-Nav 'Registry' })
$window.FindName('NavMaintenance').Add_Click({ Set-Nav 'Maintenance' })

$script:BtnApply.Add_Click({ Invoke-Apply })
$script:BtnUndo.Add_Click({ Invoke-Undo })
$script:BtnScan.Add_Click({ Rescan-State })
$window.FindName('RestoreChk').Add_Checked({ Save-Settings })
$window.FindName('RestoreChk').Add_Unchecked({ Save-Settings })
$script:BtnSafe.Add_Click({ Select-SafeFixes })
$script:BtnClear.Add_Click({ Clear-Ticks })
$window.FindName('ThemePanel').Add_Click({ Set-Theme 'Panel' -Rebuild })
$window.FindName('ThemePaper').Add_Click({ Set-Theme 'Paper' -Rebuild })
$window.FindName('BtnKeys').Add_Click({ Show-Palette })
$window.FindName('BtnOpenLog').Add_Click({ try { Start-Process notepad.exe $script:LogPath } catch { Show-Toast 'Could not open the log file.' 'danger' } })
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

function Find-Score {
    param([string]$Hay, [string]$Needle)
    if (-not $Needle) { return 1 }
    $h = $Hay.ToLower()
    $n = $Needle.ToLower()
    $i = $h.IndexOf($n)
    if ($i -ge 0) { return 200 - $i }
    $j = 0
    foreach ($ch in $h.ToCharArray()) {
        if ($j -lt $n.Length -and $ch -eq $n[$j]) { $j++ }
    }
    if ($j -eq $n.Length) { return 50 }
    return -1
}

function Get-PaletteItems {
    $list = New-Object System.Collections.ArrayList
    foreach ($old in $script:RecentItems) { [void]$list.Add($old) }

    foreach ($tab in @('All', 'System', 'Privacy', 'Network', 'Games', 'Ping', 'Visual', 'Registry', 'Maintenance')) {
        $label = if ($tab -eq 'All') { 'Go to all changes' } elseif ($tab -eq 'Ping') { 'Go to ping lab' } else { "Go to $tab" }
        [void]$list.Add([pscustomobject]@{
            Label = $label; Hint = 'tab'; Key = ''; Kind = 'tab'; Id = $tab; Cat = $tab
        })
    }

    $actions = @(
        @{ Id = 'apply'; Label = 'Apply the ticked changes'; Key = 'Ctrl+Enter' },
        @{ Id = 'safe'; Label = 'Select every safe change'; Key = '' },
        @{ Id = 'clear'; Label = 'Clear every tick'; Key = '' },
        @{ Id = 'undo'; Label = 'Undo every applied change'; Key = '' },
        @{ Id = 'rescan'; Label = 'Rescan this PC'; Key = 'F5' },
        @{ Id = 'theme'; Label = 'Switch between Panel and Paper'; Key = '' },
        @{ Id = 'log'; Label = 'Open the log file'; Key = '' },
        @{ Id = 'about'; Label = 'About Jordans PC Optimizer'; Key = '' }
    )
    foreach ($action in $actions) {
        [void]$list.Add([pscustomobject]@{
            Label = $action.Label; Hint = 'action'; Key = $action.Key; Kind = 'action'; Id = $action.Id; Cat = ''
        })
    }

    foreach ($t in $script:Tweaks) {
        [void]$list.Add([pscustomobject]@{
            Label = $t.Name
            Hint = "$($t.Cat) | $($t.Risk.ToLower()) risk"
            Key = ''
            Kind = 'tweak'
            Id = $t.Id
            Cat = $t.Cat
        })
    }
    return $list
}

function Update-Palette {
    param([string]$Query)
    $window.FindName('PaletteHint').Visibility = if ($Query) { 'Collapsed' } else { 'Visible' }
    $scored = New-Object System.Collections.ArrayList
    $order = 0
    foreach ($item in (Get-PaletteItems)) {
        $score = Find-Score $item.Label $Query
        if ($score -ge 0) { [void]$scored.Add([pscustomobject]@{ Item = $item; Score = $score; Order = $order }) }
        $order++
    }
    $rows = @($scored | Sort-Object @{ Expression = { $_.Score }; Descending = $true }, @{ Expression = { $_.Order }; Ascending = $true } | Select-Object -First 60)
    $lb = $window.FindName('PaletteList')
    $lb.Items.Clear()
    foreach ($row in $rows) {
        $it = $row.Item
        $p = New-Object System.Windows.Controls.DockPanel
        if ($it.Key) {
            $k = New-Object System.Windows.Controls.TextBlock
            $k.Text = $it.Key
            $k.FontFamily = New-Object System.Windows.Media.FontFamily $script:FMono
            $k.FontSize = 11
            $k.Foreground = Br 'ink3'
            $k.Margin = [System.Windows.Thickness]::new(12, 0, 0, 0)
            [System.Windows.Controls.DockPanel]::SetDock($k, 'Right')
            [void]$p.Children.Add($k)
        }
        $h = New-Object System.Windows.Controls.TextBlock
        $h.Text = $it.Hint
        $h.FontSize = 11.5
        $h.Foreground = Br 'ink3'
        $h.Margin = [System.Windows.Thickness]::new(12, 0, 2, 0)
        [System.Windows.Controls.DockPanel]::SetDock($h, 'Right')
        [void]$p.Children.Add($h)
        $l = New-Object System.Windows.Controls.TextBlock
        $l.Text = $it.Label
        $l.FontSize = 13
        $l.Foreground = Br 'ink'
        $l.TextTrimming = 'CharacterEllipsis'
        [void]$p.Children.Add($l)
        $li = New-Object System.Windows.Controls.ListBoxItem
        $li.Content = $p
        $li.Tag = $it
        [System.Windows.Automation.AutomationProperties]::SetName($li, ("{0}, {1}" -f $it.Label, $it.Hint))
        $li.Add_MouseLeftButtonUp({
            param($sel, $ev)
            $window.FindName('PaletteList').SelectedItem = $sel
            Invoke-PaletteItem
            $ev.Handled = $true
        })
        [void]$lb.Items.Add($li)
    }
    if ($lb.Items.Count -gt 0) {
        $lb.SelectedIndex = 0
        $lb.ScrollIntoView($lb.SelectedItem)
    }
}

function Show-Palette {
    $window.FindName('Palette').Visibility = 'Visible'
    $inp = $window.FindName('PaletteInput')
    $inp.Text = ''
    Update-Palette ''
    [void]$inp.Focus()
    [System.Windows.Input.Keyboard]::Focus($inp)
}

function Hide-Palette {
    $window.FindName('Palette').Visibility = 'Collapsed'
    [void]$script:SearchBox.Focus()
}

function Invoke-PaletteItem {
    $lb = $window.FindName('PaletteList')
    $li = $lb.SelectedItem
    if (-not $li) { return }
    $it = $li.Tag
    Hide-Palette
    $script:RecentItems = @($it) + @($script:RecentItems | Where-Object { $_.Label -ne $it.Label }) | Select-Object -First 6
    switch ($it.Kind) {
        'tab' {
            Set-Nav $it.Id
        }
        'action' {
            switch ($it.Id) {
                'apply' { Invoke-Apply }
                'safe' { Select-SafeFixes }
                'clear' { Clear-Ticks }
                'undo' { Invoke-Undo }
                'rescan' { Rescan-State }
                'theme' { Set-Theme $(if ($script:Theme -eq 'Panel') { 'Paper' } else { 'Panel' }) }
                'log' { Start-Process notepad.exe $script:LogPath }
                'about' {
                    $about = "A local build, no version number. $($script:Tweaks.Count) Windows changes and $($script:GameOptions.Count) per game. No telemetry leaves this PC.`r`n`r`nLog: $($script:LogPath)`r`nSettings: $($script:SettingsPath)"
                    [void](Show-AppDialog -Title 'About' -Body $about -OkText 'Close' -Info)
                }
            }
        }
        'tweak' {
            $script:SuppressSearch = $true
            $script:SearchBox.Text = ''
            $script:Search = ''
            $script:SuppressSearch = $false
            $script:SearchHint.Visibility = 'Visible'
            Set-Nav $it.Cat
            if ($script:ListBuilding) { [void](Invoke-ListChunk -Max 100000) }
            $c = $script:CardIndex[$it.Id]
            if ($c) {
                $c.BringIntoView()
                Flash-Card $c
            }
        }
    }
}

$window.FindName('PaletteInput').Add_TextChanged({ param($s, $e) Update-Palette $s.Text })
$window.FindName('PaletteInput').Add_PreviewKeyDown({
    param($s, $e)
    $lb = $window.FindName('PaletteList')
    if ($e.Key -eq [System.Windows.Input.Key]::Down) {
        if ($lb.SelectedIndex -lt ($lb.Items.Count - 1)) { $lb.SelectedIndex++ }
        $lb.ScrollIntoView($lb.SelectedItem)
        $e.Handled = $true
    } elseif ($e.Key -eq [System.Windows.Input.Key]::Up) {
        if ($lb.SelectedIndex -gt 0) { $lb.SelectedIndex-- }
        $lb.ScrollIntoView($lb.SelectedItem)
        $e.Handled = $true
    } elseif ($e.Key -eq [System.Windows.Input.Key]::Return -or $e.Key -eq [System.Windows.Input.Key]::Enter) {
        Invoke-PaletteItem
        $e.Handled = $true
    } elseif ($e.Key -eq [System.Windows.Input.Key]::Escape) {
        Hide-Palette
        $e.Handled = $true
    }
})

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
        if ($window.FindName('Palette').Visibility -ne 'Visible') { Show-Palette }
        $e.Handled = $true
    } elseif ($e.Key -eq 'Enter' -and ($mods -band [System.Windows.Input.ModifierKeys]::Control) -and $window.FindName('Palette').Visibility -ne 'Visible') {
        Invoke-Apply
        $e.Handled = $true
    } elseif ($e.Key -eq 'Escape') {
        if ($window.FindName('Palette').Visibility -eq 'Visible') { Hide-Palette; $e.Handled = $true }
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
            $script:Status.Text = 'Scan done. Tick the changes you want, then press Apply.'
        }
    })
}

$savedTab = Get-Setting 'Tab' 'All'
if (-not $PSBoundParameters.ContainsKey('StartTab') -and $savedTab) { $StartTab = $savedTab }
if ($StartTab -notin 'All', 'System', 'Privacy', 'Debloat', 'Network', 'Games', 'Ping', 'Visual', 'Registry', 'Maintenance') { $StartTab = 'All' }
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
    $fails = 0
    if ($matches -eq 0) { Write-Host 'FAIL: no tweak matches dns'; $fails++ }
    if ($hitCount -ge $allCount) { Write-Host ("FAIL: search did not narrow the list ({0} vs {1})" -f $hitCount, $allCount); $fails++ }
    if ($zeroCount -ge $hitCount) { Write-Host ("FAIL: a missing term still shows {0} items" -f $zeroCount); $fails++ }
    Write-Host ("SEARCH TEST all={0} dns={1} matches={2} none={3} fails={4}" -f $allCount, $hitCount, $matches, $zeroCount, $fails)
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
    foreach ($f in 'System', 'Privacy', 'Debloat', 'Network', 'Ping', 'Visual', 'Registry', 'Maintenance', 'Games') { Set-Nav $f }
    Set-Nav 'All'
    $appliedCount = @($script:Active | Where-Object { $script:Applied[$_.Id] }).Count
    Show-Palette
    Update-Palette 'dns'
    $palCount = $window.FindName('PaletteList').Items.Count
    Update-Palette 'Go to ping lab'
    Invoke-PaletteItem
    $palNav = $script:Filter
    Set-Nav 'All'
    Write-Host ("SMOKE OK: {0} cards, {1} applied, {2} log lines, palette {3}, palette run {4}." -f $script:ListPanel.Children.Count, $appliedCount, ($script:LogBox.Text -split "`n").Count, $palCount, $palNav)
    $window.Close()
    $global:LASTEXITCODE = 0
    if ($script:InMemory) { return }
    exit 0
}
$script:Status.Text = 'Scan done. Tick the changes you want, then press Apply.'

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
[void]$window.ShowDialog()
