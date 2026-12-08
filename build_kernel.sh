#!/usr/bin/env bash
set -euo pipefail

# End-to-end Lunaris kernel build & AnyKernel3 packaging script for Xiaomi 11T Pro (vili)

WORK_DIR="${WORK_DIR:-$(pwd)}"
KERNEL_REPO="https://github.com/croms-vili/android_kernel_xiaomi_sm8350.git"
KERNEL_BRANCH="lunaris-16"
CLANG_REPO="https://gitlab.com/crdroidandroid/android_prebuilts_clang_host_linux-x86_clang-r596125.git"
CLANG_BRANCH="16.0"
AK3_REPO="https://github.com/croms-vili/AnyKernel3.git"
AK3_BRANCH="lunaris-16"

DEFCONFIG="${DEFCONFIG:-vendor/vili_defconfig}"
JOBS="${JOBS:-$(nproc --all)}"

# If run from inside the kernel repo, use it directly; otherwise clone it
if [ -f "$WORK_DIR/Makefile" ] && [ -d "$WORK_DIR/arch/arm64/configs/vendor" ]; then
    KERNEL_DIR="$WORK_DIR"
else
    KERNEL_DIR="$WORK_DIR/android_kernel_xiaomi_sm8350"
    if [ ! -d "$KERNEL_DIR/.git" ]; then
        echo "[+] Cloning kernel ($KERNEL_BRANCH)..."
        git clone --recurse-submodules -b "$KERNEL_BRANCH" "$KERNEL_REPO" "$KERNEL_DIR"
    else
        git -C "$KERNEL_DIR" pull --ff-only || true
    fi
fi

cd "$KERNEL_DIR"

echo "[+] Ensuring submodules (KernelSU / SukiSU Nova) are initialized..."
git submodule sync --recursive
git submodule update --init --recursive

CLANG_DIR="${CLANG_DIR:-$WORK_DIR/clang-r596125}"
if [ ! -x "$CLANG_DIR/bin/clang" ]; then
    echo "[+] Cloning clang-r596125 ($CLANG_BRANCH)..."
    git clone --depth=1 -b "$CLANG_BRANCH" "$CLANG_REPO" "$CLANG_DIR"
fi

AK3_DIR="${AK3_DIR:-$WORK_DIR/AnyKernel3}"
if [ ! -d "$AK3_DIR/.git" ]; then
    echo "[+] Cloning AnyKernel3 ($AK3_BRANCH)..."
    git clone --depth=1 -b "$AK3_BRANCH" "$AK3_REPO" "$AK3_DIR"
else
    git -C "$AK3_DIR" pull --ff-only || true
fi

export PATH="$CLANG_DIR/bin:$PATH"
export ARCH=arm64
export SUBARCH=arm64
export KBUILD_BUILD_USER="${KBUILD_BUILD_USER:-lunaris}"
export KBUILD_BUILD_HOST="${KBUILD_BUILD_HOST:-vili}"

OUT_DIR="${OUT_DIR:-$KERNEL_DIR/out}"
MAKE_ARGS=(
    -j"$JOBS"
    O="$OUT_DIR"
    ARCH=arm64
    CC=clang
    LLVM=1
    LLVM_IAS=1
    TARGET_PRODUCT=vili
    CROSS_COMPILE=aarch64-linux-gnu-
    CROSS_COMPILE_ARM32=arm-linux-gnueabi-
)

LOG_FILE="${LOG_FILE:-$WORK_DIR/build.log}"
ERROR_LOG="${ERROR_LOG:-$WORK_DIR/error.log}"

on_error() {
    echo "[-] Build failed! Extracting errors to $ERROR_LOG..."
    if [ -f "$LOG_FILE" ]; then
        {
            echo "=== Errors ==="
            grep -n -B 2 -A 4 -E "error:|fatal error:|undefined reference|Stop\." "$LOG_FILE" | head -n 120 || true
            echo ""
            echo "=== Tail of $LOG_FILE ==="
            tail -n 50 "$LOG_FILE"
        } > "$ERROR_LOG"
        tail -n 30 "$ERROR_LOG"
    fi
}
trap on_error ERR

echo "[+] Configuring $DEFCONFIG..."
make "${MAKE_ARGS[@]}" "$DEFCONFIG" 2>&1 | tee "$LOG_FILE"

