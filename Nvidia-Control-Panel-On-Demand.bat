<# : batch portion
@echo off
setlocal
title NVIDIA Control Panel On-Demand
rem --- admin check: fltmc works even when the Server (LanmanServer) service is disabled ---
fltmc >nul 2>&1 && goto :run
if "%~1"=="--elevated" goto :run
powershell -NoProfile -Command "Start-Process -Verb RunAs -FilePath '%~f0' -ArgumentList '--elevated'"
exit /b
:run
set "NVSELF=%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -Command "iex (${%~f0} | Out-String)"
pause
exit /b
#>

$ErrorActionPreference = 'SilentlyContinue'
$name = 'NvcplOnDemand'
$dir  = "$env:LOCALAPPDATA\$name"
$origFile = "$dir\original-services.json"
$user = "$env:USERDOMAIN\$env:USERNAME"
$svcs = 'NVDisplay.ContainerLocalSystem', 'NvContainerLocalSystem'
$tele = 'NvTelemetryContainer'
# Optional: any .ico / .png / .exe / .dll to use as the menu icon (add ,N for icon number N in an exe/dll).
# Leave empty to auto-pick; every NVIDIA icon found is saved in %LOCALAPPDATA%\NvcplOnDemand\icon-candidates so you can pick one.
# Example: $IconSource = 'C:\Program Files\NVIDIA Corporation\Display.NvContainer\NVDisplay.Container.exe'
$IconSource = ''
# Set to $true to force a desktop-only entry (it may then sit above Open CMD here / Resolution).
# Leave $false to put the entry in the same place as your Resolution entry so it lands right under it.
$DesktopOnly = $false
$hkcu = 'HKCU:\Software\Classes\DesktopBackground\Shell'
$hklm = 'HKLM:\SOFTWARE\Classes\DesktopBackground\Shell'
$roots = foreach ($c in 'DesktopBackground\Shell', 'Directory\Background\shell') { "HKLM:\SOFTWARE\Classes\$c"; "HKCU:\Software\Classes\$c" }

# Finds every menu entry this tool created (any earlier version too)
function Get-OurKeys {
    foreach ($r in $roots) {
        Get-ChildItem $r | Where-Object {
            (Get-ItemProperty -Path "$($_.PSPath)\command").'(default)' -like '*NvcplOnDemand*'
        }
    }
}

# Puts the services back the way they were before this tool touched them
function Restore-Services {
    $orig = Get-Content $origFile -Raw | ConvertFrom-Json
    foreach ($s in $svcs + $tele) {
        $o = if ($orig) { $orig.$s } else { $null }
        if ($o) {
            Set-Service $s -StartupType $o.StartType
            if ($o.WasRunning) { Start-Service $s }
        } elseif (Get-Service $s) {
            Set-Service $s -StartupType Automatic     # installed by an older version: no saved state
        }
    }
}

# ---------- Already installed: reinstall/update or uninstall ----------
$existing = @(Get-OurKeys)
if ($existing.Count -gt 0) {
    $a = Read-Host 'Already installed. [R]einstall/update or [U]ninstall? (R/U)'
    if ($a -notmatch '^[RrUu]') { return }
    $existing | Remove-Item -Recurse -Force
    if ($a -match '^[Uu]') {
        Unregister-ScheduledTask -TaskName @("${name}_On", "${name}_Off") -Confirm:$false
        Restore-Services
        Remove-Item $dir -Recurse -Force
        Write-Host 'Removed. Service startup types restored to what they were before install.'
        return
    }
}

# ---------- Install ----------
$pkg = Get-AppxPackage -Name 'NVIDIACorp.NVIDIAControlPanel' | Select-Object -First 1
if (-not $pkg) {
    Write-Host 'NVIDIA Control Panel (Store app) not found. Install it from the Microsoft Store first.'
    return
}
$aumid = "$($pkg.PackageFamilyName)!NVIDIACorp.NVIDIAControlPanel"

New-Item $dir -ItemType Directory -Force | Out-Null

# Remember the current startup type of every service we are going to touch
$orig = @{}
foreach ($s in $svcs + $tele) {
    $svc = Get-Service $s
    if ($svc) { $orig[$s] = [pscustomobject]@{ StartType = $svc.StartType.ToString(); WasRunning = ($svc.Status -eq 'Running') } }
}
$orig | ConvertTo-Json -Depth 3 | Set-Content $origFile -Encoding UTF8

