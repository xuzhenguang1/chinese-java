# M24 阶段4：自举字节码两代不动点验证。
#
# 口径（ADR-027 / M24 spec）：
#   第一代 g1 = 参考前端编译「自举前端.java」生成的 .cjc
#   第二代 g2 = C VM 运行 g1，让它编译自己生成的 .cjc
#   g1 与 g2 必须逐字节一致（SHA256 相同）
#
# 关键陷阱（均已在本脚本规避）：
#   1. 路径必须用正斜杠 ASCII：Windows 下 mingw argv 对反斜杠/中文会失真，
#      g1/g2 的源路径常量会不同，误判为不动点失败。
#   2. 自举生成器只产出 hex 文本，需本地解码为二进制 .cjc。
#   3. 编译器自身递归很深，cjc_vm.exe 需以 64MB 栈链接（构建脚本已处理）。
#   4. 自举前端源码需复制到 ASCII 短路径，避免中文路径解析问题。
param([string]$根目录 = (Resolve-Path "$PSScriptRoot\..\..").Path)

$ErrorActionPreference = "Stop"
if ($env:OS -eq "Windows_NT") { chcp 65001 | Out-Null }
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

function Hex转字节([string]$Hex文本, [string]$输出路径) {
    $净 = $Hex文本.Trim()
    if ($净.Length % 2 -ne 0) { throw "hex 长度为奇数" }
    $字节 = New-Object byte[] ($净.Length / 2)
    for ($i = 0; $i -lt $字节.Length; $i++) {
        $字节[$i] = [System.Convert]::ToByte($净.Substring($i * 2, 2), 16)
    }
    [System.IO.File]::WriteAllBytes($输出路径, $字节)
    return $字节.Length
}

$源 = Join-Path $根目录 "原生\自举\自举前端.java"
$自举exe = Join-Path $根目录 "构建\自举\自举前端.exe"
$虚拟机 = Join-Path $根目录 "构建\字节码\cjc_vm.exe"
$临时 = if ($env:OS -eq "Windows_NT") { "C:\temp\m24fixed" } else { "/tmp/m24fixed" }
if (Test-Path $临时) { [System.IO.Directory]::Delete($临时, $true) }
New-Item -ItemType Directory -Force $临时 | Out-Null

$短源 = "C:/temp/m24fixed/boot.java"
Copy-Item $源 (Join-Path $临时 "boot.java") -Force

# 路径统一正斜杠，保证 g1/g2 源路径常量一致。
$根正 = $根目录.Replace("\", "/")
$g1hex = Join-Path $临时 "g1.hex"
$g1bin = Join-Path $临时 "g1.cjc"
$g2hex = Join-Path $临时 "g2.hex"
$g2bin = Join-Path $临时 "g2.cjc"

$自举输出 = & $自举exe 编译字节码 $根正 $短源 $g1hex 2>&1
if (-not (Test-Path $g1hex)) {
    Write-Output "自举不动点：第一代生成失败：$自举输出"
    exit 1
}
$长度1 = Hex转字节 ([System.IO.File]::ReadAllText($g1hex, [System.Text.Encoding]::UTF8)) $g1bin

$vm输出 = & $虚拟机 $g1bin -- 编译字节码 $根正 $短源 $g2hex 2>&1
if (-not (Test-Path $g2hex)) {
    Write-Output "自举不动点：第二代生成失败：$vm输出"
    exit 1
}
$长度2 = Hex转字节 ([System.IO.File]::ReadAllText($g2hex, [System.Text.Encoding]::UTF8)) $g2bin

$哈1 = (Get-FileHash $g1bin -Algorithm SHA256).Hash
$哈2 = (Get-FileHash $g2bin -Algorithm SHA256).Hash
if ($哈1 -eq $哈2 -and $长度1 -eq $长度2) {
    Write-Output ("自举不动点：通过  g1={0} 字节  g2={1} 字节  SHA256={2}" -f $长度1, $长度2, $哈1.Substring(0, 16))
    exit 0
}
Write-Output ("自举不动点：失败  g1={0} 字节({1})  g2={2} 字节({3})" -f $长度1, $哈1.Substring(0, 16), $长度2, $哈2.Substring(0, 16))
exit 1
