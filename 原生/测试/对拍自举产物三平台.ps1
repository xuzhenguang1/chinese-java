# M29 T04：自举前端生产路由影子对拍（默认未切换时也可显式验证）。
# 断言：同一源码下，参考前端与自举 exe 生成的 C 文本 / LLVM IR 逐字节一致；
#       两路链接产物在本平台真机运行的 stdout 与退出码一致。
# 用法：.\原生\测试\对拍自举产物三平台.ps1 -平台 windows|linux|darwin -后端 c|llvm
param(
    [ValidateSet("windows", "linux", "darwin")]
    [string]$平台 = "windows",
    [ValidateSet("c", "llvm")]
    [string]$后端 = "c",
    [string]$根目录 = (Resolve-Path "$PSScriptRoot\..\..").Path
)

$ErrorActionPreference = "Stop"
if ($env:OS -eq "Windows_NT") { chcp 65001 | Out-Null }
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$宿主 = if ($env:OS -eq "Windows_NT") { "windows" } elseif ($IsLinux) { "linux" } elseif ($IsMacOS) { "darwin" } else { "unknown" }
if ($宿主 -ne $平台) {
    Write-Output ("对拍自举产物：宿主为 {0}，请求 {1} 需对应平台 runner；已跳过（真机结论由 CI 回写）。" -f $宿主, $平台)
    exit 0
}

# 直接调驱动.ps1：本脚本用数组 splatting 传 -o，经 cjc.ps1 的 $args 转发会被误当位置参数。
$驱动 = Join-Path $根目录 "原生\驱动.ps1"
$自举源 = Join-Path $根目录 "原生\自举\自举前端.java"
$工作 = Join-Path $根目录 ("构建\对拍自举产物\{0}\{1}" -f $平台, $后端)
$教程 = Join-Path $根目录 "教程"
New-Item -ItemType Directory -Force $工作 | Out-Null

$自举exe = if ($平台 -eq "linux") {
    Join-Path $根目录 "构建\自举\linux\自举前端"
} elseif ($平台 -eq "darwin") {
    Join-Path $根目录 "构建\自举\darwin\自举前端.macos"
} else {
    Join-Path $根目录 "构建\自举\自举前端.exe"
}
$扩展名 = if ($平台 -eq "linux") { ".elf" } elseif ($平台 -eq "darwin") { ".macos" } else { ".exe" }

$script:通过 = 0
$script:失败 = @()
function 记录失败([string]$消息) { $script:失败 += $消息 }

function 设置路由([string]$值) {
    [Environment]::SetEnvironmentVariable('CJC_前端路由', $值)
    [Environment]::SetEnvironmentVariable('CJC_FRONTEND', $null)
}

function 取中间产物([string]$基名) {
    if ($后端 -eq "c") {
        return Join-Path $根目录 ("构建\原生\{0}.c" -f $基名)
    }
    return Join-Path $根目录 ("构建\原生\llvm\{0}.ll" -f $基名)
}

