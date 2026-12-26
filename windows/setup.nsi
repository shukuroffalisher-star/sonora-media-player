; Установщик: ставит программу для текущего пользователя, права администратора не нужны.
Unicode true
!include MUI2.nsh
!include x64.nsh
!include WinVer.nsh
!include FileFunc.nsh
Name "Sonora Media Player"
OutFile "..\build\Sonora-Media-Player-${VERSION}-Setup.exe"
InstallDir "$LOCALAPPDATA\Programs\Sonora"
InstallDirRegKey HKCU "Software\Sonora" "Folder"
RequestExecutionLevel user
SetCompressor /SOLID lzma
BrandingText "Sonora Media Player ${VERSION}"
VIProductVersion "${VERSION}.0"
VIAddVersionKey /LANG=1049 "ProductName" "Sonora Media Player"
VIAddVersionKey /LANG=1049 "FileDescription" "Sonora Media Player Setup"
VIAddVersionKey /LANG=1049 "FileVersion" "${VERSION}"
VIAddVersionKey /LANG=1049 "LegalCopyright" "MIT"
!define MUI_ICON "sonora.ico"
!define MUI_UNICON "sonora.ico"
!define MUI_FINISHPAGE_RUN "$INSTDIR\sonora.exe"
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
; первый язык для тех, чьего здесь нет
!insertmacro MUI_LANGUAGE "English"
!insertmacro MUI_LANGUAGE "Russian"
!insertmacro MUI_LANGUAGE "Ukrainian"
!insertmacro MUI_LANGUAGE "German"
!insertmacro MUI_LANGUAGE "French"
!insertmacro MUI_LANGUAGE "Spanish"
!insertmacro MUI_LANGUAGE "Italian"
!insertmacro MUI_LANGUAGE "PortugueseBR"
!insertmacro MUI_LANGUAGE "Portuguese"
!insertmacro MUI_LANGUAGE "Dutch"
!insertmacro MUI_LANGUAGE "Polish"
!insertmacro MUI_LANGUAGE "Turkish"
!insertmacro MUI_LANGUAGE "Arabic"
!insertmacro MUI_LANGUAGE "Indonesian"
!insertmacro MUI_LANGUAGE "Vietnamese"
!insertmacro MUI_LANGUAGE "Japanese"
!insertmacro MUI_LANGUAGE "Korean"
!insertmacro MUI_LANGUAGE "SimpChinese"
!define REMOVE "Software\Microsoft\Windows\CurrentVersion\Uninstall\Sonora"

Function .onInit
  ${IfNot} ${AtLeastWin7}
    MessageBox MB_ICONSTOP "Sonora: Windows 7, 8, 10, 11" /SD IDOK
    Abort
  ${EndIf}
FunctionEnd

!macro CloseSonora
  StrCpy $1 0
  ${Do}
    FindWindow $0 "SonoraMain"
    ${If} $0 = 0
      ${ExitDo}
    ${EndIf}
    SendMessage $0 16 0 0 /TIMEOUT=2000
    Sleep 500
    IntOp $1 $1 + 1
  ${LoopUntil} $1 > 20
  Sleep 500
!macroend

!macro Type EXT
  WriteRegStr HKCU "Software\Classes\.${EXT}\OpenWithProgids" "Sonora.Media" ""
  WriteRegStr HKCU "Software\Classes\Applications\sonora.exe\SupportedTypes" ".${EXT}" ""
  WriteRegStr HKCU "Software\Sonora\Capabilities\FileAssociations" ".${EXT}" "Sonora.Media"
!macroend
!macro UnType EXT
  DeleteRegValue HKCU "Software\Classes\.${EXT}\OpenWithProgids" "Sonora.Media"
!macroend
!macro EachType DO
  !insertmacro ${DO} mp3
  !insertmacro ${DO} m4a
  !insertmacro ${DO} aac
  !insertmacro ${DO} flac
  !insertmacro ${DO} wav
  !insertmacro ${DO} ogg
  !insertmacro ${DO} opus
  !insertmacro ${DO} wma
  !insertmacro ${DO} ape
  !insertmacro ${DO} mp4
  !insertmacro ${DO} m4v
  !insertmacro ${DO} mkv
  !insertmacro ${DO} mov
  !insertmacro ${DO} avi
  !insertmacro ${DO} webm
  !insertmacro ${DO} wmv
  !insertmacro ${DO} flv
  !insertmacro ${DO} ts
  !insertmacro ${DO} mpg
  !insertmacro ${DO} 3gp
  !insertmacro ${DO} m3u
  !insertmacro ${DO} m3u8
!macroend

