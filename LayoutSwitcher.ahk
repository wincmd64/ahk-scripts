/*
    Keyboard Layout Switcher

    Everything is set in the tray menu -> Layouts.
    Settings are saved to an .ini file next to this script.
*/

#Requires AutoHotkey v2.0
#SingleInstance Force

; ===================================================

; Defaults - overridden by the .ini written by the Layouts window (tray menu)
LangKeys    := Map(         ; key whose tap switches to the language (see TapKeyList)
    "en", "LControl",
    "ru", "RControl",
    "uk", "RAlt")
CopilotAsCtrl := 0          ; 1 = the Copilot key works as Right Ctrl (and its tap as a Right Ctrl tap)
CapsConvert := 1            ; 1 = CapsLock converts text typed in the wrong layout, 0 = normal CapsLock
CapsBase    := "en"         ; base layout for CapsConvert: text is converted to/from it
FlashOn     := 1            ; show the language label after switching
FlashMs     := 700          ; label duration, ms
FlashColors := Map(         ; label colors per language: [text, background]; other languages are gray
    "en", ["FFFFFF", "2E9E4F"],
    "ru", ["FFFFFF", "D03A3A"],
    "uk", ["FFFF00", "0000FF"])
GrayColors  := ["FFFFFF", "444444"]
CopilotProbe := 0           ; set by the Layouts window: called when the Copilot key is pressed ("detected")
CopilotSeen := false        ; the Copilot key was pressed during this session

; Keys that can be chosen for a language: [AutoHotkey key name, name in the Layouts window]
TapKeyList  := [["", "(none)"], ["LControl", "Left Ctrl"], ["RControl", "Right Ctrl"],
                ["LAlt", "Left Alt"], ["RAlt", "Right Alt (AltGr)"], ["LShift", "Left Shift"], ["RShift", "Right Shift"]]

; this file's name with the .ini extension (works when #Included too: LayoutSwitcher.ahk -> LayoutSwitcher.ini);
; compiled: the exe's name (A_LineFile is then a resource name like "*#1", not a path)
IniFile := RegExReplace(A_IsCompiled ? A_ScriptFullPath : A_LineFile, "\.[^.\\]*$") ".ini"
LoadSettings()

; ===================================================

#HotIf CapsConvert
CapsLock:: ConvertText()
#HotIf

; Installed keyboard layouts, read once at startup: Map(layout handle -> language name)
installedLayouts := ReadLayouts()
lastLayout := 0     ; layout requested by the last SwitchLayout() call (used by Flash)
foreign := 0        ; last non-base layout requested (used by CapsConvert)

; Tray menu item (on top)
try {
    A_TrayMenu.Insert("1&", "Layouts", ShowSettings)
    A_TrayMenu.SetIcon("Layouts", "input.dll", 1)
}

; Tap hotkeys: all of them are always registered, the language comes from LangKeys at the moment of the tap
A_MenuMaskKey := "vkE8"             ; unassigned key for masking Alt/Win release (default is Ctrl)
for k in ["LControl", "RControl", "LAlt", "RAlt", "LShift", "RShift"]
    Hotkey("~" k " Up", TapUp)
Hotkey("~LAlt", AltDown)
Hotkey("~RAlt", AltDown)
HotIf((*) => CopilotAsCtrl)         ; the Copilot key sends LWin+LShift+F23
Hotkey("*<+<#f23", CopilotDown)
Hotkey("*<+<#f23 Up", CopilotUp)
HotIf((*) => !CopilotAsCtrl && CopilotProbe)    ; Layouts window is open: catch the key just to show "detected"
Hotkey("*<+<#f23", (*) => CopilotProbe())
HotIf()

; A key was released: a tap if nothing else was pressed meanwhile
TapUp(thisHotkey) {
    key := RegExReplace(thisHotkey, "^~|\s+Up$")
    if (A_PriorKey = key)
        TapAction(key)
}

; Switches to the language whose key is this one (if it is installed)
TapAction(key) {
    for iso, k in LangKeys
        if (k = key && ResolveLayout(iso)) {
            SwitchLayout(iso)
            Flash()
            return
        }
}

; Lone Alt release must not open the app's menu bar (only when this Alt is a language key)
AltDown(thisHotkey) {
    key := LTrim(thisHotkey, "~")
    for iso, k in LangKeys
        if (k = key && ResolveLayout(iso)) {
            Send("{Blind}{vkE8}")
            return
        }
}

