; Jabake VPN for Windows installer
Unicode true
ManifestDPIAware true
SetCompressor /SOLID lzma
RequestExecutionLevel admin

!define APPNAME "Jabake VPN"
!define VERSION "1.0.0"
!define UNINSTKEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\JabakeVPN"

!include "MUI2.nsh"
!include "x64.nsh"
!include "WinVer.nsh"
!include "LogicLib.nsh"

Name "${APPNAME}"
OutFile "out\Jabake VPN Setup.exe"
InstallDir "$PROGRAMFILES64\Jabake VPN"
BrandingText "${APPNAME} ${VERSION}"

VIProductVersion "1.0.0.0"
VIAddVersionKey "ProductName" "${APPNAME}"
VIAddVersionKey "FileDescription" "${APPNAME} Setup"
VIAddVersionKey "FileVersion" "${VERSION}"
VIAddVersionKey "ProductVersion" "${VERSION}"
VIAddVersionKey "CompanyName" "${APPNAME}"
VIAddVersionKey "LegalCopyright" "${APPNAME}"

!define MUI_ICON "res\app.ico"
!define MUI_UNICON "res\app.ico"
!define MUI_WELCOMEFINISHPAGE_BITMAP "res\welcome.bmp"
!define MUI_UNWELCOMEFINISHPAGE_BITMAP "res\welcome.bmp"
!define MUI_HEADERIMAGE
!define MUI_HEADERIMAGE_RIGHT
!define MUI_HEADERIMAGE_BITMAP "res\header.bmp"
!define MUI_ABORTWARNING

!define MUI_WELCOMEPAGE_TITLE "Install Jabake VPN"
!define MUI_WELCOMEPAGE_TEXT "Jabake VPN connects this PC to your own private server with an encrypted connection that looks like ordinary web traffic.$\r$\n$\r$\nHave your personal key ready (it starts with vless://). You get it from the person who runs your server.$\r$\n$\r$\nClick Install to continue."
!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_INSTFILES
!define MUI_FINISHPAGE_TITLE "Jabake VPN is installed"
!define MUI_FINISHPAGE_TEXT "Open Jabake VPN, paste your key, and click the power button.$\r$\n$\r$\nIt lives in the system tray by the clock."
!define MUI_FINISHPAGE_RUN
!define MUI_FINISHPAGE_RUN_TEXT "Open Jabake VPN now"
!define MUI_FINISHPAGE_RUN_FUNCTION OpenApp
!insertmacro MUI_PAGE_FINISH

!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES

!insertmacro MUI_LANGUAGE "English"

Function .onInit
  ${IfNot} ${RunningX64}
    MessageBox MB_ICONSTOP "Jabake VPN needs 64-bit Windows 10 or 11."
    Abort
  ${EndIf}
  ${IfNot} ${AtLeastWin10}
    MessageBox MB_ICONSTOP "Jabake VPN needs Windows 10 or 11."
    Abort
  ${EndIf}
  SetRegView 64
  ReadRegDWORD $0 HKLM "SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full" "Release"
  ${If} $0 < 394802
    MessageBox MB_ICONSTOP "Jabake VPN needs .NET Framework 4.6.2 or newer, which comes with Windows 10 and 11. Run Windows Update, then try again."
    Abort
  ${EndIf}
FunctionEnd

Function OpenApp
  Exec '"$INSTDIR\JabakeVPN.exe"'
FunctionEnd

