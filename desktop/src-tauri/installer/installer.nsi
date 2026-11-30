; babelscribe installer: Tauri's NSIS template (tauri-cli 2.12.6, crates/tauri-bundler/src/bundle/windows/nsis/
; installer.nsi, MIT or Apache-2.0, https://github.com/tauri-apps/tauri) with these changes, marked "babelscribe:":
;   - one click: a double-click installs at once for this user (no admin), showing only a progress page with the
;     logo, then starts the app. No welcome, licence, folder or finish page; the licences are in the install folder.
;   - the header picture sits on the right; no "Show details" button.
;   - the uninstaller also removes the folders it created (_internal, licenses).
;   - the progress page is one quiet near-black card: dark title bar, no buttons, no status line, no branding line,
;     a slim gold progress bar, and a shorter window (InstFilesShow below; only built-in NSIS commands and the
;     System plugin that ships with NSIS).
;   - when the install stops, the header says so and what to do, and a WebView2 failure also shows its reason in a box
;     (the page has no status line or buttons; the title bar's close button still closes it).
;   - a running babelscribe is closed only after the user says OK, and the install and uninstall also end its engine.
;   - uninstalling takes babelscribe out of the AI apps it was connected to (`babelscribe-engine connect remove --all`),
;     but not on an update or a reinstall (/UPDATE, /KEEPAPPS).
;   - nothing is changed while a program is using a file of the install (babelscribe-mcp.exe, which a connected AI app
;     keeps running): a Retry / Cancel box, or when silent the exit code 32. The old files are set aside until every new
;     one is written, and put back if that fails, so an install is never half one version and half another;
;   - QuietUninstallString, which winget runs: silent, and finished (with its exit code) when it returns.
; Silent installs (/S) start nothing unless /R is given, as before.
Unicode true
ManifestDPIAware true
; Add in `dpiAwareness` `PerMonitorV2` to manifest for Windows 10 1607+ (note this should not affect lower versions since they should be able to ignore this and pick up `dpiAware` `true` set by `ManifestDPIAware true`)
; Currently undocumented on NSIS's website but is in the Docs folder of source tree, see
; https://github.com/kichik/nsis/blob/5fc0b87b819a9eec006df4967d08e522ddd651c9/Docs/src/attributes.but#L286-L300
; https://github.com/tauri-apps/tauri/pull/10106
ManifestDPIAwareness PerMonitorV2

!if "{{compression}}" == "none"
  SetCompress off
!else
  ; Set the compression algorithm. We default to LZMA.
  SetCompressor /SOLID "{{compression}}"
!endif

; Keep above !include to stay ahead of any plugin command
; see https://github.com/tauri-apps/tauri/pull/15422#discussion_r3289239624
{{#if signed_plugins_path}}
!addplugindir "{{signed_plugins_path}}"
{{/if}}

!include MUI2.nsh
!include FileFunc.nsh
!include x64.nsh
!include WordFunc.nsh
!include "utils.nsh"
!include "FileAssociation.nsh"
!include "Win\COM.nsh"
!include "Win\Propkey.nsh"
!include "Win\RestartManager.nsh"
!include "StrFunc.nsh"
${StrCase}
${StrLoc}
${UnStrLoc} ; babelscribe

{{#if installer_hooks}}
!include "{{installer_hooks}}"
{{/if}}

!define WEBVIEW2APPGUID "{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}"

!define MANUFACTURER "{{manufacturer}}"
!define PRODUCTNAME "{{product_name}}"
!define VERSION "{{version}}"
!define VERSIONWITHBUILD "{{version_with_build}}"
!define HOMEPAGE "{{homepage}}"
!define INSTALLMODE "{{install_mode}}"
!define LICENSE "{{license}}"
!define INSTALLERICON "{{installer_icon}}"
!define SIDEBARIMAGE "{{sidebar_image}}"
!define HEADERIMAGE "{{header_image}}"
!define UNINSTALLERICON "{{uninstaller_icon}}"
!define UNINSTALLERHEADERIMAGE "{{uninstaller_header_image}}"
!define MAINBINARYNAME "{{main_binary_name}}"
!define MAINBINARYSRCPATH "{{main_binary_path}}"
!define BUNDLEID "{{bundle_id}}"
!define COPYRIGHT "{{copyright}}"
!define OUTFILE "{{out_file}}"
!define ARCH "{{arch}}"
!define ADDITIONALPLUGINSPATH "{{additional_plugins_path}}"
!define ALLOWDOWNGRADES "{{allow_downgrades}}"
!define DISPLAYLANGUAGESELECTOR "{{display_language_selector}}"
!define INSTALLWEBVIEW2MODE "{{install_webview2_mode}}"
!define WEBVIEW2INSTALLERARGS "{{webview2_installer_args}}"
!define WEBVIEW2BOOTSTRAPPERPATH "{{webview2_bootstrapper_path}}"
!define WEBVIEW2INSTALLERPATH "{{webview2_installer_path}}"
!define MINIMUMWEBVIEW2VERSION "{{minimum_webview2_version}}"
!define UNINSTKEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCTNAME}"
!define MANUKEY "Software\${MANUFACTURER}"
!define MANUPRODUCTKEY "${MANUKEY}\${PRODUCTNAME}"
!define UNINSTALLERSIGNCOMMAND "{{uninstaller_sign_cmd}}"
!define ESTIMATEDSIZE "{{estimated_size}}"
!define STARTMENUFOLDER "{{start_menu_folder}}"

Var PassiveMode
Var UpdateMode
Var KeepApps       ; babelscribe: set by the installer when it runs the old uninstaller for a reinstall
Var NoShortcutMode
Var WixMode
Var OldMainBinaryName

Name "${PRODUCTNAME}"
; babelscribe: a clean progress page
ShowInstDetails nevershow
; babelscribe: header in the colours of the app icon
!define MUI_BGCOLOR "0B0B0C"
!define MUI_TEXTCOLOR "ECE8E0"
ShowUninstDetails nevershow
; babelscribe: no branding line at the bottom (the copyright stays in the file properties)
BrandingText " "
Caption "${PRODUCTNAME}"
OutFile "${OUTFILE}"

; babelscribe: --- files in use, and an install that can be undone --------------------------------------------------
; A silent NSIS setup skips a file it cannot write and still reports success, which left a mix of two versions.
!define BS_IN_USE_EXIT 32                  ; Windows' "sharing violation"; the winget manifest calls it packageInUse
!define BS_ASIDE "$INSTDIR\_rollback"      ; the old files, until the new ones are all there
Var BSInUse                                ; a file found in use, or ""
Var BSFailed
Var BSRemoveNew                            ; undoing: also delete the files that have no old copy (they are new)
; 1: the folder is babelscribe's own (an update, or not there yet). It is set aside and put back as a whole, so that no
; file of the old version stays among the new ones. In a chosen folder that has another program's _internal or licenses,
; only the files this setup writes are touched.
Var BSOwnInternal
Var BSOwnLicenses

; every file this setup writes, as a path under $INSTDIR
!macro BS_EACH_FILE FN
  Push "${MAINBINARYNAME}.exe"
  Call ${FN}
  {{#each resources}}
    Push "{{this.[1]}}"
    Call ${FN}
  {{/each}}
  {{#each binaries}}
    Push "{{this}}"
    Call ${FN}
  {{/each}}
  Push "uninstall.exe"
  Call ${FN}
!macroend

!macro BS_IN_USE_FUNCTIONS UN
; Opens one file the way the copy would (to write, others may read). A running program and a loaded library fail with
; a sharing violation. "Access denied" is not "in use": a read-only file gets it, in use or not, so that mark is taken
; off (the file is about to be replaced or removed) and the file is opened again; permissions that forbid writing get it
; too, and are left to the copy or the removal, which report that for what it is.
Function ${UN}BSProbe
  Exch $R0
  Push $R1
  Push $R2
  ${If} $BSInUse == ""
  ${AndIf} "$INSTDIR\$R0" != $EXEPATH     ; an uninstaller running in place is not in its own way
  ${AndIf} ${FileExists} "$INSTDIR\$R0"
  ${AndIfNot} ${FileExists} "$INSTDIR\$R0\*.*"
    System::Call 'kernel32::GetFileAttributesW(w "$INSTDIR\$R0") i .R2'
    IntOp $R2 $R2 & 1        ; read-only
    ${If} $R2 = 1
      SetFileAttributes "$INSTDIR\$R0" NORMAL
    ${EndIf}
    System::Call 'kernel32::CreateFileW(w "$INSTDIR\$R0", i 0x40000000, i 1, p 0, i 3, i 0x80, p 0) p .R1 ?e'
    Pop $R2
    ${If} $R1 = -1
      ${If} $R2 = 32       ; sharing violation
      ${OrIf} $R2 = 33     ; lock violation
      ${OrIf} $R2 = 1224   ; mapped into a running program
        StrCpy $BSInUse $R0
      ${EndIf}
    ${Else}
      System::Call 'kernel32::CloseHandle(p R1)'
    ${EndIf}
  ${EndIf}
  Pop $R2
  Pop $R1
  Pop $R0
FunctionEnd

; Sets $BSInUse. Looks for up to 5 s: a process that was just ended can hold its files a moment longer.
Function ${UN}BSFindInUse
  Push $R3
  StrCpy $R3 0
  ${Do}
    StrCpy $BSInUse ""
    !insertmacro BS_EACH_FILE ${UN}BSProbe
    IntOp $R3 $R3 + 1
    ${If} $BSInUse == ""
    ${OrIf} $R3 >= 10
      ${ExitDo}
    ${EndIf}
    Sleep 500
  ${Loop}
  Pop $R3
FunctionEnd
!macroend
!insertmacro BS_IN_USE_FUNCTIONS ""
!insertmacro BS_IN_USE_FUNCTIONS "un."

; Goes on only when no file is in use. With someone there: ask until it is free or they give up. Silent: give up with the
; exit code that says why. GIVEUP is Abort in a section and Quit in a page. The program that has the file is never ended.
!macro BS_REQUIRE_FREE UN GIVEUP
  !define BSID ${__LINE__}
  bs_look_${BSID}:
  Call ${UN}BSFindInUse
  ${If} $BSInUse != ""
    MessageBox MB_RETRYCANCEL|MB_ICONEXCLAMATION "Another program is using ${PRODUCTNAME}, usually an AI app connected to it (Claude Desktop, Cursor, Codex and others).$\n$\nQuit those apps completely, then click Retry. Nothing has been changed.$\n$\nIn use: $BSInUse" /SD IDCANCEL IDRETRY bs_look_${BSID}
    SetErrorLevel ${BS_IN_USE_EXIT}
    ${GIVEUP}
  ${EndIf}
  !undef BSID
!macroend

; Is $R0 a file of a folder that is moved as a whole? Sets $R1 to 1 or 0.
Function BSInOwnFolder
  StrCpy $R1 $R0 9
  ${If} $R1 == "_internal"
  ${AndIf} $BSOwnInternal = 1
    StrCpy $R1 1
    Return
  ${EndIf}
  StrCpy $R1 $R0 8
  ${If} $R1 == "licenses"
  ${AndIf} $BSOwnLicenses = 1
    StrCpy $R1 1
    Return
  ${EndIf}
  StrCpy $R1 0
FunctionEnd

; stack: a folder of $INSTDIR to move out of the way as a whole
Function BSSetAsideFolder
  Exch $R0
  ${If} ${FileExists} "$INSTDIR\$R0\*.*"
    ClearErrors
    Rename "$INSTDIR\$R0" "${BS_ASIDE}\$R0"   ; fails while any file in it is in use
    ${If} ${Errors}
      StrCpy $BSFailed 1
    ${EndIf}
  ${EndIf}
  Pop $R0
FunctionEnd

Function BSPutBackFolder
  Exch $R0
  ${If} ${FileExists} "${BS_ASIDE}\$R0\*.*"
    RMDir /r "$INSTDIR\$R0"
    Rename "${BS_ASIDE}\$R0" "$INSTDIR\$R0"
  ${ElseIf} $BSRemoveNew = 1
    RMDir /r "$INSTDIR\$R0"                    ; it was not there before
  ${EndIf}
  Pop $R0
FunctionEnd

; moves one installed file out of the way (a folder in a file's place stays: the copy then fails and all is undone)
Function BSSetAside
  Exch $R0
  Push $R1
  Call BSInOwnFolder
  ${If} $R1 = 0
  ${AndIf} ${FileExists} "$INSTDIR\$R0"
  ${AndIfNot} ${FileExists} "$INSTDIR\$R0\*.*"
    ${GetParent} "${BS_ASIDE}\$R0" $R1
    CreateDirectory "$R1"
    ClearErrors
    Rename "$INSTDIR\$R0" "${BS_ASIDE}\$R0"
    ${If} ${Errors}
      StrCpy $BSFailed 1
    ${EndIf}
  ${EndIf}
  Pop $R1
  Pop $R0
FunctionEnd

Function BSPutBack
  Exch $R0
  Push $R1
  Call BSInOwnFolder
  ${If} $R1 = 0
    ${If} ${FileExists} "${BS_ASIDE}\$R0"
      Delete "$INSTDIR\$R0"
      Rename "${BS_ASIDE}\$R0" "$INSTDIR\$R0"
    ${ElseIf} $BSRemoveNew = 1
    ${AndIfNot} ${FileExists} "$INSTDIR\$R0\*.*"
      Delete "$INSTDIR\$R0"
    ${EndIf}
  ${EndIf}
  Pop $R1
  Pop $R0
FunctionEnd

; back to what was there before this setup started. Does nothing once the install has finished, or has been undone.
Function BSUndo
  ${If} ${FileExists} "${BS_ASIDE}\unfinished"
    ; after a setup that was stopped, the flags are not set: a folder found set aside was moved as a whole
    ${If} ${FileExists} "${BS_ASIDE}\_internal\*.*"
      StrCpy $BSOwnInternal 1
    ${EndIf}
    ${If} ${FileExists} "${BS_ASIDE}\licenses\*.*"
      StrCpy $BSOwnLicenses 1
    ${EndIf}
    ${If} $BSOwnInternal = 1
      Push "_internal"
      Call BSPutBackFolder
    ${EndIf}
    ${If} $BSOwnLicenses = 1
      Push "licenses"
      Call BSPutBackFolder
    ${EndIf}
    !insertmacro BS_EACH_FILE BSPutBack
    Delete "${BS_ASIDE}\unfinished"
    RMDir /r "${BS_ASIDE}"
  ${EndIf}
FunctionEnd

; the end of a setup that could not finish
Function BSGiveUp
  Call BSUndo
  SetOutPath "$TEMP"                      ; a current folder cannot be removed
  RMDir "$INSTDIR"                        ; only if it is empty: a first install that failed leaves nothing
FunctionEnd

Function .onInstFailed
  Call BSGiveUp
FunctionEnd

; a file could not be moved or written, and nothing holds it: permissions, a full disk, something in a file's place
!define BS_CANNOT_WRITE "${PRODUCTNAME} could not be installed: a file in this folder could not be written. Check that the disk is not full and that you may change the files there, then run the setup again.$\n$\nAn earlier version, if there was one, is as it was.$\n$\n$INSTDIR"

; We don't actually use this value as default install path,
; it's just for nsis to append the product name folder in the directory selector
; https://nsis.sourceforge.io/Reference/InstallDir
!define PLACEHOLDER_INSTALL_DIR "placeholder\${PRODUCTNAME}"
InstallDir "${PLACEHOLDER_INSTALL_DIR}"

VIProductVersion "${VERSIONWITHBUILD}"
VIAddVersionKey "ProductName" "${PRODUCTNAME}"
VIAddVersionKey "FileDescription" "${PRODUCTNAME}"
VIAddVersionKey "LegalCopyright" "${COPYRIGHT}"
VIAddVersionKey "FileVersion" "${VERSION}"
VIAddVersionKey "ProductVersion" "${VERSION}"

# additional plugins
!addplugindir "${ADDITIONALPLUGINSPATH}"

; Uninstaller signing command
!if "${UNINSTALLERSIGNCOMMAND}" != ""
  !uninstfinalize '${UNINSTALLERSIGNCOMMAND}'
!endif

; Handle install mode, `perUser`, `perMachine` or `both`
!if "${INSTALLMODE}" == "perMachine"
  RequestExecutionLevel admin
!endif

!if "${INSTALLMODE}" == "currentUser"
  RequestExecutionLevel user
!endif

!if "${INSTALLMODE}" == "both"
  !define MULTIUSER_MUI
  !define MULTIUSER_INSTALLMODE_INSTDIR "${PRODUCTNAME}"
  !define MULTIUSER_INSTALLMODE_COMMANDLINE
  !if "${ARCH}" == "x64"
    !define MULTIUSER_USE_PROGRAMFILES64
  !else if "${ARCH}" == "arm64"
    !define MULTIUSER_USE_PROGRAMFILES64
  !endif
  !define MULTIUSER_INSTALLMODE_DEFAULT_REGISTRY_KEY "${UNINSTKEY}"
  !define MULTIUSER_INSTALLMODE_DEFAULT_REGISTRY_VALUENAME "CurrentUser"
  !define MULTIUSER_INSTALLMODEPAGE_SHOWUSERNAME
  !define MULTIUSER_INSTALLMODE_FUNCTION RestorePreviousInstallLocation
  !define MULTIUSER_EXECUTIONLEVEL Highest
  !include MultiUser.nsh
!endif

; Installer icon
!if "${INSTALLERICON}" != ""
  !define MUI_ICON "${INSTALLERICON}"
!endif

; Installer sidebar image
!if "${SIDEBARIMAGE}" != ""
  !define MUI_WELCOMEFINISHPAGE_BITMAP "${SIDEBARIMAGE}"
!endif

; Enable header images for installer and uninstaller pages when either image is configured.
!if "${HEADERIMAGE}" != ""
  !define MUI_HEADERIMAGE
  !define MUI_HEADERIMAGE_RIGHT ; babelscribe
!else if "${UNINSTALLERHEADERIMAGE}" != ""
  !define MUI_HEADERIMAGE
!endif

; Installer header image
!if "${HEADERIMAGE}" != ""
  !define MUI_HEADERIMAGE_BITMAP "${HEADERIMAGE}"
!endif

; Uninstaller header image
!if "${UNINSTALLERHEADERIMAGE}" != ""
  !define MUI_HEADERIMAGE_UNBITMAP "${UNINSTALLERHEADERIMAGE}"
!endif

; Uninstaller icon
!if "${UNINSTALLERICON}" != ""
  !define MUI_UNICON "${UNINSTALLERICON}"
!endif

; Define registry key to store installer language
!define MUI_LANGDLL_REGISTRY_ROOT "HKCU"
!define MUI_LANGDLL_REGISTRY_KEY "${MANUPRODUCTKEY}"
!define MUI_LANGDLL_REGISTRY_VALUENAME "Installer Language"

; Installer pages, must be ordered as they appear
; 1. Welcome Page
!define MUI_PAGE_CUSTOMFUNCTION_PRE SkipIfPassive
!insertmacro MUI_PAGE_WELCOME

; 2. License Page (if defined)
!if "${LICENSE}" != ""
  !define MUI_PAGE_CUSTOMFUNCTION_PRE SkipIfPassive
  !insertmacro MUI_PAGE_LICENSE "${LICENSE}"
!endif

; 3. Install mode (if it is set to `both`)
!if "${INSTALLMODE}" == "both"
  !define MUI_PAGE_CUSTOMFUNCTION_PRE SkipIfPassive
  !insertmacro MULTIUSER_PAGE_INSTALLMODE
!endif

; 4. Custom page to ask user if he wants to reinstall/uninstall
;    only if a previous installation was detected
Var ReinstallPageCheck
Page custom PageReinstall PageLeaveReinstall

; Find a previous WiX installation and set $R6 to its uninstall registry key, or to "" if none.
;
; A WiX installer stores the installation info in registry
; using a UUID and so we have to loop through all keys under
; `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall`
; and check if `DisplayName` and `Publisher` keys match ${PRODUCTNAME} and ${MANUFACTURER}
;
; This has a potential issue that there maybe another installation that matches
; our ${PRODUCTNAME} and ${MANUFACTURER} but wasn't installed by our WiX installer,
; however, this should be fine since the user will have to confirm the uninstallation
; and they can chose to abort it if doesn't make sense.
Function FindWixInstall
  StrCpy $R6 ""
  StrCpy $0 0
  wix_loop:
    EnumRegKey $1 HKLM "SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall" $0
    StrCmp $1 "" wix_loop_done ; Exit loop if there is no more keys to loop on
    IntOp $0 $0 + 1
    ReadRegStr $R0 HKLM "SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$1" "DisplayName"
    ReadRegStr $R1 HKLM "SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$1" "Publisher"
    StrCmp "$R0$R1" "${PRODUCTNAME}${MANUFACTURER}" 0 wix_loop
    ReadRegStr $R0 HKLM "SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$1" "UninstallString"
    ${StrCase} $R1 $R0 "L"
    ${StrLoc} $R0 $R1 "msiexec" ">"
    StrCmp $R0 0 0 wix_loop_done
    StrCpy $R6 "SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$1"
  wix_loop_done:
FunctionEnd

Function PageReinstall
  ; Uninstall previous WiX installation if exists.
  Call FindWixInstall
  ${If} $R6 != ""
    StrCpy $WixMode 1
    Goto compare_version
  ${EndIf}

  ; Check if there is an existing installation, if not, abort the reinstall page
  ReadRegStr $R0 SHCTX "${UNINSTKEY}" ""
  ReadRegStr $R1 SHCTX "${UNINSTKEY}" "UninstallString"
  ${IfThen} "$R0$R1" == "" ${|} Abort ${|}

  ; Compare this installar version with the existing installation
  ; and modify the messages presented to the user accordingly
  compare_version:
  StrCpy $R4 "$(older)"
  ${If} $WixMode = 1
    ReadRegStr $R0 HKLM "$R6" "DisplayVersion"
  ${Else}
    ReadRegStr $R0 SHCTX "${UNINSTKEY}" "DisplayVersion"
  ${EndIf}
  ${IfThen} $R0 == "" ${|} StrCpy $R4 "$(unknown)" ${|}

  nsis_tauri_utils::SemverCompare "${VERSION}" $R0
  Pop $R0

  ; Read the install choice header through $R5 so a custom language file that only
  ; defines the misspelled `choowHowToInstall` still shows its own text
  ; TODO: remove the `choowHowToInstall` fallback in a future major version
  StrCpy $R5 "$(chooseHowToInstall)"
  ${IfThen} $R5 == "" ${|} StrCpy $R5 "$(choowHowToInstall)" ${|}

  ; Reinstalling the same version
  ${If} $R0 = 0
    StrCpy $R1 "$(alreadyInstalledLong)"
    StrCpy $R2 "$(addOrReinstall)"
    StrCpy $R3 "$(uninstallApp)"
    !insertmacro MUI_HEADER_TEXT "$(alreadyInstalled)" "$(chooseMaintenanceOption)"
  ; Upgrading
  ${ElseIf} $R0 = 1
    StrCpy $R1 "$(olderOrUnknownVersionInstalled)"
    StrCpy $R2 "$(uninstallBeforeInstalling)"
    StrCpy $R3 "$(dontUninstall)"
    !insertmacro MUI_HEADER_TEXT "$(alreadyInstalled)" "$R5"
  ; Downgrading
  ${ElseIf} $R0 = -1
    StrCpy $R1 "$(newerVersionInstalled)"
    StrCpy $R2 "$(uninstallBeforeInstalling)"
    !if "${ALLOWDOWNGRADES}" == "true"
      StrCpy $R3 "$(dontUninstall)"
    !else
      StrCpy $R3 "$(dontUninstallDowngrade)"
    !endif
    !insertmacro MUI_HEADER_TEXT "$(alreadyInstalled)" "$R5"
  ${Else}
    Abort
  ${EndIf}

  ; Skip showing the page if passive
  ;
  ; Note that we don't call this earlier at the beginning
  ; of this function because we need to populate some variables
  ; related to current installed version if detected and whether
  ; we are downgrading or not.
  ${If} $PassiveMode = 1
    Call PageLeaveReinstall
  ${Else}
    nsDialogs::Create 1018
    Pop $R4
    ${IfThen} $(^RTL) = 1 ${|} nsDialogs::SetRTL $(^RTL) ${|}

    ${NSD_CreateLabel} 0 0 100% 24u $R1
    Pop $R1

    ${NSD_CreateRadioButton} 30u 50u -30u 8u $R2
    Pop $R2
    ${NSD_OnClick} $R2 PageReinstallUpdateSelection

    ${NSD_CreateRadioButton} 30u 70u -30u 8u $R3
    Pop $R3
    ; Disable this radio button if downgrading and downgrades are disabled
    !if "${ALLOWDOWNGRADES}" == "false"
      ${IfThen} $R0 = -1 ${|} EnableWindow $R3 0 ${|}
    !endif
    ${NSD_OnClick} $R3 PageReinstallUpdateSelection

    ; Check the first radio button if this the first time
    ; we enter this page or if the second button wasn't
    ; selected the last time we were on this page
    ${If} $ReinstallPageCheck <> 2
      SendMessage $R2 ${BM_SETCHECK} ${BST_CHECKED} 0
    ${Else}
      SendMessage $R3 ${BM_SETCHECK} ${BST_CHECKED} 0
    ${EndIf}

    ${NSD_SetFocus} $R2
    nsDialogs::Show
  ${EndIf}
FunctionEnd
Function PageReinstallUpdateSelection
  ${NSD_GetState} $R2 $R1
  ${If} $R1 == ${BST_CHECKED}
    StrCpy $ReinstallPageCheck 1
  ${Else}
    StrCpy $ReinstallPageCheck 2
  ${EndIf}
FunctionEnd
Function PageLeaveReinstall
  ${NSD_GetState} $R2 $R1

  ; If migrating from Wix, always uninstall
  ${If} $WixMode = 1
    Goto reinst_uninstall
  ${EndIf}

  ; In update mode, always proceeds without uninstalling
  ${If} $UpdateMode = 1
    Goto reinst_done
  ${EndIf}

  ; $R0 holds whether same(0)/upgrading(1)/downgrading(-1) version
  ; $R1 holds the radio buttons state:
  ;   1 => first choice was selected
  ;   0 => second choice was selected
  ${If} $R0 = 0 ; Same version, proceed
    ${If} $R1 = 1              ; User chose to add/reinstall
      Goto reinst_done
    ${Else}                    ; User chose to uninstall
      Goto reinst_uninstall
    ${EndIf}
  ${ElseIf} $R0 = 1 ; Upgrading
    ${If} $R1 = 1              ; User chose to uninstall
      Goto reinst_uninstall
    ${Else}
      Goto reinst_done         ; User chose NOT to uninstall
    ${EndIf}
  ${ElseIf} $R0 = -1 ; Downgrading
    ${If} $R1 = 1              ; User chose to uninstall
      Goto reinst_uninstall
    ${Else}
      Goto reinst_done         ; User chose NOT to uninstall
    ${EndIf}
  ${EndIf}

  reinst_uninstall:
    ; babelscribe: nothing may be removed while a file is in use. The app and its engine are closed first, as below.
    ${If} $WixMode <> 1
      ${IfNot} ${Silent}
        StrCpy $PassiveMode 0
      ${EndIf}
      !insertmacro CheckIfAppIsRunning "$INSTDIR\${MAINBINARYNAME}.exe" "${PRODUCTNAME}"
      StrCpy $PassiveMode 1
      nsExec::Exec 'taskkill /F /T /IM babelscribe-engine.exe'
      Pop $0
      !insertmacro BS_REQUIRE_FREE "" Quit
    ${EndIf}

    HideWindow
    ClearErrors

    ${If} $WixMode = 1
      ReadRegStr $R1 HKLM "$R6" "UninstallString"
      ExecWait '$R1' $0
    ${Else}
      ReadRegStr $4 SHCTX "${MANUPRODUCTKEY}" ""
      ReadRegStr $R1 SHCTX "${UNINSTKEY}" "UninstallString"
      ${IfThen} $UpdateMode = 1 ${|} StrCpy $R1 "$R1 /UPDATE" ${|} ; append /UPDATE
      ; babelscribe: a reinstall keeps the program where it is, so the AI apps stay connected to it
      StrCpy $R1 "$R1 /KEEPAPPS"
      ${IfThen} $PassiveMode = 1 ${|} StrCpy $R1 "$R1 /P" ${|} ; append /P
      StrCpy $R1 "$R1 _?=$4" ; append uninstall directory
      ExecWait '$R1' $0
    ${EndIf}

    BringToFront

    ${IfThen} ${Errors} ${|} StrCpy $0 2 ${|} ; ExecWait failed, set fake exit code

    ${If} $0 <> 0
    ${OrIf} ${FileExists} "$INSTDIR\${MAINBINARYNAME}.exe"
      ; User cancelled wix uninstaller? return to select un/reinstall page
      ${If} $WixMode = 1
      ${AndIf} $0 = 1602
        Abort
      ${EndIf}

      ; User cancelled NSIS uninstaller? return to select un/reinstall page
      ${If} $0 = 1
        Abort
      ${EndIf}

      ; Other errors? show generic error message and return to select un/reinstall page
      MessageBox MB_ICONEXCLAMATION "$(unableToUninstall)"
      Abort
    ${EndIf}

    ; The NSIS uninstaller was run in place (`_?=`), so it cannot delete itself
    ; and the install directory, clean them up here once the uninstall succeeded
    ; https://nsis.sourceforge.io/Docs/Chapter3.html#:~:text=path%20contains%20spaces.-,3.2.3%20Examples,-installer.exe%20/NCRC
    ${If} $WixMode = 0
    ${AndIf} $4 != ""
      Delete "$4\uninstall.exe"
      RMDir "$4"
    ${EndIf}
  reinst_done:
FunctionEnd

; 5. Choose install directory page
!define MUI_PAGE_CUSTOMFUNCTION_PRE SkipIfPassive
!insertmacro MUI_PAGE_DIRECTORY

; 6. Start menu shortcut page
Var AppStartMenuFolder
!if "${STARTMENUFOLDER}" != ""
  !define MUI_PAGE_CUSTOMFUNCTION_PRE SkipIfPassive
  !define MUI_STARTMENUPAGE_DEFAULTFOLDER "${STARTMENUFOLDER}"
!else
  !define MUI_PAGE_CUSTOMFUNCTION_PRE Skip
!endif
!insertmacro MUI_PAGE_STARTMENU Application $AppStartMenuFolder

; 7. Installation page
; babelscribe: the only page a double-click shows
!define MUI_PAGE_HEADER_TEXT "Installing babelscribe..."
!define MUI_PAGE_HEADER_SUBTEXT "It opens by itself when it is ready."
!define MUI_INSTFILESPAGE_FINISHHEADER_TEXT "babelscribe is installed"
!define MUI_INSTFILESPAGE_FINISHHEADER_SUBTEXT "Starting it now."
; babelscribe: no status line or buttons on this page, so the header says what to do when it stops
!define MUI_INSTFILESPAGE_ABORTHEADER_TEXT "babelscribe was not installed"
!define MUI_INSTFILESPAGE_ABORTHEADER_SUBTEXT "Close babelscribe if it is open, then run the setup again."
!define MUI_PAGE_CUSTOMFUNCTION_SHOW InstFilesShow
!insertmacro MUI_PAGE_INSTFILES

; babelscribe: restyle the progress page. Control ids are those of NSIS's Modern UI dialogs (Contrib/UIs/modern*.rc):
; 1/2/3 Next/Cancel/Back (Cancel is disabled by NSIS while files are copied, so it is hidden too), 1028/1256 branding
; text, 1035/1036 separator lines, 1004 progress bar, 1006 status line, 1027 "Show details".
Function InstFilesShow
  System::Call 'dwmapi::DwmSetWindowAttribute(p $HWNDPARENT, i 20, *i 1, i 4)' ; dark title bar (Windows 10 20H1+)
  SetCtlColors $HWNDPARENT "ECE8E0" "0B0B0C"
  FindWindow $0 "#32770" "" $HWNDPARENT
  SetCtlColors $0 "ECE8E0" "0B0B0C"
  GetDlgItem $2 $HWNDPARENT 1
  ShowWindow $2 0
  GetDlgItem $2 $HWNDPARENT 2
  ShowWindow $2 0
  GetDlgItem $2 $HWNDPARENT 3
  ShowWindow $2 0
  GetDlgItem $2 $HWNDPARENT 1028
  ShowWindow $2 0
  GetDlgItem $2 $HWNDPARENT 1256
  ShowWindow $2 0
  GetDlgItem $2 $HWNDPARENT 1035
  ShowWindow $2 0
  GetDlgItem $2 $HWNDPARENT 1036
  ShowWindow $2 0
  GetDlgItem $2 $0 1006
  ShowWindow $2 0
  GetDlgItem $2 $0 1027
  ShowWindow $2 0

  ; the progress bar: unthemed, smooth, borderless, 4 px high, gold on a dark track
  System::Call 'user32::GetDpiForWindow(p $HWNDPARENT) i .r9'
  ${If} $9 = 0
    StrCpy $9 96
  ${EndIf}
  GetDlgItem $1 $0 1004
  System::Call 'uxtheme::SetWindowTheme(p r1, w " ", w " ")'
  System::Call 'user32::GetWindowLongW(p r1, i -16) i .r2'
  IntOp $2 $2 & 0xFF7FFFFF ; no WS_BORDER
  IntOp $2 $2 | 0x1        ; PBS_SMOOTH
  System::Call 'user32::SetWindowLongW(p r1, i -16, i r2)'
  System::Call '*(i 0, i 0, i 0, i 0) p .r3'
  System::Call 'user32::GetWindowRect(p r1, p r3)'
  System::Call 'user32::MapWindowPoints(p 0, p r0, p r3, i 2)'
  System::Call '*$3(i .r4, i .r5, i .r6, i .r7)'
  IntOp $6 $6 - $4         ; width
  IntOp $8 4 * $9
  IntOp $8 $8 / 96         ; 4 px at this DPI
  IntOp $7 24 * $9
  IntOp $7 $7 / 96
  IntOp $5 $5 + $7         ; a little below the header
  System::Call 'user32::SetWindowPos(p r1, p 0, i r4, i r5, i r6, i r8, i 0x34)' ; NOZORDER|NOACTIVATE|FRAMECHANGED
  SendMessage $1 0x0409 0 0x005DA7C9 ; PBM_SETBARCOLOR #C9A75D
  SendMessage $1 0x2001 0 0x00201E1E ; PBM_SETBKCOLOR #1E1E20

  ; a shorter window: cut the empty space under the bar (where the buttons were), keep it centred
  System::Call 'user32::GetWindowRect(p r1, p r3)'
  System::Call 'user32::MapWindowPoints(p 0, p $HWNDPARENT, p r3, i 2)'
  System::Call '*$3(i .R0, i .R0, i .R0, i .r7)' ; bottom of the bar in the window's client area
  System::Call 'user32::GetClientRect(p $HWNDPARENT, p r3)'
  System::Call '*$3(i .R0, i .R0, i .R0, i .r6)' ; client height
  IntOp $8 40 * $9
  IntOp $8 $8 / 96
  IntOp $7 $7 + $8         ; keep 40 px under the bar
  IntOp $6 $6 - $7         ; how much to cut
  ${If} $6 > 0
    System::Call 'user32::GetWindowRect(p $HWNDPARENT, p r3)'
    System::Call '*$3(i .r4, i .r5, i .r7, i .r8)'
    IntOp $7 $7 - $4         ; width
    IntOp $8 $8 - $5
    IntOp $8 $8 - $6         ; new height
    IntOp $2 $6 / 2
    IntOp $5 $5 + $2         ; stay centred
    System::Call 'user32::SetWindowPos(p $HWNDPARENT, p 0, i r4, i r5, i r7, i r8, i 0x14)' ; NOZORDER|NOACTIVATE
  ${EndIf}
  System::Free $3
FunctionEnd

; 8. Finish page
;
; Don't auto jump to finish page after installation page,
; because the installation page has useful info that can be used debug any issues with the installer.
!define MUI_FINISHPAGE_NOAUTOCLOSE
; Use show readme button in the finish page as a button create a desktop shortcut
!define MUI_FINISHPAGE_SHOWREADME
!define MUI_FINISHPAGE_SHOWREADME_TEXT "$(createDesktop)"
!define MUI_FINISHPAGE_SHOWREADME_FUNCTION CreateOrUpdateDesktopShortcut
; Show run app after installation.
!define MUI_FINISHPAGE_RUN
!define MUI_FINISHPAGE_RUN_FUNCTION RunMainBinary
!define MUI_PAGE_CUSTOMFUNCTION_PRE SkipIfPassive
!insertmacro MUI_PAGE_FINISH

Function RunMainBinary
  nsis_tauri_utils::RunAsUser "$INSTDIR\${MAINBINARYNAME}.exe" ""
FunctionEnd

; Uninstaller Pages
; 1. Confirm uninstall page
Var DeleteAppDataCheckbox
Var DeleteAppDataCheckboxState
!define /ifndef WS_EX_LAYOUTRTL         0x00400000
!define MUI_PAGE_CUSTOMFUNCTION_SHOW un.ConfirmShow
Function un.ConfirmShow ; Add add a `Delete app data` check box
  ; $1 inner dialog HWND
  ; $2 window DPI
  ; $3 style
  ; $4 x
  ; $5 y
  ; $6 width
  ; $7 height
  FindWindow $1 "#32770" "" $HWNDPARENT ; Find inner dialog
  System::Call "user32::GetDpiForWindow(p r1) i .r2"
  ${If} $(^RTL) = 1
    StrCpy $3 "${__NSD_CheckBox_EXSTYLE} | ${WS_EX_LAYOUTRTL}"
    IntOp $4 50 * $2
  ${Else}
    StrCpy $3 "${__NSD_CheckBox_EXSTYLE}"
    IntOp $4 0 * $2
  ${EndIf}
  IntOp $5 100 * $2
  IntOp $6 400 * $2
  IntOp $7 25 * $2
  IntOp $4 $4 / 96
  IntOp $5 $5 / 96
  IntOp $6 $6 / 96
  IntOp $7 $7 / 96
  System::Call 'user32::CreateWindowEx(i r3, w "${__NSD_CheckBox_CLASS}", w "$(deleteAppData)", i ${__NSD_CheckBox_STYLE}, i r4, i r5, i r6, i r7, p r1, i0, i0, i0) i .s'
  Pop $DeleteAppDataCheckbox
  SendMessage $HWNDPARENT ${WM_GETFONT} 0 0 $1
  SendMessage $DeleteAppDataCheckbox ${WM_SETFONT} $1 1
FunctionEnd
!define MUI_PAGE_CUSTOMFUNCTION_LEAVE un.ConfirmLeave
Function un.ConfirmLeave
  SendMessage $DeleteAppDataCheckbox ${BM_GETCHECK} 0 0 $DeleteAppDataCheckboxState
FunctionEnd
!define MUI_PAGE_CUSTOMFUNCTION_PRE un.SkipIfPassive
!insertmacro MUI_UNPAGE_CONFIRM

; 2. Uninstalling Page
!insertmacro MUI_UNPAGE_INSTFILES

;Languages
; PageReinstall reads the misspelled `choowHowToInstall` as a fallback, and makensis warns
; about a language string that is read but never set, so default it to an empty string for
; every language. This runs before the language files are included, so a custom language
; file that only defines the old spelling overrides the default and the fallback shows its
; text. `0` as the language id means the language inserted right above.
; TODO: remove the `choowHowToInstall` fallback in a future major version
{{#each languages}}
!insertmacro MUI_LANGUAGE "{{this}}"
LangString choowHowToInstall 0 ""
{{/each}}
!insertmacro MUI_RESERVEFILE_LANGDLL
{{#each language_files}}
  !include "{{this}}"
{{/each}}

Function .onInit
  ${GetOptions} $CMDLINE "/P" $PassiveMode
  ${IfNot} ${Errors}
    StrCpy $PassiveMode 1
  ${EndIf}
  ; babelscribe: one click. Passive mode skips every page but the progress page and closes it when done.
  StrCpy $PassiveMode 1

  ${GetOptions} $CMDLINE "/NS" $NoShortcutMode
  ${IfNot} ${Errors}
    StrCpy $NoShortcutMode 1
  ${EndIf}

  ${GetOptions} $CMDLINE "/UPDATE" $UpdateMode
  ${IfNot} ${Errors}
    StrCpy $UpdateMode 1
  ${EndIf}

  !if "${DISPLAYLANGUAGESELECTOR}" == "true"
    !insertmacro MUI_LANGDLL_DISPLAY
  !endif

  !insertmacro SetContext

  ${If} $INSTDIR == "${PLACEHOLDER_INSTALL_DIR}"
    ; Set default install location
    !if "${INSTALLMODE}" == "perMachine"
      ${If} ${RunningX64}
        !if "${ARCH}" == "x64"
          StrCpy $INSTDIR "$PROGRAMFILES64\${PRODUCTNAME}"
        !else if "${ARCH}" == "arm64"
          StrCpy $INSTDIR "$PROGRAMFILES64\${PRODUCTNAME}"
        !else
          StrCpy $INSTDIR "$PROGRAMFILES\${PRODUCTNAME}"
        !endif
      ${Else}
        StrCpy $INSTDIR "$PROGRAMFILES\${PRODUCTNAME}"
      ${EndIf}
    !else if "${INSTALLMODE}" == "currentUser"
      StrCpy $INSTDIR "$LOCALAPPDATA\${PRODUCTNAME}"
    !endif

    Call RestorePreviousInstallLocation
  ${EndIf}


  !if "${INSTALLMODE}" == "both"
    !insertmacro MULTIUSER_INIT
  !endif

  ; Abort downgrades if they are disabled, in the modes that skip the reinstall page choice:
  ; silent, passive and update
  !if "${ALLOWDOWNGRADES}" == "false"
  ${If} ${Silent}
  ${OrIf} $PassiveMode = 1
  ${OrIf} $UpdateMode = 1
    ; Compare with the same installation the reinstall page would: a WiX one first
    Call FindWixInstall
    ${If} $R6 != ""
      ReadRegStr $R0 HKLM "$R6" "DisplayVersion"
    ${Else}
      ReadRegStr $R0 SHCTX "${UNINSTKEY}" "DisplayVersion"
    ${EndIf}
    nsis_tauri_utils::SemverCompare "${VERSION}" $R0
    Pop $R0
    ; If downgrading
    ${If} $R0 = -1
      ${If} ${Silent}
        System::Call 'kernel32::AttachConsole(i -1)i.r0'
        ${If} $0 <> 0
          System::Call 'kernel32::GetStdHandle(i -11)i.r0'
          System::call 'kernel32::SetConsoleTextAttribute(i r0, i 0x0004)' ; set red color
          FileWrite $0 "$(silentDowngrades)"
        ${EndIf}
      ${Else}
        MessageBox MB_ICONSTOP "$(silentDowngrades)"
      ${EndIf}
      Abort
    ${EndIf}
  ${EndIf}
  !endif
FunctionEnd

Section WebView2
  ; Check if Webview2 is already installed and skip this section
  ${If} ${RunningX64}
    ReadRegStr $4 HKLM "SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\Clients\${WEBVIEW2APPGUID}" "pv"
  ${Else}
    ReadRegStr $4 HKLM "SOFTWARE\Microsoft\EdgeUpdate\Clients\${WEBVIEW2APPGUID}" "pv"
  ${EndIf}
  ${If} $4 == ""
    ReadRegStr $4 HKCU "SOFTWARE\Microsoft\EdgeUpdate\Clients\${WEBVIEW2APPGUID}" "pv"
  ${EndIf}

  ${If} $4 == ""
    ; Webview2 installation
    ;
    ; Skip if updating
    ${If} $UpdateMode <> 1
      !if "${INSTALLWEBVIEW2MODE}" == "downloadBootstrapper"
        Delete "$TEMP\MicrosoftEdgeWebview2Setup.exe"
        DetailPrint "$(webview2Downloading)"
        NSISdl::download "https://go.microsoft.com/fwlink/p/?LinkId=2124703" "$TEMP\MicrosoftEdgeWebview2Setup.exe"
        Pop $0
        ${If} $0 == "success"
          DetailPrint "$(webview2DownloadSuccess)"
        ${Else}
          DetailPrint "$(webview2DownloadError)"
          ; babelscribe: the progress page has no status line, so say why in a box of its own
          ${IfNot} ${Silent}
            MessageBox MB_ICONSTOP "$(webview2AbortError)"
          ${EndIf}
          Abort "$(webview2AbortError)"
        ${EndIf}
        StrCpy $6 "$TEMP\MicrosoftEdgeWebview2Setup.exe"
        Goto install_webview2
      !endif

      !if "${INSTALLWEBVIEW2MODE}" == "embedBootstrapper"
        Delete "$TEMP\MicrosoftEdgeWebview2Setup.exe"
        File "/oname=$TEMP\MicrosoftEdgeWebview2Setup.exe" "${WEBVIEW2BOOTSTRAPPERPATH}"
        DetailPrint "$(installingWebview2)"
        StrCpy $6 "$TEMP\MicrosoftEdgeWebview2Setup.exe"
        Goto install_webview2
      !endif

      !if "${INSTALLWEBVIEW2MODE}" == "offlineInstaller"
        Delete "$TEMP\MicrosoftEdgeWebView2RuntimeInstaller.exe"
        File "/oname=$TEMP\MicrosoftEdgeWebView2RuntimeInstaller.exe" "${WEBVIEW2INSTALLERPATH}"
        DetailPrint "$(installingWebview2)"
        StrCpy $6 "$TEMP\MicrosoftEdgeWebView2RuntimeInstaller.exe"
        Goto install_webview2
      !endif

      Goto webview2_done

      install_webview2:
        DetailPrint "$(installingWebview2)"
        ; $6 holds the path to the webview2 installer
        ExecWait "$6 ${WEBVIEW2INSTALLERARGS} /install" $1
        ${If} $1 = 0
          DetailPrint "$(webview2InstallSuccess)"
        ${Else}
          DetailPrint "$(webview2InstallError)"
          ; babelscribe: the progress page has no status line, so say why in a box of its own
          ${IfNot} ${Silent}
            MessageBox MB_ICONSTOP "$(webview2AbortError)"
          ${EndIf}
          Abort "$(webview2AbortError)"
        ${EndIf}
      webview2_done:
    ${EndIf}
  ${Else}
    !if "${MINIMUMWEBVIEW2VERSION}" != ""
      ${VersionCompare} "${MINIMUMWEBVIEW2VERSION}" "$4" $R0
      ${If} $R0 = 1
        update_webview:
          DetailPrint "$(installingWebview2)"
          ${If} ${RunningX64}
            ReadRegStr $R1 HKLM "SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate" "path"
          ${Else}
            ReadRegStr $R1 HKLM "SOFTWARE\Microsoft\EdgeUpdate" "path"
          ${EndIf}
          ${If} $R1 == ""
            ReadRegStr $R1 HKCU "SOFTWARE\Microsoft\EdgeUpdate" "path"
          ${EndIf}
          ${If} $R1 != ""
            ; Chromium updater docs: https://source.chromium.org/chromium/chromium/src/+/main:docs/updater/user_manual.md
            ; Modified from "HKEY_LOCAL_MACHINE\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\Microsoft EdgeWebView\ModifyPath"
            ExecWait `"$R1" /install appguid=${WEBVIEW2APPGUID}&needsadmin=true` $1
            ${If} $1 = 0
              DetailPrint "$(webview2InstallSuccess)"
            ${Else}
              MessageBox MB_ICONEXCLAMATION|MB_ABORTRETRYIGNORE "$(webview2InstallError)" IDIGNORE ignore IDRETRY update_webview
              Quit
              ignore:
            ${EndIf}
          ${EndIf}
      ${EndIf}
    !endif
  ${EndIf}
SectionEnd

Section Install
  SetDetailsPrint none ; babelscribe: no "Extract: _internal\..." lines
  SetOutPath $INSTDIR

  !ifmacrodef NSIS_HOOK_PREINSTALL
    !insertmacro NSIS_HOOK_PREINSTALL
  !endif

  ; babelscribe: one-click mode would close a running babelscribe without asking and lose a transcription in
  ; progress. Ask first (OK closes it, Cancel stops the install), then go back to one-click mode.
  ${IfNot} ${Silent}
    StrCpy $PassiveMode 0
  ${EndIf}
  !insertmacro CheckIfAppIsRunning "$INSTDIR\${MAINBINARYNAME}.exe" "${PRODUCTNAME}"
  StrCpy $PassiveMode 1
  ; babelscribe: a forced close skips the app's own clean-up, so end the engine and what it started (whisper-cli,
  ; ffmpeg) too; otherwise they keep running and keep files in the install folder open.
  nsExec::Exec 'taskkill /F /T /IM babelscribe-engine.exe'
  Pop $0

  ; babelscribe: nothing is touched while another program is using a file
  !insertmacro BS_REQUIRE_FREE "" Abort
  Call BSUndo                             ; an earlier setup that was stopped half way: back to what it started from
  RMDir /r "${BS_ASIDE}"
  CreateDirectory "${BS_ASIDE}"
  ClearErrors
  FileOpen $0 "${BS_ASIDE}\unfinished" w
  FileClose $0
  StrCpy $BSFailed 0
  StrCpy $BSRemoveNew 0
  ${If} ${Errors}
    SetErrorLevel 2
    Abort
  ${EndIf}
  StrCpy $BSOwnInternal 0
  ${If} ${FileExists} "$INSTDIR\babelscribe-engine.exe"
  ${OrIfNot} ${FileExists} "$INSTDIR\_internal\*.*"
    StrCpy $BSOwnInternal 1
  ${EndIf}
  StrCpy $BSOwnLicenses 0
  ${If} ${FileExists} "$INSTDIR\babelscribe-engine.exe"
  ${OrIfNot} ${FileExists} "$INSTDIR\licenses\*.*"
    StrCpy $BSOwnLicenses 1
  ${EndIf}
  ${If} $BSOwnInternal = 1
    Push "_internal"
    Call BSSetAsideFolder
  ${EndIf}
  ${If} $BSOwnLicenses = 1
    Push "licenses"
    Call BSSetAsideFolder
  ${EndIf}
  !insertmacro BS_EACH_FILE BSSetAside
  ${If} $BSFailed = 1                     ; a file could not be set aside: taken just now, or not ours to move
    Call BSGiveUp
    Call BSFindInUse
    ${If} $BSInUse != ""
      SetErrorLevel ${BS_IN_USE_EXIT}
    ${Else}
      MessageBox MB_OK|MB_ICONSTOP "${BS_CANNOT_WRITE}" /SD IDOK
      SetErrorLevel 2
    ${EndIf}
    Abort
  ${EndIf}
  StrCpy $BSRemoveNew 1                   ; from here on, a file without an old copy is a new one
  ClearErrors

  ; Copy main executable
  File "${MAINBINARYSRCPATH}"

  ; Copy resources
  {{#each resources_dirs}}
    CreateDirectory "$INSTDIR\\{{this}}"
  {{/each}}
  {{#each resources}}
    File /a "/oname={{this.[1]}}" "{{no-escape @key}}"
  {{/each}}

  ; Copy external binaries
  {{#each binaries}}
    File /a "/oname={{this}}" "{{no-escape @key}}"
  {{/each}}

  ; Create file associations
  {{#each file_associations as |association| ~}}
    {{#each association.ext as |ext| ~}}
       !insertmacro APP_ASSOCIATE "{{ext}}" "{{or association.name ext}}" "{{association-description association.description ext}}" "$\"$INSTDIR\${MAINBINARYNAME}.exe$\",0" "Open with ${PRODUCTNAME}" "$\"$INSTDIR\${MAINBINARYNAME}.exe$\" $\"%1$\""
    {{/each}}
  {{/each}}

  ; Register deep links
  {{#each deep_link_protocols as |protocol| ~}}
    WriteRegStr SHCTX "Software\Classes\\{{protocol}}" "URL Protocol" ""
    WriteRegStr SHCTX "Software\Classes\\{{protocol}}" "" "URL:${BUNDLEID} protocol"
    WriteRegStr SHCTX "Software\Classes\\{{protocol}}\DefaultIcon" "" "$\"$INSTDIR\${MAINBINARYNAME}.exe$\",0"
    WriteRegStr SHCTX "Software\Classes\\{{protocol}}\shell\open\command" "" "$\"$INSTDIR\${MAINBINARYNAME}.exe$\" $\"%1$\""
  {{/each}}

  ; Create uninstaller
  WriteUninstaller "$INSTDIR\uninstall.exe"

  ; babelscribe: every file is written, or the old version stays
  ${If} ${Errors}
    Call BSGiveUp
    MessageBox MB_OK|MB_ICONSTOP "${BS_CANNOT_WRITE}" /SD IDOK
    SetErrorLevel 2
    Abort
  ${EndIf}
  Delete "${BS_ASIDE}\unfinished"
  RMDir /r "${BS_ASIDE}"

  ; Save $INSTDIR in registry for future installations
  WriteRegStr SHCTX "${MANUPRODUCTKEY}" "" $INSTDIR

  !if "${INSTALLMODE}" == "both"
    ; Save install mode to be selected by default for the next installation such as updating
    ; or when uninstalling
    WriteRegStr SHCTX "${UNINSTKEY}" $MultiUser.InstallMode 1
  !endif

  ; Remove old main binary if it doesn't match new main binary name
  ReadRegStr $OldMainBinaryName SHCTX "${UNINSTKEY}" "MainBinaryName"
  ${If} $OldMainBinaryName != ""
  ${AndIf} $OldMainBinaryName != "${MAINBINARYNAME}.exe"
    Delete "$INSTDIR\$OldMainBinaryName"
  ${EndIf}

  ; Save current MAINBINARYNAME for future updates
  WriteRegStr SHCTX "${UNINSTKEY}" "MainBinaryName" "${MAINBINARYNAME}.exe"

  ; Registry information for add/remove programs
  WriteRegStr SHCTX "${UNINSTKEY}" "DisplayName" "${PRODUCTNAME}"
  WriteRegStr SHCTX "${UNINSTKEY}" "DisplayIcon" "$\"$INSTDIR\${MAINBINARYNAME}.exe$\""
  WriteRegStr SHCTX "${UNINSTKEY}" "DisplayVersion" "${VERSION}"
  WriteRegStr SHCTX "${UNINSTKEY}" "Publisher" "${MANUFACTURER}"
  WriteRegStr SHCTX "${UNINSTKEY}" "InstallLocation" "$\"$INSTDIR$\""
  WriteRegStr SHCTX "${UNINSTKEY}" "UninstallString" "$\"$INSTDIR\uninstall.exe$\""
  ; babelscribe: winget runs this as it is. `_?=` (last, unquoted) runs the uninstaller in place, so that it has
  ; finished, with its exit code, when it returns; without it a copy carries on after the caller was told it worked.
  WriteRegStr SHCTX "${UNINSTKEY}" "QuietUninstallString" "$\"$INSTDIR\uninstall.exe$\" /S _?=$INSTDIR"
  WriteRegDWORD SHCTX "${UNINSTKEY}" "NoModify" "1"
  WriteRegDWORD SHCTX "${UNINSTKEY}" "NoRepair" "1"

  ${GetSize} "$INSTDIR" "/M=uninstall.exe /S=0K /G=0" $0 $1 $2
  IntOp $0 $0 + ${ESTIMATEDSIZE}
  IntFmt $0 "0x%08X" $0
  WriteRegDWORD SHCTX "${UNINSTKEY}" "EstimatedSize" "$0"

  !if "${HOMEPAGE}" != ""
    WriteRegStr SHCTX "${UNINSTKEY}" "URLInfoAbout" "${HOMEPAGE}"
    WriteRegStr SHCTX "${UNINSTKEY}" "URLUpdateInfo" "${HOMEPAGE}"
    WriteRegStr SHCTX "${UNINSTKEY}" "HelpLink" "${HOMEPAGE}"
  !endif

  ; Create start menu shortcut
  !insertmacro MUI_STARTMENU_WRITE_BEGIN Application
    Call CreateOrUpdateStartMenuShortcut
  !insertmacro MUI_STARTMENU_WRITE_END

  ; Create desktop shortcut for silent and passive installers
  ; because finish page will be skipped
  ${If} $PassiveMode = 1
  ${OrIf} ${Silent}
    Call CreateOrUpdateDesktopShortcut
  ${EndIf}

  !ifmacrodef NSIS_HOOK_POSTINSTALL
    !insertmacro NSIS_HOOK_POSTINSTALL
  !endif

  ; Auto close this page for passive mode
  ${If} $PassiveMode = 1
    SetAutoClose true
  ${EndIf}
SectionEnd

Function .onInstSuccess
  ; babelscribe: a double-click install starts the app; a silent one only with /R, as before
  ${IfNot} ${Silent}
  ${AndIf} $UpdateMode <> 1
    nsis_tauri_utils::RunAsUser "$INSTDIR\${MAINBINARYNAME}.exe" ""
    Return
  ${EndIf}
  ; Check for `/R` flag only in silent and passive installers because
  ; GUI installer has a toggle for the user to (re)start the app
  ${If} $PassiveMode = 1
  ${OrIf} ${Silent}
    ${GetOptions} $CMDLINE "/R" $R0
    ${IfNot} ${Errors}
      ${GetOptions} $CMDLINE "/ARGS" $R0
      nsis_tauri_utils::RunAsUser "$INSTDIR\${MAINBINARYNAME}.exe" "$R0"
    ${EndIf}
  ${EndIf}
FunctionEnd

Function un.onInit
  !insertmacro SetContext

  !if "${INSTALLMODE}" == "both"
    !insertmacro MULTIUSER_UNINIT
  !endif

  !insertmacro MUI_UNGETLANGUAGE

  ${GetOptions} $CMDLINE "/P" $PassiveMode
  ${IfNot} ${Errors}
    StrCpy $PassiveMode 1
  ${EndIf}

  ${GetOptions} $CMDLINE "/UPDATE" $UpdateMode
  ${IfNot} ${Errors}
    StrCpy $UpdateMode 1
  ${EndIf}

  ${GetOptions} $CMDLINE "/KEEPAPPS" $KeepApps
  ${IfNot} ${Errors}
    StrCpy $KeepApps 1
  ${EndIf}
FunctionEnd

Section Uninstall

  !ifmacrodef NSIS_HOOK_PREUNINSTALL
    !insertmacro NSIS_HOOK_PREUNINSTALL
  !endif

  !insertmacro CheckIfAppIsRunning "$INSTDIR\${MAINBINARYNAME}.exe" "${PRODUCTNAME}"

  ; babelscribe: nothing is removed, and no AI app's settings change, while a program is using a file
  nsExec::Exec 'taskkill /F /T /IM babelscribe-engine.exe'
  Pop $0
  !insertmacro BS_REQUIRE_FREE "un." Abort

  ; babelscribe: take babelscribe out of the AI apps it was connected to (Claude Desktop, Cursor, ...): their settings
  ; point at babelscribe-mcp.exe in this folder, which is about to be deleted. Not for an update or a reinstall, where the
  ; program stays where it is. Only entries that point at this program go; every file changed is kept as NAME.bak; a
  ; failure is ignored (the engine reports it for each app and never stops the uninstall).
  ${If} $UpdateMode <> 1
  ${AndIf} $KeepApps <> 1
    ${If} ${FileExists} "$INSTDIR\babelscribe-engine.exe"
      nsExec::Exec '"$INSTDIR\babelscribe-engine.exe" connect remove --all'
      Pop $0
    ${EndIf}
  ${EndIf}

  ; babelscribe: a forced close skips the app's own clean-up, so end the engine and what it started (whisper-cli,
  ; ffmpeg) too; otherwise they keep running and keep files in the install folder open.
  nsExec::Exec 'taskkill /F /T /IM babelscribe-engine.exe'
  Pop $0

  ; Delete the app directory and its content from disk
  ; Copy main executable
  Delete "$INSTDIR\${MAINBINARYNAME}.exe"

  ; Delete resources
  {{#each resources}}
    Delete "$INSTDIR\\{{this.[1]}}"
  {{/each}}

  ; Delete external binaries
  {{#each binaries}}
    Delete "$INSTDIR\\{{this}}"
  {{/each}}

  ; Delete app associations
  {{#each file_associations as |association| ~}}
    {{#each association.ext as |ext| ~}}
      !insertmacro APP_UNASSOCIATE "{{ext}}" "{{or association.name ext}}"
    {{/each}}
  {{/each}}

  ; Delete deep links
  {{#each deep_link_protocols as |protocol| ~}}
    ReadRegStr $R7 SHCTX "Software\Classes\\{{protocol}}\shell\open\command" ""
    ${If} $R7 == "$\"$INSTDIR\${MAINBINARYNAME}.exe$\" $\"%1$\""
      DeleteRegKey SHCTX "Software\Classes\\{{protocol}}"
    ${EndIf}
  {{/each}}


  ; Delete uninstaller
  Delete "$INSTDIR\uninstall.exe"
  SetOutPath "$TEMP"                      ; a current folder cannot be removed
  RMDir /r "$INSTDIR\_rollback"

  {{#each resources_ancestors}}
  RMDir /REBOOTOK "$INSTDIR\\{{this}}"
  {{/each}}
  ; babelscribe: the engine's folder and the licences, whatever their order above
  RMDir /r "$INSTDIR\_internal"
  RMDir /r "$INSTDIR\licenses"
  RMDir "$INSTDIR"

  ; Remove shortcuts if not updating
  ${If} $UpdateMode <> 1
    !insertmacro DeleteAppUserModelId

    ; Remove start menu shortcut
    !insertmacro MUI_STARTMENU_GETFOLDER Application $AppStartMenuFolder
    !insertmacro IsShortcutTarget "$SMPROGRAMS\$AppStartMenuFolder\${PRODUCTNAME}.lnk" "$INSTDIR\${MAINBINARYNAME}.exe"
    Pop $0
    ${If} $0 = 1
      !insertmacro UnpinShortcut "$SMPROGRAMS\$AppStartMenuFolder\${PRODUCTNAME}.lnk"
      Delete "$SMPROGRAMS\$AppStartMenuFolder\${PRODUCTNAME}.lnk"
      RMDir "$SMPROGRAMS\$AppStartMenuFolder"
    ${EndIf}
    !insertmacro IsShortcutTarget "$SMPROGRAMS\${PRODUCTNAME}.lnk" "$INSTDIR\${MAINBINARYNAME}.exe"
    Pop $0
    ${If} $0 = 1
      !insertmacro UnpinShortcut "$SMPROGRAMS\${PRODUCTNAME}.lnk"
      Delete "$SMPROGRAMS\${PRODUCTNAME}.lnk"
    ${EndIf}

    ; Remove desktop shortcuts
    !insertmacro IsShortcutTarget "$DESKTOP\${PRODUCTNAME}.lnk" "$INSTDIR\${MAINBINARYNAME}.exe"
    Pop $0
    ${If} $0 = 1
      !insertmacro UnpinShortcut "$DESKTOP\${PRODUCTNAME}.lnk"
      Delete "$DESKTOP\${PRODUCTNAME}.lnk"
    ${EndIf}
  ${EndIf}

  ; babelscribe: running in place (`_?=`) the uninstaller cannot delete its own file. A hidden command does it a few
  ; seconds after it has ended, and removes the folder if that leaves it empty. It does nothing once a new install has
  ; written the program there again. Not for a reinstall (/KEEPAPPS): the setup that asked cleans up itself. Not for a
  ; folder with a % in its path either: cmd would read it as the name of a variable, even between quotes, and act on
  ; another path. The uninstaller's file is then left. ping (the pause) by its full path: cmd looks in its current
  ; folder first.
  ${If} "$INSTDIR\uninstall.exe" == $EXEPATH
  ${AndIf} $KeepApps <> 1
    ${UnStrLoc} $0 "$INSTDIR$SYSDIR" "%" ">"
    ${If} $0 == ""
      ExecShell "open" "$SYSDIR\cmd.exe" '/d /s /c ""$SYSDIR\ping.exe" -n 4 127.0.0.1 >nul & if not exist "$INSTDIR\${MAINBINARYNAME}.exe" (del /f /q "$INSTDIR\uninstall.exe" & rmdir "$INSTDIR")"' SW_HIDE
    ${EndIf}
  ${EndIf}

  ; Remove registry information for add/remove programs
  !if "${INSTALLMODE}" == "both"
    DeleteRegKey SHCTX "${UNINSTKEY}"
  !else if "${INSTALLMODE}" == "perMachine"
    DeleteRegKey HKLM "${UNINSTKEY}"
  !else
    DeleteRegKey HKCU "${UNINSTKEY}"
  !endif

  ; Removes the Autostart entry for ${PRODUCTNAME} from the HKCU Run key if it exists.
  ; This ensures the program does not launch automatically after uninstallation if it exists.
  ; If it doesn't exist, it does nothing.
  ; We do this when not updating (to preserve the registry value on updates)
  ${If} $UpdateMode <> 1
    DeleteRegValue HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "${PRODUCTNAME}"
  ${EndIf}

  ; Delete app data if the checkbox is selected
  ; and if not updating
  ${If} $DeleteAppDataCheckboxState = 1
  ${AndIf} $UpdateMode <> 1
    ; Clear the install location $INSTDIR from registry
    DeleteRegKey SHCTX "${MANUPRODUCTKEY}"
    DeleteRegKey /ifempty SHCTX "${MANUKEY}"

    ; Clear the install language from registry
    DeleteRegValue HKCU "${MANUPRODUCTKEY}" "Installer Language"
    DeleteRegKey /ifempty HKCU "${MANUPRODUCTKEY}"
    DeleteRegKey /ifempty HKCU "${MANUKEY}"

    SetShellVarContext current
    RmDir /r "$APPDATA\${BUNDLEID}"
    RmDir /r "$LOCALAPPDATA\${BUNDLEID}"
  ${EndIf}

  !ifmacrodef NSIS_HOOK_POSTUNINSTALL
    !insertmacro NSIS_HOOK_POSTUNINSTALL
  !endif

  ; Auto close if passive mode or updating
  ${If} $PassiveMode = 1
  ${OrIf} $UpdateMode = 1
    SetAutoClose true
  ${EndIf}
SectionEnd

Function RestorePreviousInstallLocation
  ReadRegStr $4 SHCTX "${MANUPRODUCTKEY}" ""
  StrCmp $4 "" +2 0
    StrCpy $INSTDIR $4
FunctionEnd

Function Skip
  Abort
FunctionEnd

Function SkipIfPassive
  ${IfThen} $PassiveMode = 1  ${|} Abort ${|}
FunctionEnd
Function un.SkipIfPassive
  ${IfThen} $PassiveMode = 1  ${|} Abort ${|}
FunctionEnd

Function CreateOrUpdateStartMenuShortcut
  ; We used to use product name as MAINBINARYNAME
  ; migrate old shortcuts to target the new MAINBINARYNAME
  StrCpy $R0 0

  !insertmacro IsShortcutTarget "$SMPROGRAMS\$AppStartMenuFolder\${PRODUCTNAME}.lnk" "$INSTDIR\$OldMainBinaryName"
  Pop $0
  ${If} $0 = 1
    !insertmacro SetShortcutTarget "$SMPROGRAMS\$AppStartMenuFolder\${PRODUCTNAME}.lnk" "$INSTDIR\${MAINBINARYNAME}.exe"
    StrCpy $R0 1
  ${EndIf}

  !insertmacro IsShortcutTarget "$SMPROGRAMS\${PRODUCTNAME}.lnk" "$INSTDIR\$OldMainBinaryName"
  Pop $0
  ${If} $0 = 1
    !insertmacro SetShortcutTarget "$SMPROGRAMS\${PRODUCTNAME}.lnk" "$INSTDIR\${MAINBINARYNAME}.exe"
    StrCpy $R0 1
  ${EndIf}

  ${If} $R0 = 1
    Return
  ${EndIf}

  ; Skip creating shortcut if in update mode or no shortcut mode
  ; but always create if migrating from wix
  ${If} $WixMode = 0
    ${If} $UpdateMode = 1
    ${OrIf} $NoShortcutMode = 1
      Return
    ${EndIf}
  ${EndIf}

  !if "${STARTMENUFOLDER}" != ""
    CreateDirectory "$SMPROGRAMS\$AppStartMenuFolder"
    CreateShortcut "$SMPROGRAMS\$AppStartMenuFolder\${PRODUCTNAME}.lnk" "$INSTDIR\${MAINBINARYNAME}.exe"
    !insertmacro SetLnkAppUserModelId "$SMPROGRAMS\$AppStartMenuFolder\${PRODUCTNAME}.lnk"
  !else
    CreateShortcut "$SMPROGRAMS\${PRODUCTNAME}.lnk" "$INSTDIR\${MAINBINARYNAME}.exe"
    !insertmacro SetLnkAppUserModelId "$SMPROGRAMS\${PRODUCTNAME}.lnk"
  !endif
FunctionEnd

Function CreateOrUpdateDesktopShortcut
  ; We used to use product name as MAINBINARYNAME
  ; migrate old shortcuts to target the new MAINBINARYNAME
  !insertmacro IsShortcutTarget "$DESKTOP\${PRODUCTNAME}.lnk" "$INSTDIR\$OldMainBinaryName"
  Pop $0
  ${If} $0 = 1
    !insertmacro SetShortcutTarget "$DESKTOP\${PRODUCTNAME}.lnk" "$INSTDIR\${MAINBINARYNAME}.exe"
    Return
  ${EndIf}

  ; Skip creating shortcut if in update mode or no shortcut mode
  ; but always create if migrating from wix
  ${If} $WixMode = 0
    ${If} $UpdateMode = 1
    ${OrIf} $NoShortcutMode = 1
      Return
    ${EndIf}
  ${EndIf}

  CreateShortcut "$DESKTOP\${PRODUCTNAME}.lnk" "$INSTDIR\${MAINBINARYNAME}.exe"
  !insertmacro SetLnkAppUserModelId "$DESKTOP\${PRODUCTNAME}.lnk"
FunctionEnd
