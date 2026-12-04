"""Prepare a closed STL in Blender for a Studio 3D export."""

import argparse
import math
from pathlib import Path
import sys

import bmesh
import bpy


def prepare(source, destination, height):
    if not math.isfinite(height) or not 0.5 <= height <= 500:
        raise ValueError("Height must be between 0.5 and 500 mm")
    if source.suffix.lower() != ".stl" or not 0 < source.stat().st_size <= 8 * 1024 * 1024:
        raise ValueError("Expected an STL of at most 8 MiB")
    if destination.suffix.lower() != ".stl" or destination.exists() or source.resolve() == destination.resolve():
        raise ValueError("Output must be a new STL path")

    bpy.ops.wm.read_factory_settings(use_empty=True)
    if bpy.app.version >= (4, 2, 0):
        bpy.ops.wm.stl_import(filepath=str(source.resolve()))
    else:
        bpy.ops.import_mesh.stl(filepath=str(source.resolve()))
    objects = list(bpy.context.scene.objects)
    if len(objects) != 1 or objects[0].type != "MESH":
        raise ValueError("Expected one STL mesh")

    obj = objects[0]
    mesh = bmesh.new()
    try:
        mesh.from_mesh(obj.data)
        if not mesh.faces or any(not edge.is_manifold or not edge.is_contiguous for edge in mesh.edges):
            raise ValueError("Mesh edges must be closed and consistently oriented")
        if any(not math.isfinite(value) for vertex in mesh.verts for value in vertex.co):
            raise ValueError("Mesh coordinates must be finite")
        if any(face.calc_area() <= 0 for face in mesh.faces):
            raise ValueError("Mesh contains a degenerate face")
        bounds = [(min(v.co[i] for v in mesh.verts), max(v.co[i] for v in mesh.verts)) for i in range(3)]
        if any(high <= low for low, high in bounds):
            raise ValueError("Mesh must have nonzero dimensions")
        scale = height / (bounds[2][1] - bounds[2][0])
        center = [(low + high) / 2 for low, high in bounds[:2]]
        for vertex in mesh.verts:
            vertex.co.x = (vertex.co.x - center[0]) * scale
            vertex.co.y = (vertex.co.y - center[1]) * scale
            vertex.co.z = (vertex.co.z - bounds[2][0]) * scale
        mesh.to_mesh(obj.data)
    finally:
        mesh.free()

    if bpy.app.version >= (4, 2, 0):
        bpy.ops.wm.stl_export(filepath=str(destination.resolve()))
    else:
        bpy.ops.export_mesh.stl(filepath=str(destination.resolve()))
    if not destination.is_file() or destination.stat().st_size <= 84:
        raise ValueError("Blender did not produce an STL")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", type=Path)
    parser.add_argument("height_mm", type=float)
    args = parser.parse_args(sys.argv[sys.argv.index("--") + 1:])
    prepare(args.source, args.destination, args.height_mm)