; Copilot key -> Right Ctrl
CopilotDown(*) {
    global CopilotSeen := true
    if CopilotProbe
        CopilotProbe()
    Send("{Blind}{LShift Up}{LWin Up}{RControl Down}")
}
CopilotUp(*) {
    ; Tap = nothing else was pressed while Copilot was held.
    ; PriorKey is f23 / RControl, or vkE8 / LControl (AHK masks the Win key release)
    isTap := (A_PriorKey ~= "i)^(f23|RControl|vkE8|LControl)$")
    Send("{RControl Up}")
    if isTap
        TapAction("RControl")       ; a sent key does not trigger the tap hotkey, so call it directly
}

; Flash a small colored label near the text caret (or the mouse), then remove it.
; The label is the ISO 639 language code of the layout just switched to (EN, RU, UK...).
; Without parameters: the last switched layout, if the label is enabled.
; With parameters (Layouts window -> Test): that layout, duration and colors, always shown.
Flash(hkl := 0, ms := 0, colors := 0) {
    static g := 0, hide := 0
    if !hkl {
        if !FlashOn
            return
        hkl := lastLayout
    }
    if !installedLayouts.Has(hkl)
        return                          ; layout is not installed - nothing to show
    iso := LangCode(hkl)
    if !colors
        colors := FlashColors.Get(iso, GrayColors)
    textColor := colors[1]
    bgColor := colors[2]
    if !ms
        ms := FlashMs
    text := iso != "" ? StrUpper(iso) : "?"
    if hide
        SetTimer(hide, 0)               ; cancel the previous label's timer
    if g
        try g.Destroy()
    g := Gui("+AlwaysOnTop -Caption +ToolWindow +E0x20 +E0x08000000")  ; click-through, never takes focus
    g.BackColor := bgColor
    g.MarginX := 12
    g.MarginY := 4
    g.SetFont("s14 bold c" textColor, "Segoe UI")
    g.Add("Text", , text)
    CoordMode("Caret", "Screen")
    CoordMode("Mouse", "Screen")
    if CaretGetPos(&x, &y) {
        x += 6
        y += 26
    } else {
        MouseGetPos(&x, &y)
        x += 20
        y += 24
    }
    g.Show("NoActivate AutoSize x" x " y" y)
    hide := () => g.Destroy()
    SetTimer(hide, -Integer(ms))
}

; Installed keyboard layouts: Map(layout handle -> language name in the Windows language)
ReadLayouts() {
    layouts := Map()
    count := DllCall("GetKeyboardLayoutList", "Int", 0, "Ptr", 0, "Int")
    if (count < 1)
        return layouts
    buf := Buffer(count * A_PtrSize)
    DllCall("GetKeyboardLayoutList", "Int", count, "Ptr", buf, "Int")
    loop count {
        hkl := NumGet(buf, (A_Index - 1) * A_PtrSize, "Ptr")
        layouts[hkl] := LangInfo(hkl & 0xFFFF, 0x2)                 ; LOCALE_SLANGUAGE
    }
    return layouts
}

; Locale info string for a language ID ("" on failure)
LangInfo(langID, type) {
    buf := Buffer(128)
    return DllCall("GetLocaleInfo", "UInt", langID, "UInt", type, "Ptr", buf, "Int", 64) ? StrGet(buf) : ""
}

; ISO 639 code of a layout's language, lower case ("en", "ru", "uk"...)
LangCode(hkl) => StrLower(LangInfo(hkl & 0xFFFF, 0x59))     ; LOCALE_SISO639LANGNAME

; Installed layout for an ISO code ("en", "ru", "uk"...): the first one of that language.
; A layout handle is returned as is if that layout is installed. 0 = not installed
ResolveLayout(id) {
    if IsNumber(id)
        return installedLayouts.Has(id) ? id : 0
    for hkl in installedLayouts
        if (LangCode(hkl) = StrLower(id))
            return hkl
    return 0
}

; Switches the active window to a layout (ISO code or layout handle); does nothing if it is not installed
SwitchLayout(id) {
    global lastLayout, foreign
    if !(hkl := ResolveLayout(id))
        return
    lastLayout := hkl
    if !IsBase(hkl)
        foreign := hkl                  ; remembered for CapsConvert
    PostMessage(0x50, 0, hkl, , 0xFFFF) ; WM_INPUTLANGCHANGEREQUEST
}

