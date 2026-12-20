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

# --- Sources ---

$ImathRepoUrl = "https://github.com/AcademySoftwareFoundation/Imath"
# Pinned to the commit just before Imath#361, which breaks the PyAlembic build.
# TODO: Unpin once Imath#395 is resolved.
# - Imath#361 src/python/config: do not install a cmake file exporting targets for dependent projects
#   https://github.com/AcademySoftwareFoundation/Imath/pull/361/commits/e79adb7e9e2876243b67a59828b3651f4e187781
# - Imath#395 Alembic Windows compilation Python3.9.10 called with non-existent target "Imath::PyImath_Python3_9".
#   https://github.com/AcademySoftwareFoundation/Imath/issues/395
$ImathCommit = "84f9a674802f6c3197bd478c9b40399f451fecb3"

$AlembicRepoUrl = "https://github.com/alembic/alembic"

# --- Python ---

$PythonRoot = $PythonRoot -replace "\\", "/" # CMake and b2 expect forward slashes
$PythonExe = "$PythonRoot/Python.exe"
$PythonInclude = "$PythonRoot/include"
$PythonLibs = "$PythonRoot/libs"
if (Test-Path "$PythonRoot/pyvenv.cfg") {
    # A venv has no include/ or libs/, which b2 and CMake need.
    throw "'$PythonRoot' is a virtual environment; pass the base Python installation instead."
}
if (!(Test-Path $PythonExe)) {
    throw "Python not found: '$PythonExe'"
}
if (!(Get-Command uv -ErrorAction SilentlyContinue)) {
    throw "uv not found. Install it: https://docs.astral.sh/uv/getting-started/installation/"
}
$PythonVersionDotted = & $PythonExe -c "import sys; print(f'{sys.version_info.major}.{sys.version_info.minor}')" # e.g. 3.13
if ($LASTEXITCODE -ne 0 -or $PythonVersionDotted -notmatch '^\d+\.\d+$') {
    throw "Could not get the version of '$PythonExe'"
}
$PythonVersion = $PythonVersionDotted -replace '\.', '' # e.g. 313

# --- Output ---

$DistDir = "dist"
# dist/ may hold wheels for other Python versions, which pip would reject.
$WheelGlob = "$DistDir\*-cp$PythonVersion-*.whl"
# setuptools reuses build/, which can still hold another Python's .pyd files.
$SetuptoolsBuildDir = "build"

# --- Test ---

# Outside the repository, so the repository's alembic/ folder can't be imported instead.
$TestVenvDir = Join-Path ([IO.Path]::GetTempPath()) "pyalembic-test-cp$PythonVersion"
$TestVenvPython = "$TestVenvDir/Scripts/python.exe"
$SmokeTest = Join-Path $PSScriptRoot "tests/smoke_test.py"

# --- Boost ---

$BoostZipName = $BoostZipUrl.Split("/")[-1]
$BoostZipSha256Url = "$BoostZipUrl.sha256"
$BoostDir = "boost"
$BoostAbsPath = (Join-Path $PSScriptRoot $BoostDir) -replace "\\", "/"
# BOOST_LIB_VERSION expected in boost/version.hpp, e.g. "boost-1.93.0" -> "1_93"
if ($BoostZipExtractedName -notmatch 'boost-(\d+)\.(\d+)') {
    throw "Cannot read the Boost version from '$BoostZipExtractedName'"
}
$BoostLibVersion = "$($Matches[1])_$($Matches[2])"
$BoostVersionHeader = "$BoostDir/boost/version.hpp"
# Set the Python includes/libs to keep b2 from silently skipping Boost.Python.
# The values must be quoted because the paths may contain spaces.
$BoostUserConfig = "using python : $PythonVersionDotted : `"$PythonExe`" : `"$PythonInclude`" : `"$PythonLibs`" ;"

# --- Imath ---

