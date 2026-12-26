#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
UPSTREAM_REPO="${UPSTREAM_REPO:-https://github.com/padavanonly/immortalwrt-mt798x-mtwifi.git}"
UPSTREAM_BRANCH="${UPSTREAM_BRANCH:-openwrt-25.12-flowoffload-mtwifi}"
MTWIFI_TARGET="${MTWIFI_TARGET:-mt7981}"
CONFIG_FILE="${CONFIG_FILE:-$REPO_DIR/configs/mtwifi-25.12.config}"
CONFIG_FILE="$(cd "$(dirname "$CONFIG_FILE")" && pwd)/$(basename "$CONFIG_FILE")"
XR30_PATCH_DIR="${XR30_PATCH_DIR:-$REPO_DIR/patches/mtwifi}"
XR30_PATCH_DIR="$(cd "$(dirname "$XR30_PATCH_DIR")" && pwd)/$(basename "$XR30_PATCH_DIR")"
BUILD_LABEL="${BUILD_LABEL:-xr30-nand-immortalwrt-25.12-mtwifi-$(date +%Y%m%d)}"

if [[ ! -f "$CONFIG_FILE" ]]; then
    echo "Config not found: $CONFIG_FILE" >&2
    exit 1
fi

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT
cd "$WORK_DIR"

git clone --depth=1 --branch "$UPSTREAM_BRANCH" "$UPSTREAM_REPO" src
cd src

# The mtwifi branch references a bundled datconf source archive that is absent
# from the normal OpenWrt/ImmortalWrt source mirrors. Fetch the exact committed
# copy from the original mt798x source repository before building.
DATCONF_FILE="datconf-6bb733f7.tar.bz2"
DATCONF_URL="https://raw.githubusercontent.com/hanwckf/immortalwrt-mt798x/ec1e64bfe4f24198553f53689239d03f9d701ec0/dl/datconf-6bb733f7.tar.bz2"
DATCONF_SHA256="c1632b1950407e731c8a36b14d50d6e04bed7e7218938283e06e16ac9050d20b"
mkdir -p src/dl
if [[ ! -f "src/dl/$DATCONF_FILE" ]]; then
    curl -fL --retry 3 -o "src/dl/$DATCONF_FILE" "$DATCONF_URL"
fi
printf '%s  %s\n' "$DATCONF_SHA256" "src/dl/$DATCONF_FILE" | sha256sum -c -

if compgen -G "$XR30_PATCH_DIR/*.patch" >/dev/null; then
    git apply --3way "$XR30_PATCH_DIR"/*.patch
fi

./scripts/feeds update -a
./scripts/feeds install -a

cp "$CONFIG_FILE" .config
./mtwifi_config/import-mtwifi-config.sh "$MTWIFI_TARGET"
if [[ -n "${XR30_DL_CACHE_DIR:-}" ]]; then
    echo "CONFIG_DOWNLOAD_FOLDER=\"$XR30_DL_CACHE_DIR\"" >> .config
fi
if [[ -n "${XR30_CCACHE_DIR:-}" ]]; then
    echo "CONFIG_CCACHE_DIR=\"$XR30_CCACHE_DIR\"" >> .config
fi
make defconfig

make download -j"$(nproc)" V=s

if ! make -j"$(nproc)"; then
    echo "Parallel build failed; retrying with verbose single-thread output." >&2
    make -j1 V=s
fi

OUTPUT_DIR="bin/targets/mediatek/filogic"
[[ -d "$OUTPUT_DIR" ]] || { echo "Output directory not found: $OUTPUT_DIR" >&2; exit 1; }

mkdir -p "$REPO_DIR/release"
while IFS= read -r -d '' source_file; do
    base="$(basename "$source_file")"
    case "$base" in
        *sysupgrade.itb) dest="${BUILD_LABEL}-sysupgrade.itb" ;;
        *nand-preloader.bin) dest="${BUILD_LABEL}-nand-preloader.bin" ;;
        *nand-bl31-uboot.fip) dest="${BUILD_LABEL}-nand-bl31-uboot.fip" ;;
        *) continue ;;
    esac
    cp -v "$source_file" "$REPO_DIR/release/$dest"
done < <(find "$OUTPUT_DIR" -maxdepth 1 -type f -print0)

(
    cd "$REPO_DIR/release"
    sha256sum -- * > SHA256SUMS
)

echo
echo "Build finished:"
ls -lh "$REPO_DIR/release"
