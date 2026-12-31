# Builds the Windows app for release and puts it, with everything it needs to run on a
# PC that has neither Swift nor Visual Studio, into one folder, and into a zip if asked.
#
#   pwsh Scripts/windows/package.ps1 -Out <folder> [-Zip <file.zip>]
#
# The result is <folder>\EVS Color\EVS Color.exe.
# The app is not signed, so Windows asks before it runs it the first time.
param(
    [Parameter(Mandatory = $true)][string]$Out,
    [string]$Zip = ''
)
$ErrorActionPreference = 'Stop'

swift build -c release --product EVSColorWin
if ($LASTEXITCODE -ne 0) { throw 'the release build failed' }
$bin = (swift build -c release --show-bin-path)
$built = Join-Path $bin 'EVSColorWin.exe'
if (-not (Test-Path $built)) { throw "no program at $built" }

$app = Join-Path $Out 'EVS Color'
if (Test-Path $app) { Remove-Item -Recurse -Force $app }
New-Item -ItemType Directory -Force -Path $app | Out-Null
Copy-Item $built (Join-Path $app 'EVS Color.exe')
# The window's icon, which the app looks for beside itself.
$icon = Join-Path $PSScriptRoot '..\..\Packaging\AppIcon.png'
if (Test-Path $icon) { Copy-Item $icon (Join-Path $app 'Icon.png') }

# Swift's runtime: the libraries the program was built against, from where the
# toolchain keeps them.
$core = Get-Command swiftCore.dll -ErrorAction SilentlyContinue
if (-not $core) { throw 'swiftCore.dll is not on the Path: is Swift installed?' }
$runtime = Split-Path $core.Source
Copy-Item (Join-Path $runtime '*.dll') $app

# Microsoft's C and C++ runtime, which Windows does not always have.
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
$copied = 0
if (Test-Path $vswhere) {
    $studio = & $vswhere -latest -products * -property installationPath
    if ($studio) {
        $redist = Get-ChildItem (Join-Path $studio 'VC\Redist\MSVC') -Directory -ErrorAction SilentlyContinue |
            Where-Object { Test-Path (Join-Path $_.FullName 'x64') } | Sort-Object Name | Select-Object -Last 1
        if ($redist) {
            foreach ($folder in Get-ChildItem (Join-Path $redist.FullName 'x64') -Directory -Filter 'Microsoft.VC*.CRT') {
                Copy-Item (Join-Path $folder.FullName '*.dll') $app
                $copied++
            }
        }
    }
}
if ($copied -eq 0) { Write-Host '::warning title=Windows package::Microsoft''s C++ runtime was not found; the package leaves it to the PC' }

# FFmpeg's libraries, where the app was built with them (EVS_FFMPEG names the folder
# they were built into), and the terms they are given out under.
$video = 'This build has no video: it was made without FFmpeg.'
if ($env:EVS_FFMPEG -and (Test-Path (Join-Path $env:EVS_FFMPEG 'bin'))) {
    # Everything in that folder: FFmpeg's five libraries, and what they were built with.
    $libraries = Get-ChildItem (Join-Path $env:EVS_FFMPEG 'bin') -Filter '*.dll'
    $own = $libraries | Where-Object { $_.Name -match '^(avformat|avcodec|avutil|swscale|swresample)-\d+\.dll$' }
    if ($own.Count -lt 5) { throw "FFmpeg's libraries are not all in $env:EVS_FFMPEG\bin" }
    $libraries | Copy-Item -Destination $app
    $terms = Join-Path $env:EVS_FFMPEG 'share\ffmpeg\copyright'
    if (-not (Test-Path $terms) -or -not (Select-String -Path $terms -Pattern 'GNU LESSER GENERAL PUBLIC LICENSE' -Quiet)) {
        throw "This FFmpeg was not built under the LGPL, so the app cannot be given out with it (see $terms)"
    }
    # The terms of each of them, as vcpkg keeps them.
    $licenses = Join-Path $app 'Licenses'
    New-Item -ItemType Directory -Force -Path $licenses | Out-Null
    foreach ($port in Get-ChildItem (Join-Path $env:EVS_FFMPEG 'share') -Directory) {
        $text = Join-Path $port.FullName 'copyright'
        if (Test-Path $text) { Copy-Item $text (Join-Path $licenses "$($port.Name).txt") }
    }
    $video = @'
Video is read and written with the libraries of FFmpeg (ffmpeg.org): the files named
avformat, avcodec, avutil, swscale and swresample in this folder. They are used under
the GNU Lesser General Public License, version 2.1 or later (Licenses\ffmpeg.txt), were
built from FFmpeg's unchanged source with vcpkg (github.com/microsoft/vcpkg, port
"ffmpeg", see Scripts\windows\ffmpeg.ps1 in the app's source), and may be replaced by
a build of your own. The folder Licenses has the terms of what else they were built with.
'@
}

@"
EVS Color for Windows

Start "EVS Color.exe". Keep it together with the other files in this folder: they are
the libraries it runs with.

The app is not signed. The first time, Windows may say it protected your PC: choose
"More info" and then "Run anyway".

Grades, presets and LUTs are kept in your user folder under AppData, not here, so a
newer version of this folder can simply replace this one.

The other libraries are the runtime of the Swift language (swift.org, Apache License
2.0 with Runtime Library Exception) and Microsoft's Visual C++ runtime.

$video
"@ | Out-File -FilePath (Join-Path $app 'README.txt') -Encoding utf8

# The folder has to run where Swift was never installed: started here with nothing but
# Windows itself on the Path, it writes its sample files. A missing library would stop it
# with a message on the screen, so it is given a minute and no more.
$check = Join-Path ([System.IO.Path]::GetTempPath()) ('evs-package-' + [guid]::NewGuid().ToString('N'))
$before = $env:Path
$env:Path = "$env:SystemRoot\System32;$env:SystemRoot"
try {
    $run = Start-Process -FilePath (Join-Path $app 'EVS Color.exe') -ArgumentList '--samples', "`"$check`"" -PassThru
    $null = $run.Handle
    $ended = $run.WaitForExit(60000)
    if (-not $ended) { $run.Kill() }
} finally {
    $env:Path = $before
}
$wrote = (Test-Path (Join-Path $check 'sample-d300.nef')) -and (Test-Path (Join-Path $check 'sample-photo.png'))
if (-not $ended -or -not $wrote) {
    throw "the packaged app did not run on its own: ended $ended, exit code $($run.ExitCode), sample files written $wrote"
}
Remove-Item -Recurse -Force $check

$files = (Get-ChildItem $app).Count
$megabytes = [math]::Round(((Get-ChildItem $app | Measure-Object -Property Length -Sum).Sum) / 1MB, 1)
Write-Host "::notice title=Windows package::EVS Color for Windows: $files files, $megabytes MB; it runs with nothing but Windows on the Path"
if ($Zip) {
    if (Test-Path $Zip) { Remove-Item -Force $Zip }
    Compress-Archive -Path $app -DestinationPath $Zip
    Write-Host "zip: $Zip, $([math]::Round((Get-Item $Zip).Length / 1MB, 1)) MB"
}
