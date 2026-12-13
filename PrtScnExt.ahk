/*
    Enhances PrintScreen functionality

    PrtScn:     Always launches native Snipping Tool (ignore OS settings)
    PrtScn x2:  Snips, then shows a menu next to the cursor:
                - paste the snip into MS Paint
                - paste the snip into a custom user editor (e.g., IrfanView)
                - recognize the text (built-in Windows OCR) and open it in Notepad
                - upload the snip to imgbb.com and copy the link (needs the API key in %AppData%\imgbb)
                Menu items for programs that are not found are not shown.
*/

#Requires AutoHotkey v2.0
#SingleInstance Force

; USER EDITOR (exe name if it is in PATH, or full path):
global UserEditorPath := "i_view64.exe"

; Max time between the first and the second press of PrtScn, in milliseconds.
; A single tap is recognized as soon as this time (counted from the first press) has passed.
global DoubleTapTime := 200

; OCR: the snip is enlarged this many times before recognition (small text is read better).
; 1 = no enlarging.
global OcrScale := 2

; imgbb API key file (first line is the key), the same file as in uploader_Q.bat
global ImgbbKeyFile := A_AppData "\imgbb"

; Overlays:
GroupAdd "SnipOverlay", "ahk_exe ScreenClippingHost.exe" ; Windows 10
GroupAdd "SnipOverlay", "ahk_exe SnippingTool.exe"       ; Windows 11

; The menu object must stay alive until the chosen item's callback has run, so it is global
global SnipMenu := ""

$PrintScreen:: {
    t0 := A_TickCount
    KeyWait "PrintScreen"                               ; wait for release (this also ignores key auto-repeat)
    left := DoubleTapTime - (A_TickCount - t0)          ; time left for the second press
    if left > 0 && KeyWait("PrintScreen", "D T" (left / 1000)) {
        KeyWait "PrintScreen"
        SnipAndShowMenu()
    } else
        Run "ms-screenclip:"
}


; Builds the menu from the programs that actually exist
BuildSnipMenu() {
    global UserEditorPath, ImgbbKeyFile
    m := Menu()
    AddPasteItem(m, "&Paint", "mspaint.exe")
    AddPasteItem(m, "", UserEditorPath)                 ; label = exe file name

    m.Add("&Text (OCR) in Notepad", (*) => OcrToNotepad())
    notepad := FindExe("notepad.exe")
    if notepad
        try m.SetIcon("&Text (OCR) in Notepad", notepad, 1)

    if FileExist(ImgbbKeyFile) {
        m.Add()
        m.Add("&Upload to imgbb.com", (*) => ImgbbUpload())
        try m.SetIcon("&Upload to imgbb.com", A_WinDir "\System32\shell32.dll", 131)   ; same icon as in uploader_Q.bat (shell32.dll,130)
    }
    return m
}

; Adds "paste into <exe>" item with the exe icon; does nothing if the exe is not found
AddPasteItem(m, label, exe) {
    path := FindExe(exe)
    if !path
        return
    if label = "" {
        name := ""
        SplitPath path, &name
        label := "&" name
    }
    m.Add(label, (*) => PasteInto(path))
    try m.SetIcon(label, path, 1)
}

