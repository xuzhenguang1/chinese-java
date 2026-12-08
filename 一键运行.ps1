# M30 T04：发布包内一键体验——中文源码 → 平台无关 .cjc → 本平台预编译 VM 运行。
# 用户解压发布包后无需安装 clang、无需源码编译 VM：三平台 VM 随包放在
# 原生\虚拟机\预编译\<平台>\，驱动 运行虚拟机 自动探测。
# 用法：
#   .\一键运行.ps1 示例\hello.java
#   .\一键运行.ps1 示例\hello.java -保留字节码        # 保留 .cjc 供拷到其他平台运行
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$源文件,
    [switch]$保留字节码
)

$ErrorActionPreference = "Stop"
if ($env:OS -eq "Windows_NT") { chcp 65001 | Out-Null }
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$根 = $PSScriptRoot
if (-not (Test-Path -LiteralPath $源文件)) {
    Write-Output "一键运行：找不到源文件 $源文件"
    exit 2
}

# 输出 .cjc 到 ASCII 临时路径，规避中文文件名在非 UTF-8 ACP 机器上传给 exe 乱码。
$临时名 = "cjc-run-" + [guid]::NewGuid().ToString("N") + ".cjc"
$cjc = Join-Path ([System.IO.Path]::GetTempPath()) $临时名

Write-Output "一键运行：编译 $源文件 → 平台无关字节码 ..."
& (Join-Path $根 "cjc.ps1") 原生 编译字节码 $源文件 $cjc
if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $cjc)) {
    Write-Output "一键运行：编译 .cjc 失败（退出码 $LASTEXITCODE）。"
    exit 1
}

Write-Output "一键运行：本平台 VM 运行 .cjc ..."
& (Join-Path $根 "cjc.ps1") 原生 运行虚拟机 $cjc
$码 = $LASTEXITCODE

if ($保留字节码) {
    $目标 = Join-Path $根 "构建\字节码\$([System.IO.Path]::GetFileNameWithoutExtension($源文件)).cjc"
    New-Item -ItemType Directory -Force (Split-Path $目标) | Out-Null
    Copy-Item -LiteralPath $cjc -Destination $目标 -Force
    Write-Output "一键运行：.cjc 已保留到 $目标（可拷到其他平台用 原生 运行虚拟机 直接跑）"
} else {
    Remove-Item -LiteralPath $cjc -Force -ErrorAction SilentlyContinue
}
exit $码
