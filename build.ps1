param (
    [string]$BoostZipUrl = "https://github.com/boostorg/boost/releases/download/boost-1.93.0/boost-1.93.0-b2-nodocs.zip",
    [string]$BoostZipExtractedName = "boost-1.93.0",
    [string]$AlembicVersion = "1.8.13",
    [string]$PythonRoot = "C:\Program Files\Python311",
    [switch]$SkipBoost,
    [switch]$SkipImath,
    [switch]$SkipAlembic,
    [switch]$SkipPackaging,
    [switch]$SkipInstall,
    [bool]$CleanCC = $true
)

# ============================================================================
# Configuration
# ============================================================================

# --- Sources ---------------------------------------------------------------

$ImathRepoUrl = "https://github.com/AcademySoftwareFoundation/Imath"
# The next commit in the Imath repo causes a PyAlembic build error:
#
#   src/python/config: do not install a cmake file exporting targets for dependent projects #361
#   https://github.com/AcademySoftwareFoundation/Imath/pull/361/commits/e79adb7e9e2876243b67a59828b3651f4e187781
#
# TODO: Remove this pin if resolved the PyImath COMPONENT fix. (AcademySoftwareFoundation/Imath#395)
$ImathCommit = "84f9a674802f6c3197bd478c9b40399f451fecb3"

$AlembicRepoUrl = "https://github.com/alembic/alembic"

# --- Python ----------------------------------------------------------------

$PythonRoot = $PythonRoot -replace "\\", "/" # replace backslashes
$PythonExe = "$PythonRoot/Python.exe"
$PythonInclude = "$PythonRoot/include"
$PythonLibs = "$PythonRoot/libs"
if (!(Test-Path $PythonExe)) {
    throw "Python not found: '$PythonExe'"
}
$PythonVersion = & $PythonExe -c "import sys; print(f'{sys.version_info.major}{sys.version_info.minor}')"        # e.g. 313
$PythonVersionDotted = & $PythonExe -c "import sys; print(f'{sys.version_info.major}.{sys.version_info.minor}')" # e.g. 3.13

# --- Boost -----------------------------------------------------------------

$BoostZipName = $BoostZipUrl.Split("/")[-1]
$BoostZipSha256Url = "$BoostZipUrl.sha256"
$BoostDir = "boost"
$BoostAbsPath = (Join-Path $PWD $BoostDir) -replace "\\", "/"
# BOOST_LIB_VERSION expected in boost/version.hpp, e.g. "boost-1.93.0" -> "1_93"
if ($BoostZipExtractedName -notmatch 'boost-(\d+)\.(\d+)') {
    throw "Cannot read the Boost version from '$BoostZipExtractedName'"
}
$BoostLibVersion = "$($Matches[1])_$($Matches[2])"
$BoostVersionHeader = "$BoostDir/boost/version.hpp"
# Spell out version, includes and libraries explicitly. b2 probes the
# interpreter with an unquoted command line, which fails for paths with
# spaces (e.g. "C:/Program Files/Python313"); without these it then
# silently skips Boost.Python.
$BoostUserConfig = "using python : $PythonVersionDotted : `"$PythonExe`" : `"$PythonInclude`" : `"$PythonLibs`" ;"

# --- Imath -----------------------------------------------------------------

$ImathDir = "Imath"
$ImathBuildDir = "$ImathDir/build"
$ImathAbsPath = (Join-Path $PWD "$ImathDir/_installed") -replace "\\", "/"

# --- Alembic ---------------------------------------------------------------

$AlembicDir = "alembic"
$AlembicBuildDir = "$AlembicDir/build"
$PyAlembicCMake = "$AlembicDir/python/PyAlembic/CMakeLists.txt"

# --- Output ----------------------------------------------------------------

$WheelGlob = "dist\*.whl"

# ============================================================================
# Helpers
# ============================================================================

# Run a native command and stop the build if it fails.
# Native commands do not raise PowerShell errors on a non-zero exit code,
# so without this check a failed step would go unnoticed.
function Invoke-Native {
    param([string]$Step, [scriptblock]$Command)
    & $Command
    if ($LASTEXITCODE -ne 0) {
        throw "$Step failed (exit code $LASTEXITCODE)"
    }
}

