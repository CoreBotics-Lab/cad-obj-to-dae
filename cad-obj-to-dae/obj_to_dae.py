#!/usr/bin/env python3
"""Convert CAD OBJ + MTL exports into Z-up Collada 1.4.1 (.dae) files.

Zero external dependencies (Python 3.10+ standard library only).

Designed for robotics digital-twin workflows where a single full-color .dae
visual mesh renders consistently across URDF viewers, RViz2, and Gazebo Sim.

Usage:
  # Batch mode: recursively convert every *.obj in <folder> into <folder>/<stem>.dae
  python3 obj_to_dae.py path/to/meshes

  # Single-file mode:
  python3 obj_to_dae.py path/to/part.obj [output.dae]
"""

from __future__ import annotations

import argparse
import re
import sys
import xml.etree.ElementTree as ET
from collections import defaultdict
from pathlib import Path
from xml.sax.saxutils import escape


def sanitize_id(name: str) -> str:
    """Return a valid Collada XML ID from an arbitrary filename stem."""
    cleaned = re.sub(r"[^A-Za-z0-9_-]", "_", name).strip("_") or "node"
    if cleaned[0].isdigit() or cleaned[0] == "-":
        cleaned = f"n_{cleaned}"
    return cleaned


def parse_mtl(mtl_path: Path) -> dict[str, dict[str, object]]:
    """Parse diffuse/specular/ambient colors and opacity from a Wavefront MTL file."""
    materials: dict[str, dict[str, object]] = {}
    current: str | None = None

    with mtl_path.open("r", encoding="utf-8", errors="replace") as fh:
        for raw in fh:
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            parts = line.split()
            key = parts[0]

            if key == "newmtl":
                current = line[len("newmtl") :].strip()
                materials[current] = {
                    "Kd": (0.8, 0.8, 0.8),
                    "Ks": (0.0, 0.0, 0.0),
                    "Ka": (0.0, 0.0, 0.0),
                    "Ns": 0.0,
                    "alpha": 1.0,
                }
            elif current is None:
                continue
            elif key in ("Kd", "Ks", "Ka") and len(parts) >= 4:
                materials[current][key] = (
                    float(parts[1]),
                    float(parts[2]),
                    float(parts[3]),
                )
            elif key == "Ns" and len(parts) >= 2:
                materials[current]["Ns"] = float(parts[1])
            elif key == "d" and len(parts) >= 2:
                materials[current]["alpha"] = max(0.0, min(1.0, float(parts[1])))
            elif key == "Tr" and len(parts) >= 2:
                materials[current]["alpha"] = max(0.0, min(1.0, 1.0 - float(parts[1])))

    return materials


def parse_obj(obj_path: Path):
    """Parse vertices, normals, triangulated faces by material, and mtllib paths."""
    vertices: list[tuple[str, str, str]] = []
    normals: list[tuple[str, str, str]] = []
    mtl_paths: list[Path] = []
    current_mat = "default"
    triangles_by_mat: dict[str, list[tuple[int, int | None]]] = defaultdict(list)
    all_have_normals = True
    any_face = False

    with obj_path.open("r", encoding="utf-8", errors="replace") as fh:
        for raw in fh:
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            parts = line.split()
            tok = parts[0]

            if tok == "mtllib":
                mtl_name = line[len("mtllib") :].strip()
                candidate = obj_path.parent / mtl_name
                if candidate not in mtl_paths:
                    mtl_paths.append(candidate)
            elif tok == "v" and len(parts) >= 4:
                vertices.append((parts[1], parts[2], parts[3]))
            elif tok == "vn" and len(parts) >= 4:
                normals.append((parts[1], parts[2], parts[3]))
            elif tok == "usemtl":
                current_mat = line[len("usemtl") :].strip()
            elif tok == "f" and len(parts) >= 4:
                refs: list[tuple[int, int | None]] = []
                for p in parts[1:]:
                    segs = p.split("/")
                    vi = int(segs[0])
                    if vi == 0:
                        raise ValueError(f"Invalid 0 vertex index in {obj_path}: {line}")
                    vi = vi - 1 if vi > 0 else len(vertices) + vi
                    ni: int | None = None
                    if len(segs) >= 3 and segs[2]:
                        raw_ni = int(segs[2])
                        if raw_ni == 0:
                            raise ValueError(
                                f"Invalid 0 normal index in {obj_path}: {line}"
                            )
                        ni = raw_ni - 1 if raw_ni > 0 else len(normals) + raw_ni
                    else:
                        all_have_normals = False
                    refs.append((vi, ni))

                any_face = True
                # Fan triangulate (handles triangles and convex n-gons)
                for i in range(1, len(refs) - 1):
                    triangles_by_mat[current_mat].extend(
                        (refs[0], refs[i], refs[i + 1])
                    )

    use_normals = any_face and all_have_normals and len(normals) > 0
    return vertices, normals, use_normals, triangles_by_mat, mtl_paths