# Helper that the context menu runs (as the normal user, no UAC prompt)
$helper = @'
$ErrorActionPreference = 'SilentlyContinue'
$log  = '__LOG__'
$lock = '__LOCK__'
$names = 'NVDisplay.ContainerLocalSystem', 'NvContainerLocalSystem'
function Write-Log($m) { "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $m" | Add-Content $log }
if ((Get-Item $log).Length -gt 64kb) { Remove-Item $log -Force }
# one launcher at a time: a second right-click while the panel is open just exits
$h = $null
try { $h = [IO.File]::Open($lock, 'OpenOrCreate', 'ReadWrite', 'None') } catch { return }
try {
    if (-not (Get-Process nvcplui)) {
        Write-Log 'starting NVIDIA services'
        Start-ScheduledTask -TaskName 'NvcplOnDemand_On'
        for ($i = 0; $i -lt 80 -and -not (Get-Service $names | Where-Object Status -eq 'Running'); $i++) { Start-Sleep -Milliseconds 250 }
        $up = [bool](Get-Service $names | Where-Object Status -eq 'Running')
        Write-Log "services running: $up"
        Start-Process 'shell:AppsFolder\__AUMID__'
        for ($i = 0; $i -lt 120 -and -not (Get-Process nvcplui); $i++) { Start-Sleep -Milliseconds 250 }
    }
    if (Get-Process nvcplui) { Get-Process nvcplui | Wait-Process } else { Write-Log 'control panel never appeared' }
} finally {
    Write-Log 'stopping NVIDIA services'
    Start-ScheduledTask -TaskName 'NvcplOnDemand_Off'
    if ($h) { $h.Dispose() }
}
'@
$helper = $helper.Replace('__AUMID__', $aumid).Replace('__LOG__', "$dir\launch.log").Replace('__LOCK__', "$dir\launch.lock")
Set-Content -Path "$dir\launch.ps1" -Value $helper -Encoding ASCII

# ---------- NVIDIA icon ----------
# Priority: $IconSource > nvcpl.ico/nvcpl.png next to this .bat > icon pulled from an NVIDIA exe/dll > Store app logo
# Whatever is chosen is saved as a local .ico, and every NVIDIA icon found is saved in the icon-candidates folder.
Add-Type -AssemblyName System.Drawing
Add-Type -Namespace NvW -Name Ico -MemberDefinition @'
[DllImport("shell32.dll", CharSet=CharSet.Auto)] public static extern int ExtractIconEx(string f, int i, IntPtr[] l, IntPtr[] s, int n);
[DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr h);
'@
$ico  = "$dir\nvcpl.ico"
$cdir = "$dir\icon-candidates"
Remove-Item $ico -Force
Remove-Item $cdir -Recurse -Force
New-Item $cdir -ItemType Directory -Force | Out-Null
$iconValue = $null
$iconFrom  = ''

