# 发布打包：构建标准库与 Maven 插件，打原生补丁，生成可分发的 zip。
#
# 用法：
#   .\工具\发布\发布.ps1                         # 完整构建并打包（版本默认读 工具\版本.json 的「发布」）
#   .\工具\发布\发布.ps1 -版本 1.0.0 -跳过测试     # 跳过 JUnit
#   .\工具\发布\发布.ps1 -跳过构建                # 仅用现有产物重新打包
#   .\工具\发布\发布.ps1 -跳过原生                # 不构建路线 B 补丁类
#
# 产物：发布\中文Java-<版本>.zip
param(
    [string]$版本 = "",
    [switch]$跳过构建,
    [switch]$跳过测试,
    [switch]$跳过原生,
    [switch]$保留暂存
)

$ErrorActionPreference = "Stop"
if ($env:OS -eq "Windows_NT") { chcp 65001 | Out-Null }
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$root = (Resolve-Path "$PSScriptRoot\..\..").Path

# 版本默认从单一源读取，避免发布包与代码版本漂移
if ([string]::IsNullOrWhiteSpace($版本)) {
    $版本文件 = Join-Path $root "工具\版本.json"
    if (-not (Test-Path $版本文件)) {
        Write-Error "找不到版本源：$版本文件"
        exit 2
    }
    $版本 = (Get-Content -LiteralPath $版本文件 -Raw -Encoding UTF8 | ConvertFrom-Json).发布
}

$发布目录 = Join-Path $root "发布"
$暂存 = Join-Path $发布目录 "中文Java-$版本"
$压缩包 = Join-Path $发布目录 "中文Java-$版本.zip"

function 执行([string]$说明, [scriptblock]$动作) {
    Write-Host "== $说明 ==" -ForegroundColor Cyan
    # 原生命令（如 mvn）会把 JVM 警告写到 stderr，不应被当作失败；成败只看退出码
    $偏好 = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & $动作
        $退出码 = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $偏好
    }
    if ($退出码 -ne 0) {
        Write-Error "$说明 失败（退出码 $退出码）"
        exit $退出码
    }
}

function 复制([string]$源, [string]$目标) {
    if (-not (Test-Path $源)) {
        Write-Error "缺少文件：$源"
        exit 2
    }
    Copy-Item -Path $源 -Destination $目标 -Recurse -Force
}

if (-not (Get-Command mvn -ErrorAction SilentlyContinue)) {
    Write-Error "找不到 mvn，无法构建"
    exit 2
}

# 1) 构建
if (-not $跳过构建) {
    $测试参数 = @()
    if ($跳过测试) {
        $测试参数 = @("-DskipTests")
    }
    执行 "构建标准库 cjc-stdlib" {
        & mvn -q -f "$root\标准库\pom.xml" clean package @测试参数
    }
    执行 "构建 Maven 插件 cjc-maven-plugin" {
        & mvn -q -f "$root\工具\maven-插件\pom.xml" clean package -DskipTests
    }
    if (-not $跳过原生) {
        执行 "构建原生补丁（JDK 25）" {
            & "$root\工具\原生补丁\编译.ps1"
        }
    }
}

# 2) 组装暂存目录
if (Test-Path $暂存) {
    Remove-Item -Recurse -Force $暂存
}
New-Item -ItemType Directory -Force $暂存 | Out-Null

复制 (Join-Path $root "README.md") $暂存
复制 (Join-Path $root "CHANGELOG.md") $暂存
复制 (Join-Path $root "语言规范.md") $暂存
复制 (Join-Path $root "速查表.md") $暂存
复制 (Join-Path $root "AGENTS.md") $暂存
复制 (Join-Path $root "文档\历史") (Join-Path $暂存 "文档\历史")
$发布说明 = Join-Path $root "发布说明-$版本.md"
if (Test-Path $发布说明) {
    Copy-Item $发布说明 $暂存 -Force
} else {
    Write-Warning "未找到 发布说明-$版本.md，分发包中不含发布说明"
}
复制 (Join-Path $root "cjc.ps1") $暂存
复制 (Join-Path $root "教程") $暂存
复制 (Join-Path $root "示例") $暂存

