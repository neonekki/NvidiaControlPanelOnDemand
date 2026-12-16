# NvidiaControlPanelOnDemand

A desktop right-click entry for the NVIDIA Control Panel that only runs NVIDIA's services while you are actually using the panel.

Right-click the desktop -> **NVIDIA Control Panel**. The containers start, the panel opens, and as soon as you close it the services are stopped and set back to Disabled.

## Why

Keeping NVIDIA's background containers disabled is a common way to cut idle RAM, CPU and disk use:

- `NVDisplay.ContainerLocalSystem` (`NVDisplay.Container.exe`)
- `NvContainerLocalSystem` (`nvcontainer.exe`)
- `NvTelemetryContainer`

The catch: with those services disabled the Control Panel will not launch, and NVIDIA's own right-click entry is gone too. This script gives you the menu entry back without leaving the services running 24/7.

## What it does

- Adds **NVIDIA Control Panel** to the desktop / folder background right-click menu, under your existing **Resolution** entry when one is present.
- Starts the NVIDIA services on demand (from a hidden elevated scheduled task, so no UAC prompt when you click), waits for `NVDisplay.ContainerLocalSystem` to report Running, then opens the panel.
- Waits for `nvcplui.exe` to exit, then stops the services and sets them back to **Disabled**.
- Hides its own entry with `LegacyDisable` while the panel is open, because NVIDIA registers its own entry as soon as the containers are running. The entry comes back when the services stop.
- Safety net: an `NvcplOnDemand_Off` task also runs at logon, so a crash or shutdown with the panel open can never leave the services running.
- Pulls the icon out of `NVDisplay.Container.exe` (found through the service registration) and saves it as a local .ico, so driver updates cannot break it. Falls back to the Store app logo.
- Includes a real uninstall that restores the exact service startup types you had **before** install (Disabled stays Disabled). Reinstalling keeps that original snapshot.

## Requirements

- Windows 10 or 11
- NVIDIA driver installed, with the **NVIDIA Control Panel** app from the Microsoft Store
- Administrator rights for install and uninstall (the script elevates itself)

## Install

1. Download `Nvidia-Control-Panel-On-Demand.bat`.
2. Double-click it and approve the UAC prompt.
3. Right-click the desktop.

If you have your own icon, drop `nvcpl.ico` or `nvcpl.png` next to the .bat before running it, or set `$IconSource` at the top of the file.

### Options (top of the script)

| Variable | Default | What it does |
| --- | --- | --- |
| `$IconSource` | empty | Any .ico / .png / .exe / .dll (plus `,N` for icon index) to use as the menu icon |
| `$DesktopOnly` | `$false` | Force the entry into the desktop-only menu instead of following your Resolution entry |

## Uninstall

Run the .bat again, answer **U**. It removes the menu entry, both scheduled tasks and `%LOCALAPPDATA%\NvcplOnDemand`, and puts the service startup types back the way they were.

## How it works

| Piece | Where |
| --- | --- |
| Menu entry | `HKLM\SOFTWARE\Classes\DesktopBackground\Shell\zz_NVIDIAControlPanel` (or the `Directory\Background\shell` / HKCU equivalent) |
| Click handler | `conhost.exe --headless powershell.exe -File launch.ps1` - no console window |
| Start services | Scheduled task `NvcplOnDemand_On` (S4U, highest privileges, session 0) |
| Stop services | Scheduled task `NvcplOnDemand_Off`, also triggered at logon |
| Files | `%LOCALAPPDATA%\NvcplOnDemand\` (`launch.ps1`, `nvcpl.ico`, `original-services.json`, `launch.log`) |

The `.bat` is a batch/PowerShell polyglot: the batch part handles elevation and hands the file to PowerShell, which runs the part below the `#>`.

## Notes

- First open takes a couple of seconds while the containers start; that is normal for on-demand.
- `launch.log` in the install folder records what the click handler did - useful if the panel ever refuses to open.
- On Windows 11 this is the classic (Win+X -> "Show more options") menu.
- If something else on your system depends on `nvcontainer.exe` running, it will not be running while this is installed. That is the point, but it is worth knowing.
- Only the desktop/folder background menu is touched; nothing else in the NVIDIA stack is modified.

## License

GPLv3 - see [LICENSE](LICENSE).