echo "[+] Building Image, dtbs, and modules..."
make "${MAKE_ARGS[@]}" Image dtbs modules 2>&1 | tee -a "$LOG_FILE"

MOD_STAGE="$OUT_DIR/modules_stage"
rm -rf "$MOD_STAGE"
echo "[+] Staging stripped kernel modules..."
make "${MAKE_ARGS[@]}" INSTALL_MOD_PATH="$MOD_STAGE" INSTALL_MOD_STRIP=1 modules_install 2>&1 | tee -a "$LOG_FILE"

BOOT_OUT="$OUT_DIR/arch/arm64/boot"
[ -f "$BOOT_OUT/Image" ] || { echo "[-] Missing $BOOT_OUT/Image"; exit 1; }

# Build dtbo.img from compiled *.dtbo overlays using mkdtboimg.py
if [ ! -f "$BOOT_OUT/dtbo.img" ]; then
    MKDTBOIMG="$WORK_DIR/mkdtboimg.py"
    if ! command -v mkdtboimg >/dev/null 2>&1 && [ ! -f "$MKDTBOIMG" ]; then
        echo "[+] Downloading mkdtboimg.py..."
        curl -fsSL "https://android.googlesource.com/platform/system/libufdt/+/refs/heads/main/utils/src/mkdtboimg.py?format=TEXT" | base64 -d > "$MKDTBOIMG"
    fi
    DTBO_FILES=("$BOOT_OUT/dts/vendor/qcom/"*.dtbo)
    if [ -e "${DTBO_FILES[0]}" ]; then
        echo "[+] Creating dtbo.img..."
        if command -v mkdtboimg >/dev/null 2>&1; then
            mkdtboimg create "$BOOT_OUT/dtbo.img" --page_size=4096 "${DTBO_FILES[@]}"
        else
            python3 "$MKDTBOIMG" create "$BOOT_OUT/dtbo.img" --page_size=4096 "${DTBO_FILES[@]}"
        fi
    fi
fi

echo "[+] Packaging with AnyKernel3..."
rm -rf "$AK3_DIR/Image" "$AK3_DIR/dtbo.img" "$AK3_DIR/dtb" "$AK3_DIR"/*.zip \
       "$AK3_DIR/modules" "$AK3_DIR/vendor_ramdisk" \
       "$AK3_DIR/boot-files" "$AK3_DIR/vendor_boot-files"
cp "$BOOT_OUT/Image" "$AK3_DIR/Image"
[ -f "$BOOT_OUT/dtbo.img" ] && cp "$BOOT_OUT/dtbo.img" "$AK3_DIR/dtbo.img"
cat "$BOOT_OUT/dts/vendor/qcom/"*.dtb > "$AK3_DIR/dtb"

mkdir -p "$AK3_DIR/modules/vendor/lib/modules" "$AK3_DIR/vendor_ramdisk/lib/modules"
find "$MOD_STAGE/lib/modules" -type f -name '*.ko' -exec cp -f {} "$AK3_DIR/modules/vendor/lib/modules/" \;

BOOT_KERNEL_MODULES=(
    fts_touch_spi.ko
    adsp_loader_dlkm.ko
    apr_dlkm.ko
    hwid.ko
    mmhardware_sysfs_dlkm.ko
    msm_drm.ko
    q6_notifier_dlkm.ko
    q6_pdr_dlkm.ko
    qti_battery_charger_main.ko
    snd_event_dlkm.ko
    xiaomi_touch.ko
)
for mod in "${BOOT_KERNEL_MODULES[@]}"; do
    if [ -f "$AK3_DIR/modules/vendor/lib/modules/$mod" ]; then
        cp -f "$AK3_DIR/modules/vendor/lib/modules/$mod" "$AK3_DIR/vendor_ramdisk/lib/modules/$mod"
    else
        echo "[-] Warning: missing first-stage module $mod" >&2
    fi
done

KVER=$(make -s -C "$KERNEL_DIR" kernelversion)
DATE_TAG=$(date +%Y%m%d-%H%M)
ZIP_NAME="Lunaris-vili-${KVER}-${DATE_TAG}.zip"

(
    cd "$AK3_DIR"
    zip -r9 "$ZIP_NAME" . -x ".git/*" ".github/*" "README.md" "LICENSE"
)

mv "$AK3_DIR/$ZIP_NAME" "$WORK_DIR/$ZIP_NAME"
echo "[+] Build complete: $WORK_DIR/$ZIP_NAME"
