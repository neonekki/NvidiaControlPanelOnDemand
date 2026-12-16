<# : batch portion
@echo off
setlocal
title NVIDIA Control Panel On-Demand
rem fltmc needs admin and works even when the Server service is disabled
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

# ---------- Options ----------
# Menu icon: any .ico / .png / .exe / .dll, add ,N for icon number N. Empty = nvcpl.ico/.png next to this .bat, else NVIDIA's own icon.
$IconSource  = ''
# $true = always use the desktop-only menu. $false = sit next to your "Resolution" entry if you have one.
$DesktopOnly = $false

$ErrorActionPreference = 'Stop'
$name     = 'NvcplOnDemand'
$dir      = "$env:LOCALAPPDATA\$name"
$origFile = "$dir\original-services.json"
$user     = "$env:USERDOMAIN\$env:USERNAME"
$svcs     = 'NVDisplay.ContainerLocalSystem', 'NvContainerLocalSystem'
$all      = $svcs + 'NvTelemetryContainer'
$roots    = foreach ($c in 'DesktopBackground\Shell', 'Directory\Background\shell') { "HKLM:\SOFTWARE\Classes\$c"; "HKCU:\Software\Classes\$c" }

# Every menu entry this tool (any version) created
function Get-OurKeys {
    foreach ($r in $roots) {
        Get-ChildItem $r -ErrorAction SilentlyContinue |
            Where-Object { (Get-ItemProperty "$($_.PSPath)\command" -ErrorAction SilentlyContinue).'(default)' -like "*$name*" }
    }
}

function Restore-Services {
    $orig = if (Test-Path $origFile) { Get-Content $origFile -Raw | ConvertFrom-Json }
    foreach ($s in Get-Service $all -ErrorAction SilentlyContinue) {
        $o = $orig.($s.Name)
        if ($o) {
            Set-Service $s.Name -StartupType $o.StartType
            if ($o.WasRunning) { Start-Service $s.Name -ErrorAction Continue }
        } else {
            Set-Service $s.Name -StartupType Automatic     # installed by a version that saved no state
        }
    }
}

# ---------- Already installed: reinstall or uninstall ----------
$existing = @(Get-OurKeys)
if ($existing) {
    $a = Read-Host 'Already installed. [R]einstall/update or [U]ninstall? (R/U)'
    if ($a -notmatch '^[RU]') { return }
    $existing | Remove-Item -Recurse -Force
    if ($a -match '^U') {
        Unregister-ScheduledTask -TaskName "${name}_On", "${name}_Off" -Confirm:$false -ErrorAction SilentlyContinue
        Restore-Services
        Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
        Write-Host 'Removed. Service startup types restored to what they were before install.'
        return
    }
}

# ---------- Install ----------
$pkg = Get-AppxPackage -Name 'NVIDIACorp.NVIDIAControlPanel' | Select-Object -First 1
if (-not $pkg) { Write-Host 'NVIDIA Control Panel (Store app) not found. Install it from the Microsoft Store first.'; return }
# Tasks only touch services that exist, so no step fails (run the .bat again after installing e.g. the NVIDIA App)
$all  = @(Get-Service $all -ErrorAction SilentlyContinue).Name
$svcs = $svcs | Where-Object { $_ -in $all }
if ('NVDisplay.ContainerLocalSystem' -notin $all) { Write-Host 'NVDisplay.ContainerLocalSystem service not found. Install the NVIDIA driver first.'; return }

New-Item $dir -ItemType Directory -Force | Out-Null
Remove-Item "$dir\icon-candidates" -Recurse -Force -ErrorAction SilentlyContinue   # left by older versions

# Snapshot service state on first install only: on a reinstall the services are already disabled by us
if (-not $existing) {
    $orig = @{}
    Get-Service $all -ErrorAction SilentlyContinue | ForEach-Object { $orig[$_.Name] = @{ StartType = "$($_.StartType)"; WasRunning = $_.Status -eq 'Running' } }
    $orig | ConvertTo-Json | Set-Content $origFile -Encoding UTF8
}

