#!/bin/sh
# M31 T05 + M32 T04.2：POSIX 平台一键链路——中文源码 → 平台无关 .cjc → 本平台 C VM 运行。
# 单源用 编译字节码；多源（入口 + 其余源）用 编译模块字节码。不依赖 java / PowerShell。
# 用法：
#   ./一键运行.sh 示例/hello.java
#   ./一键运行.sh 示例/multi/main.java 示例/multi/greeting.java
#   ./一键运行.sh 示例/multi/main.java 示例/multi/greeting.java -保留字节码
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

if [ "$#" -lt 1 ]; then
    echo "用法：./一键运行.sh <源文件> [<其他源文件...>] [-保留字节码]" >&2
    exit 2
fi

temp_dir=$(mktemp -d "${TMPDIR:-/tmp}/cjc-run.XXXXXX")
trap 'rm -rf "$temp_dir"' EXIT HUP INT TERM
sources_file="$temp_dir/sources"
: > "$sources_file"
keep=0
for arg in "$@"; do
    case "$arg" in
        -保留字节码|--keep) keep=1 ;;
        *) printf '%s\n' "$arg" >> "$sources_file" ;;
    esac
done
if [ ! -s "$sources_file" ]; then
    echo "一键运行：缺少源文件" >&2
    exit 2
fi
IFS= read -r entry_source < "$sources_file"
if [ ! -f "$entry_source" ]; then
    echo "一键运行：找不到源文件 $entry_source" >&2
    exit 2
fi

set --
while IFS= read -r source_path; do
    set -- "$@" "$source_path"
done < "$sources_file"

bytecode="$temp_dir/program.cjc"
if [ "$#" -ge 2 ]; then
    echo "一键运行：编译 $# 个源文件（多源）→ 平台无关字节码 ..."
    "$ROOT/cjc.sh" 编译模块字节码 "$bytecode" "$@"
else
    echo "一键运行：编译 $entry_source → 平台无关字节码 ..."
    "$ROOT/cjc.sh" 编译字节码 "$entry_source" "$bytecode"
fi

echo "一键运行：本平台 VM 运行 .cjc ..."
set +e
"$ROOT/cjc.sh" 运行虚拟机 "$bytecode"
code=$?
set -e

if [ "$keep" -eq 1 ]; then
    target="$ROOT/构建/字节码/$(basename "${entry_source%.java}").cjc"
    mkdir -p "$(dirname "$target")"
    cp "$bytecode" "$target"
    echo "一键运行：.cjc 已保留到 $target（可拷到其他平台用 ./cjc.sh 运行虚拟机 直接跑）"
fi
exit "$code"
