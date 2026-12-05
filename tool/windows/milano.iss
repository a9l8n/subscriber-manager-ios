#ifndef ReleaseDir
  #error ReleaseDir must point to the Flutter Windows x64 Release directory
#endif
#ifndef OutputDir
  #error OutputDir must point to the artifact directory
#endif
#ifndef RuntimeDir
  #error RuntimeDir must point to the verified redistributables
#endif

[Setup]
AppId={{9C1942F7-CA94-4981-A8A9-31243FF6F73F}
AppName=MILANO Smart Control
AppVersion=4.2.11.515
VersionInfoVersion=4.2.11.515
DefaultDirName={localappdata}\Programs\MILANO Smart Control
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.17763
OutputDir={#OutputDir}
OutputBaseFilename=MILANO-Smart-Control-Setup
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
UninstallDisplayIcon={app}\wakeel_app.exe
CloseApplications=yes

[Files]
Source: "{#ReleaseDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#RuntimeDir}\vc_redist.x64.exe"; Flags: dontcopy
Source: "{#RuntimeDir}\WebView2Setup.exe"; Flags: dontcopy

[Icons]
Name: "{autoprograms}\MILANO Smart Control"; Filename: "{app}\wakeel_app.exe"

[Code]
function VcRuntimePresent(): Boolean;
var
  Installed: Cardinal;
begin
  Result := RegQueryDWordValue(HKLM64, 'SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\x64', 'Installed', Installed)
    and (Installed = 1);
end;

function InstallVcRuntime(var NeedsRestart: Boolean): String;
var
  Code: Integer;
begin
  Result := '';
  if VcRuntimePresent() then
    exit;
  ExtractTemporaryFile('vc_redist.x64.exe');
  if not ShellExec('runas', ExpandConstant('{tmp}\vc_redist.x64.exe'),
      '/install /quiet /norestart', '', SW_HIDE, ewWaitUntilTerminated, Code) then
  begin
    Result := 'Microsoft Visual C++ x64 Runtime is required. Allow its installation and retry.';
    exit;
  end;
  if (Code = 3010) or (Code = 1641) then
  begin
    NeedsRestart := True;
    Result := 'Restart Windows to complete the Microsoft Visual C++ Runtime installation, then rerun Setup.';
    exit;
  end;
  if not VcRuntimePresent() then
    Result := Format('Microsoft Visual C++ x64 Runtime installation failed (exit %d).', [Code]);
end;

function WebView2Present(): Boolean;
var
  Version: String;
begin
  Result := (
    RegQueryStringValue(HKLM32, 'SOFTWARE\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}', 'pv', Version)
    or RegQueryStringValue(HKCU, 'SOFTWARE\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}', 'pv', Version)
  ) and (Version <> '') and (Version <> '0.0.0.0');
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Code: Integer;
begin
  Result := InstallVcRuntime(NeedsRestart);
  if (Result <> '') or WebView2Present() then
    exit;
  ExtractTemporaryFile('WebView2Setup.exe');
  if not Exec(ExpandConstant('{tmp}\WebView2Setup.exe'), '/silent /install',
      '', SW_HIDE, ewWaitUntilTerminated, Code) then
  begin
    Result := 'Could not start the Microsoft Edge WebView2 Runtime installer.';
    exit;
  end;
  if not WebView2Present() then
    Result := Format('WebView2 Runtime was not detected after installation (exit %d). Check internet and retry.', [Code]);
end;