$ImathDir = "Imath"
$ImathBuildDir = "$ImathDir/build"
$ImathAbsPath = (Join-Path $PSScriptRoot "$ImathDir/_installed") -replace "\\", "/"
# CMake looks for numpy through $PythonExe, but uv-managed Pythons refuse
# package installs (EXTERNALLY-MANAGED), so put numpy on PYTHONPATH instead.
$ImathNumpyDir = Join-Path $PSScriptRoot "$ImathDir/_numpy-cp$PythonVersion"

# --- Alembic ---

$AlembicDir = "alembic"
$AlembicBuildDir = "$AlembicDir/build"
$PyAlembicCMake = "$AlembicDir/python/PyAlembic/CMakeLists.txt"

# ============================================================================
# Helpers
# ============================================================================

# Native commands don't throw on a non-zero exit code, so a failed step would go unnoticed.
function Invoke-Native {
    param([string]$Step, [scriptblock]$Command)
    & $Command
    if ($LASTEXITCODE -ne 0) {
        throw "$Step failed (exit code $LASTEXITCODE)"
    }
}

# Skips the check with a warning if the checksum file can't be downloaded (e.g. a custom URL).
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

# An existing boost/ folder is reused, so catch one left over from another version.
function Assert-BoostVersion {
    param([string]$VersionHeader, [string]$Expected)
    $found = (Select-String -Path $VersionHeader -Pattern '#define BOOST_LIB_VERSION "([^"]+)"').Matches[0].Groups[1].Value
    if ($found -ne $Expected) {
        throw "'$VersionHeader' says Boost $found, but $Expected is requested. Delete the Boost folder and try again."
    }
}

# An existing clone is reused, so catch one left over from another version.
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

# Environment variables outlive the script, so restore them even if the build fails.
$origCC = $env:CC
$origCXX = $env:CXX
$origVcpkgEnabled = $env:VcpkgEnabled
$origNoDirExe = $env:NoDefaultCurrentDirectoryInExePath
$origPythonPath = $env:PYTHONPATH

