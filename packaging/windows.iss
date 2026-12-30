; Test installer. Compile with ISCC /DAppVersion=... packaging\windows.iss
[Setup]
AppId=AMTManagerPreview
AppName=AMT Manager Preview
AppVersion={#AppVersion}
DefaultDirName={localappdata}\Programs\AMT Manager Preview
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir=..\build
OutputBaseFilename=amt-manager-preview
UninstallDisplayIcon={app}\amt_manager.exe
WizardStyle=modern
Compression=lzma2
SolidCompression=yes
CloseApplications=no

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{userprograms}\AMT Manager Preview"; Filename: "{app}\amt_manager.exe"
