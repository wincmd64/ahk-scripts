/*
LAUNCHER. Shows a popup menu with the contents of one folder for quick launching.
Items are listed with their icons: folders first, then files and shortcuts, each sorted alphabetically.
Subfolders become submenus that are loaded only when you open them. The folder is re-read
on every show, so changes appear at once. A shortcut (.lnk) to a folder, including
\\server\share, opens in a new Total Commander tab if it is running, otherwise in Explorer.

Show the menu:
  Win+Z (change with ShowHotkey)  |  double-click on empty taskbar space

In the menu:
  Left click / Enter       run the item
  Shift + click / Enter    run as administrator
  Middle click             reveal the item (new tab in Total Commander with the cursor on it, or Explorer)
  Right click              show the item's Properties
  Delete                   move to recycle bin
  Mouse wheel              move up / down (scrolls long menus)
  Type text                filter: searches files and folders in all subfolders, every word must match (name or path);
                           Backspace erases, Esc closes, Enter runs the first match
*/

#Requires AutoHotkey v2.0
#SingleInstance Force

; ===== User settings =====
Folder          := ExpandEnv("%AppData%\Microsoft\Windows\Start Menu\Programs") ; <------------------------- folder with shortcuts
ExtraFolder     := DownloadsDir()       ; one more folder: submenu below a separator, searched too ("" = none)
ShowHotkey      := "#z"                 ; hotkey to show the menu (# = Win)
TaskbarDblClick := 1                    ; 1 = double-click on empty taskbar space shows the menu
DarkMenu        := "auto"               ; "auto" = follow the Windows app theme, 1 = dark, 0 = light
MaxHeight       := 50                   ; max menu height, % of the screen; scroll arrows and wheel above it (0 = full)
MaxLength       := 60                   ; longer names are shortened with "…" in the middle (0 = no limit)
SearchMax       := 20                   ; max results shown while filtering (0 = no limit)
SearchTime      := 1000                 ; max ms to collect files for the filter (0 = no limit)
ConfirmDelete   := 1                    ; Delete key asks first: 1 = for folders, 2 = for everything, 0 = as Windows does
ShowHidden      := 0                    ; 1 = show hidden files and folders
Exclude         := "desktop.ini|Thumbs.db"   ; names never shown, separated by |, * and ? allowed (e.g. "*.tmp")
Debug           := 0                    ; 1 = message box with taskbar element info on every taskbar click (also copied to the clipboard)
; =========================

; The folder can also come from the command line; %Vars% are expanded, so "%AppData%\..." works too
if A_Args.Length
    Folder := ExpandEnv(A_Args[1])

menus   := Map()                        ; HMENU -> {menu, dir, names, loaded} for the root menu and its submenus
maxPx   := 0                            ; MaxHeight in pixels for the current monitor
pending := ""                           ; [info, index, "R"|"M"|"D"|"E"|"Q"] set by the menu hook
query   := ""                           ; text typed while the menu is open (the filter), set by the menu hook

hookCb := CallbackCreate(MenuMsgFilter, "F", 3)
wheelCb := CallbackCreate(WheelHook, "F", 3)
OnMessage(0x0117, InitPopup)            ; WM_INITMENUPOPUP: a submenu is about to open

; Dark/light popup menus via the undocumented uxtheme API (Windows 10 1903+), ignored if unavailable
dark := DarkMenu
if DarkMenu = "auto" {
    dark := 0
    try dark := !RegRead("HKCU\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme")
}
try {
    ux := DllCall("LoadLibrary", "str", "uxtheme", "ptr")
    DllCall(DllCall("GetProcAddress", "ptr", ux, "ptr", 135, "ptr"), "int", dark ? 2 : 3)   ; SetPreferredAppMode
    DllCall(DllCall("GetProcAddress", "ptr", ux, "ptr", 136, "ptr"))                        ; FlushMenuThemes
}

try
    Hotkey(ShowHotkey, (*) => ShowMenu())
catch {
    MsgBox("Invalid hotkey: " ShowHotkey)
    ExitApp
}

if TaskbarDblClick
    Hotkey("~LButton", TaskbarClick)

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
    if !TaskbarEmptySpot(&x, &y) {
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
    if !ctrlOk && !Debug
        return false

    ; Ask UI Automation what is under the cursor; empty space is a container, not a button
    static uia := ""
    el := 0, type := 0, info := ""
    try {
        if !IsObject(uia)
            uia := ComObject("{FF48DBA4-60EF-4201-AA87-54103EEF594E}", "{30CBE57D-D9D0-452A-AB13-7AC5AC4825EE}")
        ComCall(7, uia, "int64", (y << 32) | (x & 0xFFFFFFFF), "ptr*", &el)   ; ElementFromPoint
        ComCall(21, el, "int*", &type)                                        ; CurrentControlType
        if Debug
            info := "UIA class: " UIAString(el, 30) "`nUIA id: " UIAString(el, 29) "`nUIA name: " UIAString(el, 23)
        ObjRelease(el)
    } catch as e {
        if Debug
            DebugBox("UIA error: " e.Message)
        return false
    }
    ; ToolBar, Pane, Window, Group
    empty := ctrlOk && (type = 50021 || type = 50033 || type = 50032 || type = 50026)
    if Debug
        DebugBox("Window: " cls "`nControl: " ctrl "`nPos: " x ", " y "`nUIA type: " type "`n" info
            "`nEmpty spot: " (empty ? "yes" : "no"))
    return empty
}

DebugBox(text) {
    A_Clipboard := text
    MsgBox(text "`n`n(copied to clipboard)", "Launcher debug", 0x40000)
}

UIAString(el, idx) {
    p := 0
    ComCall(idx, el, "ptr*", &p)
    str := p ? StrGet(p) : ""
    DllCall("oleaut32\SysFreeString", "ptr", p)
    return str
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
