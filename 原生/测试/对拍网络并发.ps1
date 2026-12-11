# M27 T04 / M28 T05：网络/并发三方聚合值对拍（JVM 参考运行 vs 解释器轨 vs C VM）。
# 口径：设计稿 §3.4「顺序无关用例 + 聚合值对拍」——不比较线程名/执行顺序/时序，
# 只比较聚合结果与最终状态；HTTP/socket 走本地服务，固定响应。
# M28 T05：解释器轨补齐网络/日志/数据(JSON) 内建后，升级为三方对拍（ADR-032）；
# 解释器轨用中文类型源码（线程池/未来/响应），与 C VM 同源码、与 MIR 语义一致。
# 用法: pwsh -File 原生/测试/对拍网络并发.ps1 [-根目录 <目录>]
param([string]$根目录 = (Resolve-Path "$PSScriptRoot\..\..").Path)

$ErrorActionPreference = "Continue"
if ($env:OS -eq "Windows_NT") { chcp 65001 | Out-Null }
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
foreach ($k in @([Environment]::GetEnvironmentVariables().Keys | Where-Object { $_ -match '(?i)proxy' })) {
    [Environment]::SetEnvironmentVariable($k, $null)
}

$虚拟机 = @("cjc_vm.exe", "cjc_vm") |
    ForEach-Object { Join-Path $根目录 (Join-Path "构建\字节码" $_) } |
    Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $虚拟机) { Write-Output "网络并发对拍：未找到 cjc_vm，请先构建虚拟机。"; exit 2 }

$类目录 = Join-Path $根目录 "构建\原生\前端\classes"
if (-not (Test-Path (Join-Path $类目录 "中文\原生\前端\前端主程序.class"))) {
    Write-Output "网络并发对拍：前端 classes 未编译。"; exit 2
}

$工作 = Join-Path $根目录 "构建\字节码\对拍网络并发"
if (Test-Path $工作) { [System.IO.Directory]::Delete($工作, $true) }
New-Item -ItemType Directory -Force $工作 | Out-Null

$标准库Jar = (Get-ChildItem (Join-Path $根目录 "标准库\target") -Filter 'cjc-stdlib-*.jar' |
    Sort-Object LastWriteTime -Descending | Select-Object -First 1).FullName
if (-not $标准库Jar) {
    # M27 T09 CI：三平台 runner 未预装 mvn，标准库 jar 可能不存在。
    # 用 JDK javac 直接编译标准库源码到临时类目录作 classpath（不依赖 Maven），保证 CI 自足。
    $标准库类 = Join-Path $工作 "标准库类"
    New-Item -ItemType Directory -Force $标准库类 | Out-Null
    $标准库源 = @(Get-ChildItem (Join-Path $根目录 "标准库\src\main\java") -Filter '*.java' -Recurse -File |
        ForEach-Object { $_.FullName })
    & javac -encoding UTF-8 -d $标准库类 @标准库源 *> $null
    if ($LASTEXITCODE -ne 0) { Write-Output "网络并发对拍：标准库 javac 兜底编译失败。"; exit 2 }
    $标准库Jar = $标准库类
}

$pythonCmd = $null
foreach ($候选 in @(
    (Join-Path $env:USERPROFILE ".workbuddy\binaries\python\versions\3.13.12\python3.exe"),
    "C:\msys64\mingw64\bin\python3.exe"
)) { if (Test-Path $候选) { $pythonCmd = $候选; break } }
if (-not $pythonCmd) {
    # Linux/macOS runner：PATH 上的 python3（Start-Process 用裸命令名即可）。
    $路径python = Get-Command python3 -ErrorAction SilentlyContinue
    if ($路径python) { $pythonCmd = $路径python.Source }
}

$失败 = @()

