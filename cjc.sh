#!/bin/sh
# M31 T05：POSIX 平台最小入口——不依赖 java / PowerShell，直接调用随包自举编译器与 C VM。
# 覆盖三条核心路径：编译字节码 / 运行虚拟机 / 编译模块字节码（M32 起多源也免 JDK）。
# 用法：
#   ./cjc.sh 编译字节码 示例/hello.java 构建/hello.cjc
#   ./cjc.sh 运行虚拟机 构建/hello.cjc
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

case "$(uname -s)" in
    Linux)  PLATFORM=linux;  BOOT_NAME=自举前端 ;;
    Darwin) PLATFORM=darwin; BOOT_NAME=自举前端.macos ;;
    *) echo "cjc.sh：不支持的平台 $(uname -s)" >&2; exit 2 ;;
esac

find_first() {
    for candidate in "$@"; do
        if [ -f "$candidate" ]; then
            printf '%s' "$candidate"
            return 0
        fi
    done
    return 1
}

hex_to_bin() {
    # 纯 awk 解码：每两字符一个字节，不依赖 xxd/python3；%c 按数值输出字节（含 NUL）。
    # LC_ALL=C 必须显式固定：UTF-8 locale 下 printf "%c" 对 128..255 会输出多字节字符，破坏字节码。
    LC_ALL=C awk '
        {
            line = $0
            gsub(/[[:space:]]/, "", line)
            for (i = 1; i <= length(line); i += 2) {
                hi = index("0123456789ABCDEF", toupper(substr(line, i, 1))) - 1
                lo = index("0123456789ABCDEF", toupper(substr(line, i + 1, 1))) - 1
                if (hi < 0 || lo < 0) { exit 1 }
                printf "%c", hi * 16 + lo
            }
        }
    ' "$1" > "$2"
}

abs_path() {
    case "$1" in
        /*) printf '%s' "$1" ;;
        *)  printf '%s/%s' "$(pwd)" "$1" ;;
    esac
}

rel_to_root() {
    abs=$(abs_path "$1")
    case "$abs" in
        "$ROOT"/*) printf '%s' "${abs#"$ROOT"/}" ;;
        *)         printf '%s' "$abs" ;;
    esac
}

CMD=${1:-}
shift || true

case "$CMD" in
    编译字节码)
        [ "$#" -ge 2 ] || { echo "用法：./cjc.sh 编译字节码 <源文件> <输出.cjc>" >&2; exit 2; }
        source_path=$1
        output_path=$2
        [ -f "$source_path" ] || { echo "cjc.sh：找不到源文件 $source_path" >&2; exit 2; }
        boot=$(find_first "$ROOT/原生/自举/预编译/$PLATFORM/$BOOT_NAME" "$ROOT/构建/自举/$PLATFORM/$BOOT_NAME") || {
            echo "cjc.sh：未找到 $PLATFORM 自举编译器；请先用 cjc.ps1 构建，或从发布包取预编译二进制。" >&2
            exit 2
        }
        chmod +x "$boot" 2>/dev/null || true
        temp_dir=$(mktemp -d "${TMPDIR:-/tmp}/cjc-sh.XXXXXX")
        trap 'rm -rf "$temp_dir"' EXIT HUP INT TERM
        hex_file="$temp_dir/boot.hex"
        bin_file="$temp_dir/boot.cjc"
        src_rel=$(rel_to_root "$source_path")
        (cd "$ROOT" && "$boot" 编译字节码 "$ROOT" "$src_rel" "$hex_file") || {
            echo "cjc.sh：自举编译器生成 hex 失败。" >&2
            exit 1
        }
        [ -f "$hex_file" ] || { echo "cjc.sh：自举编译器未产出 hex。" >&2; exit 1; }
        hex_to_bin "$hex_file" "$bin_file" || { echo "cjc.sh：hex 解码失败。" >&2; exit 1; }
        mkdir -p "$(dirname "$output_path")"
        cp "$bin_file" "$output_path"
        echo "已生成字节码：$output_path（自举，$(wc -c < "$bin_file" | tr -d ' ') 字节）"
        ;;
    运行虚拟机)
        [ "$#" -ge 1 ] || { echo "用法：./cjc.sh 运行虚拟机 <.cjc 文件...>" >&2; exit 2; }
        vm=$(find_first "$ROOT/原生/虚拟机/预编译/$PLATFORM/cjc_vm" "$ROOT/构建/字节码/cjc_vm") || {
            echo "cjc.sh：未找到 $PLATFORM C VM；请先构建虚拟机，或使用发布包自带的预编译 VM。" >&2
            exit 2
        }
        chmod +x "$vm" 2>/dev/null || true
        exec "$vm" "$@"
        ;;
    编译模块字节码)
        [ "$#" -ge 3 ] || { echo "用法：./cjc.sh 编译模块字节码 <输出.cjc> <入口源文件> <其他源文件...>" >&2; exit 2; }
        output_path=$1
        shift
        boot=$(find_first "$ROOT/原生/自举/预编译/$PLATFORM/$BOOT_NAME" "$ROOT/构建/自举/$PLATFORM/$BOOT_NAME") || {
            echo "cjc.sh：未找到 $PLATFORM 自举编译器；请先用 cjc.ps1 构建，或从发布包取预编译二进制。" >&2
            exit 2
        }
        chmod +x "$boot" 2>/dev/null || true
        temp_dir=$(mktemp -d "${TMPDIR:-/tmp}/cjc-sh-mod.XXXXXX")
        trap 'rm -rf "$temp_dir"' EXIT HUP INT TERM
        hex_file="$temp_dir/boot.hex"
        bin_file="$temp_dir/boot.cjc"
        list_file="$temp_dir/sources"
        : > "$list_file"
        for source_path in "$@"; do
            [ -f "$source_path" ] || { echo "cjc.sh：找不到源文件 $source_path" >&2; exit 2; }
            printf '%s\n' "$(rel_to_root "$source_path")" >> "$list_file"
        done
        set --
        while IFS= read -r source_rel; do
            set -- "$@" "$source_rel"
        done < "$list_file"
        (cd "$ROOT" && "$boot" 编译模块字节码 "$ROOT" "$hex_file" "$@") || {
            echo "cjc.sh：自举编译器多源生成 hex 失败。" >&2
            exit 1
        }
        [ -f "$hex_file" ] || { echo "cjc.sh：自举编译器未产出 hex。" >&2; exit 1; }
        hex_to_bin "$hex_file" "$bin_file" || { echo "cjc.sh：hex 解码失败。" >&2; exit 1; }
        mkdir -p "$(dirname "$output_path")"
        cp "$bin_file" "$output_path"
        echo "已生成字节码：$output_path（自举多源，$(wc -c < "$bin_file" | tr -d ' ') 字节）"
        ;;
    *)
        echo "cjc.sh：未知命令「$CMD」。支持：编译字节码 / 运行虚拟机 / 编译模块字节码。" >&2
        exit 2
        ;;
esac
