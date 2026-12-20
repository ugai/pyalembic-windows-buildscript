# PyAlembic Build Script for Windows

This script builds [Alembic](https://github.com/alembic/alembic) and its Python bindings for Windows.

## Prerequisites

To use this script, you need to have the following software installed on your Windows machine:

- Visual Studio (MSVC)
- CMake
- Python 3 (from python.org, or installed with `uv python install`)
- [uv](https://docs.astral.sh/uv/)
- Git

## Build

To build PyAlembic, follow these steps:

1. Clone this repository to your local machine.
2. Open a PowerShell terminal and navigate to the repository folder.
3. Run the `build.ps1` script with the `-PythonRoot` option, specifying the folder of your Python installation (not a virtual environment). For example:

    ```powershell
    PS C:\builds\pyalembic-windows-buildscript> .\build.ps1 -PythonRoot "C:\Program Files\Python314" | Tee-Object build.log
    ```

    For a Python installed with uv, pass the folder of `uv python find --managed-python 3.14`.

A .whl file will be output to the `dist` directory. The script then installs it into a clean virtual environment and writes and reads back an `.abc` file (`tests/smoke_test.py`).

## Pre-built Wheels

Pre-built wheels are available on the [Releases](https://github.com/ugai/pyalembic-windows-buildscript/releases) page.

> [!NOTE]
> These wheels support the Ogawa format only. HDF5-based `.abc` files (created by older software) are not supported.

> [!NOTE]
> The wheels do not bundle the MSVC runtime. If importing `alembic` fails with a DLL load error, install the latest [Microsoft Visual C++ Redistributable](https://learn.microsoft.com/cpp/windows/latest-supported-vc-redist) (x64).

> [!NOTE]
> The wheels bundle third-party libraries (Alembic, Imath, Boost) under their respective licenses, which differ from the CC0 license of this repository.

## Usage

To use PyAlembic module in your Python scripts, import the `alembic` module. For example:

```python
import alembic

# Print a version
print(alembic.Abc.GetLibraryVersion())

# Create an .abc file
arch = alembic.Abc.OArchive("hoge.abc")
assert os.path.exists("hoge.abc")
```

For more information on how to use PyAlembic, please refer to the [official documentation](https://docs.alembic.io/python/examples.html#pyalembic-intro).

## License

This project is licensed under the CC0 license.
