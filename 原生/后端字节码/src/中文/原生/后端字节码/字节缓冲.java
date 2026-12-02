package 中文.原生.后端字节码;

import java.io.ByteArrayOutputStream;
import java.nio.charset.StandardCharsets;

/** little-endian 字节流读写封装，越界与截断均给中文诊断。 */
public final class 字节缓冲 {

    private 字节缓冲() {}

    public static final class 写出 {
        private final ByteArrayOutputStream 流 = new ByteArrayOutputStream();

        public void u8(int 值) {
            流.write(值 & 0xFF);
        }

        public void u32(int 值) {
            流.write(值 & 0xFF);
            流.write((值 >>> 8) & 0xFF);
            流.write((值 >>> 16) & 0xFF);
            流.write((值 >>> 24) & 0xFF);
        }

        public void 原样(byte[] 字节) {
            流.writeBytes(字节);
        }

        public int 偏移() {
            return 流.size();
        }

        public byte[] 取字节() {
            return 流.toByteArray();
        }
    }

    public static final class 读入 {
        private final byte[] 数据;
        private int 位置;

        public 读入(byte[] 数据) {
            this.数据 = 数据;
        }

        public int 偏移() {
            return 位置;
        }

        public int 剩余() {
            return 数据.length - 位置;
        }

        public int u8() {
            需要(1);
            return 数据[位置++] & 0xFF;
        }

        public int u32() {
            需要(4);
            int 值 = (数据[位置] & 0xFF)
                    | ((数据[位置 + 1] & 0xFF) << 8)
                    | ((数据[位置 + 2] & 0xFF) << 16)
                    | ((数据[位置 + 3] & 0xFF) << 24);
            位置 += 4;
            return 值;
        }

        public byte[] 字节(int 长度) {
            if (长度 < 0 || 长度 > 剩余()) {
                throw new 字节码异常("字节码截断：需要 " + 长度 + " 字节，实际剩余 " + 剩余()
                        + "（偏移 " + 位置 + "）。");
            }
            byte[] 结果 = new byte[长度];
            System.arraycopy(数据, 位置, 结果, 0, 长度);
            位置 += 长度;
            return 结果;
        }

        public String 文本(int 长度) {
            return new String(字节(长度), StandardCharsets.UTF_8);
        }

        public void 跳到(int 绝对偏移) {
            if (绝对偏移 < 0 || 绝对偏移 > 数据.length) {
                throw new 字节码异常("字节码偏移越界：" + 绝对偏移 + "，文件长度 " + 数据.length + "。");
            }
            位置 = 绝对偏移;
        }

        private void 需要(int 数) {
            if (剩余() < 数) {
                throw new 字节码异常("字节码截断：还需 " + 数 + " 字节，实际剩余 " + 剩余()
                        + "（偏移 " + 位置 + "）。");
            }
        }
    }
}