def write_dae(
    out_path: Path,
    vertices: list[tuple[str, str, str]],
    normals: list[tuple[str, str, str]],
    use_normals: bool,
    triangles_by_mat: dict[str, list[tuple[int, int | None]]],
    materials: dict[str, dict[str, object]],
    ambient_factor: float = 0.25,
) -> None:
    """Write a well-formed Collada 1.4.1 (.dae) file with meter scale and Z-up axis."""
    ambient_factor = max(0.0, ambient_factor)
    mat_names = list(triangles_by_mat.keys())
    mat_ids = {name: f"mat_{idx}" for idx, name in enumerate(mat_names)}

    pos_str = " ".join(c for v in vertices for c in v)
    nrm_str = " ".join(c for n in normals for c in n)
    geom_id = "mesh_0"
    node_id = f"{sanitize_id(out_path.stem)}-node"
    node_name = escape(out_path.stem)

    lines = [
        '<?xml version="1.0" encoding="utf-8"?>',
        '<COLLADA xmlns="http://www.collada.org/2005/11/COLLADASchema" version="1.4.1">',
        "  <asset>",
        "    <contributor><authoring_tool>obj_to_dae.py</authoring_tool></contributor>",
        '    <unit name="meter" meter="1"/>',
        "    <up_axis>Z_UP</up_axis>",
        "  </asset>",
        "  <library_effects>",
    ]

    for name in mat_names:
        mid = mat_ids[name]
        props = materials.get(
            name,
            {
                "Kd": (0.8, 0.8, 0.8),
                "Ks": (0.0, 0.0, 0.0),
                "Ka": (0.0, 0.0, 0.0),
                "Ns": 0.0,
                "alpha": 1.0,
            },
        )
        r, g, b = props["Kd"]  # type: ignore[misc]
        sr, sg, sb = props["Ks"]  # type: ignore[misc]
        kr, kg, kb = props["Ka"]  # type: ignore[misc]
        ns = float(props["Ns"])  # type: ignore[arg-type]
        alpha = float(props["alpha"])  # type: ignore[arg-type]

        if kr == 0.0 and kg == 0.0 and kb == 0.0 and ambient_factor > 0.0:
            ar, ag, ab = r * ambient_factor, g * ambient_factor, b * ambient_factor
        else:
            ar, ag, ab = kr, kg, kb

        use_phong = sr > 0.0 or sg > 0.0 or sb > 0.0
        shader = "phong" if use_phong else "lambert"

        lines += [
            f'    <effect id="{mid}-effect">',
            "      <profile_COMMON>",
            '        <technique sid="common">',
            f"          <{shader}>",
            f"            <diffuse><color>{r:.6f} {g:.6f} {b:.6f} {alpha:.6f}</color></diffuse>",
            f"            <ambient><color>{ar:.6f} {ag:.6f} {ab:.6f} 1</color></ambient>",
            "            <emission><color>0.000000 0.000000 0.000000 1</color></emission>",
        ]
        if use_phong:
            shininess = max(1.0, ns)
            lines += [
                f"            <specular><color>{sr:.6f} {sg:.6f} {sb:.6f} 1</color></specular>",
                f"            <shininess><float>{shininess:.6f}</float></shininess>",
            ]
        if alpha < 1.0:
            lines += [
                '            <transparent opaque="A_ONE">',
                "              <color>0 0 0 1</color>",
                "            </transparent>",
                f"            <transparency><float>{alpha:.6f}</float></transparency>",
            ]
        lines += [
            f"          </{shader}>",
            "        </technique>",
            "      </profile_COMMON>",
            "    </effect>",
        ]

    lines += ["  </library_effects>", "  <library_materials>"]
    for name in mat_names:
        mid = mat_ids[name]
        lines += [
            f'    <material id="{mid}-material" name="{mid}">',
            f'      <instance_effect url="#{mid}-effect"/>',
            "    </material>",
        ]
    lines += ["  </library_materials>", "  <library_geometries>"]

    lines += [
        f'    <geometry id="{geom_id}" name="{node_name}">',
        "      <mesh>",
        f'        <source id="{geom_id}-positions">',
        f'          <float_array id="{geom_id}-positions-array" count="{len(vertices) * 3}">{pos_str}</float_array>',
        "          <technique_common>",
        f'            <accessor source="#{geom_id}-positions-array" count="{len(vertices)}" stride="3">',
        '              <param name="X" type="float"/>',
        '              <param name="Y" type="float"/>',
        '              <param name="Z" type="float"/>',
        "            </accessor>",
        "          </technique_common>",
        "        </source>",
    ]

    if use_normals:
        lines += [
            f'        <source id="{geom_id}-normals">',
            f'          <float_array id="{geom_id}-normals-array" count="{len(normals) * 3}">{nrm_str}</float_array>',
            "          <technique_common>",
            f'            <accessor source="#{geom_id}-normals-array" count="{len(normals)}" stride="3">',
            '              <param name="X" type="float"/>',
            '              <param name="Y" type="float"/>',
            '              <param name="Z" type="float"/>',
            "            </accessor>",
            "          </technique_common>",
            "        </source>",
        ]

    lines += [
        f'        <vertices id="{geom_id}-vertices">',
        f'          <input semantic="POSITION" source="#{geom_id}-positions"/>',
        "        </vertices>",
    ]

    for name in mat_names:
        mid = mat_ids[name]
        tris = triangles_by_mat[name]
        tri_count = len(tris) // 3
        if use_normals:
            p_str = " ".join(f"{vi} {ni}" for vi, ni in tris)
            lines += [
                f'        <triangles material="{mid}-material" count="{tri_count}">',
                f'          <input semantic="VERTEX" source="#{geom_id}-vertices" offset="0"/>',
                f'          <input semantic="NORMAL" source="#{geom_id}-normals" offset="1"/>',
                f"          <p>{p_str}</p>",
                "        </triangles>",
            ]
        else:
            p_str = " ".join(f"{vi}" for vi, _ in tris)
            lines += [
                f'        <triangles material="{mid}-material" count="{tri_count}">',
                f'          <input semantic="VERTEX" source="#{geom_id}-vertices" offset="0"/>',
                f"          <p>{p_str}</p>",
                "        </triangles>",
            ]

    lines += [
        "      </mesh>",
        "    </geometry>",
        "  </library_geometries>",
        "  <library_visual_scenes>",
        '    <visual_scene id="Scene" name="Scene">',
        f'      <node id="{node_id}" name="{node_name}" type="NODE">',
        f'        <instance_geometry url="#{geom_id}" name="{node_name}">',
        "          <bind_material>",
        "            <technique_common>",
    ]

    for name in mat_names:
        mid = mat_ids[name]
        lines += [
            f'              <instance_material symbol="{mid}-material" target="#{mid}-material"/>',
        ]

    lines += [
        "            </technique_common>",
        "          </bind_material>",
        "        </instance_geometry>",
        "      </node>",
        "    </visual_scene>",
        "  </library_visual_scenes>",
        "  <scene>",
        '    <instance_visual_scene url="#Scene"/>',
        "  </scene>",
        "</COLLADA>",
        "",
    ]

    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text("\n".join(lines), encoding="utf-8")


