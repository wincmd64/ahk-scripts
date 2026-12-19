/*
    File Association Manager

    Applies per-user file associations via SetUserFTA.exe. No admin rights required.

    System apps  (default) Installed applications found in the registry: RegisteredApplications,
                 Classes\Applications\*.exe\SupportedTypes, default ProgIDs of HKCR\.ext
                 and the current user choices (UserChoice).
                 Third-party apps first, Microsoft and Store (UWP) apps after them,
                 "Other system defaults" (types no app declares) at the end.
                 Click a group header, press Space and Apply to make an app the default.
    CSV          File > Open CSV (or a csv passed as the first argument): portable apps,
                 grouped by exe. For each line a ProgID "<exe name>_<ext>" is registered
                 in HKCU\Software\Classes.
                 Paths may be relative to the csv folder (IrfanView\i_view64.exe) or use %VARS%.

    Command line:
      DefaultApps.exe                        DefaultApps.csv next to the exe if it exists, else system apps
      DefaultApps.exe <file.csv>             open a csv
      DefaultApps.exe /export [folder|file]  no window: export system apps and exit
                                             (default: next to the exe, named by computer and user)

    SetUserFTA.exe is looked up in PATH, next to the script and in TEMP;
    "Download" gets it from setuserfta.com into TEMP.

    NOTE: .pdf (and http/https protocols) cannot be set this way where the
    UCPD.sys driver is active (Windows updates since 2024, not on every build):
    only Microsoft-signed programs may write their UserChoice. Rows are marked
    "protected" only if the UCPD service is present and not disabled.
*/

#Requires AutoHotkey v2.0
#SingleInstance Off
#NoTrayIcon

FTA_URL    := "https://setuserfta.com/SetUserFTA.zip"
CLR_RED_BK := 0xD8D8FF     ; BGR
USERCHOICE := "HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts\"
UCPD_EXTS  := "pdf"        ; extensions protected by UCPD.sys
; hosts that run many unrelated apps: never group or merge by them
; (LaunchWinApp.exe starts packaged apps, e.g. Notepads from the Store)
SHARED_HOSTS := "i)\\(rundll32|explorer|OpenWith|dllhost|LaunchWinApp)\.exe$"
CSV_COLS   := ["Status", "Ext", "Icon file", "#", "Current ProgID"]
SYS_COLS   := ["Status", "Ext", "ProgID", "Current ProgID"]
; Column widths: Status and Ext fit their content up to a limit, "#" fits its content;
; the free width is split equally between column 3 (Icon file / ProgID) and the last one (Current ProgID)
MAX_COL_W  := Map("Status", 150, "Ext", 90)

FtaPath  := ""
CsvPath  := ""
LastUndo := []             ; [ext, previous UserChoice ProgID] of the last Apply

; The only view: rows of the system apps ("sys") or of a csv file ("csv")
; all - every loaded row, rows - rows shown in the ListView (matching the filter)
V := {kind: "", cols: [], all: [], rows: [], headers: [], collapsed: false
    , loading: false, gen: 0, bulk: false, emptyText: ""}

; ---------------------------------------------------------------- GUI
G := Gui("+Resize +MinSize700x300", "DefaultApps")
G.SetFont("s9", "Segoe UI")
G.MarginX := 10, G.MarginY := 10

EdFta     := G.AddEdit("xm ym w340 ReadOnly")
BtnBrowse := G.AddButton("x+5 ym-1 w30 h24", "...")
BtnDl     := G.AddButton("x+5 ym-1 w80 h24", "Download")
FilterEd  := G.AddEdit("x+15 ym w245")
SendMessage(0x1501, 1, StrPtr("Filter"), FilterEd)     ; EM_SETCUEBANNER

; LV0x10000 = LVS_EX_DOUBLEBUFFER: no flicker / blank areas while resizing
LV := G.AddListView("xm y+10 w760 r28 Checked NoSort NoSortHdr LV0x10000", SYS_COLS)
SB := G.AddStatusBar()

BtnBrowse.OnEvent("Click", BrowseFta)
BtnDl.OnEvent("Click", DownloadAndSet)
FilterEd.OnEvent("Change", (*) => SetTimer(Render, -250))   ; re-render after typing pauses
LV.OnEvent("ItemCheck", OnItemCheck)
LV.OnEvent("ContextMenu", OnLvMenu)
LV.OnNotify(-12, OnLvCustomDraw)          ; NM_CUSTOMDRAW
LV.OnNotify(-187, OnLvEmptyMarkup)        ; LVN_GETEMPTYMARKUP
G.OnEvent("Size", OnSize)
G.OnEvent("Close", (*) => ExitApp())

; ---------------------------------------------------------------- Menu bar
FileMenu := Menu()
FileMenu.Add("&Open CSV...`tCtrl+O", OpenCsv)
FileMenu.Add("&Refresh`tF5", (*) => Refresh())
FileMenu.Add()
FileMenu.Add("E&xport...", ExportRows)
FileMenu.Add("&Undo last Apply", UndoLastApply)
FileMenu.Add("Open &Default apps", (*) => Run("ms-settings:defaultapps"))
FileMenu.Add()
FileMenu.Add("&Exit", (*) => ExitApp())

