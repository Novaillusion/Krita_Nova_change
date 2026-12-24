# Krita Nova: downloads KDE's prebuilt libraries for the Windows and Android
# builds on your own PC and packs them for the "build-deps" release of the
# GitHub repo. KDE's server refuses GitHub's build machines (error 403), the
# builds then take the libraries from that release (build/nova_deps.py).
#
# Needs only what Windows 10/11 has (PowerShell, curl.exe, tar.exe).
#   powershell -ExecutionPolicy Bypass -File get-kde-deps.ps1
# It can be stopped and started again: finished packages are kept.
param(
    [string]$WorkDir = (Join-Path $HOME 'krita-nova-deps'),
    [string]$Server = 'https://invent.kde.org',
    [string]$Curl = 'curl.exe',
    [string]$Tar = 'tar.exe',
    [long]$MaxGroupBytes = 1500MB,
    [switch]$NoBrowser
)
$ErrorActionPreference = 'Stop'

$platforms = @(
    @{ Name = 'windows'; Project = 'teams/ci-artifacts/krita-windows'; Packages = @("ext_boost","ext_brotli","ext_dlfcn_win32","ext_drmingw","ext_eigen3","ext_exiv2","ext_expat","ext_extra_cmake_modules","ext_ffmpeg","ext_fftw3","ext_flac","ext_fontconfig","ext_freetype","ext_fribidi","ext_gettext","ext_giflib","ext_googleangle","ext_gperf","ext_gsl","ext_highway","ext_iconv","ext_icoutils","ext_icu","ext_imath","ext_immer","ext_jpeg","ext_jpegxl","ext_json_c","ext_karchive","ext_kcompletion","ext_kconfig","ext_kcoreaddons","ext_kdcraw","ext_kguiaddons","ext_ki18n","ext_kimageformats","ext_kitemmodels","ext_kitemviews","ext_kwidgetsaddons","ext_kwindowsystem","ext_lager","ext_lame","ext_lcms2","ext_libaom","ext_libde265","ext_libheif","ext_libogg","ext_libraw","ext_libtheora","ext_libvorbis","ext_libx265","ext_libx265_10bit","ext_libx265_12bit","ext_lzma","ext_mlt","ext_mypaint","ext_ocio","ext_openexr","ext_openh264","ext_openjpeg","ext_openssl","ext_opus","ext_patch","ext_pkgconfig","ext_png","ext_poppler","ext_pyqt-builder","ext_pyqt5","ext_pyqt5-sip","ext_python","ext_qt","ext_quazip","ext_sdl2","ext_seexpr","ext_sip","ext_tiff","ext_unibreak","ext_vpl","ext_vpx","ext_webp","ext_xsimd","ext_zlib","ext_zug") },
    @{ Name = 'android-arm64-v8a'; Project = 'teams/ci-artifacts/krita-android-arm64-v8a'; Packages = @("ext_boost","ext_brotli","ext_eigen3","ext_exiv2","ext_expat","ext_extra_cmake_modules","ext_ffmpeg","ext_fftw3","ext_flac","ext_fontconfig","ext_freetype","ext_fribidi","ext_gettext","ext_giflib","ext_gsl","ext_highway","ext_icu","ext_imath","ext_immer","ext_jpeg","ext_jpegxl","ext_json_c","ext_karchive","ext_kcompletion","ext_kconfig","ext_kcoreaddons","ext_kguiaddons","ext_ki18n","ext_kimageformats","ext_kitemmodels","ext_kitemviews","ext_kwidgetsaddons","ext_kwindowsystem","ext_lager","ext_lame","ext_lcms2","ext_libaom","ext_libintl-lite","ext_libogg","ext_libtheora","ext_libunwindstack-ndk","ext_libvorbis","ext_mlt","ext_mypaint","ext_openexr","ext_openh264","ext_openjpeg","ext_openssl","ext_opus","ext_png","ext_qt","ext_quazip","ext_sdl2","ext_seexpr","ext_tiff","ext_unibreak","ext_vpx","ext_webp","ext_xsimd","ext_zlib","ext_zug") }
)

function Get-Url([string]$Url, [string]$OutFile) {
    & $Curl -fsSL --retry 5 --retry-delay 5 --connect-timeout 30 -o $OutFile $Url
    if ($LASTEXITCODE -ne 0) { throw "Download failed (curl error $LASTEXITCODE): $Url" }
}

function Get-Json([string]$Url) {
    $tmp = Join-Path $WorkDir 'answer.json'
    Get-Url $Url $tmp
    return (Get-Content -Raw -Encoding UTF8 $tmp | ConvertFrom-Json)
}

function Test-Package($Dir, $File, [string]$Sha) {
    $path = Join-Path $Dir "$File.tar"
    return ((Test-Path $path) -and (Test-Path (Join-Path $Dir "$File.json")) -and
            ((Get-FileHash -Algorithm SHA256 $path).Hash -eq $Sha))
}

