/*
    CertViewer - viewer for .cer and .crt certificates
    
    Shows the key fields of a certificate in a small Notepad-like window: full name, tax ID,
    locality, organization, key usage (red if it is not "Digital Signature, Non-Repudiation"),
    issuer and validity period (red if expired).
    Renames the file to "City. Full name.ext", walks through the certificates of the folder and deletes them.
    
    Start:     compile to exe and use it in SendTo / Total Commander, or run with a file as the argument
               (with no argument a file dialog opens). A second launch hands its file to the running window.
    Keys:      F2 rename (asks first) | Del delete (to the Recycle Bin) | Ctrl+O open | Esc exit
               mouse wheel over the window = previous / next file | Ctrl+wheel = text zoom (kept between files)
               drag and drop a file onto the window | right click: Copy / Select All, on the status bar: copy name / path
*/

#Requires AutoHotkey v2.0
#SingleInstance Off   ; single instance is handled below (a later launch hands its file to the running one)
#NoTrayIcon

; ===== User settings =====
cfg_FontName := ""             ; "" = system default font, or e.g. "Consolas", "Segoe UI"
cfg_FontSize := 10             ; text size in points
cfg_Theme := "system"          ; "system" (follow the Windows app theme), "dark" or "light"
cfg_AlwaysOnTop := true        ; keep the window above other windows
cfg_TextMargin := 8            ; left / right padding of the text, in pixels
; =========================

; Current window and state (updated every time a certificate is shown)
g := ""
certPath := newPath := ""
canRename := false
subCb := 0         ; callback of the current window's RichEdit subclass
prevPath := ""     ; previous / next .cer or .crt file of the folder ("" = none)
nextPath := ""
cv_theme := cfg_Theme          ; current theme; File > Dark Mode changes it for this session
cv_appModeForced := false      ; true after the process was switched to the dark app mode
cv_zoomNum := 0, cv_zoomDen := 0   ; text zoom (Ctrl+wheel) carried over to the next certificate; 0 = default
cv_re := ""                        ; text field of the current window
cv_title := "CertViewer v" FormatTime(FileGetTime(A_ScriptFullPath, "M"), "yyyy.MM.dd")   ; version = date of this file

DllCall("LoadLibrary", "Str", "Msftedit.dll")   ; provides the RICHEDIT50W control

; Hotkeys work only while our window is active
HotIf((*) => CvActive())
Hotkey("F2", (*) => DoRename())
Hotkey("Del", (*) => DoDelete())
Hotkey("^vk4F", (*) => OpenDialog())  ; Ctrl+O (physical O key, any keyboard layout)
; Mouse wheel over the window: up = previous file, down = next file
HotIf((*) => CvActive() && MouseOverGui())
Hotkey("WheelUp", (*) => WheelNav(-1))
Hotkey("WheelDown", (*) => WheelNav(1))
HotIf()

; Command line: file(s) from SendTo / Total Commander (only the first supported one is shown)
if !A_Args.Length {
    ; No arguments: show the selection dialog
    startPath := FileSelect(1, , "Select certificate", "Certificates (*.cer; *.crt)")
    if !startPath
        ExitApp
} else {
    startPath := FirstCert(A_Args) || A_Args[1]   ; unsupported file: ShowCert reports the error
}

; Full path (a relative path would be meaningless for the running instance)
Loop Files, startPath {
    startPath := A_LoopFileFullPath
    break
}

; Single instance: if the program is already running, hand the file over to it and exit
DetectHiddenWindows True
IPC_TITLE := "CER_rename_ipc_7f3a1c"
if (hOther := WinExist(IPC_TITLE " ahk_class AutoHotkeyGUI")) {
    SendPathToRunning(hOther, startPath)
    ExitApp
}

; First instance: hidden window that receives file paths (WM_COPYDATA) from later launches
ipcGui := Gui(, IPC_TITLE)
OnMessage(0x4A, OnCopyData)

if !ShowCert(startPath)
    ExitApp

; The first .cer / .crt file of a list ("" if there is none)
FirstCert(files) {
    for f in files
        if RegExMatch(f, "i)\.(cer|crt)$")
            return f
    return ""
}

