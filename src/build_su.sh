#!/bin/bash
# build_su.sh —— 交叉编译 su（aarch64，静态）
#
# 源码随包附在本仓库 src/Superuser_phhusson/，是 phh Superuser 的 fork
# （tyl12/Superuser_phhusson，HEAD 02959e6，带 xmsu 改动）。
# 真正参与编译的是它的 Superuser/jni 子树。
# main/bins/su（sha256 9646e8da…）就是这份源码编出来的，二进制里能看到
# /data/xmsu、u:r:xmsu:s0、/dev/xmsu/xmsu 这些 fork 特征串。
# 复现是否成立，用 src/verify_repro.sh 验（重编 → 与 main/bins/su 比对），
# 验证记录见 src/verify/*.log。
#
# 为什么不用 ndk-build：jni/Android.mk 依赖 AOSP 变量（TARGET_OUT_*）、
# libcutils/libselinux/libsepol 静态库，以及 AOSP 树里的 jni/libselinux 构建脚本，
# NDK 独立环境跑不通。这里改为**直接用 NDK clang 编译同一组源文件**，
# 唯一的 AOSP 依赖（libselinux 的 setexeccon/setfilecon/setfscreatecon）
# 由同目录的 su_stub_selinux.c 补上。
#
# 用法（在宿主 Linux 上，需要 Android NDK r24）：
#     bash build_su.sh
#
# 四个路径都可以用环境变量覆盖：
#     NDK_BIN     NDK 的 toolchains/llvm/prebuilt/linux-x86_64/bin 目录
#     SRC_ROOT    Superuser_phhusson/Superuser/jni
#     OUT         产物输出目录（默认脚本所在目录）
#     PKG         授权 APK 包名（决定 -DREQUESTOR，必须与装上的 APK 一致）
set -u

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd -P)

# 编译器：目标是 aarch64 / Android。
#   ① CC 环境变量优先；
#   ② 否则在 PATH 里找 aarch64-linux-android*-clang；
#   ③ 否则按 NDK_BIN（或 NDK）指到的目录找；
#   ④ 否则试 PATH 里的 clang —— 但**只在它确实是 aarch64 目标时才接受**
#      （Termux 里的 clang 就是 aarch64，可以原生编；宿主 x86_64 的 clang 不行）。
#
# ⚠️ 不要无条件回退到宿主 clang/gcc：它们是 x86_64、不带 Android sysroot，
#    会以 "PATH_MAX undeclared" 之类的方式失败，报错完全指不到真正的原因。
cc_is_aarch64() {
  local m
  m=$("$1" -dumpmachine 2>/dev/null) || return 1
  case "$m" in aarch64*) return 0 ;; *) return 1 ;; esac
}

pick_cc() {
  local c base
  if [ -n "${CC:-}" ]; then
    command -v "$CC" >/dev/null 2>&1 && { echo "$CC"; return 0; }
    [ -x "$CC" ] && { echo "$CC"; return 0; }
  fi
  for c in aarch64-linux-android24-clang aarch64-linux-android23-clang \
           aarch64-linux-android21-clang aarch64-linux-android-clang; do
    if command -v "$c" >/dev/null 2>&1; then command -v "$c"; return 0; fi
  done
  base="${NDK_BIN:-}"
  [ -n "$base" ] || base="${NDK:+$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin}"
  if [ -n "$base" ]; then
    for c in aarch64-linux-android24-clang aarch64-linux-android21-clang; do
      [ -x "$base/$c" ] && { echo "$base/$c"; return 0; }
    done
  fi
  for c in clang cc; do
    if command -v "$c" >/dev/null 2>&1 && cc_is_aarch64 "$c"; then
      command -v "$c"; return 0
    fi
  done
  return 1
}

if ! CC=$(pick_cc); then
  echo "[-] 没找到 aarch64 的 Android 交叉编译器。" >&2
  echo "    任选其一：" >&2
  echo "      · 把 NDK r24 的 <ndk>/toolchains/llvm/prebuilt/linux-x86_64/bin 加入 PATH" >&2
  echo "      · NDK_BIN=<该目录> bash build_su.sh" >&2
  echo "      · CC=<aarch64-linux-android24-clang 的完整路径> bash build_su.sh" >&2
  echo "      · 或在 Termux 里原生编译（那里的 clang 本身就是 aarch64）" >&2
  echo "    不会回退到宿主 x86_64 的 clang/gcc —— 它们编不出 Android aarch64 产物。" >&2
  exit 1
fi
command -v "$CC" >/dev/null 2>&1 || { echo "[-] 编译器不可用：$CC" >&2; exit 1; }
SRC_ROOT=${SRC_ROOT:-"$SCRIPT_DIR/Superuser_phhusson/Superuser/jni"}
OUT=${OUT:-$SCRIPT_DIR}
PKG=${PKG:-me.phh.superuser}
STUB="$SCRIPT_DIR/su_stub_selinux.c"

