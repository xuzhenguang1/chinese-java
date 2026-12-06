package 中文.标准库;

import java.net.Socket;

/**
 * 网络连接：M27 档位3 socket API 的句柄载体。
 * 与 响应 / 线程池 / 未来 一样，JVM 侧是普通类，C/LLVM/VM 侧对应运行时描述符。
 */
public final class 网络连接 {
    final Socket 套;

    public 网络连接(Socket 套) {
        this.套 = 套;
    }
}