; ===================================================
; CapsConvert: character tables are built from the installed layouts, nothing is hardcoded.
; ===================================================

; Is this layout the base one (compared by language, not by full handle)?
IsBase(hkl) => (hkl & 0xFFFF) = (BaseLayout() & 0xFFFF)

; Base layout for CapsConvert: CapsBase if installed, otherwise the first installed layout
BaseLayout() {
    if (hkl := ResolveLayout(CapsBase))
        return hkl
    for hkl in installedLayouts
        return hkl
    return 0
}

; True if the active window is Notepad++ and its editor has nothing selected
NoSelectionInScintilla() {
    if !WinActive("ahk_exe notepad++.exe")
        return false
    try {
        ctl := ControlGetFocus("A")
        if ctl && WinGetClass(ctl) = "Scintilla"
            return SendMessage(2650, 0, 0, ctl) != 0    ; SCI_GETSELECTIONEMPTY
    }
    return false
}

; Keyboard layout of the active window
CurrentLayout() {
    tid := DllCall("GetWindowThreadProcessId", "Ptr", WinExist("A"), "Ptr", 0, "UInt")
    return DllCall("GetKeyboardLayout", "UInt", tid, "Ptr")
}

; Non-base layout to convert to when the current layout is the base one
ForeignLayout() {
    if foreign
        return foreign
    for hkl in installedLayouts
        if !IsBase(hkl)
            return hkl
    return 0
}

; Character that a physical key (scan code) produces in layout hkl ("" for none / dead key / control char)
KeyChar(sc, shifted, hkl) {
    vk := DllCall("MapVirtualKeyExW", "UInt", sc, "UInt", 3, "Ptr", hkl, "UInt")   ; MAPVK_VSC_TO_VK_EX
    if !vk
        return ""
    ks := Buffer(256, 0)
    if shifted
        NumPut("UChar", 0x80, ks, 0x10)                                            ; VK_SHIFT down
    buf := Buffer(16, 0)
    n := DllCall("ToUnicodeEx", "UInt", vk, "UInt", sc, "Ptr", ks, "Ptr", buf, "Int", 8, "UInt", 4, "Ptr", hkl, "Int")  ; 4 = don't touch key state
    if (n != 1)
        return ""
    ch := StrGet(buf, 1, "UTF-16")
    return Ord(ch) > 32 ? ch : ""
}

; Map(char typed in layout src -> char the same key gives in layout dst)
BuildMap(src, dst) {
    m := Map()
    scs := [0x56]                       ; extra key on ISO keyboards
    Loop 52
        scs.Push(A_Index + 1)           ; 0x02..0x35: main block of keys
    for sc in scs
        for shifted in [0, 1] {
            a := KeyChar(sc, shifted, src)
            b := KeyChar(sc, shifted, dst)
            if (a != "" && b != "" && a != b)
                m[a] := b
        }
    return m
}

; Convert the selection (or the line up to the caret) between the base and a foreign layout,
; paste it back and switch the layout.
ConvertText() {
    global foreign
    static cache := Map()

    base := BaseLayout()                ; real layout handle for the base language
    if !base
        return
    cur := CurrentLayout()
    toBase := !IsBase(cur)              ; typed in a foreign layout -> to base; typed in base -> to the foreign one
    other := toBase ? cur : ForeignLayout()
    if !other
        return
    if toBase
        foreign := other                ; remember the layout we are leaving
    SwitchLayout(toBase ? base : other)
    Flash()

    ; consoles / terminals: Ctrl+C would interrupt the running command, so only the layout is switched
    if WinActive("ahk_class ConsoleWindowClass") || WinActive("ahk_exe WindowsTerminal.exe")
        || WinActive("ahk_exe MobaXterm.exe")
        return

    key := base "|" other               ; the base layout can be changed in the Layouts window
    if !cache.Has(key)
        cache[key] := [BuildMap(base, other), BuildMap(other, base)]
    base2other := cache[key][1]
    other2base := cache[key][2]

    ; the clipboard can be locked by another process for a moment (e.g. right after unlocking the screen)
    backup := ""
    Loop 5 {
        try {
            backup := ClipboardAll()
            break
        } catch {
            Sleep 50
        }
    }
    if !IsObject(backup)
        return                          ; clipboard is busy - only the layout was switched
    try {
        A_Clipboard := ""
        if NoSelectionInScintilla() {
            ; Notepad++ copies the WHOLE line (with line break) on Ctrl+C without a selection,
            ; so select up to the line start ourselves
            Send "+{Home}^c"
            ClipWait 0.5
        } else {
            Send "^c"
            ClipWait 0.15
            if A_Clipboard = "" {
                A_Clipboard := ""
                Send "+{Home}^c"
                ClipWait 0.5
            }
        }

        if A_Clipboard != "" {
            result := ""
            mode := "base"              ; for chars that exist in both layouts: follow the previous char
            Loop Parse A_Clipboard {
                cOther := base2other.Get(A_LoopField, "")
                cBase  := other2base.Get(A_LoopField, "")
                if cBase && cOther {
                    result .= mode = "base" ? cBase : cOther
                } else if cBase {
                    result .= cBase
                    mode := "base"
                } else if cOther {
                    result .= cOther
                    mode := "other"
                } else {
                    result .= A_LoopField
                }
            }
            A_Clipboard := result
            Send "^v"
            Sleep 100
        }
    } catch Error as e {
        if !InStr(e.Message, "clipboard")
            throw e                     ; swallow only "clipboard is busy" errors
    } finally {
        try A_Clipboard := backup       ; restored even if something above throws; skipped if the clipboard is busy
    }
}

