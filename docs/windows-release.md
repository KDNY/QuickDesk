# DialPOS Support for Windows

What changed, which Windows it runs on, how an update works, and how to test and release it.

## Release notes 4.4.0.6

- File Manager: every row says what it is on both computers: `EXE`, `TXT`, `JSON`, `Folder`, `Drive`. A file without an
  ending says `File`. The other computer needs no update for this.

## Release notes 4.4.0.5

- File Manager: whole folders can be sent and received, with everything in them. Tick the box in front of a folder; its name
  still opens it. A folder that is there already stays as it is, and the new one gets a number: `Driver (1)`.
- File Manager: New Folder, and Rename for files and folders, on both computers. Nothing is overwritten.
- New Folder and Rename on the other computer, and sending folders to it, need this version on the other computer too. The
  window says so when it is older. Receiving folders works with older versions.
- All of it follows the "File transfer" switch of the business, not "AI tools".
- Still so: the File Manager shows at most 1,024 items of a folder. When a folder in a transfer has more, the row says that
  not everything was copied. Shortcuts to other folders (links, junctions) are left out.

## Release notes 4.4.0.4

- The app starts with Windows, in the tray. A computer can only be reached while the app runs, and before this version it
  stayed offline after a restart until someone opened the app. The app turns this on once per Windows user, the first time
  it is opened after the installation or update. Settings > Launch at Startup turns it off, and it stays off.
- Without internet for 10 minutes after the start, the app shows the message once and keeps trying. Before, it stopped
  trying and closed when the message was confirmed.
- A new computer that has no internet when the app starts for the first time asks for its device ID again until it gets one.
- The device ID and access code appear as soon as the API key is saved. Before, they stayed on "Loading..." until the app was
  closed from the tray and opened again.
- Still so: after a restart someone has to sign in to Windows before the computer can be reached.

## Release notes 4.4.0.3

- About page of DialPOS Support: published by KDNY, our links, and Third-Party Licenses with the notices of everything in it.
- The publisher in Windows' list of apps and in the file properties is KDNY.
- The host library is called `dialpos_engine.dll`. No installed file is called QuickDesk any more.
- AI apps see the connector as `dialpos-support`. Connections that were set up before keep working: the app corrects the path
  of the connector in their settings when it starts.
- Files that are deleted through a session go to `.dialpos-trash`. An older `.quickdesk-trash` folder stays where it is.
- The licenses folder now has all notices: before, Qt, FFmpeg, the text recognition and the Rust libraries were missing.
- Not in this version: a digital signature. See [windows-signing.md](windows-signing.md).

## Release notes 4.4.0.2

- Setup checks Windows first. On a Windows that can't run the app it says so and installs nothing.
- Setup only finishes when the host service runs. If the service can't be registered or started, setup shows why, removes
  what it copied and puts the version from before back.
- The programs, the folder, the service and the file properties are called DialPOS Support. Settings, saved devices, the
  device ID and access stay as they were.
- Windows keeps the last three small crash reports of the app and the host in `%LOCALAPPDATA%\CrashDumps` (for the service:
  `C:\Windows\System32\config\systemprofile\AppData\Local\CrashDumps`).

## Root cause of the two errors in 4.4.0.1

> Unable to execute file: quickdesk_host.exe. CreateProcess failed; code 193. %1 is not a valid Win32 application.

> QuickDesk.exe - Application Error. The application was unable to start correctly (0xc0000005).

**The Windows was too old, and setup did not check.** Every Windows program states the lowest Windows it is made for.

| File | Processor | Lowest Windows in the file |
|---|---|---|
| `quickdesk_host.exe`, `quickdesk_client.exe`, `quickdesk_core.dll` | x64 | 10.0 |
| `QuickDesk.exe`, Qt 6.8.3 | x64 | 6.0 |

- **193:** Windows 7, 8 and 8.1 refuse a file that asks for 10.0, with exactly this text. Reproduced on Windows 11: with only
  that number raised above the running Windows, the unchanged host fails with 193; with the original number it starts.
- **0xc0000005:** the app asks for less, so an old Windows begins to load it. But Qt 6.8 needs Windows 10 1809 and uses
  functions that older ones don't have. It stops while Windows loads it, before our first line of code, so there is no log.
- **"Installed successfully":** the script had no lowest Windows, and Inno Setup then accepts Windows 7 SP1. The host was
  started from `[Run]`, where Inno Setup ignores failures.

Ruled out: a wrong processor type, a damaged download (Inno Setup checks every file), missing FFmpeg files
(`avcodec-61.dll` and the others are there) and a missing Visual C++ runtime (it is included). A 32-bit build would not help:
Qt 6 and the host have none, and the lowest Windows would stay the same.

Not confirmed: the exact Windows version of the computer that failed (`winver` shows it), and which file 0xc0000005 comes
from on it. Nobody has tested on a real Windows 7.

## Which Windows works

