/*
    File Association Manager

    Applies per-user file associations via SetUserFTA.exe. No admin rights required.

    CSV tab     <ScriptName>.csv (or a csv passed as the first argument), grouped by exe.
                For each line a ProgID "<exe name>_<ext>" is registered in HKCU\Software\Classes.
    System tab  Installed applications found in the registry: RegisteredApplications,
                Classes\Applications\*.exe\SupportedTypes and default ProgIDs of HKCR\.ext.
                Third-party apps first, Microsoft and Store (UWP) apps after them.
                Click a group header, press Space and Apply to make an app the default.

    SetUserFTA.exe is looked up in PATH, next to the script and in TEMP;
    "Download" gets it from setuserfta.com into TEMP.

    NOTE: .pdf (and http/https protocols) cannot be set this way.
    Since 2024 Windows protects them with the UCPD.sys driver: only
    Microsoft-signed programs may write their UserChoice. All other
    extensions are not affected.
*/

#Requires AutoHotkey v2.0
#SingleInstance Off
#NoTrayIcon

FTA_URL    := "https://setuserfta.com/SetUserFTA.zip"
CLR_RED_BK := 0xD8D8FF     ; BGR
USERCHOICE := "HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts\"
UCPD_EXTS  := "pdf"        ; extensions protected by UCPD.sys

FtaPath := ""
CsvPath := ResolveCsv()

; ---------------------------------------------------------------- GUI
G := Gui("+Resize +MinSize620x300", CsvPath)
G.SetFont("s9", "Segoe UI")
G.MarginX := 10, G.MarginY := 10

EdFta     := G.AddEdit("xm ym w475 ReadOnly")
BtnBrowse := G.AddButton("x+5 ym-1 w30 h24", "...")
BtnDl     := G.AddButton("x+5 ym-1 w80 h24", "Download")

; Tab strip only; both ListViews live below it and are shown/hidden on tab change
Tabs := G.AddTab3("xm y+8 w595 h24", ["CSV", "System"])
Tabs.UseTab()

CsvView := MakeView("csv", "xm y+0", ["Ext", "Icon file", "#", "Current ProgID", "Status"])
SysView := MakeView("sys", "xp yp",  ["Ext", "ProgID", "Current ProgID", "Status"])
SysView.lv.Visible := false
Cur := CsvView

SB := G.AddStatusBar()

BtnBrowse.OnEvent("Click", BrowseFta)
BtnDl.OnEvent("Click", DownloadAndSet)
Tabs.OnEvent("Change", OnTab)
G.OnEvent("Size", OnSize)
G.OnEvent("Close", (*) => ExitApp())

; ---------------------------------------------------------------- Menu bar
FileMenu := Menu()
FileMenu.Add("&Open...`tCtrl+O", OpenOtherCsv)
FileMenu.Add("&Edit CSV", EditCsv)
FileMenu.Add("&Refresh`tF5", (*) => LoadView(Cur))
FileMenu.Add()
FileMenu.Add("&Backup...", BackupCurrent)
FileMenu.Add("Open &Default apps", (*) => Run("ms-settings:defaultapps"))
FileMenu.Add()
FileMenu.Add("E&xit", (*) => ExitApp())

MarkMenu := Menu()
MarkMenu.Add("Check &selected`tSpace", (*) => ToggleSelected())
MarkMenu.Add()
MarkMenu.Add("Check &not applied", (*) => CheckRows("new"))
MarkMenu.Add("Check &all", (*) => CheckRows("all"))
MarkMenu.Add("&Uncheck all", (*) => CheckRows("none"))

ViewMenu := Menu()
ViewMenu.Add("&Expand all groups", (*) => SetAllGroups(Cur, false))
ViewMenu.Add("&Collapse all groups", (*) => SetAllGroups(Cur, true))

MB := MenuBar()
MB.Add("&File", FileMenu)
MB.Add("&Mark", MarkMenu)
MB.Add("&View", ViewMenu)
MB.Add("&Apply", ApplyChecked)
G.MenuBar := MB
MenuBarRightJustify(MB, 3)        ; push "Apply" to the right edge

HotIfWinActive("ahk_id " G.Hwnd)
Hotkey("F5", (*) => LoadView(Cur))
Hotkey("^o", OpenOtherCsv)
HotIfWinActive()

; Space toggles all selected rows (native Space toggles only the focused one)
HotIf(LvFocused)
Hotkey("Space", (*) => ToggleSelected())
HotIf()

SetFta(FindFta())
LoadCsv()
G.Show()
if !FileExist(CsvPath) {            ; no csv - start on the System tab
    Tabs.Value := 2
    OnTab()
}
Cur.lv.Focus()                      ; otherwise the read-only path field gets focus with all text selected


; ---------------------------------------------------------------- Views

; A view = one ListView + its rows. "csv" rows come from the csv file,
; "sys" rows from applications found in the registry.
MakeView(kind, pos, cols) {
    ; LV0x10000 = LVS_EX_DOUBLEBUFFER: no flicker / blank areas while resizing
    lv := G.AddListView(pos " w595 r20 Checked NoSort NoSortHdr LV0x10000", cols)
    v := {kind: kind, lv: lv, rows: [], cols: cols.Length
        , colNames: cols, colCurrent: cols.Length - 1, minFit: 0
        , loaded: false, loading: false, pending: false, emptyText: ""}
    lv.OnEvent("ItemCheck", (*) => UpdateSB())
    lv.OnEvent("ContextMenu", OnLvMenu.Bind(v))
    lv.OnNotify(-12, OnLvCustomDraw.Bind(v))      ; NM_CUSTOMDRAW
    lv.OnNotify(-187, OnLvEmptyMarkup.Bind(v))    ; LVN_GETEMPTYMARKUP
    return v
}

