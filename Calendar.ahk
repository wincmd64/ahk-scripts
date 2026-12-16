#Requires AutoHotkey v2.0

/*
CALENDAR. A year calendar with birthdays and notes.

DATA AND SETTINGS FILE (Calendar.ini)
  A UTF-8 text file next to this script (or exe) with the same name and the .ini extension.
  It is created with a small sample at the first start. Lines starting with ; are comments.
  Dates are DD.MM.YYYY (YYYY-MM-DD also works).

      [birthdays]
      03.01.1987=Ivanov Ivan Ivanovich
      21.05.1990=Petrova Anna
      [notes]
      24.12.2026=Buy a present\nCall mom
      [settings]
      dimPast=1

  [birthdays]  date=full name. Born on Feb 29: the birthday is shown on Mar 1 in non-leap years.
               The same date may be on several lines.
  [notes]      date=text for that exact day (one note per day). A line break is written as \n,
               a backslash as \\. Double-click a day to add, edit or delete (empty text) its note.
               A note is drawn as a square, a birthday as a circle; a day can have both.
  [settings]   Written by the View menu: dimPast, layout (4x3 or 3x4), weekNumbers, curWeek,
               lang (en, ru or uk - only after it was picked in the menu) and theme (dark or
               light - only after it was switched in the menu). They override the defaults below.

KEYS (while the Calendar window is active)
  Left / PgUp / Wheel up      previous year
  Right / PgDn / Wheel down   next year
  Home                        current year
  F1                          toggle gray headers of past months
  F5                          re-read Calendar.ini
  F2                          edit Calendar.ini in Notepad
  Ctrl+P                      print (through a temporary picture)
  Ctrl+S                      save as a PNG picture
  Double-click on a day       add / edit the note of that day
  Esc                         close
*/


; ============================ Settings ============================

; Data and settings file: the name of this script with the .ini extension (Calendar.ahk -> Calendar.ini),
; next to it. In a compiled exe A_LineFile is not a real path, so the exe name is used instead
; (Calendar.exe -> Calendar.ini). Values saved there by the View menu ([settings]) override the defaults below
cal_iniPath := RegExReplace(A_IsCompiled ? A_ScriptFullPath : A_LineFile, "\.[^.\\]*$") ".ini"

cal_lang := "system"                ; "system" (Windows display language), "en", "ru" or "uk"
cal_theme := "system"               ; "system" (follow the Windows app theme), "dark" or "light"
cal_fontSize := 9                   ; Font size (pt) of the whole Calendar window
cal_cols := 4                       ; Layout: 4 -> 4x3 (default) or 3 -> 3x4 (the "4x3" check mark in the View menu switches it)
cal_weekNumbers := 0                ; Show ISO week numbers to the left of every month: 1 = yes, 0 = no
cal_dimPast := 0                    ; Gray out the headers of past months: 1 = yes, 0 = no (F1 toggles it on the fly)
cal_curWeek := 0                    ; Highlight the current week (the whole row) with a very pale band: 1 = yes, 0 = no

; Keys (any AutoHotkey key name, e.g. "F5" or "^r"); empty = no key.
; They work only while the Calendar window is active
cal_refreshKey := "F5"
cal_editKey := "F2"
cal_pastKey := "F1"
cal_printKey := "^p"
cal_saveKey := "^s"

; Month header gradient: 1 = cold-to-warm colors, 0 = one neutral color
cal_gradient := 1
; "Temperature" of every month, January..December: 0 = coldest (blue), 1 = warmest (red)
cal_monthTemp := [0.00, 0.08, 0.30, 0.48, 0.64, 0.82, 1.00, 0.94, 0.72, 0.42, 0.12, 0.02]
; Color ramp that the temperature is mapped to: [temperature, 0xRRGGBB], ascending
cal_ramp := [[0.00, 0x2457C5],     ; deep blue
             [0.20, 0x2F86D6],     ; azure
             [0.35, 0x2FA6A0],     ; teal
             [0.50, 0x9DBA2E],     ; yellow-green
             [0.65, 0xE6B91E],     ; yellow
             [0.80, 0xF08A1E],     ; orange
             [1.00, 0xD9291C]]     ; red
cal_neutralColor := 0x4A6FA5       ; header color when cal_gradient is 0

; Colors are RGB hex numbers: 0xRRGGBB. The "Dark" ones are for the dark theme
cal_colorWeekend := 0xC62828
cal_colorWeekendDark := 0xFF6B6B
cal_colorBirthday := 0x8E24AA       ; circle around a birthday
cal_colorBirthdayDark := 0xC77DFF
cal_colorJubilee := 0xE0A000        ; circle around a jubilee birthday (every 10th)
cal_colorJubileeDark := 0xFFC933
cal_colorPast := 0x9AA0A6           ; header of a past month (when cal_dimPast is on)
cal_colorPastDark := 0x4A4D52
cal_colorNote := 0x00897B           ; square around a day with a note
cal_colorNoteDark := 0x4DD0C0
cal_colorWeekBand := 0xEAF1FB       ; pale band of the current week
cal_colorWeekBandDark := 0x2B3340


; ------------------------- Translations ---------------------------
cal_i18n := Map()
cal_i18n["ru"] := Map(
    "title", "Календарь", "today", "Сегодня",
    "menuView", "Вид", "refresh", "Обновить", "darkTheme", "Тёмная тема", "weekNumbers", "Номера недель",
    "dimPast", "Серые прошедшие месяцы", "curWeek", "Выделять текущую неделю", "edit", "Редактировать ini-файл",
    "print", "Печать…", "savePic", "Сохранить как картинку…", "picFail", "Не удалось сохранить картинку.",
    "zodiac", "Знак зодиака", "turns", "Исполнится", "turnsNow", "Исполняется", "turned", "Исполнилось",
    "todayWord", "сегодня", "inWord", "через", "daysWord", "дн.",
    "dateFmt", "{1}, {2} {3} {4} г.",
    "ok", "OK", "cancel", "Отмена", "delete", "Удалить",
    "createFail", "Не удалось записать файл:",
    "months", ["Январь", "Февраль", "Март", "Апрель", "Май", "Июнь",
               "Июль", "Август", "Сентябрь", "Октябрь", "Ноябрь", "Декабрь"],
    "monthsGen", ["января", "февраля", "марта", "апреля", "мая", "июня",
                  "июля", "августа", "сентября", "октября", "ноября", "декабря"],
    "wdays", ["Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Вс"],
    "wdaysFull", ["Понедельник", "Вторник", "Среда", "Четверг", "Пятница", "Суббота", "Воскресенье"],
    "signs", ["Козерог", "Водолей", "Рыбы", "Овен", "Телец", "Близнецы",
              "Рак", "Лев", "Дева", "Весы", "Скорпион", "Стрелец"])
cal_i18n["uk"] := Map(
    "title", "Календар", "today", "Сьогодні",
    "menuView", "Вигляд", "refresh", "Оновити", "darkTheme", "Темна тема", "weekNumbers", "Номери тижнів",
    "dimPast", "Сірі минулі місяці", "curWeek", "Виділяти поточний тиждень", "edit", "Редагувати ini-файл",
    "print", "Друк…", "savePic", "Зберегти як картинку…", "picFail", "Не вдалося зберегти картинку.",
    "zodiac", "Знак зодіаку", "turns", "Виповниться", "turnsNow", "Виповнюється", "turned", "Виповнилось",
    "todayWord", "сьогодні", "inWord", "через", "daysWord", "дн.",
    "dateFmt", "{1}, {2} {3} {4} р.",
    "ok", "OK", "cancel", "Скасувати", "delete", "Видалити",
    "createFail", "Не вдалося записати файл:",
    "months", ["Січень", "Лютий", "Березень", "Квітень", "Травень", "Червень",
               "Липень", "Серпень", "Вересень", "Жовтень", "Листопад", "Грудень"],
    "monthsGen", ["січня", "лютого", "березня", "квітня", "травня", "червня",
                  "липня", "серпня", "вересня", "жовтня", "листопада", "грудня"],
    "wdays", ["Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Нд"],
    "wdaysFull", ["Понеділок", "Вівторок", "Середа", "Четвер", "Пʼятниця", "Субота", "Неділя"],
    "signs", ["Козеріг", "Водолій", "Риби", "Овен", "Телець", "Близнюки",
              "Рак", "Лев", "Діва", "Терези", "Скорпіон", "Стрілець"])
