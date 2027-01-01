# Installs, updates and removes DialPOS Support on a throwaway Windows (a GitHub runner or a test VM).
# Never run it on a computer that is in use: it removes the installed DialPOS Support.
#
# Each part starts on a Windows without DialPOS Support, so the parts can run at the same time on different ones.
#   Refuse        Windows too old (-Setup compiled with /DMyMinVersion=10.0.60000): nothing gets installed
#   FailedNew     the host can't start on a first installation: everything is removed again
#   FailedUpdate  the host can't start in an update: the old version is back and works
#   New           installation, app, the same version again, uninstall
#   Update        update from -OldSetup, app, uninstall
#   OldDriver     update from a version that had a virtual display driver
#   LateInternet  the internet comes back later than the computer: it goes online by itself (needs openssl and Python with aiohttp)
#   LateKey       the API key is saved after the app started: it goes online without a restart (needs the same)
#
# Setup logs and a picture of the app go to the folder evidence.
param(
    [Parameter(Mandatory = $true)][ValidateSet('Refuse', 'FailedNew', 'FailedUpdate', 'New', 'Update', 'OldDriver', 'LateInternet', 'LateKey')][string]$Part,
    [Parameter(Mandatory = $true)][string]$Setup,
    [string]$OldSetup,
    [switch]$SkipApp
)
$ErrorActionPreference = 'Stop'
if (-not $env:CI) { throw 'This test removes DialPOS Support. Set CI=1 on a throwaway computer to run it.' }

$old = "$env:ProgramFiles\QuickDesk"
$new = "$env:ProgramFiles\DialPOS-Support"
$data = "$env:APPDATA\QuickDesk"
$desktop = "$env:PUBLIC\Desktop\DialPOS Support.lnk"
$startup = "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Startup"
$uninstallKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{B7E3F2A1-8C4D-4E5F-9A6B-1D2E3F4A5B6C}_is1'
$ifeo = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\DialPOS-Support-Host.exe'
$aiConfig = "$env:APPDATA\Code\User\mcp.json"
$server = 'ws://127.0.0.1:9/kept-by-the-update'
$evidence = (New-Item -ItemType Directory evidence -Force).FullName
$script:failed = 0