; Full path of an exe: as is if it has a path, otherwise searched in PATH. Empty string if not found.
FindExe(exe) {
    if InStr(exe, "\")
        return FileExist(exe) ? exe : ""
    buf := Buffer(520, 0)                               ; MAX_PATH wide chars
    StrPut(exe, buf, 259, "UTF-16")
    return DllCall("shlwapi\PathFindOnPathW", "Ptr", buf, "Ptr", 0) ? StrGet(buf, "UTF-16") : ""
}

; Runs the snip overlay and waits for a new image in the clipboard.
; Returns false if the overlay never appeared or the snip was cancelled.
Snip() {
    overlay := "ahk_group SnipOverlay"
    seq := DllCall("GetClipboardSequenceNumber") ; Clipboard "version" - lets us detect a new image without touching the clipboard

    Run "ms-screenclip:"
    if !WinWaitActive(overlay, , 5)
        return false                ; overlay never appeared
    WinWaitNotActive(overlay)       ; wait until user finishes or cancels (Esc)

    Loop 20 {
        if DllCall("GetClipboardSequenceNumber") != seq
            return true
        Sleep 50
    }
    return false                    ; cancelled, clipboard untouched
}

SnipAndShowMenu() {
    global SnipMenu
    if !Snip()
        return
    SnipMenu := BuildSnipMenu()
    SnipMenu.Show()                 ; at the mouse cursor
}

PasteInto(exePath) {
    Run exePath
    exeName := ""
    SplitPath exePath, &exeName

    if WinWait("ahk_exe " exeName, , 3) {
        WinActivate "ahk_exe " exeName
        WinWaitActive("ahk_exe " exeName, , 2)
        Sleep 150
        Send "^v"
    }
}

; Writes a PowerShell script to Temp (once) and returns the command line that runs it.
; The built-in OCR (Windows.Media.Ocr) is a WinRT API, so PowerShell is the simplest way to reach it.
; The file name includes the script length, so an edited script is never run from a stale file.
PsCommand(name, script, extraArgs := "") {
    ps1 := A_Temp "\PrtScnExt_" name "_" StrLen(script) ".ps1"
    if !FileExist(ps1)
        FileAppend script, ps1, "UTF-8"
    return 'powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "' ps1 '"' (extraArgs ? " " extraArgs : "")
}

; clipboard image -> (enlarge) -> temp PNG -> OCR -> temp TXT -> Notepad
OcrToNotepad() {
    global OcrScale
    static script := "
    (
param([double]$Scale = 2)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms,System.Drawing
Add-Type -AssemblyName System.Runtime.WindowsRuntime
try {
    $null = [Windows.Storage.StorageFile,Windows.Storage,ContentType=WindowsRuntime]
    $null = [Windows.Media.Ocr.OcrEngine,Windows.Foundation,ContentType=WindowsRuntime]
    $null = [Windows.Graphics.Imaging.BitmapDecoder,Windows.Foundation,ContentType=WindowsRuntime]
    $null = [Windows.Graphics.Imaging.SoftwareBitmap,Windows.Foundation,ContentType=WindowsRuntime]
    $null = [Windows.Storage.Streams.IRandomAccessStream,Windows.Storage.Streams,ContentType=WindowsRuntime]

    $img = [Windows.Forms.Clipboard]::GetImage()
    if (-not $img) { throw 'No image in clipboard' }
    $png = Join-Path $env:TEMP 'ocr_snip.png'
    $txt = Join-Path $env:TEMP 'ocr_text.txt'

    # Enlarge small snips (but stay below the engine's maximum image size)
    $max = [Windows.Media.Ocr.OcrEngine]::MaxImageDimension
    $k = [Math]::Min($Scale, $max / [Math]::Max($img.Width, $img.Height))
    if ($k -gt 1.01) {
        $w = [int]($img.Width * $k)
        $h = [int]($img.Height * $k)
        $big = New-Object Drawing.Bitmap $w, $h
        $g = [Drawing.Graphics]::FromImage($big)
        $g.InterpolationMode = [Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $g.PixelOffsetMode = [Drawing.Drawing2D.PixelOffsetMode]::HighQuality
        $g.DrawImage($img, 0, 0, $w, $h)
        $g.Dispose()
        $img.Dispose()
        $img = $big
    }
    $img.Save($png, [Drawing.Imaging.ImageFormat]::Png)
    $img.Dispose()

    $asTask = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq ('IAsyncOperation' + [char]96 + '1') })[0]
    function Await($op, $type) { $t = $asTask.MakeGenericMethod($type).Invoke($null, @($op)); $t.Wait(-1) | Out-Null; $t.Result }
    $file = Await ([Windows.Storage.StorageFile]::GetFileFromPathAsync($png)) ([Windows.Storage.StorageFile])
    $stream = Await ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
    $decoder = Await ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
    $bmp = Await ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])

    $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
    if (-not $engine) {
        $langs = [Windows.Media.Ocr.OcrEngine]::AvailableRecognizerLanguages | ForEach-Object { $_.LanguageTag }
        throw ('No OCR engine for your profile languages. Installed OCR languages: ' + ($langs -join ', '))
    }
    $res = Await ($engine.RecognizeAsync($bmp)) ([Windows.Media.Ocr.OcrResult])
    $stream.Dispose()
    Remove-Item $png -ErrorAction SilentlyContinue

    if ([string]::IsNullOrWhiteSpace($res.Text)) { throw 'No text recognized' }
    Set-Content -LiteralPath $txt -Value ($res.Lines | ForEach-Object { $_.Text }) -Encoding UTF8
    Start-Process notepad.exe -ArgumentList ('"' + $txt + '"')
} catch {
    [Windows.Forms.MessageBox]::Show($_.Exception.Message, 'PrtScnExt OCR') | Out-Null
    exit 1
}
    )"

    ToolTip "Working..."
    RunWait PsCommand("ocr", script, "-Scale " OcrScale), , "Hide"
    ToolTip
}

; clipboard image -> temp PNG -> imgbb.com (curl) -> link to the clipboard
ImgbbUpload() {
    static script := "
    (
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms,System.Drawing
try {
    $keyFile = Join-Path $env:APPDATA 'imgbb'
    $key = (Get-Content -LiteralPath $keyFile -TotalCount 1)
    if ($key) { $key = $key.Trim() }
    if (-not $key) { throw 'imgbb API key file is empty' }

    $img = [Windows.Forms.Clipboard]::GetImage()
    if (-not $img) { throw 'No image in clipboard' }
    $png = Join-Path $env:TEMP 'imgbb_snip.png'
    $img.Save($png, [Drawing.Imaging.ImageFormat]::Png)
    $img.Dispose()

    $json = & curl.exe -s -F ('image=@' + $png) ('https://api.imgbb.com/1/upload?key=' + $key)
    $code = $LASTEXITCODE
    Remove-Item $png -ErrorAction SilentlyContinue
    if ($code -ne 0 -or -not $json) { throw ('curl failed, exit code ' + $code) }

    $r = ($json -join '') | ConvertFrom-Json
    if (-not $r.data.url) { throw ('Upload failed: ' + ($json -join '')) }
    Set-Clipboard -Value $r.data.url
} catch {
    [Windows.Forms.MessageBox]::Show($_.Exception.Message, 'PrtScnExt imgbb') | Out-Null
    exit 1
}
    )"

    ToolTip "Uploading..."
    RunWait PsCommand("imgbb", script), , "Hide"
    if RegExMatch(A_Clipboard, "^https?://\S+$") {      ; on success the link is in the clipboard
        ToolTip "Link copied: " A_Clipboard
        SetTimer(() => ToolTip(), -3000)
    } else
        ToolTip
}
