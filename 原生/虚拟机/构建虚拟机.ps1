# M24 阶段2：可复现构建 cjc_vm.exe（windows 单平台原型）
# 复用运行时 C 源 + VM 三源，不含 异常.cpp / libunwind / C++ ABI。
# 关键约束：必须在 ASCII 路径下编译链接——中文 .o 文件名经 clang 驱动会乱码（既有坑）。
param(
    [string]$根目录 = (Resolve-Path "$PSScriptRoot\..\..").Path,
    [string]$Clang路径 = ""
)

$ErrorActionPreference = "Stop"
if ($env:OS -eq "Windows_NT") { chcp 65001 | Out-Null }
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

function 查找clang {
    foreach ($候选 in @("C:\msys64\mingw64\bin\clang.exe")) {
        if (Test-Path $候选) { return $候选 }
    }
    $命令 = Get-Command clang -ErrorAction SilentlyContinue
    if ($命令) { return $命令.Source }
    return ""
}

if ([string]::IsNullOrWhiteSpace($Clang路径)) { $Clang路径 = 查找clang }
if ([string]::IsNullOrWhiteSpace($Clang路径) -or -not (Test-Path $Clang路径)) {
    Write-Output "构建虚拟机：未找到 clang；请安装 MSYS2 mingw-w64-x86_64-clang。"
    exit 2
}

$运行时目录 = Join-Path $根目录 "原生\运行时"
$虚拟机目录 = Join-Path $根目录 "原生\虚拟机"
$输出目录 = Join-Path $根目录 "构建\字节码"
$输出exe = Join-Path $输出目录 "cjc_vm.exe"

# 复用的运行时源（VM 只解释执行，无 C++ 异常/Itanium ABI）。
$运行时源 = @("cjk_platform.c", "cjkrt.c", "gc.c", "值.c", "文本.c", "集合.c", "文件.c", "标准库.c")
$虚拟机源 = @("vm加载.c", "vm执行.c", "vm主.c")
$全部源 = @($运行时源 | ForEach-Object { Join-Path $运行时目录 $_ }) +
          @($虚拟机源 | ForEach-Object { Join-Path $虚拟机目录 $_ })

foreach ($源 in $全部源) {
    if (-not (Test-Path $源)) {
        Write-Output "构建虚拟机：缺少源文件 $源"
        exit 2
    }
}

# ASCII 临时目录：Windows 下用 C:\temp\m24vm（固定短路径），Unix 用 /tmp/m24vm。
$临时 = if ($env:OS -eq "Windows_NT") { "C:\temp\m24vm" } else { "/tmp/m24vm" }
if (Test-Path $临时) { [System.IO.Directory]::Delete($临时, $true) }
New-Item -ItemType Directory -Force $临时 | Out-Null

# 复制源文件（ASCII 名：运行时保持原名，中文名源文件重命名）。
$对象名 = @()
$i = 0
foreach ($源 in $全部源) {
    $目标 = Join-Path $临时 "src$i.c"
    Copy-Item $源 $目标 -Force
    Copy-Item (Join-Path $运行时目录 "cjkrt.h") (Join-Path $临时 "cjkrt.h") -Force
    Copy-Item (Join-Path $虚拟机目录 "cjc_vm.h") (Join-Path $临时 "cjc_vm.h") -Force
    if (Test-Path (Join-Path $运行时目录 "cjk_platform.h")) {
        Copy-Item (Join-Path $运行时目录 "cjk_platform.h") (Join-Path $临时 "cjk_platform.h") -Force
    }
    $对象 = Join-Path $临时 "obj$($i).o"
    $编译输出 = & $Clang路径 -c -std=c11 -fwrapv -fno-strict-aliasing -I $临时 $目标 -o $对象 2>&1
    if ($LASTEXITCODE -ne 0) {
        Write-Output "构建虚拟机：编译 $源 失败："
        Write-Output $编译输出
        exit 1
    }
    $对象名 += $对象
    $i++
}

New-Item -ItemType Directory -Force $输出目录 | Out-Null
# 链接器 -o 路径含中文会乱码（驱动既有坑）：先在 ASCII 临时目录产出，再拷回目标。
$临时exe = Join-Path $临时 "cjc_vm.exe"
# 编译器自身在 VM 上解释执行时递归很深（词法/语法/语义/生成器多层嵌套），
# Windows 默认 1MB 栈不够；显式给 64MB，等价于 Java 大栈运行。
# M24 G7：CI 的 clang 走 MSVC 链接器（不认 MinGW 的 -Wl,--stack / -lm）；
# 本机 MSYS2 clang 走 GNU ld。按 target 三元组分流，避免把 /-stack、m.lib 传给 MSVC。
$目标三元组 = (& $Clang路径 -dumpmachine 2>$null | Out-String).Trim()
$是MSVC = $目标三元组 -match 'msvc'
if ($是MSVC) {
    # MSVC：栈参数经 clang 转发为 /STACK；math 在 CRT 内，不传 -lm。
    $链接参数 = @($对象名) + @("-lwinhttp", "-lws2_32", "-lshell32", "-Wl,/STACK:67108864", "-o", $临时exe)
} else {
    $链接参数 = @($对象名) + @("-lm", "-lwinhttp", "-lws2_32", "-lshell32", "-Wl,--stack,67108864", "-o", $临时exe)
}
$链接输出 = & $Clang路径 @链接参数 2>&1
if ($LASTEXITCODE -ne 0) {
    Write-Output "构建虚拟机：链接失败（target=$目标三元组）："
    Write-Output $链接输出
    exit 1
}
Copy-Item $临时exe $输出exe -Force

$大小 = (Get-Item $输出exe).Length
Write-Output ("构建虚拟机：OK  {0}  {1} 字节（{2} 个源，无 C++ 异常依赖）" -f $输出exe, $大小, $全部源.Count)