# Verify a file against a published "<hash> *<name>" SHA-256 file.
# Warns and skips the check if the checksum file cannot be downloaded.
function Assert-Sha256 {
    param([string]$File, [string]$Sha256Url)
    try {
        $text = (Invoke-WebRequest -Uri $Sha256Url -UseBasicParsing -ErrorAction Stop).Content
    }
    catch {
        Write-Warning "Could not download '$Sha256Url'; skipping checksum verification."
        return
    }
    if ($text -is [byte[]]) { $text = [Text.Encoding]::ASCII.GetString($text) }
    $expected = ($text -split '\s+')[0]
    $actual = (Get-FileHash -Algorithm SHA256 $File).Hash
    if ($actual -ne $expected) {
        throw "SHA-256 mismatch for '$File': expected $expected, got $actual. Delete the file and try again."
    }
    Write-Output "SHA-256 OK: '$File'"
}

# Refuse to build an already extracted Boost of a different version.
function Assert-BoostVersion {
    param([string]$VersionHeader, [string]$Expected)
    $found = (Select-String -Path $VersionHeader -Pattern '#define BOOST_LIB_VERSION "([^"]+)"').Matches[0].Groups[1].Value
    if ($found -ne $Expected) {
        throw "'$VersionHeader' says Boost $found, but $Expected is requested. Delete the Boost folder and try again."
    }
}

# Refuse to build an existing clone of a different version.
function Assert-GitTag {
    param([string]$RepoDir, [string]$Expected)
    $found = git -C $RepoDir describe --tags --exact-match 2>$null
    if ($found -ne $Expected) {
        throw "The '$RepoDir' folder is not at tag $Expected (found '$found'). Delete the folder and try again."
    }
}

# ============================================================================
# Build steps
# ============================================================================

Write-Output "Start ($(Get-Date))"
Write-Output "PythonRoot: '$PythonRoot' (Python $PythonVersionDotted)"

$ProgressPreference = 'SilentlyContinue'

# Environment variables changed during the build; restored in 'finally'
# even if the build fails.
$origCC = $env:CC
$origCXX = $env:CXX
$origVcpkgEnabled = $env:VcpkgEnabled
$origNoDirExe = $env:NoDefaultCurrentDirectoryInExePath

