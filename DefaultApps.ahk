/*
    File Association Manager
    
    Shows <ScriptName>.csv (or a csv passed as the first argument) as a table
    grouped by application and applies per-user file associations via
    SetUserFTA.exe. No admin rights required.
    
    TIP: how to reset to defaults.
    Open Settings -> Apps -> Default apps -> Click 'Reset' at the bottom
*/

#Requires AutoHotkey v2.0
#SingleInstance Off
#NoTrayIcon

FTA_URL      := "https://setuserfta.com/SetUserFTA.zip"
CLR_RED_BK   := 0xD8D8FF     ; BGR
USERCHOICE   := "HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts\"
COL_CURRENT  := 4
COL_STATUS   := 5

Rows    := []
IconColMin := 0
FtaPath := ""
CsvPath := ResolveCsv()

; ---------------------------------------------------------------- GUI
G := Gui("+Resize +MinSize620x300", CsvPath)
G.SetFont("s9", "Segoe UI")
G.MarginX := 10, G.MarginY := 10

EdFta     := G.AddEdit("xm ym w475 ReadOnly")
BtnBrowse := G.AddButton("x+5 ym-1 w30 h24", "...")
BtnDl     := G.AddButton("x+5 ym-1 w80 h24", "Download")

; LV0x10000 = LVS_EX_DOUBLEBUFFER: no flicker / blank areas while resizing
LV := G.AddListView("xm y+10 w595 r20 Checked NoSort NoSortHdr LV0x10000"
    , ["Ext", "Icon file", "#", "Current ProgID", "Status"])
SB := G.AddStatusBar()

BtnBrowse.OnEvent("Click", BrowseFta)
BtnDl.OnEvent("Click", DownloadAndSet)
LV.OnEvent("ItemCheck", (*) => UpdateSB())
LV.OnEvent("ContextMenu", OnLvMenu)
LV.OnNotify(-12, OnLvCustomDraw)          ; NM_CUSTOMDRAW
G.OnEvent("Size", OnSize)
G.OnEvent("Close", (*) => ExitApp())

; ---------------------------------------------------------------- Menu bar
FileMenu := Menu()
FileMenu.Add("&Open...`tCtrl+O", OpenOtherCsv)
FileMenu.Add("&Edit CSV", OpenCsv)
FileMenu.Add("&Refresh`tF5", (*) => LoadCsv())
FileMenu.Add("&Backup...", BackupCurrent)
FileMenu.Add()
FileMenu.Add("E&xit", (*) => ExitApp())

MarkMenu := Menu()
MarkMenu.Add("Check &selected`tSpace", (*) => ToggleSelected())
MarkMenu.Add()
MarkMenu.Add("Check &not applied", (*) => CheckRows("new"))
MarkMenu.Add("Check &all", (*) => CheckRows("all"))
MarkMenu.Add("&Uncheck all", (*) => CheckRows("none"))

MB := MenuBar()
MB.Add("&File", FileMenu)
MB.Add("&Mark", MarkMenu)
MB.Add("&Apply", ApplyChecked)
G.MenuBar := MB
MenuBarRightJustify(MB, 2)        ; push "Apply" to the right edge

HotIfWinActive("ahk_id " G.Hwnd)
Hotkey("F5", (*) => LoadCsv())
Hotkey("^o", OpenOtherCsv)
HotIfWinActive()

; Space toggles all selected rows (native Space toggles only the focused one)
HotIf(LvFocused)
Hotkey("Space", (*) => ToggleSelected())
HotIf()

SetFta(FindFta())
LoadCsv()
G.Show()
LV.Focus()                          ; otherwise the read-only path field gets focus with all text selected


; ---------------------------------------------------------------- CSV / SetUserFTA location

ResolveCsv() {
    if A_Args.Length
        p := A_Args[1]
    else {
        SplitPath(A_ScriptName, , , , &nameNoExt)
        p := A_ScriptDir "\" nameNoExt ".csv"
    }
    if !FileExist(p) {
        p := FileSelect(3, A_ScriptDir, "Configuration file not found - select it", "CSV (*.csv)")
        if p = ""
            ExitApp()
    }
    loop files p                          ; normalize to a full path for the title
        return A_LoopFileFullPath
    return p
}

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
        MsgBox("Download failed:`n" e.Message "`n`nTry manually: " FTA_URL, "SetUserFTA", "Iconx")
        return UpdateSB()
    }
    RunWait('tar -xf "' zip '" -C "' A_Temp '"', , "Hide")
    exe := A_Temp "\SetUserFTA.exe"
    if !FileExist(exe)
        MsgBox("Extraction failed: SetUserFTA.exe not found in " A_Temp, "SetUserFTA", "Iconx")
    else
        SetFta(exe)
    UpdateSB()
}