Section
  !insertmacro CloseSonora
  SetOutPath "$INSTDIR"
  StrCpy $2 0
  ${If} ${RunningX64}
    StrCpy $2 1
    ; Windows 10 на ARM понимает только 32-битные программы
    ${If} ${IsNativeARM64}
    ${AndIfNot} ${AtLeastBuild} 22000
      StrCpy $2 0
    ${EndIf}
  ${EndIf}
  ${If} $2 = 1
    File "..\build\win-x86_64\sonora.exe"
    File "..\build\win-x86_64\WebView2Loader.dll"
  ${Else}
    File "..\build\win-i686\sonora.exe"
    File "..\build\win-i686\WebView2Loader.dll"
  ${EndIf}
  File "..\build\win-x86_64\Licenses.txt"
  SetOutPath "$INSTDIR\Sounds"
  File "..\Sounds\*.m4a"
  SetOutPath "$INSTDIR"
  WriteUninstaller "$INSTDIR\uninstall.exe"
  WriteRegStr HKCU "Software\Sonora" "Folder" "$INSTDIR"
  CreateShortcut "$SMPROGRAMS\Sonora Media Player.lnk" "$INSTDIR\sonora.exe"
  ${IfNot} ${Silent}
    CreateShortcut "$DESKTOP\Sonora Media Player.lnk" "$INSTDIR\sonora.exe"
  ${EndIf}
  WriteRegStr HKCU "${REMOVE}" "DisplayName" "Sonora Media Player"
  WriteRegStr HKCU "${REMOVE}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKCU "${REMOVE}" "DisplayIcon" "$INSTDIR\sonora.exe"
  WriteRegStr HKCU "${REMOVE}" "Publisher" "Sonora"
  WriteRegStr HKCU "${REMOVE}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "${REMOVE}" "UninstallString" '"$INSTDIR\uninstall.exe"'
  WriteRegStr HKCU "${REMOVE}" "QuietUninstallString" '"$INSTDIR\uninstall.exe" /S'
  WriteRegDWORD HKCU "${REMOVE}" "NoModify" 1
  WriteRegDWORD HKCU "${REMOVE}" "NoRepair" 1
  ; «Открыть с помощью»: чужие настройки не трогаем
  WriteRegStr HKCU "Software\Classes\Sonora.Media" "" "Sonora Media Player"
  WriteRegStr HKCU "Software\Classes\Sonora.Media\DefaultIcon" "" "$INSTDIR\sonora.exe,0"
  WriteRegStr HKCU "Software\Classes\Sonora.Media\shell\open\command" "" '"$INSTDIR\sonora.exe" "%1"'
  WriteRegStr HKCU "Software\Classes\Applications\sonora.exe\shell\open\command" "" '"$INSTDIR\sonora.exe" "%1"'
  WriteRegStr HKCU "Software\Classes\Applications\sonora.exe" "FriendlyAppName" "Sonora Media Player"
  WriteRegStr HKCU "Software\Sonora\Capabilities" "ApplicationName" "Sonora Media Player"
  WriteRegStr HKCU "Software\Sonora\Capabilities" "ApplicationDescription" "Music and video player with Ambient mode"
  WriteRegStr HKCU "Software\RegisteredApplications" "Sonora" "Software\Sonora\Capabilities"
  !insertmacro EachType Type
  System::Call 'shell32::SHChangeNotify(i 0x08000000, i 0, p 0, p 0)'
  ${GetParameters} $R0
  ClearErrors
  ${GetOptions} $R0 "/RUN" $R1
  ${IfNot} ${Errors}
    Exec '"$INSTDIR\sonora.exe"'
  ${EndIf}
SectionEnd

Section "Uninstall"
  !insertmacro CloseSonora
  Delete "$INSTDIR\sonora.exe"
  Delete "$INSTDIR\WebView2Loader.dll"
  Delete "$INSTDIR\Licenses.txt"
  Delete "$INSTDIR\uninstall.exe"
  Delete "$INSTDIR\Sounds\*.m4a"
  RMDir "$INSTDIR\Sounds"
  RMDir "$INSTDIR"
  Delete "$SMPROGRAMS\Sonora Media Player.lnk"
  Delete "$DESKTOP\Sonora Media Player.lnk"
  !insertmacro EachType UnType
  DeleteRegKey HKCU "Software\Classes\Sonora.Media"
  DeleteRegKey HKCU "Software\Classes\Applications\sonora.exe"
  DeleteRegValue HKCU "Software\RegisteredApplications" "Sonora"
  DeleteRegKey HKCU "Software\Sonora"
  DeleteRegKey HKCU "${REMOVE}"
SectionEnd