cal_i18n["en"] := Map(
    "title", "Calendar", "today", "Today",
    "menuView", "View", "refresh", "Refresh", "darkTheme", "Dark theme", "weekNumbers", "Week numbers",
    "dimPast", "Gray past months", "curWeek", "Highlight current week", "edit", "Edit ini file",
    "print", "Print…", "savePic", "Save as picture…", "picFail", "Could not save the picture.",
    "zodiac", "Zodiac sign", "turns", "Turns", "turnsNow", "Turns today", "turned", "Turned",
    "todayWord", "today", "inWord", "in", "daysWord", "days",
    "dateFmt", "{1}, {3} {2}, {4}",
    "ok", "OK", "cancel", "Cancel", "delete", "Delete",
    "createFail", "Could not write the file:",
    "months", ["January", "February", "March", "April", "May", "June",
               "July", "August", "September", "October", "November", "December"],
    "monthsGen", ["January", "February", "March", "April", "May", "June",
                  "July", "August", "September", "October", "November", "December"],
    "wdays", ["Mo", "Tu", "We", "Th", "Fr", "Sa", "Su"],
    "wdaysFull", ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"],
    "signs", ["Capricorn", "Aquarius", "Pisces", "Aries", "Taurus", "Gemini",
              "Cancer", "Leo", "Virgo", "Libra", "Scorpio", "Sagittarius"])

; Returns a translated item (string or array) for the current language
cal_T(key) {
    return cal_i18n[cal_langCode][key]
}

; Resolves the cal_lang setting to "en", "ru" or "uk"
cal_ResolveLang() {
    l := StrLower(Trim(cal_lang))
    if (l = "ua")
        l := "uk"
    if (l = "en" || l = "ru" || l = "uk")
        return l
    ; "system": the primary language ID is the low byte of A_Language (0x19 = Russian, 0x22 = Ukrainian)
    id := Integer("0x" A_Language) & 0xFF
    return (id = 0x19) ? "ru" : (id = 0x22) ? "uk" : "en"
}

; Long date of a day (YYYYMMDD) for titles, e.g. "Воскресенье, 8 ноября 2026 г."
cal_LongDate(ymd) {
    wd := Mod(Integer(FormatTime(ymd, "WDay")) + 5, 7) + 1      ; 1 = Monday ... 7 = Sunday
    return Format(cal_T("dateFmt"), cal_T("wdaysFull")[wd], Integer(SubStr(ymd, 7, 2))
        , cal_T("monthsGen")[Integer(SubStr(ymd, 5, 2))], SubStr(ymd, 1, 4))
}

; Today's long date for the window title
cal_TitleDate() {
    return cal_LongDate(SubStr(A_Now, 1, 8))
}
; ------------------------------------------------------------------

; Window state
cal_gui := ""               ; Calendar window (empty if closed)
cal_year := 0               ; year shown now
cal_winPos := ""            ; window position, remembered for the whole session
cal_dark := false           ; the dark theme is used for the current window
cal_appModeForced := false  ; true after the process was switched to the dark app mode
cal_keysBound := false      ; true after the window hotkeys were registered
cal_langCode := "en"        ; interface language in use: "en", "ru" or "uk"
cal_monthNames := []        ; 12 month names
cal_dayNames := []          ; 7 weekday names, Monday first
cal_people := []            ; birthdays as read from the file: Map(name, y, m, d)
cal_notes := Map()          ; notes as read from the file: Map(year * 10000 + month * 100 + day -> text)
cal_hot := []               ; hover areas of the days with a birthday or a note: Map(x, y, w, h, tip)
cal_cells := []             ; all day cells of the current window: [x, y, w, h, year * 10000 + month * 100 + day]
cal_noteDlg := ""           ; the note dialog (empty if closed)
cal_noteKey := 0            ; day of the note dialog
cal_noteEdit := ""          ; its text field
cal_noteBtn := ""           ; its "Save" button
cal_lastClickKey := 0       ; day of the previous left click (for the double-click detection)
cal_lastClickTick := 0
cal_tipIdx := 0             ; index in cal_hot of the shown tooltip (0 = none)
cal_barBtns := []           ; the "View" and "Today" buttons (hidden while the window is captured for printing)
cal_lastDir := ""           ; folder chosen last time in "Save as picture" (kept for the session)

cal_EnsureIni()                         ; the first start creates Calendar.ini with a sample

; Run directly -> just open the window. #Included -> add the tray menu item (on top)
if (A_LineFile = A_ScriptFullPath) {
    cal_Show()
} else {
    try {
        A_TrayMenu.Insert("1&", "Calendar", cal_Show)
        A_TrayMenu.SetIcon("Calendar", "timedate.cpl", 1)
    }
}

; Opens the window (or brings it to front if it is already open).
; Used as a menu callback, hence the (*) parameters.
cal_Show(*) {
    global cal_gui

    if IsObject(cal_gui) {
        if IsObject(cal_noteDlg) {
            WinActivate("ahk_id " cal_noteDlg.Hwnd)
            return
        }
        cal_gui.Restore()
        cal_Refresh()                   ; also picks up changes of the ini file
        return
    }
    cal_LoadIni()
    cal_LoadLocale()
    cal_BindKeys()
    OnMessage(0x201, cal_OnClick)       ; WM_LBUTTONDOWN  } double-click on a day opens its note
    OnMessage(0x203, cal_OnClick)       ; WM_LBUTTONDBLCLK }
    cal_Build(Integer(A_YYYY))
    SetTimer(cal_HoverTick, 100)        ; tooltips for the birthdays and notes
}

