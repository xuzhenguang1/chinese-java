package 中文.原生.后端字节码;

/** `.cjc` 生成/读取的中文诊断异常。 */
public final class 字节码异常 extends RuntimeException {
    public 字节码异常(String 消息) {
        super(消息);
    }

    public 字节码异常(String 消息, Throwable 原因) {
        super(消息, 原因);
    }
}
