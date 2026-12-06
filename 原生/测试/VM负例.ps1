# M27 T07：VM 负例集——畸形 .cjc / 空指针 / 越界 / 未知内建必须给中文诊断，不得崩溃（无段错误/超时）。
# 口径：退出码 1（脚本异常）或 2（字节码加载错误）均可，关键是 stderr 含中文诊断且不含段错误/访问冲突。
# 用法: pwsh -File 原生/测试/VM负例.ps1 [-根目录 <目录>]
param([string]$根目录 = (Resolve-Path "$PSScriptRoot\..\..").Path)

$ErrorActionPreference = "Continue"
if ($env:OS -eq "Windows_NT") { chcp 65001 | Out-Null }
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$虚拟机 = @("cjc_vm.exe", "cjc_vm") |
    ForEach-Object { Join-Path $根目录 (Join-Path "构建\字节码" $_) } |
    Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $虚拟机) { Write-Output "VM 负例：未找到 cjc_vm，请先构建虚拟机。"; exit 2 }
$类目录 = Join-Path $根目录 "构建\原生\前端\classes"
if (-not (Test-Path (Join-Path $类目录 "中文\原生\前端\前端主程序.class"))) {
    Write-Output "VM 负例：前端 classes 未编译。"; exit 2
}

$工作 = Join-Path $根目录 "构建\字节码\VM负例"
if (Test-Path $工作) { [System.IO.Directory]::Delete($工作, $true) }
New-Item -ItemType Directory -Force $工作 | Out-Null

$失败 = @()

function 写文件([string]$路径, [byte[]]$字节) {
    [System.IO.File]::WriteAllBytes($路径, $字节)
}
function 写文本([string]$路径, [string]$文本) {
    [System.IO.File]::WriteAllText($路径, $文本, (New-Object System.Text.UTF8Encoding($false)))
}
function 编译字节码([string]$源, [string]$字节码) {
    & java "-Dstdout.encoding=UTF-8" "-Dstderr.encoding=UTF-8" "-Dfile.encoding=UTF-8" -cp $类目录 `
        "中文.原生.前端.前端主程序" 编译字节码 $根目录 $源 $字节码 1> $null 2> $null
    return $LASTEXITCODE
}
# 运行一个负例：断言退出码非 0、stderr 含中文诊断、且不含崩溃关键词。
function 断言负例([string]$名, [string]$字节码, [string[]]$诊断词) {
    $错 = Join-Path $工作 "$名.err"
    $出 = Join-Path $工作 "$名.out"
    & $虚拟机 $字节码 1> $出 2> $错
    $码 = $LASTEXITCODE
    $诊断 = if (Test-Path $错) { [System.IO.File]::ReadAllText($错, [System.Text.Encoding]::UTF8) } else { "" }
    $命中 = @($诊断词 | Where-Object { $诊断 -match [regex]::Escape($_) })
    $崩溃 = $诊断 -match '段错误|Segmentation|访问冲突|Access violation|stack overflow|Assertion failed'
    if ($码 -ne 0 -and $命中.Count -gt 0 -and -not $崩溃) {
        Write-Output ("  通过：{0} 中文诊断（exit {1}，命中 {2}）" -f $名, $码, ($命中 -join "/"))
    } else {
        $失败 += ("{0}：exit={1} 诊断命中={2} 崩溃={3} stderr={4}" -f
            $名, $码, $命中.Count, $崩溃, (($诊断 -split "`n" | Select-Object -First 2) -join " / "))
    }
}

# ---- 1) 畸形字节码三类 ----
$魔数错 = Join-Path $工作 "bad_magic.cjc"
# 纯垃圾文本（21 字节 > 头部），魔数校验应先命中「魔数不符」。
写文本 $魔数错 "not-a-valid-bytecode-file"
断言负例 "畸形魔数" $魔数错 @("魔数不符", "有效的 .cjc")

$过短 = Join-Path $工作 "too_short.cjc"
写文件 $过短 ([byte[]](0x43,0x4A,0x43,0x31))
断言负例 "文件过短" $过短 @("文件过短")

$截断 = Join-Path $工作 "truncated.cjc"
写文本 $截断 "CJC1"
断言负例 "截断字节码" $截断 @("文件过短")

# ---- 2) 空指针 ----
$空指针源 = Join-Path $工作 "null.java"
写文本 $空指针源 @'
类 Null负例 {
    入口 {
        字符串 s = 空;
        整数 n = s.长度();
    }
}
'@
$空指针字节码 = Join-Path $工作 "null.cjc"
if ((编译字节码 $空指针源 $空指针字节码) -eq 0) {
    断言负例 "空指针" $空指针字节码 @("空指针异常", "未捕获异常")
} else { $失败 += "空指针负例源码编译失败" }

# ---- 3) 越界 ----
$越界源 = Join-Path $工作 "oob.java"
写文本 $越界源 @'
类 Oob负例 {
    入口 {
        数组清单<整数> a = 数组清单.从(1, 2);
        整数 n = a.取出(9);
    }
}
'@
$越界字节码 = Join-Path $工作 "oob.cjc"
if ((编译字节码 $越界源 $越界字节码) -eq 0) {
    断言负例 "集合越界" $越界字节码 @("运行时异常", "未捕获异常")
} else { $失败 += "越界负例源码编译失败" }

# ---- 4) 未知内建：等长替换常量池中的内建名，断言 VM 不崩溃 ----
# 取空指针用例的字节码，把其中的 "输出打印行" 替换成等长的伪内建名（UTF-8 字节数相同）。
$未知源 = Join-Path $工作 "unknown.java"
写文本 $未知源 @'
类 Unknown负例 {
    入口 {
        输出.打印行("甲");
    }
}
'@
$未知字节码 = Join-Path $工作 "unknown.cjc"
if ((编译字节码 $未知源 $未知字节码) -eq 0) {
    $字节 = [System.IO.File]::ReadAllBytes($未知字节码)
    $文本 = [System.Text.Encoding]::UTF8.GetString($字节)
    # "输出打印行" 5 个中文字符 = 15 字节；"伪内建甲乙" 同为 5 字 15 字节（等长替换不破坏长度前缀）。
    $替换 = $文本.Replace("输出打印行", "伪内建甲乙")
    if ($替换 -ne $文本) {
        $新字节 = [System.Text.Encoding]::UTF8.GetBytes($替换)
        if ($新字节.Length -eq $字节.Length) {
            写文件 $未知字节码 $新字节
            断言负例 "未知内建" $未知字节码 @("尚未实现内建", "运行错误")
        } else {
            Write-Output "  跳过：未知内建等长替换长度不等（$($字节.Length) vs $($新字节.Length)）"
        }
    } else {
        Write-Output "  跳过：未知内建替换未命中常量池"
    }
}

if ($失败.Count -eq 0) {
    Write-Output "VM 负例：通过（畸形/空指针/越界/未知内建均中文诊断不崩溃）"
    exit 0
}
Write-Output "VM 负例：失败"
$失败 | ForEach-Object { Write-Output ("  " + $_) }
exit 1