NewRow() {
    return {app: "", ext: "", icon: "", idx: 0, progId: "", group: 0, err: "", iconOk: false
        , tried: false, current: "", currentText: "", status: "", bad: false, color: ""}
}

LoadView(v) => v.kind = "csv" ? LoadCsv() : LoadSystem()

OnTab(*) {
    global Cur
    Cur.lv.Visible := false
    Cur := Tabs.Value = 1 ? CsvView : SysView
    Cur.lv.Visible := true
    if !Cur.loaded && !Cur.loading                 ; System may still be loading in the background
        LoadView(Cur)
    UpdateSB()
    if Cur.loading
        SB.SetText("  Scanning registry...")
}

; Fills the ListView of a view from v.rows; headers[id] is the title of group id
FillView(v, headers, collapsed) {
    lv := v.lv
    counts := Map()
    for r in v.rows
        counts[r.group] := (counts.Has(r.group) ? counts[r.group] : 0) + 1

    lv.Opt("-Redraw")
    lv.Delete()
    LV_RemoveAllGroups(lv)
    for id, header in headers
        if counts.Has(id)
            LV_InsertGroup(lv, id, header "  (" counts[id] ")", collapsed)
    LV_EnableGroups(lv, true)

    il := IL_Create(v.rows.Length + 1, 1, false)
    IL_Add(il, "shell32.dll", 1)                      ; placeholder for missing icons
    if old := lv.SetImageList(il, 1)
        IL_Destroy(old)

    cache := Map(), cache.CaseSense := false
    for r in v.rows {
        num := 0
        if r.err = "" && r.icon != "" && FileExist(r.icon) {
            key := r.icon "|" r.idx
            if !cache.Has(key)
                cache[key] := AddIcon(il, r.icon, r.idx)
            num := cache[key]
        }
        r.iconOk := num > 0
        EvalStatus(v, r)
        check := v.kind = "csv" && !r.bad && r.status != "✔ applied"
        opt := "Icon" (num ? num : 1) (check ? " Check" : "")
        ext := r.ext != "" ? "." r.ext : ""
        if v.kind = "csv"
            row := lv.Add(opt, ext, r.icon, r.idx, r.currentText, r.status)
        else
            row := lv.Add(opt, ext, r.progId, r.currentText, r.status)
        LV_SetItemGroup(lv, row, r.group)
    }

    SizeAllColumns(v)
    lv.Opt("+Redraw")
    v.loaded := true
    UpdateSB()
}

; Column 2 takes all free width, but never less than its content
FitCol(v) {
    rc := Buffer(16)
    DllCall("GetClientRect", "Ptr", v.lv.Hwnd, "Ptr", rc)
    others := 0
    loop v.cols
        if A_Index != 2
            others += SendMessage(0x101D, A_Index - 1, 0, v.lv)          ; LVM_GETCOLUMNWIDTH
    SendMessage(0x101E, 1, Max(NumGet(rc, 8, "Int") - others, v.minFit), v.lv)  ; LVM_SETCOLUMNWIDTH
}

EvalStatus(v, r) {
    r.current := r.ext != "" ? RegRead(USERCHOICE "." r.ext "\UserChoice", "ProgId", "") : ""
    r.currentText := r.current
    ; No UserChoice: show the fallback from HKCR (HKCU\Software\Classes over HKLM) in parentheses
    if r.current = "" && r.ext != "" && (fb := RegRead("HKCR\." r.ext, "", "")) != ""
        r.currentText := "(" fb ")"
    csv := v.kind = "csv"
    if r.err != ""
        r.status := "✘ " r.err
    else if csv && !FileExist(r.app)
        r.status := "✘ exe not found"
    else if csv && !FileExist(r.icon)
        r.status := "✘ icon file not found"
    else if csv && !r.iconOk
        r.status := "✘ icon #" r.idx " not loaded"
    else if r.current = r.progId
        r.status := "✔ applied"
    else if InStr("," UCPD_EXTS ",", "," r.ext ",")
        r.status := "✘ protected"
    else if r.tried
        r.status := "✘ not applied by SetUserFTA"
    else
        r.status := ""
    r.bad := SubStr(r.status, 1, 1) = "✘"
    r.color := r.bad ? CLR_RED_BK : ""
}

; ---------------------------------------------------------------- CSV tab

ResolveCsv() {
    if A_Args.Length
        p := A_Args[1]
    else {
        SplitPath(A_ScriptName, , , , &nameNoExt)
        p := A_ScriptDir "\" nameNoExt ".csv"
    }
    loop files p                          ; normalize to a full path for the title
        return A_LoopFileFullPath
    return p
}