function 生成产物([string]$源, [string]$输出, [string]$路由, [switch]$强制参考) {
    $日志 = Join-Path $工作 ("编译日志\" + [System.IO.Path]::GetFileNameWithoutExtension($源) + "." + $路由.Replace("=", "") + ".txt")
    New-Item -ItemType Directory -Force (Split-Path $日志) | Out-Null
    $原路由 = [Environment]::GetEnvironmentVariable('CJC_前端路由')
    $原别名 = [Environment]::GetEnvironmentVariable('CJC_FRONTEND')
    try {
        设置路由 $路由
        # -o / -平台 必须写成显式命名参数：ValueFromRemainingArguments 下数组 splatting
        # 会把 "-o" / "-平台" 当位置源文件。LLVM 后端必须走 `llvm 编译` 才会产出 .ll。
        if ($平台 -eq "windows") {
            if ($后端 -eq "c") {
                if ($强制参考) { & $驱动 编译 $源 -o $输出 -无缓存 -参考前端 *> $日志 }
                else { & $驱动 编译 $源 -o $输出 -无缓存 *> $日志 }
            } else {
                if ($强制参考) { & $驱动 llvm 编译 $源 -o $输出 -无缓存 -参考前端 *> $日志 }
                else { & $驱动 llvm 编译 $源 -o $输出 -无缓存 *> $日志 }
            }
        } else {
            if ($后端 -eq "c") {
                if ($强制参考) { & $驱动 编译 $源 -o $输出 -无缓存 -平台 $平台 -参考前端 *> $日志 }
                else { & $驱动 编译 $源 -o $输出 -无缓存 -平台 $平台 *> $日志 }
            } else {
                if ($强制参考) { & $驱动 llvm 编译 $源 -o $输出 -无缓存 -平台 $平台 -参考前端 *> $日志 }
                else { & $驱动 llvm 编译 $源 -o $输出 -无缓存 -平台 $平台 *> $日志 }
            }
        }
        $码 = $LASTEXITCODE
    } finally {
        [Environment]::SetEnvironmentVariable('CJC_前端路由', $原路由)
        [Environment]::SetEnvironmentVariable('CJC_FRONTEND', $原别名)
    }
    if ($码 -ne 0 -or -not (Test-Path -LiteralPath $输出)) {
        $尾部 = Get-Content $日志 -Tail 8 -ErrorAction SilentlyContinue
        记录失败 ("{0}：{1} 编译失败（exit {2}）：{3}" -f [System.IO.Path]::GetFileNameWithoutExtension($源), $路由, $码, ($尾部 -join " | "))
        return $false
    }
    if ($宿主 -ne "windows") {
        $chmod = Get-Command chmod -ErrorAction SilentlyContinue
        if ($chmod) { & $chmod.Source +x $输出 2>$null }
    }
    return $true
}

# 0) 用 Java 参考前端引导本平台自举 exe（M29 ADR-033：不循环依赖）。
$需重建 = -not (Test-Path $自举exe)
if (-not $需重建) {
    $需重建 = (Get-Item $自举源).LastWriteTime -gt (Get-Item $自举exe).LastWriteTime
}
if ($需重建) {
    Write-Output ("对拍自举产物：用参考前端在本平台（{0}）引导编译自举 exe" -f $平台)
    $引导日志 = Join-Path $工作 "引导编译日志.txt"
    if ($平台 -eq "windows") {
        & $驱动 编译 $自举源 -o $自举exe -参考前端 -无缓存 *> $引导日志
    } else {
        & $驱动 编译 $自举源 -o $自举exe -参考前端 -无缓存 -平台 $平台 *> $引导日志
    }
    if (-not (Test-Path $自举exe)) {
        Write-Output "对拍自举产物：本平台自举 exe 现场编译失败（工具链闸门未过）"
        Get-Content $引导日志 -Tail 8 -ErrorAction SilentlyContinue | ForEach-Object { Write-Output ("  " + $_) }
        exit 1
    }
}
$exe哈希 = (Get-FileHash -Algorithm SHA256 -LiteralPath $自举exe).Hash
Write-Output ("对拍自举产物：平台={0} 后端={1} 自举exe={2}" -f $平台, $后端, $exe哈希)

# 1) 35 课逐项对拍。
$课程 = @(Get-ChildItem $教程 -Filter "第*课*.java" -File |
    Where-Object { $_.Name -match '^第(0[1-9]|[12][0-9]|3[0-5])课' } | Sort-Object Name)
foreach ($课 in $课程) {
    $基名 = [System.IO.Path]::GetFileNameWithoutExtension($课.Name)
    $参考产物 = Join-Path $工作 ("{0}.参考{1}" -f $基名, $扩展名)
    $自举产物 = Join-Path $工作 ("{0}.自举{1}" -f $基名, $扩展名)

    if (-not (生成产物 $课.FullName $参考产物 "参考" -强制参考)) { continue }
    $源中间 = 取中间产物 $基名
    $参考中间 = Join-Path $工作 ("{0}.参考.{1}" -f $基名, $后端)
    if (-not (Test-Path -LiteralPath $源中间)) {
        记录失败 ("$基名：参考中间产物缺失 $源中间")
        continue
    }
    Copy-Item -LiteralPath $源中间 -Destination $参考中间 -Force

    if (-not (生成产物 $课.FullName $自举产物 "自举")) { continue }
    $自举中间 = Join-Path $工作 ("{0}.自举.{1}" -f $基名, $后端)
    if (-not (Test-Path -LiteralPath $源中间)) {
        记录失败 ("$基名：自举中间产物缺失 $源中间")
        continue
    }
    Copy-Item -LiteralPath $源中间 -Destination $自举中间 -Force

    $甲 = [System.IO.File]::ReadAllText($参考中间, [System.Text.Encoding]::UTF8) -replace "`r`n", "`n"
    $乙 = [System.IO.File]::ReadAllText($自举中间, [System.Text.Encoding]::UTF8) -replace "`r`n", "`n"
    if ($甲 -cne $乙) {
        记录失败 ("$基名：$后端 中间产物与参考不一致")
        continue
    }

    $参考输出 = & $参考产物 2>&1
    $参考码 = $LASTEXITCODE
    $自举输出 = & $自举产物 2>&1
    $自举码 = $LASTEXITCODE
    if ($参考码 -ne $自举码 -or (($参考输出 -join "`n") -cne ($自举输出 -join "`n"))) {
        记录失败 ("$基名：自举产物运行结果与参考不一致（参考 exit $参考码 / 自举 exit $自举码）")
        continue
    }
    $script:通过++
}

$总课数 = $课程.Count
Write-Output ("对拍自举产物[{0}/{1}]：通过 {2} / 共 {3} 课" -f $平台, $后端, $script:通过, $总课数)
if ($script:失败.Count -gt 0) {
    $script:失败 | Select-Object -First 10 | ForEach-Object { Write-Output ("  失败：" + $_) }
    exit 1
}
Write-Output "对拍自举产物：通过"
exit 0
