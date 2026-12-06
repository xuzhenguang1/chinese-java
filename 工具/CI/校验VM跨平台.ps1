# M24 阶段5 CI：目标平台原生构建 C VM 并跑 35 课对拍（同一份 .cjc 三平台输出一致）。
# 供 ubuntu/macos job 调用；Windows job 走 对拍虚拟机.ps1（构建 VM 由 构建虚拟机.ps1）。
# 不动点验证仅在 Windows 跑（依赖自举前端.exe），三平台共用的是本脚本的 35 课对拍。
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
$类目录 = Join-Path $根目录 "构建\原生\前端\classes"
New-Item -ItemType Directory -Force $类目录 | Out-Null

# ① 编译 Java 前端五目录（对拍脚本要用前端生成 .cjc + 跑解释器基准）。
# 前端主程序引用 后端C/后端LLVM 的平台类；M19/M21 已补过同类遗漏，此处同步补齐。
$java源们 = @()
foreach ($子 in @('前端/src', '中间表示/src', '后端C/src', '后端LLVM/src', '后端字节码/src')) {
    $java源们 += @(Get-ChildItem (Join-Path $根目录 "原生/$子") -Recurse -Filter *.java -File -ErrorAction SilentlyContinue)
}
$javac输出 = & javac -encoding UTF-8 -d $类目录 $java源们.FullName 2>&1 | Out-String
if ($LASTEXITCODE -ne 0) {
    $失败 += "javac 编译前端失败"
    Write-Host ($javac输出 -split "`n" | Select-Object -First 12)
}

# ② 目标平台原生构建 VM。
$构建脚本 = Join-Path $根目录 "工具\CI\构建虚拟机.sh"
& bash $构建脚本 2>&1
if ($LASTEXITCODE -ne 0) { $失败 += "C VM 构建失败" }

# ③ 35 课对拍（退出码 1 表示有失败课，脚本自身打印 汇总|35|35|0 才是全通）。
# 对拍虚拟机.ps1 无 -路径 时默认只跑 01–10 课（阶段2 历史口径）；
# M24 阶段5 三平台 CI 必须显式传全量目录，否则 10/10 会被误判为「未全通」。
$对拍输出 = & (Join-Path $根目录 "原生\测试\对拍虚拟机.ps1") -根目录 $根目录 -类目录 $类目录 -路径 (Join-Path $根目录 "教程") 2>&1 | Out-String
if ($对拍输出 -match '汇总\|35\|35\|0') {
    Write-Host "VM 跨平台对拍：通过（35/35）" -ForegroundColor Green
} else {
    $失败 += "35 课 VM 对拍未全通"
    Write-Host ($对拍输出 -split "`n" | Select-Object -Last 12)
}

# ④ M27：网络/并发聚合值对拍（HTTP + socket 本地服务 + 真并行聚合）。
$网络并发输出 = & (Join-Path $根目录 "原生\测试\对拍网络并发.ps1") -根目录 $根目录 2>&1 | Out-String
if ($网络并发输出 -match '网络并发对拍：通过') {
    Write-Host "VM 跨平台对拍：网络/并发聚合值一致" -ForegroundColor Green
} else {
    $失败 += "网络/并发对拍未通过"
    Write-Host ($网络并发输出 -split "`n" | Select-Object -Last 12)
}

if ($失败.Count -eq 0) {
    Write-Output "VM 跨平台 CI 校验：全部通过。"
    exit 0
}
Write-Output ("VM 跨平台 CI 校验失败：" + ($失败 -join "、"))
exit 1
