<#
    Installs Jordans PC Optimizer for the current user and adds the "jpo" command.

    From the web:
        irm https://raw.githubusercontent.com/iipremiumbuildii-prog/jordans-pc-optimizer/refs/heads/main/install.ps1 | iex

    From a copy of this folder:
        powershell -ExecutionPolicy Bypass -File .\install.ps1

    From a copy of this folder, with no network at all:
        powershell -ExecutionPolicy Bypass -File .\install.ps1 -Offline

    Undo, either way:
        ... -Uninstall

    The app goes to %LOCALAPPDATA%\Programs\JordansPCOptimizer.
    jpo.vbs goes to %LOCALAPPDATA%\Microsoft\WindowsApps, a per-user folder on PATH.
    It starts the app hidden and detached, so the terminal returns at once.
#>
[CmdletBinding()]
param([switch]$Uninstall, [switch]$Offline)

& {
    $ErrorActionPreference = 'Stop'
    $rawBase = 'https://raw.githubusercontent.com/iipremiumbuildii-prog/jordans-pc-optimizer/refs/heads/main'
    $installDir = Join-Path $env:LOCALAPPDATA 'Programs\JordansPCOptimizer'
    $shimDir = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps'
    $shim = Join-Path $shimDir 'jpo.vbs'
    $oldShim = Join-Path $shimDir 'jpo.cmd'

    if ($Uninstall) {
        $open = @(Get-Process -Name powershell -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowTitle -eq 'Jordans PC Optimizer' })
        if ($open.Count -gt 0) {
            Write-Host ''
            Write-Host 'Jordans PC Optimizer is open. Close its window, then run this again with -Uninstall.'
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

    $localApp = $null
    if ($PSScriptRoot) {
        $candidate = Join-Path $PSScriptRoot 'PcOptimizer.ps1'
        if (Test-Path -LiteralPath $candidate) { $localApp = $candidate }
    }

    if ($Offline -and -not $localApp) {
        Write-Host ''
        Write-Host 'Offline install needs PcOptimizer.ps1 in the same folder as install.ps1.'
        Write-Host 'Copy both files into one folder, then run this command again.'
        Write-Host ''
        return
    }

    $temp = Join-Path $env:TEMP ('jpo-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $temp -Force | Out-Null
    $app = $localApp
    $readme = $null

    try {
        if (-not $app) {
            Write-Host 'Downloading Jordans PC Optimizer...'
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            $app = Join-Path $temp 'PcOptimizer.ps1'
            Invoke-WebRequest -Uri "$rawBase/PcOptimizer.ps1" -OutFile $app -UseBasicParsing
        } elseif (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'README.md')) {
            $readme = Join-Path $PSScriptRoot 'README.md'
        }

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
            Set-Content -LiteralPath (Join-Path $installDir 'README.md') -Value 'See https://github.com/iipremiumbuildii-prog/jordans-pc-optimizer for the README.' -Encoding ASCII
        }

        $launcher = @'
@echo off
title Jordans PC Optimizer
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
' jpo - starts Jordans PC Optimizer hidden and detached, so the terminal returns at once.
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
        if ($Offline) { Write-Host 'Check the two files and the folder permissions, then try again.' }
        else { Write-Host 'Check your connection and the address, then try again.' }
        Write-Host ''
        return
    } finally {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Recurse -Force }
    }

    $onPath = ($env:PATH -split ';' | Where-Object { $_.TrimEnd('\') -ieq $shimDir.TrimEnd('\') }).Count -gt 0
    $openWindow = Get-Process -Name powershell -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowTitle -eq 'Jordans PC Optimizer' } | Select-Object -First 1
    Write-Host ''
    Write-Host 'Jordans PC Optimizer is installed for this user.'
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
