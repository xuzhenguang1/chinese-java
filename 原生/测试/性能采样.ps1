# M25 阶段E：性能基线采样（35 课 + 示例工程）。
# 指标：C VM 墙钟时间（3 次取中位）、.cjc 体积、静态内建调用点数（从 .cjc 还原 MIR 统计，非运行时次数）。
# 非目标、非门槛：仅作为后续 JIT 决策输入，不设性能验收线。
# 用法：.\原生\测试\性能采样.ps1 [-根目录 <目录>] [-类目录 <目录>] [-次数 3]
param(
    [string]$根目录 = (Resolve-Path "$PSScriptRoot\..\..").Path,
    [string]$类目录 = (Join-Path (Resolve-Path "$PSScriptRoot\..\..").Path "构建\原生\前端\classes"),
    [int]$次数 = 3
)

$ErrorActionPreference = "Continue"
if ($env:OS -eq "Windows_NT") { chcp 65001 | Out-Null }
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
foreach ($k in @([Environment]::GetEnvironmentVariables().Keys | Where-Object { $_ -match '(?i)proxy' })) {
    [Environment]::SetEnvironmentVariable($k, $null)
}

$虚拟机 = @("cjc_vm.exe", "cjc_vm") |
    ForEach-Object { Join-Path $根目录 (Join-Path "构建\字节码" $_) } |
    Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $虚拟机) { Write-Output "未找到 cjc_vm(.exe)。"; exit 2 }
if (-not (Test-Path (Join-Path $类目录 "性能计数.class"))) {
    Write-Output "缺少 性能计数.class；请先 javac 原生/测试/工具/性能计数.java。"
    exit 2
}

$工作目录 = Join-Path $根目录 "构建\字节码\性能采样"
if (Test-Path $工作目录) { [System.IO.Directory]::Delete($工作目录, $true) }
New-Item -ItemType Directory -Force $工作目录 | Out-Null
$主类 = "中文.原生.前端.前端主程序"
$公共前端参数 = @("-Dstdout.encoding=UTF-8", "-Dstderr.encoding=UTF-8", "-Dfile.encoding=UTF-8", "-cp", $类目录, $主类)

$样例们 = @()
foreach ($源 in (Get-ChildItem (Join-Path $根目录 "教程") -Filter *.java -File | Sort-Object Name)) {
    $样例们 += [pscustomobject]@{ 名称 = $源.BaseName; 入口 = $源.FullName; 其他 = @() }
}
$示例源目录 = Join-Path $根目录 "示例工程\src\main\中文\演示"
$示例入口 = Join-Path $示例源目录 "应用\主程序.java"
$示例其他 = @(Get-ChildItem $示例源目录 -Recurse -Filter *.java -File |
    Where-Object { $_.FullName -ne $示例入口 } | Sort-Object FullName | ForEach-Object { $_.FullName })
$样例们 += [pscustomobject]@{ 名称 = "示例工程"; 入口 = $示例入口; 其他 = $示例其他 }

$行们 = @()
foreach ($样例 in $样例们) {
    $字节码路径 = Join-Path $工作目录 ($样例.名称 + ".cjc")
    if ($样例.其他.Count -gt 0) {
        & java @公共前端参数 编译模块字节码 $根目录 $字节码路径 $样例.入口 @($样例.其他) 1> $null 2> $null
    } else {
        & java @公共前端参数 编译字节码 $根目录 $样例.入口 $字节码路径 1> $null 2> $null
    }
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $字节码路径)) {
        Write-Output ("跳过  {0}  生成 .cjc 失败" -f $样例.名称)
        continue
    }
    $耗时 = @()
    for ($i = 0; $i -lt $次数; $i++) {
        $计时 = [System.Diagnostics.Stopwatch]::StartNew()
        & $虚拟机 $字节码路径 1> $null 2> $null
        $计时.Stop()
        $耗时 += $计时.Elapsed.TotalMilliseconds
    }
    $中位 = @($耗时 | Sort-Object)[[int][Math]::Floor(($耗时.Count - 1) / 2.0)]
    $体积 = (Get-Item $字节码路径).Length
    $内建 = [int](& java -cp $类目录 性能计数 $字节码路径)
    $行们 += [pscustomobject]@{
        样例 = $样例.名称
        中位毫秒 = [Math]::Round($中位, 2)
        最小毫秒 = [Math]::Round((@($耗时 | Measure-Object -Minimum).Minimum), 2)
        最大毫秒 = [Math]::Round((@($耗时 | Measure-Object -Maximum).Maximum), 2)
        cjc字节 = $体积
        内建调用点 = $内建
    }
    Write-Output ("采样  {0}  中位 {1} ms，{2} 字节，内建 {3}" -f $样例.名称, $行们[-1].中位毫秒, $体积, $内建)
}

