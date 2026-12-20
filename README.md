# PyAlembic Build Script for Windows

This script builds [Alembic](https://github.com/alembic/alembic) and its Python bindings for Windows.

## Prerequisites

To use this script, you need to have the following software installed on your Windows machine:

- Visual Studio (MSVC)
- CMake
- [uv](https://docs.astral.sh/uv/)
- Git

## Build

To build PyAlembic, follow these steps:

1. Clone this repository to your local machine.
2. Open a PowerShell terminal and navigate to the repository folder.
3. Run the `build.ps1` script with the `-PythonRoot` option, specifying the folder of your Python installation. For example:

    ```powershell
    cd "C:\builds\pyalembic-windows-buildscript"  # the repository folder
    
    $PythonRoot = "C:\Program Files\Python314"
    # For a Python installed with uv:
    # $PythonRoot = Split-Path (uv python find --managed-python 3.14)
    
    .\build.ps1 -PythonRoot $PythonRoot | Tee-Object build.log
    ```

A .whl file will be output to the `dist` directory.

## Pre-built Wheels

Pre-built wheels are available on the [Releases](https://github.com/ugai/pyalembic-windows-buildscript/releases) page.

> [!NOTE]
> - Only the Ogawa format is supported. HDF5-based `.abc` files (created by older software) cannot be read.
> - The MSVC runtime is not bundled. If importing `alembic` fails with a DLL load error, install the latest [Microsoft Visual C++ Redistributable](https://learn.microsoft.com/cpp/windows/latest-supported-vc-redist).
> - The bundled third-party libraries (Alembic, Imath, Boost) have their own licenses, which differ from the CC0 license of this repository. Their license texts are included in the wheel's `.dist-info/licenses/` folder.

## Usage

To use PyAlembic module in your Python scripts, import the `alembic` module. For example:

```python
import os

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
