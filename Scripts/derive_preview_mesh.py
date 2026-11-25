"""Pack the pinned Heart P3 visual-only reduction from BalloonSpace.

Requires NumPy and the P-visual-only-reduced.npz recorded by the BalloonSpace
Heart D/P investigation. The source is a decimated midpoint surface of the
visually reviewed P3 shape. It carries no material, thickness, or solver data.

    python3 Scripts/derive_preview_mesh.py /path/to/P-visual-only-reduced.npz
"""

import argparse
import hashlib
from pathlib import Path
import struct

import numpy as np


SOURCE_SHA256 = "54fb59c51916cf45d23837907bd08b1491120e3ae06aecfe02cb02565ddd1f35"
DESTINATION = (
    Path(__file__).resolve().parents[1]
    / "Sources/BalloonBox/Resources/HeartP3Preview.mesh"
)


def pack_mesh(source: Path) -> bytes:
    if hashlib.sha256(source.read_bytes()).hexdigest() != SOURCE_SHA256:
        raise ValueError("Expected the pinned Heart P3 visual-only mesh")

    with np.load(source, allow_pickle=False) as mesh:
        original_positions = mesh["vertices"]
        triangles = mesh["faces"]

    # Rotate right-handed Z-up to right-handed Y-up, then center the bounds.
    positions = original_positions[:, [0, 2, 1]].copy()
    positions[:, 2] *= -1
    minimum = positions.min(axis=0)
    maximum = positions.max(axis=0)
    positions -= (minimum + maximum) * 0.5
    positions /= maximum[1] - minimum[1]

    first, second, third = positions[triangles].transpose(1, 0, 2)
    face_normals = np.cross(second - first, third - first)
    normals = np.zeros_like(positions)
    for corner in triangles.T:
        np.add.at(normals, corner, face_normals)
    lengths = np.linalg.norm(normals, axis=1)
    if np.any(lengths == 0) or not np.isfinite(lengths).all():
        raise ValueError("Invalid vertex normal in Heart P3 mesh")
    normals /= lengths[:, None]

    # BBM1, position and index counts, tightly packed positions, normals, indices.
    return b"".join(
        (
            struct.pack("<4sII", b"BBM1", len(positions), triangles.size),
            positions.astype("<f4").tobytes(),
            normals.astype("<f4").tobytes(),
            triangles.astype("<u2").tobytes(),
        )
    )


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("--output", type=Path, default=DESTINATION)
    args = parser.parse_args()
    data = pack_mesh(args.source)
    args.output.write_bytes(data)


if __name__ == "__main__":
    main()