LoadCsv() {
    if FileExist(CsvPath)
        FileMenu.Enable("&Edit CSV")
    else
        FileMenu.Disable("&Edit CSV")
    if !FileExist(CsvPath) {
        SplitPath(CsvPath, &fileName)
        CsvView.emptyText := fileName " not found. Use File > Open... (Ctrl+O) to select a csv file."
        CsvView.rows := []
        FillView(CsvView, [], false)
        return
    }
    CsvView.emptyText := ""
    try text := FileRead(CsvPath, "UTF-8")
    catch as e {
        MsgBox("Cannot read " CsvPath "`n" e.Message, "DefaultApps", "Iconx")
        return
    }

    ; Groups are keyed by application path (case-insensitive), in order of first appearance
    rows := [], groups := [], groupIds := Map(), groupIds.CaseSense := false
    firstLine := Map(), firstLine.CaseSense := false     ; ext -> csv line of its first occurrence
    for lineNo, line in StrSplit(text, "`n", "`r") {
        t := Trim(line)
        if t = "" || SubStr(t, 1, 1) = "#"
            continue
        f := StrSplit(t, ";", " `t")
        if f.Length >= 2 && f[2] = "EXTENSION"      ; header row
            continue

        r := NewRow()
        r.app  := f[1]
        r.ext  := f.Length >= 2 ? LTrim(f[2], ".") : ""
        r.icon := f.Length >= 3 && f[3] != "" ? f[3] : r.app
        r.idx  := f.Length >= 4 && f[4] != "" ? f[4] : "0"
        if r.app = "" || r.ext = ""
            r.err := "invalid line"
        else if !IsInteger(r.idx)
            r.err := "bad icon index"
        ; Going top to bottom: the first occurrence of an extension wins, later ones are errors
        if r.ext != "" {
            if firstLine.Has(r.ext)
                r.err := r.err != "" ? r.err : "duplicate of line " firstLine[r.ext]
            else
                firstLine[r.ext] := lineNo
        }
        SplitPath(r.app, , , , &appName)
        r.progId := appName "_" r.ext                 ; ProgID scheme: <exe name>_<ext>

        key := r.app != "" ? r.app : "(invalid lines)"
        if !groupIds.Has(key)
            groups.Push(key), groupIds[key] := groups.Length
        r.group := groupIds[key]
        rows.Push(r)
    }

    headers := []
    for path in groups
        headers.Push(GroupHeader(path))
    CsvView.rows := rows
    FillView(CsvView, headers, false)
    InvalidateSystem()                             ; System tab hides csv ProgIDs - rescan it
}

OpenOtherCsv(*) {
    global CsvPath
    SplitPath(CsvPath, , &dir)
    p := FileSelect(3, dir, "Open configuration file", "CSV (*.csv)")
    if p = ""
        return
    CsvPath := p
    G.Title := CsvPath
    if Tabs.Value != 1 {
        Tabs.Value := 1
        OnTab()
    }
    LoadCsv()
}

EditCsv(*) {
    try Run('*edit "' CsvPath '"')
    catch
        Run('notepad.exe "' CsvPath '"')
}

; ---------------------------------------------------------------- System tab