; Builds the window for the given year. If a window is already open, the new one
; appears at the same place and the old one is destroyed (this is how the year changes).
cal_Build(year) {
    global cal_gui, cal_year, cal_dark, cal_hot, cal_cells, cal_tipIdx, cal_barBtns

    year := Min(Max(year, 1601), 9998)          ; range supported by FormatTime
    cal_dark := cal_IsDark()

    if cal_dark {
        bgColor := 0x1E1E1E
        textColor := 0xE6E6E6
        dimColor := 0x9A9A9A
        weekendColor := cal_colorWeekendDark
        bdColor := cal_colorBirthdayDark
        jubColor := cal_colorJubileeDark
        noteColor := cal_colorNoteDark
        bandColor := cal_colorWeekBandDark
    } else {
        bgColor := 0xFFFFFF
        textColor := 0x202020
        dimColor := 0x808080
        weekendColor := cal_colorWeekend
        bdColor := cal_colorBirthday
        jubColor := cal_colorJubilee
        noteColor := cal_colorNote
        bandColor := cal_colorWeekBand
    }

    ; All sizes are in real pixels (-DPIScale), scaled here once
    fs := cal_fontSize
    sc := A_ScreenDPI / 96
    cols := (cal_cols = 3) ? 3 : 4                ; only two layouts: 4x3 and 3x4
    rows := Ceil(12 / cols)
    cw := Round(fs * 2.9 * sc)                  ; day cell width
    ch := Round(fs * 2.3 * sc)                  ; day cell height (also the birthday circle diameter)
    ringT := Max(2, Round(2 * sc))              ; birthday ring thickness
    sqT := Max(1, Round(sc))                    ; note square thickness
    hh := Round(fs * 2.6 * sc)                  ; month header height
    wk := cal_weekNumbers ? cw : 0              ; week number column width
    blockW := wk + 7 * cw                       ; one month: width
    blockH := hh + 7 * ch                       ; one month: header + weekday row + 6 week rows
    gap := Round(fs * 2 * sc)                   ; space between months
    mx := Round(fs * 1.5 * sc)                  ; window margins
    my := Round(fs * 1.2 * sc)
    barH := Round(fs * 2.8 * sc)                ; height of the top bar (year and buttons)
    todayW := Round(fs * 8 * sc)                ; width of the "View" and "Today" buttons
    gridW := cols * blockW + (cols - 1) * gap
    winW := 2 * mx + gridW
    top := my + barH + my                       ; y of the first month row
    winH := top + rows * blockH + (rows - 1) * gap + my

    ; Birthdays of this year by day (key = month * 100 + day)
    curY := Integer(A_YYYY), curM := Integer(A_MM), curD := Integer(A_DD)
    byDay := cal_BirthdaysByDay(year)
    todayOff := Mod(Integer(FormatTime(A_Now, "WDay")) + 5, 7)  ; 0 = Monday ... 6 = Sunday
    curMonday := SubStr(DateAdd(SubStr(A_Now, 1, 8), -todayOff, "Days"), 1, 8)
    title := cal_TitleDate()

    ToolTip()                                   ; the old window is going away, so is its tooltip
    cal_tipIdx := 0
    cal_hot := []
    cal_cells := []

    g := Gui("-Resize -MaximizeBox -DPIScale", title)
    g.BackColor := Format("{:06X}", bgColor)
    g.SetFont("s" fs " c" Format("{:06X}", textColor), "Segoe UI")

    ; ---- Top bar: [View]   year   [Today] ----
    btnView := g.Add("Button", Format("x{} y{} w{} h{}", mx, my, todayW, barH), cal_T("menuView") " " Chr(0x25BE))
    btnToday := g.Add("Button", Format("x{} y{} w{} h{}", winW - mx - todayW, my, todayW, barH), cal_T("today"))
    yearLbl := g.Add("Text", Format("x{} y{} w{} h{} +0x200 Center", mx + todayW, my, gridW - 2 * todayW, barH), year)
    yearLbl.SetFont("s" Round(fs * 1.7) " bold c" Format("{:06X}", textColor), "Segoe UI")
    btnView.OnEvent("Click", cal_ShowMenu)
    btnToday.OnEvent("Click", cal_GoToday)

    ; ---- 12 months ----
    loop 12 {
        m := A_Index
        colNo := Mod(m - 1, cols)
        rowNo := (m - 1) // cols
        x0 := mx + colNo * (blockW + gap)
        y0 := top + rowNo * (blockH + gap)
        hc := cal_MonthColor(m)                 ; header color of this month
        if (cal_dimPast && (year < curY || (year = curY && m < curM)))
            hc := cal_dark ? cal_colorPastDark : cal_colorPast      ; this month is already over
        hcText := cal_TextOn(hc)                ; readable text color on that header

        ; Month header: the gradient color lives here
        headerCtl := g.Add("Text", Format("x{} y{} w{} h{} +0x200 Center Background{:06X} c{:06X}",
            x0, y0, blockW, hh, hc, hcText), cal_monthNames[m])
        cal_BoldFont(headerCtl, fs, hcText)

        ; Weekday names (Sat and Sun are tinted)
        loop 7 {
            c := A_Index - 1                    ; column: 0 = Monday ... 6 = Sunday
            g.Add("Text", Format("x{} y{} w{} h{} +0x200 Center c{:06X}",
                x0 + wk + c * cw, y0 + hh, cw, ch, (c >= 5) ? weekendColor : dimColor), cal_dayNames[c + 1])
        }

        ; Where the 1st of the month falls in the grid (weeks start on Monday)
        first := Format("{:04}{:02}01", year, m)
        wday := Integer(FormatTime(first, "WDay"))      ; 1 = Sunday ... 7 = Saturday
        offset := Mod(wday + 5, 7)                      ; 0 = Monday ... 6 = Sunday
        nDays := cal_DaysInMonth(year, m)

        ; The current week: a pale band over the whole row (drawn first, the cells go on top of it)
        bandRows := Map()
        if cal_curWeek {
            loop 6 {
                r := A_Index - 1
                if (r * 7 - offset + 7 < 1 || r * 7 - offset + 1 > nDays)
                    continue                    ; the row has no days of this month
                try {
                    if (SubStr(DateAdd(first, r * 7 - offset, "Days"), 1, 8) = curMonday) {
                        bandRows[r] := true     ; a week split between two months is found in both
                        g.Add("Text", Format("x{} y{} w{} h{} Background{:06X}",
                            x0, y0 + hh + ch + r * ch, blockW, ch, bandColor), "")
                    }
                }
            }
        }

        ; Day cells
        loop nDays {
            d := A_Index
            pos := offset + d - 1
            r := pos // 7
            c := Mod(pos, 7)
            x := x0 + wk + c * cw
            y := y0 + hh + ch + r * ch
            isToday := (year = curY && m = curM && d = curD)
            nKey := year * 10000 + m * 100 + d
            inBand := bandRows.Has(r)
            cellBg := inBand ? bandColor : bgColor      ; what lies behind this day
            bandOpt := inBand ? Format(" Background{:06X}", bandColor) : ""
            cal_cells.Push([x, y, cw, ch, nKey])

            ; Birthdays on this day (a jubilee gets its own circle color)
            people := byDay.Has(m * 100 + d) ? byDay[m * 100 + d] : ""
            hasBd := IsObject(people)
            isJub := false
            if hasBd {
                for p in people {
                    n := year - p["y"]
                    if (n > 0 && Mod(n, 10) = 0)
                        isJub := true
                }
            }
            hasNote := cal_notes.Has(nKey)
            hasMark := hasBd || hasNote

            if isToday {
                ; Today: filled with the color of its month header.
                ; With a birthday or a note the number is drawn over the picture below instead
                cell := g.Add("Text", Format("x{} y{} w{} h{} +0x200 Center Background{:06X} c{:06X}",
                    x, y, cw, ch, hc, hcText), hasMark ? "" : d)
                cal_BoldFont(cell, fs, hcText)
            } else if !hasMark {
                optsDay := Format("x{} y{} w{} h{} +0x200 Center c{:06X}",
                    x, y, cw, ch, (c >= 5) ? weekendColor : textColor)
                g.Add("Text", optsDay bandOpt, d)
            }

            if hasMark {
                ; The marks are a tiny picture: a ring (birthday) and / or a square (note) on the
                ; normal background, or a filled circle on the "today" square. The number is a
                ; transparent Text above it
                ring := hasBd ? (isJub ? jubColor : bdColor) : -1
                sqr := hasNote ? (isToday ? hcText : noteColor) : -1
                path := cal_MarkBmp(ch, ringT, sqT, isToday ? hc : cellBg, ring, isToday && hasBd, sqr)
                g.Add("Picture", Format("x{} y{} w{} h{}", x + (cw - ch) // 2, y, ch, ch), path)
                try FileDelete(path)            ; the picture is already loaded
                numColor := isToday ? (hasBd ? cal_TextOn(ring) : hcText) : (c >= 5) ? weekendColor : textColor
                num := g.Add("Text", Format("x{} y{} w{} h{} +0x200 Center BackgroundTrans c{:06X}",
                    x, y, cw, ch, numColor), d)
                if isToday
                    cal_BoldFont(num, fs, numColor)
                tip := hasBd ? cal_TipText(people, year) : ""
                if hasNote
                    tip .= (tip != "" ? "`n`n" : "") cal_notes[nKey]
                cal_hot.Push(Map("x", x, "y", y, "w", cw, "h", ch, "tip", tip))
            }
        }

        ; ISO week numbers: the week is taken from the Thursday cell of each row
        if (wk > 0) {
            loop 6 {
                r := A_Index - 1
                if (r * 7 - offset + 7 < 1 || r * 7 - offset + 1 > nDays)
                    continue                    ; the row has no days of this month
                dd := Min(Max(r * 7 + 3 - offset + 1, 1), nDays)       ; column 3 = Thursday
                ymd := Format("{:04}{:02}{:02}", year, m, dd)
                weekNo := Integer(SubStr(FormatTime(ymd, "YWeek"), 5))
                optsWk := Format("x{} y{} w{} h{} +0x200 Center c{:06X}",
                    x0, y0 + hh + ch + r * ch, wk, ch, dimColor)
                if bandRows.Has(r)
                    optsWk .= Format(" Background{:06X}", bandColor)
                g.Add("Text", optsWk, weekNo)
            }
        }
    }

    cal_barBtns := [btnView, btnToday]
    if cal_dark
        cal_ApplyDarkMode(g, [btnView, btnToday])
    else
        cal_ResetAppMode()

    ; Esc and the close button both close the window
    g.OnEvent("Escape", cal_Close)
    g.OnEvent("Close", cal_Close)

    ; Show the new window in place of the old one (if any), then drop the old one
    old := cal_gui
    cal_SavePos()
    opts := "w" winW " h" winH
    if IsObject(cal_winPos)
        opts := "x" cal_winPos["x"] " y" cal_winPos["y"] " " opts
    g.Show(opts)
    cal_FitOnScreen(g)                          ; the 3x4 layout is taller: do not let it hang off the screen
    cal_gui := g
    cal_year := year
    if IsObject(old)
        old.Destroy()
}

; Remembers the window position (not while minimized)
cal_SavePos() {
    global cal_winPos
    if !IsObject(cal_gui)
        return
    if (WinGetMinMax("ahk_id " cal_gui.Hwnd) != 0)
        return
    cal_gui.GetPos(&x, &y)
    cal_winPos := Map("x", x, "y", y)
}

cal_Close(*) {
    global cal_gui, cal_tipIdx
    cal_SavePos()
    SetTimer(cal_HoverTick, 0)
    ToolTip()
    cal_tipIdx := 0
    cal_gui.Destroy()
    cal_gui := ""
    if (A_LineFile = A_ScriptFullPath)  ; run directly -> nothing else to keep alive
        ExitApp
    ; Next opening starts the hover timer again (see cal_Show)
}

; Shows the year that is delta years away from the current one
cal_Go(delta) {
    cal_Build(cal_year + delta)
}

cal_GoToday(*) {
    cal_Build(Integer(A_YYYY))
}

cal_Prev(*) {
    cal_Go(-1)
}

cal_Next(*) {
    cal_Go(1)
}

; Re-reads Calendar.ini (data and settings) and redraws the current year
cal_Refresh(*) {
    cal_LoadIni()
    cal_LoadLocale()
    cal_Build(cal_year)
}

; Opens Calendar.ini in Notepad (it is created first if it has disappeared)
cal_Edit(*) {
    if !cal_EnsureIni() {
        MsgBox(cal_T("createFail") "`n`n" cal_iniPath, cal_T("title"), "Iconx")
        return
    }
    Run('notepad.exe "' cal_iniPath '"')
}

; Grays / colors the headers of past months and redraws
cal_TogglePast(*) {
    global cal_dimPast
    cal_dimPast := !cal_dimPast
    cal_SaveSetting("dimPast", cal_dimPast)
    cal_Build(cal_year)
}

; Drops the "View" menu down from its button. Check marks show the current state
cal_ShowMenu(ctrl, *) {
    lblDark := cal_T("darkTheme")
    lblWeeks := cal_T("weekNumbers")
    lblCurWeek := cal_T("curWeek")
    lblPast := cal_MenuLabel("dimPast", cal_pastKey)
    lblCols := "4x3"                    ; checked = 4 columns x 3 rows, unchecked = 3 columns x 4 rows

    mn := Menu()
    mn.Add(cal_MenuLabel("refresh", cal_refreshKey), cal_Refresh)
    mn.Add()
    mn.Add(lblDark, cal_ToggleDark)
    mn.Add(lblWeeks, cal_ToggleWeeks)
    mn.Add(lblCurWeek, cal_ToggleCurWeek)
    mn.Add(lblPast, cal_TogglePast)
    mn.Add(lblCols, cal_ToggleCols)

    ; The language list is always in English / native names, so it can be found in any language
    names := Map("en", "English", "ru", "Русский", "uk", "Українська")
    subLang := Menu()
    for code, name in names
        subLang.Add(name, cal_SetLang.Bind(code))
    subLang.Check(names[cal_langCode])
    mn.Add("Language", subLang)

    mn.Add()
    mn.Add(cal_MenuLabel("print", cal_printKey), cal_Print)
    mn.Add(cal_MenuLabel("savePic", cal_saveKey), cal_SavePicture)
    mn.Add()
    mn.Add(cal_MenuLabel("edit", cal_editKey), cal_Edit)

    if cal_dark                         ; checked only if the dark theme is really in use
        mn.Check(lblDark)
    if cal_weekNumbers
        mn.Check(lblWeeks)
    if cal_curWeek
        mn.Check(lblCurWeek)
    if cal_dimPast
        mn.Check(lblPast)
    if (cal_cols != 3)
        mn.Check(lblCols)

    CoordMode("Menu", "Client")
    ctrl.GetPos(&x, &y, , &h)
    mn.Show(x, y + h)                   ; right under the button
}

; Menu item text; the key (if any) is shown right-aligned, e.g. "Refresh    F5"
cal_MenuLabel(key, hotkeyName) {
    txt := cal_T(key)
    if (Trim(hotkeyName) != "")
        txt .= "`t" cal_KeyName(hotkeyName)
    return txt
}

; Readable name of an AutoHotkey key: "^p" -> "Ctrl+P", "F5" -> "F5"
cal_KeyName(k) {
    static mods := Map("^", "Ctrl+", "!", "Alt+", "+", "Shift+", "#", "Win+")
    k := Trim(k)
    out := ""
    while (k != "" && mods.Has(SubStr(k, 1, 1))) {
        out .= mods[SubStr(k, 1, 1)]
        k := SubStr(k, 2)
    }
    return out (StrLen(k) = 1 ? StrUpper(k) : k)
}

; Switches between the dark and the light theme (an explicit choice, kept in the ini file)
cal_ToggleDark(*) {
    global cal_theme
    cal_theme := cal_dark ? "light" : "dark"
    cal_SaveSetting("theme", cal_theme)
    cal_Build(cal_year)
}

; Switches the language (an explicit choice, kept in the ini file) and redraws
cal_SetLang(code, *) {
    global cal_lang
    cal_lang := code
    cal_SaveSetting("lang", code)
    cal_LoadLocale()
    cal_Build(cal_year)
}

; Switches between 4 columns x 3 rows and 3 columns x 4 rows
cal_ToggleCols(*) {
    global cal_cols
    cal_cols := (cal_cols = 3) ? 4 : 3
    cal_SaveSetting("layout", (cal_cols = 3) ? "3x4" : "4x3")
    cal_Build(cal_year)
}

; Prints the calendar: saves the window as a temporary picture and sends it to the standard
; Windows "Print Pictures" dialog (paper, printer and fit-to-page are chosen there)
cal_Print(*) {
    if !IsObject(cal_gui)
        return
    cal_gui.Opt("+OwnDialogs")
    Loop Files, A_Temp "\cal_print_*.png"
        try FileDelete(A_LoopFilePath)          ; leftovers of earlier prints
    path := A_Temp "\cal_print_" cal_year "_" A_TickCount ".png"
    if !cal_SavePng(path) {
        MsgBox(cal_T("picFail"), cal_T("title"), "Iconx")
        return
    }
    try {
        Run('*print "' path '"')
    } catch {
        try Run('"' path '"')                   ; no print verb: open the picture, print from the viewer
    }
}

; Asks for a file name and saves the calendar as a PNG picture
cal_SavePicture(*) {
    global cal_lastDir
    if !IsObject(cal_gui)
        return
    cal_gui.Opt("+OwnDialogs")
    dir := (cal_lastDir != "" && InStr(FileExist(cal_lastDir), "D")) ? cal_lastDir : A_Desktop
    path := FileSelect("S16", dir "\Calendar " cal_year ".png", cal_T("savePic"), "PNG (*.png)")
    if (path = "")
        return
    if !RegExMatch(path, "i)\.png$")
        path .= ".png"
    SplitPath(path, , &cal_lastDir)             ; next time start in the same folder
    if !cal_SavePng(path)
        MsgBox(cal_T("picFail"), cal_T("title"), "Iconx")
}

; Moves the window (if needed) so that it lies fully inside the work area of its monitor
cal_FitOnScreen(g) {
    if (WinGetMinMax("ahk_id " g.Hwnd) != 0)
        return
    g.GetPos(&x, &y, &w, &h)
    MonitorGetWorkArea(MonitorGetPrimary(), &l, &t, &r, &b)
    loop MonitorGetCount() {                    ; the monitor that holds the center of the window
        MonitorGetWorkArea(A_Index, &ml, &mt, &mr, &mb)
        if (x + w // 2 >= ml && x + w // 2 < mr && y + h // 2 >= mt && y + h // 2 < mb) {
            l := ml, t := mt, r := mr, b := mb
            break
        }
    }
    nx := Max(Min(x, r - w), l)
    ny := Max(Min(y, b - h), t)
    if (nx != x || ny != y)
        g.Move(nx, ny)
}

; Saves the client area of the Calendar window to a PNG file (GDI+); returns true on success.
; It is a screen copy of exactly what is shown, so the window is first brought fully on screen and
; to the front. The "View" and "Today" buttons are hidden for the moment of the copy
cal_SavePng(path) {
    global cal_tipIdx
    hwnd := cal_gui.Hwnd
    rc := Buffer(16, 0)
    DllCall("user32\GetClientRect", "Ptr", hwnd, "Ptr", rc)
    w := NumGet(rc, 8, "Int"), h := NumGet(rc, 12, "Int")
    if (w < 1 || h < 1)
        return false

    SetTimer(cal_HoverTick, 0)                  ; no birthday tooltip over the window while copying
    ToolTip()
    cal_tipIdx := 0
    cal_FitOnScreen(cal_gui)
    WinActivate("ahk_id " hwnd)
    WinSetAlwaysOnTop(1, "ahk_id " hwnd)        ; other windows cannot cover it while it is being copied
    for b in cal_barBtns
        b.Visible := false
    DllCall("user32\UpdateWindow", "Ptr", hwnd)
    Sleep(250)                                  ; let the menu / dialog disappear and the window repaint

    pt := Buffer(8, 0)                          ; client origin in screen coordinates
    DllCall("user32\ClientToScreen", "Ptr", hwnd, "Ptr", pt)
    hdcScr := DllCall("user32\GetDC", "Ptr", 0, "Ptr")
    hdc := DllCall("gdi32\CreateCompatibleDC", "Ptr", hdcScr, "Ptr")
    hbm := DllCall("gdi32\CreateCompatibleBitmap", "Ptr", hdcScr, "Int", w, "Int", h, "Ptr")
    hOld := DllCall("gdi32\SelectObject", "Ptr", hdc, "Ptr", hbm, "Ptr")
    ; SRCCOPY | CAPTUREBLT (0x40CC0020)
    DllCall("gdi32\BitBlt", "Ptr", hdc, "Int", 0, "Int", 0, "Int", w, "Int", h
        , "Ptr", hdcScr, "Int", NumGet(pt, 0, "Int"), "Int", NumGet(pt, 4, "Int"), "UInt", 0x40CC0020)
    DllCall("gdi32\SelectObject", "Ptr", hdc, "Ptr", hOld)
    DllCall("gdi32\DeleteDC", "Ptr", hdc)
    DllCall("user32\ReleaseDC", "Ptr", 0, "Ptr", hdcScr)

    WinSetAlwaysOnTop(0, "ahk_id " hwnd)
    for b in cal_barBtns
        b.Visible := true
    SetTimer(cal_HoverTick, 100)

    ok := false
    token := 0, pBmp := 0
    DllCall("LoadLibrary", "Str", "gdiplus")
    si := Buffer(A_PtrSize = 8 ? 24 : 16, 0)
    NumPut("UInt", 1, si)                       ; GdiplusVersion = 1
    if (DllCall("gdiplus\GdiplusStartup", "Ptr*", &token, "Ptr", si, "Ptr", 0) = 0) {
        if (DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "Ptr", hbm, "Ptr", 0, "Ptr*", &pBmp) = 0) {
            clsid := Buffer(16, 0)              ; the PNG encoder
            DllCall("ole32\CLSIDFromString", "WStr", "{557CF406-1A04-11D3-9A73-0000F81EF32E}", "Ptr", clsid)
            ok := (DllCall("gdiplus\GdipSaveImageToFile", "Ptr", pBmp, "WStr", path, "Ptr", clsid, "Ptr", 0) = 0)
            DllCall("gdiplus\GdipDisposeImage", "Ptr", pBmp)
        }
        DllCall("gdiplus\GdiplusShutdown", "Ptr", token)
    }
    DllCall("gdi32\DeleteObject", "Ptr", hbm)
    return ok && FileExist(path)
}

; Shows / hides the ISO week numbers
cal_ToggleWeeks(*) {
    global cal_weekNumbers
    cal_weekNumbers := !cal_weekNumbers
    cal_SaveSetting("weekNumbers", cal_weekNumbers)
    cal_Build(cal_year)
}

; Shows / hides the pale band of the current week
cal_ToggleCurWeek(*) {
    global cal_curWeek
    cal_curWeek := !cal_curWeek
    cal_SaveSetting("curWeek", cal_curWeek)
    cal_Build(cal_year)
}

; Window hotkeys: work only while the Calendar window is active
cal_BindKeys() {
    global cal_keysBound
    if cal_keysBound
        return
    cal_keysBound := true
    HotIf(cal_WindowActive)
    for k in ["Left", "PgUp"]
        try Hotkey(k, cal_Prev, "On")
    for k in ["Right", "PgDn"]
        try Hotkey(k, cal_Next, "On")
    try Hotkey("Home", cal_GoToday, "On")
    key := Trim(cal_refreshKey)
    if (key != "")
        try Hotkey(key, cal_Refresh, "On")  ; an invalid key name is ignored
    key := Trim(cal_editKey)
    if (key != "")
        try Hotkey(key, cal_Edit, "On")
    key := Trim(cal_pastKey)
    if (key != "")
        try Hotkey(key, cal_TogglePast, "On")
    key := Trim(cal_printKey)
    if (key != "")
        try Hotkey(key, cal_Print, "On")
    key := Trim(cal_saveKey)
    if (key != "")
        try Hotkey(key, cal_SavePicture, "On")
    HotIf(cal_MouseInWindow)            ; the wheel works only with the mouse over the window
    try Hotkey("WheelUp", cal_Prev, "On")
    try Hotkey("WheelDown", cal_Next, "On")
    key := Trim(cal_saveKey)
    if (key != "") {
        HotIf(cal_NoteActive)           ; the same key saves the note in the note dialog
        try Hotkey(key, cal_NoteCtrlS, "On")
    }
    HotIf()
}

cal_WindowActive(*) {
    return IsObject(cal_gui) && !IsObject(cal_noteDlg) && WinActive("ahk_id " cal_gui.Hwnd)
}

; True while the mouse pointer is over the Calendar window
cal_MouseInWindow(*) {
    if !IsObject(cal_gui) || IsObject(cal_noteDlg)
        return false
    MouseGetPos(, , &hwnd)
    return hwnd = cal_gui.Hwnd
}

; ------------------------------ Ini file --------------------------

; Creates Calendar.ini with a sample if it does not exist; returns true if the file exists afterwards
cal_EnsureIni() {
    if FileExist(cal_iniPath)
        return true
    text := "; Calendar data and settings (UTF-8). Lines starting with `; are comments.`r`n"
    text .= "; Dates: DD.MM.YYYY (YYYY-MM-DD also works).`r`n`r`n"
    text .= "[birthdays]`r`n"
    text .= "; DD.MM.YYYY=Full name`r`n"
    text .= "13.11.1965=Сара Коннор`r`n"
    text .= "12.05.2003=Кайл Риз`r`n"
    text .= "28.02.1985=Джон Коннор`r`n`r`n"
    text .= "[notes]`r`n"
    text .= "; DD.MM.YYYY=text (a line break is written as \n, a backslash as \\)`r`n"
    text .= "; Double-click a day in the calendar to add or edit a note.`r`n`r`n"
    text .= "[settings]`r`n"
    text .= "; Written by the View menu: dimPast, layout (4x3 / 3x4), weekNumbers, curWeek, lang (en/ru/uk), theme (dark/light)`r`n"
    try {
        f := FileOpen(cal_iniPath, "w", "UTF-8")
        f.Write(text)
        f.Close()
        return true
    } catch {
        return false
    }
}

; Lines of the ini file (empty array if it cannot be read)
cal_IniLines() {
    try {
        text := FileRead(cal_iniPath, "UTF-8")      ; BOM is stripped automatically
    } catch {
        return []
    }
    return StrSplit(text, "`n", "`r")
}

; Writes the lines back (UTF-8 with BOM); returns true on success
cal_IniWrite(lines) {
    while (lines.Length && Trim(lines[lines.Length]) = "")
        lines.Pop()
    text := ""
    for ln in lines
        text .= ln "`r`n"
    try {
        f := FileOpen(cal_iniPath, "w", "UTF-8")
        f.Write(text)
        f.Close()
        return true
    } catch {
        return false
    }
}

; Changes ONE line of a section and leaves everything else (comments, order, other lines) as it is.
; isMatch(key) tells which line is meant. newLine "" deletes the line; if no line matches,
; the new one is added at the end of the section (the section is created if needed).
; Returns true on success
cal_IniPut(section, isMatch, newLine) {
    lines := cal_IniLines()
    secStart := 0, lastContent := 0, hit := 0
    inSec := false
    for i, ln in lines {
        t := Trim(ln)
        if RegExMatch(t, "^\[(.*)\]$", &mt) {
            if inSec
                break                           ; the next section begins
            if (StrLower(Trim(mt[1])) = section) {
                inSec := true
                secStart := i
            }
            continue
        }
        if (!inSec || t = "")
            continue
        lastContent := i
        if (!hit && SubStr(t, 1, 1) != ";") {
            p := InStr(t, "=")
            if (p && isMatch(Trim(SubStr(t, 1, p - 1))))
                hit := i
        }
    }

    if hit {
        if (newLine = "")
            lines.RemoveAt(hit)
        else
            lines[hit] := newLine
    } else if (newLine = "") {
        return true                             ; nothing to delete
    } else if secStart {
        lines.InsertAt((lastContent ? lastContent : secStart) + 1, newLine)
    } else {
        if (lines.Length && Trim(lines[lines.Length]) != "")
            lines.Push("")
        lines.Push("[" section "]")
        lines.Push(newLine)
    }
    return cal_IniWrite(lines)
}

; Saves one value into [settings]
cal_SaveSetting(key, value) {
    return cal_IniPut("settings", (k) => (k = key), key "=" value)
}

; True if the ini key k is the date y-m-d (in any supported notation)
cal_SameDate(k, y, m, d) {
    dt := cal_ParseDate(k)
    return dt && dt["y"] = y && dt["m"] = m && dt["d"] = d
}

; Line breaks <-> \n and backslashes <-> \\ (a note is one line in the file)
cal_Escape(s) {
    s := StrReplace(s, "\", "\\")
    s := StrReplace(s, "`r`n", "`n")
    s := StrReplace(s, "`r", "`n")
    return StrReplace(s, "`n", "\n")
}

cal_Unescape(s) {
    out := ""
    i := 1
    n := StrLen(s)
    while (i <= n) {
        ch := SubStr(s, i, 1)
        if (ch = "\" && i < n) {
            nx := SubStr(s, i + 1, 1)
            if (nx = "n") {
                out .= "`n"
                i += 2
                continue
            }
            if (nx = "\") {
                out .= "\"
                i += 2
                continue
            }
        }
        out .= ch
        i++
    }
    return out
}

; Reads the whole ini file: birthdays, notes and settings (a missing file is created first)
cal_LoadIni() {
    global cal_people, cal_notes
    cal_people := []
    cal_notes := Map()
    cal_EnsureIni()

    sec := ""
    for ln in cal_IniLines() {
        t := Trim(ln)
        if (t = "" || SubStr(t, 1, 1) = ";")
            continue
        if RegExMatch(t, "^\[(.*)\]$", &mt) {
            sec := StrLower(Trim(mt[1]))
            continue
        }
        p := InStr(t, "=")
        if !p
            continue
        k := Trim(SubStr(t, 1, p - 1))
        v := Trim(SubStr(t, p + 1))
        if (sec = "birthdays") {
            dt := cal_ParseDate(k)
            if (dt && v != "")
                cal_people.Push(Map("name", v, "y", dt["y"], "m", dt["m"], "d", dt["d"]))
        } else if (sec = "notes") {
            dt := cal_ParseDate(k)
            if (dt && v != "")
                cal_notes[dt["y"] * 10000 + dt["m"] * 100 + dt["d"]] := cal_Unescape(v)
        } else if (sec = "settings") {
            cal_ApplySetting(k, v)
        }
    }
}

; Applies one value of [settings] (unknown names and bad values are ignored)
cal_ApplySetting(k, v) {
    global cal_dimPast, cal_cols, cal_weekNumbers, cal_curWeek, cal_lang, cal_theme
    k := StrLower(k)
    v := StrLower(v)
    isOn := (v = "1" || v = "true" || v = "yes")
    if (k = "dimpast") {
        cal_dimPast := isOn
    } else if (k = "layout") {
        cal_cols := (v = "3x4") ? 3 : 4
    } else if (k = "weeknumbers") {
        cal_weekNumbers := isOn
    } else if (k = "curweek") {
        cal_curWeek := isOn
    } else if (k = "lang") {
        if (v = "ua")
            v := "uk"
        if (v = "en" || v = "ru" || v = "uk")
            cal_lang := v
    } else if (k = "theme") {
        if (v = "dark" || v = "light")
            cal_theme := v
    }
}

; ------------------------------ Notes -----------------------------

; Mouse click on the window: a double click on a day opens the note of that day.
; The day cells let the mouse through, so the click arrives at the window itself and the day
; is found by the coordinates. Works with or without WM_LBUTTONDBLCLK (class style)
cal_OnClick(wParam, lParam, msg, hwnd) {
    global cal_lastClickKey, cal_lastClickTick
    if (!IsObject(cal_gui) || hwnd != cal_gui.Hwnd || IsObject(cal_noteDlg))
        return
    cx := lParam & 0xFFFF
    cy := (lParam >> 16) & 0xFFFF
    key := 0
    for cell in cal_cells {
        if (cx >= cell[1] && cx < cell[1] + cell[3] && cy >= cell[2] && cy < cell[2] + cell[4]) {
            key := cell[5]
            break
        }
    }
    if !key {
        cal_lastClickKey := 0
        return
    }
    isDouble := (msg = 0x203)
        || (key = cal_lastClickKey && A_TickCount - cal_lastClickTick <= DllCall("user32\GetDoubleClickTime"))
    if isDouble {
        cal_lastClickKey := 0
        SetTimer(cal_EditNote.Bind(key), -1)    ; leave the message handler first
    } else {
        cal_lastClickKey := key
        cal_lastClickTick := A_TickCount
    }
}

; Small dialog with the note of a day (key = year * 10000 + month * 100 + day)
cal_EditNote(key) {
    global cal_noteDlg, cal_noteKey, cal_noteEdit, cal_noteBtn
    if (!IsObject(cal_gui) || IsObject(cal_noteDlg))
        return
    y := key // 10000
    m := Mod(key // 100, 100)
    d := Mod(key, 100)
    old := cal_notes.Has(key) ? cal_notes[key] : ""

    if cal_dark {
        bg := 0x1E1E1E, fg := 0xE6E6E6, editBg := 0x2B2B2B
    } else {
        bg := 0xFFFFFF, fg := 0x202020, editBg := 0xFFFFFF
    }
    fs := cal_fontSize
    sc := A_ScreenDPI / 96
    pad := Round(fs * 1.2 * sc)
    edW := Round(fs * 36 * sc)
    edH := Round(fs * 12 * sc)
    btnW := Round(fs * 8 * sc)
    btnH := Round(fs * 2.6 * sc)

    dlg := Gui("-DPIScale +Owner" cal_gui.Hwnd " -MinimizeBox -MaximizeBox", cal_LongDate(Format("{:04}{:02}{:02}", y, m, d)))
    dlg.BackColor := Format("{:06X}", bg)
    dlg.SetFont("s" fs " c" Format("{:06X}", fg), "Segoe UI")
    ed := dlg.Add("Edit", Format("x{} y{} w{} h{} Multi WantReturn VScroll Background{:06X} c{:06X}", pad, pad, edW, edH, editBg, fg)
        , StrReplace(old, "`n", "`r`n"))
    by := pad + edH + pad
    btnDel := dlg.Add("Button", Format("x{} y{} w{} h{}", pad, by, btnW, btnH), cal_T("delete"))
    btnSave := dlg.Add("Button", Format("x{} y{} w{} h{}", pad + edW - 2 * btnW - pad, by, btnW, btnH), cal_T("ok"))
    btnCancel := dlg.Add("Button", Format("x{} y{} w{} h{}", pad + edW - btnW, by, btnW, btnH), cal_T("cancel"))
    btnCancel.OnEvent("Click", cal_NoteClose)   ; the only way to leave without saving
    btnDel.OnEvent("Click", cal_NoteSave.Bind(key, ""))      ; no edit control = delete the note
    btnSave.OnEvent("Click", cal_NoteSave.Bind(key, ed))
    ; "OK" is available only while there is some text, "Delete" only if the day has a note
    btnSave.Enabled := (old != "")
    btnDel.Enabled := (old != "")
    ed.OnEvent("Change", (*) => btnSave.Enabled := (Trim(ed.Value, "`r`n `t") != ""))
    dlg.OnEvent("Escape", cal_NoteAuto)         ; Esc and the close button save, too
    dlg.OnEvent("Close", cal_NoteAuto)
    if cal_dark
        cal_ApplyDarkMode(dlg, [btnDel, btnSave, btnCancel])

    ToolTip()
    cal_gui.Opt("+Disabled")                    ; modal: the calendar cannot be rebuilt under the dialog
    cal_noteDlg := dlg
    cal_noteKey := key, cal_noteEdit := ed, cal_noteBtn := btnSave
    dlg.Show(Format("w{} h{}", edW + 2 * pad, by + btnH + pad))
    ; EM_SETSEL: caret at the very end, nothing selected (a huge position is clamped to the end;
    ; the length of ed.Value cannot be used, it counts a line break as 1 character instead of 2)
    SendMessage(0xB1, 0x7FFFFFFF, 0x7FFFFFFF, ed)
}

; Esc / close button of the note dialog: saves the text if there is any (an empty field never deletes
; a note this way - that is what the "Delete" button is for)
cal_NoteAuto(*) {
    if (IsObject(cal_noteDlg) && Trim(cal_noteEdit.Value, "`r`n `t") != "")
        cal_NoteSave(cal_noteKey, cal_noteEdit)
    else
        cal_NoteClose()
}

; Ctrl+S in the note dialog = the "OK" button
cal_NoteCtrlS(*) {
    if (IsObject(cal_noteDlg) && cal_noteBtn.Enabled)
        cal_NoteSave(cal_noteKey, cal_noteEdit)
}

; True while the note dialog is the active window
cal_NoteActive(*) {
    return IsObject(cal_noteDlg) && WinActive("ahk_id " cal_noteDlg.Hwnd)
}

; Closes the note dialog and gives the calendar back
cal_NoteClose(*) {
    global cal_noteDlg
    dlg := cal_noteDlg
    cal_noteDlg := ""
    if IsObject(cal_gui)
        cal_gui.Opt("-Disabled")
    if IsObject(dlg)
        dlg.Destroy()
    if IsObject(cal_gui)
        WinActivate("ahk_id " cal_gui.Hwnd)
}

; "OK" / "Delete" in the note dialog (ed = "" for Delete): writes the ini file; empty text deletes the note
cal_NoteSave(key, ed, *) {
    global cal_notes
    text := IsObject(ed) ? Trim(StrReplace(ed.Value, "`r`n", "`n"), "`n `t") : ""
    cal_NoteClose()

    y := key // 10000
    m := Mod(key // 100, 100)
    d := Mod(key, 100)
    if (text != "" && cal_notes.Has(key) && cal_notes[key] = text) {
        cal_Build(cal_year)                     ; nothing changed: no need to touch the file
        return
    }
    line := (text = "") ? "" : Format("{:02}.{:02}.{:04}=", d, m, y) cal_Escape(text)
    if !cal_IniPut("notes", (k) => cal_SameDate(k, y, m, d), line) {
        MsgBox(cal_T("createFail") "`n`n" cal_iniPath, cal_T("title"), "Iconx")
        return
    }
    if (text = "") {
        if cal_notes.Has(key)
            cal_notes.Delete(key)
    } else
        cal_notes[key] := text
    cal_Build(cal_year)
}

; ---------------------------- Birthdays ---------------------------

; Parses DD.MM.YYYY, DD/MM/YYYY or YYYY-MM-DD into a Map(y, m, d); returns 0 on failure
cal_ParseDate(s) {
    if RegExMatch(s, "^(\d{1,2})[./](\d{1,2})[./](\d{4})$", &mt)
        y := Integer(mt[3]), mo := Integer(mt[2]), d := Integer(mt[1])
    else if RegExMatch(s, "^(\d{4})-(\d{1,2})-(\d{1,2})$", &mt)
        y := Integer(mt[1]), mo := Integer(mt[2]), d := Integer(mt[3])
    else
        return 0

    if (y < 1 || mo < 1 || mo > 12 || d < 1 || d > cal_DaysInMonth(y, mo))
        return 0
    return Map("y", y, "m", mo, "d", d)
}

; Month and day of the person's birthday in the given year as [m, d]
; (Feb 29 in a non-leap year -> Mar 1)
cal_BirthdayMD(p, year) {
    m := p["m"], d := p["d"]
    if (m = 2 && d = 29 && cal_DaysInMonth(year, 2) = 28)
        m := 3, d := 1
    return [m, d]
}

; Birthdays of the given year grouped by day: Map(month * 100 + day -> array of people).
; Nobody is shown in the years before the birth year
cal_BirthdaysByDay(year) {
    res := Map()
    for p in cal_people {
        if (year < p["y"])
            continue
        md := cal_BirthdayMD(p, year)
        key := md[1] * 100 + md[2]
        if !res.Has(key)
            res[key] := []
        res[key].Push(p)
    }
    return res
}

; Tooltip text for a day: one block per person, blocks separated by an empty line.
; Name, birth date (with "(in N days)" while the birthday is still ahead this year), zodiac sign,
; age reached on that birthday. All relative to today
cal_TipText(list, year) {
    today := SubStr(A_Now, 1, 8)
    curY := Integer(A_YYYY)
    out := ""
    for p in list {
        n := year - p["y"]                          ; age reached on that birthday
        md := cal_BirthdayMD(p, year)
        daysTo := DateDiff(Format("{:04}{:02}{:02}", year, md[1], md[2]), today, "Days")

        txt := p["name"] "`n" Format("{:02}.{:02}.{:04}", p["d"], p["m"], p["y"])
        if (daysTo > 0 && year = curY) {            ; days left: current year only
            daysWord := (cal_langCode = "en" && daysTo = 1) ? "day" : cal_T("daysWord")
            txt .= " (" cal_T("inWord") " " daysTo " " daysWord ")"
        } else if (daysTo = 0) {
            txt .= " (" cal_T("todayWord") ")"
        }                                           ; passed or another year: no brackets

        txt .= "`n" cal_T("zodiac") ": " cal_T("signs")[cal_ZodiacIdx(Format("{:02}{:02}", p["m"], p["d"]))]

        ageKey := (daysTo > 0) ? "turns" : (daysTo = 0) ? "turnsNow" : "turned"
        txt .= "`n" cal_T(ageKey) ": " n

        out .= (out != "" ? "`n`n" : "") txt
    }
    return out
}

; Zodiac sign index (1 = Capricorn ... 12 = Sagittarius) by "MMDD" string
cal_ZodiacIdx(md) {
    static limits := ["0121", "0220", "0321", "0421", "0522", "0622",
                      "0723", "0823", "0924", "1024", "1123", "1222"]
    for i, limit in limits {
        if (md < limit)
            return i
    }
    return 1                            ; Dec 22 - Dec 31 -> Capricorn again
}

; Timer: shows a tooltip while the mouse is over a birthday day, hides it otherwise.
; The day cells are plain Text controls that let the mouse through, so the cursor
; position is checked against the stored cell rectangles
cal_HoverTick() {
    global cal_tipIdx
    if !IsObject(cal_gui) {
        ToolTip()
        cal_tipIdx := 0
        return
    }
    CoordMode("Mouse", "Screen")
    CoordMode("ToolTip", "Screen")
    MouseGetPos(&sx, &sy, &hwnd)
    idx := 0
    if (hwnd = cal_gui.Hwnd) {
        ; Screen -> window client coordinates
        pt := Buffer(8, 0)
        NumPut("Int", sx, pt, 0)
        NumPut("Int", sy, pt, 4)
        DllCall("user32\ScreenToClient", "Ptr", cal_gui.Hwnd, "Ptr", pt)
        cx := NumGet(pt, 0, "Int")
        cy := NumGet(pt, 4, "Int")
        for i, area in cal_hot {
            if (cx >= area["x"] && cx < area["x"] + area["w"] && cy >= area["y"] && cy < area["y"] + area["h"]) {
                idx := i
                break
            }
        }
    }
    if (idx = cal_tipIdx)
        return
    cal_tipIdx := idx
    if idx
        ToolTip(cal_hot[idx]["tip"], sx + 16, sy + 20)
    else
        ToolTip()
}

; Writes a small 24-bit BMP file (d x d pixels) with the marks of a day and returns its path:
;   ringColor >= 0  an anti-aliased ring (or a filled circle, if filled) - a birthday
;   sqColor >= 0    an anti-aliased square frame - a note (a ring, if any, is drawn inside it)
; Everything else is filled with bgColor, so no transparency is needed. The pixels are computed
; here, no GDI/GDI+ calls
cal_MarkBmp(d, ringT, sqT, bgColor, ringColor, filled, sqColor) {
    static seq := 0
    seq++
    path := A_Temp "\cal_mark_" A_TickCount "_" seq ".bmp"

    rowBytes := (d * 3 + 3) & ~3                ; every row is padded to 4 bytes
    size := 54 + rowBytes * d
    buf := Buffer(size, 0)
    NumPut("UShort", 0x4D42, buf, 0)            ; "BM"
    NumPut("UInt", size, buf, 2)                ; file size
    NumPut("UInt", 54, buf, 10)                 ; offset of the pixel data
    NumPut("UInt", 40, buf, 14)                 ; BITMAPINFOHEADER size
    NumPut("Int", d, buf, 18)                   ; width
    NumPut("Int", d, buf, 22)                   ; height (positive = rows go bottom-up)
    NumPut("UShort", 1, buf, 26)                ; planes
    NumPut("UShort", 24, buf, 28)               ; bits per pixel

    bR := (bgColor >> 16) & 0xFF, bG := (bgColor >> 8) & 0xFF, bB := bgColor & 0xFF
    rR := (ringColor >> 16) & 0xFF, rG := (ringColor >> 8) & 0xFF, rB := ringColor & 0xFF
    sR := (sqColor >> 16) & 0xFF, sG := (sqColor >> 8) & 0xFF, sB := sqColor & 0xFF
    r := d / 2
    rOut := r - 0.5                             ; outer edge of the square / circle
    cOut := (sqColor >= 0) ? rOut - sqT - 1 : rOut      ; with a square the circle is a bit smaller
    cIn := cOut - ringT                         ; inner edge of the ring
    loop d {
        py := A_Index - 1                       ; pixel row from the top
        rowOff := 54 + (d - 1 - py) * rowBytes
        loop d {
            px := A_Index - 1
            dx := px + 0.5 - r
            dy := py + 0.5 - r
            cR := bR, cG := bG, cB := bB
            if (sqColor >= 0) {
                cheb := Max(Abs(dx), Abs(dy))
                a := Min(Max(rOut - cheb + 0.5, 0), 1) * Min(Max(cheb - (rOut - sqT) + 0.5, 0), 1)
                cR += (sR - cR) * a, cG += (sG - cG) * a, cB += (sB - cB) * a
            }
            if (ringColor >= 0) {
                dist := Sqrt(dx * dx + dy * dy)
                a := Min(Max(cOut - dist + 0.5, 0), 1)          ; coverage of the outer edge
                if !filled
                    a *= Min(Max(dist - cIn + 0.5, 0), 1)       ; and of the inner edge
                cR += (rR - cR) * a, cG += (rG - cG) * a, cB += (rB - cB) * a
            }
            off := rowOff + px * 3
            NumPut("UChar", Round(cB), buf, off)                ; BMP stores B, G, R
            NumPut("UChar", Round(cG), buf, off + 1)
            NumPut("UChar", Round(cR), buf, off + 2)
        }
    }
    f := FileOpen(path, "w")
    f.RawWrite(buf)
    f.Close()
    return path
}
; ------------------------------------------------------------------

; ----------------------- Colors of the headers ---------------------

; Header color (0xRRGGBB) of the month m (1..12)
cal_MonthColor(m) {
    if !cal_gradient
        return cal_neutralColor
    t := cal_monthTemp.Has(m) ? cal_monthTemp[m] : 0.5
    return cal_RampColor(t)
}

; Maps a temperature 0..1 to a color: linear blend between the two nearest ramp stops
cal_RampColor(t) {
    n := cal_ramp.Length
    t := Min(Max(t, 0), 1)
    loop n - 1 {
        a := cal_ramp[A_Index]
        b := cal_ramp[A_Index + 1]
        if (t <= b[1] || A_Index = n - 1) {
            f := (b[1] = a[1]) ? 0 : Min(Max((t - a[1]) / (b[1] - a[1]), 0), 1)
            ca := a[2], cb := b[2]
            rr := cal_Lerp((ca >> 16) & 0xFF, (cb >> 16) & 0xFF, f)
            gg := cal_Lerp((ca >> 8) & 0xFF, (cb >> 8) & 0xFF, f)
            bb := cal_Lerp(ca & 0xFF, cb & 0xFF, f)
            return (rr << 16) | (gg << 8) | bb
        }
    }
    return cal_ramp[n][2]
}

cal_Lerp(a, b, f) {
    return Round(a + (b - a) * f)
}

; Dark or white text, whichever is readable on the given background color
cal_TextOn(c) {
    lum := 0.299 * ((c >> 16) & 0xFF) + 0.587 * ((c >> 8) & 0xFF) + 0.114 * (c & 0xFF)
    return (lum >= 150) ? 0x1A1A1A : 0xFFFFFF
}

; Bold font for one control (the color is passed too, so it is not lost)
cal_BoldFont(ctrl, fs, rgb) {
    ctrl.SetFont("s" fs " bold c" Format("{:06X}", rgb), "Segoe UI")
}
; ------------------------------------------------------------------

; ------------------------- Dates and language ---------------------

cal_DaysInMonth(y, m) {
    if (m = 2)
        return (Mod(y, 4) = 0 && (Mod(y, 100) != 0 || Mod(y, 400) = 0)) ? 29 : 28
    return (m = 4 || m = 6 || m = 9 || m = 11) ? 30 : 31
}

; Picks the language (called on every opening)
cal_LoadLocale() {
    global cal_langCode, cal_monthNames, cal_dayNames

    cal_langCode := cal_ResolveLang()
    cal_monthNames := cal_T("months")
    cal_dayNames := cal_T("wdays")
}
; ------------------------------------------------------------------

; ----------------------------- Theme ------------------------------

; Resolves the cal_theme setting: true = dark. "system" reads the Windows app theme from the registry
cal_IsDark() {
    t := StrLower(Trim(cal_theme))
    if (t = "dark")
        return true
    if (t = "light")
        return false
    try {
        return RegRead("HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme") = 0
    } catch {
        return false                    ; no such value -> light
    }
}

; Dark title bar and dark-themed native controls (best effort, Windows 10 1903+)
cal_ApplyDarkMode(g, ctrls) {
    buf := Buffer(4, 0)
    NumPut("Int", 1, buf)
    ; DWMWA_USE_IMMERSIVE_DARK_MODE is 20 on recent builds, 19 on older Windows 10
    if DllCall("dwmapi\DwmSetWindowAttribute", "Ptr", g.Hwnd, "Int", 20, "Ptr", buf, "Int", 4) != 0
        DllCall("dwmapi\DwmSetWindowAttribute", "Ptr", g.Hwnd, "Int", 19, "Ptr", buf, "Int", 4)
    cal_SetAppMode(2)                   ; 2 = ForceDark
    for ctrl in ctrls
        DllCall("uxtheme\SetWindowTheme", "Ptr", ctrl.Hwnd, "Str", "DarkMode_Explorer", "Ptr", 0)
}

; The dark app mode is process-wide (it also affects the menus of the script that includes this file),
; so it is switched back when a later opening uses the light theme
cal_ResetAppMode() {
    if cal_appModeForced
        cal_SetAppMode(0)               ; 0 = Default
}

; uxtheme ordinal 135 = SetPreferredAppMode (0 = Default, 2 = ForceDark)
cal_SetAppMode(mode) {
    global cal_appModeForced
    try {
        hUx := DllCall("GetModuleHandle", "Str", "uxtheme", "Ptr")
        fn := DllCall("GetProcAddress", "Ptr", hUx, "Ptr", 135, "Ptr")
        if fn {
            DllCall(fn, "Int", mode)
            cal_appModeForced := (mode = 2)
        }
    }
}
; ------------------------------------------------------------------
