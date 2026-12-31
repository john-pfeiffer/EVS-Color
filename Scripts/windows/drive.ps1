# Works the Windows app through its interface, as a person would: starts it with its
# sample files, clicks and drags with the real pointer, types with the real keyboard,
# and takes pictures of the screen on the way. What it finds it says as notices for the
# build's summary; anything that is not as it should be makes it end with an error.
#
#   pwsh Scripts/windows/drive.ps1 -App <EVSColorWin.exe> -Out <folder for screenshots>
#
# The app tells where its controls are in a file it writes after every frame (see
# EVS_UI_MAP in Sources/EVSColorWin/main.swift), so nothing here depends on the layout.
param(
    [Parameter(Mandatory = $true)][string]$App,
    [Parameter(Mandatory = $true)][string]$Out
)
$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class Native {
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint dx, uint dy, int data, UIntPtr extra);
    [DllImport("user32.dll")] public static extern void keybd_event(byte key, byte scan, uint flags, UIntPtr extra);
}
"@
[Native]::SetProcessDPIAware() | Out-Null

New-Item -ItemType Directory -Force -Path $Out | Out-Null
$work = Join-Path $Out 'work'
New-Item -ItemType Directory -Force -Path $work | Out-Null
$samples = Join-Path $work 'samples'
$library = Join-Path $work 'library'
$map = Join-Path $work 'map.txt'
$log = Join-Path $work 'log.txt'
$failures = New-Object System.Collections.Generic.List[string]

function Note([string]$title, [string]$text) {
    Write-Host "::notice title=$title::$text"
}

function Expect([bool]$condition, [string]$what) {
    if ($condition) {
        Write-Host "ok: $what"
    } else {
        Write-Host "::error title=Windows app::$what"
        $failures.Add($what)
    }
}

# What the app last said about its window: its state and where its controls are.
function Read-Map {
    for ($try = 0; $try -lt 20; $try++) {
        try {
            $state = @{}
            $boxes = @{}
            foreach ($line in [IO.File]::ReadAllLines($map)) {
                if ($line.StartsWith('@')) {
                    $space = $line.IndexOf(' ')
                    if ($space -gt 0) { $state[$line.Substring(1, $space - 1)] = $line.Substring($space + 1) }
                } else {
                    $parts = $line.Split("`t")
                    if ($parts.Length -eq 5) { $boxes[$parts[0]] = @([int]$parts[1], [int]$parts[2], [int]$parts[3], [int]$parts[4]) }
                }
            }
            if ($state.Count -gt 0) { return @{ State = $state; Boxes = $boxes } }
        } catch {
        }
        Start-Sleep -Milliseconds 100
    }
    throw "the app's description of its window could not be read"
}

function Wait-Until([scriptblock]$condition, [string]$what, [int]$seconds = 30) {
    $until = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $until) {
        if (& $condition) { return $true }
        Start-Sleep -Milliseconds 200
    }
    Expect $false "waited $seconds s for: $what"
    return $false
}

# Waits until the app has nothing left to do and has drawn it.
function Settle([int]$seconds = 60) {
    Start-Sleep -Milliseconds 400
    Wait-Until { (Read-Map).State['busy'] -eq '0' } 'the app to finish its work' $seconds | Out-Null
    Start-Sleep -Milliseconds 400
}

function Box([string]$id) {
    $found = (Read-Map).Boxes[$id]
    if (-not $found) { throw "the app shows no control named $id" }
    return $found
}

function Move-To([int]$x, [int]$y) {
    [Native]::SetCursorPos($x, $y) | Out-Null
    [Native]::mouse_event(0x0001, 0, 0, 0, [UIntPtr]::Zero)
    Start-Sleep -Milliseconds 80
}

function Press-Mouse { [Native]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 80 }
function Release-Mouse { [Native]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 120 }

# Clicks a control, at a point given as fractions of its width and height.
function Click([string]$id, [double]$fx = 0.5, [double]$fy = 0.5) {
    $b = Box $id
    Move-To ([int]($b[0] + $b[2] * $fx)) ([int]($b[1] + $b[3] * $fy))
    Press-Mouse
    Release-Mouse
    Start-Sleep -Milliseconds 300
}

