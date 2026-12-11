# M32（ADR-036）+ M34（ADR-038）：多源字节码自举产物三平台硬闸门。
#
# 每组样例做三件事：
#   1. Java 参考前端与平台自举 exe 分别编出多源 .cjc，比对长度 + SHA256 + 逐字节；
#   2. 两份 .cjc 各自在本平台 C VM 上运行，比对 stdout 与退出码；
#   3. 10 源样例额外锁定行号表逐字节（M34 内容签名覆盖表闸门）。
#
# 口径约束：
#   - 自举 exe 输出 hex 文本，由本脚本解码为二进制 .cjc（复用 M31 同口径）。
#   - 源路径传「相对根目录」并切工作目录到根目录，规避中文/绝对路径 argv 失真。
#   - 平台与样例均用显式命名参数，避免 Unix 上 splatting 误判（M29 教训）。
param(
    [string]$根目录 = (Resolve-Path "$PSScriptRoot\..\..").Path,
    [string]$平台 = "",
    [ValidateSet("全部", "六源", "十源", "最小")]
    [string]$样例 = "全部"
)

$ErrorActionPreference = "Continue"
if ($env:OS -eq "Windows_NT") { chcp 65001 | Out-Null }
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

if ([string]::IsNullOrWhiteSpace($平台)) {
    $平台 = if ($env:OS -eq "Windows_NT") { "windows" } else {
        $内核 = (& uname -s 2>$null | Out-String).Trim()
        if ($内核 -eq "Darwin") { "darwin" } elseif ($内核 -eq "Linux") { "linux" } else { "" }
    }
}
if ($平台 -notin @("windows", "linux", "darwin")) {
    Write-Output "M32 多源影子对拍：无法判定平台（$平台），请显式传 -平台 windows|linux|darwin。"
    exit 2
}

$自举exe = if ($平台 -eq "linux") {
    Join-Path $根目录 "构建\自举\linux\自举前端"
} elseif ($平台 -eq "darwin") {
    Join-Path $根目录 "构建\自举\darwin\自举前端.macos"
} else {
    Join-Path $根目录 "构建\自举\自举前端.exe"
}
if (-not (Test-Path -LiteralPath $自举exe)) {
    Write-Output "M32 多源影子对拍：缺少 $平台 自举 exe（$自举exe），请先构建。"
    exit 2
}
if ($平台 -ne "windows") {
    $chmod = Get-Command chmod -ErrorAction SilentlyContinue
    if ($chmod) { & $chmod.Source +x $自举exe 2>$null }
}

$类目录 = Join-Path $根目录 "构建\原生\前端\classes"
$主类 = "中文.原生.前端.前端主程序"
if (-not (Test-Path (Join-Path $类目录 "中文\原生\前端\前端主程序.class"))) {
    Write-Output "M32 多源影子对拍：缺少参考前端 classes（$类目录），请先跑一次 原生 检查。"
    exit 2
}

$虚拟机 = @(
    (Join-Path $根目录 "原生\虚拟机\预编译\$平台\cjc_vm.exe"),
    (Join-Path $根目录 "原生\虚拟机\预编译\$平台\cjc_vm"),
    (Join-Path $根目录 "构建\字节码\cjc_vm.exe"),
    (Join-Path $根目录 "构建\字节码\cjc_vm")
) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $虚拟机) {
    Write-Output "M32 多源影子对拍：未找到本平台 cjc_vm(.exe)，请先构建虚拟机。"
    exit 2
}

function Hex转字节([string]$Hex文本, [string]$输出路径) {
    $净 = $Hex文本.Trim() -replace "\s", ""
    if ($净.Length % 2 -ne 0) { throw "hex 长度为奇数" }
    $字节 = New-Object byte[] ($净.Length / 2)
    for ($i = 0; $i -lt $字节.Length; $i++) {
        $字节[$i] = [System.Convert]::ToByte($净.Substring($i * 2, 2), 16)
    }
    [System.IO.File]::WriteAllBytes($输出路径, $字节)
    return $字节.Length
}

