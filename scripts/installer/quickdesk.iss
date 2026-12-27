; DialPOS Support Inno Setup Script
; Version placeholders are replaced by package_qd_win.bat before compilation

#define MyAppName "DialPOS Support"
#define MyAppPublisher "KDNY"
#define MyAppURL "https://desk.dialpos.com"
#define MyAppExeName "DialPOS-Support.exe"
#define MyHostExeName "DialPOS-Support-Host.exe"
#define MyAppCopyright "Copyright (c) 2026 KDNY and its licensors. See Third-Party Licenses."

; These are set via /D command line options from package_qd_win.bat
#ifndef MyAppVersion
  #define MyAppVersion "1.0.0"
#endif
#ifndef MyPublishDir
  #define MyPublishDir "..\..\publish\Release"
#endif
#ifndef MyOutputDir
  #define MyOutputDir "..\..\publish"
#endif
#ifndef MyIconPath
  #define MyIconPath "..\..\QuickDesk\res\QuickDesk.ico"
#endif
; Qt 6.8 needs Windows 10 1809. The host is built for Windows 10, so older Windows refuses it with error 193.
#ifndef MyMinVersion
  #define MyMinVersion "10.0.17763"
#endif

[Setup]
; Never change the AppId: it is how an update finds the installed version.
AppId={{B7E3F2A1-8C4D-4E5F-9A6B-1D2E3F4A5B6C}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher={#MyAppPublisher}
AppPublisherURL={#MyAppURL}
AppSupportURL={#MyAppURL}
AppCopyright={#MyAppCopyright}
MinVersion={#MyMinVersion}
DefaultDirName={code:DefaultDir}
UsePreviousAppDir=no
DirExistsWarning=no
SetupLogging=yes
DefaultGroupName={#MyAppName}
UsePreviousGroup=no
DisableProgramGroupPage=no
OutputDir={#MyOutputDir}
OutputBaseFilename=DialPOS-Support-win-x64-setup
SetupIconFile={#MyIconPath}
; For signed releases. The first run writes the uninstaller to MyOutputDir and stops, the second one takes the signed file.
#ifdef MySignedUninstaller
SignedUninstaller=yes
#endif
UninstallDisplayIcon={app}\{#MyAppExeName}
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
VersionInfoVersion={#MyAppVersion}
ShowLanguageDialog=auto
CloseApplications=force
CloseApplicationsFilter=*.exe

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
Name: "chinesesimplified"; MessagesFile: "ChineseSimplified.isl"

[Messages]
; Shown on Windows 7, 8, 32-bit Windows and a Windows 10 that is too old.
english.WindowsVersionNotSupported=DialPOS Support needs 64-bit Windows 10 (version 1809 or newer) or Windows 11.%n%nThis computer has an older or 32-bit Windows, so nothing was installed.
chinesesimplified.WindowsVersionNotSupported=DialPOS Support 需要 64 位 Windows 10（1809 或更高版本）或 Windows 11。%n%n此计算机的 Windows 版本过旧或为 32 位，因此未安装任何内容。
english.WelcomeLabel2=This will install [name/ver] on your computer.%n%nPlease read the following important information before continuing.
chinesesimplified.WelcomeLabel2=即将在您的计算机上安装 [name/ver]。%n%n请在继续之前阅读以下重要信息。

[CustomMessages]
english.CreateStartMenuShortcut=Create a Start Menu shortcut
chinesesimplified.CreateStartMenuShortcut=创建开始菜单快捷方式

[Code]
var
  DisclaimerPage: TOutputMsgMemoWizardPage;

function GetDisclaimerTitle: String;
begin
  if ActiveLanguage = 'chinesesimplified' then
    Result := '免责声明'
  else
    Result := 'Disclaimer';
end;

function GetDisclaimerDescription: String;
begin
  if ActiveLanguage = 'chinesesimplified' then
    Result := '请在继续之前仔细阅读以下免责声明。'
  else
    Result := 'Please read the following disclaimer carefully before proceeding.';
end;

function GetDisclaimerSubCaption: String;
begin
  if ActiveLanguage = 'chinesesimplified' then
    Result := '点击"下一步"即表示您已阅读并同意以下内容：'
  else
    Result := 'By clicking "Next", you acknowledge that you have read and agree to the following:';
end;

function GetDisclaimerBody: String;
begin
  if ActiveLanguage = 'chinesesimplified' then
    Result :=
      '免责声明'#13#10 +
      '========'#13#10#13#10 +
      '1. 本软件是一款远程桌面工具，仅供合法用途使用，'#13#10 +
      '   包括但不限于远程技术支持、远程办公和个人设备管理。'#13#10#13#10 +
      '2. 在发起远程连接之前，您必须获得设备所有者的明确授权。'#13#10 +
      '   未经授权访问计算机系统可能违反相关法律法规。'#13#10#13#10 +
      '3. 开发者不对本软件的任何滥用行为承担任何责任，'#13#10 +
      '   包括但不限于未经授权的访问、数据窃取、隐私侵犯'#13#10 +
      '   或使用本软件进行的任何违法活动。'#13#10#13#10 +
      '4. 您同意在使用本软件时遵守所有适用的地方、国家'#13#10 +
      '   和国际法律法规。'#13#10#13#10 +
      '5. 本软件按"原样"提供，不提供任何明示或暗示的保证。'#13#10 +
      '   使用风险由您自行承担。'#13#10#13#10 +
      '6. 继续安装即表示您已阅读、理解并同意本免责声明。'
  else
    Result :=
      'DISCLAIMER'#13#10 +
      '=========='#13#10#13#10 +
      '1. This software is a remote desktop tool designed for lawful purposes only, '#13#10 +
      '   including but not limited to remote technical support, remote work, and '#13#10 +
      '   personal device management.'#13#10#13#10 +
      '2. You must obtain explicit authorization from the owner of any device before '#13#10 +
      '   initiating a remote connection. Unauthorized access to computer systems '#13#10 +
      '   may violate applicable laws and regulations.'#13#10#13#10 +
      '3. The developer assumes no responsibility or liability for any misuse of '#13#10 +
      '   this software, including but not limited to unauthorized access, data '#13#10 +
      '   theft, privacy violations, or any illegal activities conducted using '#13#10 +
      '   this software.'#13#10#13#10 +
      '4. You agree to comply with all applicable local, national, and international '#13#10 +
      '   laws and regulations when using this software.'#13#10#13#10 +
      '5. This software is provided "AS IS" without warranty of any kind, express '#13#10 +
      '   or implied. Use at your own risk.'#13#10#13#10 +
      '6. By proceeding with the installation, you acknowledge that you have read, '#13#10 +
      '   understood, and agreed to this disclaimer.';
end;

procedure InitializeWizard;
begin
  DisclaimerPage := CreateOutputMsgMemoPage(wpWelcome,
    GetDisclaimerTitle, GetDisclaimerDescription,
    GetDisclaimerSubCaption, GetDisclaimerBody);
end;

// ---------------------------------------------------------------------------
// The host service
// ---------------------------------------------------------------------------

const
  // Kept from the versions called QuickDesk: the host only knows this name, and an update must take over
  // the service that is there, not add a second one. People see the display name.
  ServiceName = 'QuickDeskHost';
  ServiceDisplayName = 'DialPOS Support Host Service';
  ServiceKey = 'SYSTEM\CurrentControlSet\Services\QuickDeskHost';
  UninstallKey = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{B7E3F2A1-8C4D-4E5F-9A6B-1D2E3F4A5B6C}_is1';

  SC_MANAGER_CONNECT = 1;
  SERVICE_QUERY_STATUS = 4;
  SERVICE_START = 16;
  SERVICE_STOPPED = 1;
  SERVICE_RUNNING = 4;
  ERROR_SERVICE_ALREADY_RUNNING = 1056;

type
  TSvcStatus = record
    ServiceType, CurrentState, ControlsAccepted, Win32ExitCode, ServiceExitCode, CheckPoint, WaitHint: DWORD;
  end;

function OpenSCManager(Machine, Database: String; Access: DWORD): THandle;
  external 'OpenSCManagerW@advapi32.dll stdcall';
function OpenService(Manager: THandle; Name: String; Access: DWORD): THandle;
  external 'OpenServiceW@advapi32.dll stdcall';
function QueryServiceStatus(Service: THandle; var Status: TSvcStatus): BOOL;
  external 'QueryServiceStatus@advapi32.dll stdcall';
function StartService(Service: THandle; ArgCount, Args: DWORD): BOOL;
  external 'StartServiceW@advapi32.dll stdcall';
function CloseServiceHandle(Handle: THandle): BOOL;
  external 'CloseServiceHandle@advapi32.dll stdcall';

var
  OldDir, BackupDir, NewDir, OldImagePath, OldDisplayName: String;
  Prepared, Moved, NewDirWasThere, LastFile, Finished: Boolean;

// 0 when the service is not installed.
function ServiceState: DWORD;
var
  Manager, Service: THandle;
  Status: TSvcStatus;
begin
  Result := 0;
  Manager := OpenSCManager('', 'ServicesActive', SC_MANAGER_CONNECT);
  if Manager = 0 then
    Exit;
  Service := OpenService(Manager, ServiceName, SERVICE_QUERY_STATUS);
  if Service <> 0 then begin
    if QueryServiceStatus(Service, Status) then
      Result := Status.CurrentState;
    CloseServiceHandle(Service);
  end;
  CloseServiceHandle(Manager);
end;

function RunHidden(Exe, Params: String): Integer;
begin
  if not Exec(Exe, Params, '', SW_HIDE, ewWaitUntilTerminated, Result) and (Result = 0) then
    Result := -1;
  Log(Format('%s %s: %d', [Exe, Params, Result]));
end;

// Points the service at a program. The arguments hold the folder with this computer's device identity.
procedure SetServiceProgram(ImagePath, DisplayName: String);
begin
  StringChangeEx(ImagePath, '"', '\"', True);
  RunHidden('sc.exe', Format('config %s start= auto binPath= "%s" DisplayName= "%s"', [
    ServiceName, ImagePath, DisplayName]));
end;

// Empty when the service runs and keeps running, otherwise what went wrong.
function StartHostService: String;
var
  Manager, Service: THandle;
  Started: Boolean;
  Code, I: Integer;
begin
  Result := '';
  Code := 0;
  Manager := OpenSCManager('', 'ServicesActive', SC_MANAGER_CONNECT);
  Service := OpenService(Manager, ServiceName, SERVICE_START);
  if Service = 0 then begin
    Result := 'The host service is not registered.';
    CloseServiceHandle(Manager);
    Exit;
  end;
  Started := StartService(Service, 0, 0);
  if not Started then
    Code := DLLGetLastError;
  CloseServiceHandle(Service);
  CloseServiceHandle(Manager);
  if not Started and (Code <> ERROR_SERVICE_ALREADY_RUNNING) then begin
    Result := Format('Windows could not start the host service: %s (error %d).', [SysErrorMessage(Code), Code]);
    Exit;
  end;
  for I := 1 to 60 do begin
    if ServiceState = SERVICE_RUNNING then
      Break;
    Sleep(500);
  end;
  Sleep(3000);
  if ServiceState <> SERVICE_RUNNING then
    Result := 'The host service started but stopped again.';
end;

// The service, the app and their helpers. Restart Manager can't do it: the service worker runs as SYSTEM,
// so it refuses and the files then stay in use.
function StopSupport: Boolean;
var
  I: Integer;
begin
  if ServiceState > SERVICE_STOPPED then begin
    RunHidden('sc.exe', 'stop ' + ServiceName);
    for I := 1 to 30 do begin
      if ServiceState = SERVICE_STOPPED then
        Break;
      Sleep(500);
    end;
  end;
  RunHidden('taskkill.exe', '/F /T /IM QuickDesk.exe /IM quickdesk_host.exe /IM quickdesk_client.exe' +
    ' /IM quickdesk-mcp.exe /IM quickdesk-skill-host.exe /IM DialPOS-Support.exe /IM DialPOS-Support-Host.exe' +
    ' /IM DialPOS-Support-Client.exe /IM DialPOS-Support-MCP.exe /IM DialPOS-Support-Skill-Host.exe');
  Sleep(1000);
  Result := ServiceState <= SERVICE_STOPPED;
end;

// ---------------------------------------------------------------------------
// Moving from C:\Program Files\QuickDesk to C:\Program Files\DialPOS-Support
// ---------------------------------------------------------------------------

function IsSupportDir(Dir: String): Boolean;
begin
  Result := (CompareText(ExtractFileName(Dir), 'QuickDesk') = 0) or
            (CompareText(ExtractFileName(Dir), 'DialPOS-Support') = 0);
end;

function InstalledDir: String;
begin
  if not RegQueryStringValue(HKLM, UninstallKey, 'InstallLocation', Result) or not DirExists(Result) then
    Result := ExpandConstant('{autopf}\QuickDesk');
  Result := RemoveBackslashUnlessRoot(Result);
  if not DirExists(Result) then
    Result := '';
end;

function DefaultDir(Param: String): String;
begin
  Result := InstalledDir;
  if Result = '' then
    Result := ExpandConstant('{autopf}\DialPOS-Support')
  else if CompareText(ExtractFileName(Result), 'QuickDesk') = 0 then
    Result := ExtractFilePath(Result) + 'DialPOS-Support';
end;

// Nothing is deleted here. The old version is only set aside, so a failed update can put it back.
function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  I: Integer;
begin
  Result := '';
  NewDir := RemoveBackslashUnlessRoot(WizardDirValue);
  OldDir := InstalledDir;
  if (OldDir = '') and IsSupportDir(NewDir) and DirExists(NewDir) then
    OldDir := NewDir;
  if not Prepared then begin
    RegQueryStringValue(HKLM, ServiceKey, 'ImagePath', OldImagePath);
    RegQueryStringValue(HKLM, ServiceKey, 'DisplayName', OldDisplayName);
  end;
  Prepared := True;

  if not StopSupport then begin
    Result := 'The host service of DialPOS Support does not stop. Restart the computer, then run Setup again.';
    Exit;
  end;

  // Older versions installed a virtual display driver. Take its device out while its files are still there.
  if (OldDir <> '') and FileExists(OldDir + '\drivers\vdd\nefconw.exe') then
    RunHidden(OldDir + '\drivers\vdd\nefconw.exe',
      '--remove-device-node --hardware-id Root\QuickDesk\VDD --class-guid "{4D36E968-E325-11CE-BFC1-08002BE10318}"');

  if IsSupportDir(OldDir) then begin
    BackupDir := OldDir + '.old';
    DelTree(BackupDir, True, True, True);
    for I := 1 to 20 do begin
      Moved := RenameFile(OldDir, BackupDir);
      if Moved then
        Break;
      Sleep(500);
    end;
    if not Moved then begin
      Result := 'Files in ' + OldDir + ' are in use. Close the programs and windows that use this folder,' +
        ' then run Setup again. Nothing was changed.';
      Exit;
    end;
  end;
  NewDirWasThere := DirExists(NewDir);
end;

// Setup must not finish without a working host: Abort undoes the copied files, and DeinitializeSetup puts
// the old version back. Setup ignores an Abort in BeforeInstall, AfterInstall and CurStepChanged, but not one
// in a target folder. So this runs when Setup asks for the folder of the last file, see LicensesDir.
procedure InstallHostService;
var
  Host, Arguments, Problem: String;
  I: Integer;
begin
  WizardForm.StatusLabel.Caption := 'Starting DialPOS Support host service...';
  Host := ExpandConstant('{app}\{#MyHostExeName}');
  Problem := '';
  if OldImagePath <> '' then begin
    I := Pos('.exe"', Lowercase(OldImagePath));
    if I > 0 then
      Arguments := Copy(OldImagePath, I + 5, Length(OldImagePath));
  end;
  if (OldImagePath = '') or (Pos('--config-dir', Arguments) = 0) then
    Arguments := ExpandConstant(' --type=service --log-dir="{userappdata}\QuickDesk\logs"' +
      ' --config-dir="{userappdata}\QuickDesk"');

  if ServiceState = 0 then begin
    I := RunHidden(Host, ExpandConstant('--install-service --log-dir="{userappdata}\QuickDesk\logs"' +
      ' --config-dir="{userappdata}\QuickDesk"'));
    if ServiceState = 0 then
      Problem := Format('The host service could not be registered: %s (error %d).', [SysErrorMessage(I), I]);
  end;
  if Problem = '' then begin
    SetServiceProgram('"' + Host + '"' + Arguments, ServiceDisplayName);
    RunHidden('sc.exe', 'description ' + ServiceName + ' "DialPOS Support remote desktop host service"');
    Problem := StartHostService;
  end;
  if Problem <> '' then begin
    Log('Host service: ' + Problem);
    StopSupport;
    if Moved then
      Problem := Problem + #13#10#13#10 + 'Setup now puts back the version you had before.'
    else
      Problem := Problem + #13#10#13#10 + 'Setup now removes what it copied.';
    SuppressibleMsgBox('DialPOS Support was not installed.' + #13#10#13#10 + Problem + #13#10#13#10 +
      'Send this file to DialPOS Support:' + #13#10 + ExpandConstant('{log}'), mbCriticalError, MB_OK, IDOK);
    Abort;
  end;
end;

procedure LastFileIsNext;
begin
  LastFile := True;
end;

function LicensesDir(Param: String): String;
begin
  if LastFile then begin
    LastFile := False;
    InstallHostService;
  end;
  Result := ExpandConstant('{app}\licenses');
end;

// The tasks are off by default in an update, but a shortcut that is there has to open the new program.
function WantShortcut(Task, Shortcut: String): Boolean;
begin
  Result := WizardIsTaskSelected(Task) or FileExists(Shortcut);
end;

// "Start with Windows" is a shortcut in each user's Startup folder. Old ones point to a program that is gone.
procedure ReplaceStartupShortcuts(Uninstalling: Boolean);
var
  Found: TFindRec;
  Users, Startup: String;
begin
  Users := ExpandConstant('{sd}\Users\');
  if not FindFirst(Users + '*', Found) then
    Exit;
  try
    repeat
      Startup := Users + Found.Name + '\AppData\Roaming\Microsoft\Windows\Start Menu\Programs\Startup\';
      if Uninstalling then
        DeleteFile(Startup + 'DialPOS Support.lnk')
      else if FileExists(Startup + 'QuickDesk.lnk') then
        CreateShellLink(Startup + 'DialPOS Support.lnk', '', ExpandConstant('{app}\{#MyAppExeName}'), '',
          ExpandConstant('{app}'), '', 0, SW_SHOWNORMAL);
      DeleteFile(Startup + 'QuickDesk.lnk');
    until not FindNext(Found);
  finally
    FindClose(Found);
  end;
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssPostInstall then begin
    Finished := True;
    if Moved then
      DelTree(BackupDir, True, True, True);
    // Only still there when the old version was in a folder of the user's own choice, which is never moved.
    DeleteFile(ExpandConstant('{app}\QuickDesk.exe'));
    DeleteFile(ExpandConstant('{app}\quickdesk_host.exe'));
    DeleteFile(ExpandConstant('{app}\quickdesk_client.exe'));
    DeleteFile(ExpandConstant('{app}\quickdesk-mcp.exe'));
    DeleteFile(ExpandConstant('{app}\quickdesk-skill-host.exe'));
    DeleteFile(ExpandConstant('{app}\quickdesk_core.dll'));
    ReplaceStartupShortcuts(False);
    // Shortcuts of the versions that were still called QuickDesk.
    DeleteFile(ExpandConstant('{autodesktop}\QuickDesk.lnk'));
    DelTree(ExpandConstant('{autoprograms}\QuickDesk'), True, True, True);
  end;
end;

// Setup failed or was cancelled after it had stopped the old version: put everything back.
procedure DeinitializeSetup;
begin
  if Finished or not Prepared then
    Exit;
  Log('Not finished, putting back what was there before.');
  StopSupport;
  if (Moved or (OldDir = '')) and not NewDirWasThere and IsSupportDir(NewDir) then
    DelTree(NewDir, True, True, True);
  if Moved and not RenameFile(BackupDir, OldDir) then
    Log('Could not rename ' + BackupDir + ' to ' + OldDir);
  if OldImagePath <> '' then begin
    SetServiceProgram(OldImagePath, OldDisplayName);
    Log('Old host service: ' + StartHostService);
  end else if ServiceState <> 0 then
    RunHidden('sc.exe', 'delete ' + ServiceName);
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usUninstall then begin
    StopSupport;
    RunHidden('sc.exe', 'delete ' + ServiceName);
    ReplaceStartupShortcuts(True);
  end;
end;

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: checkedonce
Name: "startmenuicon"; Description: "{cm:CreateStartMenuShortcut}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: checkedonce

[Files]
Source: "{#MyPublishDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "..\..\LICENSE"; DestDir: "{app}\licenses"; Flags: ignoreversion
; Last on purpose: with every other file in place it starts the host service, and a failure there still undoes
; the installation.
Source: "..\..\THIRD_PARTY_LICENSES"; DestDir: "{code:LicensesDir}"; Flags: ignoreversion; BeforeInstall: LastFileIsNext

; File Manager opens both computers here. Kept on uninstall: it holds the user's files.
[Dirs]
Name: "{sd}\Downloads"; Flags: uninsneveruninstall

[UninstallDelete]
Type: files; Name: "{app}\*.log"

; Windows keeps the last three small crash reports of the app and the host in %LOCALAPPDATA%\CrashDumps.
[Registry]
Root: HKLM; Subkey: "SOFTWARE\Microsoft\Windows\Windows Error Reporting\LocalDumps\{#MyAppExeName}"; ValueType: dword; ValueName: "DumpType"; ValueData: "1"; Flags: uninsdeletekey
Root: HKLM; Subkey: "SOFTWARE\Microsoft\Windows\Windows Error Reporting\LocalDumps\{#MyAppExeName}"; ValueType: dword; ValueName: "DumpCount"; ValueData: "3"
Root: HKLM; Subkey: "SOFTWARE\Microsoft\Windows\Windows Error Reporting\LocalDumps\{#MyHostExeName}"; ValueType: dword; ValueName: "DumpType"; ValueData: "1"; Flags: uninsdeletekey
Root: HKLM; Subkey: "SOFTWARE\Microsoft\Windows\Windows Error Reporting\LocalDumps\{#MyHostExeName}"; ValueType: dword; ValueName: "DumpCount"; ValueData: "3"

[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Check: WantShortcut('startmenuicon', ExpandConstant('{group}\{#MyAppName}.lnk'))
Name: "{group}\Uninstall {#MyAppName}"; Filename: "{uninstallexe}"; Check: WantShortcut('startmenuicon', ExpandConstant('{group}\Uninstall {#MyAppName}.lnk'))
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Check: WantShortcut('desktopicon', ExpandConstant('{autodesktop}\{#MyAppName}.lnk'))

[Run]
; Launch the application.
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#StringChange(MyAppName, '&', '&&')}}"; Flags: nowait postinstall skipifsilent
