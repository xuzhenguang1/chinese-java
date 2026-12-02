#!/usr/bin/env bash
# M24 阶段5：POSIX 平台（Linux / macOS）原生构建 C VM。
# Windows 走 原生/虚拟机/构建虚拟机.ps1；本脚本供 CI ubuntu/macos job 调用。
# 复用运行时八源 + VM 三源，与 Windows 同一份源码，仅平台宏与系统库不同。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
RUNTIME="$ROOT/原生/运行时"
VM="$ROOT/原生/虚拟机"
OUT="$ROOT/构建/字节码/cjc_vm"

case "$(uname -s)" in
  Linux)  PLATFORM=-DCJK_PLATFORM_LINUX;  LIBS="-lm -lpthread" ;;
  Darwin) PLATFORM=-DCJK_PLATFORM_DARWIN; LIBS="-lm -lpthread" ;;
  *) echo "构建虚拟机：不支持的平台 $(uname -s)" >&2; exit 2 ;;
esac

CC="${CC:-clang}"
command -v "$CC" >/dev/null || { echo "构建虚拟机：未找到 $CC" >&2; exit 2; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

SOURCES=(
  "$RUNTIME/cjk_platform.c" "$RUNTIME/cjkrt.c" "$RUNTIME/gc.c"
  "$RUNTIME/值.c" "$RUNTIME/文本.c" "$RUNTIME/集合.c" "$RUNTIME/文件.c" "$RUNTIME/标准库.c"
  "$VM/vm加载.c" "$VM/vm执行.c" "$VM/vm主.c"
)

# 中文路径源文件在部分 shell 下传给 clang 会失真：复制到 ASCII 临时目录。
OBJECTS=()
i=0
for src in "${SOURCES[@]}"; do
  [ -f "$src" ] || { echo "构建虚拟机：缺少源文件 $src" >&2; exit 2; }
  cp "$src" "$TMP/src$i.c"
  "$CC" -c -std=c11 -fwrapv -fno-strict-aliasing \
    -I "$RUNTIME" -I "$VM" "$PLATFORM" -D_GNU_SOURCE \
    "$TMP/src$i.c" -o "$TMP/obj$i.o"
  OBJECTS+=("$TMP/obj$i.o")
  i=$((i+1))
done

mkdir -p "$(dirname "$OUT")"
# 编译器自身递归深，显式 64MB 栈（对齐 Windows 的 -Wl,--stack）。
case "$(uname -s)" in
  Linux)  "$CC" "${OBJECTS[@]}" $LIBS -Wl,-z,stack-size=67108864 -o "$OUT" ;;
  Darwin) "$CC" "${OBJECTS[@]}" $LIBS -Wl,-stack_size,0x4000000 -o "$OUT" ;;
esac

echo "构建虚拟机：OK  $OUT  $(wc -c < "$OUT") 字节（${#SOURCES[@]} 个源，$(uname -s)）"
