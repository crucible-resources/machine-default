# machine-default

The default Crucible machine image resource project.

## Background

There is no machine builder yet, so the `build/` directory is assembled manually
before packaging. This is a temporary process until the machine build pipeline
is implemented.

## Base image

This baseline uses the official Ubuntu 24.04 LTS (Noble Numbat) cloud images,
pinned to an immutable release build so the artifact is reproducible:

- https://cloud-images.ubuntu.com/releases/noble/release-20261017/

## Required staged files

Place the following files in `build/` before packing:

- `build/crucible.yaml`
- `build/aarch64.qcow2`
- `build/x86_64.qcow2`
- `build/cruxd-aarch64`
- `build/cruxd-x86_64`

## Checksums

The expected SHA256 values for the images live in `SHA256SUMS`. Staging
verifies them automatically, but they can also be checked manually:

```sh
./scripts/verify.sh
```

This fails if the staged images do not match the pinned release.

## Manual workflow

```sh
./scripts/stage.sh ../../cruxd
crux build
crux push
```

`stage.sh` takes the path to a cruxd checkout and needs Go to build it. It
builds cruxd from the revision `agent` names in `crucible.yaml`, in a fresh
clone, so local changes never reach the machine. `crux build` refuses agents
built from any other revision. To ship a newer cruxd, set `agent` to its full
commit hash and stage again.
