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
    fi
fi

cd "$KERNEL_DIR"

echo "[+] Ensuring submodules (KernelSU / SukiSU Nova) are initialized..."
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
    CROSS_COMPILE=aarch64-linux-gnu-
    CROSS_COMPILE_ARM32=arm-linux-gnueabi-
)

echo "[+] Configuring $DEFCONFIG..."
make "${MAKE_ARGS[@]}" "$DEFCONFIG"

echo "[+] Building Image, dtbo.img, and dtbs..."
make "${MAKE_ARGS[@]}" Image dtbo.img dtbs

BOOT_OUT="$OUT_DIR/arch/arm64/boot"
[ -f "$BOOT_OUT/Image" ] || { echo "[-] Missing $BOOT_OUT/Image"; exit 1; }
[ -f "$BOOT_OUT/dtbo.img" ] || { echo "[-] Missing $BOOT_OUT/dtbo.img"; exit 1; }

echo "[+] Packaging with AnyKernel3..."
rm -f "$AK3_DIR/Image" "$AK3_DIR/dtbo.img" "$AK3_DIR/dtb" "$AK3_DIR"/*.zip
cp "$BOOT_OUT/Image" "$AK3_DIR/Image"
cp "$BOOT_OUT/dtbo.img" "$AK3_DIR/dtbo.img"
cat "$BOOT_OUT/dts/vendor/qcom/"*.dtb > "$AK3_DIR/dtb"

KVER=$(make -s -C "$KERNEL_DIR" kernelversion)
DATE_TAG=$(date +%Y%m%d-%H%M)
ZIP_NAME="Lunaris-vili-${KVER}-${DATE_TAG}.zip"

(
    cd "$AK3_DIR"
    zip -r9 "$ZIP_NAME" . -x ".git/*" ".github/*" "README.md" "LICENSE"
)

mv "$AK3_DIR/$ZIP_NAME" "$WORK_DIR/$ZIP_NAME"
echo "[+] Build complete: $WORK_DIR/$ZIP_NAME"
