/*
    Network connections grouped by .exe
    System            signed by Microsoft AND located in C:\Windows; other Microsoft programs are "Microsoft"
    Hide loopback     hides connections to this computer itself, but not listening on 127.0.0.1 / ::1
    Time wait         closed by the program, Windows holds the ports for a while; no owner (PID 0) any more
    Log changes       <script name>.log: "=" open at start, "+" opened, "-" closed; ignores View and the filter
    /export [folder\ | file]   csv with all connections without a window; exit code 0 - ok, 1 - error
    Keys              Space (hold) - pause, Del - end process or the whole group, Ctrl+C - copy, Esc - clear the filter
*/

#Requires AutoHotkey v2.0
#SingleInstance Off
#NoTrayIcon

REFRESH_MS := 2000
; "Name" is shown only in the ungrouped list, in groups it is in the header
COLS       := ["Name", "PID", "Protocol", "Local address", "Local port", "Remote address", "Remote port", "State", "Service"]
COL_W      := [130, 60, 60, 0, 75, 0, 90, 85, 0]  ; at 96 DPI; 0 = shares the free width
CLR_NEW    := 0xAAF0AA                             ; BGR
CLR_CLOSED := 0xAAAAFF
TIP_DELAY  := 500
ICON_W     := 20                                   ; added to the first column
TCP_STATES := ["Closed", "Listening", "Syn sent", "Syn received", "Established", "Fin wait 1"
             , "Fin wait 2", "Close wait", "Closing", "Last ack", "Time wait", "Delete TCB"]
F_STATE    := ["All states", "Established", "Listening", "Time wait", "Other"]

SplitPath(A_LineFile, , &iniDir, , &iniName)
INI := iniDir "\" iniName ".ini"
LOGFILE := iniDir "\" iniName ".log"

; all    - every endpoint of the last scan and those that disappeared since the scan before it
; rows   - rows shown in the ListView, same order and indexes
; groups - group key -> {id, sort, header} of groups present in the ListView
; defCollapsed, except - remembered state of groups: the default one and keys of groups that differ from it
; grouped - groups or a plain list sorted by column sortCol (index in COLS), sortDesc - descending
; reselect - ids of selected rows that are being re-created
; autoFit - columns follow the window width; off after "Size column to fit"
; filtering - the filter is not empty: matches are shown expanded, remembered states are not touched
; tcp, udp, ipv6 - which protocols are shown, state - index in F_STATE
V := {all: [], rows: [], groups: Map(), defCollapsed: true, except: Map(), filtering: false
    , nextId: 1, clientW: 0, colsReady: false, autoFit: true
    , grouped: true, sortCol: 1, sortDesc: false, reselect: Map(), state: 1
    , tcp: IniRead(INI, "Settings", "DisplayTCP", "1") = "1"
    , udp: IniRead(INI, "Settings", "DisplayUDP", "1") = "1"
    , ipv6: IniRead(INI, "Settings", "DisplayIPv6", "1") = "1"
    , tipId: ""                                        ; row or group under the mouse
    , paused: false, status: ""
    , log: IniRead(INI, "Settings", "Log", "0") = "1"
    , hideLoop: IniRead(INI, "Settings", "HideLoopback", "0") = "1"
    , hideWait: IniRead(INI, "Settings", "HideWaiting", "0") = "1"
    , hideMs: IniRead(INI, "Settings", "HideMicrosoft", "0") = "1"}

; ---------------------------------------------------------------- GUI
G := Gui("+Resize +MinSize600x300", "AppPorts")
G.SetFont("s9", "Segoe UI")
G.MarginX := 10, G.MarginY := 10

FilterEd := G.AddEdit("xm ym w840")
SendMessage(0x1501, 1, StrPtr("Filter"), FilterEd)     ; EM_SETCUEBANNER

; LV0x10000 = LVS_EX_DOUBLEBUFFER
LV := G.AddListView("xm y+10 w840 r28 NoSort LV0x10000")
SB := G.AddStatusBar()

IL := IL_Create(32, 16, false)
IL_Add(IL, "shell32.dll", 3)                           ; generic exe icon for files without their own
LV.SetImageList(IL, 1)
BuildColumns()

FilterEd.OnEvent("Change", (*) => SetTimer(UpdateList, -250))  ; after typing pauses
LV.OnEvent("ColClick", OnColClick)
LV.OnNotify(-12, OnLvCustomDraw)                       ; NM_CUSTOMDRAW
OnMessage(0x200, OnMouseMove)                          ; WM_MOUSEMOVE
LV.OnEvent("ContextMenu", OnLvMenu)
G.OnEvent("Size", OnSize)
G.OnEvent("Close", (*) => ExitApp())

FileMenu := Menu()
FileMenu.Add("E&xport...", ExportRows)
FileMenu.Add("&Log changes", ToggleLog)
if V.log
    FileMenu.Check("&Log changes")
FileMenu.Add()
FileMenu.Add("&Exit", (*) => ExitApp())

StateMenu := RadioMenu(F_STATE, "state")
ViewMenu := Menu()
ViewMenu.Add("&Hide Microsoft", ToggleHideMs)
ViewMenu.Add("Hide &waiting connections", ToggleHideWait)
ViewMenu.Add("Hide &loopback", ToggleHideLoop)
ViewMenu.Add()
ViewMenu.Add("Display &TCP", (*) => ToggleProto("tcp", "TCP"))
ViewMenu.Add("Display &UDP", (*) => ToggleProto("udp", "UDP"))
ViewMenu.Add("Display IPv&6", (*) => ToggleProto("ipv6", "IPv6"))
ViewMenu.Add("&State", StateMenu)
ViewMenu.Add()
ViewMenu.Add("Show &grouped", (*) => SetGrouped(!V.grouped))
ViewMenu.Check("Show &grouped")
ViewMenu.Add("&Expand all groups", (*) => SetAllGroups(false))
ViewMenu.Add("&Collapse all groups", (*) => SetAllGroups(true))
if V.hideMs
    ViewMenu.Check("&Hide Microsoft")
if V.hideWait
    ViewMenu.Check("Hide &waiting connections")
for prop, item in Map("tcp", "Display &TCP", "udp", "Display &UDP", "ipv6", "Display IPv&6")
    if V.%prop%
        ViewMenu.Check(item)
if V.hideLoop
    ViewMenu.Check("Hide &loopback")
MB := MenuBar()
MB.Add("&File", FileMenu)
MB.Add("&View", ViewMenu)
G.MenuBar := MB

HotIf((*) => IsFocused(FilterEd))
Hotkey("Esc", (*) => (FilterEd.Value := "", UpdateList()))
HotIf((*) => IsFocused(LV))
Hotkey("^c", (*) => CopySelected())
Hotkey("Del", (*) => EndFocused())
Hotkey("Space", (*) => PauseWhileHeld())
HotIf()

