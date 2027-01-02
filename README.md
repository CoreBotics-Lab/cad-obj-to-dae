# CoreBotics Tools

Standalone CLI utilities and automation scripts for CAD conversion, embedded Linux provisioning, and engineering workflows.

## Tools

| Tool | Description | Requirements |
| --- | --- | --- |
| [`cad-obj-to-dae/`](cad-obj-to-dae/README.md) | Converts CAD `OBJ` + `MTL` exports into full-color, Z-up Collada (`.dae`) visual meshes for ROS 2 digital twins. | Python 3.10+ (stdlib only) |
| [`pi-flasher/`](pi-flasher/README.md) | Interactive headless Ubuntu Server flasher and `cloud-init` provisioner for Raspberry Pi (SD, USB, NVMe, and CM4/CM5 eMMC). | Linux (`bash`, `python3`, `xz`, `dd`, `lsblk`, `partprobe`, `udevadm`, `ssh-keygen`) |

## License

MIT — see [`LICENSE`](LICENSE).
