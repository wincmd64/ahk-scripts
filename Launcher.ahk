/*
LAUNCHER. Shows a popup menu with the contents of one folder for quick launching.
Items are listed with their icons: folders first, then files and shortcuts, each sorted alphabetically.
Subfolders become submenus that are loaded only when you open them. The folder is re-read
on every show, so changes appear at once. A shortcut (.lnk) to a folder, including
\\server\share, opens in a new Total Commander tab if it is running, otherwise in Explorer.

Show the menu:
  Win+Z (the letter can be changed or turned off)  |  double-click on empty taskbar space

In the menu:
  Left click / Enter       run the item
  Shift + click / Enter    run as administrator
  Middle click             reveal the item (new tab in Total Commander with the cursor on it, or Explorer)
  Right click              show the item's Properties
  Delete                   move to recycle bin
  Mouse wheel              move up / down (scrolls long menus)
  Type text                filter: searches files and folders in all subfolders, every word must match (name or path);
                           Backspace erases, Esc closes, Enter runs the first match

Settings: the "Launcher" item at the top of the tray menu. They are saved to <script name>.ini next to the script
(created on the first run). Run directly or #Include from another script.
*/

#Requires AutoHotkey v2.0
#SingleInstance Force

; Settings, loaded from the ini by ln_Apply
Folder := "", ExtraFolder := "", ShowHotkey := "", TaskbarDblClick := 1, MaxHeight := 50, MaxLength := 60
SearchMax := 20, SearchTime := 1000, ConfirmDelete := 1, ShowHidden := 0, Exclude := ""

SplitPath(A_LineFile, , &ln_dir, , &ln_name)
ln_ini    := ln_dir "\" ln_name ".ini"
ln_window := 0                          ; settings window, 0 = closed
ln_ctl    := 0                          ; its controls

menus   := Map()                        ; HMENU -> {menu, dir, names, loaded, off, depth} for every menu of ours
maxPx   := 0                            ; MaxHeight in pixels for the current monitor
pending := ""                           ; [info, index, "R"|"M"|"D"|"E"|"Q"] set by the menu hook
query   := ""                           ; text typed while the menu is open (the filter), set by the menu hook

hookCb := CallbackCreate(MenuMsgFilter, "F", 3)
wheelCb := CallbackCreate(WheelHook, "F", 3)
OnMessage(0x0117, InitPopup)            ; WM_INITMENUPOPUP: a submenu is about to open

ln_Apply()
A_TrayMenu.Insert("1&", "Launcher", (*) => ln_Settings())
A_TrayMenu.SetIcon("Launcher", "imageres.dll", 249)

