[Setup]
AppId={{A5B2C3D4-E5F6-7890-ABCD-EF1234567890}
AppName=班级管理系统
AppVersion=5.3.10
AppVerName=班级管理系统 V5.3.10
AppPublisher=WXBDHDMZL
AppCopyright=© 2026 WXBDHDMZL｜AGPL-3.0-only
; 审计 P2-59：显式声明 64 位安装（{autopf} 解析为 Program Files 而不是 (x86)）
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
VersionInfoVersion=5.3.10.0
VersionInfoProductVersion=5.3.10
VersionInfoProductName=班级管理系统
VersionInfoDescription=班级管理系统 安装程序
DefaultDirName={autopf}\班级管理系统
DefaultGroupName=班级管理系统
AllowNoIcons=yes
OutputDir=output
OutputBaseFilename=班级管理系统_安装包_v5.3.10
Compression=lzma/ultra64
SolidCompression=yes
WizardStyle=modern
; 审计 S-P1-4 / P1-5：运行中的程序会拦截 WM_CLOSE（托盘常驻），安装前必须
; 让用户先关掉程序，否则会留下半套文件。原先这里写的是
; ClassManagementSystem.Local.SingleInstance —— 程序从不创建这个名字
; （真实单实例互斥体带用户 SID），所以判断从未生效。现在改为程序启动时
; 创建的稳定守卫互斥体（windows/runner/main.cpp 的 CreateSetupGuardMutex）。
AppMutex=Local\ClassManagementSystem.SetupGuard
CloseApplications=yes
RestartApplications=no
UninstallDisplayIcon={app}\班级管理系统.exe
SetupIconFile=..\assets\icons\tray.ico
DisableProgramGroupPage=yes
LicenseFile=LICENSE.txt

[Languages]
Name: "chinese"; MessagesFile: "ChineseSimplified.isl"

[Tasks]
; 审计 L-06（5.3.5）：桌面图标改为默认不选，避免安装器在公用桌面再放一个图标、
; 与用户已有的快捷方式重复（用户要求桌面只保留一个快捷方式）。
Name: "desktopicon"; Description: "创建桌面快捷方式(&D)"; GroupDescription: "附加图标"; Flags: unchecked

[Files]
; 审计 P2-60：Excludes 排除历史依赖残留的 flutter_acrylic_plugin.dll（若存在）
; Flutter 3.50.1 起 Windows 构建改用 Visual Studio 多配置生成器，安装前缀为
; build\windows\x64\runner\Release（旧版单配置构建树里是 runner\ 本身）。
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs; Excludes: "CMakeFiles\*,CMakeFiles,cmake_install.cmake,*.pdb,*占用中*,flutter_acrylic_plugin.dll,migrate_lrx2.exe"
; 许可协议也复制一份到安装目录，装完仍可随时查看
Source: "LICENSE.txt"; DestDir: "{app}"; Flags: ignoreversion
; P0-2：VC++ 运行库必须随包分发。缺少该文件时让 ISCC 直接编译失败，
; 绝不能生成“安装成功但双击无反应”的安装包（干净 Windows 没有 MSVCP140.dll）。
; 审计 K-U-01：dontcopy 让文件不在安装开始时自动释放，改由 PrepareToInstall
; 显式 ExtractTemporaryFile 释放后再检测/安装（PrepareToInstall 早于 [Files] 复制）。
Source: "VC_redist.x64.exe"; DestDir: "{tmp}"; Flags: ignoreversion dontcopy

[InstallDelete]
; 5.0.1 起不再随包分发旧数据迁移工具;覆盖升级时删除 5.0.0 及更早版本留下的副本。
Type: files; Name: "{app}\migrate_lrx2.exe"
; 旧版本开始菜单里的迁移入口也一并清理，避免指向已删除的工具。
Type: files; Name: "{group}\转换历史加密数据.lnk"

[Icons]
Name: "{group}\班级管理系统"; Filename: "{app}\班级管理系统.exe"
Name: "{group}\卸载班级管理系统"; Filename: "{uninstallexe}"
Name: "{autodesktop}\班级管理系统"; Filename: "{app}\班级管理系统.exe"; Tasks: desktopicon

[Run]
; 审计 P2-10：VC++ 运行库改为在 [Code] 的 PrepareToInstall 里安装并校验返回码。
; 原先放在这里用 runhidden 静默执行，失败（例如 1603 或用户取消）也继续装完，
; 结果是「安装成功但双击无反应」。
; 手动双击安装：走正常向导，装完由用户勾选是否启动。
; 程序内更新由更新助手在安装成功后主动重启程序，不依赖这里的静默启动项。
Filename: "{app}\班级管理系统.exe"; Description: "启动班级管理系统"; Flags: nowait postinstall skipifsilent runasoriginaluser

[Code]
// 审计 P2-10：VC++ 运行库必须先装好且确认成功，否则程序起不来。
// 放在 PrepareToInstall（文件复制之前）执行：失败就直接中止安装，
// 不会留下「装好了但打不开」的半成品。
function IsVCRuntimePresent(): Boolean;
var
  SystemDir: String;
begin
  // 审计 K-U-02：三件套缺一件都按"未安装"处理。只查 MSVCP140.dll 时，
  // 精简系统/旧版运行库会被误判为已安装，装完照样报"找不到 VCRUNTIME140_1.dll"。
  SystemDir := ExpandConstant('{sys}\');
  Result := FileExists(SystemDir + 'MSVCP140.dll') and
            FileExists(SystemDir + 'VCRUNTIME140.dll') and
            FileExists(SystemDir + 'VCRUNTIME140_1.dll');
end;

function EnsureVCRedist(): Boolean;
var
  ResultCode: Integer;
  RedistPath: String;
begin
  Result := True;
  if IsVCRuntimePresent() then
    Exit;
  // 审计 K-U-01：PrepareToInstall 阶段 [Files] 还没复制，必须先显式释放。
  ExtractTemporaryFile('VC_redist.x64.exe');
  RedistPath := ExpandConstant('{tmp}\VC_redist.x64.exe');
  if not FileExists(RedistPath) then
  begin
    MsgBox('安装包里缺少 VC++ 运行库组件，程序将无法启动。' + #13#10 +
           '请重新下载完整安装包。', mbError, MB_OK);
    Result := False;
    Exit;
  end;
  if not Exec(RedistPath, '/install /quiet /norestart', '', SW_HIDE,
              ewWaitUntilTerminated, ResultCode) then
  begin
    MsgBox('安装 VC++ 运行库失败（无法启动安装程序）。' + #13#10 +
           '请手动安装 Microsoft Visual C++ 2015-2022 运行库后重试。',
           mbError, MB_OK);
    Result := False;
    Exit;
  end;
  // 0=成功，1638=已装更新的版本，3010=成功但需重启，1641=已安排重启。
  if (ResultCode <> 0) and (ResultCode <> 1638) and (ResultCode <> 3010) and
     (ResultCode <> 1641) then
  begin
    MsgBox('安装 VC++ 运行库失败（返回码 ' + IntToStr(ResultCode) + '）。' + #13#10 +
           '请手动安装 Microsoft Visual C++ 2015-2022 运行库后重试。',
           mbError, MB_OK);
    Result := False;
    Exit;
  end;
  // 装完复查：返回码成功但文件仍缺失时同样中止，不留"装好打不开"的包。
  if not IsVCRuntimePresent() then
  begin
    MsgBox('VC++ 运行库安装完成后仍缺少文件，已中止安装。' + #13#10 +
           '请手动安装 Microsoft Visual C++ 2015-2022 运行库后重试。',
           mbError, MB_OK);
    Result := False;
  end;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  Result := '';
  if not EnsureVCRedist() then
    Result := '缺少 VC++ 运行库，已中止安装（详见提示框）。';
end;

procedure InitializeWizard;
begin
  // 静默安装不创建/不显示向导页，避免访问 WizardForm。
  if not WizardSilent then
  begin
    WizardForm.LicenseAcceptedRadio.Checked := False;
    WizardForm.LicenseNotAcceptedRadio.Checked := True;
  end;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  // 审计 F1-4：只删除程序自写的 Run 值，不在安装时创建空值。
  if CurUninstallStep = usPostUninstall then
  begin
    RegDeleteValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run',
      'ClassManagementSystem');
    // 审计 A-26：卸载只移除程序文件，班级数据与备份仍留在文档目录。必须
    // 明确告知，否则用户会以为数据随程序一起被删除;静默卸载不弹窗。
    if not UninstallSilent then
      MsgBox('程序文件已卸载，你的班级数据与备份仍保留在：' + #13#10 +
             ExpandConstant('{userdocs}\班级管理系统') + #13#10 + #13#10 +
             '如需彻底清理，请手动删除该文件夹（删除后无法恢复）。',
             mbInformation, MB_OK);
  end;
end;