MarkMenu := Menu()
MarkMenu.Add("Check &selected`tSpace", (*) => ToggleSelected())
MarkMenu.Add()
MarkMenu.Add("Check &not applied", (*) => CheckRows("new"))
MarkMenu.Add("Check &all", (*) => CheckRows("all"))
MarkMenu.Add("&Uncheck all", (*) => CheckRows("none"))

ViewMenu := Menu()
ViewMenu.Add("&System apps", (*) => V.kind = "sys" ? 0 : LoadSystem())
ViewMenu.Add()
ViewMenu.Add("&Expand all groups", (*) => SetAllGroups(false))
ViewMenu.Add("&Collapse all groups", (*) => SetAllGroups(true))

MB := MenuBar()
MB.Add("&File", FileMenu)
MB.Add("&Mark", MarkMenu)
MB.Add("&View", ViewMenu)
MB.Add("&Apply", ApplyChecked)
G.MenuBar := MB
MenuBarRightJustify(MB, 3)        ; push "Apply" to the right edge
FileMenu.Disable("&Undo last Apply")

HotIfWinActive("ahk_id " G.Hwnd)
Hotkey("F5", (*) => Refresh())
Hotkey("^o", OpenCsv)
HotIfWinActive()

; Esc in the filter field clears it
HotIf((*) => WinActive("ahk_id " G.Hwnd) && ControlGetFocus("ahk_id " G.Hwnd) = FilterEd.Hwnd)
Hotkey("Esc", (*) => (FilterEd.Value := "", Render()))
HotIf()

; Space toggles all selected rows (native Space toggles only the focused one)
HotIf(LvFocused)
Hotkey("Space", (*) => ToggleSelected())
Hotkey("^c", (*) => CopySelected())
HotIf()