try {
    # Clear CC/CXX environment variables that may interfere with the build.
    # These are not needed as CMake and Boost detect MSVC automatically.
    if ($CleanCC) {
        $env:CC = $null
        $env:CXX = $null
    }

    # Disable vcpkg's user-wide MSBuild integration ("vcpkg integrate install").
    # Otherwise its include directory is injected into every MSBuild project and
    # an Imath installed by vcpkg can shadow the Imath built here, leading to
    # namespace mismatches (e.g. Imath_3_1 vs Imath_3_2) at link time.
    $env:VcpkgEnabled = "false"

    # Build boost
    if (-Not $SkipBoost) {
        if (!(Test-Path $BoostZipName)) {
            Write-Output "Download: '$BoostZipUrl'"
            Invoke-WebRequest -Uri $BoostZipUrl -OutFile $BoostZipName -ErrorAction Stop
        }
        Assert-Sha256 $BoostZipName $BoostZipSha256Url

        if (!(Test-Path $BoostDir)) {
            Write-Output "Unzip: '$BoostZipName'"
            Expand-Archive -Path $BoostZipName -DestinationPath . -Force -ErrorAction Stop
            Write-Output "Move: '$BoostZipExtractedName' -> '$BoostDir'"
            Move-Item $BoostZipExtractedName $BoostDir -ErrorAction Stop
        }

        Assert-BoostVersion $BoostVersionHeader $BoostLibVersion

        Push-Location $BoostDir
        try {
            # Unset NoDefaultCurrentDirectoryInExePath so that Boost's bootstrap
            # batch files can find each other via relative paths.
            $env:NoDefaultCurrentDirectoryInExePath = $null

            Invoke-Native "Boost bootstrap" { .\bootstrap.bat }
            $BoostUserConfig | Out-File -Encoding ascii user-config.jam
            Invoke-Native "Boost build" { .\b2 -a address-model=64 --variant=release link=shared --with-python --user-config=user-config.jam }
        }
        finally {
            $env:NoDefaultCurrentDirectoryInExePath = $origNoDirExe
            Pop-Location
        }
    }

    # Build imath
    if (-Not $SkipImath) {
        if (!(Test-Path $ImathDir)) {
            Invoke-Native "Imath clone" { git clone $ImathRepoUrl $ImathDir }
        }
        Invoke-Native "Imath checkout" { git -C $ImathDir checkout $ImathCommit }

        Invoke-Native "numpy install" { & $PythonExe -m pip install numpy }

        if (!(Test-Path $ImathBuildDir)) { mkdir $ImathBuildDir | Out-Null }
        Push-Location $ImathBuildDir
        try {
            Invoke-Native "Imath configure" { cmake .. -DPython_EXECUTABLE="$PythonExe" -DPython3_EXECUTABLE="$PythonExe" -DPYTHON=ON -DPYBIND11=OFF -DBoost_ROOT="$BoostAbsPath" -DBoost_NO_BOOST_CMAKE=OFF -DBoost_USE_STATIC_LIBS=OFF -DPYIMATH_BOOST_PY_COMPONENT="python$PythonVersion" -DCMAKE_CXX_FLAGS="/bigobj /DBOOST_ALL_NO_LIB" -DCMAKE_INSTALL_PREFIX="../_installed" }
            Invoke-Native "Imath build" { cmake --build . --config Release }
            Invoke-Native "Imath install" { cmake --install . }
        }
        finally {
            Pop-Location
        }
    }

    # Build alembic
    if (-Not $SkipAlembic) {
        if (!(Test-Path $AlembicDir)) {
            Invoke-Native "Alembic clone" { git clone --depth 1 --branch $AlembicVersion $AlembicRepoUrl $AlembicDir }
        }
        Assert-GitTag $AlembicDir $AlembicVersion

        # Patch: specify versioned Boost python component (e.g. python311) so
        # FindBoost can locate the correct library. Also matches an already
        # patched file, so re-running with another Python version works.
        (Get-Content $PyAlembicCMake) -replace 'COMPONENTS python\d*\)', "COMPONENTS python$PythonVersion)" | Set-Content $PyAlembicCMake

        if (!(Test-Path $AlembicBuildDir)) { mkdir $AlembicBuildDir | Out-Null }
        Push-Location $AlembicBuildDir
        try {
            Invoke-Native "Alembic configure" { cmake .. -DUSE_PYALEMBIC=ON -DUSE_STATIC_BOOST=OFF -DCMAKE_CXX_FLAGS="/wd4251 /DBOOST_ALL_NO_LIB" -DImath_DIR="$ImathAbsPath/lib/cmake/Imath" -DPython_EXECUTABLE="$PythonExe" -DPython3_EXECUTABLE="$PythonExe" -DBoost_ROOT="$BoostAbsPath" -DCMAKE_INSTALL_PREFIX="../_installed" -DALEMBIC_PYTHON_INSTALL_DIR="../_installed/lib/site-packages" }
            Invoke-Native "Alembic build" { cmake --build . --config Release }
            Invoke-Native "Alembic install" { cmake --install . }
        }
        finally {
            Pop-Location
        }
    }

    # Create wheel package
    if (-Not $SkipPackaging) {
        Invoke-Native "Wheel packaging" { & $PythonExe setup.py bdist_wheel }
    }

    # Install wheel package and test the import
    if (-Not $SkipInstall) {
        foreach ($file in (Get-ChildItem -File $WheelGlob)) {
            Invoke-Native "Wheel install" { & $PythonExe -m pip install $file --upgrade --force-reinstall }
        }
        Invoke-Native "Import test" { & $PythonExe -c "import alembic" }
    }
}
finally {
    $env:CC = $origCC
    $env:CXX = $origCXX
    $env:VcpkgEnabled = $origVcpkgEnabled
    $env:NoDefaultCurrentDirectoryInExePath = $origNoDirExe
}

Write-Output "End ($(Get-Date))"
