# Builds FFmpeg's libraries for the Windows app with vcpkg, and tells the build where
# they are.
#
#   pwsh -File Scripts\windows\ffmpeg.ps1 [-Vcpkg C:\vcpkg]
#
# The libraries are built from FFmpeg's own source without anything under the GPL, as
# libraries of their own (DLLs), so the app may be given out with them under the LGPL.
# The encoders of graphics cards (NVIDIA, AMD, Intel) are asked for because Windows'
# own encoders write eight bits a sample only: 10-bit HEVC needs one of them. Should
# one of those not build, the libraries are built without them.
#
# Afterwards EVS_FFMPEG names the folder with include, lib and bin. On GitHub's machines
# that is passed on to the steps that follow; elsewhere the script prints what to set.
param(
    [string]$Vcpkg = $env:VCPKG_INSTALLATION_ROOT
)

$ErrorActionPreference = 'Stop'

if (-not $Vcpkg -or -not (Test-Path (Join-Path $Vcpkg 'vcpkg.exe'))) {
    throw 'vcpkg was not found: give its folder with -Vcpkg (github.com/microsoft/vcpkg)'
}
$exe = Join-Path $Vcpkg 'vcpkg.exe'
# Release only: the app does not use FFmpeg's debug build, and building it takes as long again.
$triplet = 'x64-windows-release'
$base = 'core,avcodec,avformat,swresample,swscale'
$cards = 'nvcodec,amf,qsv'

& $exe install "ffmpeg[$base,$cards]:$triplet" --no-print-usage
$withCards = $LASTEXITCODE -eq 0
if (-not $withCards) {
    Write-Host "::warning title=FFmpeg windows::it did not build with the graphics cards' encoders ($cards); building without them"
    & $exe install "ffmpeg[$base]:$triplet" --no-print-usage
    if ($LASTEXITCODE -ne 0) { throw 'FFmpeg could not be built' }
}

$installed = Join-Path $Vcpkg "installed\$triplet"
foreach ($needed in 'include\libavformat\avformat.h', 'lib\avformat.lib', 'lib\avcodec.lib', 'lib\swscale.lib', 'lib\swresample.lib', 'lib\avutil.lib') {
    if (-not (Test-Path (Join-Path $installed $needed))) { throw "FFmpeg was built, but $needed is not in $installed" }
}
# The terms: the build has to be one that may be given out with the app.
$terms = Join-Path $installed 'share\ffmpeg\copyright'
if (-not (Test-Path $terms) -or -not (Select-String -Path $terms -Pattern 'GNU LESSER GENERAL PUBLIC LICENSE' -Quiet)) {
    throw "FFmpeg was not built under the LGPL (see $terms)"
}

# The library itself, not the tools that were built along with it.
$listed = (& $exe list ffmpeg | Where-Object { $_ -match '^ffmpeg(\[[^\]]*\])?:' } | Select-Object -First 1) -replace '\s+', ' '
$cardsNote = if ($withCards) { "with the graphics cards' encoders" } else { "without the graphics cards' encoders" }
if ($env:GITHUB_ENV) {
    "EVS_FFMPEG=$installed" | Out-File -FilePath $env:GITHUB_ENV -Encoding utf8 -Append
    # The tests find the libraries through the Path.
    Join-Path $installed 'bin' | Out-File -FilePath $env:GITHUB_PATH -Encoding utf8 -Append
    Write-Host "::notice title=FFmpeg windows::$listed, $cardsNote, under the LGPL"
} else {
    Write-Host "$listed, $cardsNote"
    Write-Host "Before building the app:  `$env:EVS_FFMPEG = '$installed'"
    Write-Host "Before running its tests: `$env:Path = '$installed\bin;' + `$env:Path"
}
