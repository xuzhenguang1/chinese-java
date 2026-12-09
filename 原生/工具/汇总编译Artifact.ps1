# M31 T04.2：把 CI 上传的三平台自举编译器 artifact 汇总到 构建\自举\预编译\<平台>\，供 发布.ps1 随包。
# 可复现 + 来源可审计：逐平台校验 artifact 内 编译器-SHA256.txt 记录的 SHA256 与实际二进制一致；
# 任一平台缺失或哈希不符则退出 1，不写入预编译目录（避免来源不明的编译器混进发布包）。
# 用法：
#   .\原生\工具\汇总编译Artifact.ps1 -RunId 123456789
#   .\原生\工具\汇总编译Artifact.ps1 -Artifact目录 'C:\ci-artifacts'   # 已手工下载好的 artifact 根（含 cjc-bootstrap-* 子目录）
param(
    [string]$RunId = "",
    [string]$Artifact目录 = "",
    [string]$仓库 = "xuzhenguang1/chinese-java",
    [string]$根目录 = (Resolve-Path "$PSScriptRoot\..\..").Path
)

$ErrorActionPreference = "Stop"
if ($env:OS -eq "Windows_NT") { chcp 65001 | Out-Null }
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

if ([string]::IsNullOrWhiteSpace($RunId) -and [string]::IsNullOrWhiteSpace($Artifact目录)) {
    Write-Output "汇总编译Artifact：须指定 -RunId（用 gh 下载）或 -Artifact目录（已下载好的 artifact 根）。"
    exit 2
}

$临时 = ""
if (-not [string]::IsNullOrWhiteSpace($RunId)) {
    if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
        Write-Output "汇总编译Artifact：未找到 gh，无法按 RunId 下载；请改用 -Artifact目录。"
        exit 2
    }
    $临时 = Join-Path ([System.IO.Path]::GetTempPath()) ("cjc-bootstrap-artifact-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Force $临时 | Out-Null
    Write-Output "汇总编译Artifact：从 run $RunId 下载 cjc-bootstrap-* artifact ..."
    & gh run download $RunId --repo $仓库 --dir $临时 --pattern "cjc-bootstrap-*"
    if ($LASTEXITCODE -ne 0) {
        Write-Output "汇总编译Artifact：gh run download 失败（退出码 $LASTEXITCODE）。"
        exit 1
    }
    $Artifact目录 = $临时
}

$预编译根 = Join-Path $根目录 "构建\自举\预编译"
$平台们 = @(
    @{ 平台 = "windows"; artifact = "cjc-bootstrap-windows"; 二进制 = "自举前端.exe" },
    @{ 平台 = "linux";   artifact = "cjc-bootstrap-linux";   二进制 = "自举前端" },
    @{ 平台 = "darwin";  artifact = "cjc-bootstrap-darwin";  二进制 = "自举前端.macos" }
)

$缺 = @()
foreach ($项 in $平台们) {
    $目录 = Join-Path $Artifact目录 $项.artifact
    $清单源 = Join-Path $目录 "编译器-SHA256.txt"
    $二进制源 = Join-Path $目录 $项.二进制
    if (-not (Test-Path -LiteralPath $清单源) -or -not (Test-Path -LiteralPath $二进制源)) {
        $缺 += "$($项.平台)（缺二进制或清单）"
        continue
    }
    $实际哈希 = (Get-FileHash -Algorithm SHA256 -LiteralPath $二进制源).Hash
    $清单文本 = Get-Content -LiteralPath $清单源 -Raw -Encoding UTF8
    if ($清单文本 -notmatch [regex]::Escape("SHA256=$实际哈希")) {
        $缺 += "$($项.平台)（清单 SHA256 与实际二进制不符）"
        continue
    }
    $目标目录 = Join-Path $预编译根 $项.平台
    New-Item -ItemType Directory -Force $目标目录 | Out-Null
    Copy-Item -LiteralPath $二进制源 -Destination (Join-Path $目标目录 $项.二进制) -Force
    Copy-Item -LiteralPath $清单源 -Destination (Join-Path $目标目录 "编译器-SHA256.txt") -Force
    Write-Host "汇总编译Artifact：$($项.平台) OK（SHA256=$实际哈希）" -ForegroundColor Green
}

if (-not [string]::IsNullOrWhiteSpace($临时)) {
    Remove-Item -LiteralPath $临时 -Recurse -Force -ErrorAction SilentlyContinue
}

if ($缺.Count -gt 0) {
    Write-Output ("汇总编译Artifact：失败——" + ($缺 -join "；"))
    exit 1
}
Write-Output "汇总编译Artifact：三平台自举编译器齐备且哈希自洽，已写入 $预编译根。"
exit 0