# Click handler: runs as the normal user, the scheduled tasks do the admin work
@'
$ErrorActionPreference = 'SilentlyContinue'
$log = "$PSScriptRoot\launch.log"
function Write-Log($m) { "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $m" | Add-Content $log }
if ((Get-Item $log).Length -gt 64kb) { Remove-Item $log }
# One launcher at a time: a second click while the panel is open just exits
try { $lock = [IO.File]::Open("$PSScriptRoot\launch.lock", 'OpenOrCreate', 'ReadWrite', 'None') } catch { exit }
try {
    if (-not (Get-Process nvcplui)) {
        $svc = Get-Service NVDisplay.ContainerLocalSystem
        # Quick reopen: let the previous Off task and the service stop finish, or the start below fails
        $ts = New-Object -ComObject Schedule.Service; $ts.Connect()
        for ($i = 0; $i -lt 40 -and $ts.GetFolder('\').GetTask('NvcplOnDemand_Off').State -eq 4; $i++) { Start-Sleep -Milliseconds 250 }   # 4 = running
        if ($svc.Status -eq 'StopPending') { try { $svc.WaitForStatus('Stopped', '00:00:15') } catch {} }
        schtasks.exe /run /tn NvcplOnDemand_On | Out-Null
        try { $svc.WaitForStatus('Running', '00:00:20') } catch {}
        Write-Log "display container: $($svc.Status)"
        Start-Process 'shell:AppsFolder\__AUMID__'
        for ($i = 0; $i -lt 120 -and -not (Get-Process nvcplui); $i++) { Start-Sleep -Milliseconds 250 }
    }
    if (Get-Process nvcplui) { Wait-Process -Name nvcplui } else { Write-Log 'control panel never appeared' }
} finally {
    schtasks.exe /run /tn NvcplOnDemand_Off | Out-Null
    Write-Log 'services stopped'
    $lock.Dispose()
}
'@.Replace('__AUMID__', "$($pkg.PackageFamilyName)!NVIDIACorp.NVIDIAControlPanel") | Set-Content "$dir\launch.ps1" -Encoding ASCII

# ---------- Icon, copied to a local .ico so driver updates (new DriverStore folder) cannot break it ----------
$ico = "$dir\nvcpl.ico"
try {
    Add-Type -AssemblyName System.Drawing
    Add-Type -Namespace NvW -Name Ico -MemberDefinition '[DllImport("shell32.dll", CharSet=CharSet.Unicode)] public static extern int ExtractIconEx(string f, int i, IntPtr[] l, IntPtr[] s, int n);'
    function Save-Ico($img) {   # 32x32 PNG inside an .ico keeps the alpha channel
        $bmp = New-Object Drawing.Bitmap 32, 32
        $g = [Drawing.Graphics]::FromImage($bmp)
        $g.InterpolationMode = 'HighQualityBicubic'
        $g.DrawImage($img, 0, 0, 32, 32)
        $g.Dispose()
        $ms = New-Object IO.MemoryStream
        $bmp.Save($ms, [Drawing.Imaging.ImageFormat]::Png)
        $png = $ms.ToArray()
        $hdr = [byte[]](0,0, 1,0, 1,0, 32,32,0,0, 1,0, 32,0) + [BitConverter]::GetBytes([uint32]$png.Length) + [BitConverter]::GetBytes([uint32]22)
        [IO.File]::WriteAllBytes($ico, [byte[]]($hdr + $png))
    }
    $src = $IconSource
    if (-not $src) { $src = Get-ChildItem $env:NVSELF -Filter 'nvcpl.*' -ErrorAction SilentlyContinue | Where-Object Extension -in '.ico', '.png' | Select-Object -First 1 -ExpandProperty FullName }
    if (-not $src -and (Get-CimInstance Win32_Service -Filter "Name='NVDisplay.ContainerLocalSystem'").PathName -match '^"?(.+?\.exe)') { $src = $Matches[1] }
    if (-not $src) { $src = Get-ChildItem "$($pkg.InstallLocation)\Assets" -Filter 'Square44x44Logo*.png' | Select-Object -First 1 -ExpandProperty FullName }
    $path, $idx = $src, 0
    if ($src -match '^(.*?),\s*(-?\d+)$') { $path, $idx = $Matches[1], [int]$Matches[2] }
    $path = $path.Trim('"')
    switch ([IO.Path]::GetExtension($path).ToLower()) {
        '.ico'  { Copy-Item $path $ico -Force }
        '.png'  { Save-Ico ([Drawing.Image]::FromFile($path)) }
        default {
            $h = [IntPtr[]]@([IntPtr]::Zero)
            if ([NvW.Ico]::ExtractIconEx($path, $idx, $h, $null, 1) -gt 0) { Save-Ico ([Drawing.Icon]::FromHandle($h[0]).ToBitmap()) }
        }
    }
    Write-Host "Icon from: $src"
} catch { Write-Warning "No icon: $_" }

# ---------- Menu entry, next to "Resolution" when present ----------
$root = 'HKLM:\SOFTWARE\Classes\DesktopBackground\Shell'
$res = $null
if (-not $DesktopOnly) {
    $res = $roots | ForEach-Object { Get-ChildItem $_ -ErrorAction SilentlyContinue } | Where-Object {
        $p = Get-ItemProperty $_.PSPath
        'Resolution' -in $_.PSChildName, $p.MUIVerb, $p.'(default)'
    } | Select-Object -First 1
    if ($res) { $root = $res.PSParentPath }
}
$key = "$root\zz_NVIDIAControlPanel"   # zz sorts it after the other entries there
New-Item "$key\command" -Force | Out-Null
Set-ItemProperty $key '(default)' 'NVIDIA Control Panel'
Set-ItemProperty $key SeparatorBefore ''
Set-ItemProperty $key SeparatorAfter ''
if ($res -and ($pos = (Get-ItemProperty $res.PSPath).Position)) { Set-ItemProperty $key Position $pos }
if (Test-Path $ico) { Set-ItemProperty $key Icon $ico }
# conhost --headless runs PowerShell with no console window
Set-ItemProperty "$key\command" '(default)' "conhost.exe --headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$dir\launch.ps1`""

# ---------- Elevated tasks ----------
# S4U runs hidden in session 0, so the click needs no UAC prompt.
# NVIDIA adds its own menu entry while its services run, so ours is hidden (LegacyDisable) in that time.
$sid    = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$regKey = (Get-Item $key).Name -replace '^HKEY_CURRENT_USER', "HKU\$sid"   # S4U has no HKCU of ours loaded
function New-Act($exe, $arg) { New-ScheduledTaskAction -Execute $exe -Argument $arg }
$on  = @(New-Act reg.exe "add `"$regKey`" /v LegacyDisable /t REG_SZ /d `"`" /f") + ($svcs | ForEach-Object { New-Act sc.exe "config $_ start= demand"; New-Act sc.exe "start $_" })
$off = @($all | ForEach-Object { New-Act sc.exe "stop $_"; New-Act sc.exe "config $_ start= disabled" }) + (New-Act reg.exe "delete `"$regKey`" /v LegacyDisable /f")
$prin = New-ScheduledTaskPrincipal -UserId $user -LogonType S4U -RunLevel Highest
$set  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -Hidden -ExecutionTimeLimit (New-TimeSpan -Minutes 2)
Register-ScheduledTask "${name}_On" -Action $on -Principal $prin -Settings $set -Force | Out-Null
# Off also runs at logon, in case the PC shut down with the panel open
Register-ScheduledTask "${name}_Off" -Action $off -Principal $prin -Settings $set -Trigger (New-ScheduledTaskTrigger -AtLogOn -User $user) -Force | Out-Null
Start-ScheduledTask "${name}_Off"

Write-Host "Entry written to: $key"
if ($root -like '*Directory*') { Write-Host 'Your Resolution entry is in the all-folders menu, so this entry shows in every folder background too. Set $DesktopOnly = $true to avoid that.' }
Write-Host 'Right-click the desktop > NVIDIA Control Panel. Services run only while the panel is open.'
Write-Host 'Run this .bat again to reinstall or uninstall.'