function 取根相对([string]$路径) {
    $绝对 = [System.IO.Path]::GetFullPath($路径)
    $规范根 = [System.IO.Path]::GetFullPath($根目录).TrimEnd('\', '/')
    if ($绝对.StartsWith($规范根 + '\', [StringComparison]::OrdinalIgnoreCase) -or
        $绝对.StartsWith($规范根 + '/', [StringComparison]::OrdinalIgnoreCase)) {
        return $绝对.Substring($规范根.Length + 1).Replace('\', '/')
    }
    return $绝对.Replace('\', '/')
}

function 相同字节([string]$甲, [string]$乙) {
    if (-not (Test-Path $甲) -or -not (Test-Path $乙)) { return $false }
    $甲字节 = [System.IO.File]::ReadAllBytes($甲)
    $乙字节 = [System.IO.File]::ReadAllBytes($乙)
    if ($甲字节.Length -ne $乙字节.Length) { return $false }
    for ($i = 0; $i -lt $甲字节.Length; $i++) {
        if ($甲字节[$i] -ne $乙字节[$i]) { return $false }
    }
    return $true
}

function 收集样例([string]$名) {
    if ($名 -eq "六源") {
        $目录 = Join-Path $根目录 "原生\测试\自举多文件样例"
        $入口 = Join-Path $目录 "06主程序.java"
        $其他 = @(Get-ChildItem $目录 -Filter *.java -File |
            Where-Object { $_.FullName -ne $入口 } | Sort-Object Name | ForEach-Object { $_.FullName })
    } elseif ($名 -eq "十源") {
        $目录 = Join-Path $根目录 "示例工程\src\main\中文\演示"
        $入口 = Join-Path $目录 "应用\主程序.java"
        $其他 = @(Get-ChildItem $目录 -Recurse -Filter *.java -File |
            Where-Object { $_.FullName -ne $入口 } | Sort-Object FullName | ForEach-Object { $_.FullName })
    } else {
        $目录 = Join-Path $根目录 "示例\multi"
        $入口 = Join-Path $目录 "main.java"
        $其他 = @(Get-ChildItem $目录 -Filter *.java -File |
            Where-Object { $_.FullName -ne $入口 } | Sort-Object Name | ForEach-Object { $_.FullName })
    }
    if (-not (Test-Path -LiteralPath $入口)) { return @() }
    return @($入口) + @($其他)
}

$选择 = @()
if ($样例 -eq "全部") { $选择 = @("最小", "六源", "十源") } else { $选择 = @($样例) }
$临时 = Join-Path ([System.IO.Path]::GetTempPath()) ("cjc-m32-shadow-" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Force -Path $临时 | Out-Null

$通过 = 0
$失败 = @()
$根正 = $根目录.Replace('\', '/')
foreach ($名 in $选择) {
    $源们 = @(收集样例 $名)
    if ($源们.Count -eq 0) {
        $失败 += "$名（样例源文件缺失）"
        continue
    }
    $标签 = "M32-$名"
    $参考 = Join-Path $临时 "$标签.ref.cjc"
    $十六进制 = Join-Path $临时 "$标签.boot.hex"
    $自举 = Join-Path $临时 "$标签.boot.cjc"
    $参考出 = Join-Path $临时 "$标签.ref.out"
    $自举出 = Join-Path $临时 "$标签.boot.out"
    $参考错 = Join-Path $临时 "$标签.ref.err"
    $自举错 = Join-Path $临时 "$标签.boot.err"

    & java "-Dstdout.encoding=UTF-8" "-Dstderr.encoding=UTF-8" "-Dfile.encoding=UTF-8" `
        -cp $类目录 $主类 编译模块字节码 $根目录 $参考 @源们 1> $null 2> $参考错
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $参考)) {
        $失败 += "$名（参考编译失败，退出码 $LASTEXITCODE）"
        continue
    }

    $源相对们 = @($源们 | ForEach-Object { 取根相对 $_ })
    Push-Location $根目录
    try {
        & $自举exe 编译模块字节码 $根正 $十六进制 @源相对们 1> $null 2> $自举错
        $码 = $LASTEXITCODE
    } finally {
        Pop-Location
    }
    if ($码 -ne 0 -or -not (Test-Path $十六进制)) {
        $失败 += "$名（自举编译失败，退出码 $码）"
        continue
    }
    try {
        $长度 = Hex转字节 ([System.IO.File]::ReadAllText($十六进制, [System.Text.Encoding]::UTF8)) $自举
    } catch {
        $失败 += "$名（hex 解码失败：$($_.Exception.Message)）"
        continue
    }

    $哈参考 = (Get-FileHash -LiteralPath $参考 -Algorithm SHA256).Hash
    $哈自举 = (Get-FileHash -LiteralPath $自举 -Algorithm SHA256).Hash
    if ($哈参考 -ne $哈自举 -or -not (相同字节 $参考 $自举)) {
        $失败 += "$名（.cjc 非逐字节一致：参考 $哈参考 / 自举 $哈自举，长度 $长度）"
        continue
    }

    & $虚拟机 $参考 1> $参考出 2> $参考错
    $参考退出码 = $LASTEXITCODE
    & $虚拟机 $自举 1> $自举出 2> $自举错
    $自举退出码 = $LASTEXITCODE
    if ($参考退出码 -ne $自举退出码 -or -not (相同字节 $参考出 $自举出)) {
        $失败 += "$名（VM 输出/退出码不一致：$参考退出码 / $自举退出码）"
        continue
    }

    $通过++
    Write-Output ("通过  {0}  {1} 源  .cjc {2} 字节  SHA256={3}" -f $名, $源们.Count, $长度, $哈自举)
}

Remove-Item -LiteralPath $临时 -Recurse -Force -ErrorAction SilentlyContinue
Write-Output ("M32 多源影子对拍（{0}，{1}）：{2}/{3} 通过" -f $平台, $样例, $通过, $选择.Count)
if ($失败.Count -gt 0) {
    $失败 | ForEach-Object { Write-Output ("失败  " + $_) }
    exit 1
}
Write-Output "M32 T03/M34 T05：多源 .cjc 逐字节一致，VM 输出一致，闸门通过。"
exit 0
