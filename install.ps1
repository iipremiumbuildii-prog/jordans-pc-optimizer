<#
    Installs Jordan's PC Optimizer for the current user and adds the "jpo" command.

    From a copy of the project:
        powershell -ExecutionPolicy Bypass -File .\install.ps1

    From the internet, with no folder:
        powershell -ExecutionPolicy Bypass -NoProfile -Command "irm https://raw.githubusercontent.com/iipremiumbuildii-prog/jordans-pc-optimizer/main/install.ps1 | iex"

    From a folder it copies the local files. From the web it downloads
    PcOptimizer.ps1 once, then installs it.

    Undo:
        powershell -ExecutionPolicy Bypass -File .\install.ps1 -Uninstall

    The app goes to %LOCALAPPDATA%\Programs\JordansPCOptimizer.
    jpo.vbs goes to %LOCALAPPDATA%\Microsoft\WindowsApps, a per-user folder on PATH.
    It starts the app hidden and detached, so the terminal returns at once.
#>
[CmdletBinding()]
param([switch]$Uninstall)

& {
    $ErrorActionPreference = 'Stop'
    $installDir = Join-Path $env:LOCALAPPDATA 'Programs\JordansPCOptimizer'
    $shimDir = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps'
    $shim = Join-Path $shimDir 'jpo.vbs'
    $oldShim = Join-Path $shimDir 'jpo.cmd'

    if ($Uninstall) {
        $open = @(Get-Process -Name powershell -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowTitle -eq "Jordan's PC Optimizer" })
        if ($open.Count -gt 0) {
            Write-Host ''
            Write-Host "Jordan's PC Optimizer is open. Close its window, then run this again with -Uninstall."
            Write-Host ''
            return
        }
        if (Test-Path -LiteralPath $shim) { Remove-Item -LiteralPath $shim -Force }
        if (Test-Path -LiteralPath $oldShim) { Remove-Item -LiteralPath $oldShim -Force }
        if (Test-Path -LiteralPath $installDir) { Remove-Item -LiteralPath $installDir -Recurse -Force }
        Write-Host ''
        Write-Host 'Removed the jpo command and the installed copy, with its settings and logs.'
        Write-Host ''
        return
    }

    if (-not (Test-Path -LiteralPath $shimDir)) {
        Write-Host ''
        Write-Host 'The per-user WindowsApps folder is missing, so the jpo command cannot be placed on PATH.'
        Write-Host 'Use Start Jordans PC Optimizer.cmd from the app folder instead.'
        Write-Host ''
        return
    }

    $app = $null
    if ($PSScriptRoot) {
        $candidate = Join-Path $PSScriptRoot 'PcOptimizer.ps1'
        if (Test-Path -LiteralPath $candidate) { $app = $candidate }
    }
    if (-not $app) {
        $url = 'https://raw.githubusercontent.com/iipremiumbuildii-prog/jordans-pc-optimizer/main/PcOptimizer.ps1'
        $tempDir = Join-Path $env:TEMP 'JordansPCOptimizerInstall'
        $app = Join-Path $tempDir 'PcOptimizer.ps1'
        Write-Host ''
        Write-Host 'Downloading Jordan''s PC Optimizer from GitHub...'
        try {
            New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
            Invoke-WebRequest -Uri $url -OutFile $app -UseBasicParsing -ErrorAction Stop
        } catch {
            Write-Host ''
            Write-Host ('Download failed: ' + $_.Exception.Message)
            Write-Host 'Check the internet connection, then run the command again.'
            Write-Host ''
            return
        }
        if (-not (Test-Path -LiteralPath $app) -or (Get-Item -LiteralPath $app).Length -lt 100000) {
            Write-Host ''
            Write-Host 'The downloaded file looks wrong. Try the command again.'
            Write-Host ''
            return
        }
    }

    $readme = $null
    if ($PSScriptRoot -and (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'README.md'))) { $readme = Join-Path $PSScriptRoot 'README.md' }

    try {
        $installedApp = Join-Path $installDir 'PcOptimizer.ps1'
        $newHash = (Get-FileHash -LiteralPath $app).Hash
        $changed = $true
        if (Test-Path -LiteralPath $installedApp) {
            $changed = ((Get-FileHash -LiteralPath $installedApp).Hash -ne $newHash)
        }
        $newInstall = -not (Test-Path -LiteralPath $installDir)
        New-Item -ItemType Directory -Path $installDir -Force | Out-Null
        if ($changed) { Copy-Item -LiteralPath $app -Destination $installedApp -Force }
        if ($readme) {
            Copy-Item -LiteralPath $readme -Destination (Join-Path $installDir 'README.md') -Force
        } else {
            $readmeSrc = Join-Path $env:TEMP 'JordansPCOptimizerInstall\README.md'
            $gotReadme = $false
            try {
                Invoke-WebRequest -Uri 'https://raw.githubusercontent.com/iipremiumbuildii-prog/jordans-pc-optimizer/main/README.md' -OutFile $readmeSrc -UseBasicParsing -ErrorAction Stop
                $gotReadme = Test-Path -LiteralPath $readmeSrc
            } catch { $gotReadme = $false }
            if ($gotReadme) {
                Copy-Item -LiteralPath $readmeSrc -Destination (Join-Path $installDir 'README.md') -Force
            } else {
                Set-Content -LiteralPath (Join-Path $installDir 'README.md') -Value 'See https://github.com/iipremiumbuildii-prog/jordans-pc-optimizer for the README.' -Encoding ASCII
            }
        }

        $installerCopy = Join-Path $installDir 'install.ps1'
        $installerSrc = $null
        if ($PSScriptRoot) {
            $candidate = Join-Path $PSScriptRoot 'install.ps1'
            if (Test-Path -LiteralPath $candidate) { $installerSrc = $candidate }
        }
        if (-not $installerSrc) {
            $installerSrc = Join-Path $env:TEMP 'JordansPCOptimizerInstall\install.ps1'
            try {
                Invoke-WebRequest -Uri 'https://raw.githubusercontent.com/iipremiumbuildii-prog/jordans-pc-optimizer/main/install.ps1' -OutFile $installerSrc -UseBasicParsing -ErrorAction Stop
            } catch { $installerSrc = $null }
        }
        if ($installerSrc) { Copy-Item -LiteralPath $installerSrc -Destination $installerCopy -Force }

        $launcher = @'
@echo off
title Jordan's PC Optimizer
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0PcOptimizer.ps1"
if errorlevel 1 pause
'@
        Set-Content -LiteralPath (Join-Path $installDir 'Start Jordans PC Optimizer.cmd') -Value $launcher -Encoding ASCII

        if ($newInstall -and $PSScriptRoot) {
            $userSettings = Join-Path $PSScriptRoot 'settings.json'
            if (Test-Path -LiteralPath $userSettings) {
                Copy-Item -LiteralPath $userSettings -Destination (Join-Path $installDir 'settings.json') -Force
            }
        }

        $vbsApp = Join-Path $installDir 'PcOptimizer.ps1'
        $body = @"
' jpo - starts Jordan's PC Optimizer hidden and detached, so the terminal returns at once.
Set shell = CreateObject("WScript.Shell")
app = "$vbsApp"
cmd = "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & app & """"
For Each item In WScript.Arguments
  cmd = cmd & " " & item
Next
shell.Run cmd, 0, False
"@
        Set-Content -LiteralPath $shim -Value $body -Encoding ASCII
        if (Test-Path -LiteralPath $oldShim) { Remove-Item -LiteralPath $oldShim -Force }
    } catch {
        Write-Host ''
        Write-Host ('Install failed: ' + $_.Exception.Message)
        Write-Host 'Check the two files and the folder permissions, then try again.'
        Write-Host ''
        return
    }

    $onPath = ($env:PATH -split ';' | Where-Object { $_.TrimEnd('\') -ieq $shimDir.TrimEnd('\') }).Count -gt 0
    $openWindow = Get-Process -Name powershell -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowTitle -eq "Jordan's PC Optimizer" } | Select-Object -First 1
    Write-Host ''
    Write-Host "Jordan's PC Optimizer is installed for this user."
    Write-Host "  App:     $installDir\PcOptimizer.ps1"
    Write-Host "  Command: $shim"
    Write-Host ''
    $launch = -not $openWindow
    if ($openWindow) {
        $front = $false
        try {
            if (-not ('Jpo.Focus' -as [type])) {
                Add-Type -Name Focus -Namespace Jpo -MemberDefinition '[DllImport("user32.dll")] public static extern bool ShowWindowAsync(IntPtr hWnd, int nCmdShow); [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow(); [DllImport("user32.dll")] public static extern void SwitchToThisWindow(IntPtr hWnd, bool fAltTab);'
            }
            $h = $openWindow.MainWindowHandle
            for ($try = 0; $try -lt 5; $try++) {
                [void][Jpo.Focus]::ShowWindowAsync($h, 9)
                [Jpo.Focus]::SwitchToThisWindow($h, $true)
                Start-Sleep -Milliseconds 150
                if ([Jpo.Focus]::GetForegroundWindow() -eq $h) { $front = $true; break }
            }
        } catch { }
        if ($front) { Write-Host 'The app was already open, so it is in front now.' }
        else { Write-Host 'The app is already open.' }
        if ($changed) {
            $launch = $false
            Write-Host 'A new version is on disk. Close the app window, then type jpo to use it.'
        } elseif (-not $front) {
            $launch = $true
        }
    }
    if ($launch) {
        try {
            Start-Process -FilePath (Join-Path $env:WINDIR 'System32\wscript.exe') -ArgumentList ('"{0}"' -f $shim) | Out-Null
            if ($openWindow) {
                Write-Host 'Asking the open window to come forward.'
            } else {
                Write-Host 'The app is opening now.'
                Write-Host 'It opens after the administrator prompt. jpo -NoElevate skips that prompt.'
            }
        } catch {
            Write-Host 'Could not start it. Type jpo in a new terminal.'
        }
    }
    Write-Host 'Type jpo in any terminal to open it again.'
    Write-Host "If Windows Script Host is turned off on this PC, use $installDir\Start Jordans PC Optimizer.cmd instead."
    if (-not $onPath) {
        Write-Host ''
        Write-Host "Note: $shimDir is not on PATH. Add it to PATH, then open a new terminal and type jpo."
    }
    Write-Host ''
}