function Check([string]$What, $Ok) {
    if ($Ok) { Write-Host "  ok    $What" } else { Write-Host "::error::FAILED: $What"; $script:failed++ }
}
function Run-Setup([string]$Path) {
    $log = Join-Path $evidence "setup-$(@(Get-ChildItem $evidence).Count + 1).log"
    $p = Start-Process $Path "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /LOG=`"$log`"" -PassThru
    if (-not $p.WaitForExit(240000)) { $p.Kill(); throw "setup does not end, see $log" }
    Write-Host "  setup ended with $($p.ExitCode)"
    if ($p.ExitCode -ne 0) {
        Get-Content $log | Select-String 'sc\.exe|taskkill|service|error|Rolling|Not finished|exception|Abort' | Select-Object -Last 25 | Out-Host
    }
    $script:lastLog = $log
    $p.ExitCode
}
function Show-Reason { Get-Content $script:lastLog | Select-String 'Host service: |Rolling back|putting back|canceled' -CaseSensitive | Out-Host }
function Break-Host {
    New-Item $ifeo -Force | Out-Null
    Set-ItemProperty $ifeo Debugger 'C:\does-not-exist.exe'
}
function Service { Get-CimInstance Win32_Service -Filter "Name='QuickDeskHost'" }
function Target([string]$Link) { (New-Object -ComObject WScript.Shell).CreateShortcut($Link).TargetPath }
function Arguments([string]$Link) { (New-Object -ComObject WScript.Shell).CreateShortcut($Link).Arguments }
function Leftovers { Get-Process | Where-Object ProcessName -match '^(quickdesk|dialpos-support)' }
function Crashes([datetime]$Since) {
    Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Id = 1000; StartTime = $Since } -ErrorAction SilentlyContinue |
        Where-Object Message -match 'quickdesk|dialpos'
}
function Save-Picture([string]$Shot) {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    $area = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $image = New-Object System.Drawing.Bitmap $area.Width, $area.Height
    [System.Drawing.Graphics]::FromImage($image).CopyFromScreen($area.Location, [System.Drawing.Point]::Empty, $area.Size)
    $image.Save($Shot)
}
function Start-App([string]$Exe, [string]$Shot, [string]$Arguments = ' ') {
    $since = Get-Date
    $app = Start-Process $Exe $Arguments -PassThru
    Start-Sleep 20
    $app.Refresh()
    Check "$(Split-Path $Exe -Leaf) is still running after 20 seconds" (-not $app.HasExited)
    Check 'Windows recorded no crash' (-not (Crashes $since))
    if (-not $app.HasExited) { $script:title = $app.MainWindowTitle }
    if ($Shot) { Save-Picture $Shot }
    Get-Process | Where-Object ProcessName -match '^(quickdesk|dialpos-support)' | Select-Object ProcessName, Id, Path | Out-Host
    $app
}
function App-Log { Get-ChildItem "$data\logs\app_*.log" | Sort-Object LastWriteTime | Select-Object -Last 1 | Get-Content -Raw }

# The app must not reach the real server from a test.
Add-Content "$env:SystemRoot\System32\drivers\etc\hosts" "`n127.0.0.1 desk.dialpos.com"

if ($Part -eq 'Refuse') {
    Write-Host '== Windows is too old'
    Check 'setup refuses' ((Run-Setup $Setup) -ne 0)
    Check 'the reason is in the log' ((Get-Content $script:lastLog -Raw) -match 'needs 64-bit Windows 10 \(version 1809')
    Check 'nothing was installed' (-not (Test-Path $new) -and -not (Service))
}

if ($Part -eq 'FailedNew') {
    Write-Host '== First installation when the host cannot start'
    Break-Host
    Check 'setup reports a failure' ((Run-Setup $Setup) -ne 0)
    Show-Reason
    Check 'the reason is in the log' ((Get-Content $script:lastLog -Raw) -cmatch 'Host service: (Windows could not start|The host service could not be registered)')
    Check 'nothing is left' (-not (Test-Path $new) -and -not (Service) -and -not (Test-Path $desktop) -and -not (Test-Path $uninstallKey))
    Check 'no process is left' (-not (Leftovers))
}

if ($Part -in 'FailedUpdate', 'Update') {
    Write-Host '== 4.4.0.1, the version that is out there'
    Check 'installs' ((Run-Setup $OldSetup) -eq 0)
    (Start-App "$old\QuickDesk.exe") | Stop-Process -Force
    Start-Sleep 2
    python -c "import sqlite3,sys; c=sqlite3.connect(sys.argv[1]); c.execute('REPLACE INTO key_value_new VALUES(?,?)', ('signalingServerUrl', sys.argv[2])); c.commit(); print(c.execute('SELECT name FROM key_value_new').fetchall())" "$data\db\appconfig.db" $server
    Set-Content "$data\host.conf" '{"test":"device identity"}'
    # An AI app that was set up with the old version, with a comment that a JSON writer would drop.
    New-Item -ItemType Directory "$env:APPDATA\Code\User" -Force | Out-Null
    [IO.File]::WriteAllText($aiConfig, "{ // mine`n  `"servers`": { `"quickdesk`": { `"command`": `"cmd`", `"args`": [`"/c`", `"C:\\Program Files\\QuickDesk\\quickdesk-mcp.exe`"] } } }")
    # Another administrator installed it, so the host keeps this computer's identity in another folder.
    $elsewhere = 'C:\ProgramData\other admin\QuickDesk'
    New-Item -ItemType Directory $elsewhere -Force | Out-Null
    Set-ItemProperty HKLM:\SYSTEM\CurrentControlSet\Services\QuickDeskHost ImagePath "`"$old\quickdesk_host.exe`" --type=service --log-dir=`"$elsewhere\logs`" --config-dir=`"$elsewhere`""
    $oldPath = (Service).PathName
    Write-Host "  $oldPath"
    $shell = New-Object -ComObject WScript.Shell
    New-Item -ItemType Directory $startup -Force | Out-Null
    $link = $shell.CreateShortcut("$startup\QuickDesk.lnk"); $link.TargetPath = "$old\QuickDesk.exe"; $link.Save()
    $before = Get-ChildItem $data -Recurse -File | Where-Object FullName -notmatch '\\logs\\' | Get-FileHash

}

if ($Part -eq 'FailedUpdate') {
    Write-Host '== Update when the new host cannot start'
    Break-Host
    Check 'setup reports a failure' ((Run-Setup $Setup) -ne 0)
    Show-Reason
    Check 'the old program is back' ((Test-Path "$old\QuickDesk.exe") -and (Test-Path "$old\unins000.exe"))
    Check 'no new folder and no copy are left' (-not (Test-Path $new) -and -not (Test-Path "$old.old"))
    Check 'the old host service runs again' ((Service).State -eq 'Running' -and (Service).PathName -eq $oldPath)
    Check 'the shortcut opens the old program' ((Target $desktop) -eq "$old\QuickDesk.exe")
    Check 'Windows still lists 4.4.0.1' ((Get-ItemProperty $uninstallKey).DisplayVersion -eq '4.4.0.1')
}

if ($Part -eq 'Update') {
    Write-Host '== Update'
    Start-Process "$old\QuickDesk.exe"
    Start-Sleep 5
    Check 'installs while the old app is open' ((Run-Setup $Setup) -eq 0)
    Check 'the old folder is gone' (-not (Test-Path $old) -and -not (Test-Path "$old.old"))
    Check 'the host keeps its identity folder' ((Service).PathName -eq $oldPath.Replace("$old\quickdesk_host.exe", "$new\DialPOS-Support-Host.exe"))
    Check 'there is one host service' (@(Get-CimInstance Win32_Service | Where-Object PathName -match 'quickdesk|dialpos').Count -eq 1)
    $after = Get-ChildItem $data -Recurse -File | Where-Object FullName -notmatch '\\logs\\' | Get-FileHash
    Check 'settings, devices and identity are unchanged' (-not (Compare-Object $before $after -Property Path, Hash))
    Check 'start with Windows opens the new program' ((Target "$startup\DialPOS Support.lnk") -eq "$new\DialPOS-Support.exe" -and -not (Test-Path "$startup\QuickDesk.lnk"))
    Check 'Windows lists it once' (@(Get-ChildItem (Split-Path $uninstallKey) | Get-ItemProperty | Where-Object DisplayName -match 'DialPOS Support|QuickDesk').Count -eq 1)
}

if ($Part -eq 'OldDriver') {
    Write-Host '== Update from a version that had the display driver'
    $vdd = "$old\drivers\vdd"
    New-Item -ItemType Directory $vdd | Out-Null
    Copy-Item "$PSScriptRoot\..\..\quickdesk-virtual-display\prebuilt\x64\*" $vdd
    Start-Process "$vdd\nefconw.exe" '--create-device-node --class-name Display --class-guid "{4D36E968-E325-11CE-BFC1-08002BE10318}" --hardware-id Root\QuickDesk\VDD --no-duplicates' -Wait
    function Device { Get-PnpDevice | Where-Object HardwareID -contains 'Root\QuickDesk\VDD' }
    if (-not (Device)) { throw 'the old device was not created, so this test proves nothing' }
    Check 'installs' ((Run-Setup $Setup) -eq 0)
    Check 'the display device is gone' (-not (Device))
    Check 'the driver files are gone' (-not (Test-Path $old) -and -not (Test-Path "$old.old") -and -not (Test-Path "$new\drivers"))
    Check 'no display driver was installed' (-not (pnputil /enum-drivers | Select-String quickdesk))
    Check 'the host service runs' ((Service).State -eq 'Running')
}

if ($Part -in 'LateInternet', 'LateKey') {
    Check 'installs' ((Run-Setup $Setup) -eq 0)
    openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=desk.dialpos.com -addext subjectAltName=DNS:desk.dialpos.com -keyout "$env:TEMP\key.pem" -out "$env:TEMP\cert.pem" 2>$null
    Import-Certificate "$env:TEMP\cert.pem" -CertStoreLocation Cert:\LocalMachine\Root | Out-Null
    function Start-Server([string]$Said, [string]$Key) {
        Start-Process python "-u `"$PSScriptRoot\stand-in-server.py`" `"$env:TEMP\cert.pem`" `"$env:TEMP\key.pem`" $Key" -PassThru -NoNewWindow -RedirectStandardOutput $Said -RedirectStandardError "$Said.errors"
    }
    function Wait-For([string]$Text, [string]$Said, [int]$Seconds) {
        $since = Get-Date
        while (((Get-Date) - $since).TotalSeconds -lt $Seconds -and -not (Select-String $Text $Said -Quiet)) { Start-Sleep 1 }
        Write-Host "  $([int]((Get-Date) - $since).TotalSeconds) seconds until '$Text'"
        Select-String $Text $Said -Quiet
    }
}

if ($Part -eq 'LateInternet') {
    foreach ($computer in 'new', 'known') {
        Write-Host "== A $computer computer starts without internet"
        Check 'it has a device ID from before' ((Test-Path "$data\host.conf") -eq ($computer -eq 'known'))
        $app = Start-App "$new\DialPOS-Support.exe" '' '--tray'
        $said = "$evidence\server-$computer.txt"
        $server = Start-Server $said
        Check 'it goes online by itself' (Wait-For 'online: host' $said 90)
        Get-Content $said, "$said.errors" | Out-Host
        $app, $server | Stop-Process -Force
        Start-Sleep 5
    }
    Get-Content "$data\logs\quickdesk_host.log" | Select-String 'reconnect|provision|signal' | Select-Object -Last 40 | Out-Host
}

if ($Part -eq 'LateKey') {
    Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Windows.Forms
    Add-Type -Namespace Test -Name Mouse -MemberDefinition '[DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y); [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint x, uint y, uint data, System.UIntPtr extra);'
    # Opens Settings > Network, types the key and clicks Update, as a technician does.
    function Save-Key([System.Diagnostics.Process]$App, [string]$Key) {
        $window = [System.Windows.Automation.AutomationElement]::FromHandle($App.MainWindowHandle)
        function Controls {
            $all = $window.FindAll('Descendants', [System.Windows.Automation.Condition]::TrueCondition)
            $all | ForEach-Object { "$($_.Current.ControlType.ProgrammaticName) '$($_.Current.Name)' $($_.Current.BoundingRectangle)" } | Set-Content "$evidence\controls.txt"
            $all
        }
        function Press($Control) {
            if (-not $Control) { throw 'a button is missing, see controls.txt' }
            $Control.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
            Start-Sleep 2
        }
        Press (Controls | Where-Object { $_.Current.Name -eq 'Settings' })
        Press (Controls | Where-Object { $_.Current.Name -eq 'Network' })
        # The first Update is for the server address. Windows gets no name for a password field, so take the one beside the button.
        $all = Controls
        $update = @($all | Where-Object { $_.Current.Name -eq 'Update' })[1]
        $field = ($all | Where-Object { $_.Current.ControlType -eq [System.Windows.Automation.ControlType]::Edit -and $_.Current.BoundingRectangle.Y -eq $update.Current.BoundingRectangle.Y }).Current.BoundingRectangle
        [Test.Mouse]::SetCursorPos($field.X + 50, $field.Y + $field.Height / 2) | Out-Null
        [Test.Mouse]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 100; [Test.Mouse]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
        Start-Sleep 1
        [System.Windows.Forms.SendKeys]::SendWait('^a'); [System.Windows.Forms.SendKeys]::SendWait($Key)
        Start-Sleep 1
        Press $update
    }
    foreach ($computer in 'new', 'known') {
        Write-Host "== A $computer computer starts without the right API key"
        Check 'it has a device ID from before' ((Test-Path "$data\host.conf") -eq ($computer -eq 'known'))
        $said = "$evidence\server-$computer.txt"
        $server = Start-Server $said "key-for-the-$computer-computer"
        $app = Start-App "$new\DialPOS-Support.exe" "$evidence\$computer.png"
        Check 'the server refuses it' (Wait-For 'refused' $said 30)
        Check 'it is not online' (-not (Select-String 'online: host' $said -Quiet))
        Save-Key $app "key-for-the-$computer-computer"
        Save-Picture "$evidence\$computer-saved.png"
        Check 'it goes online when the key is saved' (Wait-For 'online: host' $said 30)
        Start-Sleep 15
        Check 'it stays online, once' (@(Select-String 'online: host' $said).Count - @(Select-String 'offline: host' $said).Count -eq 1)
        Get-Content $said, "$said.errors" | Out-Host
        $app, $server | Stop-Process -Force
        Start-Sleep 5
    }
    Get-Content "$data\logs\quickdesk_host.log" | Select-String 'reconnect|provision|signal' | Select-Object -Last 40 | Out-Host
}

if ($Part -eq 'New') {
    Write-Host '== First installation'
    Check 'installs' ((Run-Setup $Setup) -eq 0)
}

if ($Part -in 'New', 'Update') {
    Write-Host '== Installed'
    $service = Service
    $service | Format-List Name, DisplayName, Description, State, StartMode, StartName, PathName | Out-Host
    Check 'the host service runs' ($service.State -eq 'Running')
    Check 'it starts with Windows' ($service.StartMode -eq 'Auto')
    Check 'its name is DialPOS Support Host Service' ($service.DisplayName -eq 'DialPOS Support Host Service')
    Check 'the desktop shortcut opens DialPOS-Support.exe' ((Target $desktop) -eq "$new\DialPOS-Support.exe")
    $programs = Get-ChildItem $new -Filter *.exe | Where-Object Name -notmatch '^unins'
    $programs | ForEach-Object { $_.VersionInfo } | Format-Table OriginalFilename, FileDescription, ProductName, CompanyName, FileVersion | Out-Host
    Check 'no program is called QuickDesk' (-not ($programs | Where-Object { "$($_.Name) $($_.VersionInfo.FileDescription) $($_.VersionInfo.ProductName)" -match 'quick' }))
    Check 'every program has our version' (-not ($programs | Where-Object { $_.VersionInfo.FileVersion -ne (Get-ItemProperty $uninstallKey).DisplayVersion }))
    Check 'every file is for 64-bit Windows 10' (-not (Get-ChildItem $new -Recurse -Include *.exe, *.dll | Where-Object Name -notmatch '^unins' | Where-Object {
        $file = [IO.File]::OpenRead($_.FullName); $bytes = New-Object byte[] 1024; $file.Read($bytes, 0, 1024) | Out-Null; $file.Close()
        $pe = [BitConverter]::ToInt32($bytes, 60)
        $bad = [BitConverter]::ToUInt16($bytes, $pe + 4) -ne 0x8664 -or [BitConverter]::ToUInt16($bytes, $pe + 72) -gt 10
        if ($bad) { Write-Host "  $($_.FullName)" }
        $bad
    }))
    Check 'the publisher in the files is KDNY' (-not (@($programs) + @(Get-Item "$new\dialpos_engine.dll") | Where-Object { $_.VersionInfo.CompanyName -ne 'KDNY' }))
    Check 'Windows lists KDNY as the publisher' ((Get-ItemProperty $uninstallKey).Publisher -eq 'KDNY')
    $named = @(Get-ChildItem $new -Recurse | Where-Object Name -match 'quickdesk')
    $named | Select-Object FullName | Out-Host
    Check 'no file is called QuickDesk' (-not $named)
    $licenses = "$new\licenses"
    Check 'the licenses are there' ((Get-Content "$licenses\LICENSE" -Raw) -match 'Barry' -and (Get-Content "$licenses\RUST_LICENSES.txt" -Raw) -match 'tokio')
    $notices = Get-Content "$licenses\THIRD_PARTY_LICENSES" -Raw
    foreach ($text in 'Copyright \(c\) 2026 Barry', 'The Chromium Authors', 'GNU LESSER GENERAL PUBLIC LICENSE', 'FFmpeg developers', 'Apache License') {
        Check "the notices contain '$text'" ($notices -match $text)
    }

    if (-not $SkipApp) {
        Write-Host '== The app'
        $app = Start-App "$new\DialPOS-Support.exe" "$evidence\app.png"
        Check "its window is called DialPOS Support (is '$($script:title)')" ($script:title -eq 'DialPOS Support')
        $log = App-Log
        ($log -split "`n") | Select-String 'server URL|service|Host|\[error\]|\[critical\]' | Select-Object -Last 25 | Out-Host
        if ($Part -eq 'Update') { Check 'it still uses the server saved by 4.4.0.1' ($log -match [regex]::Escape("Loaded signaling server URL: $server")) }
        if ($Part -eq 'Update') {
            $config = Get-Content $aiConfig -Raw
            Check 'an AI app that was set up before finds the connector' ($config -match [regex]::Escape($new.Replace('\', '\\') + '\\DialPOS-Support-MCP.exe') -and $config -notmatch 'quickdesk-mcp' -and $config -match '// mine')
        }
        Check 'it talks to the host service' ($log -match 'Write pipe connected')
        Check 'it uses no second settings folder' (-not (Test-Path "$env:APPDATA\DialPOS-Support"))
        Check 'one app and one client run' (@(Leftovers | Where-Object ProcessName -match 'Support$|Client$').Count -le 2)
        $link = "$startup\DialPOS Support.lnk"
        Check 'it starts with Windows, in the tray' ((Target $link) -eq "$new\DialPOS-Support.exe" -and (Arguments $link) -eq '--tray')
    }

    if ($Part -eq 'New' -and -not $SkipApp) {
        Write-Host '== As after a restart: from the startup shortcut'
        function Hosts-Connected { ([regex]::Matches((App-Log), 'Write pipe connected')).Count }
        $app | Stop-Process -Force
        Start-Sleep 5
        $connected = Hosts-Connected
        $app = Start-App (Target $link) "$evidence\tray.png" (Arguments $link)
        Check "it shows no window (is '$($script:title)')" (-not $script:title)
        Check 'it talks to the host service' ((Hosts-Connected) -gt $connected)
        Start-Process "$new\DialPOS-Support.exe"
        Start-Sleep 5
        $app.Refresh()
        Check 'opening it shows the window' ($app.MainWindowTitle -eq 'DialPOS Support')

        Write-Host '== Turned off by the user'
        $app | Stop-Process -Force
        Remove-Item $link
        Start-Sleep 2
        $app = Start-App "$new\DialPOS-Support.exe"
        Check 'it stays off' (-not (Test-Path $link))
    }

    if ($Part -eq 'New') {
        Write-Host '== The same version again, with the app open'
        Copy-Item "$new\dialpos_engine.dll" "$new\quickdesk_core.dll"  # its name in 4.4.0.2
        Check 'installs' ((Run-Setup $Setup) -eq 0)
        Check 'the host service runs' ((Service).State -eq 'Running')
        Check 'no copy is left' (-not (Test-Path "$new.old"))
        Check 'the library with the old name is gone' (-not (Test-Path "$new\quickdesk_core.dll"))
    }

    Write-Host '== Uninstall'
    $p = Start-Process "$new\unins000.exe" '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' -PassThru
    $p.WaitForExit(120000) | Out-Null
    for ($i = 0; $i -lt 30 -and (Test-Path $new); $i++) { Start-Sleep 1 }
    if (Test-Path $new) { Get-ChildItem $new -Recurse | Select-Object FullName | Out-Host }
    Check 'the folder is gone' (-not (Test-Path $new))
    Check 'the host service is gone' (-not (Service))
    Check 'no process is left' (-not (Leftovers))
    Check 'the shortcuts are gone' (-not (Test-Path $desktop) -and -not (Test-Path "$startup\DialPOS Support.lnk"))
    Check 'Windows no longer lists it' (-not (Test-Path $uninstallKey))
    if ($Part -eq 'Update') { Check 'the user data is kept' (Test-Path "$data\db\appconfig.db") }
}

if ($script:failed) { throw "$($script:failed) checks failed" }
Write-Host 'All checks passed.'
