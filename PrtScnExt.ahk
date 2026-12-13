/*
Enhances PrintScreen functionality

    PrtScn:       Always launches native Snipping Tool (ignore OS settings)
    Shift+PrtScn:   Snips and pastes the image into MS Paint
    Ctrl+PrtScn:  Snips and pastes into a custom user editor (e.g., IrfanView)
    Alt+PrtScn:   Snips, recognizes the text (built-in Windows OCR) and opens it in Notepad
*/

#Requires AutoHotkey v2.0
#SingleInstance Force

; USER EDITOR PATH:
global UserEditorPath := "i_view64.exe"

; OCR: the snip is enlarged this many times before recognition (small text is read better).
; 1 = no enlarging.
global OcrScale := 2

; Overlays:
GroupAdd "SnipOverlay", "ahk_exe ScreenClippingHost.exe" ; Windows 10
GroupAdd "SnipOverlay", "ahk_exe SnippingTool.exe"       ; Windows 11

$PrintScreen::Run "ms-screenclip:"
+PrintScreen::SnipAndPaste("mspaint.exe")
^PrintScreen::SnipAndPaste(UserEditorPath)
!PrintScreen::SnipAndPaste("powershell.exe", OcrArgs(), "Working...")


; args - optional command line arguments for the program
; busy - if set, the program is run as a hidden background job (no Ctrl+V), and this text
;        is shown in a tooltip until it finishes
SnipAndPaste(exePath, args := "", busy := "") {
    ; Sanity-check full paths
    if InStr(exePath, "\") && !FileExist(exePath) {
        ToolTip "User editor path not found"
        SetTimer(() => ToolTip(), -2000)
        return
    }

    overlay := "ahk_group SnipOverlay"
    seq := DllCall("GetClipboardSequenceNumber") ; Clipboard "version" - lets us detect a new image without touching the clipboard

    Run "ms-screenclip:"
    if !WinWaitActive(overlay, , 5)
        return                  ; overlay never appeared
    WinWaitNotActive(overlay)   ; wait until user finishes or cancels (Esc)

    Loop 20 {
        if DllCall("GetClipboardSequenceNumber") != seq
            break
        Sleep 50
    }
    if DllCall("GetClipboardSequenceNumber") = seq
        return                  ; cancelled, clipboard untouched

    cmd := exePath (args ? " " args : "")
    if busy {
        ToolTip busy
        RunWait cmd, , "Hide"
        ToolTip
        return
    }

    Run cmd
    exeName := ""
    SplitPath exePath, &exeName

    if WinWait("ahk_exe " exeName, , 3) {
        WinActivate "ahk_exe " exeName
        WinWaitActive("ahk_exe " exeName, , 2)
        Sleep 150
        Send "^v"
    }
}

; Returns powershell.exe arguments that run the OCR script.
; The built-in OCR (Windows.Media.Ocr) is a WinRT API, so PowerShell is the simplest way to reach it.
; The script: clipboard image -> (enlarge) -> temp PNG -> OCR -> temp TXT -> Notepad.
OcrArgs() {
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

    ; The file name includes the script length, so an edited script is never run from a stale file
    global OcrScale
    ps1 := A_Temp "\PrtScnExt_ocr_" StrLen(script) ".ps1"
    if !FileExist(ps1)
        FileAppend script, ps1, "UTF-8"
    return '-NoProfile -ExecutionPolicy Bypass -STA -File "' ps1 '" -Scale ' OcrScale
}
