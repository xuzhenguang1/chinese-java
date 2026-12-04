import java.lang.reflect.RecordComponent;
import java.nio.file.Path;
import java.util.Map;

import 中文.原生.后端字节码.字节码读取器;
import 中文.原生.中间.中间代码;

/** M25 阶段E：从 .cjc 还原 MIR 后静态统计内建调用点数量（非运行时次数）。 */
public final class 性能计数 {

    public static void main(String[] 参数) throws Exception {
        if (参数.length != 1) {
            System.err.println("用法：性能计数 <.cjc 文件>");
            System.exit(2);
        }
        中间代码.程序 程序 = 字节码读取器.读取(Path.of(参数[0]));
        int[] 计数 = {0};
        遍历(程序, 计数);
        System.out.println(计数[0]);
    }

    private static void 遍历(Object 值, int[] 计数) throws Exception {
        if (值 == null || 值 instanceof String || 值 instanceof Number || 值 instanceof Boolean
                || 值 instanceof Character || 值 instanceof Enum<?>) {
            return;
        }
        if (值 instanceof 中间代码.调用 调用 && 调用.分派() == 中间代码.分派.内建) {
            计数[0]++;
        }
        Class<?> 类 = 值.getClass();
        if (类.isRecord()) {
            for (RecordComponent 分量 : 类.getRecordComponents()) {
                遍历(分量.getAccessor().invoke(值), 计数);
            }
        } else if (值 instanceof Iterable<?> 列表) {
            for (Object 项 : 列表) {
                遍历(项, 计数);
            }
        } else if (值 instanceof Map<?, ?> 表) {
            for (Map.Entry<?, ?> 项 : 表.entrySet()) {
                遍历(项.getKey(), 计数);
                遍历(项.getValue(), 计数);
            }
        }
    }
}
