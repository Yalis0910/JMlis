#ifndef MyAppVersion
  #define MyAppVersion "3.1.2"
#endif
#ifndef MySourceDir
  #define MySourceDir "..\..\build\windows\x64\runner\Release"
#endif
#ifndef MyOutputDir
  #define MyOutputDir "..\..\build\windows"
#endif

[Setup]
AppId={{D9C6A4E2-7B1F-4F2A-9D8C-6E3B2A1F8C4D}
AppName=JMlis
AppVersion={#MyAppVersion}
AppPublisher=Yalis0910
AppPublisherURL=https://github.com/Yalis0910/JMlis
AppSupportURL=https://github.com/Yalis0910/JMlis/issues
AppUpdatesURL=https://github.com/Yalis0910/JMlis/releases
DefaultDirName={autopf}\JMlis
UsePreviousAppDir=yes
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir={#MyOutputDir}
OutputBaseFilename=JMlis-v{#MyAppVersion}-windows-x64-setup
SetupIconFile=..\..\assets\icon\app_icon.ico
UninstallDisplayIcon={app}\jmlis.exe
Compression=lzma2/ultra64
SolidCompression=yes
WizardStyle=modern
CloseApplications=force
CloseApplicationsFilter=*.exe,*.dll
RestartApplications=no
ShowLanguageDialog=auto

[Languages]
Name: "chinesesimplified"; MessagesFile: "compiler:Default.isl,Languages\ChineseSimplified.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[CustomMessages]
chinesesimplified.LaunchOnStartup=开机自动启动 JMlis
english.LaunchOnStartup=Launch JMlis on Windows startup

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"
Name: "autostart"; Description: "{cm:LaunchOnStartup}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "{#MySourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\JMlis"; Filename: "{app}\jmlis.exe"
Name: "{autodesktop}\JMlis"; Filename: "{app}\jmlis.exe"; Tasks: desktopicon

[Registry]
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "JMlis"; ValueData: """{app}\jmlis.exe"""; Flags: uninsdeletevalue; Tasks: autostart

[Run]
Filename: "{app}\jmlis.exe"; Description: "{cm:LaunchProgram,JMlis}"; Flags: nowait postinstall skipifsilent
Filename: "{app}\jmlis.exe"; Flags: nowait skipifnotsilent; Check: ShouldLaunchAfterSilent

[Code]
const
  SYNCHRONIZE = $00100000;

function OpenProcess(dwDesiredAccess: LongWord; bInheritHandle: BOOL; dwProcessId: LongWord): THandle;
  external 'OpenProcess@kernel32.dll stdcall';
function WaitForSingleObject(hHandle: THandle; dwMilliseconds: LongWord): LongWord;
  external 'WaitForSingleObject@kernel32.dll stdcall';
function CloseHandle(hObject: THandle): BOOL;
  external 'CloseHandle@kernel32.dll stdcall';

function ShouldLaunchAfterSilent(): Boolean;
begin
  Result := ExpandConstant('{param:LAUNCHAFTER|0}') = '1';
end;

procedure ForceCloseRemainingJmlisProcesses();
var
  ResultCode: Integer;
begin
  // Ensure no lingering or multi-opened JMlis instances (including older versions
  // hidden in the system tray) hold file locks on jmlis.exe or bundled DLLs.
  // IMPORTANT: Do NOT pass /T (tree kill), as setup.exe may be a child of jmlis.exe.
  if Exec(ExpandConstant('{sys}\taskkill.exe'), '/F /IM jmlis.exe', '',
          SW_HIDE, ewWaitUntilTerminated, ResultCode) then
  begin
    if ResultCode = 0 then
    begin
      Sleep(400);
    end;
  end;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  WaitPid: LongWord;
  ProcHandle: THandle;
begin
  Result := '';
  WaitPid := StrToIntDef(ExpandConstant('{param:WAITPID|0}'), 0);
  if WaitPid > 0 then
  begin
    ProcHandle := OpenProcess(SYNCHRONIZE, False, WaitPid);
    if ProcHandle <> 0 then
    begin
      try
        // Wait up to 10s for the running JMlis process to exit and release file locks.
        WaitForSingleObject(ProcHandle, 10000);
      finally
        CloseHandle(ProcHandle);
      end;
    end;
  end;
  ForceCloseRemainingJmlisProcesses();
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usUninstall then
  begin
    ForceCloseRemainingJmlisProcesses();
  end;
end;