; Before the window is shown: nothing may wait for the user here
if A_Args.Length && A_Args[1] = "/export" {
    OnError((*) => ExitApp(1))
    ExitApp(ExportAll(A_Args.Length > 1 ? A_Args[2] : A_ScriptDir "\") ? 0 : 1)
}

G.Show("w960 h640")
LV.Focus()
SB.SetText("  Scanning...")                            ; the first scan also checks signatures
Refresh()
SetTimer(Refresh, REFRESH_MS)
OnExit((*) => V.log ? WriteLog("# stopped") : 0)


; ---------------------------------------------------------------- Scan

Refresh() {
    if V.paused
        return
    static owners := Map()                             ; endpoint -> {pid, path, exited} of the previous scan
    static rows   := ""                                ; id -> row of the previous scan
    static paths  := Map()                             ; pid -> exe path of the previous scan
    prevCritical := Critical("On")                     ; must not be interrupted by itself or by the filter
    services := ServicesByPid()
    list := [], newOwners := Map(), newPaths := Map(), seen := Map()
    running := Map()                                   ; pid -> is the owner of a closed connection still there

    for e in ReadEndpoints() {
        tuple := e.proto "|" e.lAddr "|" e.lPort "|" e.rAddr "|" e.rPort
        if e.pid {
            if !newPaths.Has(e.pid)
                newPaths[e.pid] := paths.Has(e.pid) ? paths[e.pid] : ProcessPath(e.pid)
            e.path := newPaths[e.pid]
            newOwners[tuple] := {pid: e.pid, path: e.path, exited: false}
        } else if owners.Has(tuple) {                  ; already closed, but the owner is known
            newOwners[tuple] := own := owners[tuple]
            if !own.exited {
                if !running.Has(own.pid)
                    running[own.pid] := ProcessPath(own.pid) = own.path && ProcessExist(own.pid)
                own.exited := !running[own.pid]        ; stays so, even if the PID is reused later
            }
            if own.exited
                e.was := own, e.path := ""
            else
                e.pid := own.pid, e.path := own.path
        } else
            e.path := ""
        e.service := services.Has(e.pid) ? services[e.pid].names : ""
        if e.HasOwnProp("was")
            e.service := "was " AppInfo(e.was.pid, e.was.path).name
        e.app := AppInfo(e.pid, e.path)

        ; identity of the row; several sockets of a process on one UDP endpoint are shown as one row
        e.id := e.app.key "|" e.pid "|" tuple
        if seen.Has(e.id)
            continue
        seen[e.id] := e
        e.mark := rows is Map && !rows.Has(e.id) && !e.HasOwnProp("was") ? "new" : ""
        list.Push(e)
    }
    if rows is Map
        for id, old in rows
            if !seen.Has(id)
                old := old.Clone(), old.mark := "closed", list.Push(old)
    if V.log
        LogChanges(rows, list)
    rows := seen
    owners := newOwners, paths := newPaths
    V.all := list
    UpdateList()
    Critical(prevCritical)
}

; All TCP / UDP endpoints: {proto, lAddr, lPort, rAddr, rPort, state, pid}
ReadEndpoints() {
    list := []
    ; TCP_TABLE_OWNER_PID_ALL = 5, UDP_TABLE_OWNER_PID = 1; AF_INET = 2, AF_INET6 = 23
    p := ReadTable("GetExtendedTcpTable", 2, 5, &buf, &count)
    loop count {                                       ; MIB_TCPROW_OWNER_PID
        o := p + (A_Index - 1) * 24
        AddTcp("TCP", NumGet(o, 0, "UInt"), Ip4(o + 4), Port(o + 8), Ip4(o + 12), Port(o + 16), NumGet(o, 20, "UInt"))
    }
    p := ReadTable("GetExtendedTcpTable", 23, 5, &buf, &count)
    loop count {                                       ; MIB_TCP6ROW_OWNER_PID
        o := p + (A_Index - 1) * 56
        AddTcp("TCP6", NumGet(o, 48, "UInt"), Ip6(o), Port(o + 20), Ip6(o + 24), Port(o + 44), NumGet(o, 52, "UInt"))
    }
    p := ReadTable("GetExtendedUdpTable", 2, 1, &buf, &count)
    loop count {                                       ; MIB_UDPROW_OWNER_PID
        o := p + (A_Index - 1) * 12
        AddUdp("UDP", Ip4(o), Port(o + 4), NumGet(o, 8, "UInt"))
    }
    p := ReadTable("GetExtendedUdpTable", 23, 1, &buf, &count)
    loop count {                                       ; MIB_UDP6ROW_OWNER_PID
        o := p + (A_Index - 1) * 28
        AddUdp("UDP6", Ip6(o), Port(o + 20), NumGet(o, 24, "UInt"))
    }
    return list

    AddTcp(proto, state, lAddr, lPort, rAddr, rPort, pid) {
        if state = 2                                   ; a listening socket has no remote side
            rAddr := "", rPort := ""
        list.Push({proto: proto, lAddr: lAddr, lPort: lPort, rAddr: rAddr, rPort: rPort, pid: pid
            , state: TCP_STATES.Has(state) ? TCP_STATES[state] : "State " state})
    }
    AddUdp(proto, lAddr, lPort, pid) =>
        list.Push({proto: proto, lAddr: lAddr, lPort: lPort, rAddr: "", rPort: "", pid: pid, state: ""})
}

; Reads a table into buf; returns the address of the first row, 0 rows on failure
ReadTable(func, family, class, &buf, &count) {
    size := 32768, count := 0
    loop 5 {                                           ; the table may grow between two calls
        buf := Buffer(size)
        err := DllCall("iphlpapi\" func, "Ptr", buf, "UInt*", &size, "Int", false
            , "UInt", family, "Int", class, "UInt", 0, "UInt")
        if err != 122                                  ; ERROR_INSUFFICIENT_BUFFER
            break
        size += 4096
    }
    if err = 0
        count := NumGet(buf, 0, "UInt")
    return buf.Ptr + 4
}

Port(p) => NumGet(p, 0, "UChar") << 8 | NumGet(p, 1, "UChar")      ; network byte order

Ip4(p) => NumGet(p, 0, "UChar") "." NumGet(p, 1, "UChar") "." NumGet(p, 2, "UChar") "." NumGet(p, 3, "UChar")

; The scope id follows the 16 address bytes in all tables
Ip6(p) {
    buf := Buffer(128, 0)
    DllCall("ntdll\RtlIpv6AddressToStringW", "Ptr", p, "Ptr", buf, "Ptr")
    scope := NumGet(p, 16, "UInt")
    return StrGet(buf) (scope ? "%" scope : "")
}

; pid -> {names: "Dnscache, NlaSvc", details: lines "name (display name)"} for all running services
ServicesByPid() {
    static size := A_PtrSize = 8 ? 56 : 44             ; ENUM_SERVICE_STATUS_PROCESSW
    static oPid := A_PtrSize = 8 ? 44 : 36
    res := Map()
    scm := DllCall("advapi32\OpenSCManagerW", "Ptr", 0, "Ptr", 0, "UInt", 0x5, "Ptr")  ; CONNECT | ENUMERATE_SERVICE
    if !scm
        return res
    buf := Buffer(262144), resume := 0                 ; 256 KB is the maximum for one call
    loop {
        need := 0, count := 0
        ok := DllCall("advapi32\EnumServicesStatusExW", "Ptr", scm, "Int", 0, "UInt", 0x30, "UInt", 1  ; WIN32, ACTIVE
            , "Ptr", buf, "UInt", buf.Size, "UInt*", &need, "UInt*", &count, "UInt*", &resume, "Ptr", 0)
        more := !ok && A_LastError = 234               ; ERROR_MORE_DATA
        if !ok && !more
            break
        loop count {
            o := (A_Index - 1) * size
            pid := NumGet(buf, o + oPid, "UInt")
            name := StrGet(NumGet(buf, o, "Ptr"))
            if !pid
                continue
            line := "`n    " name " (" StrGet(NumGet(buf, o + A_PtrSize, "Ptr")) ")"
            if res.Has(pid)
                res[pid].names .= ", " name, res[pid].details .= line
            else
                res[pid] := {names: name, details: line}
        }
    } until !more || !count
    DllCall("advapi32\CloseServiceHandle", "Ptr", scm)
    return res
}

; ---------------------------------------------------------------- Processes

; Full exe path, "" if unknown (System, protected pseudo processes)
ProcessPath(pid) {
    if pid = 4
        return ""
    if h := DllCall("OpenProcess", "UInt", 0x1000, "Int", false, "UInt", pid, "Ptr") {  ; QUERY_LIMITED_INFORMATION
        buf := Buffer(65536), len := 32768
        ok := DllCall("QueryFullProcessImageNameW", "Ptr", h, "UInt", 0, "Ptr", buf, "UInt*", &len)
        DllCall("CloseHandle", "Ptr", h)
        if ok
            return StrGet(buf)
    }
    ; Without admin rights services cannot be opened, but SystemProcessIdInformation (88)
    ; needs no handle at all: {HANDLE pid; UNICODE_STRING imageName}
    buf := Buffer(65534, 0), info := Buffer(A_PtrSize * 3, 0)
    NumPut("Ptr", pid, info, 0)
    NumPut("UShort", 65532, info, A_PtrSize + 2)       ; MaximumLength
    NumPut("Ptr", buf.Ptr, info, A_PtrSize * 2)
    if DllCall("ntdll\NtQuerySystemInformation", "Int", 88, "Ptr", info, "UInt", info.Size, "Ptr", 0, "Int") != 0
        return ""
    return NtPathToDos(StrGet(buf, NumGet(info, A_PtrSize, "UShort") // 2))
}

; "\Device\HarddiskVolume3\Windows\x.exe" -> "C:\Windows\x.exe"
NtPathToDos(p) {
    if InStr(p, "\SystemRoot\") = 1
        return A_WinDir SubStr(p, 12)
    if InStr(p, "\Device\Mup\") = 1
        return "\" SubStr(p, 12)
    loop parse DriveGetList() {
        buf := Buffer(2048, 0)
        if DllCall("QueryDosDeviceW", "Str", A_LoopField ":", "Ptr", buf, "UInt", 1024, "UInt") {
            dev := StrGet(buf) "\"
            if InStr(p, dev) = 1
                return A_LoopField ":\" SubStr(p, StrLen(dev) + 1)
        }
    }
    return p
}

; Group data of an exe (cached): {key, name, label, head, tail, desc, ver, company, signer, isMs, isSys, sort, icon, path}
; name - file name, label - description and version, head / tail - parts of the header before / after the counter,
; isSys - part of Windows, "End process" is disabled
AppInfo(pid, path) {
    static cache := Map()
    key := path != "" ? StrLower(path) : pid = 0 ? "*waiting" : pid = 4 ? "*system" : "*pid" pid
    if cache.Has(key)
        return cache[key]
    icon := 1, fileName := desc := ver := company := signer := ""
    if path != "" {
        name := desc := VersionString(path, "FileDescription")
        company := VersionString(path, "CompanyName", true)
        cert := FileSigner(path), signer := cert.name
        if name = ""
            SplitPath(path, &name)
        ver := FileVersion(path)
        SplitPath(path, &fileName, &dir)
        label := name (ver != "" ? " v" ver : "")
        if n := AddIcon(IL, path)
            icon := n
    } else
        label := pid = 0 ? "Waiting connections" : pid = 4 ? "System" : "Unknown process, PID " pid
    label := RegExReplace(label, "\s*[\r\n\t]+\s*", " ")
    if fileName = ""
        fileName := label
    isMs := path != "" ? IsMicrosoft(cert) : pid = 4
    ; the company name is enough here: if a signature cannot be checked, the process must not be offered for ending
    isSys := pid = 4 || InStr(path, A_WinDir "\") = 1 && (isMs || InStr(company, "Microsoft"))
    head := fileName, tail := path != "" ? "  -  " dir : ""
    if isMs && path != "" {
        inWindows := InStr(path, A_WinDir "\") = 1
        head := (inWindows ? "System  " : "Microsoft  ") fileName
        if dir = A_WinDir "\System32"
            tail := ""
    }
    if path != "" && signer = ""
        tail .= "  -  ***UNSIGNED***"
    ; order: applications, Microsoft, waiting connections
    return cache[key] := {key: key, name: fileName, label: label, head: head, tail: tail
        , desc: desc, ver: ver, company: company, signer: signer, isMs: isMs, isSys: isSys, icon: icon, path: path
        , sort: (key = "*waiting" ? 3 : isMs ? 2 : 1) head tail}
}

; ---------------------------------------------------------------- Digital signature

; Valid signature of Microsoft itself. "Microsoft Windows Hardware Compatibility Publisher" and
; "... Third Party ..." certificates also belong to Microsoft, but sign files of other vendors
IsMicrosoft(signer) => signer.org = "Microsoft Corporation"
    && !(signer.name ~= "i)Hardware Compatibility|Third Party|Marketplace")

; {name, org} from the certificate of a valid signature, empty strings if there is none.
; Many Windows files have no signature inside: their hashes are listed in signed catalogs (.cat)
FileSigner(path) {
    static P := A_PtrSize
    file := Buffer(4 * P, 0)                           ; WINTRUST_FILE_INFO
    NumPut("UInt", file.Size, file, 0), NumPut("Ptr", StrPtr(path), file, P)
    signer := VerifyTrust(1, file)                     ; WTD_CHOICE_FILE
    if signer.org != ""
        return signer

    ; GENERIC_READ, share read + delete, OPEN_EXISTING
    hFile := DllCall("CreateFileW", "Str", path, "UInt", 0x80000000, "UInt", 5, "Ptr", 0, "UInt", 3, "UInt", 0, "Ptr", 0, "Ptr")
    if hFile = -1
        return signer
    for alg in ["SHA256", "SHA1"] {
        admin := 0
        if !DllCall("wintrust\CryptCATAdminAcquireContext2", "Ptr*", &admin, "Ptr", 0, "Str", alg, "Ptr", 0, "UInt", 0)
            continue
        hash := Buffer(64, 0), len := hash.Size, cat := 0
        if DllCall("wintrust\CryptCATAdminCalcHashFromFileHandle2", "Ptr", admin, "Ptr", hFile, "UInt*", &len, "Ptr", hash, "UInt", 0)
            cat := DllCall("wintrust\CryptCATAdminEnumCatalogFromHash", "Ptr", admin, "Ptr", hash, "UInt", len, "UInt", 0, "Ptr", 0, "Ptr")
        if cat {
            info := Buffer(524, 0), NumPut("UInt", info.Size, info)      ; CATALOG_INFO
            if DllCall("wintrust\CryptCATCatalogInfoFromContext", "Ptr", cat, "Ptr", info, "UInt", 0) {
                tag := ""                              ; the member tag is the hash as text
                loop len
                    tag .= Format("{:02X}", NumGet(hash, A_Index - 1, "UChar"))
                member := Buffer(8 + 8 * P, 0)         ; WINTRUST_CATALOG_INFO
                NumPut("UInt", member.Size, member, 0)
                NumPut("Ptr", info.Ptr + 4, "Ptr", StrPtr(tag), "Ptr", StrPtr(path), "Ptr", hFile, "Ptr", hash.Ptr, member, 8)
                NumPut("UInt", len, member, 8 + 5 * P)
                NumPut("Ptr", admin, member, 8 + 7 * P)
                signer := VerifyTrust(2, member)       ; WTD_CHOICE_CATALOG
            }
            DllCall("wintrust\CryptCATAdminReleaseCatalogContext", "Ptr", admin, "Ptr", cat, "UInt", 0)
        }
        DllCall("wintrust\CryptCATAdminReleaseContext", "Ptr", admin, "UInt", 0)
        if signer.org != ""
            break
    }
    DllCall("CloseHandle", "Ptr", hFile)
    return signer
}

; WinVerifyTrust without UI, revocation checks and network access; subject is a file or catalog info
VerifyTrust(choice, subject) {
    static x64 := A_PtrSize = 8
    signer := {name: "", org: ""}
    action := Buffer(16)                               ; WINTRUST_ACTION_GENERIC_VERIFY_V2
    DllCall("ole32\CLSIDFromString", "Str", "{00AAC56B-CD44-11D0-8CC2-00C04FC295EE}", "Ptr", action)
    data := Buffer(x64 ? 88 : 52, 0)                   ; WINTRUST_DATA
    NumPut("UInt", data.Size, data, 0)
    NumPut("UInt", 2, "UInt", 0, "UInt", choice, data, x64 ? 24 : 12)    ; WTD_UI_NONE, WTD_REVOKE_NONE
    NumPut("Ptr", subject.Ptr, data, x64 ? 40 : 24)
    NumPut("UInt", 1, data, x64 ? 48 : 28)             ; WTD_STATEACTION_VERIFY
    NumPut("UInt", 0x1000, data, x64 ? 72 : 40)        ; WTD_CACHE_ONLY_URL_RETRIEVAL
    err := DllCall("wintrust\WinVerifyTrust", "Ptr", -1, "Ptr", action, "Ptr", data, "Int")
    if err = 0
    && (prov := DllCall("wintrust\WTHelperProvDataFromStateData", "Ptr", NumGet(data, x64 ? 56 : 32, "Ptr"), "Ptr"))
    && (sgnr := DllCall("wintrust\WTHelperGetProvSignerFromChain", "Ptr", prov, "UInt", 0, "Int", false, "UInt", 0, "Ptr"))
    && (cert := DllCall("wintrust\WTHelperGetProvCertFromChain", "Ptr", sgnr, "UInt", 0, "Ptr")) {
        ctx := NumGet(cert, A_PtrSize, "Ptr")          ; CRYPT_PROVIDER_CERT.pCert
        signer.name := CertAttr(ctx, "2.5.4.3"), signer.org := CertAttr(ctx, "2.5.4.10")
    }
    NumPut("UInt", 2, data, x64 ? 48 : 28)             ; WTD_STATEACTION_CLOSE
    DllCall("wintrust\WinVerifyTrust", "Ptr", -1, "Ptr", action, "Ptr", data, "Int")
    return signer
}

; Subject attribute of a certificate: 2.5.4.3 - common name, 2.5.4.10 - organization
CertAttr(ctx, oid) {
    buf := Buffer(1024, 0)                             ; CERT_NAME_ATTR_TYPE = 3
    DllCall("crypt32\CertGetNameStringW", "Ptr", ctx, "UInt", 3, "UInt", 0, "AStr", oid, "Ptr", buf, "UInt", 512)
    return StrGet(buf)
}

; ---------------------------------------------------------------- Version info / icon

; Version text of the exe without trailing zeros: "153.9.0" -> "153.9".
; Language-neutral: the .mui file of a translation may have an older version than the exe itself
FileVersion(path) {
    if RegExMatch(VersionString(path, "FileVersion", true), "^\d+(\.\d+)+(?=\s|$)", &m)
        ver := m[0]
    else {
        try ver := FileGetVersion(path)
        catch
            return ""
    }
    return ver ~= "^[0.]*$" ? "" : RegExReplace(ver, "(\.0)+$")
}

; A string from the exe version resource (own languages first, then common fallbacks)
; neutral = true: from the exe itself, not from its .mui file
VersionString(path, field, neutral := false) {
    flags := neutral ? 0x02 : 0x01                     ; FILE_VER_GET_NEUTRAL : FILE_VER_GET_LOCALISED
    size := DllCall("version\GetFileVersionInfoSizeExW", "UInt", flags, "Str", path, "Ptr", 0, "UInt")
    if !size
        return ""
    buf := Buffer(size)
    if !DllCall("version\GetFileVersionInfoExW", "UInt", flags, "Str", path, "UInt", 0, "UInt", size, "Ptr", buf)
        return ""
    langs := [], p := 0, len := 0
    if DllCall("version\VerQueryValueW", "Ptr", buf, "Str", "\VarFileInfo\Translation", "Ptr*", &p, "UInt*", &len)
        loop len // 4
            langs.Push(Format("{:04x}{:04x}", NumGet(p, (A_Index - 1) * 4, "UShort"), NumGet(p, (A_Index - 1) * 4 + 2, "UShort")))
    langs.Push("040904b0", "040904e4", "041904b0")
    for lang in langs
        if DllCall("version\VerQueryValueW", "Ptr", buf, "Str", "\StringFileInfo\" lang "\" field, "Ptr*", &p, "UInt*", &len) && len
            return Trim(StrGet(p, "UTF-16"))
    return ""
}

; Small icon of the exe; returns its 1-based number in the image list, 0 on failure.
; Icons of many Windows programs are not in the exe, but in C:\Windows\SystemResources\<exe>.mun;
; the last resort is what Explorer shows (a generic icon if the exe has none)
AddIcon(il, file) {
    SplitPath(file, &name)
    h := 0
    for src in [file, A_WinDir "\SystemResources\" name ".mun"] {
        if A_Index = 2 && (InStr(file, A_WinDir "\") != 1 || !FileExist(src))
            continue
        DllCall("shell32\ExtractIconExW", "Str", src, "Int", 0, "Ptr", 0, "Ptr*", &h, "UInt", 1, "UInt")
        if h
            break
    }
    if !h {
        info := Buffer(A_PtrSize + 688, 0)             ; SHFILEINFOW; SHGFI_ICON | SHGFI_SMALLICON
        if DllCall("shell32\SHGetFileInfoW", "Str", file, "UInt", 0, "Ptr", info, "UInt", info.Size, "UInt", 0x101, "Ptr")
            h := NumGet(info, 0, "Ptr")
    }
    if !h
        return 0
    n := DllCall("comctl32\ImageList_ReplaceIcon", "Ptr", il, "Int", -1, "Ptr", h, "Int") + 1
    DllCall("DestroyIcon", "Ptr", h)
    return n
}

; ---------------------------------------------------------------- List

; Brings the ListView in line with V.all and the filters, touching only what differs
UpdateList() {
    flt := Trim(FilterEd.Value), filtering := flt != ""
    prevCritical := Critical("On")
    hidden := 0, text := "", want := [], counts := Map(), apps := Map()
    total := closed := 0
    for i, r in V.all {
        if r.mark != "closed"                          ; closed rows are shown, but not counted
            total++
        if V.hideWait && r.state = "Time wait" || V.hideLoop && IsLoopback(r.rAddr)
            continue
        if V.hideMs && r.app.isMs {
            hidden += r.mark != "closed"
            continue
        }
        if !ProtoShown(r.proto) || !StateMatches(r.state, V.state)
            continue
        if flt != "" && !InStr(RowText(r, " ") " " r.app.head " " r.app.label " " r.path, flt)
            continue
        r.sort := SortKey(r)
        text .= r.sort "`t" i "`n"
        counts[r.app.key] := (counts.Has(r.app.key) ? counts[r.app.key] : 0) + (r.mark != "closed")
        closed += r.mark = "closed"
        apps[r.app.key] := r.app
    }
    wantIds := Map()
    if text != ""
        loop parse Sort(RTrim(text, "`n"), !V.grouped && V.sortDesc ? "R" : ""), "`n" {
            r := V.all[Integer(SubStr(A_LoopField, InStr(A_LoopField, "`t", , -1) + 1))]
            want.Push(r), wantIds[r.id] := r.sort
        }

    appCount := apps.Count

    LV.Opt("-Redraw")
    ; 1) rows that are gone or have to move (sorted by a value that changed)
    i := V.rows.Length
    while i {
        old := V.rows[i]
        if !wantIds.Has(old.id) || wantIds[old.id] != old.sort {
            if wantIds.Has(old.id)
                RememberSelected(i)
            LV.Delete(i), V.rows.RemoveAt(i)
        }
        i--
    }
    ; 2) groups
    if filtering && !V.filtering                       ; the filter was empty: remember the states
        for key, g in V.groups
            SaveGroupState(key)
    gone := []
    for key, g in V.groups
        if !counts.Has(key)
            gone.Push(key)
    for key in gone {
        id := V.groups[key].id
        if !filtering && !V.filtering
            SaveGroupState(key)
        SendMessage(0x1096, id, 0, LV)                 ; LVM_REMOVEGROUP
        V.groups.Delete(key)
    }
    if filtering != V.filtering                        ; expand the matches / restore the states
        for key, g in V.groups
            LV_SetGroupCollapsed(LV, g.id, !filtering && IsCollapsed(key))
    V.filtering := filtering
    for key, app in V.grouped ? apps : Map() {
        header := app.head "  (" counts[key] ")" app.tail
        if V.groups.Has(key) {
            g := V.groups[key]
            if g.header != header
                g.header := header, LV_SetGroupHeader(LV, g.id, header)
            continue
        }
        pos := 0
        for k, g in V.groups
            if StrCompare(g.sort, app.sort) < 0
                pos++
        V.groups[key] := {id: V.nextId++, sort: app.sort, header: header}
        LV_InsertGroup(LV, pos, V.groups[key].id, header, !filtering && IsCollapsed(key))
    }
    ; 3) both lists have the same order, so the remaining rows are met one by one
    for i, r in want {
        if i <= V.rows.Length && V.rows[i].id = r.id {
            old := V.rows[i]
            if old.state != r.state
                LV.Modify(i, "Col" ColIndex("State"), r.state)
            if old.service != r.service
                LV.Modify(i, "Col" ColIndex("Service"), r.service)
            V.rows[i] := r
        } else {
            cells := RowCells(r)
            if V.grouped
                cells.RemoveAt(1)
            LV.Insert(i, "Icon" r.app.icon (V.reselect.Has(r.id) ? V.reselect[r.id] : ""), cells*)
            if V.grouped
                LV_SetItemGroup(LV, i, V.groups[r.app.key].id)
            V.rows.InsertAt(i, r)
        }
    }
    V.reselect := Map()
    LV.Opt("+Redraw")
    FitCols()

    shown := V.rows.Length - closed
    shown := shown = total ? total : shown " of " total
    V.status := "  " shown " connections   |   " appCount " applications"
        . (V.hideMs ? "   |   " hidden " Microsoft hidden" : "")
        . (V.hideWait ? "   |   waiting hidden" : "")
        . (V.hideLoop ? "   |   loopback hidden" : "")
        . (V.state > 1 ? "   |   State: " F_STATE[V.state] : "")
        . (V.log ? "   |   log" : "")
    ShowStatus()
    Critical(prevCritical)
}

; Text that puts rows in order: by group, or by the chosen column and then by application
SortKey(r) {
    if V.grouped
        key := r.app.sort
    else {
        val := RowCells(r)[V.sortCol]
        if val is Integer
            val := Format("{:010}", val)
        else if InStr(COLS[V.sortCol], "address")
            val := AddressKey(val)
        key := val "`t" r.app.name
    }
    return key "`t" r.proto "`t" Format("{:05}", r.lPort) "`t" r.id
}

; IPv4 in numeric order, IPv6 after it
AddressKey(addr) {
    if addr = "" || InStr(addr, ":")
        return addr = "" ? "" : "6" addr
    key := "4"
    loop parse addr, "."
        key .= Format("{:03}", A_LoopField)
    return key
}

ColIndex(name) {
    for i, col in COLS
        if col = name
            return i - (V.grouped ? 1 : 0)
}

RememberSelected(row) {
    if LV.GetNext(row - 1) = row
        V.reselect[V.rows[row].id] := " Select" (LV.GetNext(0, "F") = row ? " Focus" : "")
}

; Forgets the rows, UpdateList() will add them again in the new order
ClearRows() {
    row := 0
    while row := LV.GetNext(row)
        RememberSelected(row)
    LV.Delete()
    V.rows := []
}

; Switches between groups and the plain list
SetGrouped(on) {
    if on = V.grouped
        return
    prevCritical := Critical("On")
    ClearRows()
    if !on && !V.filtering
        for key, g in V.groups
            SaveGroupState(key)
    SendMessage(0x10A0, 0, 0, LV)                      ; LVM_REMOVEALLGROUPS
    V.groups := Map()
    V.grouped := on
    if on
        V.sortCol := 1, V.sortDesc := false
    BuildColumns()
    ViewMenu.%on ? "Check" : "Uncheck"%("Show &grouped")
    ViewMenu.%on ? "Enable" : "Disable"%("&Expand all groups")
    ViewMenu.%on ? "Enable" : "Disable"%("&Collapse all groups")
    UpdateList()
    Critical(prevCritical)
}

; First click - ascending, next click on the same column - the other direction
OnColClick(lv, col) {
    if V.grouped {
        V.sortCol := col + 1, V.sortDesc := false
        SetGrouped(false)
        return
    }
    V.sortDesc := col = V.sortCol && !V.sortDesc
    V.sortCol := col
    prevCritical := Critical("On")
    ClearRows()
    ShowSortArrow()
    UpdateList()
    Critical(prevCritical)
}

BuildColumns() {
    while LV.GetCount("Column")
        LV.DeleteCol(1)
    for i, name in COLS
        if i > 1 || !V.grouped
            LV.InsertCol(LV.GetCount("Column") + 1, , name)
    LV_EnableGroups(LV, V.grouped)
    V.colsReady := false, V.autoFit := true, V.clientW := 0
    ShowSortArrow()
}

ShowSortArrow() {
    static oFmt := 12 + 2 * A_PtrSize                  ; HDITEMW.fmt
    hdr := SendMessage(0x101F, 0, 0, LV)               ; LVM_GETHEADER
    item := Buffer(72, 0)
    NumPut("UInt", 0x4, item)                          ; HDI_FORMAT
    loop LV.GetCount("Column") {
        SendMessage(0x120B, A_Index - 1, item, hdr)    ; HDM_GETITEMW
        fmt := NumGet(item, oFmt, "Int") & ~0x600      ; HDF_SORTUP | HDF_SORTDOWN
        if !V.grouped && A_Index = V.sortCol
            fmt |= V.sortDesc ? 0x200 : 0x400
        NumPut("Int", fmt, item, oFmt)
        SendMessage(0x120C, A_Index - 1, item, hdr)    ; HDM_SETITEMW
    }
}

; Remembered state of a group, see V.except
IsCollapsed(key) => V.defCollapsed != V.except.Has(key)

SaveGroupState(key) {
    collapsed := (SendMessage(0x105C, V.groups[key].id, 0x1, LV) & 0x1) != 0   ; LVM_GETGROUPSTATE, LVGS_COLLAPSED
    if collapsed != V.defCollapsed
        V.except[key] := 1
    else if V.except.Has(key)
        V.except.Delete(key)
}

; Also becomes the state of groups that appear later
SetAllGroups(collapsed) {
    V.defCollapsed := collapsed, V.except := Map()
    for key, g in V.groups
        LV_SetGroupCollapsed(LV, g.id, collapsed)
}

StateMatches(state, sel) {
    if sel = 1
        return true
    if sel < F_STATE.Length
        return state = F_STATE[sel]
    if state = ""                                      ; "Other" is about TCP only
        return false
    for name in F_STATE
        if name = state
            return false
    return true
}

; Values of all COLS
RowCells(r) => [r.app.name, r.pid ? r.pid : "", r.proto, r.lAddr, r.lPort, r.rAddr, r.rPort, r.state, r.service]

RowText(r, sep) {
    out := ""
    for cell in RowCells(r)
        out .= (A_Index > 1 ? sep : "") cell
    return out
}

; Fixed columns get their width once, the free width is split between the others;
; does nothing if the width did not change, so columns resized by hand stay as they are
FitCols() {
    rc := Buffer(16)
    DllCall("GetClientRect", "Ptr", LV.Hwnd, "Ptr", rc)
    w := NumGet(rc, 8, "Int")
    if w = V.clientW || !V.autoFit
        return
    V.clientW := w
    fixed := 0, flex := []
    loop LV.GetCount("Column") {
        col := A_Index, cw := COL_W[col + (V.grouped ? 1 : 0)]
        if !cw {
            flex.Push(col)
            continue
        }
        if !V.colsReady
            SendMessage(0x101E, col - 1, Round((cw + (col = 1 ? ICON_W : 0)) * A_ScreenDPI / 96), LV)   ; LVM_SETCOLUMNWIDTH
        fixed += SendMessage(0x101D, col - 1, 0, LV)                       ; LVM_GETCOLUMNWIDTH
    }
    V.colsReady := true
    for col in flex
        SendMessage(0x101E, col - 1, Max((w - fixed) // flex.Length, 60), LV)
}

; Fits a column to its content and header
SizeColumn(col) {
    V.autoFit := false
    LV.ModifyCol(col, "Auto")
    w := SendMessage(0x101D, col - 1, 0, LV)                               ; LVM_GETCOLUMNWIDTH
    hw := SendMessage(0x1057, 0, StrPtr(LV.GetText(0, col)), LV) + 16      ; LVM_GETSTRINGWIDTHW + padding
    SendMessage(0x101E, col - 1, Max(w, hw), LV)
    ShowSortArrow()                                                        ; ModifyCol removes it
}

SizeAllColumns() {
    loop LV.GetCount("Column")
        SizeColumn(A_Index)
}

OnSize(gui, minMax, w, h) {
    if minMax = -1
        return
    FilterEd.Move(, , w - 20)
    LV.GetPos(, &ly), SB.GetPos(, , , &sh)
    LV.Move(, , w - 20, h - ly - sh - 8)
    FitCols()
}

; ---------------------------------------------------------------- Actions

ToggleHideMs(*) {
    V.hideMs := !V.hideMs
    ViewMenu.ToggleCheck("&Hide Microsoft")
    try IniWrite(V.hideMs ? 1 : 0, INI, "Settings", "HideMicrosoft")
    UpdateList()
}

ToggleHideWait(*) {
    V.hideWait := !V.hideWait
    ViewMenu.ToggleCheck("Hide &waiting connections")
    try IniWrite(V.hideWait ? 1 : 0, INI, "Settings", "HideWaiting")
    UpdateList()
}

; Menu with one checked item; the index of the chosen one goes to V.<prop>
RadioMenu(names, prop) {
    m := Menu()
    for name in names
        m.Add(name, Choose, "Radio")
    m.Check(names[V.%prop%])
    return m

    Choose(name, pos, *) {
        m.Uncheck(names[V.%prop%])
        V.%prop% := pos
        m.Check(name)
        UpdateList()
    }
}

IsFocused(ctrl) {
    try return WinActive("ahk_id " G.Hwnd) && ControlGetFocus("ahk_id " G.Hwnd) = ctrl.Hwnd
    return false
}

; name is the end of the ini key and of the menu item
ToggleProto(prop, name) {
    V.%prop% := !V.%prop%
    ViewMenu.ToggleCheck(name = "IPv6" ? "Display IPv&6" : "Display &" name)
    try IniWrite(V.%prop% ? 1 : 0, INI, "Settings", "Display" name)
    UpdateList()
}

; "TCP", "TCP6", "UDP", "UDP6"
ProtoShown(proto) => (InStr(proto, "TCP") ? V.tcp : V.udp) && (V.ipv6 || !InStr(proto, "6"))

ToggleHideLoop(*) {
    V.hideLoop := !V.hideLoop
    ViewMenu.ToggleCheck("Hide &loopback")
    try IniWrite(V.hideLoop ? 1 : 0, INI, "Settings", "HideLoopback")
    UpdateList()
}

; A program talking to this computer itself; listening on a local address is not hidden
IsLoopback(addr) => addr = "::1" || InStr(addr, "127.") = 1 || InStr(addr, "::ffff:127.") = 1

ShowStatus() => SB.SetText((V.paused ? "  PAUSED   |" : "") V.status)

; The list stands still while Space is held
PauseWhileHeld() {
    if V.paused                                            ; keyboard auto-repeat
        return
    V.paused := true
    ShowStatus()
    SetTimer(Check, 50)

    Check() {
        if GetKeyState("Space", "P")
            return
        SetTimer(Check, 0)
        V.paused := false
        ShowStatus()
        Refresh()
    }
}

; ---------------------------------------------------------------- Log

ToggleLog(*) {
    if V.log
        WriteLog("# stopped")
    V.log := !V.log
    FileMenu.ToggleCheck("&Log changes")
    try IniWrite(V.log ? 1 : 0, INI, "Settings", "Log")
    if V.log
        LogChanges("", V.all)
    UpdateList()
}

; old - rows of the previous scan (id -> row), "" for the first one; list - V.all of the new one.
; "Time wait" counts as closed: the program has already finished with the connection
LogChanges(old, list) {
    out := ""
    if !(old is Map)
        out .= Now() "`t# started, " A_ComputerName "`r`n"
    for r in list {
        waiting := r.state = "Time wait"
        if !(old is Map)
            mark := r.mark = "closed" || waiting ? "" : "="
        else if r.mark = "closed"
            mark := waiting ? "" : "-"
        else if r.mark = "new"
            mark := "+"
        else
            mark := waiting && old.Has(r.id) && old[r.id].state != "Time wait" ? "-" : ""
        if mark != ""
            out .= Now() "`t" mark "`t" r.app.name "`t" (r.pid ? r.pid : "") "`t" r.proto "`t" Endpoint(r.lAddr, r.lPort)
                . "`t" Endpoint(r.rAddr, r.rPort) "`t" r.state "`t" r.service "`t" r.path "`r`n"
    }
    if out != ""
        try FileAppend(out, LOGFILE, "UTF-8")

    Now() => FormatTime(, "yyyy-MM-dd HH:mm:ss")
    Endpoint(addr, port) => addr = "" ? "" : (InStr(addr, ":") ? "[" addr "]" : addr) ":" port
}

WriteLog(text) {
    try FileAppend(FormatTime(, "yyyy-MM-dd HH:mm:ss") "`t" text "`r`n", LOGFILE, "UTF-8")
}

; ---------------------------------------------------------------- Export

; Text of rows: tab-separated for the clipboard; for csv quoted where needed and with the computer name first
RowsToText(rows, sep := "`t") {
    csv := sep != "`t"
    names := ["Name", "Description", "Version", "Company", "Signed by"]
    for i, name in COLS
        if i > 1
            names.Push(name)
    names.Push("Path")
    if csv
        names.InsertAt(1, "Computer")
    out := Line(names)
    for r in rows {
        cells := RowCells(r)
        cells.RemoveAt(1)
        cells.InsertAt(1, r.app.name, r.app.desc, r.app.ver, r.app.company, r.app.signer)
        cells.Push(r.path)
        if csv
            cells.InsertAt(1, A_ComputerName)
        out .= Line(cells)
    }
    return out

    Line(cells) {
        text := ""
        for cell in cells {
            if csv && (InStr(cell, sep) || InStr(cell, '"'))
                cell := '"' StrReplace(cell, '"', '""') '"'
            text .= (A_Index > 1 ? sep : "") cell
        }
        return text "`r`n"
    }
}

CopySelected() {
    sel := [], row := 0
    while row := LV.GetNext(row)
        sel.Push(V.rows[row])
    if sel.Length
        A_Clipboard := RowsToText(sel)
}

; File > Export: the shown rows as they were when the command was chosen.
; The delimiter is the list separator of Windows, so Excel splits the columns by itself
ExportRows(*) {
    rows := []
    for r in V.rows
        if r.mark != "closed"
            rows.Push(r)
    G.Opt("+OwnDialogs")
    file := FileSelect("S16", A_ScriptDir "\" ExportFileName(), "Export", "CSV (*.csv)")
    if file = ""
        return
    if !(file ~= "\.[^\\.]+$")
        file .= ".csv"
    sep := RegRead("HKCU\Control Panel\International", "sList", ";")
    try
        WriteCsv(file, rows, sep)
    catch as e
        MsgBox("Cannot write " file "`n" e.Message, "AppPorts", "Iconx Owner" G.Hwnd)
}

ExportFileName() => "AppPorts_" A_ComputerName "_" FormatTime(, "yyyyMMdd_HHmmss") ".csv"

WriteCsv(file, rows, sep) {
    if FileExist(file)
        FileDelete(file)
    FileAppend(RowsToText(rows, sep), file, "UTF-8")
}

; /export: one scan, all rows
ExportAll(target) {
    V.hideMs := V.hideWait := V.hideLoop := V.log := false
    V.tcp := V.udp := V.ipv6 := true
    try {
        if SubStr(target, -1) = "\"
            DirCreate(target)
        if InStr(FileExist(target), "D")
            target := RTrim(target, "\") "\" ExportFileName()
        Refresh()
        WriteCsv(target, V.rows, ";")
        return true
    }
    return false
}

OnLvMenu(lv, item, isRightClick, x, y) {
    if (col := HeaderColumnAt(lv)) != -2 {
        m := Menu()
        m.Add("Size column to fit", (*) => SizeColumn(col + 1))
        m.Add("Size all columns to fit", (*) => SizeAllColumns())
        if col < 0
            m.Disable("Size column to fit")
        m.Show(x, y)
        return
    }
    if item && item <= V.rows.Length
        ShowRowMenu(V.rows[item], x, y)                    ; the list may change while the menu is open
    else if isRightClick && InStr(TargetUnderMouse(&target), "group|") = 1
        ShowGroupMenu(target, x, y)
}

ShowRowMenu(r, x, y) {
    m := Menu()
    m.Add("Copy selected rows`tCtrl+C", (*) => CopySelected())
    m.Add("Copy remote address", (*) => A_Clipboard := r.rAddr)
    AddFileItems(m, r.path)
    m.Add("VirusTotal: remote address", (*) => Run("https://www.virustotal.com/gui/ip-address/" PublicIp(r.rAddr)))
    m.Add()
    targets := SelectedProcesses()
    endItem := targets.Length > 1 ? "End " targets.Length " processes...`tDel" : "End process...`tDel"
    m.Add(endItem, (*) => EndProcesses(targets))
    if r.rAddr = ""
        m.Disable("Copy remote address")
    if PublicIp(r.rAddr) = ""
        m.Disable("VirusTotal: remote address")
    if !targets.Length
        m.Disable(endItem)
    m.Show(x, y)
}

ShowGroupMenu(key, x, y) {
    rows := []
    for r in V.rows
        if r.app.key = key && r.mark != "closed"
            rows.Push(r)
    if !rows.Length
        return
    m := Menu()
    m.Add("Copy rows of the group", (*) => A_Clipboard := RowsToText(rows))
    AddFileItems(m, rows[1].path)
    m.Add()
    m.Add("End all processes...`tDel", (*) => EndProcesses(ProcessesOfExe(rows[1].app)))
    if rows[1].app.isSys || rows[1].path = ""
        m.Disable("End all processes...`tDel")
    m.Show(x, y)
}

AddFileItems(m, path) {
    m.Add()
    m.Add("Show exe in Explorer", (*) => Run('explorer.exe /select,"' path '"'))
    m.Add("Properties", (*) => Run('properties "' path '"'))
    m.Add()
    m.Add("VirusTotal: file", (*) => VirusTotalFile(path))
    if path = "" || !FileExist(path)
        for name in ["Show exe in Explorer", "Properties", "VirusTotal: file"]
            m.Disable(name)
}

; Opens the report by hash, the file itself is not uploaded
VirusTotalFile(path) {
    try
        hash := FileSha256(path)
    catch as e
        return MsgBox("Cannot read " path "`n" e.Message, "AppPorts", "Iconx Owner" G.Hwnd)
    Run("https://www.virustotal.com/gui/file/" hash)
}

FileSha256(path) {
    f := FileOpen(path, "r"), f.Pos := 0                   ; throws if the file cannot be opened
    alg := 0, h := 0, buf := Buffer(1048576), hash := Buffer(32), out := ""
    DllCall("bcrypt\BCryptOpenAlgorithmProvider", "Ptr*", &alg, "Str", "SHA256", "Ptr", 0, "UInt", 0)
    DllCall("bcrypt\BCryptCreateHash", "Ptr", alg, "Ptr*", &h, "Ptr", 0, "UInt", 0, "Ptr", 0, "UInt", 0, "UInt", 0)
    while n := f.RawRead(buf)
        DllCall("bcrypt\BCryptHashData", "Ptr", h, "Ptr", buf, "UInt", n, "UInt", 0)
    err := DllCall("bcrypt\BCryptFinishHash", "Ptr", h, "Ptr", hash, "UInt", 32, "UInt", 0)
    DllCall("bcrypt\BCryptDestroyHash", "Ptr", h)
    DllCall("bcrypt\BCryptCloseAlgorithmProvider", "Ptr", alg, "UInt", 0)
    f.Close()
    if err
        throw Error("SHA-256 failed")
    loop 32
        out .= Format("{:02x}", NumGet(hash, A_Index - 1, "UChar"))
    return out
}

; The address if it belongs to the internet, "" for local, private and multicast ones
PublicIp(addr) {
    addr := RegExReplace(addr, "%.*$")                     ; scope id
    addr := RegExReplace(addr, "i)^::ffff:(?=\d+\.)")      ; IPv4 inside IPv6
    if addr = "" || addr ~= "i)^(::1?$|fe[89ab]|f[cd]|ff)"
        return ""
    if addr ~= "^(0|10|127|169\.254|192\.168|172\.(1[6-9]|2\d|3[01])|100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])|22[4-9]|2[3-5]\d)\."
        return ""
    return addr
}

; Del: a focused group header means the whole group, otherwise the selected rows
EndFocused() {
    for key, group in V.groups
        if SendMessage(0x105C, group.id, 0x10, LV) & 0x10  ; LVM_GETGROUPSTATE, LVGS_FOCUSED
            for r in V.rows
                if r.app.key = key
                    return EndProcesses(ProcessesOfExe(r.app))
    EndProcesses(SelectedProcesses())
}

; Processes of the selected rows that may be ended: [{pid, path}]
SelectedProcesses() {
    list := [], seen := Map(), row := 0
    while row := LV.GetNext(row) {
        r := V.rows[row]
        if r.path != "" && !r.app.isSys && !seen.Has(r.pid)
            seen[r.pid] := 1, list.Push({pid: r.pid, path: r.path})
    }
    return list
}

; All running processes of the exe, also those without connections, except this script itself
ProcessesOfExe(app) {
    list := []
    if app.path != "" && !app.isSys
        for pid, p in ProcessList()
            if p.name = app.name && pid != ProcessExist() && ProcessPath(pid) = app.path
                list.Push({pid: pid, path: app.path})
    return list
}

EndProcesses(list) {
    if !list.Length
        return MsgBox("Nothing to end here: there are no running processes or they belong to Windows."
            , "AppPorts", "Iconi Owner" G.Hwnd)
    byPath := Map(), text := ""
    for p in list
        byPath[p.path] := (byPath.Has(p.path) ? byPath[p.path] ", " : "") p.pid
    for path, pids in byPath
        text .= "`n`n" path "`nPID " pids
    title := list.Length = 1 ? "End process?" : "End " list.Length " processes?"
    if MsgBox(title text, "AppPorts", "OKCancel Icon! Default2 Owner" G.Hwnd) != "OK"
        return
    failed := ""
    for p in list
        ; a process may be finished by now (e.g. closed together with its parent) and its PID reused
        if ProcessPath(p.pid) = p.path && !ProcessClose(p.pid) && ProcessExist(p.pid)
            failed .= (failed != "" ? ", " : "") p.pid
    Refresh()
    if failed != ""
        MsgBox("Cannot end PID " failed ".`nAdministrator rights may be required.", "AppPorts", "Iconx Owner" G.Hwnd)
}

; Row background: green - new, red - closed; selected rows keep the normal highlight
OnLvCustomDraw(lv, lParam) {
    static oStage := A_PtrSize = 8 ? 24 : 12
    static oItem  := A_PtrSize = 8 ? 56 : 36
    static oBk    := A_PtrSize = 8 ? 84 : 52
    static oType  := A_PtrSize = 8 ? 92 : 60
    stage := NumGet(lParam, oStage, "UInt")
    if stage = 0x1                                         ; CDDS_PREPAINT
        return 0x20                                        ; CDRF_NOTIFYITEMDRAW
    if stage != 0x10001 || NumGet(lParam, oType, "UInt")   ; CDDS_ITEMPREPAINT; skip group headers
        return 0
    row := NumGet(lParam, oItem, "UPtr") + 1
    if row > V.rows.Length || V.rows[row].mark = ""
        return 0
    if SendMessage(0x102C, row - 1, 0x2, lv) & 0x2         ; LVM_GETITEMSTATE, LVIS_SELECTED
        return 0
    NumPut("UInt", V.rows[row].mark = "new" ? CLR_NEW : CLR_CLOSED, lParam, oBk)
    return 0x2                                             ; CDRF_NEWFONT
}

; ---------------------------------------------------------------- Tooltip

OnMouseMove(wParam, lParam, msg, hwnd) {
    if hwnd != LV.Hwnd
        return
    id := TargetUnderMouse(&target)
    if id = V.tipId
        return
    HideTip()
    V.tipId := id
    if id != ""
        SetTimer(ShowTip, -TIP_DELAY)
}

ShowTip() {
    if V.tipId = "" || TargetUnderMouse(&target) != V.tipId
        return HideTip()
    ToolTip(target is String ? GroupTip(target) : RowTip(target))
    SetTimer(CheckTip, 100)
}

; The mouse may leave the list without a message to it; the row may move or disappear
CheckTip() {
    same := TargetUnderMouse(&target) = V.tipId
    if !same || GetKeyState("LButton") || GetKeyState("RButton")
        HideTip(same)
}

; keepId: do not show the tooltip again until the mouse moves to another row or group
HideTip(keepId := false) {
    SetTimer(ShowTip, 0), SetTimer(CheckTip, 0)
    ToolTip()
    if !keepId
        V.tipId := ""
}

; What is under the mouse: a row (target = row object) or a group header (target = group key).
; Returns its id, "" if there is nothing or the window is not active
TargetUnderMouse(&target) {
    target := ""
    if !WinActive("ahk_id " G.Hwnd)
        return ""
    MouseGetPos(, , , &ctrl, 2)
    if ctrl != LV.Hwnd
        return ""
    hti := Buffer(24, 0)                                   ; LVHITTESTINFO
    DllCall("GetCursorPos", "Ptr", hti)
    DllCall("ScreenToClient", "Ptr", LV.Hwnd, "Ptr", hti)
    SendMessage(0x1039, -1, hti, LV)                       ; LVM_SUBITEMHITTEST
    flags := NumGet(hti, 8, "UInt"), row := NumGet(hti, 12, "Int") + 1
    ; LVHT_ONITEM without LVHT_EX_GROUP (0x04000000 is not a part of it: LVHT_EX_ONCONTENTS, icon or text of column 1)
    if flags & 0xE && !(flags & 0xF3000000) {
        if row < 1 || row > V.rows.Length
            return ""
        target := V.rows[row]
        return target.id
    }
    x := NumGet(hti, 0, "Int"), y := NumGet(hti, 4, "Int"), rc := Buffer(16, 0)
    for key, group in V.groups {
        NumPut("Int", 0, "Int", 1, "Int", 0, "Int", 0, rc) ; RECT.top = LVGGR_HEADER
        if SendMessage(0x1062, group.id, rc, LV)               ; LVM_GETGROUPRECT
            && x >= NumGet(rc, 0, "Int") && x < NumGet(rc, 8, "Int") && y >= NumGet(rc, 4, "Int") && y < NumGet(rc, 12, "Int") {
            target := key
            return "group|" key
        }
    }
    return ""
}

; File and signature, the same for a row and a group
FileTip(app) {
    if app.path = ""
        return app.head
    text := "File:`n    " app.path
    if line := Trim(app.desc " " app.ver)
        text .= "`n    " line
    if app.company != ""
        text .= "`n    " app.company
    return text "`nSigned by:`n    " (app.signer != "" ? app.signer : "no valid signature")
}

; Summary of a group: what is hidden while it is collapsed. Counts only the shown rows
GroupTip(key) {
    static MAX_LINES := 10
    app := "", pids := Map(), states := Map(), remotes := Map()
    for r in V.rows {
        if r.app.key != key || r.mark = "closed"
            continue
        app := r.app
        if r.pid
            pids[r.pid] := (pids.Has(r.pid) ? pids[r.pid] : 0) + 1
        state := r.state != "" ? r.state : "UDP"
        states[state] := (states.Has(state) ? states[state] : 0) + 1
        if r.rAddr != "" && r.rAddr != "::1" && InStr(r.rAddr, "127.") != 1 {
            addr := InStr(r.rAddr, ":") ? "[" r.rAddr "]:" r.rPort : r.rAddr ":" r.rPort
            remotes[addr] := (remotes.Has(addr) ? remotes[addr] : 0) + 1
        }
    }
    if !app
        return ""
    text := FileTip(app)
    if key = "*waiting"
        text .= "`n    Closed by programs, Windows releases the ports in a few minutes"

    line := ""
    for state, n in states
        line .= (A_Index > 1 ? ", " : "") state ": " n
    text .= "`nConnections:`n    " line

    lines := []
    for addr, n in remotes
        lines.Push(addr (n > 1 ? "  (" n ")" : ""))
    text .= Section("Remote addresses", lines)

    services := ServicesByPid(), lines := [], line := ""
    for pid, n in pids {
        line .= (A_Index > 1 ? ", " : "") pid " (" n ")"
        if services.Has(pid)
            for name in StrSplit(Trim(services[pid].details, "`n"), "`n")
                lines.Push(Trim(name))
    }
    text .= Section("Services", lines)
    if pids.Count && app.path != ""
        text .= "`nProcesses, PID (connections):`n    " line
    return text

    Section(title, lines) {
        if !lines.Length
            return ""
        out := "`n" title ":"
        for line in lines {
            if A_Index > MAX_LINES {
                out .= "`n    ... " (lines.Length - MAX_LINES) " more"
                break
            }
            out .= "`n    " line
        }
        return out
    }
}

RowTip(r) {
    text := FileTip(r.app)
    if r.HasOwnProp("was")
        text .= "`nWas opened by:`n    " AppInfo(r.was.pid, r.was.path).name " (PID " r.was.pid "), the process has exited"
            . (r.was.path != "" ? "`n    " r.was.path : "")
    if r.state = "Time wait"
        return text "`nNotes:`n    Closed by the program, Windows releases the ports in a few minutes"
    services := ServicesByPid()
    if services.Has(r.pid)
        text .= "`nServices:" services[r.pid].details
    if r.path = ""
        return text
    if ProcessPath(r.pid) != r.path
        return text "`nNotes:`n    The process has exited"
    p := ProcessDetails(r.pid)
    text .= "`nProcess " r.pid ":"
    if p.cmd != ""
        text .= "`n    " (StrLen(p.cmd) > 150 ? SubStr(p.cmd, 1, 150) "..." : p.cmd)
    if p.started != ""
        text .= "`n    Started: " p.started
    if p.parent != ""
        text .= "`n    Parent: " p.parent
    if p.elevated
        text .= "`n    Elevated"
    if p.inJob
        text .= "`n    In a job"
    return text
}

; {cmd, started, parent, elevated, inJob}; without admin rights only the parent is known for services
ProcessDetails(pid) {
    res := {cmd: "", started: "", parent: "", elevated: false, inJob: false}
    created := 0
    if h := DllCall("OpenProcess", "UInt", 0x1000, "Int", false, "UInt", pid, "Ptr") {  ; QUERY_LIMITED_INFORMATION
        buf := Buffer(70000, 0)                            ; UNICODE_STRING + text
        if DllCall("ntdll\NtQueryInformationProcess", "Ptr", h, "Int", 60, "Ptr", buf, "UInt", buf.Size, "UInt*", 0, "Int") = 0  ; ProcessCommandLineInformation
            && NumGet(buf, 0, "UShort")
            res.cmd := Trim(StrGet(NumGet(buf, A_PtrSize, "Ptr"), NumGet(buf, 0, "UShort") // 2))
        created := ProcessCreated(h)
        if created {
            utc := Buffer(16), loc := Buffer(16)           ; SYSTEMTIME
            DllCall("FileTimeToSystemTime", "Int64*", created, "Ptr", utc)
            DllCall("SystemTimeToTzSpecificLocalTime", "Ptr", 0, "Ptr", utc, "Ptr", loc)
            res.started := Format("{:04}-{:02}-{:02} {:02}:{:02}:{:02}", NumGet(loc, 0, "UShort"), NumGet(loc, 2, "UShort")
                , NumGet(loc, 6, "UShort"), NumGet(loc, 8, "UShort"), NumGet(loc, 10, "UShort"), NumGet(loc, 12, "UShort"))
        }
        job := 0, token := 0, on := 0
        if DllCall("IsProcessInJob", "Ptr", h, "Ptr", 0, "Int*", &job)
            res.inJob := job != 0
        if DllCall("advapi32\OpenProcessToken", "Ptr", h, "UInt", 0x8, "Ptr*", &token) {   ; TOKEN_QUERY
            if DllCall("advapi32\GetTokenInformation", "Ptr", token, "Int", 20, "UInt*", &on, "UInt", 4, "UInt*", 0)  ; TokenElevation
                res.elevated := on != 0
            DllCall("CloseHandle", "Ptr", token)
        }
        DllCall("CloseHandle", "Ptr", h)
    }

    procs := ProcessList()
    parent := procs.Has(pid) ? procs[pid].parent : 0
    if !parent
        return res
    alive := procs.Has(parent)
    ; a "parent" started later than the process only reuses the PID of the real one
    if alive && created && (h := DllCall("OpenProcess", "UInt", 0x1000, "Int", false, "UInt", parent, "Ptr")) {
        alive := ProcessCreated(h) <= created
        DllCall("CloseHandle", "Ptr", h)
    }
    res.parent := (alive ? procs[parent].name : "exited") " (" parent ")"
    return res
}

; pid -> {name, parent} of all processes
ProcessList() {
    static size := A_PtrSize = 8 ? 568 : 556               ; PROCESSENTRY32W
    static oParent := A_PtrSize = 8 ? 32 : 24
    res := Map()
    snap := DllCall("CreateToolhelp32Snapshot", "UInt", 0x2, "UInt", 0, "Ptr")   ; TH32CS_SNAPPROCESS
    if snap = -1
        return res
    pe := Buffer(size, 0), NumPut("UInt", size, pe)
    ok := DllCall("Process32FirstW", "Ptr", snap, "Ptr", pe)
    while ok {
        res[NumGet(pe, 8, "UInt")] := {name: StrGet(pe.Ptr + oParent + 12), parent: NumGet(pe, oParent, "UInt")}
        ok := DllCall("Process32NextW", "Ptr", snap, "Ptr", pe)
    }
    DllCall("CloseHandle", "Ptr", snap)
    return res
}

; Creation time as FILETIME, 0 on failure
ProcessCreated(h) {
    created := 0
    DllCall("GetProcessTimes", "Ptr", h, "Int64*", &created, "Int64*", 0, "Int64*", 0, "Int64*", 0)
    return created
}

; ---------------------------------------------------------------- Header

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

; ---------------------------------------------------------------- ListView groups

LV_EnableGroups(lv, on) => SendMessage(0x109D, on, 0, lv)     ; LVM_ENABLEGROUPVIEW

LV_InsertGroup(lv, pos, id, header, collapsed := false) {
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
    return SendMessage(0x1091, pos, g, lv)                 ; LVM_INSERTGROUP
}

LV_SetGroupHeader(lv, id, header) {
    static size := A_PtrSize = 8 ? 152 : 96                ; LVGROUP
    g := Buffer(size, 0)
    NumPut("UInt", size, g, 0)
    NumPut("UInt", 0x1, g, 4)                              ; LVGF_HEADER
    NumPut("Ptr", StrPtr(header), g, 8)
    return SendMessage(0x1093, id, g, lv)                  ; LVM_SETGROUPINFO
}

LV_SetGroupCollapsed(lv, id, collapsed) {
    static size   := A_PtrSize = 8 ? 152 : 96              ; LVGROUP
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