[ -d "$SRC_ROOT" ] || { echo "[-] 找不到 su 源码树：$SRC_ROOT" >&2; exit 1; }
[ -f "$STUB" ]     || { echo "[-] 找不到 $STUB" >&2; exit 1; }
command -v "$CC" >/dev/null 2>&1 || { echo "[-] 找不到编译器：$CC" >&2; exit 1; }
mkdir -p "$OUT" || exit 1

cd "$SRC_ROOT" || exit 1

SRCS="su/su.c su/daemon.c su/activity.c su/db.c su/utils.c su/pts.c su/hacks.c su/binds.c sqlite3/sqlite3.c"

# ★ -fno-emulated-tls 是必须的，否则 su 在 Android 7（Bionic）静态启动时直接 abort：
#      error: "<path>": executable's TLS segment is underaligned:
#             alignment is 8, needs to be at least 64 for ARM64 Bionic
#   原因：NDK r24 的 aarch64-linux-android* triple 默认启用**模拟 TLS（emutls）**，
#   源码里的 __thread 变量会被编译成 __emutls_v.NAME（普通 .data 变量 + 运行时
#   malloc 块），根本不会进 .tdata/.tbss —— 于是 PT_TLS 只剩下 Bionic 自己的 8 字节
#   对齐=8 的段，__init_static_tls() 的 __bionic_check_tls_alignment() 直接判失败。
#   实测：不加该 flag → PT_TLS align=0x8；加上后 + su_stub_selinux.c 里那个
#   aligned(64) 的 __thread 变量 → PT_TLS align=0x40，检查通过。
CFLAGS_COMMON="-O2 -std=gnu11 -fno-emulated-tls -DSQLITE_OMIT_LOAD_EXTENSION -DREQUESTOR=\"$PKG\" -Ilibselinux/include -Isqlite3 -Isu"

echo "[*] CC      = $CC"
echo "[*] 源码树  = $SRC_ROOT"
echo "[*] 源文件  = $SRCS + su_stub_selinux.c"
echo "[*] 输出    = $OUT/su"
echo "[*] REQUESTOR = $PKG"
echo

echo "=== ① 静态链接 -static（与 LOCAL_FORCE_STATIC_EXECUTABLE 对齐） ==="
# shellcheck disable=SC2086
$CC $CFLAGS_COMMON -static -o "$OUT/su" $SRCS "$STUB" 2> "$OUT/su_build_static.log"
RC=$?
if [ $RC -eq 0 ]; then
    echo "[+] 静态链接成功"
    MODE=static
else
    echo "[-] 静态链接失败（RC=$RC），回退动态 PIE"
    tail -20 "$OUT/su_build_static.log"
    echo "=== ② 回退 -pie -fPIE ==="
    # shellcheck disable=SC2086
    $CC $CFLAGS_COMMON -pie -fPIE -o "$OUT/su" $SRCS "$STUB" 2> "$OUT/su_build_pie.log"
    RC=$?
    if [ $RC -ne 0 ]; then
        echo "[-] 动态链接也失败（RC=$RC）"
        tail -30 "$OUT/su_build_pie.log"
        exit 1
    fi
    echo "[+] 动态 PIE 链接成功（注意：动态版不能脱离 linker64 使用）"
    MODE=pie
fi

chmod 0755 "$OUT/su"

# strip：线上的 main/bins/su 是 stripped（1435200B）。留一份未 strip 的后备，
# 再用 NDK 的 llvm-strip 就地剥 —— 结果与线上 **字节级一致**（2026-10-07 实测：
# 未 strip 5946616B 与原 build/su.unstripped 相同；strip 后 sha256 =
# 9646e8da6d798e89891eb26daa47cddb215531361e1f8a7ef4abe7fc2d73f948，与线上相同）。
STRIP=${STRIP:-$(dirname "$CC")/llvm-strip}
if [ -x "$STRIP" ]; then
    cp -f "$OUT/su" "$OUT/su.unstripped" || true
    "$STRIP" "$OUT/su" && echo "[+] 已 strip（未 strip 版留作 $OUT/su.unstripped）"
else
    echo "[!] 没找到 llvm-strip（$STRIP），产物保留符号表，比线上大 ~4.5MB" >&2
fi

echo
echo "[+] 模式   = $MODE"
ls -l "$OUT/su"
file "$OUT/su" 2>/dev/null
sha256sum "$OUT/su"
echo
echo "[i] 期望值：1435200B / stripped / 9646e8da6d798e89891eb26daa47cddb215531361e1f8a7ef4abe7fc2d73f948"
echo
echo "[*] 自检（应能同时看到 phh 授权端与 xmsu fork 的特征串）："
strings -a "$OUT/su" | grep -E "^(SUPERUSER|--daemon|su)$|me\.phh\.superuser|/data/xmsu|u:r:xmsu:s0" | sort -u
echo
echo "[i] 覆盖线上的 main/bins/su 前，先 cmp 一下；换二进制后必须重跑整条链验证："
echo "    daemon 域仍为 u:r:shell:s0、su -c id 仍返回 uid=0、授权弹窗仍能起来。"
exit 0
