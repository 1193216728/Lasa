#!/bin/sh
# LSTicker 设备端编译脚本（roothide / Dopamine 通用）
# 用法：sh /var/tmp/build-on-device.sh
set -e

THEOS_DIR=/var/theos
WORK=/var/tmp/lsticker-build
SDK_VER=iPhoneOS16.5.sdk
REPO=https://github.com/1193216728/Lasa.git

say()  { printf '\n\033[1;36m==> %s\033[0m\n' "$1"; }
ok()   { printf '    \033[1;32m%s\033[0m\n' "$1"; }
warn() { printf '\033[1;33m[!] %s\033[0m\n' "$1"; }
die()  { printf '\033[1;31m[x] %s\033[0m\n' "$1"; exit 1; }

say "0/7 环境检查"
echo "    用户: $(id -un)  UID: $(id -u)"
echo "    系统: $(uname -s) $(uname -m)"
[ "$(id -u)" = "0" ] || warn "不是 root，安装依赖可能失败，建议先 sudo -i"

say "1/7 安装依赖"
apt-get update -q >/dev/null 2>&1 || warn "apt update 失败，继续尝试安装"
for pkg in clang llvm ld64 cctools-port cctools make git ldid xz-utils unzip curl coreutils; do
    if apt-get install -y "$pkg" >/dev/null 2>&1; then
        ok "$pkg"
    fi
done

command -v clang >/dev/null 2>&1 || die "clang 没装上，检查 Cydia/Sileo 源"
command -v make  >/dev/null 2>&1 || die "make 没装上"
command -v ldid  >/dev/null 2>&1 || warn "ldid 没装上，签名可能失败"
command -v clang >/dev/null && echo "    clang: $(clang --version | head -1)"
command -v ld64  >/dev/null && echo "    ld64 已就位" || echo "    ld64 未找到，尝试用 clang 内置链接器"

say "2/7 安装 Theos"
if [ ! -f "$THEOS_DIR/makefiles/common.mk" ]; then
    rm -rf "$THEOS_DIR"
    git clone --depth 1 --recursive https://github.com/theos/theos.git "$THEOS_DIR" \
        || die "Theos 下载失败"
    ok "Theos 已安装到 $THEOS_DIR"
else
    ok "Theos 已存在，跳过"
fi
export THEOS="$THEOS_DIR"

say "3/7 下载 iOS SDK（约 260MB，耐心等）"
if [ ! -d "$THEOS/sdks/$SDK_VER" ]; then
    mkdir -p "$THEOS/sdks"
    rm -rf /var/tmp/sdks
    if git clone --depth 1 --filter=blob:none --sparse \
            https://github.com/theos/sdks.git /var/tmp/sdks >/dev/null 2>&1; then
        ( cd /var/tmp/sdks && git sparse-checkout set "$SDK_VER" ) || warn "sparse checkout 失败"
    else
        warn "稀疏克隆不支持，改用完整克隆（会很大）"
        git clone --depth 1 https://github.com/theos/sdks.git /var/tmp/sdks \
            || die "SDK 下载失败"
    fi
    mv "/var/tmp/sdks/$SDK_VER" "$THEOS/sdks/" 2>/dev/null || true
fi
[ -d "$THEOS/sdks/$SDK_VER" ] || die "SDK 没有就位"
ok "SDK: $SDK_VER"

say "4/7 拉取工程"
rm -rf "$WORK"
git clone --depth 1 "$REPO" "$WORK" || die "工程拉取失败"
cd "$WORK"
ok "已拉取到 $WORK"

say "5/7 编译"
make package THEOS="$THEOS" THEOS_PACKAGE_SCHEME=rootless FINALPACKAGE=1 \
    || die "编译失败，把上面的报错发给我"

say "6/7 检查产物架构"
DEB=$(ls packages/*.deb 2>/dev/null | head -1)
[ -n "$DEB" ] || die "没有生成 deb"
rm -rf /var/tmp/checkdylib && mkdir -p /var/tmp/checkdylib
dpkg-deb -x "$DEB" /var/tmp/checkdylib 2>/dev/null || true
DYLIB=$(find /var/tmp/checkdylib -name '*.dylib' | head -1)
if [ -n "$DYLIB" ]; then
    echo "    $DYLIB"
    sub=$(od -An -tx1 -j8 -N4 "$DYLIB" 2>/dev/null | tr -d ' \n')
    case "$sub" in
        02000080) echo "    cpusubtype = 0x80000002  OK arm64e" ;;
        02000000) echo "    cpusubtype = 0x00000002  真 arm64e 代码，header 待补" ;;
        "")       echo "    (od 不可用，跳过架构检查)" ;;
        *)        echo "    cpusubtype raw = $sub" ;;
    esac
fi

say "7/7 完成"
echo
echo "    deb: $WORK/$DEB"
echo
echo "    安装:  dpkg -i \"$WORK/$DEB\""
echo "    然后:  respring"
echo
