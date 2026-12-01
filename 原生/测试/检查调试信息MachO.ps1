# M21 DWARF 断言（macOS Mach-O）：验证 LLVM 后端 Mach-O 产物含中文源文件名与行号（G7）。
# 与 PE 版 检查调试信息.ps1 / ELF 版 检查调试信息Linux.ps1 口径一致；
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
    # M23：复制到纯 ASCII 路径再 dump（对齐 PE/ELF 检查，规避中文路径 ANSI 误读）。
    $读取macos = Join-Path $读取目录 ("obj{0}.macos" -f $序号)
    Copy-Item -LiteralPath $macos -Destination $读取macos -Force
    $行转储 = & $dwarfdump --debug-line $读取macos 2>&1 | Out-String
    $信息转储 = & $dwarfdump --debug-info $读取macos 2>&1 | Out-String
    if ($行转储 -match '第01课|第34课|\.java' -and $信息转储 -match 'DW_TAG_compile_unit') {
        $通过++
    } else {
        $失败 += "$名：DWARF 中文源名/行号缺失"
        # M23 诊断：仅首例打印 line/info 转储片段与两项匹配结果（CI 上无输出无法定位）。
        if (-not $script:DWARF诊断已打印) {
            $行匹配 = [bool]($行转储 -match '第01课|第34课|\.java')
            $信息匹配 = [bool]($信息转储 -match 'DW_TAG_compile_unit')
            Write-Output ("--- DWARF 首个失败诊断（{0}）line匹配={1} info匹配={2} ---" -f $名, $行匹配, $信息匹配)
            $行前 = ($行转储 -split "`n" | Where-Object { $_ -match '\.c|\.java|第|include_directories|file_names' } | Select-Object -First 6) -join ' | '
            Write-Output ("[debug-line 源名行] " + $行前.Substring(0, [Math]::Min(600, $行前.Length)))
            Write-Output ("[debug-info 前200] " + $信息转储.Substring(0, [Math]::Min(200, $信息转储.Length)).Replace("`n", ' '))
            # M23：无过滤全量转储（不带 section 开关），判断是产物无 DWARF 还是 dump 口径不匹配。
            $全转储 = & $dwarfdump $读取macos 2>&1 | Out-String
            $全行 = ($全转储 -split "`n" | Where-Object { $_.Trim() -ne "" } | Select-Object -First 12) -join ' | '
            Write-Output ("[dwarfdump 全量前12行] " + $全行.Substring(0, [Math]::Min(900, $全行.Length)))
            # 检查 Mach-O 是否含 __DWARF 段（Apple clang 交叉编译时 DWARF 落此段）。
            $段们 = & /usr/bin/objdump --macho --private-headers $读取macos 2>&1 | Out-String
            $含段 = [bool]($段们 -match '__DWARF|__debug_info|__debug_line')
            Write-Output ("[Mach-O段含DWARF] " + $含段)
            # M23：dump 缓存模块对象（若含 DWARF 则说明丢失在链接；若无则丢在编译）。
            $模块缓存目录 = Join-Path $根目录 "构建/原生/缓存/模块-darwin"
            $模块对象们 = @(Get-ChildItem -LiteralPath $模块缓存目录 -Filter "*.ll.o" -ErrorAction SilentlyContinue)
            Write-Output ("[缓存模块对象数] " + $模块对象们.Count)
            if ($模块对象们.Count -gt 0) {
                $首个对象ASCII = Join-Path $读取目录 "mod0.o"
                Copy-Item -LiteralPath $模块对象们[0].FullName -Destination $首个对象ASCII -Force
                $模块转储 = & $dwarfdump --debug-info $首个对象ASCII 2>&1 | Out-String
                $模块含DWARF = [bool]($模块转储 -match 'DW_TAG_compile_unit|debug_info contents:.+[0-9A-Fa-f]{6}')
                Write-Output ("[缓存模块对象含DWARF] " + $模块含DWARF + " 名=" + $模块对象们[0].Name)
            }
            # M23：列出工作目录与产物同名的 dSYM（Apple 可能把 DWARF 挪进 dSYM）。
            $dSYM们 = @(Get-ChildItem -LiteralPath $工作目录 -Directory -Filter "*.dSYM" -ErrorAction SilentlyContinue)
            Write-Output ("[dSYM目录数] " + $dSYM们.Count)
            $script:DWARF诊断已打印 = $true
        }
    }
}

Write-Output ("Mach-O DWARF 断言：通过 {0} / 共 {1}" -f $通过, $文件们.Count)
if ($失败.Count -gt 0) { Write-Output ("失败：" + ($失败 -join "、")); exit 1 }
exit 0