; ---------------------------------------------------------------- Loading

LoadCsv() {
    global Rows := []
    try text := FileRead(CsvPath, "UTF-8")
    catch as e {
        MsgBox("Cannot read " CsvPath "`n" e.Message, "SetUserFTA", "Iconx")
        return
    }

    ; Groups are keyed by application path (case-insensitive), in order of first appearance
    groups := [], groupIds := Map(), groupIds.CaseSense := false, counts := Map()
    firstLine := Map(), firstLine.CaseSense := false     ; ext -> csv line of its first occurrence
    for lineNo, line in StrSplit(text, "`n", "`r") {
        t := Trim(line)
        if t = "" || SubStr(t, 1, 1) = "#"
            continue
        f := StrSplit(t, ";", " `t")
        if f.Length >= 2 && f[2] = "EXTENSION"      ; header row
            continue

        r := {app: f[1], ext: "", icon: "", idx: "0", progId: "", group: 0
            , err: "", iconOk: false, tried: false, current: "", currentText: "", status: "", bad: false, color: ""}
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
        r.progId := appName "_" r.ext                 ; same ProgID scheme as the bat

        key := r.app != "" ? r.app : "(invalid lines)"
        if !groupIds.Has(key)
            groups.Push(key), groupIds[key] := groups.Length
        r.group := groupIds[key]
        counts[r.group] := (counts.Has(r.group) ? counts[r.group] : 0) + 1
        Rows.Push(r)
    }

    LV.Opt("-Redraw")
    LV.Delete()
    LV_RemoveAllGroups(LV)
    for id, name in groups {
        ver := FileExist(name) ? ShortVersion(name) : ""
        LV_InsertGroup(LV, id, name (ver != "" ? "  v" ver : "") "  (" counts[id] ")")
    }
    LV_EnableGroups(LV, groups.Length > 0)

    il := IL_Create(Rows.Length + 1, 1, false)
    IL_Add(il, "shell32.dll", 1)                      ; placeholder for missing icons
    if old := LV.SetImageList(il, 1)
        IL_Destroy(old)

    cache := Map(), cache.CaseSense := false
    for r in Rows {
        num := 0
        if r.err = "" && FileExist(r.icon) {
            key := r.icon "|" r.idx
            if !cache.Has(key)                       ; csv index is 0-based, IL_Add is 1-based
                cache[key] := IL_Add(il, r.icon, r.idx >= 0 ? r.idx + 1 : r.idx)
            num := cache[key]
        }
        r.iconOk := num > 0
        EvalStatus(r)
        opt := "Icon" (num ? num : 1) (!r.bad && r.status != "✔ applied" ? " Check" : "")
        row := LV.Add(opt, r.ext != "" ? "." r.ext : "", r.icon, r.idx, r.currentText, r.status)
        LV_SetItemGroup(LV, row, r.group)
    }

    LV.ModifyCol()
    LV.ModifyCol(3, "AutoHdr")
    global IconColMin := SendMessage(0x101D, 1, 0, LV)   ; LVM_GETCOLUMNWIDTH: content width of "Icon file"
    FitIconCol()
    LV.Opt("+Redraw")
    UpdateSB()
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

EvalStatus(r) {
    r.current := r.ext != "" ? RegRead(USERCHOICE "." r.ext "\UserChoice", "ProgId", "") : ""
    r.currentText := r.current
    ; No UserChoice: show the fallback from HKCR (HKCU\Software\Classes over HKLM) in parentheses
    if r.current = "" && r.ext != "" && (fb := RegRead("HKCR\." r.ext, "", "")) != ""
        r.currentText := "(" fb ")"
    if r.err != ""
        r.status := "✘ " r.err
    else if !FileExist(r.app)
        r.status := "✘ exe not found"
    else if !FileExist(r.icon)
        r.status := "✘ icon file not found"
    else if !r.iconOk
        r.status := "✘ icon #" r.idx " not loaded"
    else if r.current = r.progId
        r.status := "✔ applied"
    else if r.tried
        r.status := "✘ not applied by SetUserFTA"
    else
        r.status := r.current = "" ? "not set" : "not applied"
    r.bad := SubStr(r.status, 1, 1) = "✘"
    r.color := r.bad ? CLR_RED_BK : ""
}

UpdateSB() {
    applied := bad := checked := 0
    for r in Rows {
        if r.bad
            bad++
        else if r.status = "✔ applied"
            applied++
    }
    row := 0
    while row := LV.GetNext(row, "C")
        checked++
    if checked && FtaPath != ""
        MB.Enable("&Apply")
    else
        MB.Disable("&Apply")
    SB.SetText(Format("  {} rows   |   {} applied   |   {} errors   |   {} checked"
        , Rows.Length, applied, bad, checked))
}

; If any selected row is unchecked - check all selected, otherwise uncheck them
ToggleSelected() {
    sel := [], allChecked := true, row := 0
    while row := LV.GetNext(row) {
        sel.Push(row)
        if !IsChecked(row)
            allChecked := false
    }
    for row in sel
        LV.Modify(row, allChecked ? "-Check" : "Check")
    UpdateSB()
}

; LVM_GETITEMSTATE with LVIS_STATEIMAGEMASK: state image 2 = checked
IsChecked(row) => (SendMessage(0x102C, row - 1, 0xF000, LV) >> 12) = 2

LvFocused(*) {
    try return WinActive("ahk_id " G.Hwnd) && ControlGetFocus("ahk_id " G.Hwnd) = LV.Hwnd
    return false
}

OpenOtherCsv(*) {
    global CsvPath
    SplitPath(CsvPath, , &dir)
    p := FileSelect(3, dir, "Open configuration file", "CSV (*.csv)")
    if p = ""
        return
    CsvPath := p
    G.Title := CsvPath
    LoadCsv()
}

CheckRows(mode) {
    for i, r in Rows {
        on := mode = "all" || (mode = "new" && !r.bad && r.status != "✔ applied")
        LV.Modify(i, on ? "Check" : "-Check")
    }
    UpdateSB()
}

; ---------------------------------------------------------------- Actions

ApplyChecked(*) {
    if !FileExist(FtaPath)
        return MsgBox("SetUserFTA.exe not found.", "SetUserFTA", "Icon!")
    list := [], skipped := 0, row := 0
    while row := LV.GetNext(row, "C") {
        ; rows that failed in SetUserFTA itself may be retried, other errors are skipped
        if Rows[row].bad && !Rows[row].tried
            skipped++
        else
            list.Push(row)
    }
    if !list.Length
        return MsgBox("Nothing to apply." (skipped ? "`n" skipped " checked row(s) with errors skipped." : "")
            , "SetUserFTA", "Iconi")
    msg := "Apply " list.Length " file association(s)?"
        . (skipped ? "`n`n" skipped " checked row(s) with errors will be skipped." : "")
    if MsgBox(msg, "SetUserFTA", "OKCancel Icon? Owner" G.Hwnd) != "OK"
        return

    G.Opt("+Disabled")
    SB.SetText("  Applying " list.Length " association(s)...")

    ; 1) register ProgIDs, 2) build a config file, 3) run SetUserFTA once
    cfg := A_Temp "\SetUserFTA_apply.txt"
    lines := ""
    for row in list {
        r := Rows[row]
        try {
            RegisterProgId(r)
            lines .= "." r.ext ", " r.progId "`r`n"
        }
        catch as e
            r.err := "registry: " e.Message
    }
    if lines != "" {
        try FileDelete(cfg)
        FileAppend(lines, cfg, "UTF-8-RAW")
        RegWrite(1, "REG_DWORD", "HKCU\Software\Kolbicz IT\SetUserFTA", "RunCount")   ; same fix as in the bat
        RunWait('"' FtaPath '" "' cfg '"', , "Hide")
        try FileDelete(cfg)
    }
    DllCall("shell32\SHChangeNotify", "Int", 0x08000000, "UInt", 0, "Ptr", 0, "Ptr", 0)  ; SHCNE_ASSOCCHANGED

    for row in list {
        r := Rows[row]
        r.tried := true
        EvalStatus(r)
        LV.Modify(row, (r.bad ? "" : "-Check") " Col" COL_CURRENT, r.currentText, r.status)
    }
    G.Opt("-Disabled")
    LV.Redraw()
    UpdateSB()
}