# M27：默认跨平台轨（.cjc + C VM）的运行必需文件。
# cjc.ps1 把所有「原生」子命令转发到 原生\驱动.ps1；不随包分发则该轨完全不可用。
# 只复制运行链必需源，不复制原生\测试\快照等大体积证据文件。
New-Item -ItemType Directory -Force (Join-Path $暂存 "原生\运行时") | Out-Null
New-Item -ItemType Directory -Force (Join-Path $暂存 "原生\虚拟机") | Out-Null
New-Item -ItemType Directory -Force (Join-Path $暂存 "原生\工具") | Out-Null
# 显式完整路径（不用变量插值）：8.27 静态断言逐项核对这些字面量，防止复制清单被悄悄删减。
复制 (Join-Path $root "原生\驱动.ps1") (Join-Path $暂存 "原生")
# 前端 javac 源码：驱动的 确保前端已编译 需要这 5 个 src 目录（23 个 .java）。
复制 (Join-Path $root "原生\前端\src") (Join-Path $暂存 "原生\前端")
复制 (Join-Path $root "原生\中间表示\src") (Join-Path $暂存 "原生\中间表示")
复制 (Join-Path $root "原生\后端C\src") (Join-Path $暂存 "原生\后端C")
复制 (Join-Path $root "原生\后端LLVM\src") (Join-Path $暂存 "原生\后端LLVM")
复制 (Join-Path $root "原生\后端字节码\src") (Join-Path $暂存 "原生\后端字节码")
# 词表桥接：原生前端运行时读取单一数据源，不复制词表。
复制 (Join-Path $root "原生\工具\词表桥接.ps1") (Join-Path $暂存 "原生\工具")
# 预置已编译前端 classes：驱动的 确保前端已编译 若发现源码比 .已编译 新会重新 javac，
# 而 javac.exe 在非 UTF-8 ACP 的机器上无法正确接收中文 .java 源文件名（历史坑，CI 靠系统 ACP=65001 绕过）。
# 分发包自带 classes 且时间戳新于源码，即可跳过该步，开箱即用。
New-Item -ItemType Directory -Force (Join-Path $暂存 "构建\原生\前端\classes") | Out-Null
$已编译类目录 = Join-Path $root "构建\原生\前端\classes"
if (Test-Path $已编译类目录) {
    Copy-Item -Path (Join-Path $已编译类目录 "*") -Destination (Join-Path $暂存 "构建\原生\前端\classes") -Recurse -Force
} else {
    Write-Error "找不到已编译前端 classes（$已编译类目录）；请先运行一次 .\cjc.ps1 原生 检查"
    exit 2
}
复制 (Join-Path $root "原生\运行时\cjkrt.h") (Join-Path $暂存 "原生\运行时")
复制 (Join-Path $root "原生\运行时\cjk_platform.h") (Join-Path $暂存 "原生\运行时")
复制 (Join-Path $root "原生\运行时\cjk_platform.c") (Join-Path $暂存 "原生\运行时")
复制 (Join-Path $root "原生\运行时\cjkrt.c") (Join-Path $暂存 "原生\运行时")
复制 (Join-Path $root "原生\运行时\gc.c") (Join-Path $暂存 "原生\运行时")
复制 (Join-Path $root "原生\运行时\值.c") (Join-Path $暂存 "原生\运行时")
复制 (Join-Path $root "原生\运行时\文本.c") (Join-Path $暂存 "原生\运行时")
复制 (Join-Path $root "原生\运行时\集合.c") (Join-Path $暂存 "原生\运行时")
复制 (Join-Path $root "原生\运行时\文件.c") (Join-Path $暂存 "原生\运行时")
复制 (Join-Path $root "原生\运行时\标准库.c") (Join-Path $暂存 "原生\运行时")
复制 (Join-Path $root "原生\虚拟机\cjc_vm.h") (Join-Path $暂存 "原生\虚拟机")
复制 (Join-Path $root "原生\虚拟机\vm加载.c") (Join-Path $暂存 "原生\虚拟机")
复制 (Join-Path $root "原生\虚拟机\vm执行.c") (Join-Path $暂存 "原生\虚拟机")
复制 (Join-Path $root "原生\虚拟机\vm主.c") (Join-Path $暂存 "原生\虚拟机")
复制 (Join-Path $root "原生\虚拟机\构建虚拟机.ps1") (Join-Path $暂存 "原生\虚拟机")
复制 (Join-Path $root "工具\CI\构建虚拟机.sh") (Join-Path $暂存 "原生\虚拟机")