# The relative paths above would otherwise point into the caller's folder.
Push-Location $PSScriptRoot
try {
    # Stray CC/CXX can confuse CMake and b2; both detect MSVC on their own.
    if ($CleanCC) {
        $env:CC = $null
        $env:CXX = $null
    }

    # "vcpkg integrate install" adds vcpkg's include folder to every MSBuild project,
    # so a vcpkg Imath can shadow ours (link errors from Imath_3_1 vs Imath_3_2).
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
            # Expand-Archive takes minutes here. tar.exe fails on a Boost.Wave test file
            # whose name the system code page can't hold.
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            [IO.Compression.ZipFile]::ExtractToDirectory((Join-Path $PWD $BoostZipName), $PWD.Path, <# overwriteFiles #> $true)
            Write-Output "Move: '$BoostZipExtractedName' -> '$BoostDir'"
            Move-Item $BoostZipExtractedName $BoostDir -ErrorAction Stop
        }

        Assert-BoostVersion $BoostVersionHeader $BoostLibVersion

        Push-Location $BoostDir
        try {
            # bootstrap.bat calls its sibling .bat files by relative name, which this setting blocks.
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

        Invoke-Native "numpy install" { uv pip install --python $PythonExe --target $ImathNumpyDir numpy }

        if (!(Test-Path $ImathBuildDir)) { mkdir $ImathBuildDir | Out-Null }
        Push-Location $ImathBuildDir
        try {
            $env:PYTHONPATH = $ImathNumpyDir
            # -U drops the NumPy include path cached by an earlier build for another Python.
            Invoke-Native "Imath configure" { cmake .. -UNumPy_Py3_INCLUDE_DIRS -DPython_EXECUTABLE="$PythonExe" -DPython3_EXECUTABLE="$PythonExe" -DPYTHON=ON -DPYBIND11=OFF -DBoost_ROOT="$BoostAbsPath" -DBoost_NO_BOOST_CMAKE=OFF -DBoost_USE_STATIC_LIBS=OFF -DPYIMATH_BOOST_PY_COMPONENT="python$PythonVersion" -DBUILD_TESTING=OFF -DCMAKE_CXX_FLAGS="/bigobj /MP /DBOOST_ALL_NO_LIB" -DCMAKE_INSTALL_PREFIX="../_installed" }
            Invoke-Native "Imath build" { cmake --build . --config Release }
            Invoke-Native "Imath install" { cmake --install . }
        }
        finally {
            $env:PYTHONPATH = $origPythonPath
            Pop-Location
        }
    }

    # Build alembic
    if (-Not $SkipAlembic) {
        if (!(Test-Path $AlembicDir)) {
            Invoke-Native "Alembic clone" { git clone --depth 1 --branch $AlembicVersion $AlembicRepoUrl $AlembicDir }
        }
        Assert-GitTag $AlembicDir $AlembicVersion

        # FindBoost needs the versioned component (e.g. python313). The pattern also
        # matches an already patched file, so re-running with another Python works.
        (Get-Content $PyAlembicCMake) -replace 'COMPONENTS python\d*\)', "COMPONENTS python$PythonVersion)" | Set-Content $PyAlembicCMake

        if (!(Test-Path $AlembicBuildDir)) { mkdir $AlembicBuildDir | Out-Null }
        Push-Location $AlembicBuildDir
        try {
            # Tests are skipped, but the CLI tools (abctree, abcdiff, ...) are kept for those who use them.
            # /MP compiles a project's files in parallel; MSBuild does one at a time without it.
            Invoke-Native "Alembic configure" { cmake .. -DUSE_PYALEMBIC=ON -DUSE_STATIC_BOOST=OFF -DUSE_TESTS=OFF -DCMAKE_CXX_FLAGS="/wd4251 /MP /DBOOST_ALL_NO_LIB" -DImath_DIR="$ImathAbsPath/lib/cmake/Imath" -DPython_EXECUTABLE="$PythonExe" -DPython3_EXECUTABLE="$PythonExe" -DBoost_ROOT="$BoostAbsPath" -DCMAKE_INSTALL_PREFIX="../_installed" -DALEMBIC_PYTHON_INSTALL_DIR="../_installed/lib/site-packages" }
            Invoke-Native "Alembic build" { cmake --build . --config Release }
            Invoke-Native "Alembic install" { cmake --install . }
        }
        finally {
            Pop-Location
        }
    }

    # Create wheel package
    if (-Not $SkipPackaging) {
        if (Test-Path $SetuptoolsBuildDir) { Remove-Item -Recurse -Force $SetuptoolsBuildDir }
        # A wheel left from another Alembic version would be tested along with the new one.
        Remove-Item $WheelGlob
        # --wheel builds from the source tree; an sdist would leave the binaries out.
        Invoke-Native "Wheel packaging" { uv build --wheel --python $PythonExe --out-dir $DistDir }
    }

    # Install the wheel into a clean venv and write/read an .abc file
    if (-Not $SkipInstall) {
        $wheels = @(Get-ChildItem -File $WheelGlob)
        if ($wheels.Count -ne 1) {
            throw "Expected one wheel matching '$WheelGlob', found $($wheels.Count)."
        }
        if (Test-Path $TestVenvDir) { Remove-Item -Recurse -Force $TestVenvDir }
        Invoke-Native "Test venv" { uv venv --python $PythonExe $TestVenvDir }
        Invoke-Native "Wheel install" { uv pip install --python $TestVenvPython $wheels[0] }
        # -I keeps PYTHONPATH and the current folder out of sys.path.
        Invoke-Native "Smoke test" { & $TestVenvPython -I $SmokeTest }
    }
}
finally {
    Pop-Location
    $env:CC = $origCC
    $env:CXX = $origCXX
    $env:VcpkgEnabled = $origVcpkgEnabled
    $env:NoDefaultCurrentDirectoryInExePath = $origNoDirExe
    $env:PYTHONPATH = $origPythonPath
}

Write-Output "End ($(Get-Date))"
