; Per-user Windows installer for HEXag (Hex fork with native Google Antigravity support).
; Installs the managed Hex layout plus the Antigravity sidecar bridge (`hex-bridge`)
; and the `hex-annotate` skill, and enables `hex-bridge` in ~/.gemini/config/config.json.
;
; Compile with scripts/build-hexag-installer.ps1:
;   ISCC.exe /DAppVersion=3.8.1-antigravity /DArch=x64 /DExecutable=<hex.exe>
;            /DConsole=<hex.com> /DOutputDir=<dir> packaging\windows\hexag.iss

#ifndef AppVersion
  #error Pass /DAppVersion=<version>
#endif
#ifndef Arch
  #error Pass /DArch=x64 or /DArch=arm64
#endif
#ifndef Executable
  #error Pass /DExecutable=<path to hex.exe>
#endif
#ifndef OutputDir
  #define OutputDir "."
#endif

#if Arch == "x64"
  #define AllowedArchitectures "x64os"
#elif Arch == "arm64"
  #define AllowedArchitectures "arm64"
#else
  #error Arch must be x64 or arm64
#endif

[Setup]
AppId={{6ED48C92-5177-41F4-B8D6-37B7B02CFDF4}
AppName=HEXag
AppVersion={#AppVersion}
AppVerName=HEXag {#AppVersion}
AppPublisher=HEXag (Hex Antigravity Fork)
AppPublisherURL=https://github.com/hvkucniy-creator/HEXag
AppSupportURL=https://github.com/hvkucniy-creator/HEXag/issues
AppUpdatesURL=https://github.com/hvkucniy-creator/HEXag/releases
PrivilegesRequired=lowest
ArchitecturesAllowed={#AllowedArchitectures}
ArchitecturesInstallIn64BitMode={#AllowedArchitectures}
DefaultDirName={userappdata}\hex
DisableDirPage=yes
UsePreviousAppDir=no
DisableProgramGroupPage=yes
DisableReadyPage=no
DisableWelcomePage=no
UninstallFilesDir={app}\uninstall
UninstallDisplayName=HEXag
UninstallDisplayIcon={app}\uninstall\hex.ico
SetupIconFile=..\..\resources\windows\hex.ico
WizardStyle=modern
Compression=lzma2/max
SolidCompression=yes
OutputDir={#OutputDir}
OutputBaseFilename=HEXagSetup-{#AppVersion}-windows-{#Arch}
CloseApplications=yes
RestartApplications=no
ChangesEnvironment=yes
MinVersion=10.0

[Files]
Source: "{#Executable}"; DestDir: "{app}\versions\{#AppVersion}"; DestName: "hex.exe"; Flags: ignoreversion
#ifdef Console
Source: "{#Console}"; DestDir: "{app}\versions\{#AppVersion}"; DestName: "hex.com"; Flags: ignoreversion
Source: "{#Console}"; DestDir: "{app}\bin"; DestName: "hex.com"; Flags: ignoreversion
#endif
Source: "..\..\THIRD_PARTY_NOTICES.md"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\..\README-ANTIGRAVITY.md"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\..\resources\windows\hex.ico"; DestDir: "{app}\uninstall"; Flags: ignoreversion
Source: "..\..\sidecar\hex-bridge\server.mjs"; DestDir: "{%USERPROFILE}\.gemini\config\sidecars\hex-bridge"; Flags: ignoreversion
Source: "..\..\sidecar\hex-bridge\sidecar.json"; DestDir: "{%USERPROFILE}\.gemini\config\sidecars\hex-bridge"; Flags: ignoreversion
Source: "..\..\skills\hex-annotate\SKILL.md"; DestDir: "{%USERPROFILE}\.gemini\config\skills\hex-annotate"; Flags: ignoreversion

[Icons]
Name: "{userprograms}\Hex"; Filename: "{app}\versions\{#AppVersion}\hex.exe"; Parameters: "app"; WorkingDir: "{%USERPROFILE|{app}}"; Comment: "HEXag (Hex + Google Antigravity)"

[Run]
Filename: "{app}\versions\{#AppVersion}\hex.exe"; Parameters: "app"; Description: "Launch HEXag"; Flags: postinstall nowait skipifsilent

[UninstallDelete]
Type: filesandordirs; Name: "{app}\versions\{#AppVersion}"
Type: filesandordirs; Name: "{app}\updates"
Type: filesandordirs; Name: "{app}\bin"
Type: files; Name: "{app}\current-version"
Type: files; Name: "{app}\current-version.partial"
Type: files; Name: "{app}\install.json"

[Code]
function InitializeSetup(): Boolean;
begin
  Result := True;
end;

procedure StopManagedHex();
var
  ResultCode: Integer;
  Versions, Bin: String;
begin
  Versions := ExpandConstant('{app}\versions\');
  StringChangeEx(Versions, '''', '''''', True);
  Bin := ExpandConstant('{app}\bin\');
  StringChangeEx(Bin, '''', '''''', True);
  Exec(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
    '-NoProfile -NonInteractive -WindowStyle Hidden -Command "Get-Process hex -ErrorAction SilentlyContinue | ' +
    'Where-Object { $_.Path -and ($_.Path.StartsWith(''' + Versions + ''', [StringComparison]::OrdinalIgnoreCase) -or ' +
    '$_.Path.StartsWith(''' + Bin + ''', [StringComparison]::OrdinalIgnoreCase)) } | ' +
    'Stop-Process -Force -ErrorAction SilentlyContinue; Start-Sleep -Milliseconds 500"',
    '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
end;

procedure EnableAntigravitySidecar();
var
  ResultCode: Integer;
begin
  Exec(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
    '-NoProfile -NonInteractive -WindowStyle Hidden -Command "' +
    '$dir = Join-Path $env:USERPROFILE ''.gemini\config''; ' +
    '$p = Join-Path $dir ''config.json''; ' +
    'New-Item -ItemType Directory -Force -Path $dir | Out-Null; ' +
    'if (Test-Path -LiteralPath $p) { $c = Get-Content -LiteralPath $p -Raw | ConvertFrom-Json } else { $c = [pscustomobject]@{} }; ' +
    'if (-not $c.PSObject.Properties[''sidecars'']) { $c | Add-Member -NotePropertyName ''sidecars'' -NotePropertyValue ([pscustomobject]@{}) }; ' +
    'if ($c.sidecars.PSObject.Properties[''hex-bridge'']) { $c.sidecars.''hex-bridge''.enabled = $true } ' +
    'else { $c.sidecars | Add-Member -NotePropertyName ''hex-bridge'' -NotePropertyValue ([pscustomobject]@{ enabled = $true }) }; ' +
    '$c | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $p -Encoding UTF8"',
    '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  StopManagedHex();
  Result := '';
end;

function MoveFileExW(lpExistingFileName, lpNewFileName: String; dwFlags: DWORD): BOOL;
  external 'MoveFileExW@kernel32.dll stdcall';
function CreateFileW(
  lpFileName: String;
  dwDesiredAccess, dwShareMode: DWORD;
  lpSecurityAttributes: Longint;
  dwCreationDisposition, dwFlagsAndAttributes: DWORD;
  hTemplateFile: THandle): THandle;
  external 'CreateFileW@kernel32.dll stdcall';
function FlushFileBuffers(hFile: THandle): BOOL;
  external 'FlushFileBuffers@kernel32.dll stdcall';
function CloseHandle(hObject: THandle): BOOL;
  external 'CloseHandle@kernel32.dll stdcall';

const
  HEX_MOVEFILE_REPLACE_EXISTING = $1;
  HEX_MOVEFILE_WRITE_THROUGH = $8;
  HEX_GENERIC_WRITE = $40000000;
  HEX_FILE_SHARE_READ = $1;
  HEX_FILE_SHARE_WRITE = $2;
  HEX_OPEN_EXISTING = 3;
  HEX_FILE_ATTRIBUTE_NORMAL = $80;
  HEX_INVALID_HANDLE_VALUE = -1;

procedure FlushBinary(Path: String);
var
  Handle: THandle;
begin
  Handle := CreateFileW(Path, HEX_GENERIC_WRITE, HEX_FILE_SHARE_READ or HEX_FILE_SHARE_WRITE,
    0, HEX_OPEN_EXISTING, HEX_FILE_ATTRIBUTE_NORMAL, 0);
  if Handle <> HEX_INVALID_HANDLE_VALUE then
  begin
    try
      FlushFileBuffers(Handle);
    finally
      CloseHandle(Handle);
    end;
  end;
end;

procedure ReplaceAtomically(Partial, Path: String);
begin
  if not MoveFileExW(Partial, Path, HEX_MOVEFILE_REPLACE_EXISTING or HEX_MOVEFILE_WRITE_THROUGH) then
  begin
    DeleteFile(Partial);
    RaiseException('Could not replace ' + Path);
  end;
end;

procedure WriteAtomically(Path, Contents: String);
var
  Partial: String;
begin
  Partial := Path + '.partial';
  DeleteFile(Partial);
  if not SaveStringToFile(Partial, Contents, False) then
    RaiseException('Could not write ' + Partial);
  ReplaceAtomically(Partial, Path);
end;

procedure WriteUtf8Atomically(Path, Contents: String);
var
  Partial: String;
  Lines: TArrayOfString;
begin
  Partial := Path + '.partial';
  DeleteFile(Partial);
  SetArrayLength(Lines, 1);
  Lines[0] := Contents;
  if not SaveStringsToUTF8FileWithoutBOM(Partial, Lines, False) then
    RaiseException('Could not write ' + Partial);
  ReplaceAtomically(Partial, Path);
end;

function NormalPath(Path: String): String;
begin
  Result := ';' + AnsiLowercase(Path) + ';';
  StringChangeEx(Result, '\;', ';', True);
end;

function PathHas(Path, Folder: String): Boolean;
begin
  Result := Pos(';' + AnsiLowercase(Folder) + ';', NormalPath(Path)) > 0;
end;

procedure AddBinToPath();
var
  Path, Bin: String;
begin
  Bin := ExpandConstant('{app}\bin');
  if not RegQueryStringValue(HKCU, 'Environment', 'Path', Path) then
    Path := '';
  if PathHas(Path, Bin) then
    exit;
  if (Path <> '') and (Copy(Path, Length(Path), 1) <> ';') then
    Path := Path + ';';
  RegWriteExpandStringValue(HKCU, 'Environment', 'Path', Path + Bin);
end;

procedure RemoveBinFromPath();
var
  Path, Bin, Entry, Kept: String;
  At: Integer;
begin
  Bin := ExpandConstant('{app}\bin');
  if not RegQueryStringValue(HKCU, 'Environment', 'Path', Path) then
    exit;
  if not PathHas(Path, Bin) then
    exit;
  Path := Path + ';';
  Kept := '';
  while Path <> '' do
  begin
    At := Pos(';', Path);
    Entry := Copy(Path, 1, At - 1);
    Delete(Path, 1, At);
    if (Entry <> '') and not PathHas(Entry, Bin) then
    begin
      if Kept <> '' then
        Kept := Kept + ';';
      Kept := Kept + Entry;
    end;
  end;
  RegWriteExpandStringValue(HKCU, 'Environment', 'Path', Kept);
end;

procedure FollowLaunchAtLogin();
var
  Command: String;
begin
  if RegQueryStringValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run', 'Hex', Command) and
     (Pos(LowerCase(ExpandConstant('{app}\versions\')), LowerCase(Command)) > 0) then
    RegWriteStringValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run', 'Hex',
      '"' + ExpandConstant('{app}\versions\{#AppVersion}\hex.exe') + '" app --hidden');
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  Root: String;
begin
  if CurStep = ssPostInstall then
  begin
    FlushBinary(ExpandConstant('{app}\versions\{#AppVersion}\hex.exe'));
#ifdef Console
    FlushBinary(ExpandConstant('{app}\versions\{#AppVersion}\hex.com'));
    FlushBinary(ExpandConstant('{app}\bin\hex.com'));
#endif
    WriteAtomically(ExpandConstant('{app}\current-version'), '{#AppVersion}' + #10);
    Root := ExpandConstant('{app}');
    StringChangeEx(Root, '\', '\\', True);
    WriteUtf8Atomically(ExpandConstant('{app}\install.json'),
      '{"app":"hex","artifact":"desktop","channel":"stable","method":"direct","root":"' + Root + '"}');
    FollowLaunchAtLogin();
#ifdef Console
    AddBinToPath();
#endif
    EnableAntigravitySidecar();
  end;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Command: String;
begin
  if CurUninstallStep = usUninstall then
  begin
    StopManagedHex();
    if RegQueryStringValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run', 'Hex', Command) and
       (Pos(LowerCase(ExpandConstant('{app}\versions\')), LowerCase(Command)) > 0) then
      RegDeleteValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run', 'Hex');
    RemoveBinFromPath();
  end;
end;
