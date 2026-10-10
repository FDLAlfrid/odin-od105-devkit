#!/bin/bash
# SPDX-License-Identifier: MIT
# verify_repro.sh —— 为「main/bins/su 可由本仓库源码重建」这条强断言提供验证记录
#
# 做什么：用 src/build_su.sh 从随包源码重编 su，strip 后与 main/bins/su 逐字节比对。
# 为什么需要它：README / src/README 里写了「字节级一致」，那是很强的断言。
#   断言要有可复核的记录支撑 —— 本脚本 + 它产出的日志就是这个记录。
#
# 用法：
#   bash src/verify_repro.sh                 # 日志写到 src/verify/repro-<UTC日期>.log
#   bash src/verify_repro.sh -o /path/log    # 指定日志文件
#
# 依赖：宿主 Linux + Android NDK r24（同 build_su.sh）。没有 NDK 会直接退出并说明。
#
# 注意：本脚本只验证「随包源码 → 随包二进制」这一条。它不验证「随包源码 == 上游
#       原始源码」—— 那是另一回事，靠 THIRD_PARTY_LICENSES.md 里的溯源说明。
set -u

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd -P)
ROOT_DIR=$(cd "$SCRIPT_DIR/.." && pwd -P)
REF="$ROOT_DIR/main/bins/su"
LOG=${LOG:-}

usage() { echo "usage: $0 [-o <logfile>]" >&2; exit 2; }
while [ $# -gt 0 ]; do
  case "$1" in
    -o) shift; [ $# -gt 0 ] || usage; LOG="$1" ;;
    *) usage ;;
  esac
  shift
done

[ -n "$LOG" ] || LOG="$SCRIPT_DIR/verify/repro-$(date -u +%Y%m%dT%H%M%SZ).log"
mkdir -p "$(dirname "$LOG")" || exit 1

say() { echo "$@"; echo "$@" >> "$LOG"; }

say "=== su 复现验证 ==="
say "时间(UTC)   : $(date -u '+%Y-%m-%d %H:%M:%S')"
say "仓库根      : $ROOT_DIR"
if [ -n "${CC:-}" ]; then
  say "工具链(CC)  : $CC"
  say "  目标      : $($CC -dumpmachine 2>/dev/null || echo '?')"
  say "  版本      : $($CC --version 2>/dev/null | head -1)"
else
  say "工具链(CC)  : 未指定，由 build_su.sh 自行探测（见下方输出）"
fi
say "基准二进制  : main/bins/su"
say "期望 sha256 : $(sha256sum "$REF" 2>/dev/null | cut -d' ' -f1)"
say "期望大小    : $(stat -c %s "$REF" 2>/dev/null) B"
say

# 工作目录放在仓库内，不用 mktemp：某些沙箱/容器里 /tmp 在父子进程间不是同一视图，
# 会出现「子进程的产物父进程读不到」的假失败。
WORK="$SCRIPT_DIR/verify/.work"
rm -rf "$WORK"; mkdir -p "$WORK" || exit 1
trap 'rm -rf "$WORK"' EXIT

say "--- ① 从随包源码重编（build_su.sh，含 strip） ---"
if OUT="$WORK" bash "$SCRIPT_DIR/build_su.sh" >> "$LOG" 2>&1; then
  say "重编: 成功"
else
  say "重编: 失败（详见上方 build_su.sh 输出；常见原因是没装 NDK r24）"
  say "结论: INCONCLUSIVE —— 断言未被验证，也未被否证"
  exit 1
fi
say

BUILT="$WORK/su"
say "--- ② 与 main/bins/su 逐字节比对 ---"
if cmp -s "$BUILT" "$REF"; then
  VERDICT="PASS"
  say "cmp        : 相同"
else
  VERDICT="FAIL"
  say "cmp        : 不同"
fi
say "重编 sha256: $(sha256sum "$BUILT" | cut -d' ' -f1)"
say "重编大小  : $(stat -c %s "$BUILT") B"
say "基准 sha256: $(sha256sum "$REF" | cut -d' ' -f1)"
say "基准大小  : $(stat -c %s "$REF") B"
say
say "结论: $VERDICT"

[ "$VERDICT" = PASS ] || exit 1
exit 0