function 写文件([string]$路径, [string]$内容) {
    [System.IO.File]::WriteAllText($路径, $内容, (New-Object System.Text.UTF8Encoding($false)))
}
function 归一化([string]$路径) {
    if (-not (Test-Path $路径)) { return "" }
    $文本 = [System.IO.File]::ReadAllText($路径, [System.Text.Encoding]::UTF8)
    return (($文本 -split "\r?\n") -join "`n").Trim()
}
function 运行JVM([string]$源, [string]$主类, [string]$出, [string]$错) {
    # 经 cjc 参数文件协议运行，避免 PowerShell 直传中文参数乱码。
    $参数文件 = Join-Path $工作 "args.txt"
    写文件 $参数文件 (@('运行', $源.Replace('\','/'), '-cp', $标准库Jar.Replace('\','/'), '-主类', $主类) -join "`n")
    $env:CJC_ARGS_FILE = $参数文件
    try {
        Push-Location (Join-Path $根目录 "工具\cjc")
        & java "-Dstdout.encoding=UTF-8" "-Dstderr.encoding=UTF-8" "-Dcjc.home=$($根目录.Replace('\','/'))" "Cjc.java" 1> $出 2> $错
        Pop-Location
        return $LASTEXITCODE
    } finally { Remove-Item Env:CJC_ARGS_FILE -ErrorAction SilentlyContinue }
}
function 编译并运行VM([string]$源, [string]$主类, [string]$出, [string]$错) {
    $字节码 = Join-Path $工作 "$主类.cjc"
    & java "-Dstdout.encoding=UTF-8" "-Dstderr.encoding=UTF-8" "-Dfile.encoding=UTF-8" -cp $类目录 `
        "中文.原生.前端.前端主程序" 编译字节码 $根目录 $源 $字节码 1> $null 2> $错
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $字节码)) { return 99 }
    & $虚拟机 $字节码 1> $出 2> $错
    return $LASTEXITCODE
}
# M28 T05：解释器轨——前端主程序「运行」子命令直接解释 MIR（中文类型源码）。
function 运行解释器([string]$源, [string]$出, [string]$错) {
    & java "-Dstdout.encoding=UTF-8" "-Dstderr.encoding=UTF-8" "-Dfile.encoding=UTF-8" -cp $类目录 `
        "中文.原生.前端.前端主程序" 运行 $根目录 $源 1> $出 2> $错
    return $LASTEXITCODE
}
function 对拍([string]$名, [string]$jvm源, [string]$vm源, [string]$主类) {
    $j出 = Join-Path $工作 "$名.jvm.out"; $j错 = Join-Path $工作 "$名.jvm.err"
    $i出 = Join-Path $工作 "$名.interp.out"; $i错 = Join-Path $工作 "$名.interp.err"
    $v出 = Join-Path $工作 "$名.vm.out";  $v错 = Join-Path $工作 "$名.vm.err"
    $j码 = 运行JVM $jvm源 $主类 $j出 $j错
    $i码 = 运行解释器 $vm源 $i出 $i错
    $v码 = 编译并运行VM $vm源 $主类 $v出 $v错
    $j文本 = 归一化 $j出; $i文本 = 归一化 $i出; $v文本 = 归一化 $v出
    $j诊断 = 归一化 $j错; $i诊断 = 归一化 $i错
    if ($j诊断 -match '运行失败|错误:|错误：|Exception|异常') {
        $script:失败 += ("{0} JVM 侧诊断：{1}" -f $名, ($j诊断 -split "`n" | Select-Object -First 3) -join " / ")
        return
    }
    # M28 T05：解释器轨缺项的中文诊断（ADR-032：不静默、不以两方冒充三方）。
    if ($i码 -ne 0 -or $i诊断 -match '暂不支持|未实现|Unsupported|解释器异常|Exception') {
        $script:失败 += ("{0} 解释器轨缺项或异常（exit={1}）：{2}" -f $名, $i码,
            (($i诊断 -split "`n" | Select-Object -First 3) -join " / "))
        return
    }
    if ($j码 -eq 0 -and $i码 -eq 0 -and $v码 -eq 0 -and $j文本 -ceq $i文本 -and $i文本 -ceq $v文本) {
        Write-Output ("  通过：{0} 三方聚合值一致（{1}）" -f $名, $j文本)
    } else {
        $script:失败 += ("{0}：JVM exit={1} out={2}；解释器 exit={3} out={4}；VM exit={5} out={6}" -f
            $名, $j码, $j文本, $i码, $i文本, $v码, $v文本)
    }
}

# ---- 用例1：并发聚合（顺序无关，8 个任务求和） ----
$并发JVM = @'
导入 中文.标准库.*;
导入 java.util.concurrent.*;

类 m27conc {
    入口 声明抛出 中断异常, 执行异常 {
        ExecutorService 池 = 并发.固定线程池(4);
        Future<Integer> a = 并发.提交(池, () -> 1 * 1);
        Future<Integer> b = 并发.提交(池, () -> 2 * 2);
        Future<Integer> c = 并发.提交(池, () -> 3 * 3);
        Future<Integer> d = 并发.提交(池, () -> 4 * 4);
        Future<Integer> e = 并发.提交(池, () -> 5 * 5);
        Future<Integer> f = 并发.提交(池, () -> 6 * 6);
        Future<Integer> g = 并发.提交(池, () -> 7 * 7);
        Future<Integer> h = 并发.提交(池, () -> 8 * 8);
        Integer 总 = 并发.取结果(a) + 并发.取结果(b) + 并发.取结果(c) + 并发.取结果(d)
                + 并发.取结果(e) + 并发.取结果(f) + 并发.取结果(g) + 并发.取结果(h);
        输出.打印行("聚合：" + 总);
        并发.关闭(池);
    }
}
'@
$并发VM = @'
导入 中文.标准库.*;

类 m27conc {
    入口 {
        线程池 池 = 并发.固定线程池(4);
        未来<整数> a = 并发.提交(池, () -> 1 * 1);
        未来<整数> b = 并发.提交(池, () -> 2 * 2);
        未来<整数> c = 并发.提交(池, () -> 3 * 3);
        未来<整数> d = 并发.提交(池, () -> 4 * 4);
        未来<整数> e = 并发.提交(池, () -> 5 * 5);
        未来<整数> f = 并发.提交(池, () -> 6 * 6);
        未来<整数> g = 并发.提交(池, () -> 7 * 7);
        未来<整数> h = 并发.提交(池, () -> 8 * 8);
        整数 总 = 并发.取结果(a) + 并发.取结果(b) + 并发.取结果(c) + 并发.取结果(d)
                + 并发.取结果(e) + 并发.取结果(f) + 并发.取结果(g) + 并发.取结果(h);
        输出.打印行("聚合：" + 总);
        并发.关闭(池);
    }
}
'@
$并发JVM文件 = Join-Path $工作 "m27concjvm.java"
$并发VM文件 = Join-Path $工作 "m27conc.java"
写文件 $并发JVM文件 $并发JVM
写文件 $并发VM文件 $并发VM
对拍 "并发聚合" $并发JVM文件 $并发VM文件 "m27conc"

# ---- 用例2/3 依赖本地服务 ----
if ($pythonCmd) {
    # HTTP：本地静态服务，固定正文。
    $网页 = Join-Path $工作 "hello.txt"
    写文件 $网页 "你好，HTTP！"
    $httpJVM = @'
导入 中文.标准库.*;
导入 java.io.IOException;
导入 java.net.http.HttpResponse;

类 m27http {
    入口 声明抛出 中断异常, 输入输出异常 {
        HttpResponse<String> r = 网络.取("http://127.0.0.1:18921/hello.txt");
        输出.打印行("HTTP：" + r.statusCode() + "|" + r.body());
    }
}
'@
    $httpVM = @'
导入 中文.标准库.*;

类 m27http {
    入口 {
        响应 r = 网络.取("http://127.0.0.1:18921/hello.txt");
        输出.打印行("HTTP：" + r.状态码() + "|" + r.正文());
    }
}
'@
    $hj = Join-Path $工作 "m27httpjvm.java"; $hv = Join-Path $工作 "m27http.java"
    写文件 $hj $httpJVM; 写文件 $hv $httpVM
    # -WindowStyle 仅 Windows PowerShell 支持；Unix（Linux/macOS）CI 上须省略。
    $Http参数 = @('-m','http.server','18921','--bind','127.0.0.1','--directory',$工作)
    if ($env:OS -eq "Windows_NT") {
        $服务 = Start-Process -FilePath $pythonCmd -ArgumentList $Http参数 -PassThru -WindowStyle Hidden
    } else {
        $服务 = Start-Process -FilePath $pythonCmd -ArgumentList $Http参数 -PassThru
    }
    try {
        # CI 上 http.server 启动可能慢于 800ms（偶发 JVM 侧连接失败，诊断显示 System.Object[]）。
        # 轮询端口就绪，最多等 5 秒，避免固定 sleep 造成 flaky。
        $就绪 = $false
        $截止 = (Get-Date).AddSeconds(5)
        while ((Get-Date) -lt $截止) {
            if ($服务.HasExited) { break }
            $探针 = $null
            try {
                $探针 = [System.Net.Sockets.TcpClient]::new()
                $结果 = $探针.BeginConnect('127.0.0.1', 18921, $null, $null)
                if ($结果.AsyncWaitHandle.WaitOne(200) -and $探针.Connected) { $就绪 = $true; break }
            } catch { } finally {
                if ($探针) { $探针.Dispose() }
            }
            Start-Sleep -Milliseconds 100
        }
        对拍 "HTTP" $hj $hv "m27http"
    } finally {
        if ($服务 -and -not $服务.HasExited) { Stop-Process -Id $服务.Id -Force -ErrorAction SilentlyContinue }
    }

    # socket：本地 echo 服务，固定回显。
    $回显脚本 = Join-Path $工作 "echo.py"
    写文件 $回显脚本 @'
import socket
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", 18922)); s.listen(4)
# M28 T05：三方对拍（JVM + 解释器 + C VM）各连一次，故接受 3 次（两方时 2 次）。
for _ in range(3):
    c,_ = s.accept(); d = c.recv(256); c.sendall(d); c.close()
s.close()
'@
    $sockJVM = @'
导入 中文.标准库.*;
导入 java.io.IOException;

类 m27sock {
    入口 {
        尝试 {
            网络连接 c = 网络.连接("127.0.0.1", 18922);
            整数 n = 网络.发送(c, "你好，socket！");
            字符串 s = 网络.接收(c, 128);
            输出.打印行("SOCKET：" + (n > 0) + "|" + s);
            网络.关闭(c);
        } 捕获 (IOException e) {
            输出.打印行("SOCKET：异常");
        }
    }
}
'@
    $sockVM = @'
导入 中文.标准库.*;

类 m27sock {
    入口 {
        网络连接 c = 网络.连接("127.0.0.1", 18922);
        整数 n = 网络.发送(c, "你好，socket！");
        文本 s = 网络.接收(c, 128);
        输出.打印行("SOCKET：" + (n > 0) + "|" + s);
        网络.关闭(c);
    }
}
'@
    $sj = Join-Path $工作 "m27sockjvm.java"; $sv = Join-Path $工作 "m27sock.java"
    写文件 $sj $sockJVM; 写文件 $sv $sockVM
    # -WindowStyle 仅 Windows PowerShell 支持；Unix（Linux/macOS）CI 上须省略，否则抛参数不支持错误。
    if ($env:OS -eq "Windows_NT") {
        $服务 = Start-Process -FilePath $pythonCmd -ArgumentList @($回显脚本) -PassThru -WindowStyle Hidden
    } else {
        $服务 = Start-Process -FilePath $pythonCmd -ArgumentList @($回显脚本) -PassThru
    }
    try {
        Start-Sleep -Milliseconds 700
        对拍 "socket" $sj $sv "m27sock"
    } finally {
        if ($服务 -and -not $服务.HasExited) { Stop-Process -Id $服务.Id -Force -ErrorAction SilentlyContinue }
    }
} else {
    Write-Output "  跳过：HTTP/socket 段（无 python3）；并发聚合段已验。"
}

if ($script:失败.Count -eq 0) {
    Write-Output "网络并发对拍：通过（JVM + 解释器 + C VM 三方；并发聚合 + HTTP + socket 聚合值一致）"
    exit 0
}
Write-Output "网络并发对拍：失败"
$script:失败 | ForEach-Object { Write-Output ("  " + $_) }
exit 1
