/*
 * M24 阶段2：.cjc 字节码 VM（C 版解释器）
 *
 * 语义基准：原生/中间表示/src/中文/原生/中间/解释器.java 的 执行()/求值()。
 * 值模型复用运行时 cjk_value/cjk_string；用户对象与数组为 VM 自建结构。
 * 平台层复用 cjk_platform.h/.c；不依赖 C++ ABI / libunwind。
 */
#ifndef CJC_VM_H
#define CJC_VM_H

#include <stdint.h>
#include <stdio.h>
#include "cjkrt.h"

/* ---------- VM 值与对象 ---------- */

/* M24 阶段3：kind 编码与运行时 cjk_value 对齐，使 vm_value 可安全传给 cjk_* API。
 * 基本类型 0..7 完全同码；引用类型 VM 内部用 9+ 独立编码以区分 ARRAY/OBJ/LIST 等，
 * 传给 cjk_* API 时由 vm_转cjk 归一化为 CJK_V_REF=8。 */
enum {
    VM_V_NULL = 0,
    VM_V_I32 = 1, VM_V_I64 = 2, VM_V_F32 = 3, VM_V_F64 = 4,
    VM_V_BOOL = 5, VM_V_CHAR = 6, VM_V_STR = 7,
    VM_V_REF = 8,              /* 通用引用：cjk_* API 返回的未知容器/对象 */
    VM_V_ARRAY = 9, VM_V_OBJ = 10, VM_V_LIST = 11, VM_V_SET = 12,
    VM_V_MAP = 13, VM_V_BUILDER = 14, VM_V_PATH = 15, VM_V_OPT = 16, VM_V_STREAM = 17,
    VM_V_SOCKET = 18,               /* M27：网络.连接 返回的 socket 句柄 */
    VM_V_POOL = 19, VM_V_FUTURE = 20 /* M27：真并行线程池 / 未来对象 */
};

typedef struct vm_value {
    int32_t kind;
    union {
        int64_t i;
        double d;
        void *p;
    } u;
} vm_value;

/* vm_value → cjk_value：VM 扩展引用（>=VM_V_ARRAY）归一化成 CJK_V_REF。 */
static inline cjk_value vm_转cjk(vm_value v) {
    cjk_value r;
    r.kind = (v.kind >= VM_V_ARRAY) ? CJK_V_REF : v.kind;
    r.u.i = v.u.i;                 /* 两 union 布局一致：i64 位宽覆盖 d/p */
    return r;
}
/* cjk_value → vm_value：kind=8 保留为 VM_V_REF，调用方按语义重标记具体容器种类。 */
static inline vm_value vm_从cjk(cjk_value v) {
    vm_value r; r.kind = v.kind; r.u.i = v.u.i; return r;
}

typedef struct vm_class vm_class;
typedef struct vm_method vm_method;

typedef struct vm_field {
    char *名;
    vm_value 值;
    struct vm_field *下一;
} vm_field;

/* M28 T06：VM 对象显式 tag——用于把 cjk_* 返回的 VM_V_REF 重标记为 VM_V_OBJ。
 * tag 独立于 GC header（cjk_gc_header）、不参与标记，仅做类型还原的 O(1) 判据。
 * 魔数取 "CJOB"（CJK Object），小写概率极低，避免与未打 tag 的容器内存误判。 */
#define VM_OBJ_TAG 0x434A4F42u

typedef struct vm_object {
    uint32_t 标签;              /* M28：新对象() 置 VM_OBJ_TAG；0 表示无 tag（走类表兜底） */
    vm_class *类;
    vm_field *字段;
} vm_object;

typedef struct vm_array {
    int 长度;
    int 元素类型;      /* 类型 kind，见 VM_TYPE_* */
    vm_value *值;
} vm_array;

/* ---------- 类型（与 spec.md 类型编码对应） ---------- */

enum {
    VM_TYPE_基本 = 1, VM_TYPE_数组 = 2, VM_TYPE_类 = 3, VM_TYPE_空 = 4, VM_TYPE_错误 = 5
};
enum {
    VM_B_整数 = 0, VM_B_长整数, VM_B_短整数, VM_B_字节, VM_B_浮点, VM_B_双浮点,
    VM_B_字符, VM_B_布尔, VM_B_无, VM_B_文本, VM_B_空
};

typedef struct vm_type {
    int 种类;
    int 基本值;
    char *类名;
    struct vm_type *元素;
} vm_type;

/* ---------- 节点（解码 .cjc 后的内存树） ---------- */

typedef struct vm_node vm_node;

