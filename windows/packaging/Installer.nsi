Unicode True
RequestExecutionLevel user
ManifestDPIAware true
SetCompressor /SOLID zlib
!include "MUI2.nsh"
!include "x64.nsh"
!include "WinVer.nsh"

!define PRODUCT "DHCP 工具 (BMC)"
!define REGKEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\BmcDhcpTool.Windows"
Name "${PRODUCT}"
OutFile "${OUTPUT}"
InstallDir "$LOCALAPPDATA\Programs\BMC DHCP Tool"
ShowInstDetails nevershow
ShowUninstDetails nevershow
VIProductVersion "${VERSION}.0"
VIAddVersionKey /LANG=2052 "ProductName" "${PRODUCT}"
VIAddVersionKey /LANG=2052 "ProductVersion" "${VERSION}"
VIAddVersionKey /LANG=2052 "FileVersion" "${VERSION}.0"
VIAddVersionKey /LANG=2052 "FileDescription" "${PRODUCT} 安装程序"
VIAddVersionKey /LANG=2052 "LegalCopyright" "Copyright (c) 2026 DHCP 工具项目版权所有者"

!define MUI_ICON "..\assets\App.ico"
!define MUI_UNICON "..\assets\App.ico"
!define MUI_ABORTWARNING
!define MUI_WELCOMEPAGE_TITLE "安装 DHCP 工具"
!define MUI_WELCOMEPAGE_TEXT "此 Windows 移植版用于通过隔离的有线网络维护 BMC 管理口。请勿在办公网、生产网或已有 DHCP 服务的网络上分配地址。$\r$\n$\r$\n程序将安装到当前用户的应用目录。升级前请停止 DHCP 并退出应用。"
!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_LICENSE "${STAGE}\license-unicode.txt"
!define MUI_COMPONENTSPAGE_SMALLDESC
!insertmacro MUI_PAGE_COMPONENTS
!insertmacro MUI_PAGE_INSTFILES
!define MUI_FINISHPAGE_RUN "$INSTDIR\DHCPTool.exe"
!define MUI_FINISHPAGE_RUN_TEXT "运行 DHCP 工具"
!define MUI_FINISHPAGE_RUN_NOTCHECKED
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_UNPAGE_FINISH
!insertmacro MUI_LANGUAGE "SimpChinese"

Function .onInit
    ${IfNot} ${RunningX64}
    ${OrIfNot} ${AtLeastWin10}
        MessageBox MB_ICONSTOP|MB_OK "需要 Windows 10 或更高版本的 64 位系统。" /SD IDOK
        Abort
    ${EndIf}
    SetRegView 64
    SetShellVarContext current
    ReadRegDWORD $0 HKLM "SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full" "Release"
    ${If} $0 < 528040
        MessageBox MB_ICONSTOP|MB_OK "请先安装 .NET Framework 4.8 或更高版本。" /SD IDOK
        Abort
    ${EndIf}
    ReadRegStr $0 HKCU "${REGKEY}" "InstallLocation"
    ${If} $0 != ""
    ${AndIf} $0 != $INSTDIR
        MessageBox MB_ICONSTOP|MB_OK "请先卸载 $0 中的现有版本。" /SD IDOK
        Abort
    ${EndIf}
    ${If} ${FileExists} "$INSTDIR\portable.flag"
        MessageBox MB_ICONSTOP|MB_OK "不能覆盖绿色版。请先将绿色版移至单独目录。" /SD IDOK
        Abort
    ${EndIf}
    ${If} $0 == ""
        ${If} ${FileExists} "$INSTDIR\DHCPTool.exe"
        ${OrIf} ${FileExists} "$INSTDIR\LICENSE"
        ${OrIf} ${FileExists} "$INSTDIR\使用说明.txt"
        ${OrIf} ${FileExists} "$INSTDIR\Uninstall.exe"
            MessageBox MB_ICONSTOP|MB_OK "目标目录有同名文件。请先检查 $INSTDIR。" /SD IDOK
            Abort
        ${EndIf}
        ${If} ${FileExists} "$SMPROGRAMS\${PRODUCT}.lnk"
        ${OrIf} ${FileExists} "$DESKTOP\${PRODUCT}.lnk"
            MessageBox MB_ICONSTOP|MB_OK "桌面或开始菜单存在同名快捷方式，请先将其改名。" /SD IDOK
            Abort
        ${EndIf}
    ${EndIf}
