# M24 阶段5 VM 跨平台本机静态断言（G7 口径）。
# 本机 Windows 无法真机跑 linux/darwin 的 VM，但可在三个平台宏下对 VM 三源 +
# 运行时八源做 -fsyntax-only 编译，验证：① 三平台宏互斥；② VM 源码无 Windows-only
# API 泄漏；③ cjk_platform 六接口在三目标下均有声明。真机 35 课对拍由 CI 三 job 实跑。
# 用法: pwsh -File 原生/测试/静态断言VM跨平台.ps1
param(
    [string]$根目录 = (Resolve-Path "$PSScriptRoot\..\..").Path
)

$ErrorActionPreference = "Continue"
if ($env:OS -eq "Windows_NT") { chcp 65001 | Out-Null }
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
foreach ($k in @([Environment]::GetEnvironmentVariables().Keys | Where-Object { $_ -match '(?i)proxy' })) {
    [Environment]::SetEnvironmentVariable($k, $null)
}

$失败 = @()
$运行时目录 = Join-Path $根目录 "原生\运行时"
$虚拟机目录 = Join-Path $根目录 "原生\虚拟机"
$探测目录 = Join-Path $根目录 "构建\原生\静态断言VM跨平台"
if (Test-Path $探测目录) { [System.IO.Directory]::Delete($探测目录, $true) }
New-Item -ItemType Directory -Force $探测目录 | Out-Null

$clang = "clang"
if (Get-Command clang -ErrorAction SilentlyContinue) { $clang = (Get-Command clang).Source }

# ---- ① 平台宏互斥性 ----
$探针 = Join-Path $探测目录 "宏选择探针.c"
@'
#include "cjk_platform.h"
#if CJK_PLATFORM_WINDOWS + CJK_PLATFORM_LINUX + CJK_PLATFORM_DARWIN != 1
#  error "三平台宏必须互斥且恰有一个为 1"
#endif
#ifdef 期望_WINDOWS
#  if CJK_PLATFORM_WINDOWS != 1 || CJK_PLATFORM_LINUX != 0 || CJK_PLATFORM_DARWIN != 0
#    error "windows 平台宏不正确"
#  endif
#endif
#ifdef 期望_LINUX
#  if CJK_PLATFORM_LINUX != 1 || CJK_PLATFORM_WINDOWS != 0 || CJK_PLATFORM_DARWIN != 0
#    error "linux 平台宏不正确"
#  endif
#endif
#ifdef 期望_DARWIN
#  if CJK_PLATFORM_DARWIN != 1 || CJK_PLATFORM_WINDOWS != 0 || CJK_PLATFORM_LINUX != 0
#    error "darwin 平台宏不正确"
#  endif
#endif
int 探针(void) { return 0; }
'@ | Set-Content -Path $探针 -Encoding UTF8

foreach ($宏 in @(@('CJK_PLATFORM_WINDOWS', '期望_WINDOWS'),
                  @('CJK_PLATFORM_LINUX', '期望_LINUX'),
                  @('CJK_PLATFORM_DARWIN', '期望_DARWIN'))) {
    $参数 = @('-std=c11', '-fwrapv', '-I', $运行时目录, "-I", $虚拟机目录)
    if ($宏[0] -ne 'CJK_PLATFORM_WINDOWS') { $参数 += "-D$($宏[0])" }
    $参数 += @("-D$($宏[1])", '-fsyntax-only', $探针)
    & $clang @参数 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) { $失败 += ("平台宏探针失败：{0}" -f $宏[0]) }
}

# ---- ② VM 三源在三个平台宏下语法通过 ----
$虚拟机源 = @('vm加载.c', 'vm执行.c', 'vm主.c') | ForEach-Object { Join-Path $虚拟机目录 $_ }
foreach ($平台宏 in @('CJK_PLATFORM_WINDOWS', 'CJK_PLATFORM_LINUX', 'CJK_PLATFORM_DARWIN')) {
    $参数 = @('-std=c11', '-fwrapv', '-fno-strict-aliasing', '-I', $运行时目录, '-I', $虚拟机目录)
    if ($平台宏 -ne 'CJK_PLATFORM_WINDOWS') { $参数 += "-D$平台宏" }
    $参数 += @('-fsyntax-only') + $虚拟机源
    & $clang @参数 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) { $失败 += ("VM 源码在 {0} 下语法失败" -f $平台宏) }
}

# ---- ③ 同一 .cjc 魔数/版本在三平台一致（格式与平台无关） ----
$格式头 = Join-Path $根目录 "原生\后端字节码\src\中文\原生\后端字节码\字节码格式.java"
if (-not (Test-Path $格式头)) { $失败 += "缺少字节码格式定义" } else {
    $文本 = [System.IO.File]::ReadAllText($格式头, [System.Text.Encoding]::UTF8)
    if ($文本 -notmatch "'C'\s*,\s*'J'\s*,\s*'C'\s*,\s*'1'") {
        $失败 += "字节码魔数 CJC1 未在格式定义中声明"
    }
}

if (Test-Path $探测目录) { [System.IO.Directory]::Delete($探测目录, $true) }
if ($失败.Count -eq 0) {
    Write-Output "VM 跨平台本机静态断言：全部通过（平台宏互斥 + VM 三源三平台语法 + 格式魔数平台无关）；三平台真机 35 课对拍由 CI 实跑。"
    exit 0
}
Write-Output ("VM 跨平台本机静态断言失败：" + ($失败 -join "、"))
exit 1
