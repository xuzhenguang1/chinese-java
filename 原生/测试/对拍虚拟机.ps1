# M24 阶段2 对拍：教程 01-10 课「Java 解释器直接运行」与「源码 → .cjc → C VM 运行」
# 两路 stdout 与退出码必须逐字节一致；C VM 是纯 C 实现，不依赖 JVM。
# 用法：.\原生\测试\对拍虚拟机.ps1 [-根目录 <目录>] [-类目录 <目录>] [-路径 <文件或目录...>]
param(
    [string]$根目录 = (Resolve-Path "$PSScriptRoot\..\..").Path,
    [string]$类目录 = (Join-Path (Resolve-Path "$PSScriptRoot\..\..").Path "构建\原生\前端\classes"),
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$路径
)

$ErrorActionPreference = "Continue"
if ($env:OS -eq "Windows_NT") { chcp 65001 | Out-Null }
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$工作目录 = Join-Path $根目录 "构建\字节码\对拍VM"
if (Test-Path $工作目录) {
    [System.IO.Directory]::Delete($工作目录, $true)
}
New-Item -ItemType Directory -Force $工作目录 | Out-Null

# M24 G7：Windows 构建产物为 cjc_vm.exe，POSIX（构建虚拟机.sh）为 cjc_vm（无后缀）。
# 三平台统一探测，避免 Ubuntu/macOS 因硬编码 .exe 而「未找到」。
$虚拟机 = @("cjc_vm.exe", "cjc_vm") |
    ForEach-Object { Join-Path $根目录 (Join-Path "构建\字节码" $_) } |
    Where-Object { Test-Path $_ } |
    Select-Object -First 1
if (-not $虚拟机) {
    Write-Output "未找到 cjc_vm(.exe)；请先运行 .\cjc.ps1 原生 构建虚拟机（POSIX 用 工具/CI/构建虚拟机.sh）"
    exit 2
}

$文件们 = @()
if ($路径 -and $路径.Count -gt 0) {
    foreach ($项 in $路径) {
        if (Test-Path $项 -PathType Container) {
            $文件们 += @(Get-ChildItem $项 -Filter *.java -File |
                Where-Object { $_.Name -match '^第\d{2}课' } | Sort-Object Name)
        } elseif (Test-Path $项) {
            $文件们 += @(Get-Item $项)
        } else {
            Write-Output "路径不存在：$项"
            exit 2
        }
    }
} else {
    # 阶段2 默认范围：01-10 课（VM 语义原型已覆盖）。
    $文件们 = @(Get-ChildItem (Join-Path $根目录 "教程") -Filter *.java -File |
        Where-Object { $_.Name -match '^第(0[1-9]|10)课' } | Sort-Object Name)
}

if ($文件们.Count -eq 0) {
    Write-Output "没有找到要对比的文件。"
    exit 2
}

function 读取文本([string]$文件) {
    if (-not (Test-Path $文件)) { return "" }
    return [System.IO.File]::ReadAllText($文件, [System.Text.Encoding]::UTF8)
}

# 差异白名单（与对拍字节码.ps1 共用同一份口径，如第29课随机整数源）
$白名单 = @()
$白名单文件 = Join-Path $PSScriptRoot "差异白名单.txt"
if (Test-Path $白名单文件) {
    $白名单 = @(Get-Content $白名单文件 -Encoding UTF8 |
        Where-Object { $_.Trim() -ne "" -and -not $_.TrimStart().StartsWith("#") })
}

function 归一化文本([string]$文件) {
    $行们 = @((读取文本 $文件) -split "\r?\n")
    for ($i = 0; $i -lt $行们.Count; $i++) {
        foreach ($式 in $白名单) {
            if ($行们[$i] -match $式) { $行们[$i] = "__白名单__"; break }
        }
    }
    return ($行们 -join "`n")
}

function 白名单相同([string]$甲路径, [string]$乙路径) {
    if ($白名单.Count -eq 0) { return $false }
    return ((归一化文本 $甲路径) -ceq (归一化文本 $乙路径))
}

function 相同字节([string]$甲路径, [string]$乙路径) {
    if (-not (Test-Path $甲路径) -or -not (Test-Path $乙路径)) { return $false }
    $甲 = [System.IO.File]::ReadAllBytes($甲路径)
    $乙 = [System.IO.File]::ReadAllBytes($乙路径)
    if ($甲.Length -ne $乙.Length) { return $false }
    for ($i = 0; $i -lt $甲.Length; $i++) {
        if ($甲[$i] -ne $乙[$i]) { return $false }
    }
    return $true
}

$主类 = "中文.原生.前端.前端主程序"
$通过 = 0
$失败 = @()

foreach ($文件 in $文件们) {
    $名 = $文件.BaseName
    $源路 = $文件.FullName
    $字节码路径 = Join-Path $工作目录 "$名.cjc"
    $直接出 = Join-Path $工作目录 "$名.java.out"
    $直接错 = Join-Path $工作目录 "$名.java.err"
    $VM出 = Join-Path $工作目录 "$名.vm.out"
    $VM错 = Join-Path $工作目录 "$名.vm.err"

    & java "-Dstdout.encoding=UTF-8" "-Dstderr.encoding=UTF-8" "-Dfile.encoding=UTF-8" `
        -cp $类目录 $主类 运行 $根目录 $源路 1> $直接出 2> $直接错
    $直接码 = $LASTEXITCODE

    & java "-Dstdout.encoding=UTF-8" "-Dstderr.encoding=UTF-8" "-Dfile.encoding=UTF-8" `
        -cp $类目录 $主类 编译字节码 $根目录 $源路 $字节码路径 1> $null 2> $直接错
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $字节码路径)) {
        $失败 += "$名（生成字节码失败）"
        Write-Output ("失败  {0}  生成 .cjc 失败" -f $名)
        continue
    }

    & $虚拟机 $字节码路径 1> $VM出 2> $VM错
    $VM码 = $LASTEXITCODE

    $同输出 = 相同字节 $直接出 $VM出
    $命中白名单 = $false
    if (-not $同输出 -and $直接码 -eq $VM码) { $命中白名单 = 白名单相同 $直接出 $VM出 }
    if (($同输出 -or $命中白名单) -and $直接码 -eq $VM码) {
        $通过++
        $字节数 = (Get-Item $字节码路径).Length
        Write-Output ("通过  {0}  .cjc {1} 字节，退出码 {2}{3}" -f $名, $字节数, $直接码, $(if ($命中白名单) { "（白名单）" } else { "" }))
        continue
    }

    $失败 += $名
    Write-Output ("失败  {0}  Java解释退出码 {1} / C VM 退出码 {2}" -f $名, $直接码, $VM码)
    if (-not $同输出) {
        Write-Output "  Java stdout："
        (读取文本 $直接出) -split "`R" | Select-Object -First 8 | ForEach-Object { Write-Output ("    " + $_) }
        Write-Output "  C VM stdout："
        (读取文本 $VM出) -split "`R" | Select-Object -First 8 | ForEach-Object { Write-Output ("    " + $_) }
    }
    $错 = 读取文本 $VM错
    if ($错) {
        Write-Output "  C VM stderr："
        $错 -split "`R" | Select-Object -First 6 | ForEach-Object { Write-Output ("    " + $_) }
    }
}

Write-Output ""
Write-Output ("汇总|{0}|{1}|{2}" -f $文件们.Count, $通过, $失败.Count)
if ($失败.Count -gt 0) {
    Write-Output ("失败：" + ($失败 -join "、"))
    exit 1
}
exit 0