| Windows | 4.4.0.2 and newer | Why |
|---|---|---|
| Windows 11, 64-bit | Yes | |
| Windows 10 22H2, 21H2, 64-bit | Yes | Microsoft's free updates for 22H2 ended in October 2025 |
| Windows 10 LTSC 2019 (1809), LTSC 2021, IoT Enterprise LTSC | Yes | Common on POS computers. IoT LTSC 2019 gets updates until January 2029, IoT LTSC 2021 until January 2032 |
| Windows Server 2019, 2022, 2025 | Yes | The automatic tests run on Server 2022 |
| Windows 11 on ARM | Not tested | Would run through Windows' x64 emulation |
| Windows 10 before 1809, LTSB 2015 and 2016 | No | Qt 6.8 needs 1809 |
| Windows 8, 8.1 | No | The host asks for 10.0 |
| Windows 7 SP1 | No | The same, and no security updates since January 2020 |
| Any 32-bit Windows | No | No 32-bit host and no 32-bit Qt 6 |

"Yes" means the parts support it. Only Windows Server 2022 is tested automatically.

### Windows 7 POS computers

Best: replace the computer or its Windows. A card-taking computer without security updates is a problem of its own (PCI DSS
asks for supported systems), and remote access makes it worse. Whether the hardware can run Windows 10 has to be checked per model.

A separate small client for Windows 7 is possible but is a product of its own: our host can't be rebuilt for it (Chromium
dropped Windows 7 in version 110), so it needs another remote-control engine, its own security review and its own test
computers. Not recommended for a few computers. Until then such a computer can't be supported with DialPOS Support.

## Updating from 4.4.0.1 or older

Run the new setup. No need to uninstall first.

1. Setup stops the app and the service and sets the old folder aside.
2. It installs to `C:\Program Files\DialPOS-Support`, points the existing service to the new host and starts it.
3. When the service runs, the old folder is removed. If not, the old folder and the old service come back.

A version in a folder of your own choice stays in that folder. There a failed update removes the new files, but can't put
overwritten ones back.

| | |
|---|---|
| Stays | Device ID, access codes and permissions, sign-in, server address, saved devices, history, "start with Windows" |
| Pinned to the taskbar | Unpin and pin again. Windows does not let setup change it |
| Windows Firewall | May ask once more, because the program has a new name |
| AI apps | The app corrects the path for Claude, Cursor, Windsurf and VS Code. In others, change it by hand to `C:\Program Files\DialPOS-Support\DialPOS-Support-MCP.exe` |
| Left over on Windows 7 | Remove 4.4.0.1 in the Control Panel. Newer versions can't be installed there |

### Names that stay on purpose

"QuickDesk" is still in the project in three kinds of places. Nothing else that a customer sees should say it.

**Required by licenses.** Never remove these:

- `LICENSE`, `THIRD_PARTY_LICENSES`, the licenses folder of the program, and Third-Party Licenses in the apps
- the copyright lines at the top of source files, and the credit in the README

**Needed so that installed devices keep working:**

| Name | What would break |
|---|---|
| Installer AppId, service key `QuickDeskHost` (shown as "DialPOS Support Host Service") | Updates would install a second copy |
| `%APPDATA%\QuickDesk`, and `%USERPROFILE%\.quickdesk` for the AI memory | Device ID, sign-in, permissions, saved devices |
| The fixed text in the encryption of saved passwords, and the names of pipes and shared memory | Saved passwords, the connection between app and host |
| `@quickdesk.local` and `chromoting_ftl_quickdesk_host` inside the connection | Connections between old and new versions |
| Android package `com.quickcoder.quickdesk_android` and its signing key | Updates of the tablets, and permission to update them |
| `quickdesk_…` keys in the browser's storage, `quickdesk://` addresses in the connector (accepted, no longer shown) | Sign-in in the browser, AI apps set up before |
| Environment variables `QUICKDESK_…`, `https://quickdesk.io/problems/…` in server errors | Existing settings and programs that read them |

**Technical, not shown:** folder and class names in the code, the repository, the names of the build steps, log lines of the
prebuilt remote programs, the program names inside the Mac app, and the developer notes in `docs/dev`.

## Tests

`.github/workflows/quickdesk-windows.yml` runs [test-install.ps1](../scripts/installer/test-install.ps1) on clean Windows
machines. A release waits for all of them.

| Part | What it proves |
|---|---|
| Refuse | On a Windows that is too old nothing gets installed |
| FailedNew | The host can't start: setup fails and leaves nothing behind |
| FailedUpdate | The host can't start: 4.4.0.1 is back, with its service running |
| New | Install, service, names, publisher, license notices, app start, the same version again, uninstall |
| Update | From the real 4.4.0.1 with the app open: one service, same settings and identity, shortcuts and AI apps work, uninstall |
| OldDriver | The virtual display of old versions is removed |
| LateInternet | The internet comes back later than the computer: the app goes online by itself, on a new and on a known computer |
| LateKey | The API key is saved after the app started: the computer goes online without a restart, a new and a known one |

By hand on a test computer before restaurants get it:

- [ ] Restart: the service runs without anyone signing in, and the computer is online in the app of the technician
- [ ] The device ID is the same as before the update
- [ ] Connect with the access code: picture, mouse, keyboard, clipboard, files, lock screen
- [ ] The POS software on the same computer starts, prints and takes a payment as before
- [ ] Android app connects to it
- [ ] Uninstall: the POS software still works

## Release

1. Merge. GitHub builds the installer and tests it. The SHA-256 is in the summary of the build.
2. Do the list above on a test computer.
3. Copy the installer to the download page (server notes). Compare the SHA-256 there. Keep the version before.