ShowMenu() {
    global menus, pending, Folder, hookCb, wheelCb, query, firstPos
    query := ""
    index := ""                       ; all files for the filter, built on the first typed character
    CoordMode("Menu", "Screen")
    ClampToWorkArea(&x, &y)
    ; Take keyboard focus, or typing after a taskbar double-click is lost. Not WinActivate: it would restore and
    ; show the script's main window. The dummy key lets Windows accept the focus change
    Send("{Blind}{vkE8}")
    DllCall("SetForegroundWindow", "ptr", A_ScriptHwnd)
    Loop {                              ; again after every typed character: the menu is rebuilt filtered
        menus := Map()
        if query = "" {
            root := {menu: Menu(), dir: RTrim(Folder, "\"), names: [], loaded: false, off: 0, depth: 0}
            FillMenu(root)
            AddExtraFolder(root)
        } else {
            if !IsObject(index)
                index := BuildIndex()
            root := FillSearch(index, query)
        }

        pending := ""
        hHook := DllCall("SetWindowsHookExW", "int", -1, "ptr", hookCb, "ptr", 0
            , "uint", DllCall("GetCurrentThreadId"), "ptr")    ; WH_MSGFILTER
        hWheel := DllCall("SetWindowsHookExW", "int", 14, "ptr", wheelCb
            , "ptr", DllCall("GetModuleHandleW", "ptr", 0, "ptr"), "uint", 0, "ptr")   ; WH_MOUSE_LL
        try {
            if query != "" && root.names.Length {
                firstPos := root.off
                DllCall("SetTimer", "ptr", A_ScriptHwnd, "uptr", 0x4C41, "uint", 20, "ptr", 0)   ; caught in MenuMsgFilter
            }
            root.menu.Show(x, y)
        } finally {
            DllCall("UnhookWindowsHookEx", "ptr", hHook)
            DllCall("UnhookWindowsHookEx", "ptr", hWheel)
            DllCall("KillTimer", "ptr", A_ScriptHwnd, "uptr", 0x4C41)
        }

        if !(pending && pending[3] = "Q")
            break
    }

    if pending {
        info := pending[1]
        name := info.names[pending[2] + 1]
        path := info.dir = "" ? name : info.dir "\" name     ; search results are full paths
        switch pending[3] {
            case "R": ShowProperties(path)
            case "D": DeleteItem(path)
            case "E": RunPath(path, GetKeyState("Shift"))
            default:  Reveal(path)
        }
    }
}

; Appends ExtraFolder to the root menu as a submenu
AddExtraFolder(root) {
    global menus, ExtraFolder
    if ExtraFolder = "" || !DirExist(ExtraFolder)
        return
    sub := Menu()
    sub.Add("...", (*) => 0)            ; placeholder, removed by InitPopup
    menus[sub.Handle] := {menu: sub, dir: RTrim(ExtraFolder, "\"), names: [], loaded: false, off: 0, depth: 1}
    SplitPath(RTrim(ExtraFolder, "\"), &name)
    label := StrReplace(name = "" ? ExtraFolder : name, "&", "&&")
    root.menu.Add()
    root.menu.Add(label, sub)
    SetItemIcon(root.menu, label, ExtraFolder)
}

; Reads info.dir and fills info.menu. Real subfolders get a submenu that is filled only when it opens.
FillMenu(info) {
    global menus
    info.loaded := true
    dir := info.dir, m := info.menu

    dirs := "", files := ""
    Loop Files, dir "\*", "FD" {
        if IsSkipped(A_LoopFileName, A_LoopFileAttrib)
            continue
        if InStr(A_LoopFileAttrib, "D")
            dirs .= A_LoopFileName "`n"
        else
            files .= A_LoopFileName "`n"
    }
    names := []                         ; folders first, then files, each sorted
    for part in [dirs, files] {
        part := RTrim(part, "`n")
        if part = ""
            continue
        for n in StrSplit(Sort(part), "`n")
            names.Push(n)
    }
    info.names := names

    if names.Length = 0 {
        m.Add("(empty)", (*) => 0)
        m.Disable("(empty)")
    } else {
        used := Map()
        used.CaseSense := false
        for name in names {
            full := dir "\" name
            label := UniqueLabel(StrReplace(Shorten(name), "&", "&&"), used)
            if InStr(FileExist(full), "D") {
                sub := Menu()
                sub.Add("...", (*) => 0)        ; placeholder, removed by InitPopup
                menus[sub.Handle] := {menu: sub, dir: full, names: [], loaded: false, off: 0, depth: info.depth + 1}
                m.Add(label, sub)
            } else
                m.Add(label, RunItem.Bind(full))
            SetItemIcon(m, label, full)
        }
    }
    LimitHeight(m)
    menus[m.Handle] := info
}

; Files and folders for the filter: Folder first, then ExtraFolder, as {rel, full, extra, isDir} (hidden ones skipped, like in the
; menu). Both share SearchTime; when it runs out, list.partial is set
BuildIndex() {
    global Folder, ExtraFolder
    main := RTrim(Folder, "\"), extra := RTrim(ExtraFolder, "\")
    list := []
    list.partial := false
    start := A_TickCount
    ScanFolder(list, main, "", 0, "", start)
    ; an ExtraFolder inside Folder is already listed; a Folder inside ExtraFolder is skipped there
    if extra != "" && InStr(extra "\", main "\") != 1 {
        SplitPath(extra, &name)
        ScanFolder(list, extra, name = "" ? extra "\" : name "\", 1, main, start)
    }
    return list
}

; Adds the files below root level by level, so a time out loses only the deepest ones
ScanFolder(list, root, shown, isExtra, skipDir, start) {
    global SearchTime
    queue := [""]                       ; folders still to read, relative to root ("" or "sub\")
    i := 0
    while ++i <= queue.Length {
        rel := queue[i]
        Loop Files, root "\" rel "*", "FD" {
            if SearchTime > 0 && A_TickCount - start > SearchTime {
                list.partial := true
                return
            }
            if IsSkipped(A_LoopFileName, A_LoopFileAttrib)
                continue
            isDir := InStr(A_LoopFileAttrib, "D") > 0
            full := root "\" rel A_LoopFileName
            list.Push({rel: shown rel A_LoopFileName, full: full, extra: isExtra, isDir: isDir})
            if isDir && full != skipDir
                queue.Push(rel A_LoopFileName "\")
        }
    }
}

; Flat menu of the files whose name or folder contains every word of q. Results from Folder go before ExtraFolder,
; then names starting with the first word, then folders before files.
; The first two items are the "Search:" line and a separator, so the results start at position info.off.
FillSearch(index, q) {
    global menus, SearchMax
    words := StrSplit(q, " ")
    first := ""
    for w in words
        if w != "" {
            first := w
            break
        }

    hits := ""
    for i, file in index {
        SplitPath(file.rel, &name)
        hay := file.isDir ? file.rel : RegExReplace(file.rel, "\.[^.\\]*$")      ; files without the extension
        ok := true
        for w in words {
            if w != "" && !InStr(hay, w) {
                ok := false
                break
            }
        }
        if ok
            hits .= file.extra . (first != "" && InStr(name, first) = 1 ? 0 : 1) . (file.isDir ? 0 : 1) "|" name "|" i "`n"
    }
    names := []
    if hits != "" {
        for line in StrSplit(Sort(RTrim(hits, "`n")), "`n")
            names.Push(index[Integer(StrSplit(line, "|")[3])])
    }
    total := names.Length
    if SearchMax > 0 && total > SearchMax
        names.RemoveAt(SearchMax + 1, total - SearchMax)

    m := Menu()
    paths := []                         ; full paths of the results, in menu order
    head := "Search: " StrReplace(q, "&", "&&") . (index.partial ? "  (partial)" : "")
    if names.Length = 0 {
        m.Add(head "  (no matches)", (*) => 0)
        info := {menu: m, dir: "", names: paths, loaded: true, off: 1, depth: 0}
    } else {
        m.Add(head, (*) => 0)
        m.Add()
        used := Map()
        used.CaseSense := false
        for file in names {
            full := file.full
            paths.Push(full)
            SplitPath(file.rel, &name, &sub)
            ; the folder goes after a tab (right-aligned), which also keeps equal names from different folders apart
            label := StrReplace(Shorten(name), "&", "&&") . (sub != "" ? "`t" StrReplace(Shorten(sub), "&", "&&") : "")
            label := UniqueLabel(label, used)
            m.Add(label, RunItem.Bind(full))
            SetItemIcon(m, label, full)
        }
        if total > names.Length {
            moreLabel := "(+" total - names.Length " more, keep typing)"
            m.Add()
            m.Add(moreLabel, (*) => 0)
            m.Disable(moreLabel)
        }
        info := {menu: m, dir: "", names: paths, loaded: true, off: 2, depth: 0}
    }
    LimitHeight(m)
    menus[m.Handle] := info
    return info
}

; Cuts the middle of a long name, keeping its end (extension)
Shorten(text) {
    global MaxLength
    if MaxLength <= 0 || StrLen(text) <= MaxLength
        return text
    tail := Min(12, MaxLength // 3)
    return SubStr(text, 1, MaxLength - tail - 1) "…" SubStr(text, StrLen(text) - tail + 1)
}

; Menu.Add with an existing name changes that item instead of adding one, so shortened names must stay unique
UniqueLabel(label, used) {
    result := label
    while used.Has(result)
        result := label " (" A_Index + 1 ")"
    used[result] := true
    return result
}

; True for items hidden by the ShowHidden / Exclude settings (files and folders)
IsSkipped(name, attrib) {
    global ShowHidden, Exclude
    if !ShowHidden && InStr(attrib, "H")
        return true
    for mask in StrSplit(Exclude, "|", " ") {
        if mask = ""
            continue
        re := RegExReplace(mask, "[\\.^$+()\[\]{}]", "\$0")            ; escape regex characters
        re := StrReplace(StrReplace(re, "*", ".*"), "?", ".")
        if RegExMatch(name, "i)^" re "$")
            return true
    }
    return false
}

; Limits the menu height; Windows adds scroll arrows when the items do not fit
LimitHeight(m) {
    global maxPx
    mi := Buffer(A_PtrSize = 8 ? 40 : 28, 0)            ; MENUINFO
    NumPut("uint", mi.Size, "uint", 0x1, mi)            ; cbSize, fMask = MIM_MAXHEIGHT
    NumPut("uint", maxPx, mi, 12)                       ; cyMax, 0 = default
    DllCall("SetMenuInfo", "ptr", m.Handle, "ptr", mi)
}

; Fills a submenu right before it is shown
InitPopup(wParam, lParam, msg, hwnd) {
    global menus
    if !menus.Has(wParam)
        return
    info := menus[wParam]
    if info.loaded
        return
    FillMenu(info)
    info.menu.Delete("...")             ; removed last, so the menu is never empty
}

; Cursor position, moved out of the taskbar to the nearest point of the monitor's work area
ClampToWorkArea(&x, &y) {
    global maxPx, MaxHeight
    CoordMode("Mouse", "Screen")
    MouseGetPos(&x, &y)
    Loop MonitorGetCount() {
        MonitorGet(A_Index, &ml, &mt, &mr, &mb)
        if x >= ml && x < mr && y >= mt && y < mb {
            MonitorGetWorkArea(A_Index, &wl, &wt, &wr, &wb)
            x := Min(Max(x, wl), wr - 1)
            y := Min(Max(y, wt), wb - 1)
            maxPx := (wb - wt) * MaxHeight // 100
            return
        }
    }
}

; Catches RMB/MMB/Delete and typed text inside the popup menu (native menus only report LMB)
MenuMsgFilter(code, wParam, lParam) {
    global pending, menus, query, firstPos
    if code = 2 {                       ; MSGF_MENU
        msg := NumGet(lParam, A_PtrSize, "uint")
        key := NumGet(lParam, 2 * A_PtrSize, "uptr")
        if msg = 0x0113 && key = 0x4C41 {   ; WM_TIMER from ShowMenu: the menu is up, highlight the first result
            DllCall("KillTimer", "ptr", A_ScriptHwnd, "uptr", 0x4C41)
            if hMenuWnd := DllCall("FindWindowW", "str", "#32768", "ptr", 0, "ptr")
                DllCall("PostMessageW", "ptr", hMenuWnd, "uint", 0x01E5, "ptr", firstPos, "ptr", 0)   ; MN_SELECTITEM
        }
        if msg = 0x0100 && key = 0x0D && query != "" && !HotItem() {   ; Enter with no result highlighted: run the first one
            for hMenu, info in menus
                if info.names.Length {
                    pending := [info, 0, "E"]
                    DllCall("EndMenu")
                    return 1
                }
        }
        ; Typed text goes to the filter (a space only after the first character, before that it keeps its menu meaning)
        if msg = 0x0102 && key >= 32 && key != 127 && !(key = 32 && query = "") {   ; WM_CHAR
            query .= Chr(key)
            pending := [0, 0, "Q"]
            DllCall("EndMenu")
            return 1
        }
        if msg = 0x0100 && query != "" && (key = 8 || key = 32) {   ; WM_KEYDOWN: Backspace / Space while filtering
            query := key = 8 ? SubStr(query, 1, -1) : query " "
            pending := [0, 0, "Q"]
            DllCall("EndMenu")
            return 1
        }
        if msg = 0x0100 && key = 0x2E {   ; WM_KEYDOWN, VK_DELETE
            if hot := HotItem() {
                pending := [hot[1], hot[2], "D"]
                DllCall("EndMenu")
                return 1
            }
        }
        if msg = 0x0205 || msg = 0x0208 {   ; WM_RBUTTONUP / WM_MBUTTONUP
            pt := NumGet(lParam, 4 * A_PtrSize + 4, "int64")
            for hMenu, info in menus {      ; the root menu or any opened submenu
                idx := DllCall("MenuItemFromPoint", "ptr", A_ScriptHwnd, "ptr", hMenu, "int64", pt, "int")
                if idx >= info.off && idx < info.off + info.names.Length {
                    pending := [info, idx - info.off, msg = 0x0205 ? "R" : "M"]
                    DllCall("EndMenu")
                    return 1
                }
            }
        }
    }
    return DllCall("CallNextHookEx", "ptr", 0, "int", code, "ptr", wParam, "ptr", lParam, "ptr")
}

; Native menus ignore the mouse wheel: while the menu is open, turn it into Up/Down key presses
WheelHook(code, wParam, lParam) {
    static closed := 0
    if code >= 0 && wParam = 0x020A {                   ; WM_MOUSEWHEEL
        ; Keys go to the deepest open submenu, so first close the ones opened from the menu under the mouse
        ; (not twice in a row: the windows may still be there until the posted keys are processed)
        if A_TickCount - closed > 100 {
            Loop SubmenusBelow(NumGet(lParam, 0, "int64")) {
                PostKey(0x25)                           ; VK_LEFT
                closed := A_TickCount
            }
        }
        vk := NumGet(lParam, 10, "short") < 0 ? 0x28 : 0x26     ; high word of mouseData: wheel delta
        Loop 3
            PostKey(vk)
        return 1
    }
    return DllCall("CallNextHookEx", "ptr", 0, "int", code, "ptr", wParam, "ptr", lParam, "ptr")
}

PostKey(vk) {
    DllCall("PostMessageW", "ptr", A_ScriptHwnd, "uint", 0x0100, "ptr", vk, "ptr", 0)   ; WM_KEYDOWN
}

; Number of open submenus below the menu at screen point pt (0 if there is no menu of ours there)
SubmenusBelow(pt) {
    global menus
    hwnd := DllCall("WindowFromPoint", "int64", pt, "ptr")
    if !hwnd || WinGetClass(hwnd) != "#32768"
        return 0
    hMenu := DllCall("SendMessageW", "ptr", hwnd, "uint", 0x01E1, "ptr", 0, "ptr", 0, "ptr")    ; MN_GETHMENU
    if !menus.Has(hMenu)
        return 0
    depth := menus[hMenu].depth
    n := 0, w := 0
    while w := DllCall("FindWindowExW", "ptr", 0, "ptr", w, "str", "#32768", "ptr", 0, "ptr") {
        if !DllCall("IsWindowVisible", "ptr", w)
            continue
        h := DllCall("SendMessageW", "ptr", w, "uint", 0x01E1, "ptr", 0, "ptr", 0, "ptr")
        if menus.Has(h) && menus[h].depth > depth
            n++
    }
    return n
}

; Returns [info, index] of the highlighted item (mouse hover or keyboard), preferring the deepest
; submenu: a parent folder item stays highlighted while its submenu is open
HotItem() {
    global menus
    best := ""
    for hMenu, info in menus {
        Loop info.names.Length {
            st := DllCall("GetMenuState", "ptr", hMenu, "uint", A_Index - 1 + info.off, "uint", 0x400, "uint")   ; MF_BYPOSITION
            if st = 0xFFFFFFFF || !(st & 0x80)      ; error / not MF_HILITE
                continue
            if !best || info.depth > best[1].depth
                best := [info, A_Index - 1]
        }
    }
    return best
}

; Double-click detection on empty taskbar space
TaskbarClick(*) {
    static last := 0, lx := 0, ly := 0
    if !TaskbarDblClick || !TaskbarEmptySpot(&x, &y) {
        last := 0
        return
    }
    ; Same rule as Windows: within the double-click time and the double-click rectangle
    if last && A_TickCount - last <= DllCall("GetDoubleClickTime")
        && Abs(x - lx) <= DllCall("GetSystemMetrics", "int", 36) // 2    ; SM_CXDOUBLECLK
        && Abs(y - ly) <= DllCall("GetSystemMetrics", "int", 37) // 2 {  ; SM_CYDOUBLECLK
        last := 0
        KeyWait("LButton")              ; show on release, otherwise the menu eats the click
        ShowMenu()
    } else {
        last := A_TickCount, lx := x, ly := y
    }
}

; True if the cursor is over empty taskbar space (not over a button)
TaskbarEmptySpot(&x, &y) {
    CoordMode("Mouse", "Screen")
    MouseGetPos(&x, &y, &hwnd, &ctrl)
    if !hwnd
        return false
    cls := WinGetClass(hwnd)
    if cls != "Shell_TrayWnd" && cls != "Shell_SecondaryTrayWnd"
        return false
    ; Containers of the taskbar content (Windows 10 and 11); start button, clock, tray etc. are rejected
    ctrlOk := ctrl = "" || RegExMatch(ctrl, "^(MSTaskListWClass|MSTaskSwWClass|ReBarWindow32|Windows\.UI\.Composition\.DesktopWindowContentBridge)")
    if !ctrlOk
        return false

    ; Ask UI Automation what is under the cursor; empty space is a container, not a button
    static uia := ""
    el := 0, type := 0
    try {
        if !IsObject(uia)
            uia := ComObject("{FF48DBA4-60EF-4201-AA87-54103EEF594E}", "{30CBE57D-D9D0-452A-AB13-7AC5AC4825EE}")
        ComCall(7, uia, "int64", (y << 32) | (x & 0xFFFFFFFF), "ptr*", &el)   ; ElementFromPoint
        ComCall(21, el, "int*", &type)                                        ; CurrentControlType
        ObjRelease(el)
    } catch {
        return false
    }
    ; ToolBar, Pane, Window, Group
    return type = 50021 || type = 50033 || type = 50032 || type = 50026
}

; LMB / Enter (Shift held = run as admin)
RunItem(path, *) {
    RunPath(path, GetKeyState("Shift"))
}

RunPath(path, admin := false) {
    if !FileExist(path)
        return
    if DirExist(path) {                     ; a folder from the search results
        OpenFolder(path)
        return
    }
    if RegExMatch(path, "i)\.lnk$") {       ; shortcut to a folder (also \\server\share): TC tab or Explorer
        target := ""
        try FileGetShortcut(path, &target)
        if target != "" && DirExist(target) {
            OpenFolder(target)
            return
        }
    }
    try Run((admin ? "*RunAs " : "") '"' path '"')
}

; Path to the running Total Commander exe, or "" if it is not running
TCPath() {
    hwnd := WinExist("ahk_class TTOTAL_CMD")
    if !hwnd
        return ""
    try return WinGetProcessPath(hwnd)
    return EnvGet("COMMANDER_EXE")      ; fallback if the process path is not readable
}

OpenFolder(path) {
    exe := TCPath()
    try {
        if exe != ""
            Run('"' exe '" /O /T /S /L="' path '"')     ; new tab in the active panel
        else
            Run('explorer "' path '"')
    }
}

ShowProperties(path) {
    try Run('properties "' path '"')
}

; Recycle Bin. Windows 10+ does not ask by default, so ConfirmDelete adds our own question; otherwise it is
; the Explorer "Delete" command. For a .lnk only the shortcut is deleted, not its target.
DeleteItem(path) {
    global ConfirmDelete
    SplitPath(path, &name, &dir, , , &drive)
    isDir := DirExist(path)
    if ConfirmDelete = 2 || (ConfirmDelete = 1 && isDir) {
        type := ""
        try type := DriveGetType(drive "\")
        noBin := SubStr(path, 1, 2) = "\\" || type = "Network" || type = "Removable"
        text := (noBin ? "Delete PERMANENTLY (there is no Recycle Bin here)" : "Move to the Recycle Bin")
            . (isDir ? " the folder with all its contents?" : " the file?") "`n`n" path
        if MsgBox(text, "Launcher", "YesNo Icon! Default2 0x40000") = "Yes"
            try FileRecycle(path)       ; never asks again
        return
    }
    try ComObject("Shell.Application").Namespace(dir).ParseName(name).InvokeVerb("delete")
}

Reveal(path) {
    exe := TCPath()
    try {
        if exe != ""
            Run('"' exe '" /O /T /S /P "' path '"')     ; new tab in the active panel, cursor on the item
        else
            Run('explorer /select,"' path '"')
    }
}

; The same icon Explorer shows (exe, dll, shortcuts, folders, registered file types), without the shortcut arrow
SetItemIcon(m, label, path) {
    static size := A_PtrSize + 688                      ; SHFILEINFOW
    info := Buffer(size, 0)
    if DllCall("shell32\SHGetFileInfoW", "str", path, "uint", 0, "ptr", info, "uint", size
        , "uint", 0x101, "uptr")                        ; SHGFI_ICON | SHGFI_SMALLICON
        try m.SetIcon(label, "HICON:" NumGet(info, 0, "ptr"))   ; the menu takes ownership of the icon
}

; The user's Downloads folder, also when it was moved
DownloadsDir() {
    try return ExpandEnv(RegRead("HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders"
        , "{374DE290-123F-4565-9164-39C4925E467B}"))
    return EnvGet("USERPROFILE") "\Downloads"
}

ExpandEnv(s) {
    n := DllCall("ExpandEnvironmentStringsW", "str", s, "ptr", 0, "uint", 0, "uint")
    buf := Buffer(n * 2)
    DllCall("ExpandEnvironmentStringsW", "str", s, "ptr", buf, "uint", n)
    return StrGet(buf)
}

; ===== Settings =====

; Saved settings; missing values get the defaults
ln_Read() {
    global ln_ini
    get := (key, def) => IniRead(ln_ini, "settings", key, def)
    num := (key, def) => IsInteger(v := get(key, def)) ? Integer(v) : def
    return {folder: get("folder", A_Programs), extra: get("extra", DownloadsDir())
        , hotkey: get("hotkey", "Z"), dblclick: num("dblclick", 1), maxheight: num("maxheight", 50)
        , maxlength: num("maxlength", 60), searchmax: num("searchmax", 20), searchtime: num("searchtime", 1000)
        , confirm: num("confirmdelete", 1), hidden: num("showhidden", 0)
        , exclude: get("exclude", "desktop.ini|Thumbs.db"), theme: get("theme", "system")}
}

; Writes everything except the theme, which is stored only when its checkbox is clicked
ln_Write(c) {
    global ln_ini
    if !FileExist(ln_ini)
        FileAppend("[settings]`r`n", ln_ini, "UTF-16")     ; otherwise IniWrite makes an ANSI file
    for key, value in Map("folder", c.folder, "extra", c.extra, "hotkey", c.hotkey, "dblclick", c.dblclick
        , "maxheight", c.maxheight, "maxlength", c.maxlength, "searchmax", c.searchmax, "searchtime", c.searchtime
        , "confirmdelete", c.confirm, "showhidden", c.hidden, "exclude", c.exclude)
        IniWrite(value, ln_ini, "settings", key)
}

; Puts the saved settings to work (on start and after Save)
ln_Apply() {
    global
    static hotkeyOn := "", clickOn := false
    local c := ln_Read()
    if !FileExist(ln_ini)
        try ln_Write(c)

    Folder := ExpandEnv(c.folder), ExtraFolder := ExpandEnv(c.extra)
    ; a folder from the command line wins, only when the script is run directly
    if A_Args.Length && A_LineFile = A_ScriptFullPath
        Folder := ExpandEnv(A_Args[1])
    ShowHotkey := c.hotkey, TaskbarDblClick := c.dblclick
    MaxHeight := c.maxheight, MaxLength := c.maxlength, SearchMax := c.searchmax, SearchTime := c.searchtime
    ConfirmDelete := c.confirm, ShowHidden := c.hidden, Exclude := c.exclude

    if hotkeyOn != ""
        try Hotkey(hotkeyOn, "Off")
    hotkeyOn := ""
    if ShowHotkey != "" {
        try {
            Hotkey("#" ShowHotkey, ln_Hotkey, "On")
            hotkeyOn := "#" ShowHotkey
        } catch
            MsgBox("Invalid hotkey: Win+" ShowHotkey, "Launcher", "Icon!")
    }
    if hotkeyOn = ""                    ; never leave the menu without a way to open it
        TaskbarDblClick := 1
    if TaskbarDblClick && !clickOn {
        Hotkey("~LButton", TaskbarClick)
        clickOn := true
    }
    ln_MenuTheme()
}

ln_Hotkey(*) {
    ShowMenu()
}

ln_IsDark() {
    theme := ln_Read().theme
    if theme != "system"
        return theme = "dark"
    try return !RegRead("HKCU\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme")
    return false
}

; Dark/light popup menus via the undocumented uxtheme API (Windows 10 1903+), ignored if unavailable
ln_MenuTheme() {
    try {
        ux := DllCall("LoadLibrary", "str", "uxtheme", "ptr")
        DllCall(DllCall("GetProcAddress", "ptr", ux, "ptr", 135, "ptr"), "int", ln_IsDark() ? 2 : 3)  ; SetPreferredAppMode
        DllCall(DllCall("GetProcAddress", "ptr", ux, "ptr", 136, "ptr"))                             ; FlushMenuThemes
    }
}

; The settings window. c = values to show (the saved ones by default), pos = where (centered by default)
ln_Settings(c := 0, pos := "") {
    global ln_window, ln_ctl
    if ln_window && pos = "" {
        ln_window.Show()
        return
    }
    if !c
        c := ln_Read()
    dark := ln_IsDark()
    g := Gui("-MinimizeBox -MaximizeBox", "Launcher settings")
    if dark
        g.BackColor := "202020"
    g.SetFont("s9 " (dark ? "cE0E0E0" : "c000000"), "Segoe UI")
    edit := dark ? " Background2D2D2D" : ""
    ctl := {}

    g.AddText("xm ym+4 w110", "Folder")
    ctl.folder := g.AddEdit("x130 yp-3 w330 r1" edit, c.folder)
    browse1 := g.AddButton("x+6 yp-1 w30", "…")
    browse1.OnEvent("Click", (*) => ln_Browse(ctl.folder))
    g.AddText("xm y+12 w110", "Extra folder")
    ctl.extra := g.AddEdit("x130 yp-3 w330 r1" edit, c.extra)
    browse2 := g.AddButton("x+6 yp-1 w30", "…")
    browse2.OnEvent("Click", (*) => ln_Browse(ctl.extra))

    keys := ["(none)"]
    for ch in StrSplit("ABCDEFGHIJKMNOPQRSTUVWXYZ0123456789")    ; no L: Windows keeps Win+L
        keys.Push(ch)
    Loop 12
        keys.Push("F" A_Index)
    chosen := 1
    for i, k in keys
        if k = c.hotkey
            chosen := i
    g.AddText("xm y+14 w110", "Hotkey")
    g.AddText("x130 yp", "Win +")
    ctl.hotkey := g.AddDropDownList("x172 yp-3 w80 Choose" chosen, keys)
    ctl.dblclick := ln_Check(g, "x130 y+10", "Double-click on empty taskbar space", c.dblclick, &dblText)
    ctl.dblText := dblText, ctl.color := dark ? "cE0E0E0" : "c000000"

    number := (label, value, hint) => (
        g.AddText("xm y+12 w110", label),
        e := g.AddEdit("x130 yp-3 w80 r1 Number" edit, value),
        g.AddText("x+8 yp+3", hint),
        e)
    ctl.maxheight  := number("Menu height", c.maxheight, "% of the screen, 0 = full")
    ctl.maxlength  := number("Name length", c.maxlength, "characters, 0 = no limit")
    ctl.searchmax  := number("Search results", c.searchmax, "0 = no limit")
    ctl.searchtime := number("Search time", c.searchtime, "ms to collect files, 0 = no limit")

    g.AddText("xm y+14 w110", "Confirm Delete")
    ctl.confirm := g.AddDropDownList("x130 yp-3 w160 Choose" (c.confirm = 2 ? 2 : c.confirm = 0 ? 3 : 1)
        , ["for folders", "for everything", "as Windows does"])
    ctl.hidden := ln_Check(g, "x130 y+10", "Show hidden files", c.hidden)
    g.AddText("xm y+14 w110", "Exclude")
    ctl.exclude := g.AddEdit("x130 yp-3 w366 r1" edit, c.exclude)
    g.AddText("x130 y+4", "names separated by |, * and ? allowed")

    themeBox := ln_Check(g, "xm y+22", "Dark theme", dark, &themeText, (*) => ln_ToggleTheme())
    save := g.AddButton("x324 yp-5 w82 Default", "Save")
    save.OnEvent("Click", (*) => ln_Save())
    cancel := g.AddButton("x+8 yp w82", "Cancel")
    cancel.OnEvent("Click", (*) => ln_Close())
    g.OnEvent("Close", (*) => ln_Close())
    g.OnEvent("Escape", (*) => ln_Close())

    ctl.hotkey.OnEvent("Change", (*) => ln_KeepOneTrigger())

    if dark {
        try DllCall("dwmapi\DwmSetWindowAttribute", "ptr", g.Hwnd, "int", 20, "int*", 1, "int", 4)   ; title bar
        for hwnd, control in g
            try DllCall("uxtheme\SetWindowTheme", "ptr", hwnd, "str"
                , control.Type = "Edit" || control.Type = "DDL" ? "DarkMode_CFD" : "DarkMode_Explorer", "ptr", 0)
    }
    ln_window := g, ln_ctl := ctl
    ln_KeepOneTrigger()
    g.Show(pos)
    save.Focus()                        ; not a path field, so long paths are shown from the start
}

; A checkbox with its own text label: a themed checkbox ignores the text color in the dark theme.
; text receives the label control, action (optional) runs after every click
ln_Check(g, place, label, value, &text := 0, action := 0) {
    box := g.AddCheckbox(place " w18 h18" (value ? " Checked" : ""))
    text := g.AddText("x+2 yp+1", label)
    text.OnEvent("Click", (*) => box.Enabled && (box.Value := !box.Value, action && action()))
    if action
        box.OnEvent("Click", action)
    return box
}

; The menu must stay reachable: without a hotkey the double-click is checked and grayed out
ln_KeepOneTrigger() {
    global ln_ctl
    none := ln_ctl.hotkey.Value = 1
    if none
        ln_ctl.dblclick.Value := 1
    ln_ctl.dblclick.Enabled := !none
    ln_ctl.dblText.SetFont(none ? "c808080" : ln_ctl.color)     ; a disabled text control looks embossed
}

ln_Browse(box) {
    global ln_window
    ln_window.Opt("+OwnDialogs")
    if dir := DirSelect("*" ExpandEnv(box.Value), 3)
        box.Value := dir
}

; Values currently in the window
ln_Values() {
    global ln_ctl
    int := (box) => IsInteger(box.Value) ? Integer(box.Value) : 0
    return {folder: Trim(ln_ctl.folder.Value), extra: Trim(ln_ctl.extra.Value)
        , hotkey: ln_ctl.hotkey.Value = 1 ? "" : ln_ctl.hotkey.Text, dblclick: ln_ctl.dblclick.Value
        , maxheight: Min(int(ln_ctl.maxheight), 100), maxlength: int(ln_ctl.maxlength)
        , searchmax: int(ln_ctl.searchmax), searchtime: int(ln_ctl.searchtime)
        , confirm: [1, 2, 0][ln_ctl.confirm.Value], hidden: ln_ctl.hidden.Value
        , exclude: Trim(ln_ctl.exclude.Value)}
}

ln_Save() {
    global ln_window
    c := ln_Values()
    ln_window.Opt("+OwnDialogs")
    if !DirExist(ExpandEnv(c.folder)) {
        MsgBox("Folder not found:`n" c.folder, "Launcher", "Icon!")
        return
    }
    if c.extra != "" && !DirExist(ExpandEnv(c.extra)) {
        MsgBox("Extra folder not found (leave it empty to turn it off):`n" c.extra, "Launcher", "Icon!")
        return
    }
    try ln_Write(c)
    catch as e {
        MsgBox("Cannot save the settings:`n" e.Message, "Launcher", "Icon!")
        return
    }
    ln_Close()
    ln_Apply()
}

ln_Close() {
    global ln_window, ln_ctl
    ln_window.Destroy()
    ln_window := 0, ln_ctl := 0
}

; Saves the chosen theme and redraws the window in the same place, keeping what is typed in it
ln_ToggleTheme() {
    global ln_ini, ln_window
    theme := ln_IsDark() ? "light" : "dark"
    c := ln_Values()
    ln_window.GetPos(&x, &y)
    if !FileExist(ln_ini)
        FileAppend("[settings]`r`n", ln_ini, "UTF-16")
    try IniWrite(theme, ln_ini, "settings", "theme")
    ln_Close()
    ln_MenuTheme()
    ln_Settings(c, "x" x " y" y)
}
