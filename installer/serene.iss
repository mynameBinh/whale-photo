; Trình cài đặt SERENE cho Windows (Inno Setup 6).
; Build: iscc installer\serene.iss  (sau khi đã chạy flutter build windows --release)

#define AppName "Whale Photo"
#define AppVersion GetEnv("SERENE_VERSION")
#if AppVersion == ""
  #define AppVersion "0.1.0"
#endif

[Setup]
AppId={{6E3B1F2A-5C4D-4E8B-9A71-3C2E5B7D9F10}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher=Whale Photo
DefaultDirName={autopf}\Whale Photo
DefaultGroupName=Whale Photo
DisableProgramGroupPage=yes
OutputDir=..\build\installer
OutputBaseFilename=WhalePhoto-Setup
Compression=lzma2/ultra64
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
PrivilegesRequiredOverridesAllowed=dialog
UninstallDisplayIcon={app}\serene.exe
UninstallDisplayName=Whale Photo

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "Tạo biểu tượng ngoài màn hình (Create a desktop shortcut)"; GroupDescription: "Shortcut:"

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\Whale Photo"; Filename: "{app}\serene.exe"
Name: "{autodesktop}\Whale Photo"; Filename: "{app}\serene.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\serene.exe"; Description: "Mở Whale Photo"; Flags: nowait postinstall skipifsilent
