import glob
import re
import shutil
import sys

from setuptools import setup
from setuptools.command.install import install


class CustomInstallCommand(install):
    def run(self):
        super().run()

        # Copy all dependent binaries to the package directory.
        # Builds for other Pythons leave their files in the same folders,
        # so pick the Python-specific ones by the version of this Python.
        major, minor = sys.version_info[:2]
        GLOB_PATTERNS = [
            # *.pyd files
            f"alembic/_installed/lib/site-packages/alembic.cp{major}{minor}-*.pyd",
            "Imath/_installed/lib/site-packages/*.pyd",
            # *.dll files
            f"boost/stage/lib/boost_python{major}{minor}-*.dll",
            "alembic/_installed/bin/*.dll",
            "Imath/_installed/bin/Imath-*.dll",
            f"Imath/_installed/bin/PyImath_Python{major}_{minor}-*.dll",
        ]

        for pattern in GLOB_PATTERNS:
            for rel_path in glob.glob(pattern):
                if "-gd-" in rel_path:  # skip debug Boost DLLs
                    continue
                print(f"file copy: '{rel_path}' -> '{self.install_lib}'")
                shutil.copy(rel_path, self.install_lib)


def get_alembic_version() -> str:
    """Read the Alembic version from CMakeLists.txt."""
    with open("alembic/CMakeLists.txt", encoding="utf-8") as f:
        for line in f:
            m = re.search(r"PROJECT\(Alembic\s+VERSION\s+([\d.]+)\)", line)
            if m:
                return m.group(1)
    raise RuntimeError("Could not find Alembic version in CMakeLists.txt")


# Other metadata is in pyproject.toml.
setup(
    version=get_alembic_version(),
    cmdclass={"install": CustomInstallCommand},
    has_ext_modules=lambda: True,
)