# Drags inside a control from one point to another, in small steps.
function Drag([string]$id, [double]$fromX, [double]$toX, [double]$fromY = 0.5, [double]$toY = 0.5) {
    $b = Box $id
    $x0 = $b[0] + $b[2] * $fromX; $x1 = $b[0] + $b[2] * $toX
    $y0 = $b[1] + $b[3] * $fromY; $y1 = $b[1] + $b[3] * $toY
    Move-To ([int]$x0) ([int]$y0)
    Press-Mouse
    for ($step = 1; $step -le 8; $step++) {
        Move-To ([int]($x0 + ($x1 - $x0) * $step / 8)) ([int]($y0 + ($y1 - $y0) * $step / 8))
    }
    Release-Mouse
    Start-Sleep -Milliseconds 300
}

# Turns the wheel over the inspector until a control is in view at its full height.
function Reveal([string]$id, [int]$height) {
    for ($try = 0; $try -lt 30; $try++) {
        $boxes = (Read-Map).Boxes
        if ($boxes[$id] -and $boxes[$id][3] -ge $height) { return }
        $anchor = $boxes['tab.Grade']
        Move-To ([int]($anchor[0] + 40)) ([int]($anchor[1] + 200))
        [Native]::mouse_event(0x0800, 0, 0, -120, [UIntPtr]::Zero)
        Start-Sleep -Milliseconds 250
    }
    throw "the control $id did not come into view"
}

function Key([byte]$key, [byte[]]$with = @()) {
    foreach ($held in $with) { [Native]::keybd_event($held, 0, 0, [UIntPtr]::Zero) }
    [Native]::keybd_event($key, 0, 0, [UIntPtr]::Zero)
    Start-Sleep -Milliseconds 60
    [Native]::keybd_event($key, 0, 2, [UIntPtr]::Zero)
    foreach ($held in $with) { [Native]::keybd_event($held, 0, 2, [UIntPtr]::Zero) }
    Start-Sleep -Milliseconds 200
}

$VK = @{ Enter = 0x0D; Escape = 0x1B; Down = 0x28; Control = 0x11; Shift = 0x10; Alt = 0x12; Z = 0x5A; F4 = 0x73; F11 = 0x7A; Backslash = 0xDC
         Space = 0x20; Left = 0x25; Right = 0x27; I = 0x49; O = 0x4F }

$shots = 0
function Shot([string]$name) {
    $script:shots++
    $screen = [System.Windows.Forms.SystemInformation]::VirtualScreen
    $bitmap = New-Object System.Drawing.Bitmap $screen.Width, $screen.Height
    $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
    $graphics.CopyFromScreen($screen.Left, $screen.Top, 0, 0, $bitmap.Size)
    $path = Join-Path $Out ('{0:d2}-{1}.png' -f $script:shots, $name)
    $bitmap.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
    $graphics.Dispose()
    $bitmap.Dispose()
    Write-Host "shot: $path"
}

# The grade the app has saved for a file, from its library.
function Saved-Grade([string]$file) {
    $path = Join-Path $library 'grades.json'
    if (-not (Test-Path $path)) { return $null }
    $all = Get-Content -Raw $path | ConvertFrom-Json
    foreach ($entry in $all.PSObject.Properties) {
        if ($entry.Name.EndsWith($file)) { return $entry.Value }
    }
    return $null
}

# --- Sample files, and the app ------------------------------------------------------