; ===================================================
; Settings: .ini next to the script, window from the tray menu
; ===================================================

; Map(key -> value) of an ini section, 0 if there is no such section
IniSection(name) {
    try text := IniRead(IniFile, name)
    catch
        return 0
    m := Map()
    for line in StrSplit(text, "`n") {
        kv := StrSplit(line, "=", " `t", 2)
        if kv.Length = 2
            m[StrLower(kv[1])] := kv[2]
    }
    return m
}

; True for a key name from TapKeyList (except "none")
IsTapKey(k) {
    for item in TapKeyList
        if (k != "" && item[1] = k)
            return true
    return false
}

LoadSettings() {
    global CapsConvert, CapsBase, FlashOn, FlashMs, CopilotAsCtrl, LangKeys
    if !FileExist(IniFile)
        return
    CopilotAsCtrl := Integer(IniRead(IniFile, "General", "CopilotAsCtrl", CopilotAsCtrl))
    FlashOn     := Integer(IniRead(IniFile, "Flash", "Enabled", FlashOn))
    FlashMs     := Integer(IniRead(IniFile, "Flash", "Duration", FlashMs))
    CapsConvert := Integer(IniRead(IniFile, "CapsConvert", "Enabled", CapsConvert))
    CapsBase    := IniRead(IniFile, "CapsConvert", "Base", CapsBase)
    if (sec := IniSection("Hotkeys")) {             ; en=LControl (empty = no key)
        LangKeys := Map()
        for iso, k in sec
            if IsTapKey(k)
                LangKeys[iso] := k
    }
    if (sec := IniSection("Colors"))                ; en=FFFFFF,2E9E4F
        for iso, v in sec {
            c := StrSplit(v, ",", " `t#")
            if c.Length = 2
                FlashColors[iso] := c
        }
}

