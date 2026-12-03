Unicode true
Name "OBDVektor Portable Prototype"
RequestExecutionLevel user
InstallDir "$LOCALAPPDATA\Programs\OBDVektor Portable Prototype"
OutFile "OBDVektor-Portable-1.0.0-Windows-Prototype-x64-Setup.exe"
SetCompressor /SOLID lzma
!include "LogicLib.nsh"
!include "x64.nsh"
!define WEBVIEW "Software\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}"
!define UNINSTALL "Software\Microsoft\Windows\CurrentVersion\Uninstall\OBDVektorPortable"
Page directory
Page instfiles
UninstPage uninstConfirm
UninstPage instfiles

Function .onInit
  ${IfNot} ${RunningX64}
    MessageBox MB_OK "This build requires 64-bit Windows."
    Abort
  ${EndIf}
  SetRegView 32
  ReadRegStr $0 HKLM "${WEBVIEW}" "pv"
  ${If} $0 == ""
  ${OrIf} $0 == "0.0.0.0"
    ReadRegStr $0 HKCU "${WEBVIEW}" "pv"
  ${EndIf}
  ${If} $0 == ""
  ${OrIf} $0 == "0.0.0.0"
    MessageBox MB_YESNO "The Microsoft Edge WebView2 Runtime is required. Open its download page?" IDNO done
    ExecShell "open" "https://developer.microsoft.com/microsoft-edge/webview2/"
    done:
    Abort
  ${EndIf}
FunctionEnd

Section
  SetOutPath "$INSTDIR"
  File /oname=OBDVektorPortable.exe "payload/obdium.exe"
  File "payload/WebView2Loader.dll"
  SetOutPath "$INSTDIR\data"
  File "payload/data/*.sqlite"
  File "payload/data/vpic.sqlite.xz"
  File "payload/data/requests.json"
  SetOutPath "$INSTDIR\data\Legal"
  File "payload/data/Legal/*"
  SetOutPath "$INSTDIR"
  WriteUninstaller "$INSTDIR\Uninstall.exe"
  CreateShortcut "$SMPROGRAMS\OBDVektor Portable Prototype.lnk" "$INSTDIR\OBDVektorPortable.exe"
  WriteRegStr HKCU "${UNINSTALL}" "DisplayName" "OBDVektor Portable Prototype"
  WriteRegStr HKCU "${UNINSTALL}" "DisplayVersion" "1.0.0"
  WriteRegStr HKCU "${UNINSTALL}" "UninstallString" '"$INSTDIR\Uninstall.exe"'
SectionEnd

Section "Uninstall"
  Delete "$SMPROGRAMS\OBDVektor Portable Prototype.lnk"
  Delete "$INSTDIR\OBDVektorPortable.exe"
  Delete "$INSTDIR\Uninstall.exe"
  Delete "$INSTDIR\WebView2Loader.dll"
  Delete "$INSTDIR\data\code-descriptions.sqlite"
  Delete "$INSTDIR\data\model-pids.sqlite"
  Delete "$INSTDIR\data\vpic.sqlite.xz"
  Delete "$INSTDIR\data\requests.json"
  Delete "$INSTDIR\data\Legal\GPL-3.0.txt"
  Delete "$INSTDIR\data\Legal\evalexpr-AGPL-3.0.txt"
  Delete "$INSTDIR\data\Legal\OBDex-CC0.txt"
  Delete "$INSTDIR\data\Legal\NOTICE.md"
  Delete "$INSTDIR\data\Legal\WebView2-SDK.txt"
  Delete "$INSTDIR\data\Legal\WebView2-NOTICE.txt"
  RMDir "$INSTDIR\data\Legal"
  RMDir "$INSTDIR\data"
  RMDir "$INSTDIR"
  DeleteRegKey HKCU "${UNINSTALL}"
SectionEnd