; Applications found in the registry, from three sources (see below).
; Grouped by application name: the same app may come from several sources
; (e.g. Word from RegisteredApplications without exe and from Applications\WINWORD.EXE)
LoadSystem() {
    if SysView.loading {                           ; a reload was requested during the scan
        SysView.pending := true
        return
    }
    SysView.loading := true
    SysView.emptyText := "Loading..."
    SysView.rows := []
    SysView.lv.Delete()
    if Cur = SysView {
        DllCall("UpdateWindow", "Ptr", SysView.lv.Hwnd)  ; show "Loading..." right away
        SB.SetText("  Scanning registry...")
    }

    apps := Map(), apps.CaseSense := false        ; name -> {name, exe, exts: Map(ext -> ProgID)}

    ; ProgIDs created from the csv belong to the CSV tab - don't list them twice
    csvPids := Map(), csvPids.CaseSense := false
    for r in CsvView.rows
        csvPids[r.progId] := 1

    AddApp(name, exe, ext, pid, hint := "") {
        if csvPids.Has(pid)
            return
        if !apps.Has(name) {
            apps[name] := {name: name, exe: exe, hint: hint, exts: Map()}
            apps[name].exts.CaseSense := false
        }
        a := apps[name]
        if a.exe = "" && exe != ""
            a.exe := exe
        if a.hint = "" && hint != ""
            a.hint := hint
        if !a.exts.Has(ext)
            a.exts[ext] := pid
    }

    ; 1) RegisteredApplications -> Capabilities\FileAssociations
    for root in ["HKLM\SOFTWARE\RegisteredApplications"
               , "HKLM\SOFTWARE\WOW6432Node\RegisteredApplications"
               , "HKCU\SOFTWARE\RegisteredApplications"] {
        hive := SubStr(root, 1, 4)
        loop reg root, "V" {
            regName := A_LoopRegName
            capPath := hive "\" RegRead()
            if !KeyExists(capPath) && InStr(root, "WOW6432Node")
                capPath := RegExReplace(capPath, "i)^HKLM\\SOFTWARE\\", "HKLM\SOFTWARE\WOW6432Node\")
            exts := []
            loop reg capPath "\FileAssociations", "V"
                if SubStr(A_LoopRegName, 1, 1) = "."
                    exts.Push([A_LoopRegName, RegRead()])
            if !exts.Length
                continue
            name := AppName(RegRead(capPath, "ApplicationName", ""), &hint)
            if name = ""
                name := regName
            if InStr(name, " (not installed)")        ; stale registration - just noise
                continue
            exe := ""
            for e in exts
                if (exe := ExeFromCommand(RegRead("HKCR\" e[2] "\shell\open\command", "", ""))) != ""
                    break
            for e in exts
                AddApp(name, exe, e[1], e[2], hint)
        }
    }

    ; 2) Classes\Applications\*.exe\SupportedTypes
    for base in ["HKLM\SOFTWARE\Classes\Applications", "HKCU\Software\Classes\Applications"] {
        loop reg base, "K" {
            exeName := A_LoopRegName
            if !(exeName ~= "i)\.exe$")
                continue
            sub := base "\" exeName
            exts := []
            loop reg sub "\SupportedTypes", "V"
                if SubStr(A_LoopRegName, 1, 1) = "."
                    exts.Push(A_LoopRegName)
            if !exts.Length
                continue
            exe := ExeFromCommand(RegRead(sub "\shell\open\command", "", ""))
            if exe = ""                                ; e.g. vlc.exe: no command, but App Paths knows it
                exe := ExeFromAppPaths(exeName)
            name := AppName(RegRead(sub, "FriendlyAppName", ""), &hint)
            if InStr(name, " (not installed)")
                continue
            if name = "" && FileExist(exe)
                name := FileDescription(exe)
            if name = ""
                name := exeName
            for e in exts
                AddApp(name, exe, e, "Applications\" exeName, hint != "" ? hint : exeName)
        }
    }

    ; 3) Default ProgID of every HKCR\.ext, grouped by the exe of its open command.
    ;    Catches apps that only create ProgIDs (e.g. 7-Zip after "Tools > Options > System").
    ;    rundll32/explorer/... open many unrelated types - skipped.
    exeToName := Map(), exeToName.CaseSense := false   ; reuse names of apps found above
    for key, a in apps
        if a.exe != ""
            exeToName[a.exe] := a.name
    skipExes := "i)\\(rundll32|explorer|OpenWith|dllhost)\.exe$"
    loop reg "HKCR", "K" {
        ext := A_LoopRegName
        if SubStr(ext, 1, 1) != "."
            continue
        pid := RegRead("HKCR\" ext, "", "")
        if pid = ""
            continue
        exe := ExeFromCommand(RegRead("HKCR\" pid "\shell\open\command", "", ""))
        if exe = "" || exe ~= skipExes || !FileExist(exe)
            continue
        if !exeToName.Has(exe) {
            name := FileDescription(exe)
            if name = ""
                SplitPath(exe, &name)
            exeToName[exe] := name
        }
        AddApp(exeToName[exe], exe, ext, pid, exe)
    }

    ; Map enumerates keys in order, so groups come sorted by application name;
    ; third-party desktop apps go first; Microsoft and Store (UWP) apps after them
    thirdParty := [], microsoft := []
    for key, a in apps {
        if IsMicrosoftApp(a) || IsUwpApp(a)
            microsoft.Push(a)
        else
            thirdParty.Push(a)
    }
    rows := [], headers := []
    for list in [thirdParty, microsoft]
      for a in list {
        name := a.name
        if IsMicrosoftApp(a) && !(name ~= "i)^Microsoft\b")
            name := "Microsoft " name
        if IsUwpApp(a)
            name .= " (UWP)"
        headers.Push(GroupHeader(a.exe, name))
        for ext, pid in a.exts {
            r := NewRow()
            r.ext := LTrim(ext, "."), r.progId := pid, r.app := a.exe, r.group := headers.Length
            ParseIconLocation(RegRead("HKCR\" pid "\DefaultIcon", "", ""), &file, &idx)
            if file = "" || InStr(file, "%1")
                file := a.exe, idx := 0
            r.icon := file, r.idx := idx
            if !KeyExists("HKCR\" pid)
                r.err := "ProgID not registered"
            rows.Push(r)
        }
    }
    SysView.rows := rows
    SysView.emptyText := "No applications found."
    FillView(SysView, headers, true)               ; groups start collapsed
    SysView.loading := false
    if SysView.pending {
        SysView.pending := false
        InvalidateSystem()
    }
}

; System tab data is outdated: rescan it in the background.
; The scan runs in a timer thread; the GUI stays usable because AHK keeps
; processing messages during the loops (and events may interrupt the scan).
InvalidateSystem() {
    if SysView.loading {
        SysView.pending := true
        return
    }
    SysView.loaded := false
    SetTimer(LoadSystemInBackground, -300)
}

LoadSystemInBackground() {
    if !SysView.loaded && !SysView.loading
        LoadSystem()
}

; Microsoft: CompanyName of the exe (or of the module the app name comes from),
; or a Store package name starting with "Microsoft."
IsMicrosoftApp(a) {
    if a.HasOwnProp("isMs")
        return a.isMs
    for f in [a.exe, a.hint]
        if f != "" && InStr(f, "\") && FileExist(f)
            return a.isMs := InStr(VersionString(f, "CompanyName"), "Microsoft") > 0
    return a.isMs := SubStr(StoreAppId(a), 1, 10) = "Microsoft."
}

; Store (UWP) app: AppX ProgID, exe inside WindowsApps or a Store execution alias (Applications\mspaint.exe)
IsUwpApp(a) {
    if a.HasOwnProp("isUwp")
        return a.isUwp
    ; a Store AppUserModelID is "<PackageFamilyName>!<AppId>"; Edge has a plain "MSEdge" one
    return a.isUwp := InStr(StoreAppId(a), "!") || InStr(a.exe, "\WindowsApps\")
        || (a.hint != "" && !InStr(a.hint, "\") && FileExist(EnvGet("LOCALAPPDATA") "\Microsoft\WindowsApps\" a.hint))
}

; AppUserModelID of the first ProgID, e.g. "Microsoft.Windows.Photos_8wekyb3d8bbwe!App"
StoreAppId(a) {
    for ext, pid in a.exts
        return RegRead("HKCR\" pid "\Application", "AppUserModelID", "")
    return ""
}

; "C:\x\app.exe,1" / "%SystemRoot%\x.dll,-123" / "C:\x\app.exe" -> file + index
ParseIconLocation(s, &file, &idx) {
    s := Trim(s), idx := 0
    if RegExMatch(s, "^(.*?),\s*(-?\d+)$", &m)
        s := m[1], idx := Integer(m[2])
    file := ExpandEnv(Trim(s, " `""))
}

ExeFromCommand(cmd) {
    cmd := ExpandEnv(Trim(cmd))
    if cmd = ""
        return ""
    if SubStr(cmd, 1, 1) = '"'
        return (p := InStr(cmd, '"', , 2)) ? SubStr(cmd, 2, p - 2) : ""
    if p := InStr(cmd, ".exe")
        return SubStr(cmd, 1, p + 3)
    return StrSplit(cmd, " ")[1]
}

ExeFromAppPaths(exeName) {
    for root in ["HKCU", "HKLM"] {
        exe := ExpandEnv(Trim(RegRead(root "\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\" exeName, "", ""), " `""))
        if exe != "" && FileExist(exe)
            return exe
    }
    return ""
}

ExpandEnv(s) {
    if !InStr(s, "%")
        return s
    buf := Buffer(65536)
    return DllCall("ExpandEnvironmentStringsW", "Str", s, "Ptr", buf, "UInt", 32768) ? StrGet(buf) : s
}

; Application name; a reference to a file that no longer exists
; ("@%ProgramFiles%\Windows NT\Accessories\WORDPAD.EXE,-57344") -> "WORDPAD.EXE (not installed)"
; file - the module the name was taken from (used to detect Microsoft apps without an exe)
AppName(s, &file := "") {
    file := ""
    if SubStr(s, 1, 1) = "@" && !InStr(s, "@{")
        file := ExpandEnv(RegExReplace(SubStr(s, 2), ",\s*-?\d+$"))
    name := ResolveIndirect(s)
    if SubStr(name, 1, 1) != "@"
        return name
    SplitPath(file, &fileName)
    return fileName (FileExist(file) ? "" : " (not installed)")
}

; "@{...}" / "@%SystemRoot%\x.dll,-123" -> real string
ResolveIndirect(s) {
    if SubStr(s, 1, 1) != "@"
        return s
    buf := Buffer(4096)
    return DllCall("shlwapi\SHLoadIndirectString", "Str", s, "Ptr", buf, "UInt", 2048, "Ptr", 0) = 0 ? StrGet(buf) : s
}

KeyExists(key) {
    ; predefined HKEYs are sign-extended on x64 (0xFFFFFFFF80000000 ...)
    static roots := Map("HKCR", -2147483648, "HKCU", -2147483647, "HKLM", -2147483646)
    p := InStr(key, "\")
    root := p ? SubStr(key, 1, p - 1) : key
    if !roots.Has(root)
        return false
    h := 0
    if DllCall("advapi32\RegOpenKeyExW", "Ptr", roots[root], "Str", p ? SubStr(key, p + 1) : ""
        , "UInt", 0, "UInt", 0x20119, "Ptr*", &h) != 0       ; KEY_READ | KEY_WOW64_64KEY
        return false
    DllCall("advapi32\RegCloseKey", "Ptr", h)
    return true
}

; ---------------------------------------------------------------- Group headers / version info

; "IrfanView 64-bit v4.76  -  D:\soft\IrfanView\i_view64.exe"; name overrides FileDescription
GroupHeader(path, name := "") {
    ver := ""
    if path != "" && FileExist(path) {
        if name = ""
            name := FileDescription(path)
        ver := ShortVersion(path)
    }
    title := Trim(name (ver != "" ? " v" ver : ""))
    if path = ""
        return title != "" ? title : "(unknown)"
    return title != "" ? title "  -  " path : path
}

FileDescription(path) => VersionString(path, "FileDescription")

; A string from the exe version resource (own languages first, then common fallbacks)
VersionString(path, field) {
    size := DllCall("version\GetFileVersionInfoSizeW", "Str", path, "Ptr", 0, "UInt")
    if !size
        return ""
    buf := Buffer(size)
    if !DllCall("version\GetFileVersionInfoW", "Str", path, "UInt", 0, "UInt", size, "Ptr", buf)
        return ""
    langs := [], p := 0, len := 0
    if DllCall("version\VerQueryValueW", "Ptr", buf, "Str", "\VarFileInfo\Translation", "Ptr*", &p, "UInt*", &len) && len >= 4
        loop len // 4
            langs.Push(Format("{:04x}{:04x}", NumGet(p, (A_Index - 1) * 4, "UShort"), NumGet(p, (A_Index - 1) * 4 + 2, "UShort")))
    langs.Push("040904b0", "040904e4", "041904b0")
    for lang in langs
        if DllCall("version\VerQueryValueW", "Ptr", buf, "Str", "\StringFileInfo\" lang "\" field, "Ptr*", &p, "UInt*", &len) && len
            return Trim(StrGet(p, "UTF-16"))
    return ""
}

; "5.0.3.0" -> "5.0.3", "1.0.0.0" -> "1"; empty if there is no version resource
ShortVersion(path) {
    try v := FileGetVersion(path)
    catch
        return ""
    if RegExMatch(v, "^[0.]*$")
        return ""
    return RegExReplace(v, "(\.0)+$")
}

; Same semantics as DefaultIcon: idx >= 0 is an icon index, idx < 0 is a resource ID
AddIcon(il, file, idx) {
    h := 0
    if !DllCall("shell32\ExtractIconExW", "Str", file, "Int", idx, "Ptr", 0, "Ptr*", &h, "UInt", 1, "UInt") || !h
        return 0
    n := DllCall("comctl32\ImageList_ReplaceIcon", "Ptr", il, "Int", -1, "Ptr", h, "Int") + 1
    DllCall("DestroyIcon", "Ptr", h)
    return n                                     ; 1-based icon number, 0 on failure
}

; ---------------------------------------------------------------- SetUserFTA location

; Search order: PATH -> next to the script -> TEMP
FindFta() {
    dirs := []
    for d in StrSplit(EnvGet("PATH"), ";")
        if (d := Trim(d, " `t`"")) != ""
            dirs.Push(d)
    dirs.Push(A_ScriptDir, A_Temp)
    for d in dirs {
        p := RTrim(d, "\") "\SetUserFTA.exe"
        ; skip ourselves in case this script is compiled as SetUserFTA.exe
        if FileExist(p) && !InStr(FileExist(p), "D") && p != A_ScriptFullPath
            return p
    }
    return ""
}

SetFta(p) {
    global FtaPath := p
    ver := ""
    if p != ""
        try ver := FileGetVersion(p)
    EdFta.Value := p = "" ? "SetUserFTA.exe not found - press Download" : p (ver != "" ? "  (" ver ")" : "")
    BtnDl.Enabled := p = ""
    UpdateSB()
}

BrowseFta(*) {
    p := FileSelect(3, , "Locate SetUserFTA.exe", "Programs (*.exe)")
    if p != ""
        SetFta(p)
}

DownloadAndSet(*) {
    zip := A_Temp "\SetUserFTA.zip"
    SB.SetText("  Downloading " FTA_URL " ...")
    try Download(FTA_URL, zip)
    catch as e {
        MsgBox("Download failed:`n" e.Message "`n`nTry manually: " FTA_URL, "DefaultApps", "Iconx")
        return UpdateSB()
    }
    RunWait('tar -xf "' zip '" -C "' A_Temp '"', , "Hide")
    exe := A_Temp "\SetUserFTA.exe"
    if !FileExist(exe)
        MsgBox("Extraction failed: SetUserFTA.exe not found in " A_Temp, "DefaultApps", "Iconx")
    else
        SetFta(exe)
    UpdateSB()
}

; ---------------------------------------------------------------- Marks / status bar

UpdateSB() {
    applied := bad := checked := 0
    for r in Cur.rows {
        if r.bad
            bad++
        else if r.status = "✔ applied"
            applied++
    }
    row := 0
    while row := Cur.lv.GetNext(row, "C")
        checked++
    if checked && FtaPath != ""
        MB.Enable("&Apply")
    else
        MB.Disable("&Apply")
    SB.SetText(Format("  {} rows   |   {} applied   |   {} errors   |   {} checked"
        , Cur.rows.Length, applied, bad, checked))
}

CheckRows(mode) {
    for i, r in Cur.rows {
        on := mode = "all" || (mode = "new" && !r.bad && r.status != "✔ applied")
        Cur.lv.Modify(i, on ? "Check" : "-Check")
    }
    UpdateSB()
}

CheckGroup(v, gid, on) {
    for i, r in v.rows
        if r.group = gid
            v.lv.Modify(i, on ? "Check" : "-Check")
    UpdateSB()
}

; If any selected row is unchecked - check all selected, otherwise uncheck them
ToggleSelected() {
    sel := [], allChecked := true, row := 0
    while row := Cur.lv.GetNext(row) {
        sel.Push(row)
        if !IsChecked(Cur.lv, row)
            allChecked := false
    }
    for row in sel
        Cur.lv.Modify(row, allChecked ? "-Check" : "Check")
    UpdateSB()
}

; LVM_GETITEMSTATE with LVIS_STATEIMAGEMASK: state image 2 = checked
IsChecked(lv, row) => (SendMessage(0x102C, row - 1, 0xF000, lv) >> 12) = 2

LvFocused(*) {
    try return WinActive("ahk_id " G.Hwnd) && ControlGetFocus("ahk_id " G.Hwnd) = Cur.lv.Hwnd
    return false
}

; ---------------------------------------------------------------- Actions

ApplyChecked(*) {
    v := Cur
    if !FileExist(FtaPath)
        return MsgBox("SetUserFTA.exe not found.", "DefaultApps", "Icon!")
    list := [], skipped := 0, row := 0
    while row := v.lv.GetNext(row, "C") {
        ; rows that failed in SetUserFTA itself may be retried, other errors are skipped
        if v.rows[row].bad && !v.rows[row].tried
            skipped++
        else
            list.Push(row)
    }
    if !list.Length
        return MsgBox("Nothing to apply." (skipped ? "`n" skipped " checked row(s) with errors skipped." : "")
            , "DefaultApps", "Iconi")
    msg := "Apply " list.Length " file association(s)?"
        . (skipped ? "`n`n" skipped " checked row(s) with errors will be skipped." : "")
    if MsgBox(msg, "DefaultApps", "OKCancel Icon? Owner" G.Hwnd) != "OK"
        return

    G.Opt("+Disabled")
    SB.SetText("  Applying " list.Length " association(s)...")

    ; 1) register own ProgIDs (csv only), 2) build a config file, 3) run SetUserFTA once
    cfg := A_Temp "\SetUserFTA_apply.txt"
    lines := ""
    for row in list {
        r := v.rows[row]
        try {
            if v.kind = "csv"
                RegisterProgId(r)
            lines .= "." r.ext ", " r.progId "`r`n"
        }
        catch as e
            r.err := "registry: " e.Message
    }
    if lines != "" {
        try FileDelete(cfg)
        FileAppend(lines, cfg, "UTF-8-RAW")
        ; SetUserFTA Personal Edition waits for a key press without this value
        RegWrite(1, "REG_DWORD", "HKCU\Software\Kolbicz IT\SetUserFTA", "RunCount")
        RunWait('"' FtaPath '" "' cfg '"', , "Hide")
        try FileDelete(cfg)
    }
    DllCall("shell32\SHChangeNotify", "Int", 0x08000000, "UInt", 0x1000, "Ptr", 0, "Ptr", 0)  ; SHCNE_ASSOCCHANGED, SHCNF_FLUSH

    for row in list {
        r := v.rows[row]
        r.tried := true
        EvalStatus(v, r)
        v.lv.Modify(row, (r.bad ? "" : "-Check") " Col" v.colCurrent, r.currentText, r.status)
    }
    ; the other tab shows the same extensions - reload it when it is opened next time
    if v = CsvView
        InvalidateSystem()
    else
        CsvView.loaded := false
    G.Opt("-Disabled")
    v.lv.Redraw()
    UpdateSB()
}

RegisterProgId(r) {
    cls := "HKCU\Software\Classes\"
    RegWrite('"' r.app '" "%1"', "REG_SZ", cls r.progId "\shell\open\command")
    RegWrite(r.icon "," r.idx, "REG_SZ", cls r.progId "\DefaultIcon")
    RegWrite("", "REG_SZ", cls "." r.ext "\OpenWithProgids", r.progId)
}

; Saves current UserChoice of every extension of the active tab in SetUserFTA config format
BackupCurrent(*) {
    name := "DefaultApps_backup_" FormatTime(, "yyyyMMdd_HHmmss") ".txt"
    file := FileSelect("S16", A_ScriptDir "\" name, "Save current associations", "Text (*.txt)")
    if file = ""
        return
    out := "# Current associations, " FormatTime(, "yyyy-MM-dd HH:mm") "`r`n"
        . "# Restore: SetUserFTA.exe <this file>`r`n"
    seen := Map(), seen.CaseSense := false
    for r in Cur.rows {
        if r.ext = "" || seen.Has(r.ext)
            continue
        seen[r.ext] := 1
        pid := RegRead(USERCHOICE "." r.ext "\UserChoice", "ProgId", "")
        out .= pid != "" ? "." r.ext ", " pid "`r`n" : "# ." r.ext " - not set`r`n"
    }
    try FileDelete(file)
    FileAppend(out, file, "UTF-8-RAW")
    SB.SetText("  Saved: " file)
}

OnLvMenu(v, lv, item, isRightClick, x, y) {
    if (col := HeaderColumnAt(lv)) != -2 {
        ShowHeaderMenu(v, col + 1, x, y)
        return
    }
    if !item || item > v.rows.Length
        return
    r := v.rows[item]
    m := Menu()
    m.Add("Check group", (*) => CheckGroup(v, r.group, true))
    m.Add("Uncheck group", (*) => CheckGroup(v, r.group, false))
    m.Add()
    m.Add("Show exe in Explorer", (*) => ShowInExplorer(r.app))
    m.Add("Show icon file in Explorer", (*) => ShowInExplorer(r.icon))
    if r.app = "" || !FileExist(r.app)
        m.Disable("Show exe in Explorer")
    if r.icon = "" || !FileExist(r.icon)
        m.Disable("Show icon file in Explorer")
    m.Show(x, y)
}

; Column under the mouse on the ListView header: 0-based index, -1 = empty header area, -2 = not on header
HeaderColumnAt(lv) {
    hdr := SendMessage(0x101F, 0, 0, lv)                   ; LVM_GETHEADER
    pt := Buffer(8), rc := Buffer(16)
    DllCall("GetCursorPos", "Ptr", pt)
    DllCall("ScreenToClient", "Ptr", hdr, "Ptr", pt)
    DllCall("GetClientRect", "Ptr", hdr, "Ptr", rc)
    x := NumGet(pt, 0, "Int"), y := NumGet(pt, 4, "Int")
    if y < 0 || y >= NumGet(rc, 12, "Int") || x < 0 || x >= NumGet(rc, 8, "Int")
        return -2
    hti := Buffer(16, 0)                                   ; HDHITTESTINFO
    NumPut("Int", x, "Int", y, hti)
    return SendMessage(0x1206, 0, hti, hdr)                ; HDM_HITTEST
}

ShowHeaderMenu(v, col, x, y) {
    m := Menu()
    m.Add("Size column to fit", (*) => SizeColumn(v, col))
    m.Add("Size all columns to fit", (*) => SizeAllColumns(v))
    if col < 1
        m.Disable("Size column to fit")
    m.Show(x, y)
}

; AutoHdr on the last column would stretch it to the right edge, so size it by content and header text
SizeColumn(v, col) {
    if col < v.cols
        return v.lv.ModifyCol(col, "AutoHdr")
    v.lv.ModifyCol(col, "Auto")
    w := SendMessage(0x101D, col - 1, 0, v.lv)                         ; LVM_GETCOLUMNWIDTH
    hw := SendMessage(0x1057, 0, StrPtr(v.colNames[col]), v.lv) + 16   ; LVM_GETSTRINGWIDTHW + padding
    if hw > w
        SendMessage(0x101E, col - 1, hw, v.lv)                         ; LVM_SETCOLUMNWIDTH
}

SizeAllColumns(v) {
    loop v.cols
        SizeColumn(v, A_Index)
    v.minFit := SendMessage(0x101D, 1, 0, v.lv)            ; LVM_GETCOLUMNWIDTH
    FitCol(v)
}

ShowInExplorer(p) => Run('explorer.exe /select,"' p '"')

OnSize(gui, minMax, w, h) {
    if minMax = -1
        return
    Tabs.Move(, , w - 20)
    SB.GetPos(, , , &sh)
    for v in [CsvView, SysView] {
        v.lv.GetPos(, &ly)
        v.lv.Move(, , w - 20, h - ly - sh - 8)
        FitCol(v)
    }
}

; ---------------------------------------------------------------- Menu / ListView helpers

; Sets MFT_RIGHTJUSTIFY on a top-level menu bar item (0-based position)
MenuBarRightJustify(mb, pos) {
    static size := A_PtrSize = 8 ? 80 : 48                 ; MENUITEMINFOW
    mii := Buffer(size, 0)
    NumPut("UInt", size, mii, 0)
    NumPut("UInt", 0x100, mii, 4)                          ; MIIM_FTYPE
    DllCall("GetMenuItemInfoW", "Ptr", mb.Handle, "UInt", pos, "Int", true, "Ptr", mii)
    NumPut("UInt", NumGet(mii, 8, "UInt") | 0x4000, mii, 8) ; MFT_RIGHTJUSTIFY
    DllCall("SetMenuItemInfoW", "Ptr", mb.Handle, "UInt", pos, "Int", true, "Ptr", mii)
    DllCall("DrawMenuBar", "Ptr", G.Hwnd)
}

; Row background: red = error; selected rows keep normal highlight
OnLvCustomDraw(v, lv, lParam) {
    static oStage := A_PtrSize = 8 ? 24 : 12
    static oItem  := A_PtrSize = 8 ? 56 : 36
    static oBk    := A_PtrSize = 8 ? 84 : 52
    static oType  := A_PtrSize = 8 ? 92 : 60
    stage := NumGet(lParam, oStage, "UInt")
    if stage = 0x1                                    ; CDDS_PREPAINT
        return 0x20                                   ; CDRF_NOTIFYITEMDRAW
    if stage != 0x10001                               ; CDDS_ITEMPREPAINT
        return 0
    if NumGet(lParam, oType, "UInt")                  ; LVCDI_GROUP: skip group headers
        return 0
    row := NumGet(lParam, oItem, "UPtr") + 1
    if row > v.rows.Length || v.rows[row].color = ""
        return 0
    if SendMessage(0x102C, row - 1, 0x2, lv) & 0x2    ; LVM_GETITEMSTATE, LVIS_SELECTED
        return 0
    NumPut("UInt", v.rows[row].color, lParam, oBk)
    return 0x2                                        ; CDRF_NEWFONT
}

; Text shown in the middle of an empty ListView
OnLvEmptyMarkup(v, lv, lParam) {
    static oFlags := A_PtrSize = 8 ? 24 : 12               ; NMLVEMPTYMARKUP.dwFlags
    if v.emptyText = ""
        return false
    NumPut("UInt", 1, lParam, oFlags)                      ; EMF_CENTERED
    StrPut(v.emptyText, lParam + oFlags + 4, 2084, "UTF-16")
    return true
}

LV_EnableGroups(lv, on) => SendMessage(0x109D, on, 0, lv)     ; LVM_ENABLEGROUPVIEW
LV_RemoveAllGroups(lv) => SendMessage(0x10A0, 0, 0, lv)       ; LVM_REMOVEALLGROUPS

LV_InsertGroup(lv, id, header, collapsed := false) {
    static size   := A_PtrSize = 8 ? 152 : 96             ; LVGROUP
    static oId    := A_PtrSize = 8 ? 36 : 24
    static oState := A_PtrSize = 8 ? 44 : 32
    g := Buffer(size, 0)
    NumPut("UInt", size, g, 0)
    NumPut("UInt", 0x1 | 0x4 | 0x10, g, 4)                 ; LVGF_HEADER | LVGF_STATE | LVGF_GROUPID
    NumPut("Ptr", StrPtr(header), g, 8)
    NumPut("Int", id, g, oId)
    NumPut("UInt", 0x8 | 0x1, g, oState - 4)               ; stateMask = LVGS_COLLAPSIBLE | LVGS_COLLAPSED
    NumPut("UInt", 0x8 | (collapsed ? 0x1 : 0), g, oState) ; state
    return SendMessage(0x1091, -1, g, lv)                  ; LVM_INSERTGROUP
}

SetAllGroups(v, collapsed) {
    seen := Map()
    for r in v.rows
        if !seen.Has(r.group)
            seen[r.group] := LV_SetGroupCollapsed(v.lv, r.group, collapsed)
}

LV_SetGroupCollapsed(lv, id, collapsed) {
    static size   := A_PtrSize = 8 ? 152 : 96             ; LVGROUP
    static oState := A_PtrSize = 8 ? 44 : 32
    g := Buffer(size, 0)
    NumPut("UInt", size, g, 0)
    NumPut("UInt", 0x4, g, 4)                              ; LVGF_STATE
    NumPut("UInt", 0x1, g, oState - 4)                     ; stateMask = LVGS_COLLAPSED
    NumPut("UInt", collapsed ? 0x1 : 0, g, oState)
    return SendMessage(0x1093, id, g, lv)                  ; LVM_SETGROUPINFO
}

LV_SetItemGroup(lv, row, id) {
    static size   := A_PtrSize = 8 ? 88 : 60               ; LVITEM
    static oGroup := A_PtrSize = 8 ? 52 : 40
    it := Buffer(size, 0)
    NumPut("UInt", 0x100, it, 0)                           ; LVIF_GROUPID
    NumPut("Int", row - 1, it, 4)
    NumPut("Int", id, it, oGroup)
    return SendMessage(0x104C, 0, it, lv)                  ; LVM_SETITEMW
}
