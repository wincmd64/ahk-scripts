; File uploader

#Requires AutoHotkey v2.0
#SingleInstance Off     ; a second instance hands its files over to the first one
#NoTrayIcon

; ============== [SETTINGS] ==============
SplitPath(A_ScriptFullPath, , &scriptDir, , &scriptName)
Ini := scriptDir "\" scriptName ".ini"
if !FileExist(Ini)       ; first run: write the defaults, so there is something to edit
    try FileAppend("[settings]`r`nkeys=%AppData%\uploader_keys.ini`r`ntheme=system`r`nzip=0`r`ngofile_one_folder=1`r`n", Ini, "UTF-16")
Cfg := {
    theme: IniRead(Ini, "settings", "theme", "system"),             ; system / dark / light
    zip: IniRead(Ini, "settings", "zip", "0") = "1",                ; archivate by default
    keys: ExpandEnv(IniRead(Ini, "settings", "keys", "%AppData%\uploader_keys.ini")),
    oneFolder: IniRead(Ini, "settings", "gofile_one_folder", "1") = "1"  ; one gofile link for the whole batch
}

; ============== [HOSTS] =================
; name    - button caption
; info    - limits, shown in the button tooltip
; max     - max file size in bytes, 0 = no check
; ext     - allowed extensions, "" = any
; key     - "" = no key, "need" = required, "opt" = optional
; reject  - optional, (ext, size) => reason why the host will not take the file, or ""
; request - (path, name, key) => array of curl config lines
; parse   - (body, item) => link, or "" if the reply is not a link
GB := 1024 ** 3, MB := 1024 ** 2
Hosts := [
    {name: "litterbox", info: "1 GB, 3 days", max: GB, ext: "", key: "",
        request: (p, n, k) => [Opt("url", "https://litterbox.catbox.moe/resources/internals/api.php"),
            Opt("form", "reqtype=fileupload"), Opt("form", "time=72h"), FormFile("fileToUpload", p)],
        parse: (b, it) => PlainLink(b, "catbox\.moe")},
    {name: "x0.at", info: "1 GB, 3 days min", max: GB, ext: "", key: "",
        request: (p, n, k) => [Opt("url", "https://x0.at"), FormFile("file", p)],
        parse: (b, it) => PlainLink(b, "x0\.at")},
    {name: "gofile", info: "no size limit, 10 days after the last download", max: 0, ext: "", key: "opt",
        request: GofileRequest, parse: GofileParse},
    {name: "pixeldrain", info: "10 GB, 60 days", max: 10 * GB, ext: "", key: "need",
        request: (p, n, k) => [Opt("url", "https://pixeldrain.com/api/file/" UriEncode(n)),
            Opt("user", ":" k), Opt("upload-file", StrReplace(p, "\", "/"))],
        parse: (b, it) => (id := JsonStr(b, "id")) ? "https://pixeldrain.com/u/" id : ""},
    {name: "imgbb", info: "32 MB, images", max: 32 * MB, ext: "jpg,jpeg,jfif,png,bmp,gif,tif,tiff,webp,heic,avif", key: "need",
        request: (p, n, k) => [Opt("url", "https://api.imgbb.com/1/upload?key=" UriEncode(k)), FormFile("image", p)],
        parse: (b, it) => JsonStr(b, "url")},
    {name: "catbox", info: "200 MB, 2 years after the last access`n(permanent with a userhash in API keys)", max: 200 * MB, ext: "", key: "opt",
        reject: (ext, size) => ext ~= "i)^(exe|scr|cpl|doc.*|jar)$" ? "." ext " is not allowed"
            : ext = "gif" && size > 20 * MB ? "too big: max 20 MB for .gif" : "",
        request: CatboxRequest, parse: (b, it) => PlainLink(b, "catbox\.moe")}
]
; ========================================

Title := "Drop files here, then press 1-" Hosts.Length
Items := []             ; {path, name, size, dir, state, host, link, md5, srvMd5, srcs, packed}
                        ; state: new / queued / active / done / error / skip / zipped
Job := 0                ; running process: {item, phase, h, log, out, cfg}
RunItems := []          ; items of the current run, to copy the link when it is over
Gofile := {folder: "", token: ""}
Hash := 0               ; running MD5 calculation
TempDir := A_Temp "\uploader_" ProcessExist()
Curl := FileExist(A_WinDir "\System32\curl.exe") ? A_WinDir "\System32\curl.exe" : "curl.exe"
SevenZip := Find7z()
if !SevenZip
    Cfg.zip := false

; ============== [START] =================
startFiles := ReadArgs()
SetTitleMatchMode 3
if other := WinExist(Title " ahk_class AutoHotkeyGUI") {
    if startFiles.Length
        SendFiles(other, startFiles)
    WinActivate(other)
    ExitApp
}

try DirDelete(TempDir, true)    ; left from a killed process with the same PID
Main := Gui("+Resize +MinSize816x260", Title)
Main.SetFont("s9", "Segoe UI")
Main.MarginX := Main.MarginY := 8
FileMenu := Menu()
FileMenu.Add("Add files...`tCtrl+O", (*) => PickFiles())
FileMenu.Add("Paste files`tCtrl+V", (*) => PasteFiles())
FileMenu.Add("Clear list", (*) => ClearList())
FileMenu.Add()
FileMenu.Add("Stop upload", (*) => StopAll())
FileMenu.Add()
FileMenu.Add("Exit`tEsc", (*) => CloseApp())
OptMenu := Menu()
OptMenu.Add("Edit API keys", (*) => EditKeys())
OptMenu.Add(ZipItem := SevenZip ? "Zip`tAlt+Z" : "Zip (7z.exe missing)", (*) => ToggleZip())
if !SevenZip
    OptMenu.Disable(ZipItem)
OptMenu.Add(OneLink := "gofile: one link for all files", (*) => ToggleOneFolder())
OptMenu.Add()
OptMenu.Add("Add to SendTo", (*) => (AddToSendTo(), Info.Text := "Shortcut created in SendTo"))
OptMenu.Add("Dark theme", (*) => ToggleTheme())
Bar := MenuBar()
Bar.Add("&File", FileMenu)
Bar.Add("&Options", OptMenu)
Main.MenuBar := Bar

LV := Main.AddListView("xm ym w800 h260 NoSort +LV0x10000", ["File", "Size", "Status", "Link", "MD5"])
for i, w in [250, 65, 130, 216, 115]
    LV.ModifyCol(i, w)
LV.ModifyCol(2, "Right")
SendMessage(0x104A, 0, 0, LV)       ; LVM_SETTOOLTIPS: no own tooltips of the list, see TrackTip
LV.OnEvent("DoubleClick", (ctl, row) => row && CopyText(Items[row].link, "Link copied"))
LV.OnEvent("ContextMenu", ShowRowMenu)
LV.OnEvent("ItemSelect", ShowStatus)
LV.OnEvent("Click", (*) => SetTimer(UpdateButtons, -10))   ; (de)selecting all rows at once sends no ItemSelect
HostBtns := []
for i, host in Hosts {
    btn := Main.AddButton((i = 1 ? "xm y+8" : "x+4 yp") " w86 h22", i "  " host.name)
    btn.OnEvent("Click", StartHost.Bind(i))
    HostBtns.Push(btn)
}
Info := Main.AddText("x+12 yp+3 w240 h16 +0x4000")
Main.OnEvent("DropFiles", (g, ctl, files, *) => AddFiles(files))
Main.OnEvent("Size", OnSize)
Main.OnEvent("Close", (*) => CloseApp())
Main.OnEvent("Escape", (*) => CloseApp())
OnExit(Cleanup)
OnMessage(0x4A, OnCopyData)     ; WM_COPYDATA: files from another instance
OnMessage(0x06, OnActivate)     ; WM_ACTIVATE: the key file could have been edited
Tip := {key: "", text: ""}      ; what is under the mouse and its tooltip
OnMessage(0x200, TrackTip)      ; WM_MOUSEMOVE
Dark := false                   ; set by ApplyTheme
OnMessage(0x91, DrawMenuBar)    ; undocumented messages, the only way to get a dark menu bar
OnMessage(0x92, DrawMenuItem)
OnMessage(0x85, HideMenuLine)   ; WM_NCPAINT
OnMessage(0x86, HideMenuLine)   ; WM_NCACTIVATE

; the header sends its notifications to the ListView, so the ListView is subclassed
Header := SendMessage(0x101F, 0, 0, LV)
HeaderProc := CallbackCreate(LvSubclass, , 6)
DllCall("comctl32\SetWindowSubclass", "ptr", LV.Hwnd, "ptr", HeaderProc, "uptr", 1, "uptr", 0)

HotIfWinActive("ahk_id " Main.Hwnd)
for i, host in Hosts {
    Hotkey(i, StartHost.Bind(i))
    Hotkey("Numpad" i, StartHost.Bind(i))
}
Hotkey("!z", (*) => ToggleZip())
Hotkey("Delete", (*) => RemoveSelected())
Hotkey("^c", (*) => CopyLinks())
Hotkey("^o", (*) => PickFiles())
Hotkey("^v", (*) => PasteFiles())
Hotkey("^a", (*) => (LV.Modify(0, "Select"), UpdateButtons()))
HotIfWinActive()

UpdateButtons()
ApplyTheme()
AddFiles(startFiles)
Main.Show()
LV.Focus()

; ============== [HOST HELPERS] ==========

; One line of a curl config file
Opt(name, value) {
    value := StrReplace(StrReplace(value, "\", "\\"), '"', '\"')
    return name ' = "' value '"'
}

; The path is quoted for curl, otherwise "," and ";" in file names break the form
FormFile(field, path) => Opt("form", field '=@"' StrReplace(path, "\", "/") '"')

; Accept the reply only if it is a link to the expected host (not an error page or a stub)
PlainLink(body, domain) => RegExMatch(Trim(body, " `t`r`n"), "i)^https?://([\w-]+\.)*" domain "/\S+$", &m) ? m[0] : ""

JsonStr(body, name) => RegExMatch(body, '"' name '"\s*:\s*"((?:[^"\\]|\\.)*)"', &m) ? StrReplace(m[1], "\/", "/") : ""

CatboxRequest(path, name, key) {
    lines := [Opt("url", "https://catbox.moe/user/api.php"), Opt("form", "reqtype=fileupload")]
    if key
        lines.Push(Opt("form", "userhash=" key))
    lines.Push(FormFile("fileToUpload", path))
    return lines
}

GofileRequest(path, name, key) {
    lines := [Opt("url", "https://upload.gofile.io/uploadfile")]
    token := key ? key : Gofile.token
    if token
        lines.Push(Opt("header", "Authorization: Bearer " token))
    if Cfg.oneFolder && Gofile.folder && token
        lines.Push(Opt("form", "folderId=" Gofile.folder))
    lines.Push(FormFile("file", path))      ; the file goes last, after the parameters
    return lines
}

GofileParse(body, item) {
    link := JsonStr(body, "downloadPage")
    if link {
        if !Gofile.folder
            Gofile.folder := JsonStr(body, "parentFolder")
        if !Gofile.token
            Gofile.token := JsonStr(body, "guestToken")
        item.srvMd5 := JsonStr(body, "md5")
    }
    return link
}

GetKey(host) => host.key ? Trim(IniRead(Cfg.keys, "keys", host.name, "")) : ""

; ============== [LIST] ==================

NewItem(path, size := 0, dir := false) {
    SplitPath(path, &name)
    return {path: path, name: name, size: size, dir: dir, state: "new", host: 0,
        link: "", md5: "", srvMd5: "", srcs: 0, packed: false}
}

AddItem(item, row := Items.Length + 1) {
    Items.InsertAt(row, item)
    LV.Insert(row, , item.name, item.dir ? "folder" : item.srcs ? "" : FormatSize(item.size))
}

; One more row for an uploaded file, to send it to another host
AddCopy(item) {
    copy := NewItem(item.path, FileExist(item.path) ? FileGetSize(item.path) : item.size)
    copy.packed := item.srcs || item.packed     ; our archive, do not pack it again
    AddItem(copy, RowOf(item) + 1)
    return copy
}

AddFiles(files) {
    known := Map()
    known.CaseSense := false
    for item in Items
        known[item.path] := 1
    LV.Modify(0, "-Select")     ; so a host button takes the new files, not the old selection
    for path in files {
        path := RTrim(Trim(path), "\")
        attr := FileExist(path)
        if !attr || known.Has(path)
            continue
        known[path] := 1
        dir := InStr(attr, "D") > 0
        AddItem(NewItem(path, dir ? 0 : FileGetSize(path), dir))
    }
    ShowSummary()
}

PickFiles() {
    Main.Opt("+OwnDialogs")
    AddFiles(FileSelect("M3"))
}

PasteFiles() {
    if DllCall("IsClipboardFormatAvailable", "uint", 15)    ; CF_HDROP
        AddFiles(StrSplit(A_Clipboard, "`n", "`r"))
}

RowOf(item) {
    for i, it in Items
        if it = item
            return i
    return 0
}

SetState(item, state, text) {
    item.state := state
    SetText(item, 3, text)
}

SetText(item, col, text) {
    if (row := RowOf(item)) && LV.GetText(row, col) != text
        LV.Modify(row, "Col" col, text)
}

SelectedItems() {
    list := [], row := 0
    while row := LV.GetNext(row)
        list.Push(Items[row])
    return list
}

RemoveSelected() {
    for item in SelectedItems()
        RemoveItem(item)
    ShowSummary()
}

RemoveItem(item) {
    if item.state = "active"
        return
    if item.srcs {
        ; give the files back if their archive was not uploaded
        if item.state != "done"
            for src in item.srcs
                SetState(src, "new", "")
    }
    if row := RowOf(item) {
        Items.RemoveAt(row)
        LV.Delete(row)
    }
    if item.srcs || item.packed {
        for it in Items
            if it.path = item.path          ; another row still needs this archive
                return
        try FileDelete(item.path)
    }
}

ShowSummary() {
    done := waiting := failed := 0
    for item in Items
        switch item.state {
            case "done": done++
            case "error", "skip": failed++
            case "new", "queued", "active": waiting++
        }
    Info.Text := (Items.Length ? "Done: " done "   Waiting: " waiting (failed ? "   Failed: " failed : "") "   " : "")
        . (Cfg.zip ? "Zip: on" : "")
    UpdateButtons()
}

; The status column is narrow, the full text of the selected row goes to the bottom line
ShowStatus(ctl, row, selected) {
    if selected && (text := LV.GetText(row, 3))
        Info.Text := text
    SetTimer(UpdateButtons, -10)            ; the buttons depend on the selection
}

; ============== [QUEUE] =================

StartHost(index, *) {
    host := Hosts[index]
    if host.key = "need" && !GetKey(host) {
        Info.Text := host.name ": API key missing"
        return
    }
    chosen := Targets(index)
    if !chosen.Length {
        Info.Text := "Nothing to upload"
        return
    }
    if Cfg.zip {
        if host.ext {
            Info.Text := host.name ": images only, turn Zip off"
            return
        }
    }
    pending := []
    for item in chosen
        pending.Push(item.state = "done" ? AddCopy(item) : item)
    if Cfg.zip
        pending := MakeZipItem(pending)
    Enqueue(pending, index)
}

; What a host button will send. If there are uploaded files among the selected rows, these are
; the selected rows, except for the files this host already has. Otherwise all pending files
Targets(index) {
    list := [], again := false, sel := SelectedItems()
    for item in sel
        again := again || item.state = "done"
    for item in again ? sel : Items
        if IsPending(item) || item.state = "done" && again && !IsOnHost(item, index)
            list.Push(item)
    return list
}

; The same file is already uploaded to this host, or is on its way there
IsOnHost(item, index) {
    for it in Items
        if it.path = item.path && it.host = index && it.state ~= "^(done|active|queued)$"
            return true
    return false
}

Enqueue(list, index) {
    global RunItems, Gofile
    if !Job {
        RunItems := []
        Gofile := {folder: "", token: ""}
    }
    for item in list {
        item.host := index
        if reason := Reject(item, Hosts[index]) {
            SetState(item, "skip", reason)
            continue
        }
        SetState(item, "queued", "queued: " Hosts[index].name)
        RunItems.Push(item)
    }
    ShowSummary()
    if !Job
        NextJob()
}

; Why the host will not take this item, "" = it will
Reject(item, host) {
    if item.dir
        return "folder: turn Zip on"
    SplitPath(item.name, , , &ext)
    if host.ext && !InStr("," host.ext ",", "," ext ",")
        return "not an image"
    if host.HasOwnProp("reject") && reason := host.reject.Call(ext, item.size)
        return reason
    if host.max && item.size > host.max
        return "too big: max " FormatSize(host.max)
    return ""
}

; Pack all pending files into one item. Archives from earlier attempts are left as they are
MakeZipItem(pending) {
    list := [], srcs := []
    for item in pending
        (item.srcs || item.packed ? list : srcs).Push(item)
    if srcs.Length {
        SplitPath(srcs[1].path, &full, , , &base)
        name := srcs.Length > 1 ? "upload_" FormatTime(, "yyyyMMdd_HHmmss") : srcs[1].dir ? full : base
        ; a folder of its own, so archives with the same name do not clash
        static n := 0
        dir := TempDir "\zip" (++n)
        DirCreate(dir)
        zip := NewItem(dir "\" name ".zip")
        zip.srcs := srcs
        for src in srcs
            SetState(src, "zipped", "in " zip.name)
        AddItem(zip)
        list.Push(zip)
    }
    return list
}

NextJob() {
    global Job := 0
    for item in Items
        if item.state = "queued" {
            if item.srcs && !FileExist(item.path)
                StartZip(item)
            else
                StartUpload(item)
            return
        }
    ShowSummary()
    FinishRun()
}

; Like the .bat did: a single link goes to the clipboard by itself
FinishRun() {
    links := UniqueLinks(RunItems)
    if links.Length = 1
        CopyText(links[1], "Done. Link copied")
    if RunItems.Length && !WinActive(Main)
        DllCall("FlashWindow", "ptr", Main.Hwnd, "int", 1)
}

StartZip(item) {
    global Job
    DirCreate(TempDir)
    list := TempDir "\list.txt", text := ""
    for src in item.srcs
        text .= src.path "`n"
    WriteFile(list, text)
    Job := {item: item, phase: "zip", log: "", out: "", cfg: list}
    SetState(item, "active", "zipping...")
    ; -spd: no wildcards, so [ ] and the like are taken literally
    Launch('"' SevenZip '" a -tzip -spd -scsUTF-8 -bd -y "' item.path '" "@' list '"')
}

StartUpload(item) {
    global Job
    DirCreate(TempDir)
    if !FileExist(item.path) {
        SetState(item, "error", "file not found")
        return SetTimer(NextJob, -1)
    }
    host := Hosts[item.host]
    base := TempDir "\job"
    Job := {item: item, phase: "upload", log: base ".log", out: base ".out", cfg: base ".cfg"}
    for f in [Job.log, Job.out]
        try FileDelete(f)
    ; Everything is passed in a config file: keys do not show up in the process list,
    ; and there are no command line quoting problems
    text := "progress-bar`nshow-error`nfail-with-body`ngloboff`nconnect-timeout = 20`n"
        . "speed-limit = 1`nspeed-time = 300`n"
        . Opt("stderr", StrReplace(Job.log, "\", "/")) "`n"
        . Opt("output", StrReplace(Job.out, "\", "/")) "`n"
    for line in host.request.Call(item.path, item.name, GetKey(host))
        text .= line "`n"
    WriteFile(Job.cfg, text)
    SetState(item, "active", "0%")
    Launch('"' Curl '" -q -K "' Job.cfg '"')
    StartHash(item)
}

Launch(cmd) {
    try Job.h := StartProcess(cmd)
    catch as e {
        SetState(Job.item, "error", e.Message)
        return SetTimer(NextJob, -1)
    }
    ShowSummary()
    SetTimer(Tick, 200)
}

Tick() {
    if !Job
        return SetTimer(Tick, 0)
    item := Job.item
    if DllCall("WaitForSingleObject", "ptr", Job.h, "uint", 0) = 258 {      ; WAIT_TIMEOUT: still running
        if Job.phase = "upload" && (pct := ReadProgress(Job.log)) != ""
            SetText(item, 3, pct >= 100 ? "waiting for link..." : pct "%")
        return
    }
    SetTimer(Tick, 0)
    DllCall("GetExitCodeProcess", "ptr", Job.h, "uint*", &code := 0)
    DllCall("CloseHandle", "ptr", Job.h)
    try FileDelete(Job.cfg)
    if Job.phase = "zip"
        ZipDone(item, code)
    else
        UploadDone(item, code)
    NextJob()
}

ZipDone(item, code) {
    ; code 1 is a warning: some files were locked and skipped, such an archive is not complete
    if code || !FileExist(item.path) {
        try FileDelete(item.path)
        return SetState(item, "error", code = 1 ? "7-Zip: some files are locked" : "7-Zip error " code)
    }
    item.size := FileGetSize(item.path)
    SetText(item, 2, FormatSize(item.size))
    if reason := Reject(item, Hosts[item.host])
        SetState(item, "skip", reason)
    else
        SetState(item, "queued", "queued: " Hosts[item.host].name)
}

UploadDone(item, code) {
    body := ReadFile(Job.out), log := ReadFile(Job.log)
    link := code ? "" : Hosts[item.host].parse.Call(body, item)
    if !link
        return SetState(item, "error", ErrorText(body, log, code))
    item.link := link
    SetText(item, 4, link)
    SetState(item, "done", "done: " Hosts[item.host].name)
    CheckMd5(item)
}

ErrorText(body, log, code) {
    text := JsonStr(body, "message")
    if !text && InStr(status := JsonStr(body, "status"), "error") = 1     ; gofile: error-limits etc.
        text := status
    if !text && !InStr(body, "<") && !InStr(body, "{")
        text := Trim(body, " `t`r`n")
    if !text && RegExMatch(log, "curl: \(\d+\) [^\r\n]+", &m)
        text := m[0]
    if !text
        text := code ? "curl error " code : "unexpected reply"
    return "error: " SubStr(RegExReplace(text, "\s+", " "), 1, 200)
}

StopAll() {
    global Job
    SetTimer(Tick, 0)
    SetTimer(NextJob, 0)
    for item in Items
        if item.state = "queued"
            SetState(item, "new", "")
    if Job {
        item := Job.item
        KillJob()
        if item.srcs && Job.phase = "zip"
            try FileDelete(item.path)       ; incomplete archive
        SetState(item, "error", "stopped")
        Job := 0
    }
    ShowSummary()
}

KillJob() {
    if !Job || !Job.HasOwnProp("h")
        return
    DllCall("TerminateProcess", "ptr", Job.h, "uint", 1)
    DllCall("WaitForSingleObject", "ptr", Job.h, "uint", 2000)
    DllCall("CloseHandle", "ptr", Job.h)
    try FileDelete(Job.cfg)
}

; ============== [MD5] ===================
; Calculated by small chunks in a timer, so neither the window nor the upload waits for it

StartHash(item) {
    if item.md5
        return
    item.md5 := "..."
    SetText(item, 5, "...")
    SetTimer(HashTick, 10)
}

HashTick() {
    global Hash
    static buf := Buffer(4 * 1024 * 1024)
    if !Hash {
        for item in Items
            if item.md5 = "..." {
                Hash := OpenHash(item)
                break
            }
        if !Hash
            return SetTimer(HashTick, 0)
        if !Hash.file
            return CloseHash("n/a")
    }
    if !RowOf(Hash.item)                    ; removed from the list
        return CloseHash("")
    if n := Hash.file.RawRead(buf)
        return DllCall("bcrypt\BCryptHashData", "ptr", Hash.h, "ptr", buf, "uint", n, "uint", 0)
    out := Buffer(16), hex := ""
    DllCall("bcrypt\BCryptFinishHash", "ptr", Hash.h, "ptr", out, "uint", 16, "uint", 0)
    loop 16
        hex .= Format("{:02x}", NumGet(out, A_Index - 1, "uchar"))
    CloseHash(hex)
}

OpenHash(item) {
    static alg := 0
    if !alg
        DllCall("bcrypt\BCryptOpenAlgorithmProvider", "ptr*", &alg, "str", "MD5", "ptr", 0, "uint", 0)
    DllCall("bcrypt\BCryptCreateHash", "ptr", alg, "ptr*", &h := 0, "ptr", 0, "uint", 0, "ptr", 0, "uint", 0, "uint", 0)
    file := 0
    try {
        file := FileOpen(item.path, "r")
        file.Pos := 0                       ; FileOpen skips a BOM, but it is a part of the file
    }
    return {item: item, h: h, file: file}
}

CloseHash(result) {
    global Hash
    if Hash.file
        Hash.file.Close()
    DllCall("bcrypt\BCryptDestroyHash", "ptr", Hash.h)
    item := Hash.item, Hash := 0
    item.md5 := result
    SetText(item, 5, result)
    CheckMd5(item)
}

; gofile returns MD5 of what it has received
CheckMd5(item) {
    if item.state = "done" && item.srvMd5 && StrLen(item.md5) = 32
        SetText(item, 3, item.srvMd5 = item.md5 ? "done: " Hosts[item.host].name ", MD5 ok" : "MD5 MISMATCH")
}

; ============== [ACTIONS] ===============

UniqueLinks(list) {
    seen := Map(), links := []
    for item in list
        if item.link && !seen.Has(item.link)
            seen[item.link] := 1, links.Push(item.link)
    return links
}

; Links of the selected rows, or all links if nothing is selected
CopyLinks() {
    sel := SelectedItems()
    links := UniqueLinks(sel.Length ? sel : Items)
    CopyText(JoinLines(links), links.Length = 1 ? "Link copied" : links.Length " links copied")
}

JoinLines(list) {
    text := ""
    for line in list
        text .= (A_Index > 1 ? "`r`n" : "") line
    return text
}

CopyText(text, message) {
    if !text {
        Info.Text := "Nothing to copy"
        return
    }
    A_Clipboard := text
    Info.Text := message
}

ToggleZip() {
    if !SevenZip
        return
    Cfg.zip := !Cfg.zip
    IniWrite(Cfg.zip ? 1 : 0, Ini, "settings", "zip")
    ShowSummary()
}

ToggleOneFolder() {
    Cfg.oneFolder := !Cfg.oneFolder
    IniWrite(Cfg.oneFolder ? 1 : 0, Ini, "settings", "gofile_one_folder")
    UpdateButtons()
}

; Every command works with all selected rows
ShowRowMenu(ctl, row, isRightClick, *) {
    HideTip()
    if isRightClick && (col := HeaderColumn()) >= 0
        return ShowHeaderMenu(col)
    sel := SelectedItems()
    if !row || !sel.Length
        return
    links := UniqueLinks(sel), sums := [], failed := [], removable := false
    for item in sel {
        if StrLen(item.md5) = 32
            sums.Push(item.md5 (sel.Length > 1 ? "  " item.name : ""))
        if item.state = "error" && item.host
            failed.Push(item)
        removable := removable || item.state != "active"
    }
    s := sel.Length > 1 ? "(s)" : ""
    m := Menu()
    add(name, fn, on) {
        m.Add(name, fn)
        if !on
            m.Disable(name)
    }
    add("Copy link" s "`tCtrl+C", (*) => CopyLinks(), links.Length)
    add("Open link" s, (*) => OpenLinks(links), links.Length)
    add("Copy MD5", (*) => CopyText(JoinLines(sums), "MD5 copied"), sums.Length)
    m.Add()
    add("Retry", (*) => Retry(failed), failed.Length)
    add("Remove`tDel", (*) => RemoveSelected(), removable)
    m.Default := "1&"       ; same as double click
    m.Show()
}

OpenLinks(links) {
    for link in links
        Run(link)
}

Retry(list) {
    for item in list
        Enqueue([item], item.host)
}

ClearList() {
    for item in Items.Clone()
        RemoveItem(item)
    ShowSummary()
}

EditKeys() {
    if !FileExist(Cfg.keys)
        FileAppend("[keys]`r`npixeldrain=`r`nimgbb=`r`n; optional`r`ngofile=`r`n; optional, userhash`r`ncatbox=`r`n", Cfg.keys)
    Run('notepad.exe "' Cfg.keys '"')
}

AddToSendTo() {
    lnk := A_AppData "\Microsoft\Windows\SendTo\Uploader.lnk"
    if A_IsCompiled
        FileCreateShortcut(A_ScriptFullPath, lnk, , , , "shell32.dll", , 131)
    else
        FileCreateShortcut(A_AhkPath, lnk, , '"' A_ScriptFullPath '"', , "shell32.dll", , 131)
}

CloseApp() {
    Main.Opt("+OwnDialogs")
    if Job && MsgBox("Upload is in progress. Stop it and exit?", "Uploader", "YesNo Icon!") != "Yes"
        return true
    ExitApp
}

Cleanup(*) {
    ; the callbacks must not be called while the script is being destroyed
    DllCall("comctl32\RemoveWindowSubclass", "ptr", LV.Hwnd, "ptr", HeaderProc, "uptr", 1)
    for msg, fn in Map(0x91, DrawMenuBar, 0x92, DrawMenuItem, 0x85, HideMenuLine, 0x86, HideMenuLine)
        OnMessage(msg, fn, 0)
    KillJob()
    if Hash && Hash.file
        Hash.file.Close()
    try DirDelete(TempDir, true)
}

; ============== [WINDOW] ================

; Whatever has nothing to work with is grayed out
UpdateButtons() {
    removable := false
    for item in Items
        removable := removable || item.state != "active"
    for i, host in Hosts {
        on := !NoKey(host) && Targets(i).Length > 0
        if HostBtns[i].Enabled = on
            continue
        if !on && HostBtns[i].Focused       ; a disabled button must not keep the focus
            LV.Focus()
        HostBtns[i].Enabled := on
    }
    EnableItem("Clear list", removable)
    EnableItem("Stop upload", Job != 0)
    if Cfg.oneFolder
        OptMenu.Check(OneLink)
    else
        OptMenu.Uncheck(OneLink)
    if Cfg.zip
        OptMenu.Check(ZipItem)
    else
        OptMenu.Uncheck(ZipItem)
}

EnableItem(name, on) => on ? FileMenu.Enable(name) : FileMenu.Disable(name)

; Can be sent to a host: new, or not uploaded at the previous attempt
IsPending(item) => item.state ~= "^(new|error|skip)$"

NoKey(host) => host.key = "need" && !GetKey(host)

; Own tracking instead of a tooltip control: a disabled button gets no mouse messages,
; and "API key missing" is needed exactly there
TrackTip(*) {
    global Tip
    found := TipUnderMouse()
    if found.key = Tip.key
        return
    Tip := found
    ToolTip()
    SetTimer(TrackTip, Tip.key != "" ? 100 : 0)     ; notices when the mouse leaves the window
    SetTimer(ShowTip, Tip.key != "" ? -400 : 0)
}

ShowTip() {
    if Tip.key != ""
        ToolTip(Tip.text)
}

HideTip() {
    SetTimer(ShowTip, 0)
    ToolTip()
}

; Limits for a host button, full text for a cell or the bottom line that does not fit ("...")
TipUnderMouse() {
    pt := Buffer(8)
    DllCall("GetCursorPos", "ptr", pt)
    xy := NumGet(pt, "int64")
    under := DllCall("WindowFromPoint", "int64", xy, "ptr")
    if under = LV.Hwnd {
        hit := Buffer(24, 0)                            ; LVHITTESTINFO
        NumPut("int64", xy, hit)
        DllCall("ScreenToClient", "ptr", LV.Hwnd, "ptr", hit)
        SendMessage(0x1039, 0, hit, LV)                 ; LVM_SUBITEMHITTEST
        row := NumGet(hit, 12, "int") + 1, col := NumGet(hit, 16, "int") + 1
        if row && col {
            text := LV.GetText(row, col)
            if TextWidth(text) + (col = 1 ? 8 : 12) * A_ScreenDPI // 96 > GetColWidth(col)      ; + cell padding
                return {key: row "|" col "|" text, text: text}
        }
        return {key: "", text: ""}
    }
    for i, btn in HostBtns
        if IsOver(btn, xy)
            return {key: "host" i, text: (NoKey(Hosts[i]) ? "API key missing`n" : "") Hosts[i].info}
    if IsOver(Info, xy, &width) && TextWidth(Info.Text) > width
        return {key: "info|" Info.Text, text: Info.Text}
    return {key: "", text: ""}
}

IsOver(ctl, xy, &width := 0) {
    rc := Buffer(16)
    DllCall("GetWindowRect", "ptr", ctl.Hwnd, "ptr", rc)
    width := NumGet(rc, 8, "int") - NumGet(rc, 0, "int")
    return DllCall("PtInRect", "ptr", rc, "int64", xy)
}

; In the font of the list, in pixels: LVM_GETSTRINGWIDTH
TextWidth(text) => SendMessage(0x1057, 0, StrPtr(text), LV)

OnActivate(wParam, lParam, msg, hwnd) {
    if hwnd = Main.Hwnd && (wParam & 0xFFFF)
        SetTimer(UpdateButtons, -50)
}

OnSize(g, minMax, w, h) {
    if minMax = -1
        return
    LV.GetPos(&x, &y)
    LV.Move(, , w - 2 * x, h - y - 38)
    for btn in HostBtns
        btn.Move(, h - 30)
    Info.GetPos(&ix)
    Info.Move(, h - 27, w - ix - 8)
    ; the file column follows the window width
    static last := 0
    rc := Buffer(16)
    DllCall("GetWindowRect", "ptr", LV.Hwnd, "ptr", rc)
    width := NumGet(rc, 8, "int") - NumGet(rc, 0, "int")
    if last && width != last
        SetColWidth(1, Max(50, GetColWidth(1) + width - last))
    last := width
}

; Column widths in real pixels: LVM_GETCOLUMNWIDTH, LVM_SETCOLUMNWIDTH
GetColWidth(col) => SendMessage(0x101D, col - 1, 0, LV)
SetColWidth(col, width) => SendMessage(0x101E, col - 1, width, LV)

; Column header under the mouse: 0 = to the right of the last column, -1 = not on the headers
HeaderColumn() {
    hit := Buffer(16, 0), rc := Buffer(16)
    DllCall("GetCursorPos", "ptr", hit)
    DllCall("GetWindowRect", "ptr", Header, "ptr", rc)
    if !DllCall("PtInRect", "ptr", rc, "int64", NumGet(hit, "int64"))
        return -1
    DllCall("ScreenToClient", "ptr", Header, "ptr", hit)
    return SendMessage(0x1206, 0, hit, Header) + 1      ; HDM_HITTEST
}

ShowHeaderMenu(col) {
    m := Menu()
    m.Add("Size column to fit", (*) => FitColumn(col))
    m.Add("Size all columns to fit", (*) => FitAllColumns())
    if !col || !Items.Length
        m.Disable("Size column to fit")
    if !Items.Length
        m.Disable("Size all columns to fit")
    m.Show()
}

; By the contents, but not narrower than the title
FitColumn(col) {
    SetColWidth(col, -1)                        ; LVSCW_AUTOSIZE
    title := LV.GetText(0, col)
    SetColWidth(col, Max(GetColWidth(col), TextWidth(title) + 16 * A_ScreenDPI // 96))
}

FitAllColumns() {
    loop LV.GetCount("Col")
        FitColumn(A_Index)
}

IsDark() {
    if Cfg.theme = "dark" || Cfg.theme = "light"
        return Cfg.theme = "dark"
    return !RegRead("HKCU\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme", 1)
}

ToggleTheme() {
    Cfg.theme := IsDark() ? "light" : "dark"
    IniWrite(Cfg.theme, Ini, "settings", "theme")
    ApplyTheme()
}

ApplyTheme() {
    global Dark := IsDark()
    back := Dark ? "202020" : "F0F0F0", text := Dark ? "E0E0E0" : "000000"
    ; undocumented uxtheme calls, dark popup menus: SetPreferredAppMode, FlushMenuThemes
    if ux := DllCall("GetModuleHandle", "str", "uxtheme", "ptr") {
        for ordinal in [135, 136]
            if fn := DllCall("GetProcAddress", "ptr", ux, "ptr", ordinal, "ptr")
                ordinal = 135 ? DllCall(fn, "int", Dark ? 2 : 3) : DllCall(fn)
    }
    DllCall("dwmapi\DwmSetWindowAttribute", "ptr", Main.Hwnd, "uint", 20, "int*", Dark, "uint", 4)
    Main.BackColor := back
    Info.SetFont("c" text)
    Info.Opt("Background" back)
    LV.Opt("Background" (Dark ? "2B2B2B" : "FFFFFF") " c" text)
    theme := Dark ? "DarkMode_Explorer" : "Explorer"
    for ctl in Main
        DllCall("uxtheme\SetWindowTheme", "ptr", ctl.Hwnd, "str", theme, "ptr", 0)
    Dark ? OptMenu.Check("Dark theme") : OptMenu.Uncheck("Dark theme")
    DllCall("DrawMenuBar", "ptr", Main.Hwnd)
    DllCall("uxtheme\SetWindowTheme", "ptr", Header, "str", Dark ? "DarkMode_ItemsView" : "ItemsView", "ptr", 0)
    DllCall("RedrawWindow", "ptr", Main.Hwnd, "ptr", 0, "ptr", 0, "uint", 0x485)
}

; WM_UAHDRAWMENU: background of the menu bar
DrawMenuBar(wParam, lParam, msg, hwnd) {
    if !Dark || hwnd != Main.Hwnd
        return
    FillBar(hwnd, NumGet(lParam, A_PtrSize, "ptr"), 0)
    return 0
}

; WM_UAHDRAWMENUITEM: DRAWITEMSTRUCT, then {hmenu, hdc, flags}, then the item position
DrawMenuItem(wParam, lParam, msg, hwnd) {
    if !Dark || hwnd != Main.Hwnd
        return
    x64 := A_PtrSize = 8
    state := NumGet(lParam, 16, "uint"), rc := lParam + (x64 ? 40 : 28), um := lParam + (x64 ? 64 : 48)
    hmenu := NumGet(um, "ptr"), hdc := NumGet(um, A_PtrSize, "ptr"), pos := NumGet(um, A_PtrSize * 3, "int")
    name := Buffer(128, 0)
    DllCall("GetMenuStringW", "ptr", hmenu, "uint", pos, "ptr", name, "int", 63, "uint", 0x400)
    FillColor(hdc, rc, state & 0x41 ? 0x404040 : 0x202020)      ; ODS_SELECTED | ODS_HOTLIGHT
    DllCall("SetBkMode", "ptr", hdc, "int", 1)
    DllCall("SetTextColor", "ptr", hdc, "uint", 0xE0E0E0)
    ; centered, single line; no underlines until Alt is pressed (ODS_NOACCEL -> DT_HIDEPREFIX)
    DllCall("DrawTextW", "ptr", hdc, "ptr", name, "int", -1, "ptr", rc, "uint", 0x25 | (state & 0x100 ? 0x100000 : 0))
    return 0
}

; Windows leaves a light line under the menu bar, paint over it
HideMenuLine(wParam, lParam, msg, hwnd) {
    if !Dark || hwnd != Main.Hwnd
        return
    res := DllCall("DefWindowProcW", "ptr", hwnd, "uint", msg, "ptr", wParam, "ptr", lParam, "ptr")
    hdc := DllCall("GetWindowDC", "ptr", hwnd, "ptr")
    FillBar(hwnd, hdc, 1)
    DllCall("ReleaseDC", "ptr", hwnd, "ptr", hdc)
    return res
}

; The menu bar itself, or the line right below it
FillBar(hwnd, hdc, line) {
    info := Buffer(A_PtrSize = 8 ? 48 : 32, 0), win := Buffer(16), rc := Buffer(16)
    NumPut("uint", info.Size, info)
    if !DllCall("GetMenuBarInfo", "ptr", hwnd, "int", -3, "int", 0, "ptr", info)
        return
    DllCall("GetWindowRect", "ptr", hwnd, "ptr", win)
    x := NumGet(win, 0, "int"), y := NumGet(win, 4, "int")
    top := NumGet(info, 8, "int") - y, bottom := NumGet(info, 16, "int") - y
    NumPut("int", NumGet(info, 4, "int") - x, "int", line ? bottom : top,
        "int", NumGet(info, 12, "int") - x, "int", line ? bottom + 1 : bottom, rc)
    FillColor(hdc, rc, 0x202020)
}

FillColor(hdc, rc, color) {
    brush := DllCall("CreateSolidBrush", "uint", color, "ptr")
    DllCall("FillRect", "ptr", hdc, "ptr", rc, "ptr", brush)
    DllCall("DeleteObject", "ptr", brush)
}

; Light header text in the dark theme
LvSubclass(hwnd, msg, wParam, lParam, id, data) {
    Critical
    if msg = 0x4E && NumGet(lParam, "ptr") = Header && NumGet(lParam, A_PtrSize * 2, "int") = -12 && IsDark() {
        stage := NumGet(lParam, A_PtrSize * 3, "uint")
        if stage = 1                        ; CDDS_PREPAINT -> CDRF_NOTIFYITEMDRAW
            return 0x20
        if stage = 0x10001 {                ; CDDS_ITEMPREPAINT
            DllCall("SetTextColor", "ptr", NumGet(lParam, A_PtrSize * 4, "ptr"), "uint", 0xE0E0E0)
            return 0
        }
    }
    return DllCall("comctl32\DefSubclassProc", "ptr", hwnd, "uint", msg, "ptr", wParam, "ptr", lParam, "ptr")
}

; ============== [INSTANCES] =============

ReadArgs() {
    files := [], i := 0
    while ++i <= A_Args.Length {
        if A_Args[i] = "/L" && i < A_Args.Length {
            try files.Push(StrSplit(FileRead(A_Args[++i], "UTF-8"), "`n", "`r")*)
        } else
            files.Push(A_Args[i])
    }
    ; full paths: the first instance has another working directory
    list := []
    for path in files
        if path != "" {
            VarSetStrCapacity(&full, 32767)
            DllCall("GetFullPathName", "str", path, "uint", 32767, "str", full, "ptr", 0)
            list.Push(full)
        }
    return list
}

SendFiles(hwnd, files) {
    text := ""
    for path in files
        text .= path "`n"
    data := Buffer(StrPut(text, "UTF-16"))
    StrPut(text, data, "UTF-16")
    cds := Buffer(A_PtrSize * 3, 0)
    NumPut("ptr", 0x55504C, cds)
    NumPut("uint", data.Size, cds, A_PtrSize)
    NumPut("ptr", data.Ptr, cds, A_PtrSize * 2)
    SendMessage(0x4A, 0, cds, , hwnd)
}

OnCopyData(wParam, lParam, msg, hwnd) {
    if hwnd != Main.Hwnd || NumGet(lParam, "ptr") != 0x55504C
        return
    text := StrGet(NumGet(lParam, A_PtrSize * 2, "ptr"), "UTF-16")
    SetTimer(() => AddFiles(StrSplit(text, "`n")), -1)      ; let the sender go
    return true
}

; ============== [UTILITIES] =============

; Hidden process, returns its handle
StartProcess(cmd) {
    si := Buffer(A_PtrSize = 8 ? 104 : 68, 0), pi := Buffer(A_PtrSize * 2 + 8, 0)
    NumPut("uint", si.Size, si)
    if !DllCall("CreateProcess", "ptr", 0, "str", cmd, "ptr", 0, "ptr", 0, "int", 0,
        "uint", 0x08000000, "ptr", 0, "ptr", 0, "ptr", si, "ptr", pi)       ; CREATE_NO_WINDOW
        throw OSError(, , cmd)
    DllCall("CloseHandle", "ptr", NumGet(pi, A_PtrSize, "ptr"))
    return NumGet(pi, "ptr")
}

; Last percentage from the end of the curl log
ReadProgress(path) {
    try {
        f := FileOpen(path, "r", "CP0")
        f.Pos := Max(0, f.Length - 300)
        text := f.Read()
        f.Close()
        if RegExMatch(text, "s).*[\s#](\d+)[.,]\d%", &m)
            return Integer(m[1])
    }
    return ""
}

WriteFile(path, text) {
    f := FileOpen(path, "w", "UTF-8-RAW")
    f.Write(text)
    f.Close()
}

ReadFile(path) {
    try return FileRead(path, "UTF-8")
    return ""
}

ExpandEnv(text) {
    VarSetStrCapacity(&out, 32767)
    DllCall("ExpandEnvironmentStrings", "str", text, "str", out, "uint", 32767)
    return out
}

UriEncode(text) {
    buf := Buffer(StrPut(text, "UTF-8")), out := ""
    StrPut(text, buf, "UTF-8")
    loop buf.Size - 1 {
        c := NumGet(buf, A_Index - 1, "uchar")
        out .= c < 128 && RegExMatch(Chr(c), "[\w.~-]") ? Chr(c) : Format("%{:02X}", c)
    }
    return out
}

FormatSize(size) {
    for unit in ["B", "KB", "MB", "GB"] {
        if size < 1024 || unit = "GB"
            return (unit = "B" || size >= 100 ? Round(size) : Round(size, 1)) " " unit
        size /= 1024
    }
}

Find7z() {
    for path in [A_ProgramFiles "\7-Zip\7z.exe", EnvGet("ProgramW6432") "\7-Zip\7z.exe", A_ScriptDir "\7z.exe"]
        if FileExist(path)
            return path
    loop parse EnvGet("PATH"), ";"
        if A_LoopField != "" && FileExist(path := RTrim(A_LoopField, "\") "\7z.exe")
            return path
    return ""
}