function Resize32($img) {
    $bmp = New-Object System.Drawing.Bitmap(32, 32, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $g.DrawImage($img, 0, 0, 32, 32)
    $g.Dispose()
    return $bmp
}
function Write-Ico($bmp, $dst) {      # 32x32 bitmap -> .ico (PNG inside, keeps transparency)
    $ms = New-Object IO.MemoryStream
    $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
    $png = $ms.ToArray()
    $fs = [IO.File]::Create($dst)
    $bw = New-Object IO.BinaryWriter($fs)
    $bw.Write([UInt16]0); $bw.Write([UInt16]1); $bw.Write([UInt16]1)
    $bw.Write([byte]32); $bw.Write([byte]32); $bw.Write([byte]0); $bw.Write([byte]0)
    $bw.Write([UInt16]1); $bw.Write([UInt16]32)
    $bw.Write([UInt32]$png.Length); $bw.Write([UInt32]22)
    $bw.Write($png)
    $bw.Close()
}
function New-IcoFromPng($src, $dst) {
    $img = [System.Drawing.Image]::FromFile($src)
    $b = Resize32 $img
    Write-Ico $b $dst
    $img.Dispose(); $b.Dispose()
}
function New-IcoFromFile($file, $idx, $dst) {   # icon number $idx inside an exe/dll -> .ico
    $h = [IntPtr[]]@([IntPtr]::Zero)
    $n = [NvW.Ico]::ExtractIconEx($file, [int]$idx, $h, $null, 1)
    if ($n -lt 1 -or $h[0] -eq [IntPtr]::Zero) { return $false }
    $ic = [System.Drawing.Icon]::FromHandle($h[0])
    $b = Resize32 ($ic.ToBitmap())
    Write-Ico $b $dst
    $b.Dispose(); $ic.Dispose()
    [void][NvW.Ico]::DestroyIcon($h[0])          # the handle is ours, free it
    return (Test-Path $dst)
}

# 1) icon you chose yourself
$userSrc = $null
if ($IconSource) { $userSrc = $IconSource }
elseif (Test-Path (Join-Path $env:NVSELF 'nvcpl.ico')) { $userSrc = Join-Path $env:NVSELF 'nvcpl.ico' }
elseif (Test-Path (Join-Path $env:NVSELF 'nvcpl.png')) { $userSrc = Join-Path $env:NVSELF 'nvcpl.png' }
if ($userSrc) {
    $path = ($userSrc -split ',')[0].Trim('"')
    $idx  = if ($userSrc -match ',\s*(-?\d+)\s*$') { $Matches[1] } else { '0' }
    $ext  = [IO.Path]::GetExtension($path).ToLower()
    if (Test-Path $path) {
        if ($ext -eq '.ico')     { Copy-Item $path $ico -Force }
        elseif ($ext -eq '.png') { New-IcoFromPng $path $ico }
        else                     { New-IcoFromFile $path $idx $ico | Out-Null }
        if (Test-Path $ico) { $iconFrom = $userSrc }
    }
}

# 2) icons found in NVIDIA files (saved to the candidates folder; the first one is used)
$cands = New-Object System.Collections.Generic.List[string]
$cands.Add("$env:ProgramFiles\NVIDIA Corporation\Display.NvContainer\NVDisplay.Container.exe")
Get-ChildItem "$env:SystemRoot\System32\DriverStore\FileRepository\nv_dispi.inf_amd64_*" -Recurse -Depth 2 -Include 'NVDisplay.Container.exe', 'nvcpl.dll', 'nvshext.dll' | ForEach-Object { $cands.Add($_.FullName) }
foreach ($h in 'Directory\Background', 'DesktopBackground') {      # the DLL behind the native NVIDIA menu entry
    $clsid = (Get-ItemProperty "Registry::HKEY_CLASSES_ROOT\$h\shellex\ContextMenuHandlers\NvCplDesktopContext").'(default)'
    if ($clsid) {
        $dll = (Get-ItemProperty "Registry::HKEY_CLASSES_ROOT\CLSID\$clsid\InprocServer32").'(default)'
        if ($dll) { $cands.Add([Environment]::ExpandEnvironmentVariables($dll)) }
    }
}
$cands.Add("$($pkg.InstallLocation)\nvcplui.exe")
$cands.Add("$env:ProgramFiles\NVIDIA Corporation\Control Panel Client\nvcplui.exe")
Get-ChildItem "$env:ProgramFiles\NVIDIA Corporation" -Recurse -Depth 3 -Include *.exe | Select-Object -First 25 | ForEach-Object { $cands.Add($_.FullName) }

$seen = @{}
$num = 0
$firstCand = $null
$firstFrom = ''
Write-Host 'Looking for NVIDIA icons...'
foreach ($c in $cands) {
    if (-not $c -or $seen[$c] -or -not (Test-Path $c)) { continue }
    $seen[$c] = $true
    $cnt = [NvW.Ico]::ExtractIconEx($c, -1, $null, $null, 0)
    if ($cnt -gt 0) {
        $num++
        $out = "$cdir\{0:00}_{1}.ico" -f $num, [IO.Path]::GetFileNameWithoutExtension($c)
        if (New-IcoFromFile $c 0 $out) {
            Write-Host "  found icon in: $c"
            if (-not $firstCand) { $firstCand = $out; $firstFrom = $c }
        }
    }
}
if (-not (Test-Path $ico) -and $firstCand) { Copy-Item $firstCand $ico -Force; $iconFrom = $firstFrom }

# 3) last resort: logo image from the Store app
if (-not (Test-Path $ico)) {
    $assets = "$($pkg.InstallLocation)\Assets"
    $png = Get-ChildItem $assets -Filter 'Square44x44Logo*.png' | Select-Object -First 1
    if (-not $png) { $png = Get-ChildItem $assets -Filter *.png | Sort-Object Length -Descending | Select-Object -First 1 }
    if ($png) { New-IcoFromPng $png.FullName $ico; if (Test-Path $ico) { $iconFrom = $png.FullName } }
}
if (Test-Path $ico) { $iconValue = $ico }

# ---------- Position: directly under the existing "Resolution" entry ----------
$res = $null
$root = $hklm
if (-not $DesktopOnly) {
    foreach ($r in $roots) {
        $res = Get-ChildItem $r | Where-Object {
            $p = Get-ItemProperty $_.PSPath
            $_.PSChildName -eq 'Resolution' -or $p.MUIVerb -eq 'Resolution' -or $p.'(default)' -eq 'Resolution'
        } | Select-Object -First 1
        if ($res) { $root = $r; break }
    }
}
# Same registry location as the Resolution entry; the name starts with zz so it sorts after everything else there
$keyName = 'zz_NVIDIAControlPanel'
$key = "$root\$keyName"

# ---------- Desktop-only right-click entry ----------
New-Item "$key\command" -Force | Out-Null
Set-ItemProperty $key -Name '(default)' -Value 'NVIDIA Control Panel'
if ($res) {
    $pos = (Get-ItemProperty $res.PSPath).Position
    if ($pos) { Set-ItemProperty $key -Name 'Position' -Value $pos }
}
Set-ItemProperty $key -Name 'SeparatorBefore' -Value ''
Set-ItemProperty $key -Name 'SeparatorAfter' -Value ''
if ($iconValue) { Set-ItemProperty $key -Name 'Icon' -Value $iconValue }
# conhost --headless = PowerShell runs with no console window at all
Set-ItemProperty "$key\command" -Name '(default)' -Value "conhost.exe --headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$dir\launch.ps1`""

# ---------- Elevated tasks ----------
# S4U = runs in the background (session 0), so no console window ever shows.
# While the services run, NVIDIA's own menu entry appears, so our entry is hidden (LegacyDisable) during that time.
$sid    = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
# reg.exe has no PowerShell drive syntax: turn HKLM:\... / HKCU:\... into a real hive path
$regKey = if ($key -like 'HKLM:*') { 'HKLM\' + $key.Substring(6) } elseif ($key -like 'HKCU:*') { "HKU\$sid\" + $key.Substring(6) }
$hide = New-ScheduledTaskAction -Execute 'reg.exe' -Argument "add `"$regKey`" /v LegacyDisable /t REG_SZ /d `"`" /f"
$show = New-ScheduledTaskAction -Execute 'reg.exe' -Argument "delete `"$regKey`" /v LegacyDisable /f"

$on = @($hide) + @(foreach ($s in $svcs) {
    New-ScheduledTaskAction -Execute 'sc.exe' -Argument "config $s start= demand"
    New-ScheduledTaskAction -Execute 'sc.exe' -Argument "start $s"
})
$off = @(foreach ($s in $svcs + $tele) {
    New-ScheduledTaskAction -Execute 'sc.exe' -Argument "stop $s"
    New-ScheduledTaskAction -Execute 'sc.exe' -Argument "config $s start= disabled"
}) + @($show)
$prin = New-ScheduledTaskPrincipal -UserId $user -LogonType S4U -RunLevel Highest
$set  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -Hidden -ExecutionTimeLimit (New-TimeSpan -Minutes 2)
Register-ScheduledTask -TaskName "${name}_On" -Action $on -Principal $prin -Settings $set -Force | Out-Null
# Off task also runs at logon as a safety net (e.g. if you shut down with the panel open)
Register-ScheduledTask -TaskName "${name}_Off" -Action $off -Principal $prin -Settings $set -Trigger (New-ScheduledTaskTrigger -AtLogOn -User $user) -Force | Out-Null

# Turn everything off right now
Start-ScheduledTask -TaskName "${name}_Off"

Write-Host ''
Write-Host "Entry written to: $key"
Write-Host "Icon: $iconValue   (from: $iconFrom)"
Write-Host "All NVIDIA icons found were saved in: $cdir"
if ($root -like '*Directory*') { Write-Host 'Note: your Resolution entry lives in the all-folders location, so this entry shows in every folder right-click, not only the desktop. Set $DesktopOnly = $true at the top to avoid that.' }
Write-Host 'Entries in that location (in menu order):'
Get-ChildItem $root | Sort-Object PSChildName | ForEach-Object {
    $q = Get-ItemProperty $_.PSPath
    $label = if ($q.MUIVerb) { $q.MUIVerb } else { $q.'(default)' }
    Write-Host ("  {0}   [{1}]   Position={2}" -f $_.PSChildName, $label, $q.Position)
}
if (-not $iconValue) { Write-Host 'Note: no NVIDIA icon source found, the entry has no icon.' }
Write-Host 'Right-click the desktop > NVIDIA Control Panel.'
Write-Host 'Services start when you open it and are stopped + disabled when you close it.'
Write-Host 'Run this .bat again to reinstall or uninstall.'
