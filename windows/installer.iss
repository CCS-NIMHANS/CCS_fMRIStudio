; CCSfMRIStudio-Installer.iss
; Inno Setup script for CCS fMRI Studio — Windows x64 installer.
;
; Usage (from the repository root):
;   iscc /DAppVersion="0.5.2" /F"CCSfMRIStudio-Installer" windows\installer.iss
;
; The installer packages the Flutter Windows build output together with
; ccs_fmri_core.dll and bench_denoise.exe into a single self-contained installer.
; Output is placed in dist\CCSfMRIStudio-Installer.exe.

#define AppName      "CCS fMRI Studio"
#define AppExeName   "ccs_fmri_studio.exe"
#define AppPublisher "Centre for Consciousness Studies, NIMHANS"
#define AppURL       "https://github.com/CCS-NIMHANS/CCS_fMRIStudio"
#ifndef AppVersion
  #define AppVersion "0.5.2"
#endif
#define BuildDir     "..\build\windows\x64\runner\Release"
#define OutputDir    "..\dist"

[Setup]
AppId={{7E4C9A12-5B8D-4F31-9E2A-8C1F4D6B2A91}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher={#AppPublisher}
AppPublisherURL={#AppURL}
AppSupportURL={#AppURL}
AppUpdatesURL={#AppURL}
DefaultDirName={autopf}\CCSfMRIStudio
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
; Output installer binary.
OutputDir={#OutputDir}
OutputBaseFilename=CCSfMRIStudio-Installer
Compression=lzma2/ultra64
SolidCompression=yes
ArchitecturesInstallIn64BitMode=x64compatible
ArchitecturesAllowed=x64compatible
WizardStyle=modern
; Require Windows 10 1903 or later (Flutter minimum).
MinVersion=10.0.18362

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
; Flutter Windows build output (all files in the Release folder).
Source: "{#BuildDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\{#AppName}";    Filename: "{app}\{#AppExeName}"
Name: "{group}\Uninstall";     Filename: "{uninstallexe}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#AppExeName}"; Description: "{cm:LaunchProgram,{#StringChange(AppName, '&', '&&')}}"; Flags: nowait postinstall skipifsilent

[UninstallDelete]
Type: filesandordirs; Name: "{app}"