# Runs the app for one of its jobs that need no window, and waits for it to end. What
# it says goes to the build's log; the app's own log for the window is left alone.
function Run-Tool([string[]]$arguments, [int]$seconds = 180) {
    $said = Join-Path $work 'tool-said.txt'
    $complained = Join-Path $work 'tool-complained.txt'
    $keptLog = $env:EVS_LOG
    $keptMap = $env:EVS_UI_MAP
    $env:EVS_LOG = $null
    $env:EVS_UI_MAP = $null
    try {
        $quoted = $arguments | ForEach-Object { if ($_ -match '\s') { "`"$_`"" } else { $_ } }
        $tool = Start-Process -FilePath $App -ArgumentList $quoted -PassThru -NoNewWindow `
            -RedirectStandardOutput $said -RedirectStandardError $complained
        $tool.Handle | Out-Null
        $ended = $tool.WaitForExit($seconds * 1000)
        if (-not $ended) { $tool.Kill() }
        $code = if ($ended) { $tool.ExitCode } else { 'none: stopped after ' + $seconds + ' s' }
        $errors = if (Test-Path $complained) { (Get-Content $complained) -join ' | ' } else { '' }
        Write-Host "tool: $($arguments[0]) ended with $code $errors"
        return ($ended -and $tool.ExitCode -eq 0)
    } finally {
        $env:EVS_LOG = $keptLog
        $env:EVS_UI_MAP = $keptMap
    }
}

Run-Tool @('--samples', $samples) | Out-Null
$raw = Join-Path $samples 'sample-d300.nef'
$photo = Join-Path $samples 'sample-photo.png'
$clip = Join-Path $samples 'sample-clip.mov'
Wait-Until { (Test-Path $raw) -and (Test-Path $photo) } 'the sample files to be written' 120 | Out-Null
Expect ((Test-Path $raw) -and (Test-Path $photo)) 'the app wrote its sample files'
# A build without FFmpeg has no video, and says so; the one that is given out has it.
$hasVideo = Test-Path $clip
Expect $hasVideo 'the app wrote its sample clip: this build has video'

# What a movie holds, as the app itself reads it.
function Describe([string]$movie) {
    $into = Join-Path $work ('described-' + [IO.Path]::GetFileNameWithoutExtension($movie) + '.txt')
    Remove-Item $into -ErrorAction SilentlyContinue
    Run-Tool @('--describe', $movie, $into) | Out-Null
    $found = @{}
    if (Test-Path $into) {
        foreach ($line in Get-Content $into) {
            $space = $line.IndexOf(' ')
            if ($space -gt 0) { $found[$line.Substring(0, $space)] = $line.Substring($space + 1) }
        }
    }
    return $found
}

if ($hasVideo) {
    # Playing without a window first: what the player does, in numbers.
    $played = Join-Path $work 'played.txt'
    $ran = Run-Tool @('--play', $clip, $played)
    $report = if (Test-Path $played) { (Get-Content $played) -join '; ' } else { 'nothing' }
    Expect ($ran -and $report -match 'played \d+ frames' -and $report -notmatch 'problem' -and $report -match 'played to the end True' -and $report -match 'closed') `
        "the player plays the sample clip without a window ($report)"
    Note 'Windows player' $report
}

$env:EVS_LIBRARY = $library
$env:EVS_UI_MAP = $map
$env:EVS_LOG = $log
$opened = @("`"$raw`"", "`"$photo`"")
if ($hasVideo) { $opened += "`"$clip`"" }
$process = Start-Process -FilePath $App -ArgumentList $opened -PassThru
try {
    if (-not (Wait-Until { Test-Path $map } 'the app to open its window' 90)) { throw 'the app did not start' }
    Settle 120
    Shot 'raw-opened'
    $state = (Read-Map).State
    Expect ($state['selected'] -eq 'sample-d300.nef') "the raw file is on show (the app says: $($state['selected']))"
    Expect ($state['files'] -eq "$($opened.Count)") "all the files are in the list (the app says: $($state['files']))"
    Note 'Windows app' "opened $($state['files']) files; drawing the picture took $($state['render']) s; $(Get-Content $log -TotalCount 1)"

    # A click on the picture brings the window to the front, whatever started it.
    Click 'viewer' 0.5 0.9

    # --- The Picture Control ---------------------------------------------------------
    # Its menu is Windows' own: Monochrome is the sixth entry.
    Click 'input.picture'
    Shot 'picture-menu'
    for ($i = 0; $i -lt 6; $i++) { Key $VK.Down }
    Key $VK.Enter
    Settle
    Wait-Until { (Saved-Grade 'sample-d300.nef') -ne $null } 'the grade to be saved' 20 | Out-Null
    $grade = Saved-Grade 'sample-d300.nef'
    Expect ($grade.input.pictureControl -eq 'monochrome' -and $grade.input.profile -eq 5) `
        "after choosing Monochrome the saved grade has profile $($grade.input.profile), Picture Control $($grade.input.pictureControl)"
    Note 'Windows app: Nikon D300 raw file' "after choosing Monochrome in the menu the saved grade has profile $($grade.input.profile), Picture Control $($grade.input.pictureControl)"
    Shot 'monochrome'

    # --- A slider, and Undo ----------------------------------------------------------
    Drag 'light.exposure' 0.5 0.8
    Settle
    Start-Sleep -Seconds 2
    $exposure = (Saved-Grade 'sample-d300.nef').basic.exposure
    Expect ($exposure -gt 1) "dragging Exposure to the right set it to $exposure"
    Shot 'exposure'
    Key $VK.Z @($VK.Control)
    Settle
    Start-Sleep -Seconds 2
    $after = (Saved-Grade 'sample-d300.nef').basic.exposure
    Expect ($after -eq 0) "Ctrl+Z took the exposure back to $after"
    Note 'Windows app: slider and Undo' "Exposure dragged to $exposure, back to $after with Ctrl+Z"

    # --- The other file, a colour wheel, the original ----------------------------------
    Click 'file.sample-photo.png' 0.5 0.3
    Settle
    $state = (Read-Map).State
    Expect ($state['selected'] -eq 'sample-photo.png') "a click in the list shows the photo (the app says: $($state['selected']))"
    Drag 'light.contrast' 0.5 0.75
    Reveal 'wheels.midtones' 86
    Drag 'wheels.midtones' 0.5 0.8 0.5 0.3
    Settle
    Start-Sleep -Seconds 2
    $grade = Saved-Grade 'sample-photo.png'
    Expect ($grade.basic.contrast -gt 20) "dragging Contrast set it to $($grade.basic.contrast)"
    Expect ($grade.wheels.midtones.x -gt 0.1 -and $grade.wheels.midtones.y -gt 0.05) `
        "dragging the Midtones wheel set it to $($grade.wheels.midtones.x), $($grade.wheels.midtones.y)"
    Shot 'photo-graded'
    Click 'original'
    Settle
    Shot 'photo-original'
    Click 'original'
    Settle

    # --- Effects ---------------------------------------------------------------------
    Click 'tab.Effects'
    Settle
    Click 'vignette.on'
    Click 'glow.on'
    Click 'blur.on'
    Settle
    # The centre of the blur is a handle on the picture.
    Drag 'handle.blur' 0.5 -6.0 0.5 -3.0
    Settle
    Start-Sleep -Seconds 2
    $grade = Saved-Grade 'sample-photo.png'
    Expect ($grade.vignette.amount -ne 0 -and $grade.glow.amount -gt 0 -and $grade.blur.amount -gt 0) `
        "the switches turned on Vignette ($($grade.vignette.amount)), Glow ($($grade.glow.amount)) and Blur ($($grade.blur.amount))"
    Expect ($grade.blur.centerX -lt 0.45 -and $grade.blur.centerY -lt 0.45) `
        "dragging the ring on the picture moved the blur's centre to $($grade.blur.centerX), $($grade.blur.centerY)"
    Shot 'effects'
    Click 'blur.on'
    Settle
    Note 'Windows app: effects' "Vignette $($grade.vignette.amount), Glow $($grade.glow.amount), Blur $($grade.blur.amount) with its centre dragged to $([math]::Round($grade.blur.centerX, 2)), $([math]::Round($grade.blur.centerY, 2))"

    # --- A mask ----------------------------------------------------------------------
    Click 'tab.Masks'
    Settle
    # Its menu is Windows' own: Radial is the first entry.
    Click 'masks.add'
    Key $VK.Down
    Key $VK.Enter
    Settle
    Reveal 'mask.exposure' 16
    Drag 'mask.exposure' 0.5 0.15
    Drag 'handle.center' 0.5 5.0 0.5 3.0
    Settle
    Start-Sleep -Seconds 2
    $grade = Saved-Grade 'sample-photo.png'
    $mask = @($grade.masks)[0]
    Expect (@($grade.masks).Count -eq 1 -and $mask.shape -eq 'radial') "Add, Radial made a mask (masks: $(@($grade.masks).Count), shape $($mask.shape))"
    Expect ($mask.exposure -lt -1) "dragging the mask's Exposure to the left set it to $($mask.exposure)"
    Expect ($mask.centerX -gt 0.55 -and $mask.centerY -gt 0.55) "dragging the mask on the picture moved it to $($mask.centerX), $($mask.centerY)"
    Shot 'mask'
    Note 'Windows app: masks' "a radial mask with exposure $($mask.exposure), dragged on the picture to $([math]::Round($mask.centerX, 2)), $([math]::Round($mask.centerY, 2))"
    Click 'tab.Grade'
    Settle

    # --- Focus mode ------------------------------------------------------------------
    Key $VK.F11
    Settle
    Expect ((Read-Map).State['focus'] -eq '1') 'F11 gives the picture the whole screen'
    $whole = Box 'viewer'
    Move-To ($whole[0] + [int]($whole[2] / 2)) ($whole[1] + [int]($whole[3] / 2))
    Settle
    Shot 'focus'
    Move-To ($whole[0] + $whole[2] - 1) ($whole[1] + [int]($whole[3] / 2))
    Settle
    Expect ($null -ne (Read-Map).Boxes['tab.Grade']) 'in focus mode the controls come in at the right edge'
    Shot 'focus-controls'
    Move-To ($whole[0] + [int]($whole[2] / 2)) ($whole[1] + [int]($whole[3] / 2))
    Settle
    Expect ($null -eq (Read-Map).Boxes['tab.Grade']) 'and go again when the pointer is back on the picture'
    Key $VK.Escape
    Settle
    Expect ((Read-Map).State['focus'] -eq '0') 'Esc leaves focus mode'
    Note 'Windows app: focus mode' "the picture fills a screen of $($whole[2]) x $($whole[3]); the controls come in at the edge"

    # --- Export ----------------------------------------------------------------------
    Click 'export'
    Settle
    Expect ((Read-Map).State['panel'] -eq 'export') 'the Export button opens the export panel'
    Shot 'export-panel'
    Click 'export.go'
    Start-Sleep -Seconds 3
    Shot 'save-dialog'
    $exported = Join-Path $work 'exported.jpg'
    [System.Windows.Forms.SendKeys]::SendWait($exported)
    Start-Sleep -Milliseconds 500
    Key $VK.Enter
    Wait-Until { Test-Path $exported } 'the exported file to appear' 60 | Out-Null
    Settle
    $size = if (Test-Path $exported) { (Get-Item $exported).Length } else { 0 }
    Expect ($size -gt 20000) "the export through the interface wrote exported.jpg, $size bytes"
    Note 'Windows app: export through the interface' "exported.jpg written, $size bytes; the app says: $((Read-Map).State['toast'])"
    Shot 'exported'

    # --- A clip ----------------------------------------------------------------------
    if ($hasVideo) {
        Click 'file.sample-clip.mov' 0.5 0.3
        Settle
        $state = (Read-Map).State
        Expect ($state['selected'] -eq 'sample-clip.mov' -and $state['video'] -eq '1') "a click in the list shows the clip (the app says: $($state['selected']))"
        Expect ([double]$state['duration'] -gt 3.9 -and [double]$state['frame-time'] -eq 0) `
            "the clip is $($state['duration']) s long and shows its first frame (at $($state['frame-time']))"
        Shot 'clip'

        # Space plays, and the time runs; Space again stops it on a frame.
        Click 'viewer' 0.5 0.5
        Key $VK.Space
        Start-Sleep -Milliseconds 900
        $running = (Read-Map).State
        Shot 'clip-playing'
        Key $VK.Space
        Settle
        $stopped = (Read-Map).State
        Expect ($running['playing'] -eq '1' -and [double]$running['time'] -gt 0.3) "Space plays the clip (after a second it is at $($running['time']))"
        Expect ($stopped['playing'] -eq '0' -and [double]$stopped['frame-time'] -gt 0.3) "Space stops it, on the frame at $($stopped['frame-time'])"

        # A click on the timeline goes there; the arrows step a frame at a time.
        Click 'transport.scrub' 0.5
        Settle
        $middle = [double](Read-Map).State['frame-time']
        Expect ([math]::Abs($middle - 2.0) -lt 0.15) "a click in the middle of the timeline shows the frame at $middle"
        Key $VK.Right
        Settle
        $next = [double](Read-Map).State['frame-time']
        Key $VK.Left
        Settle
        $back = [double](Read-Map).State['frame-time']
        Expect ([math]::Abs($next - $middle - 1 / 24) -lt 0.002 -and [math]::Abs($back - $middle) -lt 0.002) `
            "the right arrow steps to the frame at $next and the left arrow back to $back"
        Click 'transport.forward'
        Settle
        Expect ([math]::Abs([double](Read-Map).State['frame-time'] - $next) -lt 0.002) 'the button for the next frame does the same'
        Note 'Windows app: a clip' "plays with Space (at $($running['time']) s after a second), stops on a frame, jumps to $middle on the timeline, steps to $next and back to $back"

        # Echo and a change of speed are for clips only.
        Click 'tab.Effects'
        Settle
        Click 'echo.on'
        Settle
        Shot 'clip-echo'
        Reveal 'speed.on' 20
        Click 'speed.on'
        Settle
        Start-Sleep -Seconds 2
        $grade = Saved-Grade 'sample-clip.mov'
        Expect ($grade.echo.amount -gt 0) "the switch turned Echo on ($($grade.echo.amount))"
        Expect ($grade.speed.enabled -eq $true -and $grade.speed.end -gt $grade.speed.start) `
            "the switch gave the clip a stretch that changes speed, from $($grade.speed.start) to $($grade.speed.end)"
        Expect ($null -ne (Read-Map).Boxes['speed.marker.start']) 'the stretch has its markers over the timeline'
        Shot 'clip-speed'

        # Written as a movie, through the panel and Windows' own dialog.
        Click 'export'
        Settle
        Expect ((Read-Map).State['panel'] -eq 'export') 'the Export button opens the export panel for the clip'
        Shot 'clip-export-panel'
        Click 'export.go'
        Start-Sleep -Seconds 3
        $movie = Join-Path $work 'exported-clip'
        [System.Windows.Forms.SendKeys]::SendWait($movie)
        Start-Sleep -Milliseconds 500
        Key $VK.Enter
        # The app says in its log how an export ended, or why it did not start.
        $ended = { (Test-Path $log) -and [bool](Get-Content $log | Where-Object { $_ -like 'export: exported-clip*' -or $_ -like 'export failed*' -or $_ -like 'export cancelled*' -or $_ -like 'problem:*' }) }
        Wait-Until { (Read-Map).State['panel'] -eq 'exporting' -or (& $ended) } 'the export to start' 30 | Out-Null
        $state = (Read-Map).State
        Shot 'clip-exporting'
        Wait-Until $ended 'the movie to be written' 300 | Out-Null
        Settle
        $said = if (Test-Path $log) { (Get-Content $log | Where-Object { $_ -like 'export: exported-clip*' -or $_ -like 'export failed*' -or $_ -like 'export cancelled*' -or $_ -like 'problem:*' } | Select-Object -Last 1) } else { '' }
        $written = @(Get-ChildItem "$movie.*" -ErrorAction SilentlyContinue) | Select-Object -First 1
        Expect ($null -ne $written -and $written.Length -gt 10000 -and $said -like 'export: exported-clip*') `
            "the export through the interface wrote a movie (the app says: $said; while it wrote, the window showed: $($state['panel']) $($state['progress']))"
        if ($null -ne $written -and $written.Length -gt 0) {
            $made = Describe $written.FullName
            # Half speed over a quarter of the clip: the movie is longer than the clip.
            Expect ($made['size'] -eq '640x360' -and [int]$made['frames'] -gt 100 -and [double]$made['seconds'] -gt 4.2) `
                "the movie is $($made['size']), $($made['frames']) frames, $($made['seconds']) s: longer than the clip, which slows down in it"
            Expect ([math]::Abs([double]$made['sound'] - [double]$made['seconds']) -lt 0.2) "its sound is as long as its picture ($($made['sound']) s)"
            Note 'Windows app: a clip exported through the interface' "$($written.Name), $($written.Length) bytes: $($made['size']), $($made['frames']) frames, $($made['seconds']) s, $($made['codec']) $($made['bits']) bit, sound $($made['sound']) s; $said"
        }
        Shot 'clip-exported'
        Click 'tab.Grade'
        Settle
    }

    # --- A preset --------------------------------------------------------------------
    Click 'presets'
    Key $VK.Down
    Key $VK.Enter
    Settle
    Expect ((Read-Map).State['panel'] -eq 'preset') 'Save as Preset asks for a name'
    [System.Windows.Forms.SendKeys]::SendWait('Warm evening')
    Start-Sleep -Milliseconds 500
    Shot 'preset-name'
    Key $VK.Enter
    Settle
    $presets = Join-Path $library 'presets.json'
    $names = if (Test-Path $presets) { (Get-Content -Raw $presets | ConvertFrom-Json) | ForEach-Object { $_.name } } else { @() }
    Expect ($names -contains 'Warm evening') "the preset was saved (presets: $($names -join ', '))"
    Shot 'preset-saved'

    # --- Closing ---------------------------------------------------------------------
    Key $VK.F4 @($VK.Alt)
    $ended = $process.WaitForExit(20000)
    Expect $ended 'Alt+F4 closes the app'
    $session = Join-Path $library 'session.json'
    Expect (Test-Path $session) 'the app remembers which files were open'
} catch {
    Expect $false "the run stopped: $($_.Exception.Message)"
    try { Shot 'stopped' } catch { Write-Host "no screenshot: $($_.Exception.Message)" }
} finally {
    if (-not $process.HasExited) { $process.Kill() }
    if (Test-Path $log) {
        Write-Host '--- the app''s log ---'
        Get-Content $log | Write-Host
    }
}

if ($failures.Count -gt 0) {
    Note 'Windows app' "$($failures.Count) things were not as they should be: $($failures -join '; ')"
    exit 1
}
Note 'Windows app' "worked through its interface with $shots screenshots, everything as it should be"
