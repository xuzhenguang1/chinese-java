# M27 T09：自举 LLVM 后端三平台 IR 对拍。
#
# 断言：对 35 课，自举前端（构建\自举\自举前端.exe，末尾 -平台 flag）与
#       Java 参考前端（CJC_PLATFORM 环境变量）生成的 LLVM IR 逐字节一致。
# 平台：
#   - windows：本机可跑（自举 exe 为 PE）。
#   - linux/darwin：需在对应平台 runner 上先编译出本平台自举 exe，再由 CI 执行；
#     本机 Windows 若传 -平台 linux/darwin 且 exe 非本平台，给出中文提示后跳过，不虚报全绿。
# 用法：.\原生\测试\对拍自举IR三平台.ps1 -平台 windows|linux|darwin [-根目录 <目录>]
param(
    [ValidateSet("windows", "linux", "darwin")]
    [string]$平台 = "windows",
    [string]$根目录 = (Resolve-Path "$PSScriptRoot\..\..").Path
)

$ErrorActionPreference = "Stop"
if ($env:OS -eq "Windows_NT") { chcp 65001 | Out-Null }
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$类目录 = Join-Path $根目录 "构建\原生\前端\classes"
$主类 = "中文.原生.前端.前端主程序"
# M29 ADR-033：自举 exe 按平台分桶；windows 保持历史路径以兼容既有脚本与 8.22 断言。
$自举exe = if ($平台 -eq "linux") {
    Join-Path $根目录 "构建\自举\linux\自举前端"
} elseif ($平台 -eq "darwin") {
    Join-Path $根目录 "构建\自举\darwin\自举前端.macos"
} else {
    Join-Path $根目录 "构建\自举\自举前端.exe"
}
$工作 = Join-Path $根目录 "构建\对拍自举IR\$平台"
$教程 = Join-Path $根目录 "教程"
New-Item -ItemType Directory -Force $工作 | Out-Null

$script:通过 = 0
$script:失败 = @()
function 记录失败([string]$消息) { $script:失败 += $消息 }

# 0) 前置检查在 0.2 步之后：参考 classes 与自举 exe 均由 0.2 的参考前端引导编译产出，
# CI 非原生校验阶段不会预生成它们，故不能在此处提前退出。

# 0.1) 平台可执行性探测：windows 宿主只跑 windows；linux/darwin 需对应平台宿主。
$宿主 = if ($env:OS -eq "Windows_NT") { "windows" } elseif ($IsLinux) { "linux" } elseif ($IsMacOS) { "darwin" } else { "unknown" }
if ($宿主 -ne $平台) {
    Write-Output "对拍自举IR：本平台为 $宿主，请求 $平台 需对应平台 runner；已跳过（真机结论由 CI 回写，不虚报）。"
    exit 0
}

# 0.2) 确保自举 exe 是本平台、且不旧于源码。linux/darwin runner 上可能只有他平台产物或旧产物，
# 用驱动的 -参考前端 引导在本平台重编（与 确保自举exe已编译 同口径），避免拿 PE 在 Linux 上跑。
$自举源 = Join-Path $根目录 "原生\自举\自举前端.java"
$cjc = Join-Path $根目录 "cjc.ps1"
$需重建 = -not (Test-Path $自举exe)
if (-not $需重建) {
    $需重建 = (Get-Item $自举源).LastWriteTime -gt (Get-Item $自举exe).LastWriteTime
}
if ($需重建) {
    Write-Output "对拍自举IR：用参考前端在本平台（$平台）引导编译自举 exe"
    # 不吞输出：CI 失败时保留诊断。windows 默认平台不传 -平台（与驱动引导同口径），linux/darwin 传对应平台。
    $引导日志 = Join-Path $工作 "引导编译日志.txt"
    if ($平台 -eq "windows") {
        & $cjc 原生 编译 $自举源 -o $自举exe -参考前端 -无缓存 *> $引导日志
    } else {
        & $cjc 原生 编译 $自举源 -o $自举exe -参考前端 -无缓存 -平台 $平台 *> $引导日志
    }
    # pwsh 7 下被调 .ps1 的 exit 不一定传播到 $LASTEXITCODE，改以产物存在为成功判据（编译失败不会产出 exe）。
    if (-not (Test-Path $自举exe)) {
        # M29 T02：CI 已固定 LLVM 22+ 并允许 CJC_CLANG 覆盖；生产路由语境不再优雅跳过。
        Write-Output "对拍自举IR：本平台自举 exe 现场编译失败（工具链闸门未过，不虚报全绿）"
        Get-Content $引导日志 -Tail 8 -ErrorAction SilentlyContinue | ForEach-Object { Write-Output ("  " + $_) }
        exit 1
    }
}
# 参考 classes 由引导编译连带产出；若仍缺失（如 exe 预存但 classes 被清理），显式编译一次。
if (-not (Test-Path $类目录)) {
    # 用一个临时单源编译触发参考前端 classes 生成（编译动作含 确保前端已编译）。
    $临时源 = Join-Path $工作 "预热.java"
    [System.IO.File]::WriteAllText($临时源, "公开 类 预热 { }", (New-Object System.Text.UTF8Encoding($false)))
    & $cjc 原生 编译 $临时源 -o (Join-Path $工作 "预热.exe") -参考前端 -平台 $平台 *> $null
}
if (-not (Test-Path $类目录)) {
    Write-Output "对拍自举IR：参考前端 classes 缺失（$类目录）"
    exit 1
}