# ---- M30 T03.2：三平台预编译 VM 随包（可复现来源：CI artifact 汇总到 构建\字节码\预编译\<平台>\）----
# D2=全量随包；D3=不可复现/缺失则退回「源码 + 构建脚本」分发，不虚报开箱即用。
$预编译源根 = Join-Path $root "构建\字节码\预编译"
$预编译目标根 = Join-Path $暂存 "原生\虚拟机\预编译"
$随包清单 = @("# M30 VM 三平台预编译清单（发布包内，随 原生\虚拟机\预编译\<平台>\ 分放）")
$随包平台 = @()
foreach ($平台 in @("windows", "linux", "darwin")) {
    $源目录 = Join-Path $预编译源根 $平台
    $清单源 = Join-Path $源目录 "VM-SHA256.txt"
    $二进制名 = if ($平台 -eq "windows") { "cjc_vm.exe" } else { "cjc_vm" }
    $二进制源 = Join-Path $源目录 $二进制名
    if ((Test-Path -LiteralPath $二进制源) -and (Test-Path -LiteralPath $清单源)) {
        $目标目录 = Join-Path $预编译目标根 $平台
        New-Item -ItemType Directory -Force $目标目录 | Out-Null
        Copy-Item -LiteralPath $二进制源 -Destination (Join-Path $目标目录 $二进制名) -Force
        Copy-Item -LiteralPath $清单源 -Destination (Join-Path $目标目录 "VM-SHA256.txt") -Force
        $sha = (Get-FileHash -Algorithm SHA256 -LiteralPath $二进制源).Hash
        $随包清单 += "$平台|$二进制名|SHA256=$sha"
        $随包平台 += $平台
        Write-Host "M30 随包 VM：$平台（$二进制名，SHA256 $sha）" -ForegroundColor Green
    } else {
        Write-Warning "M30 平台 $平台 预编译 VM 缺失或未附清单；该平台退回「源码 + 构建脚本」分发（不虚报开箱即用）。"
    }
}
if ($随包平台.Count -gt 0) {
    New-Item -ItemType Directory -Force $预编译目标根 | Out-Null
    Set-Content -LiteralPath (Join-Path $预编译目标根 "VM-SHA256.txt") -Value $随包清单 -Encoding utf8
    Write-Host "M30 随包平台：$($随包平台 -join '、')" -ForegroundColor Green
} else {
    Write-Warning "M30 无任何平台预编译 VM 随包；发布包仅含源码 + 构建脚本（提示用户本机构建）。"
}