def convert_file(
    obj_path: Path,
    out_path: Path,
    ambient_factor: float = 0.25,
    skip_existing: bool = False,
) -> bool:
    """Convert one OBJ file to DAE. Returns True if written, False if skipped."""
    if skip_existing and out_path.exists():
        print(f"[SKIP] {out_path} already exists")
        return False

    vertices, normals, use_normals, triangles_by_mat, mtl_paths = parse_obj(obj_path)
    if not mtl_paths:
        fallback = obj_path.with_suffix(".mtl")
        if fallback.exists():
            mtl_paths.append(fallback)

    materials: dict[str, dict[str, object]] = {}
    for mtl_path in mtl_paths:
        if mtl_path.exists():
            materials.update(parse_mtl(mtl_path))

    write_dae(
        out_path,
        vertices,
        normals,
        use_normals,
        triangles_by_mat,
        materials,
        ambient_factor=ambient_factor,
    )
    ET.parse(out_path)  # Verify well-formed XML
    nrm_info = f"{len(normals)} normals" if use_normals else "no normals"
    print(
        f"[OK] {obj_path.name} -> {out_path} "
        f"({len(vertices)} verts, {nrm_info}, {len(triangles_by_mat)} materials)"
    )
    return True


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Convert CAD OBJ + MTL exports to Z-up Collada 1.4.1 (.dae) files."
    )
    parser.add_argument("input", type=Path, help="Top-level folder OR single .obj file")
    parser.add_argument(
        "output",
        type=Path,
        nargs="?",
        default=None,
        help="Output .dae path (single file) or output directory (folder mode)",
    )
    parser.add_argument(
        "--in-place",
        action="store_true",
        help="In folder mode, write each .dae next to its source .obj instead of the top-level folder",
    )
    parser.add_argument(
        "--ambient",
        type=float,
        default=0.25,
        help="Fallback ambient multiplier when MTL Ka is zero (default: 0.25; set 0 to disable)",
    )
    parser.add_argument(
        "--skip-existing",
        action="store_true",
        help="Skip conversion when the target .dae already exists",
    )
    args = parser.parse_args()

    src: Path = args.input.expanduser().resolve()
    if not src.exists():
        sys.exit(f"Error: path not found: {src}")

    ambient = max(0.0, args.ambient)

    if src.is_file():
        if src.suffix.lower() != ".obj":
            sys.exit(f"Error: expected a .obj file or directory, got: {src}")
        out_path = args.output.resolve() if args.output else src.with_suffix(".dae")
        convert_file(
            src,
            out_path,
            ambient_factor=ambient,
            skip_existing=args.skip_existing,
        )
        return

    if args.output is not None and args.output.suffix.lower() == ".dae":
        sys.exit(
            f"Error: in folder mode, output must be a directory, not a .dae file: {args.output}"
        )

    obj_files = sorted(
        p for p in src.rglob("*") if p.is_file() and p.suffix.lower() == ".obj"
    )
    if not obj_files:
        sys.exit(f"No .obj files found under: {src}")

    out_root = args.output.resolve() if args.output else src
    seen_outputs: dict[Path, Path] = {}
    written = 0
    for obj_path in obj_files:
        out_path = (
            obj_path.with_suffix(".dae")
            if args.in_place
            else out_root / f"{obj_path.stem}.dae"
        )
        if out_path in seen_outputs:
            print(
                f"[WARN] Name collision for {out_path.name}: "
                f"{seen_outputs[out_path]} and {obj_path} (overwriting)"
            )
        seen_outputs[out_path] = obj_path
        if convert_file(
            obj_path,
            out_path,
            ambient_factor=ambient,
            skip_existing=args.skip_existing,
        ):
            written += 1

    print(f"Done: converted {written}/{len(obj_files)} file(s).")


if __name__ == "__main__":
    main()