RegisterProgId(r) {
    cls := "HKCU\Software\Classes\"
    RegWrite('"' r.app '" "%1"', "REG_SZ", cls r.progId "\shell\open\command")
    RegWrite(r.icon "," r.idx, "REG_SZ", cls r.progId "\DefaultIcon")
    RegWrite("", "REG_SZ", cls "." r.ext "\OpenWithProgids", r.progId)
}

; Saves current UserChoice of every extension from the csv in SetUserFTA config format
BackupCurrent(*) {
    name := "SetUserFTA_backup_" FormatTime(, "yyyyMMdd_HHmmss") ".txt"
    file := FileSelect("S16", A_ScriptDir "\" name, "Save current associations", "Text (*.txt)")
    if file = ""
        return
    out := "# Current associations, " FormatTime(, "yyyy-MM-dd HH:mm") "`r`n"
        . "# Restore: SetUserFTA.exe <this file>`r`n"
    seen := Map(), seen.CaseSense := false
    for r in Rows {
        if r.ext = "" || seen.Has(r.ext)
            continue
        seen[r.ext] := 1
        cur := RegRead(USERCHOICE "." r.ext "\UserChoice", "ProgId", "")
        out .= cur != "" ? "." r.ext ", " cur "`r`n" : "# ." r.ext " - not set`r`n"
    }
    try FileDelete(file)
    FileAppend(out, file, "UTF-8-RAW")
    SB.SetText("  Saved: " file)
}

OpenCsv(*) {
    try Run('*edit "' CsvPath '"')
    catch
        Run('notepad.exe "' CsvPath '"')
}

OnLvMenu(lv, item, isRightClick, x, y) {
    if !item || item > Rows.Length
        return
    r := Rows[item]
    m := Menu()
    m.Add("Show exe in Explorer", (*) => ShowInExplorer(r.app))
    m.Add("Show icon file in Explorer", (*) => ShowInExplorer(r.icon))
    if !FileExist(r.app)
        m.Disable("Show exe in Explorer")
    if !FileExist(r.icon)
        m.Disable("Show icon file in Explorer")
    m.Show(x, y)
}

ShowInExplorer(p) => Run('explorer.exe /select,"' p '"')

OnSize(gui, minMax, w, h) {
    if minMax = -1
        return
    LV.GetPos(, &ly)
    SB.GetPos(, , , &sh)
    LV.Move(, , w - 20, h - ly - sh - 8)
    FitIconCol()
}

; "Icon file" column takes all free width, but never less than its content
FitIconCol() {
    rc := Buffer(16)
    DllCall("GetClientRect", "Ptr", LV.Hwnd, "Ptr", rc)
    others := 0
    for col in [1, 3, 4, 5]
        others += SendMessage(0x101D, col - 1, 0, LV)      ; LVM_GETCOLUMNWIDTH
    SendMessage(0x101E, 1, Max(NumGet(rc, 8, "Int") - others, IconColMin), LV)  ; LVM_SETCOLUMNWIDTH
}

; ---------------------------------------------------------------- ListView helpers

; Row background: red = error, green = applied; selected rows keep normal highlight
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
    if row > Rows.Length || Rows[row].color = ""
        return 0
    if SendMessage(0x102C, row - 1, 0x2, lv) & 0x2    ; LVM_GETITEMSTATE, LVIS_SELECTED
        return 0
    NumPut("UInt", Rows[row].color, lParam, oBk)
    return 0x2                                        ; CDRF_NEWFONT
}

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

LV_EnableGroups(lv, on) => SendMessage(0x109D, on, 0, lv)     ; LVM_ENABLEGROUPVIEW
LV_RemoveAllGroups(lv) => SendMessage(0x10A0, 0, 0, lv)       ; LVM_REMOVEALLGROUPS

LV_InsertGroup(lv, id, header) {
    static size   := A_PtrSize = 8 ? 152 : 96             ; LVGROUP
    static oId    := A_PtrSize = 8 ? 36 : 24
    static oState := A_PtrSize = 8 ? 44 : 32
    g := Buffer(size, 0)
    NumPut("UInt", size, g, 0)
    NumPut("UInt", 0x1 | 0x4 | 0x10, g, 4)                 ; LVGF_HEADER | LVGF_STATE | LVGF_GROUPID
    NumPut("Ptr", StrPtr(header), g, 8)
    NumPut("Int", id, g, oId)
    NumPut("UInt", 0x8, g, oState - 4)                     ; stateMask = LVGS_COLLAPSIBLE
    NumPut("UInt", 0x8, g, oState)                         ; state     = LVGS_COLLAPSIBLE
    return SendMessage(0x1091, -1, g, lv)                  ; LVM_INSERTGROUP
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
