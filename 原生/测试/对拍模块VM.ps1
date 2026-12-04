# M25 阶段D：多文件模块三方对拍（JVM 参考解释器 / Java 字节码解释器 / C VM）。
# 多源先经「编译模块字节码」合成单个 .cjc，三路 stdout、stderr 归一化换行后逐字节一致，退出码一致。
# 用法：.\原生\测试\对拍模块VM.ps1 [-根目录 <目录>] [-类目录 <目录>] [-样例 示例工程|自举多文件]
param(
    [string]$根目录 = (Resolve-Path "$PSScriptRoot\..\..").Path,
    [string]$类目录 = (Join-Path (Resolve-Path "$PSScriptRoot\..\..").Path "构建\原生\前端\classes"),
    [ValidateSet("示例工程", "自举多文件")]
    [string]$样例 = "示例工程"
)

$ErrorActionPreference = "Continue"
if ($env:OS -eq "Windows_NT") { chcp 65001 | Out-Null }
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
foreach ($k in @([Environment]::GetEnvironmentVariables().Keys | Where-Object { $_ -match '(?i)proxy' })) {
    [Environment]::SetEnvironmentVariable($k, $null)
}

if ($样例 -eq "示例工程") {
    $源目录 = Join-Path $根目录 "示例工程\src\main\中文\演示"
    $入口 = Join-Path $源目录 "应用\主程序.java"
    $其他源 = @(Get-ChildItem $源目录 -Recurse -Filter *.java -File |
        Where-Object { $_.FullName -ne $入口 } | Sort-Object FullName | ForEach-Object { $_.FullName })
} else {
    $源目录 = Join-Path $根目录 "原生\测试\自举多文件样例"
    $入口 = Join-Path $源目录 "06主程序.java"
    $其他源 = @(Get-ChildItem $源目录 -Filter *.java -File |
        Where-Object { $_.FullName -ne $入口 } | Sort-Object Name | ForEach-Object { $_.FullName })
}
$全部源 = @($入口) + $其他源
if (-not (Test-Path $入口) -or $其他源.Count -lt 1) {
    Write-Output "多文件样例不完整：$源目录"
    exit 2
}

$虚拟机 = @("cjc_vm.exe", "cjc_vm") |
    ForEach-Object { Join-Path $根目录 (Join-Path "构建\字节码" $_) } |
    Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $虚拟机) {
    Write-Output "未找到 cjc_vm(.exe)；请先构建 C VM。"
    exit 2
}

$工作目录 = Join-Path $根目录 (Join-Path "构建\字节码\对拍模块VM" $样例)
if (Test-Path $工作目录) { [System.IO.Directory]::Delete($工作目录, $true) }
New-Item -ItemType Directory -Force $工作目录 | Out-Null
$字节码路径 = Join-Path $工作目录 "模块.cjc"

function 归一化([string]$文件) {
    if (-not (Test-Path $文件)) { return "" }
    $文本 = [System.IO.File]::ReadAllText($文件, [System.Text.Encoding]::UTF8)
    return (($文本 -split "\r?\n") -join "`n")
}

$主类 = "中文.原生.前端.前端主程序"
$公共前端参数 = @("-Dstdout.encoding=UTF-8", "-Dstderr.encoding=UTF-8", "-Dfile.encoding=UTF-8", "-cp", $类目录, $主类)

$Jvm出 = Join-Path $工作目录 "jvm.out"
$Jvm错 = Join-Path $工作目录 "jvm.err"
$Bc出 = Join-Path $工作目录 "bc.out"
$Bc错 = Join-Path $工作目录 "bc.err"
$Vm出 = Join-Path $工作目录 "vm.out"
$Vm错 = Join-Path $工作目录 "vm.err"

# ① JVM 参考：多文件解释器。
& java @公共前端参数 运行模块 $根目录 @全部源 1> $Jvm出 2> $Jvm错
$jvm码 = $LASTEXITCODE

# ② 多源 → 单个 .cjc → Java 字节码解释器。
& java @公共前端参数 编译模块字节码 $根目录 $字节码路径 @全部源 1> $null 2> $Bc错
if ($LASTEXITCODE -ne 0 -or -not (Test-Path $字节码路径)) {
    Write-Output "失败：$样例 生成 .cjc 失败"
    exit 1
}
& java @公共前端参数 运行字节码 $根目录 $字节码路径 1> $Bc出 2> $Bc错
$bc码 = $LASTEXITCODE

# ③ 同一份 .cjc → C VM。
& $虚拟机 $字节码路径 1> $Vm出 2> $Vm错
$vm码 = $LASTEXITCODE

$甲 = 归一化 $Jvm出
$乙 = 归一化 $Bc出
$丙 = 归一化 $Vm出
$甲错 = 归一化 $Jvm错
$乙错 = 归一化 $Bc错
$丙错 = 归一化 $Vm错
if ($甲 -ceq $乙 -and $乙 -ceq $丙 -and $甲错 -ceq $乙错 -and $乙错 -ceq $丙错 -and
    $jvm码 -eq $bc码 -and $bc码 -eq $vm码) {
    $字节数 = (Get-Item $字节码路径).Length
    Write-Output ("通过：{0} 多文件 {1} 源三方一致，.cjc {2} 字节，stdout {3} 行，退出码 {4}" -f
        $样例, $全部源.Count, $字节数, @($甲 -split "`n").Count, $vm码)
    exit 0
}

Write-Output ("失败：{0} 多文件三方对拍不一致" -f $样例)
Write-Output ("  退出码 JVM={0} / Java字节码={1} / C VM={2}" -f $jvm码, $bc码, $vm码)
foreach ($项 in @(@("JVM", $甲), @("Java字节码", $乙), @("C VM", $丙))) {
    Write-Output ("  " + $项[0] + " stdout：")
    ($项[1] -split "`n") | Select-Object -First 12 | ForEach-Object { Write-Output ("    " + $_) }
}
foreach ($项 in @(@("JVM", $甲错), @("Java字节码", $乙错), @("C VM", $丙错))) {
    if ($项[1]) {
        Write-Output ("  " + $项[0] + " stderr：")
        ($项[1] -split "`n") | Select-Object -First 8 | ForEach-Object { Write-Output ("    " + $_) }
    }
}
exit 1
