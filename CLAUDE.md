# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Overview

Build script for PyAlembic (Alembic Python bindings) on Windows, outputting `.whl` packages.

## Build

```powershell
.\build.ps1 -PythonRoot "C:\Program Files\Python311" | Tee-Object build.log
```

Stages can be skipped individually: `-SkipBoost`, `-SkipImath`, `-SkipAlembic`, `-SkipPackaging`, `-SkipInstall`.

Output: `dist/*.whl`

## CI

`.github/workflows/build.yml` — manual trigger, builds Python 3.11–3.15 on Windows x64. Set `runReleaseAction` to create a GitHub Release; a separate `release` job publishes all wheels only after every build succeeds.

Actions are pinned to commit SHAs with a `# vX.Y.Z` comment; `.github/dependabot.yml` bumps them monthly (Actions only, not the dependencies pinned in `build.ps1`).

## Key Notes

- Imath is pinned to commit `84f9a67` to avoid a build error introduced by PR #361. Updating Imath requires verifying PyAlembic still builds.
- The wheel is built with `uv build --wheel` (PEP 517, `pyproject.toml` + `setup.py`). Use `--wheel`: building via an sdist would leave the prebuilt binaries out. `setup.py` only reads the version from `alembic/CMakeLists.txt` and copies the `.pyd`/`.dll` files for the building Python's version.
- `-PythonRoot` must be a base Python installation, not a venv: b2 and CMake need its `include/` and `libs/`. uv-managed Pythons work (they ship `libs/python3XX.lib`), but they are EXTERNALLY-MANAGED, so numpy for the Imath configure is installed into `Imath/_numpy-cp3XX` and put on `PYTHONPATH` instead of into the Python.
- After packaging, the wheel is installed into a fresh venv under `%TEMP%` and `tests/smoke_test.py` writes and reads back an `.abc` file; a missing bundled DLL shows up there as an import error.
- Boost.Python must be linked as a shared DLL (not static) because PyImath and Alembic both use the same Boost.Python type registry, which cannot be shared across DLL boundaries with static linking. The wheel bundles `boost_python*.dll` alongside the other DLLs.
- Always check the exit code of native commands (`git`, `cmake`, `b2`, `uv`, …); otherwise a failed step silently produces an incomplete wheel. Use `Invoke-Native` for build steps. Where a failure is expected and handled right after (e.g. `git describe` in `Assert-GitTag`) or the output must be captured in the Configuration section, check `$LASTEXITCODE` or the result explicitly instead.
- Existing `boost/` and `alembic/` folders are reused only if their version matches; delete them when changing versions.
- `VcpkgEnabled=false` is set during the build so vcpkg's user-wide MSBuild integration cannot inject another Imath's headers.
- `BOOST_ALL_NO_LIB` is passed as a compile flag to disable Boost's Windows auto-link feature, ensuring the explicitly-specified shared library is used instead of the auto-linked one.