Section "Install"
  SetRegView 64
  ; Close a running copy (its engines stop with it).
  nsExec::Exec 'taskkill /F /T /IM JabakeVPN.exe'
  Sleep 1500

  SetOutPath "$INSTDIR"
  File "stage\JabakeVPN.exe"
  File "stage\config-template.json"
  File "stage\config-template-single.json"
  File "stage\xray-client-template.json"
  File "stage\xray-client-template-single.json"
  File "stage\READ ME.txt"
  Delete "$INSTDIR\applied-build"
  Delete "$INSTDIR\applied-version"
  Delete "$INSTDIR\*.old"
  SetOutPath "$INSTDIR\engines"
  File "stage\engines\xray.exe"
  File "stage\engines\sing-box.exe"
  Delete "$INSTDIR\engines\*.old"
  SetOutPath "$INSTDIR\licenses"
  File "stage\licenses\xray-LICENSE.txt"
  File "stage\licenses\sing-box-LICENSE.txt"
  File "stage\licenses\wintun-LICENSE.txt"
  SetOutPath "$INSTDIR"

  WriteUninstaller "$INSTDIR\Uninstall Jabake VPN.exe"

  SetShellVarContext all
  CreateShortcut "$SMPROGRAMS\Jabake VPN.lnk" "$INSTDIR\JabakeVPN.exe" "" "$INSTDIR\JabakeVPN.exe" 0
  CreateShortcut "$DESKTOP\Jabake VPN.lnk" "$INSTDIR\JabakeVPN.exe" "" "$INSTDIR\JabakeVPN.exe" 0

  ; Lets Jabake VPN open with admin rights without a permission prompt every time.
  nsExec::ExecToLog '"$INSTDIR\JabakeVPN.exe" --register-task'

  WriteRegStr HKLM "${UNINSTKEY}" "DisplayName" "${APPNAME}"
  WriteRegStr HKLM "${UNINSTKEY}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKLM "${UNINSTKEY}" "Publisher" "${APPNAME}"
  WriteRegStr HKLM "${UNINSTKEY}" "DisplayIcon" "$INSTDIR\JabakeVPN.exe"
  WriteRegStr HKLM "${UNINSTKEY}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKLM "${UNINSTKEY}" "UninstallString" '"$INSTDIR\Uninstall Jabake VPN.exe"'
  WriteRegStr HKLM "${UNINSTKEY}" "QuietUninstallString" '"$INSTDIR\Uninstall Jabake VPN.exe" /S'
  WriteRegDWORD HKLM "${UNINSTKEY}" "NoModify" 1
  WriteRegDWORD HKLM "${UNINSTKEY}" "NoRepair" 1
  WriteRegDWORD HKLM "${UNINSTKEY}" "EstimatedSize" 120000
SectionEnd

Function un.onInit
  SetRegView 64
FunctionEnd

Section "Uninstall"
  SetRegView 64
  nsExec::Exec 'taskkill /F /T /IM JabakeVPN.exe'
  Sleep 1500
  nsExec::Exec 'schtasks /Delete /TN "Jabake VPN" /F'

  Delete "$INSTDIR\JabakeVPN.exe"
  Delete "$INSTDIR\config-template.json"
  Delete "$INSTDIR\config-template-single.json"
  Delete "$INSTDIR\xray-client-template.json"
  Delete "$INSTDIR\xray-client-template-single.json"
  Delete "$INSTDIR\READ ME.txt"
  Delete "$INSTDIR\applied-build"
  Delete "$INSTDIR\applied-version"
  Delete "$INSTDIR\*.old"
  Delete "$INSTDIR\engines\xray.exe"
  Delete "$INSTDIR\engines\sing-box.exe"
  Delete "$INSTDIR\engines\*.old"
  RMDir "$INSTDIR\engines"
  Delete "$INSTDIR\licenses\xray-LICENSE.txt"
  Delete "$INSTDIR\licenses\sing-box-LICENSE.txt"
  Delete "$INSTDIR\licenses\wintun-LICENSE.txt"
  RMDir "$INSTDIR\licenses"
  Delete "$INSTDIR\Uninstall Jabake VPN.exe"
  RMDir "$INSTDIR"

  SetShellVarContext all
  Delete "$SMPROGRAMS\Jabake VPN.lnk"
  Delete "$DESKTOP\Jabake VPN.lnk"
  DeleteRegKey HKLM "${UNINSTKEY}"

  ; Saved key, settings and logs for this Windows account.
  SetShellVarContext current
  RMDir /r "$APPDATA\Jabake VPN"
  RMDir /r "$LOCALAPPDATA\Jabake VPN"
SectionEnd