ShowSettings(*) {
    static g := 0
    if g {
        g.Show()
        return
    }
    colors := Map(), keys := Map()      ; edited copies of FlashColors and LangKeys, applied on Save
    for iso, c in FlashColors
        colors[iso] := c.Clone()
    for iso, k in LangKeys
        keys[iso] := k
    langs := [], firstRow := Map()      ; installed languages and the list row of the first layout of each
    keyNames := []
    for item in TapKeyList
        keyNames.Push(item[2])
    curIso := ""                        ; language selected in the list

    g := Gui("-MinimizeBox", "LayoutSwitcher - Settings")
    g.SetFont("s9", "Segoe UI")
    g.OnEvent("Close", Close)
    g.OnEvent("Escape", Close)

    ; --- installed layouts
    lv := g.Add("ListView", "w400 r6 -Multi NoSortHdr", ["Code", "Language", "ISO", "Key"])
    for hkl, name in installedLayouts {
        iso := LangCode(hkl)
        row := lv.Add(, Format("0x{:08X}", hkl), name, iso)
        if !firstRow.Has(iso)
            firstRow[iso] := row, langs.Push(iso)
    }
    lv.ModifyCol(1, 90), lv.ModifyCol(2, 160), lv.ModifyCol(3, 40), lv.ModifyCol(4, 105)
    lv.OnEvent("ItemSelect", SelectRow)

    ; --- key of the selected language
    gbLang := g.Add("GroupBox", "xm w400 h56 Section", "Selected language")
    g.Add("Text", "xs+12 ys+24", "Switch to it by a tap of:")
    ddKey := g.Add("DropDownList", "x+6 yp-3 w140", keyNames)
    ddKey.OnEvent("Change", KeyChanged)

    ; --- label: on / off, duration and the colors of the selected language
    g.Add("GroupBox", "xm w400 h92 Section", "Label")
    cbFlash := g.Add("Checkbox", "xs+12 ys+24 Checked" FlashOn, "Show after switching")
    lblMs := g.Add("Text", "x+24 yp", "Duration, ms:")
    edMs := g.Add("Edit", "x+6 yp-3 w70 Number")
    udMs := g.Add("UpDown", "Range100-5000 0x80", FlashMs)  ; 0x80 = no thousands separator
    lblColors := g.Add("Text", "xs+12 ys+58", "Colors:")
    preview := g.Add("Text", "x+8 yp-5 w48 h26 Center +0x200 Border")  ; 0x200 = vertically centered
    btnText := g.Add("Button", "x+10 yp w65", "Text...")
    btnBg := g.Add("Button", "x+4 yp w85", "Background...")
    btnTest := g.Add("Button", "xs+333 yp w55", "Test")      ; at the right edge of the box
    btnText.OnEvent("Click", (*) => Pick(1))
    btnBg.OnEvent("Click", (*) => Pick(2))
    btnTest.OnEvent("Click", Test)
    cbFlash.OnEvent("Click", (*) => EnableFlash())

    ; --- CapsConvert
    g.Add("GroupBox", "xm w400 h80 Section", "CapsConvert")
    cbCaps := g.Add("Checkbox", "xs+12 ys+22 Checked" CapsConvert, "CapsLock converts text typed in the wrong layout")
    lblBase := g.Add("Text", "xs+12 y+12", "Base layout:")
    ddBase := g.Add("DropDownList", "x+6 yp-3 w60", StrUpperAll(langs))
    lblHint := g.Add("Text", "x+8 yp+3 cGray", "text is converted to / from it")
    cbCaps.OnEvent("Click", (*) => EnableCaps())

    ; --- keyboard
    g.Add("GroupBox", "xm w400 h50 Section", "Keyboard")
    cbCopilot := g.Add("Checkbox", "xs+12 ys+22 Checked" CopilotAsCtrl, "Copilot key acts as Right Ctrl")
    lblCopilot := g.Add("Text", "x+12 yp w170 cGray", "press it to check")

    g.Add("Button", "xm+240 ys+62 w75 Default", "Save").OnEvent("Click", Save)
    g.Add("Button", "x+10 w75", "Cancel").OnEvent("Click", Close)

    if !langs.Length {                  ; should not happen, but keep the window usable
        g.Show()
        return
    }
    base := BaseLayout()
    ddBase.Value := base ? Max(1, IndexOf(langs, LangCode(base))) : 1
    RefreshKeys()
    lv.Modify(1, "Select Focus Vis")    ; first layout selected: its settings are shown below
    lv.Focus()
    SelectLang(lv.GetText(1, 3))
    global CopilotProbe := Detected     ; the Copilot key, if any, reports itself while the window is open
    if CopilotSeen                      ; already detected earlier in this session
        Detected()
    EnableFlash()
    EnableCaps()
    g.Show()

    ; Duration and colors are grayed out while the label is off, the base layout while CapsConvert is off
    EnableFlash() {
        for ctl in [lblMs, edMs, udMs, lblColors, btnText, btnBg, btnTest]
            ctl.Enabled := cbFlash.Value
    }
    EnableCaps() {
        for ctl in [lblBase, ddBase, lblHint]
            ctl.Enabled := cbCaps.Value
    }

    ; Shows the key and the label colors of a language
    SelectLang(iso) {
        curIso := iso
        gbLang.Text := "Selected language: " StrUpper(iso)
        k := keys.Get(iso, "")
        ddKey.Value := 1
        for i, item in TapKeyList
            if (item[1] = k)
                ddKey.Value := i
        UpdatePreview()
    }

    SelectRow(ctl, row, selected) {
        if selected
            SelectLang(ctl.GetText(row, 3))
    }

    ; A key is chosen for the selected language; the same key is taken away from other languages
    KeyChanged(*) {
        k := TapKeyList[ddKey.Value][1]
        if (k != "") {
            others := []
            for iso, kk in keys
                if (kk = k && iso != curIso)
                    others.Push(iso)
            for iso in others
                keys[iso] := ""
        }
        keys[curIso] := k
        RefreshKeys()
    }

    ; "Key" column: shown on the first layout of each language (that is the one switched to)
    RefreshKeys() {
        for iso, row in firstRow
            lv.Modify(row, "Col4", KeyTitle(keys.Get(iso, "")))
    }

    UpdatePreview() {
        c := colors.Get(curIso, GrayColors)
        preview.Opt("+Background" c[2])
        preview.SetFont("s11 bold c" c[1])
        preview.Text := StrUpper(curIso)
    }

    Pick(which) {                       ; 1 = text color, 2 = background
        c := colors.Get(curIso, GrayColors).Clone()
        if (hex := PickColor(c[which], g.Hwnd)) = ""
            return
        c[which] := hex
        colors[curIso] := c
        UpdatePreview()
    }

    Test(*) {
        ms := IsInteger(edMs.Value) ? Max(100, Integer(edMs.Value)) : FlashMs
        Flash(ResolveLayout(curIso), ms, colors.Get(curIso, GrayColors))
    }

    Save(*) {
        global CapsConvert, CapsBase, FlashOn, FlashMs, FlashColors, LangKeys, CopilotAsCtrl, foreign
        FlashOn := cbFlash.Value
        if IsInteger(edMs.Value)
            FlashMs := Max(100, Integer(edMs.Value))
        CapsConvert := cbCaps.Value
        CapsBase := langs[ddBase.Value]
        CopilotAsCtrl := cbCopilot.Value
        FlashColors := colors
        LangKeys := keys
        if foreign && IsBase(foreign)
            foreign := 0                ; the remembered foreign layout became the base one
        IniWrite(CopilotAsCtrl, IniFile, "General", "CopilotAsCtrl")
        IniWrite(FlashOn, IniFile, "Flash", "Enabled")
        IniWrite(FlashMs, IniFile, "Flash", "Duration")
        IniWrite(CapsConvert, IniFile, "CapsConvert", "Enabled")
        IniWrite(CapsBase, IniFile, "CapsConvert", "Base")
        try IniDelete(IniFile, "Hotkeys")
        try IniDelete(IniFile, "Colors")
        for iso in langs {              ; only installed languages are written
            IniWrite(keys.Get(iso, ""), IniFile, "Hotkeys", iso)
            if colors.Has(iso)
                IniWrite(colors[iso][1] "," colors[iso][2], IniFile, "Colors", iso)
        }
        Close()
    }

    ; The Copilot key was pressed while the window is open
    Detected() {
        global CopilotSeen := true
        lblCopilot.SetFont("cGreen")
        lblCopilot.Text := Chr(0x2713) " detected"
    }

    Close(*) {
        global CopilotProbe := 0
        g.Destroy()
        g := 0
    }
}

