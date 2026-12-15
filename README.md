# machine-default

The default Crucible machine image resource project.

## Background

There is no machine builder yet, so `scripts/stage.sh` assembles the `build/`
directory before packaging.

## Base image

The images are built from the official Ubuntu 24.04 LTS (Noble Numbat) cloud
images, pinned to an immutable release build:

- https://cloud-images.ubuntu.com/releases/noble/release-20261017/

`stage.sh` downloads them into `base/` and reuses them while they match
`SHA256SUMS`. They can also be checked manually:

```sh
./scripts/verify.sh
```

## What the images hold

`stage.sh` customizes a copy of each base image with `virt-customize`:

- containerd, installed from the Ubuntu archive;
- cruxd and cruxw in `/usr/local/bin`, built from the revision `agent` names
  in `crucible.yaml`;
- a `cruxd.service` unit, enabled, that starts cruxd once containerd runs.

cruxd reads its enrollment data from `/etc/crucible/user-data`. crux passes
that data to the instance as user data when it creates the instance, so the
images hold no trust material.

## Staged files

`stage.sh` writes these files to `build/`:

- `build/crucible.yaml`
- `build/aarch64.qcow2`
- `build/x86_64.qcow2`

## Manual workflow

```sh
./scripts/stage.sh ../../crux
crux build
crux push
```

`stage.sh` takes the path to a crux checkout. It needs Go, to build cruxd and
cruxw, and Docker, to run `virt-customize` in a Linux container. Set
`CONTAINER_ENGINE=podman` to use Podman instead. It builds cruxd and cruxw in
a fresh clone, so local changes never reach the machine. Each image is
customized in a container of its own architecture, so the image of the other
architecture runs under emulation and takes longer. To ship a newer cruxd, set
`agent` to the full hash of a crux commit and stage again.