FunctionEnd

Section "DHCP 工具" MainSection
    SectionIn RO
    SetOutPath "$INSTDIR"
    SetOverwrite on
    AllowSkipFiles off
    File "${STAGE}\app\DHCPTool.exe"
    File "${STAGE}\app\LICENSE"
    File "${STAGE}\app\使用说明.txt"
    WriteUninstaller "$INSTDIR\Uninstall.exe"
    CreateShortcut "$SMPROGRAMS\${PRODUCT}.lnk" "$INSTDIR\DHCPTool.exe"
    WriteRegStr HKCU "${REGKEY}" "DisplayName" "${PRODUCT}"
    WriteRegStr HKCU "${REGKEY}" "DisplayVersion" "${VERSION}"
    WriteRegStr HKCU "${REGKEY}" "DisplayIcon" "$INSTDIR\DHCPTool.exe"
    WriteRegStr HKCU "${REGKEY}" "InstallLocation" "$INSTDIR"
    WriteRegStr HKCU "${REGKEY}" "UninstallString" '"$INSTDIR\Uninstall.exe"'
    WriteRegStr HKCU "${REGKEY}" "QuietUninstallString" '"$INSTDIR\Uninstall.exe" /S'
    WriteRegDWORD HKCU "${REGKEY}" "EstimatedSize" ${SIZE_KB}
    WriteRegDWORD HKCU "${REGKEY}" "NoModify" 1
    WriteRegDWORD HKCU "${REGKEY}" "NoRepair" 1
SectionEnd

Section "创建桌面快捷方式" DesktopSection
    CreateShortcut "$DESKTOP\${PRODUCT}.lnk" "$INSTDIR\DHCPTool.exe"
    WriteRegDWORD HKCU "${REGKEY}" "DesktopShortcut" 1
SectionEnd

!insertmacro MUI_FUNCTION_DESCRIPTION_BEGIN
    !insertmacro MUI_DESCRIPTION_TEXT ${MainSection} "安装程序、使用说明和许可协议，添加开始菜单快捷方式。"
    !insertmacro MUI_DESCRIPTION_TEXT ${DesktopSection} "在当前用户的桌面上添加快捷方式。"
!insertmacro MUI_FUNCTION_DESCRIPTION_END

; The shell may briefly lock newly created shortcuts while caching the icon.
!macro RemoveShortcut shortcut
    StrCpy $1 0
    ${DoWhile} ${FileExists} "${shortcut}"
        ClearErrors
        Delete "${shortcut}"
        ${IfNot} ${Errors}
            ${ExitDo}
        ${EndIf}
        IntOp $1 $1 + 1
        ${If} $1 >= 10
            MessageBox MB_ICONSTOP|MB_OK "无法移除快捷方式 ${shortcut}。请关闭占用该文件的程序后重试。" /SD IDOK
            Abort
        ${EndIf}
        Sleep 200
    ${Loop}
!macroend

Section "Uninstall"
    SetRegView 64
    SetShellVarContext current
    ReadRegStr $0 HKCU "${REGKEY}" "InstallLocation"
    ${If} $0 != $INSTDIR
        MessageBox MB_ICONSTOP|MB_OK "未找到与此目录匹配的安装记录。" /SD IDOK
        Abort
    ${EndIf}
    ClearErrors
    Delete "$INSTDIR\DHCPTool.exe"
    ${If} ${Errors}
        MessageBox MB_ICONSTOP|MB_OK "无法删除程序文件。请退出 DHCP 工具后重试。" /SD IDOK
        Abort
    ${EndIf}
    Delete "$INSTDIR\LICENSE"
    Delete "$INSTDIR\使用说明.txt"
    !insertmacro RemoveShortcut "$SMPROGRAMS\${PRODUCT}.lnk"
    ReadRegDWORD $0 HKCU "${REGKEY}" "DesktopShortcut"
    ${If} $0 == 1
        !insertmacro RemoveShortcut "$DESKTOP\${PRODUCT}.lnk"
    ${EndIf}
    Delete "$INSTDIR\Uninstall.exe"
    DeleteRegKey HKCU "${REGKEY}"
    RMDir "$INSTDIR"
SectionEnd