$文档目录 = Join-Path $根目录 "文档\原生\M25-VM运行时加固"
$csv路径 = Join-Path $文档目录 "性能基线数据.csv"
$行们 | Export-Csv -Path $csv路径 -Encoding UTF8 -NoTypeInformation

$课程 = @($行们 | Where-Object { $_.样例 -ne "示例工程" })
$中位们 = @($课程 | ForEach-Object { $_.中位毫秒 } | Sort-Object)
$总中位 = $中位们[[int][Math]::Floor(($中位们.Count - 1) / 2.0)]
$总字节 = ($课程 | Measure-Object -Property cjc字节 -Sum).Sum
$总内建 = ($课程 | Measure-Object -Property 内建调用点 -Sum).Sum
$示例行 = @($行们 | Where-Object { $_.样例 -eq "示例工程" })[0]
$时间 = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
$行文本 = @()
foreach ($行 in $行们) {
    $行文本 += ("| {0} | {1} | {2} | {3} | {4} | {5} |" -f
        $行.样例, $行.中位毫秒, $行.最小毫秒, $行.最大毫秒, $行.cjc字节, $行.内建调用点)
}
$md = @(
    "# M25 性能基线（VM 路径）",
    "",
    "> **非目标、非门槛**：本文只记录基线，不设性能验收线；用途是为后续 JIT / 寄存器分配决策提供输入。",
    "",
    "- 采样时间：$时间",
    "- 环境：$($env:OS)；$env:PROCESSOR_IDENTIFIER",
    "- 口径：每个样例编译一次 `.cjc`，C VM 连续运行 $次数 次取墙钟时间中位（含进程启动）；下表给出 3 次的最小/中位/最大，原始值见 CSV。",
    "- `.cjc` 体积：`编译字节码` / `编译模块字节码` 产物字节数。",
    "- 内建调用点：从 `.cjc` 还原 MIR 后统计 `分派=内建` 的调用节点数（**静态调用点数，非运行时调用次数**），工具为 `原生/测试/工具/性能计数.java`。",
    "- 原始数据：[性能基线数据.csv](性能基线数据.csv)。",
    "",
    "## 汇总",
    "",
    "| 指标 | 35 课 |",
    "| --- | --- |",
    "| 逐课中位的中位数 | $总中位 ms |",
    "| `.cjc` 体积合计 | $总字节 字节 |",
    "| 内建调用点合计 | $总内建 |",
    "",
    "示例工程（3 包 10 源）：中位 $($示例行.中位毫秒) ms，`.cjc` $($示例行.cjc字节) 字节，内建调用点 $($示例行.内建调用点)。",
    "",
    "## 逐样例数据",
    "",
    "| 样例 | 中位 ms | 最小 ms | 最大 ms | .cjc 字节 | 内建调用点 |",
    "| --- | --- | --- | --- | --- | --- |"
) + $行文本
[System.IO.File]::WriteAllLines((Join-Path $文档目录 "性能基线.md"), $md, (New-Object System.Text.UTF8Encoding($false)))
Write-Output ("性能基线已写入：{0}，{1} 个样例" -f $文档目录, $行们.Count)
exit 0
