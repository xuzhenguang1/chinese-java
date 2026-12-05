# M27 T03：标准库 10 类映射对拍。
# 参考前端与自举前端分别编译同一份标准库样例为 .cjc；字节必须一致，且常量池必须含 10 类代表内建名。
# 用法: pwsh -File 原生/测试/对拍标准库字节码.ps1
param([string]$根目录 = (Resolve-Path "$PSScriptRoot\..\..").Path)

$ErrorActionPreference = "Stop"
if ($env:OS -eq "Windows_NT") { chcp 65001 | Out-Null }
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

function Hex转字节([string]$Hex文本, [string]$输出路径) {
    $净 = $Hex文本.Trim()
    if ($净.Length % 2 -ne 0) { throw "hex 长度为奇数" }
    $字节 = New-Object byte[] ($净.Length / 2)
    for ($i = 0; $i -lt $字节.Length; $i++) {
        $字节[$i] = [System.Convert]::ToByte($净.Substring($i * 2, 2), 16)
    }
    [System.IO.File]::WriteAllBytes($输出路径, $字节)
    return $字节.Length
}

$自举exe = $null
foreach ($候选 in @(
    (Join-Path $根目录 "构建\自举\自举前端.exe"),
    (Join-Path $根目录 "构建\自举\自举前端")
)) {
    if (Test-Path $候选) { $自举exe = $候选; break }
}
if (-not $自举exe) {
    Write-Output "标准库字节码对拍：失败，未找到自举 exe（应先完成 8.10/8.24 引导）"
    exit 1
}

$临时 = if ($env:OS -eq "Windows_NT") { "C:\temp\m27stdlib" } else { "/tmp/m27stdlib" }
if (Test-Path $临时) { [System.IO.Directory]::Delete($临时, $true) }
New-Item -ItemType Directory -Force $临时 | Out-Null

$源 = Join-Path $临时 "std.java"
$参考 = Join-Path $临时 "ref.cjc"
$自举 = Join-Path $临时 "self.cjc"
$hex = Join-Path $临时 "self.hex"
@'
导入 中文.标准库.*;

类 标准库映射用例 {
    入口 {
        输出.打印行(文本.去空白(" 甲 "));
        输出.打印行(数值.是整数("42"));
        数组清单<整数> 数们 = 数组清单.从(1, 2, 3);
        集合工具.填充(数们, 9);
        输出.打印行(时间.时间戳() > 0);
        输出.打印行(数据.转JSON("甲"));
        输出.打印行(文件.存在(文件路径.取("C:/temp/m27stdlib/std.java")));
        线程池 池 = 并发.单线程池();
        并发.关闭(池);
        输出.打印行(网络.取状态码("http://127.0.0.1"));
        日志记录器 日志器 = 日志.控制台("用例");
        日志.信息(日志器, "消息");
    }
}
'@ | Set-Content -Path $源 -Encoding UTF8

# 路径统一正斜杠，保证两侧常量池中的源路径字面量一致。
$根正 = $根目录.Replace("\", "/")
$源正 = $源.Replace("\", "/")

& (Join-Path $根目录 "cjc.ps1") 原生 编译字节码 $源正 $参考 -参考前端 -无缓存 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0 -or -not (Test-Path $参考)) {
    Write-Output "标准库字节码对拍：参考前端编译失败（exit $LASTEXITCODE）"
    exit 1
}
& $自举exe 编译字节码 $根正 $源正 $hex 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0 -or -not (Test-Path $hex)) {
    Write-Output "标准库字节码对拍：自举前端编译失败（exit $LASTEXITCODE）"
    exit 1
}
$字节 = [System.IO.File]::ReadAllBytes($hex)
$净 = [System.Text.Encoding]::UTF8.GetString($字节).Trim()
$长度 = Hex转字节 $净 $自举

$哈参考 = (Get-FileHash $参考 -Algorithm SHA256).Hash
$哈自举 = (Get-FileHash $自举 -Algorithm SHA256).Hash
if ($哈参考 -ne $哈自举) {
    Write-Output ("标准库字节码对拍：失败，参考 {0} 自举 {1}" -f $哈参考.Substring(0, 16), $哈自举.Substring(0, 16))
    exit 1
}

# 10 类代表内建名：缺任何一个都说明语义分析器映射回退到普通类名。
$字节文本 = [System.Text.Encoding]::UTF8.GetString([System.IO.File]::ReadAllBytes($自举))
$必需内建 = @(
    "输出打印行", "文本去空白", "数值是整数", "集合填充", "时间戳",
    "数据转JSON", "文件存在", "并发单线程池", "并发关闭", "网络取状态码", "日志控制台", "日志信息"
)
$缺 = @($必需内建 | Where-Object { -not $字节文本.Contains($_) })
if ($缺.Count -gt 0) {
    Write-Output ("标准库字节码对拍：失败，缺内建映射 " + ($缺 -join "、"))
    exit 1
}

Write-Output ("标准库字节码对拍：通过（10 类映射一致，{0} 字节，SHA256={1}）" -f $长度, $哈参考.Substring(0, 16))
exit 0