; Name of a tap key for the Layouts window ("" for none)
KeyTitle(k) {
    for item in TapKeyList
        if (k != "" && item[1] = k)
            return item[2]
    return ""
}

StrUpperAll(arr) {
    out := []
    for s in arr
        out.Push(StrUpper(s))
    return out
}

IndexOf(arr, val) {
    for i, v in arr
        if (v = val)
            return i
    return 0
}

; Standard Windows color dialog; hex "RRGGBB" in and out ("" if cancelled)
PickColor(hex, owner) {
    static custom := Buffer(64, 0)      ; 16 custom colors, kept between calls
    cc := Buffer(9 * A_PtrSize, 0)      ; CHOOSECOLORW
    NumPut("UInt", cc.Size, cc, 0)
    NumPut("Ptr", owner, cc, A_PtrSize)
    NumPut("UInt", SwapRB(Integer("0x" hex)), cc, 3 * A_PtrSize)
    NumPut("Ptr", custom.Ptr, cc, 4 * A_PtrSize)
    NumPut("UInt", 0x3, cc, 5 * A_PtrSize)          ; CC_RGBINIT | CC_FULLOPEN
    if !DllCall("comdlg32\ChooseColorW", "Ptr", cc)
        return ""
    return Format("{:06X}", SwapRB(NumGet(cc, 3 * A_PtrSize, "UInt")))
}

; RGB <-> BGR (COLORREF)
SwapRB(c) => ((c & 0xFF) << 16) | (c & 0xFF00) | ((c >> 16) & 0xFF)
