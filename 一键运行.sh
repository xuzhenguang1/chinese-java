#!/bin/sh
# M31 T05：POSIX 平台一键链路——中文源码 → 平台无关 .cjc → 本平台 C VM 运行。
# 与 一键运行.ps1 同口径；不依赖 java / PowerShell。
# 用法：
#   ./一键运行.sh 示例/hello.java
#   ./一键运行.sh 示例/hello.java -保留字节码
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

if [ "$#" -lt 1 ]; then
    echo "用法：./一键运行.sh <源文件> [-保留字节码]" >&2
    exit 2
fi
source_path=$1
keep=0
if [ "${2:-}" = "-保留字节码" ] || [ "${2:-}" = "--keep" ]; then
    keep=1
fi
[ -f "$source_path" ] || { echo "一键运行：找不到源文件 $source_path" >&2; exit 2; }

temp_dir=$(mktemp -d "${TMPDIR:-/tmp}/cjc-run.XXXXXX")
trap 'rm -rf "$temp_dir"' EXIT HUP INT TERM
bytecode="$temp_dir/program.cjc"

echo "一键运行：编译 $source_path → 平台无关字节码 ..."
"$ROOT/cjc.sh" 编译字节码 "$source_path" "$bytecode"

echo "一键运行：本平台 VM 运行 .cjc ..."
set +e
"$ROOT/cjc.sh" 运行虚拟机 "$bytecode"
code=$?
set -e

if [ "$keep" -eq 1 ]; then
    target="$ROOT/构建/字节码/$(basename "${source_path%.java}").cjc"
    mkdir -p "$(dirname "$target")"
    cp "$bytecode" "$target"
    echo "一键运行：.cjc 已保留到 $target（可拷到其他平台用 ./cjc.sh 运行虚拟机 直接跑）"
fi
exit "$code"
