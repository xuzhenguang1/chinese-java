# M24 阶段1 对拍：教程 01–35 课「源码直接解释」与「源码 → .cjc → 读取器还原后解释」
# 两路 stdout 与退出码必须逐字节一致；白名单口径沿用 差异白名单.txt。
# 用法：.\原生\测试\对拍字节码.ps1 [-根目录 <目录>] [-类目录 <目录>] [-路径 <文件或目录...>]
param(
    [string]$根目录 = (Resolve-Path "$PSScriptRoot\..\..").Path,
    [string]$类目录 = (Join-Path (Resolve-Path "$PSScriptRoot\..\..").Path "构建\原生\前端\classes"),
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$路径
)

$ErrorActionPreference = "Continue"
if ($env:OS -eq "Windows_NT") { chcp 65001 | Out-Null }
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$工作目录 = Join-Path $根目录 "构建\字节码\对拍"
if (Test-Path $工作目录) {
    [System.IO.Directory]::Delete($工作目录, $true)
}
New-Item -ItemType Directory -Force $工作目录 | Out-Null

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
    $文件们 = @(Get-ChildItem (Join-Path $根目录 "教程") -Filter *.java -File |
        Where-Object { $_.Name -match '^第\d{2}课' } | Sort-Object Name)
}

if ($文件们.Count -eq 0) {
    Write-Output "没有找到要对比的文件。"
    exit 2
}

function 读取文本([string]$文件) {
    if (-not (Test-Path $文件)) {
        return ""
    }
    return [System.IO.File]::ReadAllText($文件, [System.Text.Encoding]::UTF8)
}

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
            if ($行们[$i] -match $式) {
                $行们[$i] = "__白名单__"
                break
            }
        }
    }
    return ($行们 -join "`n")
}

function 相同字节([string]$甲路径, [string]$乙路径) {
    if (-not (Test-Path $甲路径) -or -not (Test-Path $乙路径)) {
        return $false
    }
    $甲 = [System.IO.File]::ReadAllBytes($甲路径)
    $乙 = [System.IO.File]::ReadAllBytes($乙路径)
    if ($甲.Length -ne $乙.Length) {
        return $false
    }
    for ($i = 0; $i -lt $甲.Length; $i++) {
        if ($甲[$i] -ne $乙[$i]) {
            return $false
        }
    }
    return $true
}

$主类 = "中文.原生.前端.前端主程序"
$通过 = 0
$白名单命中 = 0
$失败 = @()

foreach ($文件 in $文件们) {
    $名 = $文件.BaseName
    $源路 = $文件.FullName
    $字节码路径 = Join-Path $工作目录 "$名.cjc"
    $直接出 = Join-Path $工作目录 "$名.direct.out"
    $直接错 = Join-Path $工作目录 "$名.direct.err"
    $字节出 = Join-Path $工作目录 "$名.bytecode.out"
    $字节错 = Join-Path $工作目录 "$名.bytecode.err"

    & java "-Dstdout.encoding=UTF-8" "-Dstderr.encoding=UTF-8" "-Dfile.encoding=UTF-8" `
        -cp $类目录 $主类 运行 $根目录 $源路 1> $直接出 2> $直接错
    $直接码 = $LASTEXITCODE

    & java "-Dstdout.encoding=UTF-8" "-Dstderr.encoding=UTF-8" "-Dfile.encoding=UTF-8" `
        -cp $类目录 $主类 编译字节码 $根目录 $源路 $字节码路径 1> $null 2> $直接错
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $字节码路径)) {
        $失败 += "$名（生成字节码失败）"
        Write-Output ("失败  {0}  生成 .cjc 失败" -f $名)
        $错 = 读取文本 $直接错
        if ($错) { Write-Output ("    " + ($错 -split "`R" | Select-Object -First 4) -join " / ") }
        continue
    }

    & java "-Dstdout.encoding=UTF-8" "-Dstderr.encoding=UTF-8" "-Dfile.encoding=UTF-8" `
        -cp $类目录 $主类 运行字节码 $根目录 $字节码路径 1> $字节出 2> $字节错
    $字节码码 = $LASTEXITCODE

    $同输出 = 相同字节 $直接出 $字节出
    $命中 = $false
    if (-not $同输出 -and $白名单.Count -gt 0) {
        if ((归一化文本 $直接出) -ceq (归一化文本 $字节出)) {
            $同输出 = $true
            $命中 = $true
        }
    }

    if ($同输出 -and $直接码 -eq $字节码码) {
        $通过++
        if ($命中) { $白名单命中++ }
        $字节数 = (Get-Item $字节码路径).Length
        Write-Output ("通过  {0}  .cjc {1} 字节，退出码 {2}{3}" -f $名, $字节数, $直接码, $(if ($命中) { "（白名单）" } else { "" }))
        continue
    }

    $失败 += $名
    Write-Output ("失败  {0}  直接解释退出码 {1} / 字节码退出码 {2}" -f $名, $直接码, $字节码码)
    if (-not $同输出) {
        Write-Output "  直接解释 stdout："
        (读取文本 $直接出) -split "`R" | Select-Object -First 10 | ForEach-Object { Write-Output ("    " + $_) }
        Write-Output "  字节码 stdout："
        (读取文本 $字节出) -split "`R" | Select-Object -First 10 | ForEach-Object { Write-Output ("    " + $_) }
    }
    $错 = 读取文本 $字节错
    if ($错) {
        Write-Output "  字节码 stderr："
        $错 -split "`R" | Select-Object -First 6 | ForEach-Object { Write-Output ("    " + $_) }
    }
}

Write-Output ""
Write-Output ("汇总|{0}|{1}|{2}|{3}" -f $文件们.Count, $通过, $白名单命中, $失败.Count)
if ($失败.Count -gt 0) {
    Write-Output ("失败：" + ($失败 -join "、"))
    exit 1
}
exit 0