; Sends a file path to the running instance (WM_COPYDATA)
SendPathToRunning(hwnd, path) {
    DllCall("user32\AllowSetForegroundWindow", "UInt", 0xFFFFFFFF)   ; ASFW_ANY: let the running instance take focus
    size := (StrLen(path) + 1) * 2
    buf := Buffer(size, 0)
    StrPut(path, buf, "UTF-16")
    cds := Buffer(3 * A_PtrSize, 0)            ; COPYDATASTRUCT: dwData, cbData, lpData
    NumPut("Ptr", 1, cds, 0)
    NumPut("UInt", size, cds, A_PtrSize)
    NumPut("Ptr", buf.Ptr, cds, 2 * A_PtrSize)
    DllCall("user32\SendMessageW", "Ptr", hwnd, "UInt", 0x4A, "Ptr", 0, "Ptr", cds)   ; WM_COPYDATA
}

; Receives a path from a later launch and shows that file in the current window
OnCopyData(wParam, lParam, msg, hwnd) {
    path := StrGet(NumGet(lParam, 2 * A_PtrSize, "Ptr"), "UTF-16")
    SetTimer(ShowCert.Bind(path), -10)   ; handle after returning, so the sender is not blocked
    return true
}

; Position / total / neighbours of a file among all .cer / .crt files of its folder (Explorer-like name order)
FolderInfo(dir, name) {
    pos := 1, total := 0, found := false, prevName := nextName := ""
    Loop Files, dir "\*", "F" {
        if !(A_LoopFileExt = "cer" || A_LoopFileExt = "crt")
            continue
        total++
        n := A_LoopFileName
        c := NameCmp(n, name)
        if (c = 0)
            found := true
        else if (c < 0) {
            pos++
            if (prevName = "" || NameCmp(n, prevName) > 0)
                prevName := n
        } else if (nextName = "" || NameCmp(n, nextName) < 0)
            nextName := n
    }
    if !found
        total++
    return {pos: pos, total: total, prev: prevName ? dir "\" prevName : "", next: nextName ? dir "\" nextName : ""}
}

NameCmp(a, b) => DllCall("shlwapi\StrCmpLogicalW", "WStr", a, "WStr", b, "Int")

; Reads the certificate and (re)builds the window; returns false on error (silent = no error message box)
ShowCert(path, silent := false) {
    global g, certPath, newPath, canRename, subCb, prevPath, nextPath, cv_zoomNum, cv_zoomDen, cv_re

    ; Remember the zoom the user set with Ctrl+wheel in the window that is about to be replaced
    if IsObject(cv_re) {
        n := Buffer(4, 0), d := Buffer(4, 0)
        try {
            SendMessage(0x4E0, n, d, cv_re)      ; EM_GETZOOM
            cv_zoomNum := NumGet(n, "UInt"), cv_zoomDen := NumGet(d, "UInt")
        }
    }

    SplitPath(path, &oldName, &dir, &ext)
    if !(ext = "cer" || ext = "crt") {
        if !silent
            MsgBox("Not a .cer / .crt file:`n" oldName, "Error", 16)
        return false
    }

    try data := FileRead(path, "RAW")
    catch {
        if !silent
            MsgBox("Could not read file:`n" path, "Error", 16)
        return false
    }
    data := ToDer(data, path)   ; PEM (base64 text) -> DER, DER stays as is

    ; Create certificate context
    if !(ctx := DllCall("crypt32\CertCreateCertificateContext", "UInt", 1, "Ptr", data, "UInt", data.Size, "Ptr")) {
        if !silent
            MsgBox("Could not parse certificate:`n" path, "Error", 16)
        return false
    }

    ; Extract required fields
    cn  := GetName(ctx, "2.5.4.3")           ; Subject -> Common Name
    loc := GetName(ctx, "2.5.4.7")           ; Subject -> Locality
    org := GetName(ctx, "2.5.4.10")          ; Subject -> Organization
    iss := GetName(ctx, "2.5.4.10", true)    ; Issuer  -> Organization
    inn := RegExReplace(GetName(ctx, "2.5.4.5"), "i)^[A-Z]+-")   ; SERIALNUMBER "TINUA-1234567890" -> digits
    notBefore := GetCertTime(ctx, 0)
    notAfter  := GetCertTime(ctx, 1)
    DllCall("crypt32\CertFreeCertificateContext", "Ptr", ctx)

    ; Validity line (dates in the user's regional format, no words); red if the certificate is expired
    validText := FormatTime(notBefore, "ShortDate") " – " FormatTime(notAfter, "ShortDate")
    validRed  := (A_Now > notAfter)

    kuByte    := GetKeyUsage(data)           ; first byte of Key Usage bits, or "" if not found
    usageText := (kuByte = "") ? NotFoundText() : KeyUsageText(kuByte)
    usageRed  := (kuByte = "") || (kuByte != 0xC0)   ; anything but "Digital Signature, Non-Repudiation (c0)" is red

    ; New file name: "City. Full name"
    newName := nPath := ""
    can := false
    if (cn && loc) {
        newName := RegExReplace(loc ". " cn, '[\\/:*?"<>|]', "_") "." ext
        nPath := dir "\" newName
        ; Rename only if the name differs and the target does not exist
        can := (newName != oldName) && !FileExist(nPath) && !usageRed   ; no rename for red (non-c0) certificates
    }

    ; Lines of the text field: [text, red?]
    lines := [[cn, false]]
    if inn
        lines.Push([inn, false])
    lines.Push([loc, false], [org, false], ["", false], [usageText, usageRed], [iss, false], [validText, validRed])

    text := ""
    for ln in lines
        text .= (A_Index > 1 ? "`r" : "") ln[1]

    ; Counter and neighbours among the .cer / .crt files of the folder
    info := FolderInfo(dir, oldName)

    ; Theme (set the app mode before the menus are created so that popup menus are dark too)
    dark := IsDark()
    SetAppMode(dark ? 2 : 0)

    ; Notepad-like window: menu bar, text field, status bar
    ng := Gui((cfg_AlwaysOnTop ? "+AlwaysOnTop " : "") "+Resize", cv_title)
    ng.MarginX := 0, ng.MarginY := 0
    ng.SetFont("s" cfg_FontSize, cfg_FontName)

    ; Menu bar: File, Commands; Prev / Next on the opposite (right) side
    mFile := Menu()
    mFile.Add("&Open...`tCtrl+O", (*) => OpenDialog())
    mFile.Add()
    mFile.Add("Dark Mode", ToggleDark)
    mFile.Add()
    mFile.Add("E&xit`tEsc", (*) => ExitApp())
    if dark                                    ; checked only if the dark theme is really in use
        mFile.Check("Dark Mode")
    mCmd := Menu()
    mCmd.Add("&Rename`tF2", (*) => DoRename())
    mCmd.Add("&Delete`tDel", (*) => DoDelete())
    mCmd.Add()
    mCmd.Add("&Show certificate", (*) => ShowInWindows())
    if !can
        mCmd.Disable("&Rename`tF2")
    bar := MenuBar()
    bar.Add("&File", mFile)
    bar.Add("&Commands", mCmd)
    bar.Add("< Prev", (*) => Nav(-1))
    bar.Add("Next >", (*) => Nav(1))
    if !info.prev
        bar.Disable("< Prev")
    if !info.next
        bar.Disable("Next >")
    ng.MenuBar := bar
    RightJustifyItem(bar, ng, 2)   ; "< Prev" and everything after it go to the right edge

    ; Measure the text with a hidden label (same font) to size the field
    meas := ng.Add("Text", "x0 y0 Hidden", StrReplace(text, "`r", "`n"))
    meas.GetPos(, , &tw, &th)
    fldW := Max(tw + 32, 480), fldH := th + 20   ; initial size of the text field

    ; Read-only, selectable text field (RichEdit, so single lines can be colored); no border, white background
    re := ng.Add("Custom", "ClassRICHEDIT50W x0 y0 w" fldW " h" fldH " +0x200844")   ; MULTILINE, AUTOVSCROLL, READONLY, VSCROLL
    SendMessage(0x443, 0, dark ? 0x1E1E1E : 0xFFFFFF, re)   ; EM_SETBKGNDCOLOR
    SendMessage(0xD3, 3, cfg_TextMargin | (cfg_TextMargin << 16), re)   ; EM_SETMARGINS: left / right
    re.Text := text
    if (cv_zoomNum && cv_zoomDen)
        SendMessage(0x4E1, cv_zoomNum, cv_zoomDen, re)   ; EM_SETZOOM
    cv_re := re
    if dark
        SetAllColor(re, 0xE6E6E6)             ; light text on the dark background
    redColor := dark ? 0x6B6BFF : 0x0000FF    ; COLORREF is BGR: red (lighter in the dark theme)
    pos := 0
    for ln in lines {
        if ln[2]
            ColorRange(re, pos, StrLen(ln[1]), redColor)
        pos += StrLen(ln[1]) + 1
    }

    ; RichEdit has no built-in context menu: subclass it and show our own (Copy / Select All)
    newCb := CallbackCreate(RichSubclass.Bind(re), , 6)
    DllCall("comctl32\SetWindowSubclass", "Ptr", re.Hwnd, "Ptr", newCb, "UPtr", 1, "UPtr", 0)

    ; Status bar: counter and file name
    sb := ng.Add("StatusBar")
    sb.SetParts(Round(90 * A_ScreenDPI / 96))   ; counter part, scaled for the display DPI
    sb.SetText(" (" info.pos "/" info.total ")", 1)
    sb.SetText(" " oldName, 2)

    ng.OnEvent("Escape", (*) => ExitApp())
    ng.OnEvent("Close", (*) => ExitApp())
    ng.OnEvent("DropFiles", OnDrop)
    ng.OnEvent("ContextMenu", (guiObj, ctrl, item, isRight, x, y) => StatusMenu(sb, oldName, path))
    ng.OnEvent("Size", (guiObj, minMax, w, h) => ResizeField(re, sb, minMax, w, h))

    ; Publish state for the hotkeys and commands
    certPath := path
    newPath := nPath
    canRename := can
    prevPath := info.prev
    nextPath := info.next

    if dark
        ApplyDarkTitle(ng)

    ; Keep position and size of the previous window; the first window is sized to its text
    sb.GetPos(, , , &sbh)
    w := fldW, h := fldH + sbh, opts := ""
    old := g
    if IsObject(old) {
        WinGetPos(&x, &y, , , "ahk_id " old.Hwnd)
        old.GetClientPos(, , &cw, &ch)
        if (cw > 200 && ch > 80)
            w := cw, h := ch
        opts := "x" x " y" y " "
    }
    ng.Show(opts "w" w " h" h)
    g := ng                               ; switch first: hotkey conditions must never see the destroyed window
    if IsObject(old)
        old.Destroy()
    ng.GetClientPos(, , &cw, &ch)
    ResizeField(re, sb, 0, cw, ch)

    ; Focus in the text field, caret before the first letter, nothing selected (like Notepad)
    re.Focus()
    SendMessage(0xB1, 0, 0, re)           ; EM_SETSEL 0,0
    SetTimer(Unselect.Bind(re), -50)      ; some systems select all text right after the focus change

    ; Free the previous window's subclass callback (its window is already destroyed)
    if subCb
        CallbackFree(subCb)
    subCb := newCb
    return true
}

; Subclass procedure of the RichEdit: right click / Apps key -> our menu; everything else is default
RichSubclass(re, hWnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) {
    if (uMsg = 0x205 || uMsg = 0x7B) {   ; WM_RBUTTONUP, WM_CONTEXTMENU
        ShowCopyMenu(re)
        return 0
    }
    return DllCall("comctl32\DefSubclassProc", "Ptr", hWnd, "UInt", uMsg, "UPtr", wParam, "Ptr", lParam, "Ptr")
}

; Menu: Copy (only when something is selected) and Select All
ShowCopyMenu(re) {
    s := Buffer(4, 0), e := Buffer(4, 0)
    SendMessage(0xB0, s, e, re)           ; EM_GETSEL
    hasSel := NumGet(e, 0, "UInt") > NumGet(s, 0, "UInt")
    m := Menu()
    m.Add("Copy", (*) => SendMessage(0x301, 0, 0, re))        ; WM_COPY
    m.Add("Select All", (*) => SendMessage(0xB1, 0, -1, re))  ; EM_SETSEL 0,-1
    if !hasSel
        m.Disable("Copy")
    m.Show()
}

; Colors a character range of the RichEdit control (color is a BGR COLORREF)
ColorRange(re, start, len, color) {
    SendMessage(0xB1, start, start + len, re)  ; EM_SETSEL
    SetColor(re, color, 1)                     ; SCF_SELECTION
}

; Right click on the status bar: copy the file name / the full path
StatusMenu(sb, name, path) {
    MouseGetPos(, , , &hCtrl, 2)
    if (hCtrl != sb.Hwnd)
        return
    m := Menu()
    m.Add("Copy file name", (*) => A_Clipboard := name)
    m.Add("Copy file path", (*) => A_Clipboard := path)
    m.Show()
}

; Commands > Show certificate: opens the file as Enter does in Explorer (default action of the file type)
ShowInWindows() {
    global certPath
    try Run(certPath)
}

; File > Dark Mode: switches between the dark and the light theme (overrides "system" from now on)
ToggleDark(*) {
    global cv_theme, certPath
    cv_theme := IsDark() ? "light" : "dark"
    ShowCert(certPath)
}

; Resolves the cv_theme setting: true = dark. "system" reads the Windows app theme from the registry
IsDark() {
    if (cv_theme = "dark")
        return true
    if (cv_theme = "light")
        return false
    try {
        return RegRead("HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme") = 0
    } catch {
        return false   ; no such value -> light
    }
}

; Dark title bar (best effort, Windows 10 1903+)
ApplyDarkTitle(ng) {
    buf := Buffer(4, 0)
    NumPut("Int", 1, buf)
    ; DWMWA_USE_IMMERSIVE_DARK_MODE is 20 on recent builds, 19 on older Windows 10
    if DllCall("dwmapi\DwmSetWindowAttribute", "Ptr", ng.Hwnd, "Int", 20, "Ptr", buf, "Int", 4) != 0
        DllCall("dwmapi\DwmSetWindowAttribute", "Ptr", ng.Hwnd, "Int", 19, "Ptr", buf, "Int", 4)
}

; uxtheme ordinal 135 = SetPreferredAppMode (0 = Default, 2 = ForceDark): dark popup menus.
; It is process-wide, so it is switched back when the light theme is used again
SetAppMode(mode) {
    global cv_appModeForced
    if (mode = 0 && !cv_appModeForced)
        return
    try {
        hUx := DllCall("GetModuleHandle", "Str", "uxtheme", "Ptr")
        fn := DllCall("GetProcAddress", "Ptr", hUx, "Ptr", 135, "Ptr")
        if fn {
            DllCall(fn, "Int", mode)
            cv_appModeForced := (mode = 2)
        }
    }
}

; Sets the color of all text of the RichEdit control (BGR COLORREF)
SetAllColor(re, color) => SetColor(re, color, 4)   ; SCF_ALL

; EM_SETCHARFORMAT with only the text color (scope: 1 = selection, 4 = all text)
SetColor(re, color, scope) {
    cf := Buffer(92, 0)                        ; CHARFORMATW
    NumPut("UInt", 92, cf, 0)                  ; cbSize
    NumPut("UInt", 0x40000000, cf, 4)          ; dwMask = CFM_COLOR
    NumPut("UInt", color, cf, 20)              ; crTextColor
    SendMessage(0x444, scope, cf, re)
}

; Keeps the text field above the status bar
ResizeField(re, sb, minMax, w, h) {
    if (minMax = -1)   ; minimized
        return
    sb.GetPos(, , , &sbh)
    re.Move(0, 0, w, Max(h - sbh, 10))
}

; Clears the selection of the text field (the caret stays at the start)
Unselect(re) {
    try SendMessage(0xB1, 0, 0, re)
}

; Right-justifies the menu bar item at the given 0-based position (and the items after it)
RightJustifyItem(bar, ng, index) {
    mii := Buffer(A_PtrSize = 8 ? 80 : 48, 0)   ; MENUITEMINFOW
    NumPut("UInt", mii.Size, mii, 0)            ; cbSize
    NumPut("UInt", 0x100, mii, 4)               ; fMask = MIIM_FTYPE
    NumPut("UInt", 0x4000, mii, 8)              ; fType = MFT_RIGHTJUSTIFY
    DllCall("user32\SetMenuItemInfoW", "Ptr", bar.Handle, "UInt", index, "Int", true, "Ptr", mii)
    DllCall("user32\DrawMenuBar", "Ptr", ng.Hwnd)
}

; File > Open: pick a certificate from the folder of the current one
OpenDialog() {
    global certPath
    SplitPath(certPath, , &dir)
    path := FileSelect(1, dir, "Open certificate", "Certificates (*.cer; *.crt)")
    if path
        ShowCert(path)
}

; Drag and drop: the first .cer/.crt replaces the content of the window
OnDrop(guiObj, guiCtrl, files, x, y) {
    if (f := FirstCert(files))
        ShowCert(f)
    else
        MsgBox("Drop a .cer or .crt file", "Error", 16)
}

; True if our window exists and is the active one (safe even while the window is being replaced)
CvActive() {
    global g
    try return IsObject(g) && WinActive("ahk_id " g.Hwnd)
    return false
}

; True if the mouse pointer is over our window
MouseOverGui() {
    global g
    MouseGetPos(, , &win)
    try return win = g.Hwnd
    return false
}

; Mouse wheel step with a small throttle (every step rebuilds the window)
WheelNav(step) {
    static last := 0
    if (A_TickCount - last < 120)
        return
    last := A_TickCount
    Nav(step)
}

; Shows the neighbouring file (step -1 = previous, 1 = next)
Nav(step) {
    global prevPath, nextPath
    ShowFirstOk(step > 0 ? nextPath : prevPath, step)
}

; Tries the target, then the following files in the same direction, until one can be shown; false if none
ShowFirstOk(target, step) {
    while target {
        if ShowCert(target, true)
            return true
        SplitPath(target, &n, &d)
        info := FolderInfo(d, n)
        target := step > 0 ? info.next : info.prev
    }
    return false
}

; Asks, renames the file, then moves on to the next one (closes if there is none)
DoRename() {
    global g, certPath, newPath, canRename, nextPath
    if !canRename
        return
    SplitPath(certPath, &oldName)
    SplitPath(newPath, &newName)
    g.Opt("+OwnDialogs")
    if (MsgBox("Rename file?`n`nFrom:`n" oldName "`n`nTo:`n" newName, "CertViewer", "YesNo Icon?") != "Yes")
        return
    after := nextPath   ; taken before the rename, which changes the order
    try FileMove(certPath, newPath)
    catch as e {
        MsgBox("Could not rename file:`n" e.Message, "Error", 16)
        return
    }
    if !ShowFirstOk(after, 1)
        ExitApp
}

; Moves the file to the Recycle Bin, then moves on to the next one (closes if there is none)
DoDelete() {
    global certPath, nextPath
    after := nextPath
    try FileRecycle(certPath)
    catch as e {
        MsgBox("Could not delete file:`n" e.Message, "Error", 16)
        return
    }
    if !ShowFirstOk(after, 1)
        ExitApp
}

; --- Helper Functions ---

; Returns DER bytes: if the file is PEM (-----BEGIN CERTIFICATE-----), decodes the base64 body
ToDer(data, path) {
    if (data.Size > 5 && StrGet(data, 5, "CP0") = "-----") {
        pem := FileRead(path, "CP0")
        size := 0
        ; CRYPT_STRING_ANY = 7 (handles BEGIN/END headers and line breaks)
        if DllCall("crypt32\CryptStringToBinaryW", "Str", pem, "UInt", 0, "UInt", 7, "Ptr", 0, "UInt*", &size, "Ptr", 0, "Ptr", 0) {
            der := Buffer(size)
            if DllCall("crypt32\CryptStringToBinaryW", "Str", pem, "UInt", 0, "UInt", 7, "Ptr", der, "UInt*", &size, "Ptr", 0, "Ptr", 0)
                return der
        }
    }
    return data
}

; Gets a string attribute from the certificate context by OID (issuer := true for the issuer name)
GetName(ctx, oid, issuer := false) {
    flags := issuer ? 1 : 0   ; CERT_NAME_ISSUER_FLAG
    if !(len := DllCall("crypt32\CertGetNameStringW", "Ptr", ctx, "UInt", 3, "UInt", flags, "AStr", oid, "Ptr", 0, "UInt", 0))
        return ""
    DllCall("crypt32\CertGetNameStringW", "Ptr", ctx, "UInt", 3, "UInt", flags, "AStr", oid, "Ptr", buf := Buffer(len * 2), "UInt", len)
    return StrGet(buf)
}

; Returns NotBefore (which = 0) or NotAfter (which = 1) as local YYYYMMDDHH24MISS
GetCertTime(ctx, which) {
    pInfo := NumGet(ctx, 3 * A_PtrSize, "Ptr")                 ; CERT_CONTEXT.pCertInfo
    off := (A_PtrSize = 8 ? 64 : 32) + which * 8               ; offset of NotBefore / NotAfter FILETIME in CERT_INFO
    stUtc := Buffer(16, 0), stLoc := Buffer(16, 0)
    DllCall("FileTimeToSystemTime", "Ptr", pInfo + off, "Ptr", stUtc)
    DllCall("SystemTimeToTzSpecificLocalTime", "Ptr", 0, "Ptr", stUtc, "Ptr", stLoc)   ; DST-aware for that date
    return Format("{:04}{:02}{:02}{:02}{:02}{:02}", NumGet(stLoc, 0, "UShort"), NumGet(stLoc, 2, "UShort")
        , NumGet(stLoc, 6, "UShort"), NumGet(stLoc, 8, "UShort"), NumGet(stLoc, 10, "UShort"), NumGet(stLoc, 12, "UShort"))
}

; Parses DER to find Key Usage extension (OID 2.5.29.15); returns first byte of the bit string or ""
GetKeyUsage(data) {
    Loop data.Size - 14 {
        p := A_Index - 1
        ; Match OID: 06 03 55 1D 0F (checked as little-endian UInt + UChar)
        if NumGet(data, p, "UInt") == 0x1D550306 && NumGet(data, p + 4, "UChar") == 0x0F {
            ; Skip BOOLEAN critical flag if present (01 01 FF)
            p += 5 + (NumGet(data, p + 5, "UChar") == 1 ? 3 : 0)

            ; Check for OCTET STRING (04) and BIT STRING (03)
            if NumGet(data, p, "UChar") == 4 && NumGet(data, p + 2, "UChar") == 3
                return NumGet(data, p + 5, "UChar")
        }
    }
    return ""
}

; Language of the Windows user interface: "uk", "ru" or "en" (anything else)
UiLang() {
    static lang := ""
    if (lang = "") {
        id := DllCall("kernel32\GetUserDefaultUILanguage", "UShort") & 0x3FF   ; primary language id
        lang := (id = 0x22) ? "uk" : (id = 0x19) ? "ru" : "en"
    }
    return lang
}

NotFoundText() {
    return Map("uk", "не знайдено", "ru", "не найдено", "en", "not found")[UiLang()]
}

; Key usage text in the UI language, e.g. "Digital Signature, Non-Repudiation (c0)".
; Only the names that are known for sure are translated; if any other bit is set, the raw value "(06)" is shown.
KeyUsageText(b) {
    static names := Map(
        "en", Map(0x80, "Digital Signature", 0x40, "Non-Repudiation", 0x08, "Key Agreement"),
        "uk", Map(0x80, "Цифровий підпис", 0x40, "Неспростовність", 0x08, "Угода щодо ключів"),
        "ru", Map(0x80, "Цифровая подпись", 0x40, "Неотрекаемость", 0x08, "Согласование ключей"))
    hex := "(" Format("{:02x}", b) ")"
    if (b & ~0xC8)   ; a bit without a known name
        return hex
    list := names[UiLang()]
    out := ""
    for bit in [0x80, 0x40, 0x08]
        if (b & bit)
            out .= (out ? ", " : "") list[bit]
    return out ? out " " hex : hex
}
