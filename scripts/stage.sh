#!/usr/bin/env bash
set -euo pipefail

if [[ "$#" -ne 1 ]]; then
  echo "usage: $0 <path to a crux checkout>" >&2
  exit 2
fi
CRUX_DIR="$(cd "$1" && pwd)"

cd "$(dirname "$0")/.."
BASE_DIR="$(pwd)/base"
BUILD_DIR="$(pwd)/build"

RELEASE_URL="https://cloud-images.ubuntu.com/releases/noble/release-20261017"

# The container engine that runs virt-customize. Docker by default; set
# CONTAINER_ENGINE=podman to use Podman.
ENGINE="${CONTAINER_ENGINE:-docker}"
if ! command -v "$ENGINE" >/dev/null 2>&1; then
  echo "$ENGINE is not installed; set CONTAINER_ENGINE to an installed engine" >&2
  exit 1
fi

# The pinned Ubuntu images are kept in base/ and reused while they match
# SHA256SUMS. The images of the machine are built from copies of them.
mkdir -p "$BASE_DIR"
if ! ./scripts/verify.sh >/dev/null 2>&1; then
  curl --proto '=https' --tlsv1.2 -fL "$RELEASE_URL/ubuntu-24.04-server-cloudimg-arm64.img" -o "$BASE_DIR/aarch64.qcow2"
  curl --proto '=https' --tlsv1.2 -fL "$RELEASE_URL/ubuntu-24.04-server-cloudimg-amd64.img" -o "$BASE_DIR/x86_64.qcow2"
fi
./scripts/verify.sh

# cruxd and cruxw are built from the revision crucible.yaml names, in a fresh
# clone of the checkout so local changes never reach the machine. A worktree
# would not do: Go records the revision only when .git is a directory.
REVISION="$(sed -n 's/^agent: *"\{0,1\}\([0-9a-f]*\)"\{0,1\} *$/\1/p' crucible.yaml)"
if [[ -z "$REVISION" ]]; then
  echo "crucible.yaml names no agent" >&2
  exit 1
fi
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
CLONE="$WORK/crux"
git clone --quiet "$CRUX_DIR" "$CLONE"
git -C "$CLONE" checkout --quiet --detach "$REVISION"

TAG="$(git -C "$CLONE" describe --tags --abbrev=0 2>/dev/null | sed 's/^v//' || true)"
COMMIT="$(git -C "$CLONE" rev-parse --short HEAD)"
LDFLAGS="-X main.version=$TAG -X main.gitCommit=$COMMIT -X main.stage=machine"

# cruxd starts at boot, once containerd runs and cloud-init has written the
# enrollment data that crux passes to the instance as user data, at the path
# the local provider writes it to. cloud-final runs after multi-user.target, so
# cruxd is wanted by cloud-init.target, which is reached after it; wanted by
# multi-user.target, it would form an ordering cycle that systemd breaks by not
# starting cruxd. systemd holds the port of cruxd from early in boot and hands
# it to cruxd, so connections made while cruxd starts wait for it.
cat >"$WORK/cruxd.socket" <<'EOF'
[Unit]
Description=Crucible agent socket

[Socket]
ListenStream=2789

[Install]
WantedBy=sockets.target
EOF

cat >"$WORK/cruxd.service" <<'EOF'
[Unit]
Description=Crucible agent
Requires=containerd.service cruxd.socket
After=containerd.service cruxd.socket network-online.target cloud-final.service
Wants=network-online.target

[Service]
ExecStart=/usr/local/bin/cruxd --cruxw /usr/local/bin/cruxw --enrollment /etc/crucible/user-data
Restart=always
RestartSec=1

[Install]
WantedBy=cloud-init.target
EOF

# Each image is customized in a container of its own architecture, so the
# libguestfs appliance runs the same architecture as the image and can run its
# package manager. An image of another architecture than the host runs under
# emulation, which is slow. The container downloads containerd and what it
# needs from the Ubuntu archive of the same release, and the appliance installs
# them with no network, so the image is built from nothing but these files.
# build/ starts empty, since crux packs all of it.
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"
for pair in aarch64:arm64 x86_64:amd64; do
  arch="${pair%%:*}"
  goarch="${pair##*:}"
  mkdir -p "$WORK/$arch"
  (cd "$CLONE" && GOWORK=off CGO_ENABLED=0 GOOS=linux GOARCH="$goarch" go build -ldflags "$LDFLAGS" -o "$WORK/$arch/cruxd" ./cmd/cruxd)
  (cd "$CLONE" && GOWORK=off CGO_ENABLED=0 GOOS=linux GOARCH="$goarch" go build -ldflags "$LDFLAGS" -o "$WORK/$arch/cruxw" ./cmd/cruxw)
  cp "$BASE_DIR/$arch.qcow2" "$WORK/$arch/disk.qcow2"

  "$ENGINE" run --rm --platform "linux/$goarch" \
    -e LIBGUESTFS_BACKEND=direct \
    -v "$WORK:/work" \
    ubuntu:24.04 \
    bash -euo pipefail -c "
      apt-get update -qq
      DEBIAN_FRONTEND=noninteractive apt-get install -y -qq libguestfs-tools linux-image-generic >/dev/null
      mkdir -p /work/$arch/debs/partial
      apt-get install -y -qq --download-only -o Dir::Cache::archives=/work/$arch/debs containerd >/dev/null
      rmdir /work/$arch/debs/partial
      virt-customize -a /work/$arch/disk.qcow2 \
        --no-network \
        --copy-in /work/$arch/debs:/var/tmp \
        --run-command 'dpkg -i /var/tmp/debs/*.deb' \
        --delete /var/tmp/debs \
        --upload /work/$arch/cruxd:/usr/local/bin/cruxd \
        --upload /work/$arch/cruxw:/usr/local/bin/cruxw \
        --chmod 0755:/usr/local/bin/cruxd \
        --chmod 0755:/usr/local/bin/cruxw \
        --upload /work/cruxd.socket:/etc/systemd/system/cruxd.socket \
        --upload /work/cruxd.service:/etc/systemd/system/cruxd.service \
        --truncate /etc/subuid \
        --truncate /etc/subgid \
        --append-line '/etc/login.defs:SUB_UID_COUNT 0' \
        --append-line '/etc/login.defs:SUB_GID_COUNT 0' \
        --run-command 'systemctl enable containerd.service cruxd.socket cruxd.service'
    "

  mv "$WORK/$arch/disk.qcow2" "$BUILD_DIR/$arch.qcow2"
done

cp crucible.yaml "$BUILD_DIR/crucible.yaml"
