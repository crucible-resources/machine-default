#!/usr/bin/env bash
set -euo pipefail

if [[ "$#" -ne 1 ]]; then
  echo "usage: $0 <path to a cruxd checkout>" >&2
  exit 2
fi
CRUXD_DIR="$(cd "$1" && pwd)"

cd "$(dirname "$0")/.."
BUILD_DIR="$(pwd)/build"

RELEASE_URL="https://cloud-images.ubuntu.com/releases/noble/release-20261017"

mkdir -p "$BUILD_DIR"
cp crucible.yaml "$BUILD_DIR/crucible.yaml"
# Images already staged and matching SHA256SUMS are reused.
if ! ./scripts/verify.sh >/dev/null 2>&1; then
  curl --proto '=https' --tlsv1.2 -fL "$RELEASE_URL/ubuntu-24.04-server-cloudimg-arm64.img" -o "$BUILD_DIR/aarch64.qcow2"
  curl --proto '=https' --tlsv1.2 -fL "$RELEASE_URL/ubuntu-24.04-server-cloudimg-amd64.img" -o "$BUILD_DIR/x86_64.qcow2"
fi

./scripts/verify.sh

# cruxd ships with the machine, built from the revision crucible.yaml names, in
# a fresh clone of the checkout so local changes never reach the machine. A
# worktree would not do: Go records the revision only when .git is a directory.
# File names use the same architecture names as the disk images so the local
# backend can pick the one matching the VM.
REVISION="$(sed -n 's/^agent: *"\{0,1\}\([0-9a-f]*\)"\{0,1\} *$/\1/p' crucible.yaml)"
if [[ -z "$REVISION" ]]; then
  echo "crucible.yaml names no agent" >&2
  exit 1
fi
CLONE="$(mktemp -d)"
trap 'rm -rf "$CLONE"' EXIT
git clone --quiet "$CRUXD_DIR" "$CLONE"
git -C "$CLONE" checkout --quiet --detach "$REVISION"

TAG="$(git -C "$CLONE" describe --tags --abbrev=0 2>/dev/null | sed 's/^v//' || true)"
COMMIT="$(git -C "$CLONE" rev-parse --short HEAD)"
PKG="github.com/cruciblehq/cruxd/cmd/cruxd/internal"
LDFLAGS="-X $PKG.version=$TAG -X $PKG.gitCommit=$COMMIT -X $PKG.stage=machine"

for pair in aarch64:arm64 x86_64:amd64; do
  arch="${pair%%:*}"
  goarch="${pair##*:}"
  (cd "$CLONE" && GOWORK=off CGO_ENABLED=0 GOOS=linux GOARCH="$goarch" go build -ldflags "$LDFLAGS" -o "$BUILD_DIR/cruxd-$arch" ./cmd/cruxd)
done