# 1) 35 课逐字节对拍。
$课程 = @(Get-ChildItem $教程 -Filter "第*课*.java" -File |
    Where-Object { $_.Name -match '^第(0[1-9]|[12][0-9]|3[0-5])课' } | Sort-Object Name)
$自举参数 = if ($平台 -eq "windows") { @() } else { @('-平台', $平台) }
$原平台环境变量 = [Environment]::GetEnvironmentVariable('CJC_PLATFORM')
if ($平台 -eq "windows") {
    [Environment]::SetEnvironmentVariable('CJC_PLATFORM', $null)
} else {
    [Environment]::SetEnvironmentVariable('CJC_PLATFORM', $平台)
}
try {
    foreach ($课 in $课程) {
        $基名 = [System.IO.Path]::GetFileNameWithoutExtension($课.Name)
        $自举IR = Join-Path $工作 "$基名.自举.ir"
        $参考IR = Join-Path $工作 "$基名.参考.ir"

        # 传相对根目录的源路径：自举生成器 source_filename 直接用入参，参考前端会相对化，
        # 两者只有都收到相对路径才逐字节一致（与驱动单源编译同口径）。
        # 统一用正斜杠：自举生成器保留入参分隔符，参考前端会规范化为 '/'，两侧须一致。
        $相对源 = $课.FullName.Substring($根目录.Length).TrimStart('\', '/').Replace('\', '/')
        Push-Location $根目录
        try {
            $自举输出 = & $自举exe 编译ir $根目录 $相对源 $自举IR @自举参数 2>&1
        } finally {
            Pop-Location
        }
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path $自举IR)) {
            记录失败 ("$基名：自举生成 IR 失败（exit $LASTEXITCODE）：" + ($自举输出 -join " "))
            continue
        }
        Push-Location $根目录
        try {
            $参考输出 = & java "-Dstdout.encoding=UTF-8" "-Dstderr.encoding=UTF-8" -cp $类目录 $主类 编译LLVM $根目录 $相对源 $参考IR 2>&1
        } finally {
            Pop-Location
        }
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path $参考IR)) {
            记录失败 ("$基名：参考生成 IR 失败（exit $LASTEXITCODE）：" + ($参考输出 -join " "))
            continue
        }
        $甲 = [System.IO.File]::ReadAllText($自举IR, [System.Text.Encoding]::UTF8) -replace "`r`n", "`n"
        $乙 = [System.IO.File]::ReadAllText($参考IR, [System.Text.Encoding]::UTF8) -replace "`r`n", "`n"
        if ($甲 -ceq $乙) {
            $script:通过++
        } else {
            记录失败 ("$基名：自举 IR 与参考 IR 不一致")
        }
    }
} finally {
    [Environment]::SetEnvironmentVariable('CJC_PLATFORM', $原平台环境变量)
}

Write-Output ("对拍自举IR[{0}]：通过 {1} / 共 {2} 课" -f $平台, $script:通过, $课程.Count)
if ($script:失败.Count -gt 0) {
    $script:失败 | Select-Object -First 10 | ForEach-Object { Write-Output ("  失败：" + $_) }
    exit 1
}
Write-Output "对拍自举IR：通过"
exit 0
