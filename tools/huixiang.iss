[Setup]
AppName=回响
AppVersion=1.0.0
AppPublisher=Huixiang
DefaultDirName={autopf}\Huixiang
DefaultGroupName=回响
OutputDir=.
OutputBaseFilename=huixiang-setup-v1.0.0
Compression=lzma2
SolidCompression=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible

[Files]
Source: "build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\回响"; Filename: "{app}\huixiang.exe"
Name: "{autodesktop}\回响"; Filename: "{app}\huixiang.exe"; Tasks: desktopicon

[Tasks]
Name: "desktopicon"; Description: "创建桌面快捷方式"; GroupDescription: "附加图标:"

[Run]
Filename: "{app}\huixiang.exe"; Description: "立即启动回响"; Flags: nowait postinstall skipifsilent
