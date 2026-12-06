package 中文.标准库;

import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.time.Duration;

/**
 * 网络：基于 java.net.http.HttpClient 的 HTTP GET 中文别名。
 * 网络请求可能抛出 IOException（连接失败）或 InterruptedException（线程被中断）。
 */
public final class 网络 {

    private static final HttpClient 客户端 = HttpClient.newBuilder()
            .connectTimeout(Duration.ofSeconds(10))
            .followRedirects(HttpClient.Redirect.NORMAL)
            .build();

    private 网络() {
    }

    /** GET 请求，返回响应正文（按 UTF-8 解码）。 */
    public static String 取文本(String 网址) throws IOException, InterruptedException {
        return 取(网址).body();
    }

    /** GET 请求，返回 HTTP 状态码。 */
    public static int 取状态码(String 网址) throws IOException, InterruptedException {
        return 取(网址).statusCode();
    }

    /** GET 请求，返回完整响应（状态码、响应头、正文）。 */
    public static HttpResponse<String> 取(String 网址) throws IOException, InterruptedException {
        HttpRequest 请求 = HttpRequest.newBuilder(URI.create(网址))
                .timeout(Duration.ofSeconds(30))
                .GET()
                .build();
        return 客户端.send(请求, HttpResponse.BodyHandlers.ofString(StandardCharsets.UTF_8));
    }

    /** GET 请求并把正文以 UTF-8 写入目标文件（自动创建上级目录）。 */
    public static void 下载到(String 网址, Path 目标) throws IOException, InterruptedException {
        文件.写文本(目标, 取文本(网址));
    }

    /* ---- M27 档位3：原始 socket API（JVM 侧参考实现） ---- */

    /** TCP 连接，5 秒连接/接收超时。 */
    public static 网络连接 连接(String 主机, int 端口) throws IOException {
        Socket 套 = new Socket();
        套.connect(new InetSocketAddress(主机, 端口), 5000);
        套.setSoTimeout(5000);
        return new 网络连接(套);
    }

    /** 以 UTF-8 发送文本，返回实际写出的字节数。 */
    public static int 发送(网络连接 目标, String 文本) throws IOException {
        byte[] 字节 = 文本.getBytes(StandardCharsets.UTF_8);
        OutputStream 出 = 目标.套.getOutputStream();
        出.write(字节);
        出.flush();
        return 字节.length;
    }

    /** 按 UTF-8 解码，至多读取 上限 字节；对端关闭时返回空串。 */
    public static String 接收(网络连接 目标, int 上限) throws IOException {
        if (上限 <= 0) {
            throw new IllegalArgumentException("接收上限必须大于 0");
        }
        byte[] 缓冲 = new byte[上限];
        InputStream 入 = 目标.套.getInputStream();
        int 读 = 入.read(缓冲);
        if (读 < 0) {
            return "";
        }
        return new String(缓冲, 0, 读, StandardCharsets.UTF_8);
    }

    /** 关闭连接；重复关闭安全。 */
    public static void 关闭(网络连接 目标) throws IOException {
        if (目标 != null) {
            目标.套.close();
        }
    }
}