SetFta(FindFta())
; DefaultApps.exe /export [folder or file] - no window: scan system apps, write the export, exit.
; Exit code: 0 - ok, 1 - the file could not be written
if A_Args.Length && A_Args[1] = "/export" {
    target := A_Args.Length >= 2 ? A_Args[2] : A_ScriptDir
    if InStr(FileExist(target), "D") || SubStr(target, -1) = "\"
        target := RTrim(target, "\") "\" ExportFileName()
    SetMode("sys")
    LoadSystem()
    ExitApp(WriteExport(target) ? 0 : 1)
}

; a csv given on the command line, or <script/exe name>.csv next to it, opens in CSV mode
SplitPath(A_ScriptName, , , , &selfName)
defCsv := A_ScriptDir "\" selfName ".csv"
if A_Args.Length || FileExist(defCsv) {
    LoadCsv(A_Args.Length ? A_Args[1] : defCsv)
    G.Show()
} else {
    SetMode("sys")
    V.emptyText := "Loading..."
    G.Show()
    SetTimer(LoadSystem, -50)       ; let the window appear before the scan
}
LV.Focus()                          ; otherwise the read-only path field gets focus with all text selected


; ---------------------------------------------------------------- View

; Switches the ListView columns, menu check mark and window title
SetMode(kind) {
    if V.kind != kind {
        V.kind := kind
        V.cols := kind = "csv" ? CSV_COLS : SYS_COLS
        V.all := [], V.rows := []
        LV.Delete()
        LV_RemoveAllGroups(LV)
        while LV.GetCount("Column")
            LV.DeleteCol(1)
        for i, name in V.cols
            LV.InsertCol(i, , name)
    }
    if kind = "sys"
        ViewMenu.Check("&System apps")
    else
        ViewMenu.Uncheck("&System apps")
    G.Title := kind = "csv" ? CsvPath : "DefaultApps"
}

Refresh() => V.kind = "csv" ? LoadCsv(CsvPath) : LoadSystem()

NewRow() {
    return {app: "", ext: "", icon: "", idx: 0, progId: "", group: 0, err: "", iconOk: false
        , tried: false, current: "", currentText: "", status: "", bad: false, ok: false, color: ""}
}

; Called after loading: icons, statuses and default checks for all rows, then Render()
FillView(rows, headers, collapsed) {
    V.all := rows, V.headers := headers, V.collapsed := collapsed
    il := IL_Create(rows.Length + 1, 1, false)
    IL_Add(il, "shell32.dll", 1)                      ; placeholder for missing icons
    if old := LV.SetImageList(il, 1)
        IL_Destroy(old)
    csv := V.kind = "csv"
    cache := Map(), cache.CaseSense := false
    for r in rows {
        num := 0
        if r.err = "" && r.icon != "" && FileExist(r.icon) {
            key := r.icon "|" r.idx
            if !cache.Has(key)
                cache[key] := AddIcon(il, r.icon, r.idx)
            num := cache[key]
        }
        r.iconOk := num > 0
        r.iconNum := num ? num : 1
        EvalStatus(r)
        r.checked := csv && !r.bad && !r.ok
    }
    Render(true)
}

; Shows the rows of V.all that match the filter (status, ext, ProgID, icon, current, group title)
Render(sizeColumns := false) {
    flt := Trim(FilterEd.Value)
    V.rows := [], counts := Map()
    for r in V.all {
        if flt = "" || InStr(r.status " ." r.ext " " r.progId " " r.icon " " r.currentText " " V.headers[r.group], flt) {
            V.rows.Push(r)
            counts[r.group] := (counts.Has(r.group) ? counts[r.group] : 0) + 1
        }
    }
    V.bulk := true
    LV.Opt("-Redraw")
    LV.Delete()
    LV_RemoveAllGroups(LV)
    LV_ResetEmptyText(LV)
    collapsed := V.collapsed && flt = ""              ; show matches expanded
    for id, header in V.headers
        if counts.Has(id)
            LV_InsertGroup(LV, id, header "  (" counts[id] ")", collapsed)
    LV_EnableGroups(LV, true)
    csv := V.kind = "csv"
    for r in V.rows {
        opt := "Icon" r.iconNum (r.checked ? " Check" : "")
        ext := r.ext != "" ? "." r.ext : ""
        if csv
            row := LV.Add(opt, r.status, ext, r.icon, r.idx, r.currentText)
        else
            row := LV.Add(opt, r.status, ext, r.progId, r.currentText)
        LV_SetItemGroup(LV, row, r.group)
    }
    if sizeColumns
        SizeAllColumns()
    LV.Opt("+Redraw")
    FitCol()                    ; again: the vertical scrollbar appears only after redraw is back on
    V.bulk := false
    UpdateSB()
}

; Updates status / current ProgID / check of the shown rows from their row objects
UpdateShown() {
    last := V.cols.Length
    V.bulk := true
    for i, r in V.rows {
        LV.Modify(i, r.checked ? "Check" : "-Check", r.status)
        LV.Modify(i, "Col" last, r.currentText)
    }
    V.bulk := false
    LV.Redraw()
    UpdateSB()
}

; Keeps row objects in sync with checkboxes (also clicks and Space)
OnItemCheck(ctrl, item, checked) {
    if item && item <= V.rows.Length
        V.rows[item].checked := checked
    if !V.bulk
        UpdateSB()
}

; Splits the free width between the flexible columns, so there is no horizontal scrollbar
FitCol() {
    flex := [3, V.cols.Length]
    rc := Buffer(16)
    DllCall("GetClientRect", "Ptr", LV.Hwnd, "Ptr", rc)
    fixed := 0
    loop V.cols.Length
        if A_Index != flex[1] && A_Index != flex[2]
            fixed += SendMessage(0x101D, A_Index - 1, 0, LV)           ; LVM_GETCOLUMNWIDTH
    w := Max((NumGet(rc, 8, "Int") - fixed) // 2, 60)
    for col in flex
        SendMessage(0x101E, col - 1, w, LV)                            ; LVM_SETCOLUMNWIDTH
}

; Fits a column to its content and header; Status / Ext are limited by MAX_COL_W
SizeColumn(col) {
    LV.ModifyCol(col, "Auto")
    w := SendMessage(0x101D, col - 1, 0, LV)                           ; LVM_GETCOLUMNWIDTH
    hw := SendMessage(0x1057, 0, StrPtr(V.cols[col]), LV) + 16         ; LVM_GETSTRINGWIDTHW + padding
    w := Max(w, hw)
    if MAX_COL_W.Has(V.cols[col])
        w := Min(w, Round(MAX_COL_W[V.cols[col]] * A_ScreenDPI / 96))
    SendMessage(0x101E, col - 1, w, LV)                                ; LVM_SETCOLUMNWIDTH
}

SizeAllColumns() {
    loop V.cols.Length
        SizeColumn(A_Index)
    FitCol()
}

EvalStatus(r) {
    r.current := r.ext != "" ? RegRead(USERCHOICE "." r.ext "\UserChoice", "ProgId", "") : ""
    r.currentText := r.current
    ; No UserChoice: show the system default and where it comes from
    ; (HKCU\Software\Classes has priority over HKLM\Software\Classes, together they make HKCR)
    fb := ""
    if r.current = "" && r.ext != "" {
        for root in ["HKCU", "HKLM"]
            if (fb := RegRead(root "\Software\Classes\." r.ext, "", "")) != "" {
                r.currentText := root ": " fb
                break
            }
    }
    csv := V.kind = "csv"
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
    else if r.current != "" && r.app != "" && ExeOfProgId(r.current) = r.app
        r.status := "✔ applied"                   ; another ProgID of the same exe (e.g. json_auto_file)
    else if r.current = "" && fb = r.progId      ; no user choice, but the system default is this app
        r.status := "✔ default"
    else if r.current = "" && fb != "" && r.app != "" && ExeOfProgId(fb) = r.app
        r.status := "✔ default"                   ; system default is another ProgID of the same exe (.log -> txtfile)
    else if InStr("," UCPD_EXTS ",", "," r.ext ",") && UcpdActive()
        r.status := "✘ protected"
    else if r.tried
        r.status := "✘ not applied by SetUserFTA"
    else
        r.status := ""
    r.bad := SubStr(r.status, 1, 1) = "✘"
    r.ok  := SubStr(r.status, 1, 1) = "✔"
    r.color := r.bad ? CLR_RED_BK : ""
}

; UCPD.sys (User Choice Protection Driver) is installed and not disabled (Start 4 = disabled)
UcpdActive() {
    static active := ""
    if active = ""
        active := RegRead("HKLM\SYSTEM\CurrentControlSet\Services\UCPD", "Start", 4) != 4
    return active
}

; Re-reads Current ProgID / Status of all rows; resetTried - extensions whose "tried" mark is cleared
RefreshStatuses(resetTried := "") {
    for r in V.all {
        if IsObject(resetTried) && resetTried.Has(r.ext)
            r.tried := false
        EvalStatus(r)
    }
    UpdateShown()
}

; ---------------------------------------------------------------- CSV

OpenCsv(*) {
    dir := A_ScriptDir
    if CsvPath != ""
        SplitPath(CsvPath, , &dir)
    p := FileSelect(3, dir, "Open CSV", "CSV (*.csv)")
    if p != ""
        LoadCsv(p)
}

LoadCsv(path) {
    global CsvPath
    loop files path                      ; normalize to a full path for the title
        path := A_LoopFileFullPath
    CsvPath := path
    V.gen++                              ; a system scan still running will be discarded
    SetMode("csv")
    if !FileExist(path) {
        SplitPath(path, &fileName)
        V.emptyText := fileName " not found. Use File > Open CSV... (Ctrl+O)"
        FillView([], [], false)
        return
    }
    V.emptyText := ""
    try text := FileRead(path, "UTF-8")
    catch as e {
        MsgBox("Cannot read " path "`n" e.Message, "DefaultApps", "Iconx")
        return
    }

    SplitPath(path, , &csvDir)            ; relative paths in the csv are relative to its folder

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
        r.app  := CsvPath2Abs(f[1], csvDir)
        r.ext  := f.Length >= 2 ? LTrim(f[2], ".") : ""
        r.icon := f.Length >= 3 && f[3] != "" ? CsvPath2Abs(f[3], csvDir) : r.app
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
    for p in groups
        headers.Push(GroupHeader(p))
    FillView(rows, headers, false)
}

; ---------------------------------------------------------------- System apps

; Applications found in the registry, from four sources (see below), plus "Other system defaults".
; Grouped by application name: the same app may come from several sources
; (e.g. Word from RegisteredApplications without exe and from Applications\WINWORD.EXE)
LoadSystem() {
    if V.loading && V.kind = "sys"
        return
    V.loading := true
    gen := ++V.gen
    SetMode("sys")
    V.emptyText := "Loading..."
    V.all := [], V.rows := []
    LV.Delete()
    LV_RemoveAllGroups(LV)
    LV_ResetEmptyText(LV)
    DllCall("UpdateWindow", "Ptr", LV.Hwnd)        ; show "Loading..." right away
    SB.SetText("  Scanning registry...")

    apps := Map(), apps.CaseSense := false        ; name -> {name, exe, hint, exts: Map(ext -> ProgID)}

    byExe := Map(), byExe.CaseSense := false      ; exe -> name: one group per exe, even under different names
    AddApp(name, exe, ext, pid, hint := "") {
        if exe != "" && byExe.Has(exe)
            name := byExe[exe]
        if !apps.Has(name) {
            apps[name] := {name: name, exe: exe, hint: hint, exts: Map()}
            apps[name].exts.CaseSense := false
        }
        a := apps[name]
        if a.exe = "" && exe != ""
            a.exe := exe
        if a.exe != "" && !byExe.Has(a.exe) && !(a.exe ~= SHARED_HOSTS)
            byExe[a.exe] := name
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
            if exe ~= "i)\\LaunchWinApp\.exe$"      ; packaged app: the launcher says nothing about it
                exe := ""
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
            if exe = ""                                ; e.g. mspaint.exe on Win10 LTSC: neither, but it is in System32
                for dir in [A_WinDir "\System32\", A_WinDir "\"]
                    if FileExist(dir exeName) {
                        exe := dir exeName
                        break
                    }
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

    ; Adds ext -> ProgID to the app of the exe from the ProgID's open command; false if there is no usable exe.
    ; toKnown = false: add to apps found in 1) / 2) only ProgIDs from the same install folder
    ; (Access.Shortcut.Form.1 -> MSACCESS.EXE yes, VisioViewer.Viewer -> msedge.exe no)
    exeToName := Map(), exeToName.CaseSense := false   ; reuse names of apps found above
    for key, a in apps
        if a.exe != ""
            exeToName[a.exe] := a.name
    knownExes := exeToName.Clone()
    orphans := []                                  ; [ext, ProgID, exe] skipped by 3) - see "Other system defaults"
    AddByExe(ext, pid, toKnown) {
        exe := ExeFromCommand(RegRead("HKCR\" pid "\shell\open\command", "", ""))
        if exe = "" || !FileExist(exe)
            return false
        if exe ~= SHARED_HOSTS || (!toKnown && knownExes.Has(exe) && !SameInstallDir(pid, exe)) {
            if !toKnown
                orphans.Push([ext, pid, exe])
            return !toKnown
        }
        if !exeToName.Has(exe) {
            name := FileDescription(exe)
            if name = ""
                SplitPath(exe, &name)
            exeToName[exe] := name
        }
        AddApp(exeToName[exe], exe, ext, pid, exe)
        return true
    }

    ; 3) Default ProgID of every HKCR\.ext, grouped by the exe of its open command.
    ;    Catches apps that only create ProgIDs (e.g. 7-Zip after "Tools > Options > System").
    ;    rundll32/explorer/... open many unrelated types - skipped.
    loop reg "HKCR", "K" {
        ext := A_LoopRegName
        if SubStr(ext, 1, 1) = "." && (pid := RegRead("HKCR\" ext, "", "")) != ""
            AddByExe(ext, pid, false)
    }

    ; 4) Current user choices: the app that opens an extension now is always listed for it,
    ;    even if it does not declare the type (e.g. "Applications\notepad++.exe" for .txt
    ;    after "Open with > Always"). Store apps without an exe go to the app that owns the ProgID.
    pidOwner := Map(), pidOwner.CaseSense := false
    for key, a in apps
        for e, pid in a.exts
            pidOwner[pid] := a.name
    loop reg RTrim(USERCHOICE, "\"), "K" {
        ext := A_LoopRegName
        if SubStr(ext, 1, 1) != "."
            continue
        pid := RegRead(USERCHOICE ext "\UserChoice", "ProgId", "")
        if pid = "" || AddByExe(ext, pid, true)
            continue
        if pidOwner.Has(pid)
            AddApp(pidOwner[pid], "", ext, pid)
    }

    ; Map enumerates keys in order, so groups come sorted by application name;
    ; order: third-party desktop apps, third-party Store (UWP) apps, then Microsoft ones
    thirdParty := [], thirdUwp := [], microsoft := []
    for key, a in apps {
        if IsMicrosoftApp(a)
            microsoft.Push(a)
        else if IsUwpApp(a)
            thirdUwp.Push(a)
        else
            thirdParty.Push(a)
    }
    rows := [], headers := []
    for list in [thirdParty, thirdUwp, microsoft]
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
            ; missing ProgID is an error only if the extension does not open with this app anyway
            ; (clean Win10: Notepad declares .log -> "logfile", which does not exist, but .log -> txtfile -> notepad.exe)
            if !KeyExists("HKCR\" pid) {
                cur := RegRead(USERCHOICE ext "\UserChoice", "ProgId", "")
                if cur = ""
                    cur := RegRead("HKCR\" ext, "", "")
                if !(a.exe != "" && cur != "" && ExeOfProgId(cur) = a.exe)
                    r.err := "ProgID not registered"
            }
            rows.Push(r)
        }
    }

    ; Other system defaults (last group): extensions no app above lists, whose default ProgID
    ; runs a shared host (rundll32...) or an app that did not declare the type (VisioViewer -> msedge)
    listed := Map(), listed.CaseSense := false
    for key, a in apps
        for e in a.exts
            listed[e] := 1
    other := [], list := ""
    for o in orphans
        if !listed.Has(o[1])
            listed[o[1]] := 1, other.Push(o), list .= o[1] "`t" other.Length "`n"
    if other.Length {                              ; Loop Reg goes in reverse order - sort by extension
        sorted := []
        for line in StrSplit(Sort(RTrim(list, "`n")), "`n")
            sorted.Push(other[Integer(StrSplit(line, "`t")[2])])
        other := sorted
    }
    if other.Length {
        headers.Push("Other system defaults")
        for o in other {
            r := NewRow()
            r.ext := LTrim(o[1], "."), r.progId := o[2], r.app := o[3], r.group := headers.Length
            ParseIconLocation(RegRead("HKCR\" o[2] "\DefaultIcon", "", ""), &file, &idx)
            if file = "" || InStr(file, "%1")
                file := o[3], idx := 0
            r.icon := file, r.idx := idx
            rows.Push(r)
        }
    }

    V.loading := false
    if gen != V.gen                                ; a csv was opened during the scan
        return
    V.emptyText := "No applications found."
    FillView(rows, headers, true)                  ; groups start collapsed
}

; Microsoft: app name starting with "Microsoft", CompanyName of the exe (or of the module
; the app name comes from), or a Microsoft Store package
IsMicrosoftApp(a) {
    if a.HasOwnProp("isMs")
        return a.isMs
    if a.name ~= "i)^Microsoft\b"                ; e.g. Clipchamp: package "Clipchamp.Clipchamp", name "Microsoft Clipchamp"
        return a.isMs := true
    for f in [a.exe, a.hint]
        if f != "" && InStr(f, "\") && FileExist(f)
            return a.isMs := InStr(VersionString(f, "CompanyName", true), "Microsoft") > 0   ; neutral: same on any UI language
    ; Store package: name "Microsoft.*" or a Microsoft publisher id in the family name
    ; (8wekyb3d8bbwe - Microsoft Corporation, cw5n1h2txyewy - Microsoft Windows, e.g. File Explorer)
    id := StoreAppId(a)
    return a.isMs := SubStr(id, 1, 10) = "Microsoft." || id ~= "i)_(8wekyb3d8bbwe|cw5n1h2txyewy)!"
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

; Does the ProgID's icon come from the same install folder as exe ("C:\Program Files\Microsoft Office")?
; No icon - assume it does
SameInstallDir(pid, exe) {
    ParseIconLocation(RegRead("HKCR\" pid "\DefaultIcon", "", ""), &file, &idx)
    return file = "" || InStr(file, "%1") || InstallDir(file) = InstallDir(exe)
}

; Drive + two folders: "C:\Program Files\Microsoft Office\Root\x.exe" -> "C:\Program Files\Microsoft Office"
InstallDir(path) {
    p := StrSplit(path, "\")
    return p.Length >= 4 ? p[1] "\" p[2] "\" p[3] : ""
}

; exe of a ProgID's open command (cached)
ExeOfProgId(pid) {
    static cache := Map()
    if !cache.Has(pid)
        cache[pid] := ExeFromCommand(RegRead("HKCR\" pid "\shell\open\command", "", ""))
    return cache[pid]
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

; csv path -> absolute: %VARS% expanded, relative paths (IrfanView\i_view64.exe, ..\x.exe)
; resolved against the csv folder; absolute and UNC paths are kept as they are
CsvPath2Abs(p, baseDir) {
    p := ExpandEnv(Trim(p, " `""))
    if p = "" || p ~= "^([A-Za-z]:[\\/]|\\\\)"
        return p
    if !InStr(p, "\") && !FileExist(baseDir "\" p) && FileExist(A_WinDir "\System32\" p)
        return A_WinDir "\System32\" p    ; bare system file, e.g. an icon from imageres.dll
    p := baseDir "\" LTrim(p, "\/")
    buf := Buffer(65536)                   ; normalize ".\" and "..\"
    n := DllCall("GetFullPathNameW", "Str", p, "UInt", 32768, "Ptr", buf, "Ptr", 0, "UInt")
    return n && n < 32768 ? StrGet(buf) : p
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
; neutral = true: the language-neutral (usually English) strings from the exe itself,
; not the localized ones from its .mui file ("Microsoft Corporation", not "Корпорация Майкрософт")
VersionString(path, field, neutral := false) {
    flags := neutral ? 0x02 : 0x01                 ; FILE_VER_GET_NEUTRAL : FILE_VER_GET_LOCALISED
    size := DllCall("version\GetFileVersionInfoSizeExW", "UInt", flags, "Str", path, "Ptr", 0, "UInt")
    if !size
        return ""
    buf := Buffer(size)
    if !DllCall("version\GetFileVersionInfoExW", "UInt", flags, "Str", path, "UInt", 0, "UInt", size, "Ptr", buf)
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
    try ver := FileGetVersion(path)
    catch
        return ""
    if RegExMatch(ver, "^[0.]*$")
        return ""
    return RegExReplace(ver, "(\.0)+$")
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

; ---------------------------------------------------------------- SetUserFTA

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
    ver := p != "" ? ShortVersion(p) : ""
    EdFta.Value := p = "" ? "SetUserFTA.exe not found - press Download" : p
    EdFta.SetFont(p = "" ? "cRed" : "cDefault")   ; red: explains why Apply stays disabled
    ; found: the disabled button shows the version instead of "Download"
    BtnDl.Text := ver != "" ? "v" ver : "Download"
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

; Writes a SetUserFTA config file and runs SetUserFTA once
RunFta(lines) {
    if lines = ""
        return
    cfg := A_Temp "\SetUserFTA_apply.txt"
    try FileDelete(cfg)
    FileAppend(lines, cfg, "UTF-8-RAW")
    ; SetUserFTA Personal Edition waits for a key press without this value
    RegWrite(1, "REG_DWORD", "HKCU\Software\Kolbicz IT\SetUserFTA", "RunCount")
    RunWait('"' FtaPath '" "' cfg '"', , "Hide")
    try FileDelete(cfg)
    DllCall("shell32\SHChangeNotify", "Int", 0x08000000, "UInt", 0x1000, "Ptr", 0, "Ptr", 0)  ; SHCNE_ASSOCCHANGED, SHCNF_FLUSH
}

RegisterProgId(r) {
    cls := "HKCU\Software\Classes\"
    RegWrite('"' r.app '" "%1"', "REG_SZ", cls r.progId "\shell\open\command")
    RegWrite(r.icon "," r.idx, "REG_SZ", cls r.progId "\DefaultIcon")
    RegWrite("", "REG_SZ", cls "." r.ext "\OpenWithProgids", r.progId)
}

; ---------------------------------------------------------------- Marks / status bar

UpdateSB() {
    applied := bad := checked := 0
    for r in V.all {
        if r.bad
            bad++
        else if r.ok
            applied++
        if r.checked
            checked++
    }
    if checked && FtaPath != ""
        MB.Enable("&Apply")
    else
        MB.Disable("&Apply")
    shown := V.rows.Length < V.all.Length ? V.rows.Length " of " V.all.Length : V.all.Length
    SB.SetText(Format("  {} rows   |   {} applied   |   {} errors   |   {} checked", shown, applied, bad, checked))
}

; Mark menu items work on the shown rows
CheckRows(mode) {
    V.bulk := true
    for i, r in V.rows {
        r.checked := mode = "all" || (mode = "new" && !r.bad && !r.ok)
        LV.Modify(i, r.checked ? "Check" : "-Check")
    }
    V.bulk := false
    UpdateSB()
}

CheckGroup(gid, on) {
    V.bulk := true
    for i, r in V.rows
        if r.group = gid
            r.checked := on, LV.Modify(i, on ? "Check" : "-Check")
    V.bulk := false
    UpdateSB()
}

; If any selected row is unchecked - check all selected, otherwise uncheck them
ToggleSelected() {
    sel := [], allChecked := true, row := 0
    while row := LV.GetNext(row) {
        sel.Push(row)
        if !V.rows[row].checked
            allChecked := false
    }
    V.bulk := true
    for row in sel
        V.rows[row].checked := !allChecked, LV.Modify(row, allChecked ? "-Check" : "Check")
    V.bulk := false
    UpdateSB()
}

LvFocused(*) {
    try return WinActive("ahk_id " G.Hwnd) && ControlGetFocus("ahk_id " G.Hwnd) = LV.Hwnd
    return false
}

SetAllGroups(collapsed) {
    seen := Map()
    for r in V.rows
        if !seen.Has(r.group)
            seen[r.group] := LV_SetGroupCollapsed(LV, r.group, collapsed)
}

; ---------------------------------------------------------------- Actions

; Applies every checked row, also those hidden by the filter
ApplyChecked(*) {
    global LastUndo
    if !FileExist(FtaPath)
        return MsgBox("SetUserFTA.exe not found.", "DefaultApps", "Icon!")
    list := [], skipped := 0
    for r in V.all {
        if !r.checked
            continue
        ; rows that failed in SetUserFTA itself may be retried, other errors are skipped
        if r.bad && !r.tried
            skipped++
        else
            list.Push(r)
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

    ; remember previous choices for "Undo last Apply"
    LastUndo := []
    for r in list
        LastUndo.Push([r.ext, RegRead(USERCHOICE "." r.ext "\UserChoice", "ProgId", "")])

    ; 1) register own ProgIDs (csv only), 2) build a config file, 3) run SetUserFTA once
    lines := ""
    for r in list {
        try {
            if V.kind = "csv"
                RegisterProgId(r)
            lines .= "." r.ext ", " r.progId "`r`n"
        }
        catch as e
            r.err := "registry: " e.Message
    }
    RunFta(lines)

    for r in list {
        r.tried := true
        EvalStatus(r)
        if !r.bad
            r.checked := false
    }
    FileMenu.Enable("&Undo last Apply")
    G.Opt("-Disabled")
    UpdateShown()
}

; Restores the choices that the last Apply replaced
UndoLastApply(*) {
    global LastUndo
    if !FileExist(FtaPath)
        return MsgBox("SetUserFTA.exe not found.", "DefaultApps", "Icon!")
    lines := "", count := 0, noPrev := 0
    for u in LastUndo {
        if u[2] = ""
            noPrev++
        else
            lines .= "." u[1] ", " u[2] "`r`n", count++
    }
    if !count
        return MsgBox("Nothing to restore: the changed extensions had no previous choice.", "DefaultApps", "Iconi")
    msg := "Undo last Apply: restore " count " previous association(s)?"
        . (noPrev ? "`n`n" noPrev " extension(s) had no previous choice - they stay as they are now." : "")
    if MsgBox(msg, "DefaultApps", "OKCancel Icon? Owner" G.Hwnd) != "OK"
        return
    G.Opt("+Disabled")
    SB.SetText("  Restoring " count " association(s)...")
    RunFta(lines)
    undone := Map(), undone.CaseSense := false
    for u in LastUndo
        undone[u[1]] := 1
    LastUndo := []
    FileMenu.Disable("&Undo last Apply")
    RefreshStatuses(undone)
    G.Opt("-Disabled")
    UpdateSB()
}

; Tab-separated text of rows (for sharing / pasting into a spreadsheet)
RowsToText(rows) {
    out := "Group`tStatus`tExt`tProgID`tCurrent ProgID`tIcon`tExe`r`n"
    for r in rows
        out .= V.headers[r.group] "`t" r.status "`t" (r.ext != "" ? "." r.ext : "") "`t" r.progId
            . "`t" r.currentText "`t" (r.icon != "" ? r.icon "," r.idx : "") "`t" r.app "`r`n"
    return out
}

; "DefaultApps_system_PC01_user_20261217_154500.txt"
ExportFileName() => "DefaultApps_" (V.kind = "csv" ? "csv" : "system") "_" A_ComputerName "_" A_UserName
    . "_" FormatTime(, "yyyyMMdd_HHmmss") ".txt"

; File > Export: the shown rows (all of them when the filter is empty)
ExportRows(*) {
    file := FileSelect("S16", A_ScriptDir "\" ExportFileName(), "Export", "Text (*.txt)")
    if file != "" && WriteExport(file)
        SB.SetText("  Exported " V.rows.Length " rows: " file)
}

WriteExport(file) {
    flt := Trim(FilterEd.Value)
    head := "# DefaultApps export " FormatTime(, "yyyy-MM-dd HH:mm") " | " (V.kind = "csv" ? CsvPath : "System apps")
        . " | Windows " A_OSVersion " | UCPD: " (UcpdActive() ? "on" : "off") " | computer: " A_ComputerName " | user: " A_UserName
        . (flt != "" ? " | filter: " flt : "") " | " V.rows.Length " of " V.all.Length " rows`r`n"
    try {
        try FileDelete(file)
        FileAppend(head RowsToText(V.rows), file, "UTF-8")
        return true
    }
    return false
}

; Ctrl+C in the list: selected rows to the clipboard
CopySelected() {
    sel := [], row := 0
    while row := LV.GetNext(row)
        sel.Push(V.rows[row])
    if sel.Length {
        A_Clipboard := RowsToText(sel)
        SB.SetText("  Copied " sel.Length " row(s)")
    }
}

OnLvMenu(lv, item, isRightClick, x, y) {
    if (col := HeaderColumnAt(lv)) != -2 {
        ShowHeaderMenu(col + 1, x, y)
        return
    }
    if !item || item > V.rows.Length
        return
    r := V.rows[item]
    m := Menu()
    m.Add("Check group", (*) => CheckGroup(r.group, true))
    m.Add("Uncheck group", (*) => CheckGroup(r.group, false))
    m.Add()
    m.Add("Copy selected rows`tCtrl+C", (*) => CopySelected())
    m.Add()
    m.Add("Show exe in Explorer", (*) => ShowInExplorer(r.app))
    m.Add("Show icon file in Explorer", (*) => ShowInExplorer(r.icon))
    if r.app = "" || !FileExist(r.app)
        m.Disable("Show exe in Explorer")
    if r.icon = "" || !FileExist(r.icon)
        m.Disable("Show icon file in Explorer")
    m.Show(x, y)
}

ShowHeaderMenu(col, x, y) {
    m := Menu()
    m.Add("Size column to fit", (*) => SizeColumn(col))
    m.Add("Size all columns to fit", (*) => SizeAllColumns())
    if col < 1
        m.Disable("Size column to fit")
    m.Show(x, y)
}

OnSize(gui, minMax, w, h) {
    if minMax = -1
        return
    FilterEd.GetPos(&fx)
    FilterEd.Move(, , w - 10 - fx)
    LV.GetPos(, &ly)
    SB.GetPos(, , , &sh)
    LV.Move(, , w - 20, h - ly - sh - 8)
    FitCol()
}

; Row background: red = error; selected rows keep normal highlight
OnLvCustomDraw(lv, lParam) {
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
    if row > V.rows.Length || V.rows[row].color = ""
        return 0
    if SendMessage(0x102C, row - 1, 0x2, lv) & 0x2    ; LVM_GETITEMSTATE, LVIS_SELECTED
        return 0
    NumPut("UInt", V.rows[row].color, lParam, oBk)
    return 0x2                                        ; CDRF_NEWFONT
}

; Text shown in the middle of an empty ListView
OnLvEmptyMarkup(lv, lParam) {
    static oFlags := A_PtrSize = 8 ? 24 : 12               ; NMLVEMPTYMARKUP.dwFlags
    text := V.all.Length ? "Nothing matches the filter." : V.emptyText
    if text = ""
        return false
    NumPut("UInt", 1, lParam, oFlags)                      ; EMF_CENTERED
    StrPut(text, lParam + oFlags + 4, 2084, "UTF-16")
    return true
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

ShowInExplorer(p) => Run('explorer.exe /select,"' p '"')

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

; The ListView caches the LVN_GETEMPTYMARKUP text - ask it to request the text again
LV_ResetEmptyText(lv) => SendMessage(0x1054, 0, 0, lv)        ; LVM_RESETEMPTYTEXT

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
