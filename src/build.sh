#!/bin/env bash
# SPDX-License-Identifier: MIT
# src/build.sh —— 一键编译 bins/ 里 5 个自研二进制（wb_mount wb_runcon wb_dropuid
#                 wb_trig_sock probe26）
#
# su 不在这里编：它是 phh Superuser 的 fork（tyl12/Superuser_phhusson，带 xmsu 改动）
# 用 NDK 交叉静态编译出来的，走 src/build_su.sh（需要宿主 Linux + NDK r24 + 那份源码树）。
#
# 用法：
#   在 Termux 里（推荐，就地出 aarch64 产物）：
#     pkg install clang make -y
#     sh src/build.sh                 # 产物落 ../main/bins/
#     sh src/build.sh -o /tmp/out     # 产物落指定目录（先核对再覆盖线上二进制）
#
#   在宿主机上交叉编译（Linux/macOS + Android NDK r24+）：
#     export NDK=/path/to/android-ndk-r24
#     CC=$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin/aarch64-linux-android24-clang \
#       sh src/build.sh -o /tmp/out
#
# 说明：
#   · 线上二进制的特征：ELF64 / ARM aarch64 / Android API 24 / NDK r24 / 动态链接
#     interpreter=/system/bin/linker64 / not stripped。用上面的命令可复现同一特征。
#   · 本脚本**不编译 su** —— su 是 phh superuser 的外部产物，见 README.md。

set -u

OUT=${OUT:-}
CC=${CC:-clang}
CFLAGS=${CFLAGS:--O2 -std=c11 -Wall -Wextra -fPIE -pie}
LDFLAGS=${LDFLAGS:-}

usage() {
  echo "usage: $0 [-o <outdir>]" >&2
  exit 2
}

main() {
  while [ $# -gt 0 ]; do
    case "$1" in
    -o)
      shift
      [ $# -gt 0 ] || usage
      OUT="$1"
      ;;
    *) usage ;;
    esac
    shift
  done

  SRC_DIR=$(cd "$(dirname "$0")" && pwd -P)
  [ -n "$OUT" ] || OUT="$SRC_DIR/../main/bins"
  mkdir -p "$OUT" || {
    echo "[-] 建不出输出目录：$OUT" >&2
    exit 1
  }

  command -v "$CC" >/dev/null 2>&1 || {
    echo "[-] 找不到编译器 $CC（Termux 里先 pkg install clang）" >&2
    exit 1
  }

  rc=0
  for t in wb_mount wb_runcon wb_dropuid wb_trig_sock probe26; do
    printf '[*] %-14s ' "$t"
    # shellcheck disable=SC2086
    if "$CC" $CFLAGS -o "$OUT/$t" "$SRC_DIR/$t.c" $LDFLAGS; then
      chmod 0755 "$OUT/$t"
      echo "OK  $(stat -c %s "$OUT/$t" 2>/dev/null)B"
    else
      echo "FAIL"
      rc=1
    fi
  done

  echo
  echo "[i] 产物：$OUT"
  echo "[i] su 不在此脚本编译范围内 —— 请用 src/build_su.sh（NDK 交叉，见 README.md 第三节）"
  return $rc
}

main "$@"