/* opcode 与 文档/原生/M24-字节码VM/spec.md 一致 */
enum {
    VMN_空 = 0,
    VMN_块 = 1, VMN_局部变量 = 2, VMN_表达式语句 = 3, VMN_返回 = 4, VMN_若 = 5,
    VMN_对于 = 6, VMN_当 = 7, VMN_做当 = 8, VMN_跳出 = 9, VMN_继续 = 10,
    VMN_尝试 = 11, VMN_抛出 = 12,
    VMN_常量 = 20, VMN_变量读 = 21, VMN_字段读 = 22, VMN_数组读 = 23,
    VMN_数组长度 = 24, VMN_二元 = 25, VMN_一元 = 26, VMN_三目 = 27,
    VMN_强制转换 = 28, VMN_赋值 = 29, VMN_调用 = 30, VMN_新建对象 = 31,
    VMN_新建数组 = 32, VMN_实例判断 = 33, VMN_静态字段读 = 34,
    VMN_枚举常量读 = 35, VMN_枚举全部值 = 36, VMN_枚举按名取值 = 37,
    VMN_顺序表达式 = 38
};
enum { VMD_内建 = 0, VMD_静态 = 1, VMD_实例 = 2, VMD_构造器 = 3, VMD_父方法 = 4 };

struct vm_node {
    int op;
    int 行;
    vm_type *类型;
    /* 字符串槽：不同 opcode 复用；见 spec.md 字段顺序 */
    char *甲; char *乙; char *丙;
    int 数值;              /* 分派编号等 */
    /* 子节点（按 spec.md 字段顺序） */
    vm_node *子1; vm_node *子2; vm_node *子3; vm_node *子4;
    vm_node **子列表; int 子数;
    /* 类型辅助（新建数组的元素类型） */
    vm_type *元素类型;
};

/* ---------- 方法 / 类 / 程序 ---------- */

typedef struct vm_param { char *名; vm_type *类型; } vm_param;

struct vm_method {
    char *名;
    int 静态;
    vm_type *返回类型;
    vm_param *参数;
    int 参数数;
    vm_node *体;
    vm_class *所属;
};

typedef struct vm_静态字段 { char *键; vm_value 值; struct vm_静态字段 *下一; } vm_静态字段;

struct vm_class {
    char *名;
    char *父类名;
    vm_class *父类;
    int 抽象; int 枚举;
    char **字段表; vm_type **字段类型; int 字段数;  /* 字段类型用于 Java 默认值初始化 */
    vm_method **构造器; int 构造器数;
    vm_method **方法; int 方法数;
    vm_class **接口; int 接口数;
    /* M24 阶段3 对象模型：静态字段初值与枚举常量定义（按声明顺序保留，供启动时初始化） */
    char **静态字段名; vm_node **静态初值; int 静态定义数;
    char **枚举常量名; vm_node ***枚举实参; int *枚举实参数; int 枚举常量数;
    vm_value 枚举全部;     /* VM_V_ARRAY，枚举全部值；启动时构造 */
};

typedef struct {
    vm_class **类; int 类数;
    char *源路径;
    vm_静态字段 *静态;
    vm_value *枚举全部;    /* 按类名线性表 */
    int 枚举数;
} vm_program;

/* ---------- 执行状态 ---------- */

typedef struct vm_绑定 { char *名; vm_value 值; struct vm_绑定 *下一; } vm_绑定;
typedef struct vm_作用域 { vm_绑定 *绑定; struct vm_作用域 *下一; } vm_作用域;

typedef struct vm_帧 {
    vm_method *方法;
    vm_value 这;
    vm_作用域 *作用域;
    int 行;
    struct vm_帧 *下一;
} vm_帧;

typedef struct {
    vm_program *程序;
    vm_帧 *帧栈顶;
    vm_value *求值栈;      /* 指向调用方 C 栈数组，GC 通过 C 栈扫描覆盖 */
    int 求值栈顶;
    int 求值栈容量;
    int 当前行;
    FILE *输出;
    /* 控制流信号 */
    int 信号;              /* 0=无, 1=返回, 2=跳出, 3=继续, 4=抛出 */
    vm_value 信号值;
    /* 异常对象（vm_object*，类名以「异常」结尾） */
    vm_object *异常对象;
} vm_machine;

/* ---------- 加载器 ---------- */

vm_program *vm_加载文件(const char *路径);
void vm_释放程序(vm_program *程序);

/* ---------- 执行 ---------- */

int vm_运行(vm_program *程序, FILE *输出);

/* 显式设置「程序参数」内建返回值；不传则为空数组（保持 35 课对拍口径）。 */
void vm_设置程序参数(int argc, char **argv);
vm_value vm_求值(vm_machine *机, vm_node *节点);

/* ---------- 工具 ---------- */

vm_value vm_null(void);
vm_value vm_i32(int32_t 值);
vm_value vm_i64(int64_t 值);
vm_value vm_f64(double 值);
vm_value vm_bool(int 值);
vm_value vm_char(uint16_t 值);
vm_value vm_str(cjk_string *值);
vm_value vm_ref(int 种类, void *值);
char *vm_到文本(vm_machine *机, vm_value 值);   /* 返回 UTF-8 堆串，对齐 Java 值转文本 */
int32_t vm_到整数(vm_machine *机, vm_value 值);
double vm_到双浮点(vm_machine *机, vm_value 值);
int vm_真值(vm_machine *机, vm_value 值);
vm_value vm_转换(vm_machine *机, vm_type *目标, vm_value 值);

#endif