# ---- M31 T04.3：三平台自举编译器随包（可复现来源：CI artifact 汇总到 构建\自举\预编译\<平台>\）----
# D4=缺平台退回 Java 参考前端 + JDK 提示，不虚报免 JDK。保留自举源码作可复现来源。
New-Item -ItemType Directory -Force (Join-Path $暂存 "原生\自举") | Out-Null
复制 (Join-Path $root "原生\自举\自举前端.java") (Join-Path $暂存 "原生\自举\自举前端.java")
# 驱动的 确保自举exe已编译 以时间戳判断是否需要 javac 重建；发布包里源码是快照，
# 固化为旧时间戳，确保随包 exe 永远更新，避免用户无 JDK 时被触发重建。
(Get-Item (Join-Path $暂存 "原生\自举\自举前端.java")).LastWriteTime = [datetime]'2020-01-01'
$编译器源根 = Join-Path $root "构建\自举\预编译"
$编译器目标根 = Join-Path $暂存 "原生\自举\预编译"
$编译器清单 = @("# M31 自举编译器三平台预编译清单（发布包内，随 原生\自举\预编译\<平台>\ 分放）")
$编译器随包 = @()
foreach ($平台 in @("windows", "linux", "darwin")) {
    $源目录 = Join-Path $编译器源根 $平台
    $清单源 = Join-Path $源目录 "编译器-SHA256.txt"
    $二进制名 = if ($平台 -eq "windows") { "自举前端.exe" } elseif ($平台 -eq "linux") { "自举前端" } else { "自举前端.macos" }
    $二进制源 = Join-Path $源目录 $二进制名
    if ((Test-Path -LiteralPath $二进制源) -and (Test-Path -LiteralPath $清单源)) {
        $目标目录 = Join-Path $编译器目标根 $平台
        New-Item -ItemType Directory -Force $目标目录 | Out-Null
        Copy-Item -LiteralPath $二进制源 -Destination (Join-Path $目标目录 $二进制名) -Force
        Copy-Item -LiteralPath $清单源 -Destination (Join-Path $目标目录 "编译器-SHA256.txt") -Force
        $sha = (Get-FileHash -Algorithm SHA256 -LiteralPath $二进制源).Hash
        $编译器清单 += "$平台|$二进制名|SHA256=$sha"
        $编译器随包 += $平台
        Write-Host "M31 随包编译器：$平台（$二进制名，SHA256 $sha）" -ForegroundColor Green
    } else {
        Write-Warning "M31 平台 $平台 自举编译器缺失或未附清单；该平台编译将退回 Java 参考前端（需 JDK），不虚报免 JDK。"
    }
}
if ($编译器随包.Count -gt 0) {
    New-Item -ItemType Directory -Force $编译器目标根 | Out-Null
    Set-Content -LiteralPath (Join-Path $编译器目标根 "编译器-SHA256.txt") -Value $编译器清单 -Encoding utf8
    Write-Host "M31 随包编译器平台：$($编译器随包 -join '、')" -ForegroundColor Green
} else {
    Write-Warning "M31 无任何平台自举编译器随包；发布包编译将走 Java 参考前端（需 JDK）。"
}

# 最小 .cjc 示例：ASCII 文件名避免中文文件名在非 UTF-8 ACP 机器上传给 exe 时乱码。
# 源文件内容仍是中文 Java（类名/打印文本为中文），仅文件名用 ASCII。
Copy-Item -LiteralPath (Join-Path $root "示例\你好世界.java") -Destination (Join-Path $暂存 "示例\hello.java") -Force
# M32 T04.3：最小多源样例随包（ASCII 文件名 + 中文源码），用于 cjc.sh / 一键运行.sh 免 JDK 多源链路。
New-Item -ItemType Directory -Force (Join-Path $暂存 "示例\multi") | Out-Null
Copy-Item -LiteralPath (Join-Path $root "示例\multi\main.java"), (Join-Path $root "示例\multi\greeting.java") `
    (Join-Path $暂存 "示例\multi") -Force
# M30 T03.3/T04：预编译 hello.cjc 随包 + 一键运行脚本（解压后直接 .\一键运行.ps1 示例\hello.java）。
# 在主仓库编译（避免暂存目录中文路径经命令行传参丢字），再拷回暂存。
复制 (Join-Path $root "一键运行.ps1") $暂存
# M31 T05：POSIX 平台免 PowerShell 入口随包（Windows 继续用 .ps1）。
复制 (Join-Path $root "cjc.sh") $暂存
复制 (Join-Path $root "一键运行.sh") $暂存
$示例cjc临时 = Join-Path ([System.IO.Path]::GetTempPath()) ("cjc-hello-" + [guid]::NewGuid().ToString("N") + ".cjc")
$cjc日志 = Join-Path ([System.IO.Path]::GetTempPath()) "cjc-publish-hello.log"
# 主仓库示例源名为 你好世界.java；发布包内改名为 hello.java（ASCII 文件名避免传参乱码）。
& (Join-Path $root "cjc.ps1") 原生 编译字节码 (Join-Path $root "示例\你好世界.java") $示例cjc临时 *> $cjc日志
if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $示例cjc临时)) {
    Write-Warning "M30 预编译 hello.cjc 失败；用户仍可用 一键运行.ps1 现场编译（不虚报预编译示例）。"
    Get-Content -LiteralPath $cjc日志 -Encoding utf8 -Tail 4 -ErrorAction SilentlyContinue | ForEach-Object { Write-Warning $_ }
} else {
    Copy-Item -LiteralPath $示例cjc临时 -Destination (Join-Path $暂存 "示例\hello.cjc") -Force
    Write-Host "M30 预编译示例随包：示例\hello.cjc" -ForegroundColor Green
}
Remove-Item -LiteralPath $示例cjc临时 -Force -ErrorAction SilentlyContinue

New-Item -ItemType Directory -Force (Join-Path $暂存 "工具\cjc") | Out-Null
Copy-Item "$root\工具\cjc\Cjc.java", "$root\工具\cjc\关键字表.txt", "$root\工具\cjc\近义词典.txt", "$root\工具\cjc\词林.txt", "$root\工具\cjc\词典源.json", "$root\工具\cjc\词典源.py", "$root\工具\cjc\同步词表.ps1", "$root\工具\cjc\词典更新.ps1", "$root\工具\cjc\提交前检查.ps1" `
    (Join-Path $暂存 "工具\cjc") -Force
