package 中文.原生.后端字节码;

/** M24 `.cjc` 格式常量。字段顺序与 opcode 见 文档/原生/M24-字节码VM/spec.md。 */
public final class 字节码格式 {

    private 字节码格式() {}

    public static final byte[] 魔数 = {'C', 'J', 'C', '1'};
    public static final int 版本 = 1;

    // 节点 opcode
    public static final int 空节点 = 0;

    public static final int 块 = 1;
    public static final int 局部变量 = 2;
    public static final int 表达式语句 = 3;
    public static final int 返回 = 4;
    public static final int 若 = 5;
    public static final int 对于 = 6;
    public static final int 当 = 7;
    public static final int 做当 = 8;
    public static final int 跳出 = 9;
    public static final int 继续 = 10;
    public static final int 尝试 = 11;
    public static final int 抛出 = 12;

    public static final int 常量 = 20;
    public static final int 变量读 = 21;
    public static final int 字段读 = 22;
    public static final int 数组读 = 23;
    public static final int 数组长度 = 24;
    public static final int 二元 = 25;
    public static final int 一元 = 26;
    public static final int 三目 = 27;
    public static final int 强制转换 = 28;
    public static final int 赋值 = 29;
    public static final int 调用 = 30;
    public static final int 新建对象 = 31;
    public static final int 新建数组 = 32;
    public static final int 实例判断 = 33;
    public static final int 静态字段读 = 34;
    public static final int 枚举常量读 = 35;
    public static final int 枚举全部值 = 36;
    public static final int 枚举按名取值 = 37;
    public static final int 顺序表达式 = 38;

    public static final int 类型基本 = 1;
    public static final int 类型数组 = 2;
    public static final int 类型类 = 3;
    public static final int 类型空 = 4;
    public static final int 类型错误 = 5;

    public static String 节点名(int 操作码) {
        return switch (操作码) {
            case 空节点 -> "空";
            case 块 -> "块";
            case 局部变量 -> "局部变量";
            case 表达式语句 -> "表达式语句";
            case 返回 -> "返回";
            case 若 -> "若";
            case 对于 -> "对于";
            case 当 -> "当";
            case 做当 -> "做当";
            case 跳出 -> "跳出";
            case 继续 -> "继续";
            case 尝试 -> "尝试";
            case 抛出 -> "抛出";
            case 常量 -> "常量";
            case 变量读 -> "变量读";
            case 字段读 -> "字段读";
            case 数组读 -> "数组读";
            case 数组长度 -> "数组长度";
            case 二元 -> "二元";
            case 一元 -> "一元";
            case 三目 -> "三目";
            case 强制转换 -> "强制转换";
            case 赋值 -> "赋值";
            case 调用 -> "调用";
            case 新建对象 -> "新建对象";
            case 新建数组 -> "新建数组";
            case 实例判断 -> "实例判断";
            case 静态字段读 -> "静态字段读";
            case 枚举常量读 -> "枚举常量读";
            case 枚举全部值 -> "枚举全部值";
            case 枚举按名取值 -> "枚举按名取值";
            case 顺序表达式 -> "顺序表达式";
            default -> "未知(" + 操作码 + ")";
        };
    }
}
