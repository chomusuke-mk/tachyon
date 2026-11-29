#ifndef AppVer
  #define AppVer "1.0.0"
#endif

[Setup]
AppId={{2b5aac8c-6768-46ca-9515-e199683ec259}
AppName=Tachyon
AppVersion={#AppVer}
AppVerName=Tachyon {#AppVer}
AppPublisher=Chomusuke
AppPublisherURL=https://github.com/chomusuke-mk/tachyon
AppSupportURL=https://github.com/chomusuke-mk/tachyon/issues
AppUpdatesURL=https://github.com/chomusuke-mk/tachyon/releases
AppContact=7k9mc4urn@mozmail.com
AppComments=Ultra-fast, lightweight modern music player with continuous crossfade and advanced DSP audio effects.
AppCopyright=Copyright (c) 2026 Chomusuke
AppReadmeFile=README.md

DefaultDirName={localappdata}\Programs\Tachyon
DefaultGroupName=Tachyon
DisableProgramGroupPage=yes
DisableWelcomePage=yes
DisableDirPage=yes
DisableReadyPage=yes
DisableFinishedPage=yes
OutputDir=dist
OutputBaseFilename=tachyon-windows
SetupIconFile=windows\runner\resources\app_icon.ico
WizardStyle=modern
LicenseFile=LICENSE
InfoBeforeFile=third_party_licenses\THIRD_PARTY_LICENSES.txt
UninstallDisplayIcon={app}\tachyon.exe
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
DirExistsWarning=no
UsePreviousAppDir=yes
UsePreviousTasks=yes
Compression=lzma2/ultra64
SolidCompression=yes
RestartIfNeededByRun=no
CloseApplications=force
CloseApplicationsFilter=tachyon.exe
SetupLogging=yes
ChangesAssociations=yes
VersionInfoVersion={#AppVer}.0
VersionInfoCompany=Chomusuke
VersionInfoDescription=Tachyon Installer
VersionInfoProductName=Tachyon
VersionInfoProductVersion={#AppVer}
SetupMutex=SetupMutex{#SetupSetting("AppId")}

[Files]
Source: "build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\Tachyon"; Filename: "{app}\tachyon.exe"; IconFilename: "{app}\tachyon.exe"
Name: "{userdesktop}\Tachyon"; Filename: "{app}\tachyon.exe"; Tasks: desktopicon

[Tasks]
Name: "desktopicon"; Description: "Create desktop icon"; GroupDescription: "Additional shortcuts:"; Flags: checkedonce

[Registry]
Root: HKCU; Subkey: "Software\Classes\Applications\tachyon.exe"; ValueType: string; ValueName: "FriendlyAppName"; ValueData: "Tachyon"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\Applications\tachyon.exe\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: """{app}\tachyon.exe"",0"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\Applications\tachyon.exe\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\tachyon.exe"" ""%1"""; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\Applications\tachyon.exe\SupportedTypes"; ValueType: string; ValueName: ".mp3"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\Applications\tachyon.exe\SupportedTypes"; ValueType: string; ValueName: ".flac"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\Applications\tachyon.exe\SupportedTypes"; ValueType: string; ValueName: ".wav"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\Applications\tachyon.exe\SupportedTypes"; ValueType: string; ValueName: ".ogg"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\Applications\tachyon.exe\SupportedTypes"; ValueType: string; ValueName: ".oga"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\Applications\tachyon.exe\SupportedTypes"; ValueType: string; ValueName: ".opus"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\Applications\tachyon.exe\SupportedTypes"; ValueType: string; ValueName: ".m4a"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\Applications\tachyon.exe\SupportedTypes"; ValueType: string; ValueName: ".m4b"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\Applications\tachyon.exe\SupportedTypes"; ValueType: string; ValueName: ".aac"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\Applications\tachyon.exe\SupportedTypes"; ValueType: string; ValueName: ".aiff"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\Applications\tachyon.exe\SupportedTypes"; ValueType: string; ValueName: ".aif"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\Applications\tachyon.exe\SupportedTypes"; ValueType: string; ValueName: ".wv"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\Applications\tachyon.exe\SupportedTypes"; ValueType: string; ValueName: ".ape"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\Applications\tachyon.exe\SupportedTypes"; ValueType: string; ValueName: ".mka"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\Applications\tachyon.exe\SupportedTypes"; ValueType: string; ValueName: ".webm"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\Applications\tachyon.exe\SupportedTypes"; ValueType: string; ValueName: ".caf"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\Applications\tachyon.exe\SupportedTypes"; ValueType: string; ValueName: ".dsf"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\Applications\tachyon.exe\SupportedTypes"; ValueType: string; ValueName: ".mp2"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\Applications\tachyon.exe\SupportedTypes"; ValueType: string; ValueName: ".mp4"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\Applications\tachyon.exe\SupportedTypes"; ValueType: string; ValueName: ".wma"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\Applications\tachyon.exe\SupportedTypes"; ValueType: string; ValueName: ".m3u8"; ValueData: ""

Root: HKCU; Subkey: "Software\Classes\Tachyon.AudioFile"; ValueType: string; ValueName: ""; ValueData: "Tachyon Audio File"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\Tachyon.AudioFile\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: """{app}\tachyon.exe"",0"
Root: HKCU; Subkey: "Software\Classes\Tachyon.AudioFile\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\tachyon.exe"" ""%1"""

Root: HKCU; Subkey: "Software\Classes\.mp3\OpenWithProgids"; ValueType: string; ValueName: "Tachyon.AudioFile"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.flac\OpenWithProgids"; ValueType: string; ValueName: "Tachyon.AudioFile"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.wav\OpenWithProgids"; ValueType: string; ValueName: "Tachyon.AudioFile"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.ogg\OpenWithProgids"; ValueType: string; ValueName: "Tachyon.AudioFile"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.oga\OpenWithProgids"; ValueType: string; ValueName: "Tachyon.AudioFile"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.opus\OpenWithProgids"; ValueType: string; ValueName: "Tachyon.AudioFile"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.m4a\OpenWithProgids"; ValueType: string; ValueName: "Tachyon.AudioFile"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.m4b\OpenWithProgids"; ValueType: string; ValueName: "Tachyon.AudioFile"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.aac\OpenWithProgids"; ValueType: string; ValueName: "Tachyon.AudioFile"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.aiff\OpenWithProgids"; ValueType: string; ValueName: "Tachyon.AudioFile"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.aif\OpenWithProgids"; ValueType: string; ValueName: "Tachyon.AudioFile"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.wv\OpenWithProgids"; ValueType: string; ValueName: "Tachyon.AudioFile"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.ape\OpenWithProgids"; ValueType: string; ValueName: "Tachyon.AudioFile"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.mka\OpenWithProgids"; ValueType: string; ValueName: "Tachyon.AudioFile"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.webm\OpenWithProgids"; ValueType: string; ValueName: "Tachyon.AudioFile"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.caf\OpenWithProgids"; ValueType: string; ValueName: "Tachyon.AudioFile"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.dsf\OpenWithProgids"; ValueType: string; ValueName: "Tachyon.AudioFile"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.mp2\OpenWithProgids"; ValueType: string; ValueName: "Tachyon.AudioFile"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.mp4\OpenWithProgids"; ValueType: string; ValueName: "Tachyon.AudioFile"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.wma\OpenWithProgids"; ValueType: string; ValueName: "Tachyon.AudioFile"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.m3u8\OpenWithProgids"; ValueType: string; ValueName: "Tachyon.AudioFile"; ValueData: ""; Flags: uninsdeletevalue

Root: HKCU; Subkey: "Software\Chomusuke\Tachyon\Capabilities"; ValueType: string; ValueName: "ApplicationName"; ValueData: "Tachyon"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Chomusuke\Tachyon\Capabilities"; ValueType: string; ValueName: "ApplicationDescription"; ValueData: "Ultra-fast, lightweight modern music player with continuous crossfade and advanced DSP audio effects."
Root: HKCU; Subkey: "Software\Chomusuke\Tachyon\Capabilities\FileAssociations"; ValueType: string; ValueName: ".mp3"; ValueData: "Tachyon.AudioFile"
Root: HKCU; Subkey: "Software\Chomusuke\Tachyon\Capabilities\FileAssociations"; ValueType: string; ValueName: ".flac"; ValueData: "Tachyon.AudioFile"
Root: HKCU; Subkey: "Software\Chomusuke\Tachyon\Capabilities\FileAssociations"; ValueType: string; ValueName: ".wav"; ValueData: "Tachyon.AudioFile"
Root: HKCU; Subkey: "Software\Chomusuke\Tachyon\Capabilities\FileAssociations"; ValueType: string; ValueName: ".ogg"; ValueData: "Tachyon.AudioFile"
Root: HKCU; Subkey: "Software\Chomusuke\Tachyon\Capabilities\FileAssociations"; ValueType: string; ValueName: ".oga"; ValueData: "Tachyon.AudioFile"
Root: HKCU; Subkey: "Software\Chomusuke\Tachyon\Capabilities\FileAssociations"; ValueType: string; ValueName: ".opus"; ValueData: "Tachyon.AudioFile"
Root: HKCU; Subkey: "Software\Chomusuke\Tachyon\Capabilities\FileAssociations"; ValueType: string; ValueName: ".m4a"; ValueData: "Tachyon.AudioFile"
Root: HKCU; Subkey: "Software\Chomusuke\Tachyon\Capabilities\FileAssociations"; ValueType: string; ValueName: ".m4b"; ValueData: "Tachyon.AudioFile"
Root: HKCU; Subkey: "Software\Chomusuke\Tachyon\Capabilities\FileAssociations"; ValueType: string; ValueName: ".aac"; ValueData: "Tachyon.AudioFile"
Root: HKCU; Subkey: "Software\Chomusuke\Tachyon\Capabilities\FileAssociations"; ValueType: string; ValueName: ".aiff"; ValueData: "Tachyon.AudioFile"
Root: HKCU; Subkey: "Software\Chomusuke\Tachyon\Capabilities\FileAssociations"; ValueType: string; ValueName: ".aif"; ValueData: "Tachyon.AudioFile"
Root: HKCU; Subkey: "Software\Chomusuke\Tachyon\Capabilities\FileAssociations"; ValueType: string; ValueName: ".wv"; ValueData: "Tachyon.AudioFile"
Root: HKCU; Subkey: "Software\Chomusuke\Tachyon\Capabilities\FileAssociations"; ValueType: string; ValueName: ".ape"; ValueData: "Tachyon.AudioFile"
Root: HKCU; Subkey: "Software\Chomusuke\Tachyon\Capabilities\FileAssociations"; ValueType: string; ValueName: ".mka"; ValueData: "Tachyon.AudioFile"
Root: HKCU; Subkey: "Software\Chomusuke\Tachyon\Capabilities\FileAssociations"; ValueType: string; ValueName: ".webm"; ValueData: "Tachyon.AudioFile"
Root: HKCU; Subkey: "Software\Chomusuke\Tachyon\Capabilities\FileAssociations"; ValueType: string; ValueName: ".caf"; ValueData: "Tachyon.AudioFile"
Root: HKCU; Subkey: "Software\Chomusuke\Tachyon\Capabilities\FileAssociations"; ValueType: string; ValueName: ".dsf"; ValueData: "Tachyon.AudioFile"
Root: HKCU; Subkey: "Software\Chomusuke\Tachyon\Capabilities\FileAssociations"; ValueType: string; ValueName: ".mp2"; ValueData: "Tachyon.AudioFile"
Root: HKCU; Subkey: "Software\Chomusuke\Tachyon\Capabilities\FileAssociations"; ValueType: string; ValueName: ".mp4"; ValueData: "Tachyon.AudioFile"
Root: HKCU; Subkey: "Software\Chomusuke\Tachyon\Capabilities\FileAssociations"; ValueType: string; ValueName: ".wma"; ValueData: "Tachyon.AudioFile"
Root: HKCU; Subkey: "Software\Chomusuke\Tachyon\Capabilities\FileAssociations"; ValueType: string; ValueName: ".m3u8"; ValueData: "Tachyon.AudioFile"
Root: HKCU; Subkey: "Software\RegisteredApplications"; ValueType: string; ValueName: "Tachyon"; ValueData: "Software\Chomusuke\Tachyon\Capabilities"; Flags: uninsdeletevalue

[Run]
Filename: "{app}\tachyon.exe"; Description: "Launch Tachyon"; Flags: nowait postinstall skipifsilent