# 原生前端词表桥接读取这 3 份词表（此前只随 Cjc 路线分发，缺则「原生 编译字节码」失败）。
Copy-Item "$root\工具\cjc\方法糖.txt", "$root\工具\cjc\诊断中文表.txt", "$root\工具\cjc\词表.psm1", "$root\工具\cjc\粘连排除词.txt" `
    (Join-Path $暂存 "工具\cjc") -Force

复制 (Join-Path $root "工具\版本.json") (Join-Path $暂存 "工具")
复制 (Join-Path $root "工具\原生补丁") (Join-Path $暂存 "工具\原生补丁")
复制 (Join-Path $root "工具\对话") (Join-Path $暂存 "工具")

New-Item -ItemType Directory -Force (Join-Path $暂存 "标准库") | Out-Null
$标准库jar = Get-ChildItem "$root\标准库\target\cjc-stdlib-*.jar" -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $标准库jar) {
    Write-Error "找不到标准库 jar，请先构建"
    exit 2
}
Copy-Item $标准库jar.FullName (Join-Path $暂存 "标准库") -Force
Copy-Item "$root\标准库\pom.xml" (Join-Path $暂存 "标准库") -Force
复制 (Join-Path $root "标准库\src") (Join-Path $暂存 "标准库")

New-Item -ItemType Directory -Force (Join-Path $暂存 "工具\maven-插件") | Out-Null
$插件jar = Get-ChildItem "$root\工具\maven-插件\target\cjc-maven-plugin-*.jar" -ErrorAction SilentlyContinue | Select-Object -First 1
if ($插件jar) {
    Copy-Item $插件jar.FullName (Join-Path $暂存 "工具\maven-插件") -Force
} else {
    Write-Warning "未找到 Maven 插件 jar，分发包中不含插件"
}

$扩展源 = Join-Path $root "工具\vscode-中文java"
if (Test-Path $扩展源) {
    # 除 vsix 外还带上 关键字数据.json 与 syntaxes\中文java.tmLanguage.json，
    # 分发包内的 同步词表.ps1 / 词典更新.ps1 需要写这两个文件
    复制 $扩展源 (Join-Path $暂存 "工具\vscode-中文java")
    if (-not (Get-ChildItem (Join-Path $扩展源 "*.vsix") -ErrorAction SilentlyContinue)) {
        Write-Warning "未找到 VSCode 扩展 vsix，分发包中只含扩展源码"
    }
} else {
    Write-Warning "未找到 VSCode 扩展目录，分发包中不含扩展"
}

New-Item -ItemType Directory -Force $发布目录 | Out-Null

# 3) 压缩
if (Test-Path $压缩包) {
    Remove-Item -Force $压缩包
}
Compress-Archive -Path (Join-Path $暂存 "*") -DestinationPath $压缩包 -CompressionLevel Optimal
$大小KB = [math]::Round((Get-Item $压缩包).Length / 1KB, 1)
$文件数 = (Get-ChildItem $暂存 -Recurse -File).Count

if (-not $保留暂存) {
    Remove-Item -Recurse -Force $暂存
}

Write-Host "发布完成：$压缩包（$文件数 个文件，$大小KB KB）" -ForegroundColor Green
