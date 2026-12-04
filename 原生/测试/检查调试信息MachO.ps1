# M23 修复（2026-12-04）：Apple ld 默认不把 DWARF 嵌入最终 Mach-O，而是以 N_OSO 引用中间 .o；
# 驱动在链接后调用 dsymutil 物化 <产物>.dSYM，本断言改为检查 dSYM 中的中文源名/行号。
# 与 PE 版 检查调试信息.ps1 / ELF 版 检查调试信息Linux.ps1 目标一致；
# Mach-O 用 llvm-dwarfdump（--debug-line / --debug-info）替代 readelf（ADR-024 CJK_DWARFDUMP）。
# 非 macOS 宿主按 G7 标注「CI 实跑待环境」退出 0，不虚报全绿。
# 用法: pwsh -File 原生/测试/检查调试信息MachO.ps1 [-路径 <文件...>]
param(
    [string]$根目录 = (Resolve-Path "$PSScriptRoot\..\..").Path,
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$路径
)

$ErrorActionPreference = "Continue"
if ($env:OS -eq "Windows_NT") { chcp 65001 | Out-Null }
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

if ($env:OS -eq "Windows_NT" -or -not (Test-Path '/usr/bin/clang')) {
    Write-Output "=== Mach-O DWARF 断言：CI 实跑待环境 ==="
    Write-Output "  llvm-dwarfdump 检查将在 GitHub Actions macos-latest job 真机执行（ADR-024 G7）。"
    exit 0
}

$dwarfdump = if ($env:CJK_DWARFDUMP) { $env:CJK_DWARFDUMP } else { "llvm-dwarfdump" }
if (-not (Get-Command $dwarfdump -ErrorAction SilentlyContinue)) {
    Write-Output "缺少 llvm-dwarfdump：$dwarfdump（可用 CJK_DWARFDUMP 指定）"
    exit 2
}

$cjc = Join-Path $根目录 "cjc.ps1"
$工作目录 = Join-Path $根目录 "构建/原生/DWARF断言MachO"
if (Test-Path $工作目录) { [System.IO.Directory]::Delete($工作目录, $true) }
New-Item -ItemType Directory -Force $工作目录 | Out-Null
# M23：与 PE/ELF 检查对齐——llvm-dwarfdump 在含中文路径下可能 ANSI 误读，
# 复制产物到纯 ASCII 临时路径再读取（DWARF 内嵌的中文源名与产物路径无关）。
$读取目录 = Join-Path ([System.IO.Path]::GetTempPath()) "cjk_dwarf_macho_tmp"
if (Test-Path $读取目录) { [System.IO.Directory]::Delete($读取目录, $true) }
New-Item -ItemType Directory -Force $读取目录 | Out-Null

if (-not $路径 -or $路径.Count -eq 0) {
    $路径 = @("教程/第01课你好世界.java", "教程/第34课密封类.java")
}
$文件们 = foreach ($项 in $路径) { Get-Item (Join-Path $根目录 $项) }

$通过 = 0
$失败 = @()
$序号 = 0
$script:DWARF诊断已打印 = $false
foreach ($文件 in $文件们) {
    $序号++
    $名 = $文件.BaseName
    $macos = Join-Path $工作目录 ("obj{0}.macos" -f $序号)
    & $cjc 原生 llvm 编译 $文件.FullName -平台 darwin -o $macos *> $null
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $macos)) {
        $失败 += "$名：Mach-O 编译失败"
        continue
    }
    # Mach-O magic：0xFEEDFACF（小端 CF FA ED FE）。
    $magic = [System.IO.File]::ReadAllBytes($macos)[0..3]
    if (-not ($magic[0] -eq 0xCF -and $magic[1] -eq 0xFA -and $magic[2] -eq 0xED -and $magic[3] -eq 0xFE)) {
        $失败 += "$名：产物非 Mach-O 64"
        continue
    }
    # M23 修复：Apple 默认不把 DWARF 嵌入主产物；优先 dump 驱动生成的 dSYM。
    # 复制到纯 ASCII 路径再 dump（规避中文路径 ANSI 误读；DWARF 内嵌源名与产物路径无关）。
    $读取macos = Join-Path $读取目录 ("obj{0}.macos" -f $序号)
    Copy-Item -LiteralPath $macos -Destination $读取macos -Force
    $读取目标 = $读取macos
    $dSYM源 = $macos + ".dSYM"
    $dSYM存在 = Test-Path -LiteralPath $dSYM源
    if ($dSYM存在) {
        $读取目标 = Join-Path $读取目录 ("obj{0}.macos.dSYM" -f $序号)
        if (Test-Path -LiteralPath $读取目标) {
            Remove-Item -LiteralPath $读取目标 -Recurse -Force -ErrorAction SilentlyContinue
        }
        Copy-Item -LiteralPath $dSYM源 -Destination $读取目标 -Recurse -Force
        # llvm-dwarfdump 可直接读 dSYM bundle；显式落到 DWARF 二进制更稳。
        $dSYM二进制 = Join-Path $读取目标 ("Contents/Resources/DWARF/obj{0}.macos" -f $序号)
        if (Test-Path -LiteralPath $dSYM二进制) { $读取目标 = $dSYM二进制 }
    }
    $中文源名正则 = '[\u4e00-\u9fff].*\.java'
    $行转储 = & $dwarfdump --debug-line $读取目标 2>&1 | Out-String
    $信息转储 = & $dwarfdump --debug-info $读取目标 2>&1 | Out-String
    $源名命中 = [bool](($行转储 -match $中文源名正则) -or ($信息转储 -match $中文源名正则))
    $编译单元命中 = [bool]($信息转储 -match 'DW_TAG_compile_unit')
    if ($源名命中 -and $编译单元命中) {
        $通过++
    } else {
        $失败 += "$名：dSYM 中文源名/行号缺失（dSYM=$dSYM存在）"
        # M23 诊断：仅首例打印 line/info 转储片段与两项匹配结果（CI 上无输出无法定位）。
        if (-not $script:DWARF诊断已打印) {
            Write-Output ("--- DWARF 首个失败诊断（{0}）dSYM存在={1} 源名命中={2} 编译单元命中={3} ---" -f $名, $dSYM存在, $源名命中, $编译单元命中)
            Write-Output ("[dump目标] " + $读取目标)
            $行前 = ($行转储 -split "`n" | Where-Object { $_ -match '\.c|\.java|第|include_directories|file_names' } | Select-Object -First 6) -join ' | '
            Write-Output ("[debug-line 源名行] " + $行前.Substring(0, [Math]::Min(600, $行前.Length)))
            Write-Output ("[debug-info 前200] " + $信息转储.Substring(0, [Math]::Min(200, $信息转储.Length)).Replace("`n", ' '))
            # 主产物无 DWARF 是 Apple 默认行为，仅作诊断，不作为失败条件。
            $段们 = & /usr/bin/objdump --macho --private-headers $读取macos 2>&1 | Out-String
            $含段 = [bool]($段们 -match '__DWARF|__debug_info|__debug_line')
            Write-Output ("[Mach-O主产物段含DWARF] " + $含段 + "（Apple 默认外置，不作为失败条件）")
            $script:DWARF诊断已打印 = $true
        }
    }
}

Write-Output ("Mach-O DWARF 断言：通过 {0} / 共 {1}" -f $通过, $文件们.Count)
if ($失败.Count -gt 0) { Write-Output ("失败：" + ($失败 -join "、")); exit 1 }
exit 0