New-Item -ItemType Directory -Force $WorkDir | Out-Null
$outDir = Join-Path $WorkDir 'upload'
if (Test-Path $outDir) { Remove-Item -Recurse -Force $outDir }
New-Item -ItemType Directory -Force $outDir | Out-Null

foreach ($platform in $platforms) {
    Write-Host ""
    Write-Host "=== $($platform.Name) ===" -ForegroundColor Cyan
    $dir = Join-Path $WorkDir $platform.Name
    New-Item -ItemType Directory -Force $dir | Out-Null
    $api = "$Server/api/v4/projects/" + $platform.Project.Replace('/', '%2F')

    # the newest "master" version of every package, like KDE's own tools choose
    Write-Host 'Reading the package list...'
    $newest = @{}
    for ($page = 1; ; $page++) {
        $entries = @(Get-Json "$api/packages?per_page=100&page=$page")
        # Windows PowerShell can hand over the whole list as one item
        if ($entries.Count -eq 1 -and $entries[0] -is [array]) { $entries = @($entries[0]) }
        foreach ($entry in $entries) {
            if ("$($entry.version)" -match '^master-(\d+)$') {
                $stamp = [long]$Matches[1]
                if (-not $newest.ContainsKey($entry.name) -or $stamp -gt $newest[$entry.name].Stamp) {
                    $newest[$entry.name] = @{ Stamp = $stamp; Id = $entry.id; Version = $entry.version }
                }
            }
        }
        if ($entries.Count -lt 100) { break }
    }

    $queue = New-Object System.Collections.Queue
    $known = @{}
    foreach ($name in $platform.Packages) { $queue.Enqueue($name); $known[$name] = $true }
    $done = 0
    $files = @()
    while ($queue.Count -gt 0) {
        $name = $queue.Dequeue()
        $done++
        if (-not $newest.ContainsKey($name)) { throw "KDE has no package $name for $($platform.Name)" }
        $package = $newest[$name]
        $file = "$name-master"

        $list = @(Get-Json "$api/packages/$($package.Id)/package_files?per_page=100")
        if ($list.Count -eq 1 -and $list[0] -is [array]) { $list = @($list[0]) }
        $sha = ''
        foreach ($item in $list) { if ($item.file_name -eq 'archive.tar') { $sha = $item.file_sha256 } }
        if (-not $sha) { throw "No checksum for $name" }

        if (Test-Package $dir $file $sha) {
            Write-Host ("[{0}/{1}] {2}: already here" -f $done, $known.Count, $name)
        } else {
            Write-Host ("[{0}/{1}] {2}" -f $done, $known.Count, $name)
            $base = "$api/packages/generic/$name/$($package.Version)"
            Get-Url "$base/metadata.json" (Join-Path $dir "$file.json")
            Get-Url "$base/archive.tar" (Join-Path $dir "$file.tar")
            if (-not (Test-Package $dir $file $sha)) { throw "$name was damaged on the way, start the script again" }
            Start-Sleep -Milliseconds 300
        }
        $files += $file

        # libraries that this one needs
        $meta = Get-Content -Raw -Encoding UTF8 (Join-Path $dir "$file.json") | ConvertFrom-Json
        if ($meta.dependencies) {
            foreach ($dep in $meta.dependencies.PSObject.Properties) {
                if (-not $known.ContainsKey($dep.Name)) { $known[$dep.Name] = $true; $queue.Enqueue($dep.Name) }
            }
        }
    }

    # GitHub takes files up to 2 GB: several archives
    Write-Host 'Packing (this takes a while)...'
    $groups = New-Object System.Collections.ArrayList
    $current = @(); $size = [long]0
    foreach ($file in $files) {
        $bytes = (Get-Item (Join-Path $dir "$file.tar")).Length
        if ($current.Count -gt 0 -and $size + $bytes -gt $MaxGroupBytes) {
            [void]$groups.Add($current); $current = @(); $size = [long]0
        }
        $current += "$file.tar"; $current += "$file.json"; $size += $bytes
    }
    if ($current.Count -gt 0) { [void]$groups.Add($current) }
    for ($i = 0; $i -lt $groups.Count; $i++) {
        $archive = Join-Path $outDir ("deps-{0}-{1}of{2}.tar.gz" -f $platform.Name, ($i + 1), $groups.Count)
        $members = $groups[$i]
        & $Tar -czf $archive -C $dir @members
        if ($LASTEXITCODE -ne 0) { throw "tar failed: $archive" }
        $length = (Get-Item $archive).Length
        if ($length -ge 2GB) { throw "$archive is over 2 GB, tell Claude" }
        Write-Host ("  {0}  {1:N0} MB" -f (Split-Path -Leaf $archive), ($length / 1MB))
    }
}

Write-Host ""
Write-Host "DONE. Upload every file of this folder to the GitHub release:" -ForegroundColor Green
Write-Host "  $outDir"
if (-not $NoBrowser) {
    Start-Process $outDir
    Start-Process 'https://github.com/Novaillusion/Krita_Nova_change/releases/new?tag=build-deps&title=Build+dependencies&prerelease=1'
}
