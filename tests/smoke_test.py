"""Write an .abc file with the installed wheel and read it back.

Run it from outside the repository: the repository's alembic/ folder would
otherwise be imported instead of the installed module.
"""

import os
import sys
import tempfile

import imath
import imathnumpy
import alembic
from alembic.Abc import IArchive, OArchive
from alembic.AbcGeom import IPolyMesh, IXform, OPolyMesh, OPolyMeshSchemaSample, OXform, XformSample

POINTS = [imath.V3f(0, 0, 0), imath.V3f(1, 0, 0), imath.V3f(1, 1, 0), imath.V3f(0, 1, 0)]
TRANSLATE = imath.V3d(1.0, 2.0, 3.0)


def to_array(values, array_type):
    array = array_type(len(values))
    for i, v in enumerate(values):
        array[i] = v
    return array


def write(path):
    top = OArchive(path).getTop()
    xform = OXform(top, "xform")
    sample = XformSample()
    sample.setTranslation(TRANSLATE)
    xform.getSchema().set(sample)

    mesh = OPolyMesh(xform, "quad")
    mesh.getSchema().set(
        OPolyMeshSchemaSample(
            to_array(POINTS, imath.V3fArray),
            to_array([0, 1, 2, 3], imath.IntArray),
            to_array([4], imath.IntArray),
        )
    )


def read(path):
    top = IArchive(path).getTop()
    xform = IXform(top, "xform")
    assert xform.getSchema().getValue().getTranslation() == TRANSLATE

    mesh = IPolyMesh(xform, "quad")
    positions = mesh.getSchema().getValue().getPositions()
    assert list(positions) == POINTS, list(positions)
    # Crosses from Alembic's module into PyImath's, which needs the shared Boost.Python.
    assert imathnumpy.arrayToNumpy(positions).shape == (len(POINTS), 3)


def main():
    print(f"Python {sys.version}")
    print(alembic.Abc.GetLibraryVersion())
    with tempfile.TemporaryDirectory() as tmp:
        path = os.path.join(tmp, "smoke.abc")
        write(path)
        read(path)
    print("Smoke test OK")


if __name__ == "__main__":
    main()
