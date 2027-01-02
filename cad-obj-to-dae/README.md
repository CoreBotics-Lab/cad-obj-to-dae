# obj_to_dae

Zero-dependency Python utility that converts Wavefront `OBJ` + `MTL` exports (such as multi-part CAD assemblies from Onshape) into self-contained, Z-up Collada 1.4.1 (`.dae`) visual meshes for ROS 2 digital twins.

## Why Use `.dae` for ROS 2 Visual Meshes

- Some lightweight URDF viewers render `.obj` geometry without loading sidecar `.mtl` colors.
- **CAD `.glb` / `.gltf` exports** can use raw Z-up coordinates even though the glTF 2.0 specification expects Y-up, causing RViz2 to rotate the mesh 90 degrees around the X axis while Gazebo Sim renders it flat.
- **Collada (`.dae`)** embeds materials inline and declares `<up_axis>Z_UP</up_axis>` and `<unit name="meter" meter="1"/>`, allowing URDF viewers, RViz2, and Gazebo Sim to display identical colors and orientation from a single visual mesh file.

## Requirements

- Python 3.10+
- Standard library only (no external packages required)

## Usage

### Batch Mode (Folder)

Recursively finds all `*.obj` files under a directory, locates each file's matching `.mtl` via `mtllib` (or `<stem>.mtl` fallback), and writes `<stem>.dae` into the top-level directory:

```bash
python3 obj_to_dae.py path/to/meshes
```

Write each `.dae` into a separate output directory:

```bash
python3 obj_to_dae.py path/to/obj_exports path/to/dae_output
```

Write each `.dae` next to its source `.obj`:

```bash
python3 obj_to_dae.py path/to/meshes --in-place
```

### Single-File Mode

```bash
python3 obj_to_dae.py path/to/part.obj
python3 obj_to_dae.py path/to/part.obj path/to/output.dae
```

### Options

| Flag | Description |
| --- | --- |
| `--in-place` | In folder mode, save each `.dae` alongside its source `.obj` instead of the top-level directory. |
| `--ambient <float>` | Fallback ambient multiplier applied when `Ka` is `0 0 0` in the `.mtl` file (default: `0.25`; pass `0` to disable). |
| `--skip-existing` | Skip conversion if the target `.dae` file already exists. |

## Supported Material and Geometry Features

- Copies vertex positions (`v`), normals (`vn`), and triangle faces (`f`) verbatim without scaling, rotation, or decimation.
- Fan-triangulates convex n-gon faces.
- Preserves diffuse colors (`Kd`), ambient colors (`Ka`), specular highlights (`Ks`, `Ns` via `<phong>`), and opacity (`d`, `Tr`).
- Sanitizes Collada XML IDs and escapes element names for filenames containing spaces or punctuation.
- Disables vertex normal output automatically when a file contains faces without normal indices.
- Validates generated `.dae` files are well-formed XML before finishing.

## Limitations

- Designed for solid-color CAD visual meshes; UV texture maps (`map_Kd`) are not converted.
- Combines OBJ groups (`g` / `o`) into a single `<mesh>` split by material.
- For large assemblies exported from CAD, export at Coarse resolution with hidden instances disabled to keep `.dae` sizes and real-time frame rates manageable.

## Recommended Onshape Export Settings

1. Format: `OBJ`
2. Leave `Export models oriented Y axis up` unchecked (keep Z-up).
3. Leave `Export unique parts as individual files` unchecked (one file per sub-assembly).
4. Resolution: `Coarse` or `Medium` depending on part complexity.
5. Leave `Include hidden instances in export` unchecked.

## License

MIT
