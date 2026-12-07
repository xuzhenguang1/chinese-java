/*
 * M24：VM 执行器。语义对齐 Java 解释器 执行()/求值()。
 * 求值栈由 vm_运行 在 C 栈上分配，GC 保守扫描自然覆盖。
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <inttypes.h>
#include <ctype.h>

#include "cjk_platform.h"
#include "cjc_vm.h"

/* M25 阶段C：VM 自建对象/数组/绑定/作用域纳入 GC 堆，使其中的 cjk_* 引用可被追踪；
   临时 C 字符串仍用 calloc/free（见各 free 调用点）。cjk_gc_alloc 已清零内存。 */
static void *vm_分配(size_t 字节) { return cjk_gc_alloc(字节); }

/* ---------- 值构造 ---------- */

vm_value vm_null(void) { vm_value v; v.kind = VM_V_NULL; v.u.i = 0; return v; }
vm_value vm_i32(int32_t 值) { vm_value v; v.kind = VM_V_I32; v.u.i = 值; return v; }
vm_value vm_i64(int64_t 值) { vm_value v; v.kind = VM_V_I64; v.u.i = 值; return v; }
vm_value vm_f64(double 值) { vm_value v; v.kind = VM_V_F64; v.u.d = 值; return v; }
vm_value vm_bool(int 值) { vm_value v; v.kind = VM_V_BOOL; v.u.i = 值 ? 1 : 0; return v; }
vm_value vm_char(uint16_t 值) { vm_value v; v.kind = VM_V_CHAR; v.u.i = 值; return v; }
vm_value vm_str(cjk_string *值) { vm_value v; v.kind = VM_V_STR; v.u.p = 值; return v; }
vm_value vm_ref(int 种类, void *值) { vm_value v; v.kind = 种类; v.u.p = 值; return v; }

/* ---------- 字符串工具：UTF-16 <-> UTF-8 ---------- */

static char *utf16到utf8(const uint16_t *数据, int 长) {
    size_t 容量 = (size_t)(长 * 3 + 1);
    char *结果 = (char *)calloc(容量, 1);
    size_t 位 = 0;
    for (int i = 0; i < 长; i++) {
        uint32_t 码 = 数据[i];
        if (码 >= 0xD800 && 码 <= 0xDBFF && i + 1 < 长) {
            uint32_t 低 = 数据[++i];
            if (低 >= 0xDC00 && 低 <= 0xDFFF) {
                码 = 0x10000 + ((码 - 0xD800) << 10) + (低 - 0xDC00);
            }
        }
        if (码 < 0x80) { 结果[位++] = (char)码; }
        else if (码 < 0x800) {
            结果[位++] = (char)(0xC0 | (码 >> 6));
            结果[位++] = (char)(0x80 | (码 & 0x3F));
        } else if (码 < 0x10000) {
            结果[位++] = (char)(0xE0 | (码 >> 12));
            结果[位++] = (char)(0x80 | ((码 >> 6) & 0x3F));
            结果[位++] = (char)(0x80 | (码 & 0x3F));
        } else {
            结果[位++] = (char)(0xF0 | (码 >> 18));
            结果[位++] = (char)(0x80 | ((码 >> 12) & 0x3F));
            结果[位++] = (char)(0x80 | ((码 >> 6) & 0x3F));
            结果[位++] = (char)(0x80 | (码 & 0x3F));
        }
    }
    结果[位] = 0;
    return 结果;
}

static cjk_string *utf8到字符串(const char *文本) {
    if (!文本) { return cjk_str_from_utf8(""); }
    return cjk_str_from_utf8(文本);
}

/* Java 风格浮点格式化：复用运行时 cjk_str_from_f64（内部 格式化浮点 与 Java 对齐）。
 * 不直接调 static 的 格式化浮点，也不碰 C++ ABI 的异常.cpp。 */
static char *双浮点文本(double 值) {
    cjk_string *串 = cjk_str_from_f64(值);
    return utf16到utf8(串->data, 串->len);
}

/* VM 走解释器自身的信号机制，不依赖 Itanium 异常 shim。
 * cjkrt.c 的除零等路径会调 cjk_throw，这里给纯 C 落点：记录抛出点后直接终止，
 * VM 自身的 try/catch 在 执行语句 里用信号传播，不经过本函数。 */
#include <setjmp.h>
void cjk_throw(cjk_exception *e, int32_t 行) {
    cjk_throw_异常 = e;
    cjk_throw_行 = 行;
    fprintf(stderr, "运行错误：%s（第 %d 行）。\n",
            e && e->message ? "运行时异常" : "异常", 行);
    exit(1);
}

/* 反转义文本：对齐 Java 解释器 反转义文本() */
static char *反转义(const char *原文) {
    size_t 长 = strlen(原文);
    size_t 起 = 0, 止 = 长;
    if (长 >= 2 && (原文[0] == '"' || 原文[0] == '\'')
            && (原文[长 - 1] == '"' || 原文[长 - 1] == '\'')) {
        起 = 1; 止 = 长 - 1;
    }
    char *结果 = (char *)calloc(长 * 4 + 1, 1);
    size_t 位 = 0;
    for (size_t i = 起; i < 止; i++) {
        char 字符 = 原文[i];
        if (字符 != '\\' || i + 1 >= 止) { 结果[位++] = 字符; continue; }
        char 转义 = 原文[++i];
        switch (转义) {
            case 'n': 结果[位++] = '\n'; break;
            case 't': 结果[位++] = '\t'; break;
            case 'r': 结果[位++] = '\r'; break;
            case 'b': 结果[位++] = '\b'; break;
            case 'f': 结果[位++] = '\f'; break;
            case '0': 结果[位++] = '\0'; break;
            case '\\': 结果[位++] = '\\'; break;
            case '\'': 结果[位++] = '\''; break;
            case '"': 结果[位++] = '"'; break;
            case 'u': {
                if (i + 4 < 止) {
                    char 十六[5] = {原文[i+1], 原文[i+2], 原文[i+3], 原文[i+4], 0};
                    unsigned long 码 = strtoul(十六, NULL, 16);
                    /* 简化：仅 BMP，按 UTF-8 写入 */
                    if (码 < 0x80) 结果[位++] = (char)码;
                    else if (码 < 0x800) {
                        结果[位++] = (char)(0xC0 | (码 >> 6));
                        结果[位++] = (char)(0x80 | (码 & 0x3F));
                    } else {
                        结果[位++] = (char)(0xE0 | (码 >> 12));
                        结果[位++] = (char)(0x80 | ((码 >> 6) & 0x3F));
                        结果[位++] = (char)(0x80 | (码 & 0x3F));
                    }
                    i += 4;
                } else { 结果[位++] = '\\'; 结果[位++] = 'u'; }
                break;
            }
            default: 结果[位++] = 转义; break;
        }
    }
    结果[位] = 0;
    return 结果;
}

static int64_t 解析整数文本(const char *原文) {
    char *副本 = strdup(原文);
    /* 去下划线 */
    size_t 写 = 0;
    for (size_t 读 = 0; 副本[读]; 读++) if (副本[读] != '_') 副本[写++] = 副本[读];
    副本[写] = 0;
    int 基数 = 10;
    char *数 = 副本;
    if (副本[0] == '0' && 副本[1] && (副本[1] == 'x' || 副本[1] == 'X')) { 基数 = 16; 数 += 2; }
    else if (副本[0] == '0' && 副本[1] && (副本[1] == 'b' || 副本[1] == 'B')) { 基数 = 2; 数 += 2; }
    else if (副本[0] == '0' && 副本[1]) { 基数 = 8; 数 += 1; }
    int64_t 值 = strtoll(数, NULL, 基数);
    free(副本);
    return 值;
}

static double 解析浮点文本(const char *原文) {
    char *副本 = strdup(原文);
    size_t 写 = 0;
    for (size_t 读 = 0; 副本[读]; 读++) {
        char 字 = 副本[读];
        if (字 == '_') continue;
        if ((字 == 'f' || 字 == 'F' || 字 == 'd' || 字 == 'D') && 读 + 1 == strlen(副本)) continue;
        副本[写++] = 字;
    }
    副本[写] = 0;
    double 值 = strtod(副本, NULL);
    free(副本);
    return 值;
}

/* ---------- 作用域 ---------- */

static void 绑定(vm_帧 *帧, const char *名, vm_value 值) {
    vm_绑定 *项 = (vm_绑定 *)vm_分配(sizeof(vm_绑定));
    项->名 = strdup(名);
    项->值 = 值;
    项->下一 = 帧->作用域->绑定;
    帧->作用域->绑定 = 项;
}

static int 读绑定(vm_作用域 *层, const char *名, vm_value *出) {
    for (vm_绑定 *项 = 层->绑定; 项; 项 = 项->下一) {
        if (strcmp(项->名, 名) == 0) { *出 = 项->值; return 1; }
    }
    return 0;
}

static vm_value 读变量(vm_machine *机, const char *名) {
    for (vm_作用域 *层 = 机->帧栈顶->作用域; 层; 层 = 层->下一) {
        vm_value 值;
        if (读绑定(层, 名, &值)) return 值;
    }
    fprintf(stderr, "运行错误：找不到变量「%s」。\n", 名);
    exit(1);
}

static void 写变量(vm_machine *机, const char *名, vm_value 值) {
    for (vm_作用域 *层 = 机->帧栈顶->作用域; 层; 层 = 层->下一) {
        for (vm_绑定 *项 = 层->绑定; 项; 项 = 项->下一) {
            if (strcmp(项->名, 名) == 0) { 项->值 = 值; return; }
        }
    }
    fprintf(stderr, "运行错误：找不到变量「%s」。\n", 名);
    exit(1);
}

/* ---------- 静态字段 ---------- */

static vm_value 读静态(vm_machine *机, const char *键) {
    for (vm_静态字段 *项 = 机->程序->静态; 项; 项 = 项->下一) {
        if (strcmp(项->键, 键) == 0) return 项->值;
    }
    /* 内置异常类「消息」字段为空 */
    return vm_null();
}

static void 写静态(vm_machine *机, const char *键, vm_value 值) {
    for (vm_静态字段 *项 = 机->程序->静态; 项; 项 = 项->下一) {
        if (strcmp(项->键, 键) == 0) { 项->值 = 值; return; }
    }
    vm_静态字段 *项 = (vm_静态字段 *)vm_分配(sizeof(vm_静态字段));
    项->键 = strdup(键); 项->值 = 值; 项->下一 = 机->程序->静态;
    机->程序->静态 = 项;
    /* M25 阶段C：静态表在 calloc 区（加载器所有），GC 不扫描；登记值槽为长期根。 */
    cjk_gc_add_root(&项->值, sizeof(vm_value));
}

/* ---------- 类查找 ---------- */

static vm_class *找类(vm_machine *机, const char *名) {
    if (!名) return NULL;
    for (int i = 0; i < 机->程序->类数; i++) {
        if (strcmp(机->程序->类[i]->名, 名) == 0) return 机->程序->类[i];
    }
    return NULL;
}

static int 是子类型(vm_class *类, const char *目标) {
    if (!类 || !目标) return 0;
    if (strcmp(类->名, 目标) == 0) return 1;
    return 是子类型(类->父类, 目标);
}

/* 参数类型匹配分：0=完全匹配，1=数值提升，2=可转换，99=不匹配 */
static int 参数匹配分(vm_type *目标, vm_value 实参) {
    if (!目标 || 目标->种类 == VM_TYPE_错误) return 2;
    if (目标->种类 == VM_TYPE_基本) {
        switch (目标->基本值) {
            case VM_B_整数: case VM_B_短整数: case VM_B_字节:
                return (实参.kind == VM_V_I32) ? 0 : (实参.kind == VM_V_F64 || 实参.kind == VM_V_I64) ? 1 : 2;
            case VM_B_长整数:
                return (实参.kind == VM_V_I64) ? 0 : (实参.kind == VM_V_I32) ? 1 : 2;
            case VM_B_浮点: case VM_B_双浮点:
                return (实参.kind == VM_V_F64) ? 0 : (实参.kind == VM_V_I32 || 实参.kind == VM_V_I64) ? 1 : 2;
            case VM_B_布尔: return (实参.kind == VM_V_BOOL) ? 0 : 2;
            case VM_B_字符: return (实参.kind == VM_V_CHAR) ? 0 : 2;
            case VM_B_文本: return (实参.kind == VM_V_STR) ? 0 : 2;
            default: return 2;
        }
    }
    if (目标->种类 == VM_TYPE_类) return (实参.kind == VM_V_OBJ || 实参.kind == VM_V_NULL) ? 0 : 99;
    if (目标->种类 == VM_TYPE_数组) return (实参.kind == VM_V_ARRAY || 实参.kind == VM_V_NULL) ? 0 : 99;
    return 2;
}

/* 对齐 Java 解释器 选方法：按实参类型评分取最优，而非仅按参数个数。 */
static vm_method *找方法分(vm_class *类, const char *名, vm_value *实参, int 参数数) {
    vm_method *最佳 = NULL;
    int 最佳分 = 1000000;
    for (vm_class *当前 = 类; 当前; 当前 = 当前->父类) {
        for (int i = 0; i < 当前->方法数; i++) {
            vm_method *候选 = 当前->方法[i];
            if (strcmp(候选->名, 名) != 0 || 候选->参数数 != 参数数) continue;
            int 总分 = 0;
            for (int j = 0; j < 参数数; j++) {
                总分 += 参数匹配分(候选->参数[j].类型, 实参[j]);
            }
            if (总分 < 最佳分) { 最佳分 = 总分; 最佳 = 候选; }
        }
        if (最佳) break;
    }
    return 最佳;
}

static vm_method *找方法(vm_class *类, const char *名, int 参数数) {
    for (vm_class *当前 = 类; 当前; 当前 = 当前->父类) {
        for (int i = 0; i < 当前->方法数; i++) {
            if (strcmp(当前->方法[i]->名, 名) == 0 && 当前->方法[i]->参数数 == 参数数)
                return 当前->方法[i];
        }
    }
    return NULL;
}

static vm_method *找构造器(vm_class *类, int 参数数) {
    if (!类) return NULL;
    for (int i = 0; i < 类->构造器数; i++) {
        if (类->构造器[i]->参数数 == 参数数) return 类->构造器[i];
    }
    return NULL;
}

static vm_value 读字段(vm_value 对象, const char *名) {
    if (对象.kind != VM_V_OBJ || !对象.u.p) return vm_null();
    vm_object *实 = (vm_object *)对象.u.p;
    for (vm_field *项 = 实->字段; 项; 项 = 项->下一) {
        if (strcmp(项->名, 名) == 0) return 项->值;
    }
    return vm_null();
}

static void 写字段(vm_value 对象, const char *名, vm_value 值) {
    if (对象.kind != VM_V_OBJ || !对象.u.p) return;
    vm_object *实 = (vm_object *)对象.u.p;
    for (vm_field *项 = 实->字段; 项; 项 = 项->下一) {
        if (strcmp(项->名, 名) == 0) { 项->值 = 值; return; }
    }
    vm_field *项 = (vm_field *)vm_分配(sizeof(vm_field));
    项->名 = strdup(名); 项->值 = 值; 项->下一 = 实->字段;
    实->字段 = 项;
}

/* 字段默认值（对齐 Java）：数值 0、布尔 false、字符 '\0'；引用类型 null。
   VM 此前把所有字段初始化为 null，导致 `节点.行 == 0` 恒假（行号链路断裂），
   而 Java 解释器里 int 字段默认是 0。 */
static vm_value 字段默认值(vm_type *类型) {
    if (类型 && 类型->种类 == VM_TYPE_基本) {
        switch (类型->基本值) {
            case VM_B_整数: case VM_B_短整数: case VM_B_字节: return vm_i32(0);
            case VM_B_长整数: return vm_i64(0);
            case VM_B_浮点: case VM_B_双浮点: return vm_f64(0);
            case VM_B_布尔: return vm_bool(0);
            case VM_B_字符: return vm_char(0);
            default: break;
        }
    }
    return vm_null();
}

static vm_object *新对象(vm_class *类) {
    vm_object *对象 = (vm_object *)vm_分配(sizeof(vm_object));
    对象->标签 = VM_OBJ_TAG;    /* M28 T06：显式 tag，还原对象() O(1) 判定 */
    对象->类 = 类;
    /* 收集字段（含父类）默认值 */
    for (vm_class *当前 = 类; 当前; 当前 = 当前->父类) {
        for (int i = 0; i < 当前->字段数; i++) {
            写字段(vm_ref(VM_V_OBJ, 对象), 当前->字段表[i],
                   字段默认值(当前->字段类型 ? 当前->字段类型[i] : NULL));
        }
    }
    return 对象;
}

/* 抛出运行时异常对象：构造类名对应的 vm_object，写「消息」字段，置信号4。
   对齐解释器 新建异常(类名, 消息) + throw new 脚本异常。 */
static void 抛运行时异常(vm_machine *机, const char *类名, const char *消息) {
    vm_class *类 = 找类(机, 类名);
    if (!类) { fprintf(stderr, "运行错误：未知异常类「%s」。\n", 类名); exit(1); }
    vm_object *对象 = 新对象(类);
    vm_value 值 = vm_ref(VM_V_OBJ, 对象);
    if (消息) 写字段(值, "消息", vm_str(utf8到字符串(消息)));
    机->异常对象 = 对象;
    机->信号值 = 值;
    机->信号 = 4;
}

/* 前置声明：文本化需要回调对象的 转文本 方法；调用逻辑定义在文件后部。 */
static vm_value 调用方法(vm_machine *机, vm_method *方法, vm_value 这, vm_value *实参, int 实参数);

/* ---------- 函数对象 / 流（VM 内闭环） ----------
   λ 与方法引用被语义分析器合成成带「调用」方法的匿名类对象（__λN）。
   VM 用 vm_array 承载流元素（kind=VM_V_STREAM，u.p 指向 vm_array），
   在 VM 内直接实现流算子，避免与运行时 cjk_object* 回调 ABI 混用。 */
/* 对象从 cjk 容器取回后 kind 会是 VM_V_REF(8)；通过「类指针是否在程序类表」验证
   其实际是 vm_object*，重标记为 VM_V_OBJ，否则实例方法调用会误走内建回退。 */
static vm_value 还原对象(vm_machine *机, vm_value 值) {
    if (值.kind != VM_V_REF || !值.u.p) return 值;
    vm_object *对象 = (vm_object *)值.u.p;
    /* M28 T06：优先查显式 tag（O(1)）。tag 由 新对象() 写入，独立于 GC header。 */
    if (对象->标签 == VM_OBJ_TAG) { 值.kind = VM_V_OBJ; return 值; }
    /* 兜底：无 tag 的历史/外部引用，沿用类表白名单保守验证（ADR-006 M28 注记）。 */
    vm_class *类 = 对象->类;
    if (!类) return 值;
    for (int i = 0; i < 机->程序->类数; i++) {
        if (机->程序->类[i] == 类) { 值.kind = VM_V_OBJ; return 值; }
    }
    return 值;
}

static vm_value 调用函数对象(vm_machine *机, vm_value 函数, vm_value *实参, int 数) {
    函数 = 还原对象(机, 函数);
    if (函数.kind != VM_V_OBJ || !函数.u.p) return vm_null();
    vm_object *对象 = (vm_object *)函数.u.p;
    vm_method *方法 = 找方法分(对象->类, "调用", 实参, 数);
    if (!方法) {
        /* 参数数可能不等，退化为按名字找第一个「调用」 */
        for (int i = 0; i < 对象->类->方法数; i++) {
            if (strcmp(对象->类->方法[i]->名, "调用") == 0) { 方法 = 对象->类->方法[i]; break; }
        }
    }
    if (!方法) return vm_null();
    return 调用方法(机, 方法, 函数, 实参, 数);
}

static vm_value 流从清单(vm_machine *机, vm_value 容器, int 容器种类) {
    cjk_object *对象 = (cjk_object *)容器.u.p;
    int 长 = 0;
    if (容器种类 == VM_V_LIST) 长 = cjk_list_size(对象);
    else if (容器种类 == VM_V_SET) 长 = cjk_set_size(对象);
    else if (容器种类 == VM_V_MAP) 长 = cjk_map_size(对象);
    vm_array *流 = (vm_array *)vm_分配(sizeof(vm_array));
    流->长度 = 长; 流->元素类型 = VM_B_整数;
    流->值 = (vm_value *)vm_分配((size_t)(长 > 0 ? 长 : 1) * sizeof(vm_value));
    if (容器种类 == VM_V_LIST || 容器种类 == VM_V_SET) {
        for (int i = 0; i < 长; i++) {
            cjk_value 项 = (容器种类 == VM_V_LIST)
                ? cjk_list_get(对象, i, 机->当前行) : cjk_set_get(对象, i, 机->当前行);
            流->值[i] = vm_从cjk(项);
        }
    } else if (容器种类 == VM_V_MAP) {
        cjk_object *键集 = cjk_map_keys(对象);
        for (int i = 0; i < 长; i++) 流->值[i] = vm_从cjk(cjk_set_get(键集, i, 机->当前行));
    }
    return vm_ref(VM_V_STREAM, 流);
}

static vm_value 流收清单(vm_value 流) {
    vm_array *数组 = (vm_array *)流.u.p;
    cjk_value *项 = (cjk_value *)calloc((size_t)(数组->长度 > 0 ? 数组->长度 : 1), sizeof(cjk_value));
    for (int i = 0; i < 数组->长度; i++) 项[i] = vm_转cjk(数组->值[i]);
    cjk_object *果 = cjk_list_from(数组->长度, 项);
    free(项);
    return vm_ref(VM_V_LIST, 果);
}

/* ---------- VM 程序参数（独立于运行时 cjk_set_args，后者在 Windows 直读系统命令行） ---------- */

cjk_string **vm_参数表 = NULL;
int vm_参数数 = 0;

void vm_设置程序参数(int argc, char **argv) {
    (void)argc; (void)argv;
    /* mingw 的 argv 是 ANSI 码页，中文命令名会失真；平台层 cjk_program_args
     * 用 CommandLineToArgvW + UTF-16 转换，是三平台一致的唯一正确来源。 */
    cjk_array *全部 = cjk_program_args();
    int 起 = -1;
    if (全部 != NULL) {
        cjk_string *分隔 = cjk_str_from_utf8("--");
        for (int i = 0; i < 全部->len; i++) {
            cjk_string *项 = ((cjk_string **)全部->data)[i];
            if (cjk_str_equal(项, 分隔)) { 起 = i; break; }
        }
    }
    vm_参数数 = 起 < 0 ? 0 : 全部->len - 起 - 1;
    vm_参数表 = (cjk_string **)vm_分配((size_t)(vm_参数数 > 0 ? vm_参数数 : 1) * sizeof(cjk_string *));
    for (int i = 0; i < vm_参数数; i++) {
        vm_参数表[i] = ((cjk_string **)全部->data)[起 + 1 + i];
    }
    /* M25 阶段C：参数表是全局指针（GC 不扫全局），登记全局槽为长期根。 */
    cjk_gc_add_root(&vm_参数表, sizeof(cjk_string **));
}

/* ---------- 值转换与文本化 ---------- */

int32_t vm_到整数(vm_machine *机, vm_value 值) {
    (void)机;
    switch (值.kind) {
        case VM_V_I32: case VM_V_BOOL: case VM_V_CHAR: return (int32_t)值.u.i;
        case VM_V_I64: return (int32_t)值.u.i;
        case VM_V_F64: return (int32_t)值.u.d;
        default: return 0;
    }
}

double vm_到双浮点(vm_machine *机, vm_value 值) {
    (void)机;
    switch (值.kind) {
        case VM_V_F64: return 值.u.d;
        case VM_V_I32: case VM_V_I64: case VM_V_BOOL: case VM_V_CHAR: return (double)值.u.i;
        default: return 0;
    }
}

int vm_真值(vm_machine *机, vm_value 值) {
    (void)机;
    if (值.kind == VM_V_BOOL) return 值.u.i != 0;
    if (值.kind == VM_V_NULL) return 0;
    if (值.kind == VM_V_I32 || 值.kind == VM_V_I64 || 值.kind == VM_V_CHAR) return 值.u.i != 0;
    if (值.kind == VM_V_F64) return 值.u.d != 0;
    if (值.kind == VM_V_STR) return 值.u.p != NULL;
    return 1;
}

char *vm_到文本(vm_machine *机, vm_value 值) {
    char 缓冲[256];
    switch (值.kind) {
        case VM_V_NULL: return strdup("null");
        case VM_V_BOOL: return strdup(值.u.i ? "true" : "false");
        case VM_V_I32: snprintf(缓冲, sizeof(缓冲), "%" PRId32, (int32_t)值.u.i); return strdup(缓冲);
        case VM_V_I64: snprintf(缓冲, sizeof(缓冲), "%" PRId64, (int64_t)值.u.i); return strdup(缓冲);
        case VM_V_F64: return 双浮点文本(值.u.d);
        case VM_V_CHAR: {
            uint16_t 码 = (uint16_t)值.u.i;
            char 结果[5] = {0};
            if (码 < 0x80) 结果[0] = (char)码;
            else { 结果[0] = (char)(0xC0 | (码 >> 6)); 结果[1] = (char)(0x80 | (码 & 0x3F)); }
            return strdup(结果);
        }
        case VM_V_STR: {
            cjk_string *串 = (cjk_string *)值.u.p;
            if (!串) return strdup("null");
            return utf16到utf8(串->data, 串->len);
        }
        case VM_V_REF: {
            /* cjk 容器取回的 VM 对象（如枚举键）：还原后按对象文本化。 */
            vm_value 还原 = 还原对象(机, 值);
            if (还原.kind == VM_V_OBJ) {
                vm_value 枚举名 = 读字段(还原, "__枚举名");
                if (枚举名.kind == VM_V_STR) {
                    cjk_string *串 = (cjk_string *)枚举名.u.p;
                    return utf16到utf8(串->data, 串->len);
                }
            }
            cjk_string *串 = cjk_value_to_string(vm_转cjk(值));
            if (!串) return strdup("null");
            return utf16到utf8(串->data, 串->len);
        }
        case VM_V_MAP: {
            /* VM 对象作键时运行时的 to_string 无法识别，需在 VM 内逐项格式化。 */
            cjk_object *图 = (cjk_object *)值.u.p;
            int 长 = cjk_map_size(图);
            cjk_object *键集 = cjk_map_keys(图);
            size_t 容量 = 2;
            char **键串 = (char **)calloc((size_t)(长 > 0 ? 长 : 1), sizeof(char *));
            char **值串 = (char **)calloc((size_t)(长 > 0 ? 长 : 1), sizeof(char *));
            for (int i = 0; i < 长; i++) {
                vm_value 键 = 还原对象(机, vm_从cjk(cjk_set_get(键集, i, 机->当前行)));
                键串[i] = vm_到文本(机, 键);
                vm_value 值项 = 还原对象(机, vm_从cjk(cjk_map_get(图, vm_转cjk(键))));
                值串[i] = vm_到文本(机, 值项);
                容量 += strlen(键串[i]) + strlen(值串[i]) + 2;
            }
            char *合 = (char *)calloc(容量 + 1, 1);
            strcpy(合, "{");
            for (int i = 0; i < 长; i++) {
                if (i > 0) strcat(合, ", ");
                strcat(合, 键串[i]); strcat(合, "="); strcat(合, 值串[i]);
                free(键串[i]); free(值串[i]);
            }
            strcat(合, "}");
            free(键串); free(值串);
            return 合;
        }
        case VM_V_SOCKET: return strdup("网络连接");
        /* M27：线程池/未来是 VM 自建结构（首字段不是 cjk_object.cls），
           不能交给 cjk_value_to_string 按对象读取，直接返回固定文本。 */
        case VM_V_POOL: return strdup("线程池");
        case VM_V_FUTURE: return strdup("未来");
        case VM_V_LIST: case VM_V_SET: case VM_V_BUILDER:
        case VM_V_PATH: case VM_V_OPT: case VM_V_STREAM: {
            /* 运行时容器/对象：交给 cjk_value_to_string（清单/字典/集都有 to_string 钩子）。 */
            cjk_string *串 = cjk_value_to_string(vm_转cjk(值));
            if (!串) return strdup("null");
            return utf16到utf8(串->data, 串->len);
        }
        case VM_V_ARRAY: return strdup("数组");
        case VM_V_OBJ: {
            vm_object *对象 = (vm_object *)值.u.p;
            if (!对象) return strdup("null");
            vm_value 枚举名 = 读字段(值, "__枚举名");
            if (枚举名.kind == VM_V_STR) {
                cjk_string *串 = (cjk_string *)枚举名.u.p;
                return utf16到utf8(串->data, 串->len);
            }
            /* 对齐解释器 值转文本()：对实例查「转文本」方法并虚调用。
               递归风险：转文本方法内部若再文本化自身由用户负责；此处仅做一层调用，
               调用方法会用返回信号把结果带出来，不影响外层控制流。 */
            vm_method *转文本 = 找方法(对象->类, "转文本", 0);
            if (转文本 && 机) {
                vm_value 空实参[1] = { vm_null() };
                vm_value 结果 = 调用方法(机, 转文本, 值, 空实参, 0);
                return vm_到文本(机, 结果);
            }
            snprintf(缓冲, sizeof(缓冲), "%s@0", 对象->类 ? 对象->类->名 : "对象");
            return strdup(缓冲);
        }
        default: return strdup("null");
    }
}

vm_value vm_转换(vm_machine *机, vm_type *目标, vm_value 值) {
    if (!目标 || 目标->种类 == VM_TYPE_错误) return 值;
    if (目标->种类 == VM_TYPE_基本) {
        switch (目标->基本值) {
            case VM_B_整数: case VM_B_短整数: case VM_B_字节:
                return vm_i32(vm_到整数(机, 值));
            case VM_B_长整数: return vm_i64(值.kind == VM_V_I64 ? 值.u.i : vm_到整数(机, 值));
            case VM_B_浮点: case VM_B_双浮点: return vm_f64(vm_到双浮点(机, 值));
            case VM_B_布尔: return vm_bool(vm_真值(机, 值));
            case VM_B_字符: return vm_char((uint16_t)vm_到整数(机, 值));
            default: return 值;
        }
    }
    return 值;
}

/* ---------- 常量 ---------- */

static vm_value 常量值(vm_machine *机, vm_node *节点) {
    vm_type *类型 = 节点->类型;
    const char *原文 = 节点->甲 ? 节点->甲 : "";
    if (!类型) return vm_str(utf8到字符串(反转义(原文)));
    if (类型->种类 == VM_TYPE_基本) {
        switch (类型->基本值) {
            case VM_B_文本: return vm_str(utf8到字符串(反转义(原文)));
            case VM_B_字符: {
                /* 字符常量原文可能是多字节 UTF-8（如 '，'）。
                 * 必须解成 UTF-16 码元，与 cjk_str_char_at 的返回口径一致；
                 * 直接取首字节会把 '，'(U+FF0C) 错成 0xEF，导致字符比较恒假。 */
                char *内容 = 反转义(原文);
                cjk_string *串 = cjk_str_from_utf8(内容);
                uint16_t 码 = (串 && 串->len > 0) ? 串->data[0] : 0;
                return vm_char(码);
            }
            case VM_B_布尔: return vm_bool(strcmp(原文, "真") == 0 || strcmp(原文, "true") == 0);
            case VM_B_空: return vm_null();
            case VM_B_长整数: return vm_i64(解析整数文本(原文));
            case VM_B_浮点: case VM_B_双浮点: return vm_f64(解析浮点文本(原文));
            case VM_B_整数: return vm_i32((int32_t)解析整数文本(原文));
            default: break;
        }
    }
    (void)机;
    return vm_null();
}

/* ---------- 二元运算 ---------- */

static vm_value 二元(vm_machine *机, vm_node *节点) {
    const char *运算符 = 节点->甲;
    if (strcmp(运算符, "&&") == 0) {
        if (!vm_真值(机, vm_求值(机, 节点->子1))) return vm_bool(0);
        return vm_bool(vm_真值(机, vm_求值(机, 节点->子2)));
    }
    if (strcmp(运算符, "||") == 0) {
        if (vm_真值(机, vm_求值(机, 节点->子1))) return vm_bool(1);
        return vm_bool(vm_真值(机, vm_求值(机, 节点->子2)));
    }
    vm_value 左 = vm_求值(机, 节点->子1);
    vm_value 右 = vm_求值(机, 节点->子2);

    /* 文本 + 拼接 */
    if (节点->类型 && 节点->类型->种类 == VM_TYPE_基本
            && 节点->类型->基本值 == VM_B_文本 && strcmp(运算符, "+") == 0) {
        char *甲 = vm_到文本(机, 左);
        char *乙 = vm_到文本(机, 右);
        size_t 长 = strlen(甲) + strlen(乙);
        char *合并 = (char *)calloc(长 + 1, 1);
        strcpy(合并, 甲); strcat(合并, 乙);
        vm_value 结果 = vm_str(utf8到字符串(合并));
        free(甲); free(乙); free(合并);
        return 结果;
    }

    int 是浮点 = 节点->类型 && 节点->类型->种类 == VM_TYPE_基本
            && (节点->类型->基本值 == VM_B_浮点 || 节点->类型->基本值 == VM_B_双浮点);
    int 是长 = 节点->类型 && 节点->类型->种类 == VM_TYPE_基本
            && 节点->类型->基本值 == VM_B_长整数;

    if (strcmp(运算符, "==") == 0 || strcmp(运算符, "!=") == 0) {
        int 等;
        /* 对齐解释器 相等()：null 用引用、文本用值、实例/数组用引用、其余数值。
           旧实现把所有引用都走 vm_到整数（恒 0），导致两对象恒等、"文本==空"误判为真。 */
        if (左.kind == VM_V_NULL || 右.kind == VM_V_NULL) {
            等 = (左.kind == VM_V_NULL && 右.kind == VM_V_NULL);
        } else if (左.kind == VM_V_STR && 右.kind == VM_V_STR) {
            等 = cjk_str_equal((cjk_string *)左.u.p, (cjk_string *)右.u.p) != 0;
        } else if (左.kind == VM_V_BOOL && 右.kind == VM_V_BOOL) {
            等 = (左.u.i == 右.u.i);
        } else if (左.kind == VM_V_OBJ || 右.kind == VM_V_OBJ
                || 左.kind == VM_V_ARRAY || 右.kind == VM_V_ARRAY
                || 左.kind >= VM_V_LIST || 右.kind >= VM_V_LIST) {
            等 = (左.kind == 右.kind && 左.u.p == 右.u.p);
        } else if (是浮点) {
            等 = vm_到双浮点(机, 左) == vm_到双浮点(机, 右);
        } else {
            等 = vm_到整数(机, 左) == vm_到整数(机, 右);
        }
        return vm_bool(strcmp(运算符, "==") == 0 ? 等 : !等);
    }
    if (strcmp(运算符, "<") == 0 || strcmp(运算符, ">") == 0
            || strcmp(运算符, "<=") == 0 || strcmp(运算符, ">=") == 0) {
        int 结果;
        if (是浮点) {
            double a = vm_到双浮点(机, 左), b = vm_到双浮点(机, 右);
            if (strcmp(运算符, "<") == 0) 结果 = a < b;
            else if (strcmp(运算符, ">") == 0) 结果 = a > b;
            else if (strcmp(运算符, "<=") == 0) 结果 = a <= b;
            else 结果 = a >= b;
        } else {
            int64_t a = 是长 ? 左.u.i : vm_到整数(机, 左);
            int64_t b = 是长 ? 右.u.i : vm_到整数(机, 右);
            if (strcmp(运算符, "<") == 0) 结果 = a < b;
            else if (strcmp(运算符, ">") == 0) 结果 = a > b;
            else if (strcmp(运算符, "<=") == 0) 结果 = a <= b;
            else 结果 = a >= b;
        }
        return vm_bool(结果);
    }
    if (strcmp(运算符, "+") == 0 || strcmp(运算符, "-") == 0 || strcmp(运算符, "*") == 0
            || strcmp(运算符, "/") == 0 || strcmp(运算符, "%") == 0) {
        if (是浮点) {
            double a = vm_到双浮点(机, 左), b = vm_到双浮点(机, 右);
            if (strcmp(运算符, "+") == 0) return vm_f64(a + b);
            if (strcmp(运算符, "-") == 0) return vm_f64(a - b);
            if (strcmp(运算符, "*") == 0) return vm_f64(a * b);
            if (strcmp(运算符, "/") == 0) return vm_f64(a / b);
            return vm_f64(fmod(a, b));
        }
        int64_t a = 是长 ? 左.u.i : vm_到整数(机, 左);
        int64_t b = 是长 ? 右.u.i : vm_到整数(机, 右);
        if (strcmp(运算符, "+") == 0) return 是长 ? vm_i64(a + b) : vm_i32((int32_t)(a + b));
        if (strcmp(运算符, "-") == 0) return 是长 ? vm_i64(a - b) : vm_i32((int32_t)(a - b));
        if (strcmp(运算符, "*") == 0) return 是长 ? vm_i64(a * b) : vm_i32((int32_t)(a * b));
        if (b == 0) { 抛运行时异常(机, "算术异常", "/ by zero"); return vm_i32(0); }
        if (strcmp(运算符, "/") == 0) return 是长 ? vm_i64(a / b) : vm_i32((int32_t)(a / b));
        return 是长 ? vm_i64(a % b) : vm_i32((int32_t)(a % b));
    }
    if (strcmp(运算符, "&") == 0 || strcmp(运算符, "|") == 0 || strcmp(运算符, "^") == 0
            || strcmp(运算符, "<<") == 0 || strcmp(运算符, ">>") == 0
            || strcmp(运算符, ">>>") == 0) {
        int64_t a = 是长 ? 左.u.i : vm_到整数(机, 左);
        int64_t b = 是长 ? 右.u.i : vm_到整数(机, 右);
        int64_t 值 = 0;
        if (strcmp(运算符, "&") == 0) 值 = a & b;
        else if (strcmp(运算符, "|") == 0) 值 = a | b;
        else if (strcmp(运算符, "^") == 0) 值 = a ^ b;
        else if (strcmp(运算符, "<<") == 0) 值 = a << b;
        else if (strcmp(运算符, ">>") == 0) 值 = a >> b;
        else 值 = (int64_t)((uint64_t)a >> b);
        return 是长 ? vm_i64(值) : vm_i32((int32_t)值);
    }
    fprintf(stderr, "运行错误：未知运算符「%s」。\n", 运算符);
    exit(1);
}

/* ---------- 求值 ---------- */

static vm_value 调用(vm_machine *机, vm_node *节点);
static void 执行语句(vm_machine *机, vm_node *节点);
static vm_value 调用方法(vm_machine *机, vm_method *方法, vm_value 这, vm_value *实参, int 实参数);

vm_value vm_求值(vm_machine *机, vm_node *节点) {
    if (!节点 || 机->信号) return vm_null();  /* 异常/返回/跳出信号穿透：中止后续求值 */
    switch (节点->op) {
        case VMN_顺序表达式: {
            vm_作用域 *层 = (vm_作用域 *)vm_分配(sizeof(vm_作用域));
            层->下一 = 机->帧栈顶->作用域;
            机->帧栈顶->作用域 = 层;
            for (int i = 0; i < 节点->子数; i++) 执行语句(机, 节点->子列表[i]);
            vm_value 结果 = vm_求值(机, 节点->子1);
            机->帧栈顶->作用域 = 层->下一;
            /* M25 阶段C：层已纳入 GC 堆，不再 free（GC 负责回收）。 */
            return 结果;
        }
        case VMN_常量: return 常量值(机, 节点);
        case VMN_变量读: return 读变量(机, 节点->甲);
        case VMN_字段读: return 读字段(还原对象(机, vm_求值(机, 节点->子1)), 节点->甲);
        case VMN_数组读: {
            vm_value 数组值 = vm_求值(机, 节点->子1);
            if (数组值.kind != VM_V_ARRAY) { fprintf(stderr, "运行错误：不是数组。\n"); exit(1); }
            vm_array *数组 = (vm_array *)数组值.u.p;
            int 下标 = vm_到整数(机, vm_求值(机, 节点->子2));
            if (下标 < 0 || 下标 >= 数组->长度) {
                char 消息[128];
                snprintf(消息, sizeof(消息), "Index %d out of bounds for length %d", 下标, 数组->长度);
                抛运行时异常(机, "数组越界异常", 消息);
                return vm_null();
            }
            return 数组->值[下标];
        }
        case VMN_数组长度: {
            vm_value 数组值 = vm_求值(机, 节点->子1);
            if (数组值.kind != VM_V_ARRAY) return vm_i32(0);
            return vm_i32(((vm_array *)数组值.u.p)->长度);
        }
        case VMN_二元: return 二元(机, 节点);
        case VMN_一元: {
            vm_value 值 = vm_求值(机, 节点->子1);
            if (strcmp(节点->甲, "!") == 0) return vm_bool(!vm_真值(机, 值));
            if (strcmp(节点->甲, "-") == 0) {
                if (节点->类型 && 节点->类型->种类 == VM_TYPE_基本
                        && (节点->类型->基本值 == VM_B_浮点 || 节点->类型->基本值 == VM_B_双浮点))
                    return vm_f64(-vm_到双浮点(机, 值));
                return vm_i32(-vm_到整数(机, 值));
            }
            if (strcmp(节点->甲, "+") == 0) return vm_转换(机, 节点->类型, 值);
            if (strcmp(节点->甲, "~") == 0) return vm_i32(~vm_到整数(机, 值));
            break;
        }
        case VMN_三目:
            return vm_真值(机, vm_求值(机, 节点->子1))
                    ? vm_转换(机, 节点->类型, vm_求值(机, 节点->子2))
                    : vm_转换(机, 节点->类型, vm_求值(机, 节点->子3));
        case VMN_强制转换: return vm_转换(机, 节点->类型, vm_求值(机, 节点->子1));
        case VMN_赋值: {
            vm_value 值 = vm_转换(机, 节点->类型, vm_求值(机, 节点->子2));
            vm_node *左 = 节点->子1;
            if (左->op == VMN_变量读) { 写变量(机, 左->甲, 值); return 值; }
            if (左->op == VMN_字段读) { 写字段(还原对象(机, vm_求值(机, 左->子1)), 左->甲, 值); return 值; }
            if (左->op == VMN_静态字段读) {
                char 键[512]; snprintf(键, sizeof(键), "%s.%s", 左->甲, 左->乙);
                写静态(机, 键, 值); return 值;
            }
            if (左->op == VMN_数组读) {
                vm_value 数组值 = vm_求值(机, 左->子1);
                vm_array *数组 = (vm_array *)数组值.u.p;
                int 下标 = vm_到整数(机, vm_求值(机, 左->子2));
                if (数组 && 下标 >= 0 && 下标 < 数组->长度) 数组->值[下标] = 值;
                return 值;
            }
            return 值;
        }
        case VMN_调用: return 调用(机, 节点);
        case VMN_新建对象: {
            vm_class *类 = 找类(机, 节点->甲);
            if (!类) { fprintf(stderr, "运行错误：未知类「%s」。\n", 节点->甲); exit(1); }
            vm_object *对象 = 新对象(类);
            vm_value 结果 = vm_ref(VM_V_OBJ, 对象);
            /* 异常类：消息字段取第一实参 */
            if (strstr(类->名, "异常") && 类->方法数 == 0 && 类->构造器数 == 0) {
                if (节点->子数 > 0) {
                    char *消息 = vm_到文本(机, vm_求值(机, 节点->子列表[0]));
                    写字段(结果, "消息", vm_str(utf8到字符串(消息)));
                    free(消息);
                }
                return 结果;
            }
            vm_value 实参[64]; int 数 = 节点->子数 < 64 ? 节点->子数 : 64;
            for (int i = 0; i < 数; i++) 实参[i] = vm_求值(机, 节点->子列表[i]);
            vm_method *构造器 = 找构造器(类, 数);
            if (构造器) (void)调用方法(机, 构造器, 结果, 实参, 数);
            return 结果;
        }
        case VMN_新建数组: {
            int 长度 = vm_到整数(机, vm_求值(机, 节点->子1));
            vm_array *数组 = (vm_array *)vm_分配(sizeof(vm_array));
            数组->长度 = 长度 > 0 ? 长度 : 0;
            数组->元素类型 = 节点->元素类型 ? 节点->元素类型->基本值 : VM_B_整数;
            数组->值 = (vm_value *)vm_分配((size_t)(数组->长度 ? 数组->长度 : 1) * sizeof(vm_value));
            for (int i = 0; i < 数组->长度; i++) 数组->值[i] = vm_null();
            /* 子列表只含初值（长度存于 子1），索引从 0 开始。 */
            for (int i = 0; i < 节点->子数 && i < 数组->长度; i++) {
                数组->值[i] = vm_转换(机, 节点->元素类型, vm_求值(机, 节点->子列表[i]));
            }
            return vm_ref(VM_V_ARRAY, 数组);
        }
        case VMN_实例判断: {
            vm_value 值 = 还原对象(机, vm_求值(机, 节点->子1));
            int 结果 = 值.kind == VM_V_OBJ && 是子类型(((vm_object *)值.u.p)->类, 节点->甲);
            if (结果 && 节点->乙) 绑定(机->帧栈顶, 节点->乙, 值);
            return vm_bool(结果);
        }
        case VMN_静态字段读: {
            char 键[512]; snprintf(键, sizeof(键), "%s.%s", 节点->甲, 节点->乙);
            return 读静态(机, 键);
        }
        case VMN_枚举常量读: {
            char 键[512]; snprintf(键, sizeof(键), "%s.%s", 节点->甲, 节点->乙);
            return 读静态(机, 键);
        }
        case VMN_枚举全部值: {
            vm_class *类 = 找类(机, 节点->甲);
            return 类 ? 类->枚举全部 : vm_null();
        }
        case VMN_枚举按名取值: {
            char *名 = vm_到文本(机, vm_求值(机, 节点->子1));
            char 键[512]; snprintf(键, sizeof(键), "%s.%s", 节点->甲, 名);
            free(名);
            return 读静态(机, 键);
        }
        default: break;
    }
    fprintf(stderr, "运行错误：未知表达式 opcode %d。\n", 节点->op);
    exit(1);
}

/* ---------- M27 T04：真并行线程池 ----------
 * VM 的 λ 是 vm_object*（GC 堆），运行时 cjk_pool_* 的回调签名固定为
 * cjk_callback(cjk_object*, ...)，ABI 不兼容，不能复用。故 VM 内建层自建线程池：
 *   - 线程/锁/条件变量复用 cjk_platform.h 原语（三平台一致）；
 *   - 每个任务用全新 vm_machine 执行 λ，程序（类表/常量池）共享只读，
 *     帧栈/求值栈/异常对象/当前行随子机隔离（设计稿 §3.1）；
 *   - GC 侧沿用 cjk_gc_enter_thread/leave_thread 的「多线程存活暂停自动回收」
 *     作为 stop-the-world 简化策略（设计稿 §3.2）；池/任务/未来结构本身走
 *     cjk_gc_alloc，其中的 vm_value 结果可被保守扫描追踪。
 */
typedef struct vm_任务节点 {
    vm_value 函数;                  /* VM_V_OBJ，带「调用」方法的 λ 对象 */
    struct vm_未来 *未来;           /* NULL=执行(无返回)，非 NULL=提交 */
    struct vm_任务节点 *下一;
} vm_任务节点;

typedef struct vm_未来 {
    cjk_lock_t 锁;
    cjk_cond_t 条件;
    int 完成;
    vm_value 结果;
} vm_未来;

typedef struct vm_池 {
    cjk_lock_t 锁;
    cjk_cond_t 条件;
    vm_任务节点 *头, *尾;
    int 已关闭;
    int 线程数;
    FILE *输出;
    vm_program *程序;
    cjk_thread_t *线程;
    struct vm_池 *下一;
} vm_池;

static vm_池 *池表 = NULL;          /* 全局活池登记，vm_运行 退出时兜底关闭 */

static void vm_池入队(vm_池 *池, vm_任务节点 *任务) {
    cjk_lock_enter(&池->锁);
    任务->下一 = NULL;
    if (池->尾 == NULL) 池->头 = 任务;
    else 池->尾->下一 = 任务;
    池->尾 = 任务;
    cjk_cond_wake_all(&池->条件);
    cjk_lock_leave(&池->锁);
}

static unsigned CJK_THREAD_CALL vm_池工作线程(void *参数) {
    vm_池 *池 = (vm_池 *)参数;
    cjk_gc_enter_thread();
    for (;;) {
        cjk_lock_enter(&池->锁);
        while (池->头 == NULL && !池->已关闭) cjk_cond_wait(&池->条件, &池->锁);
        if (池->头 == NULL && 池->已关闭) { cjk_lock_leave(&池->锁); break; }
        vm_任务节点 *任务 = 池->头;
        池->头 = 任务->下一;
        if (池->头 == NULL) 池->尾 = NULL;
        cjk_lock_leave(&池->锁);

        /* 独立执行上下文：仅程序共享（只读），其余状态全新建。 */
        vm_machine 子机;
        memset(&子机, 0, sizeof(子机));
        子机.程序 = 池->程序;
        子机.输出 = 池->输出;
        vm_value 空参[1] = { vm_null() };
        vm_value 结果 = 调用函数对象(&子机, 任务->函数, 空参, 0);
        /* 任务内抛异常：对拍口径只测成功路径；异常按 null 返回，绝不杀进程。 */
        if (子机.信号 == 4) 结果 = vm_null();

        if (任务->未来) {
            vm_未来 *未来 = 任务->未来;
            cjk_lock_enter(&未来->锁);
            未来->结果 = 结果;
            未来->完成 = 1;
            cjk_cond_wake_all(&未来->条件);
            cjk_lock_leave(&未来->锁);
        }
    }
    cjk_gc_leave_thread();
    return 0;
}

static vm_value vm_池新建(vm_machine *机, int 线程数) {
    if (线程数 <= 0 || 线程数 > 64) {
        fprintf(stderr, "运行错误：线程池大小必须在 1..64 之间。\n");
        exit(1);
    }
    vm_池 *池 = (vm_池 *)vm_分配(sizeof(vm_池));   /* cjk_gc_alloc 已清零 */
    cjk_lock_init(&池->锁);
    cjk_cond_init(&池->条件);
    池->线程数 = 线程数;
    池->输出 = 机->输出;
    池->程序 = 机->程序;
    池->线程 = (cjk_thread_t *)vm_分配(sizeof(cjk_thread_t) * (size_t)线程数);
    for (int i = 0; i < 线程数; i++) {
        池->线程[i] = cjk_thread_start(vm_池工作线程, 池);
    }
    cjk_lock_t *全锁 = cjk_global_mutex();
    cjk_lock_enter(全锁);
    池->下一 = 池表;
    池表 = 池;
    cjk_lock_leave(全锁);
    return vm_ref(VM_V_POOL, 池);
}

static void vm_池关闭(vm_value 池值) {
    if (池值.kind != VM_V_POOL || !池值.u.p) return;
    vm_池 *池 = (vm_池 *)池值.u.p;
    cjk_lock_enter(&池->锁);
    if (池->已关闭) { cjk_lock_leave(&池->锁); return; }
    池->已关闭 = 1;
    cjk_cond_wake_all(&池->条件);
    cjk_lock_leave(&池->锁);
    for (int i = 0; i < 池->线程数; i++) {
        if (池->线程[i] != (cjk_thread_t)0) cjk_thread_join(池->线程[i]);
    }
    cjk_lock_t *全锁 = cjk_global_mutex();
    cjk_lock_enter(全锁);
    vm_池 **链 = &池表;
    while (*链 && *链 != 池) 链 = &(*链)->下一;
    if (*链) *链 = 池->下一;
    cjk_lock_leave(全锁);
}

/* vm_运行 退出兜底：关闭未显式关闭的池，避免遗留线程（含异常路径）。 */
static void vm_池关闭全部(void) {
    cjk_lock_t *全锁 = cjk_global_mutex();
    cjk_lock_enter(全锁);
    vm_池 *池 = 池表;
    池表 = NULL;
    cjk_lock_leave(全锁);
    while (池) {
        vm_池 *下一 = 池->下一;
        vm_池关闭(vm_ref(VM_V_POOL, 池));
        池 = 下一;
    }
}

/* ---------- 内建 ---------- */

static void 打印(vm_machine *机, vm_node *节点, int 换行) {
    /* Java 语义：先求值全部实参，任一实参抛异常则整行不输出（含前缀与换行）。 */
    vm_value 值们[256]; int 数 = 0;
    for (int i = 0; i < 节点->子数 && 数 < 256; i++) {
        vm_value 值 = vm_求值(机, 节点->子列表[i]);
        if (机->信号) return;  /* 求值中抛异常/返回：整行作废 */
        值们[数++] = 值;
    }
    for (int i = 0; i < 数; i++) {
        char *文本 = vm_到文本(机, 值们[i]);
        fputs(文本, 机->输出);
        free(文本);
    }
    if (换行) fputc('\n', 机->输出);
}

static vm_value 内建(vm_machine *机, vm_node *节点) {
    const char *名 = 节点->乙;
    if (strcmp(名, "打印行") == 0 || strcmp(名, "打印") == 0) {
        打印(机, 节点, strcmp(名, "打印行") == 0);
        return vm_null();
    }
    /* M24 阶段4：标准库完整内建名（编译器自身用这些，短名只覆盖 35 课语料）。 */
    if (strcmp(名, "输出打印") == 0 || strcmp(名, "输出打印多") == 0
        || strcmp(名, "输出打印行") == 0 || strcmp(名, "输出打印行多") == 0
        || strcmp(名, "输出错误") == 0 || strcmp(名, "输出错误多") == 0
        || strcmp(名, "输出换行") == 0) {
        int 数 = strcmp(名, "输出换行") == 0 ? 0 : 节点->子数;
        cjk_value *值们 = (cjk_value *)calloc(数 > 0 ? (size_t)数 : 1, sizeof(cjk_value));
        for (int i = 0; i < 数; i++) {
            值们[i] = vm_转cjk(vm_求值(机, 节点->子列表[i]));
        }
        if (strcmp(名, "输出错误") == 0 || strcmp(名, "输出错误多") == 0) {
            cjk_eprintln_values(数, 值们);
        } else if (strcmp(名, "输出打印行") == 0 || strcmp(名, "输出打印行多") == 0) {
            cjk_println_values(数, 值们);
        } else if (strcmp(名, "输出换行") == 0) {
            cjk_print_newline();
        } else {
            cjk_print_values(数, 值们);
        }
        free(值们);
        return vm_null();
    }
    if (strcmp(名, "空操作") == 0) return vm_null();
    if (strcmp(名, "值转文本") == 0) {
        char *文本 = vm_到文本(机, vm_求值(机, 节点->子列表[0]));
        vm_value 结果 = vm_str(utf8到字符串(文本));
        free(文本); return 结果;
    }
    if (strcmp(名, "修剪") == 0) {
        vm_value 接收 = 节点->子1 ? vm_求值(机, 节点->子1) : vm_求值(机, 节点->子列表[0]);
        if (接收.kind != VM_V_STR) return vm_str(utf8到字符串(""));
        cjk_string *串 = (cjk_string *)接收.u.p;
        char *文本 = utf16到utf8(串->data, 串->len);
        char *起 = 文本; while (*起 == ' ' || *起 == '\t' || *起 == '\n') 起++;
        char *止 = 起 + strlen(起); while (止 > 起 && (止[-1] == ' ' || 止[-1] == '\t' || 止[-1] == '\n')) 止--;
        char 临时 = *止; *止 = 0;
        vm_value 结果 = vm_str(utf8到字符串(起));
        *止 = 临时; free(文本);
        return 结果;
    }
    if (strcmp(名, "长度") == 0) {
        vm_value 接收 = 节点->子1 ? vm_求值(机, 节点->子1) : vm_求值(机, 节点->子列表[0]);
        if (接收.kind == VM_V_NULL) { 抛运行时异常(机, "空指针异常", NULL); return vm_i32(0); }
        if (接收.kind == VM_V_STR) return vm_i32(((cjk_string *)接收.u.p)->len);
        return vm_i32(0);
    }
    if (strcmp(名, "数组复制") == 0) {
        vm_value 实参[8];
        for (int i = 0; i < 节点->子数 && i < 8; i++) 实参[i] = vm_求值(机, 节点->子列表[i]);
        vm_array *源 = (vm_array *)实参[0].u.p;
        vm_array *目标 = (vm_array *)实参[2].u.p;
        int 源起 = vm_到整数(机, 实参[1]), 目标起 = vm_到整数(机, 实参[3]), 数 = vm_到整数(机, 实参[4]);
        for (int i = 0; i < 数; i++) 目标->值[目标起 + i] = 源->值[源起 + i];
        return vm_null();
    }
    if (strcmp(名, "平方根") == 0) return vm_f64(sqrt(vm_到双浮点(机, vm_求值(机, 节点->子列表[0]))));
    if (strcmp(名, "绝对值") == 0) {
        vm_value 值 = vm_求值(机, 节点->子列表[0]);
        return 值.kind == VM_V_F64 ? vm_f64(fabs(值.u.d)) : vm_i32((int32_t)abs(vm_到整数(机, 值)));
    }
    if (strcmp(名, "整数解析") == 0) {
        char *文本 = vm_到文本(机, vm_求值(机, 节点->子列表[0]));
        int64_t 值 = strtoll(文本, NULL, 10);
        free(文本); return vm_i32((int32_t)值);
    }
    if (strcmp(名, "双浮点解析") == 0) {
        char *文本 = vm_到文本(机, vm_求值(机, 节点->子列表[0]));
        double 值 = strtod(文本, NULL);
        free(文本); return vm_f64(值);
    }

    /* ---------- M24 阶段3：批量内建（容器/字符串/静态） ---------- */

    /* 接收者约定：成员调用在 子1；静态/内建调用把接收者放在 子列表[0]。 */
    #define 接收或首参() (节点->子1 ? vm_求值(机, 节点->子1) : (节点->子数 > 0 ? vm_求值(机, 节点->子列表[0]) : vm_null()))
    #define 参数起() 0   /* 实参恒从子列表[0] 起：子1 是接收者（如有），不占实参位 */
    #define 实参(i) (vm_求值(机, 节点->子列表[(i) + 参数起()]))

    /* --- 清单 --- */
    if (strcmp(名, "清单从") == 0 || strcmp(名, "新建清单") == 0) {
        cjk_value 项[256]; int 数 = 0;
        for (int i = 0; i < 节点->子数 && 数 < 256; i++) 项[数++] = vm_转cjk(vm_求值(机, 节点->子列表[i]));
        return vm_ref(VM_V_LIST, cjk_list_from(数, 项));
    }
    if (strcmp(名, "清单加入") == 0 || strcmp(名, "加入") == 0) {
        vm_value 容 = 接收或首参();
        vm_value 项 = 实参(0);
        if (容.kind != VM_V_LIST && 容.kind != VM_V_SET) return vm_bool(0);
        cjk_list_add((cjk_object *)容.u.p, vm_转cjk(项));
        return vm_bool(1);
    }
    if (strcmp(名, "清单取出") == 0 || strcmp(名, "取出") == 0) {
        vm_value 容 = 接收或首参();
        int 下标 = vm_到整数(机, 实参(0));
        return vm_从cjk(cjk_list_get((cjk_object *)容.u.p, 下标, 机->当前行));
    }
    if (strcmp(名, "清单设定") == 0) {
        vm_value 容 = 接收或首参();
        int 下标 = vm_到整数(机, 实参(0));
        return vm_从cjk(cjk_list_set((cjk_object *)容.u.p, 下标, vm_转cjk(实参(1)), 机->当前行));
    }
    if (strcmp(名, "清单元素数") == 0 || strcmp(名, "元素数") == 0) {
        vm_value 容 = 接收或首参();
        if (容.kind == VM_V_STR) return vm_i32(((cjk_string *)容.u.p)->len);
        return vm_i32(cjk_list_size((cjk_object *)容.u.p));
    }
    if (strcmp(名, "清单是空") == 0 || strcmp(名, "是空") == 0) {
        vm_value 容 = 接收或首参();
        if (容.kind == VM_V_STR) return vm_bool(((cjk_string *)容.u.p)->len == 0);
        if (容.kind == VM_V_NULL) return vm_bool(1);
        return vm_bool(cjk_list_is_empty((cjk_object *)容.u.p));
    }
    if (strcmp(名, "清单清空") == 0 || strcmp(名, "清空") == 0) {
        cjk_list_clear((cjk_object *)接收或首参().u.p);
        return vm_null();
    }
    if (strcmp(名, "清单含有") == 0 || strcmp(名, "含有") == 0) {
        vm_value 容 = 接收或首参();
        /* 「含有」是共享糖：文本走字符串分支，清单/集才在此处理。 */
        if (容.kind == VM_V_STR || 容.kind == VM_V_NULL) {
            if (容.kind == VM_V_NULL) return vm_bool(0);
            char *甲 = utf16到utf8(((cjk_string *)容.u.p)->data, ((cjk_string *)容.u.p)->len);
            char *乙 = vm_到文本(机, 实参(0));
            int 果 = strstr(甲, 乙) != NULL;
            free(甲); free(乙); return vm_bool(果);
        }
        if (容.kind != VM_V_LIST && 容.kind != VM_V_SET) return vm_bool(0);
        return vm_bool(cjk_list_contains((cjk_object *)容.u.p, vm_转cjk(实参(0))));
    }
    if (strcmp(名, "清单找下标") == 0 || strcmp(名, "找下标") == 0) {
        vm_value 容 = 接收或首参();
        return vm_i32(cjk_list_index_of((cjk_object *)容.u.p, vm_转cjk(实参(0))));
    }
    if (strcmp(名, "清单移除值") == 0) {
        return vm_bool(cjk_list_remove_value((cjk_object *)接收或首参().u.p, vm_转cjk(实参(0))));
    }
    if (strcmp(名, "清单移除下标") == 0 || strcmp(名, "移除") == 0) {
        return vm_从cjk(cjk_list_remove_at((cjk_object *)接收或首参().u.p, vm_到整数(机, 实参(0)), 机->当前行));
    }

    /* --- 字典 --- */
    if (strcmp(名, "新建字典") == 0 || strcmp(名, "字典从") == 0) {
        cjk_value 项[512]; int 数 = 0;
        for (int i = 0; i < 节点->子数 && 数 < 512; i++) 项[数++] = vm_转cjk(vm_求值(机, 节点->子列表[i]));
        return vm_ref(VM_V_MAP, cjk_map_from(数 / 2, 项));
    }
    if (strcmp(名, "字典放入") == 0 || strcmp(名, "放入") == 0) {
        vm_value 容 = 接收或首参();
        return vm_从cjk(cjk_map_put((cjk_object *)容.u.p, vm_转cjk(实参(0)), vm_转cjk(实参(1))));
    }
    if (strcmp(名, "字典取出") == 0) {
        vm_value 容 = 接收或首参();
        return vm_从cjk(cjk_map_get((cjk_object *)容.u.p, vm_转cjk(实参(0))));
    }
    if (strcmp(名, "字典取出或") == 0 || strcmp(名, "取出或") == 0) {
        vm_value 容 = 接收或首参();
        return vm_从cjk(cjk_map_get_or((cjk_object *)容.u.p, vm_转cjk(实参(0)), vm_转cjk(实参(1))));
    }
    if (strcmp(名, "字典含键") == 0 || strcmp(名, "含键") == 0) {
        return vm_bool(cjk_map_contains_key((cjk_object *)接收或首参().u.p, vm_转cjk(实参(0))));
    }
    if (strcmp(名, "字典移除") == 0) {
        cjk_value 键 = vm_转cjk(实参(0));
        vm_value 容 = 接收或首参();
        cjk_value 旧 = cjk_map_get((cjk_object *)容.u.p, 键);
        cjk_map_remove((cjk_object *)容.u.p, 键);
        return vm_从cjk(旧);
    }
    if (strcmp(名, "字典键集合") == 0 || strcmp(名, "键集合") == 0) {
        return vm_ref(VM_V_SET, cjk_map_keys((cjk_object *)接收或首参().u.p));
    }
    if (strcmp(名, "字典值集合") == 0 || strcmp(名, "值集合") == 0) {
        return vm_ref(VM_V_SET, cjk_map_values((cjk_object *)接收或首参().u.p));
    }

    /* --- 字符串 --- */
    if (strcmp(名, "转大写") == 0 || strcmp(名, "转小写") == 0) {
        vm_value 接 = 接收或首参();
        if (接.kind != VM_V_STR) return 接;
        cjk_string *串 = (cjk_string *)接.u.p;
        cjk_string *果 = strcmp(名, "转大写") == 0 ? cjk_str_upper(串) : cjk_str_lower(串);
        return vm_str(果);
    }
    if (strcmp(名, "字符串拼接") == 0 || strcmp(名, "拼接") == 0) {
        vm_value 第二 = 实参(1);
        /* 字符串.拼接(分隔符, 数组) = String.join：按分隔符连接数组元素。 */
        if (strcmp(名, "字符串拼接") == 0 && 第二.kind == VM_V_ARRAY) {
            char *分隔 = vm_到文本(机, 实参(0));
            vm_array *数组 = (vm_array *)第二.u.p;
            size_t 容量 = 1;
            char **段 = (char **)calloc((size_t)(数组->长度 > 0 ? 数组->长度 : 1), sizeof(char *));
            for (int i = 0; i < 数组->长度; i++) { 段[i] = vm_到文本(机, 数组->值[i]); 容量 += strlen(段[i]) + strlen(分隔); }
            char *合 = (char *)calloc(容量 + 1, 1);
            for (int i = 0; i < 数组->长度; i++) {
                if (i > 0) strcat(合, 分隔);
                strcat(合, 段[i]); free(段[i]);
            }
            free(段); free(分隔);
            vm_value 果 = vm_str(utf8到字符串(合));
            free(合); return 果;
        }
        char *甲 = vm_到文本(机, 实参(0));
        char *乙 = vm_到文本(机, 第二);
        size_t 长 = strlen(甲) + strlen(乙) + 1;
        char *合 = (char *)malloc(长);
        strcpy(合, 甲); strcat(合, 乙);
        vm_value 果 = vm_str(utf8到字符串(合));
        free(甲); free(乙); free(合);
        return 果;
    }
    if (strcmp(名, "取子串") == 0) {
        vm_value 接 = 接收或首参();
        if (接.kind != VM_V_STR) return vm_str(utf8到字符串(""));
        int 起 = vm_到整数(机, 实参(0));
        int 止 = 节点->子数 > (参数起() + 1) ? vm_到整数(机, 实参(1)) : ((cjk_string *)接.u.p)->len;
        return vm_str(cjk_str_substring((cjk_string *)接.u.p, 起, 止, 机->当前行));
    }
    if (strcmp(名, "取字符") == 0) {
        vm_value 接 = 接收或首参();
        if (接.kind == VM_V_STR) return vm_char(cjk_str_char_at((cjk_string *)接.u.p, vm_到整数(机, 实参(0)), 机->当前行));
        if (接.kind == VM_V_ARRAY) {
            vm_array *数 = (vm_array *)接.u.p;
            int i = vm_到整数(机, 实参(0));
            return (i >= 0 && i < 数->长度) ? 数->值[i] : vm_null();
        }
        return vm_null();
    }
    if (strcmp(名, "以开头") == 0 || strcmp(名, "以结尾") == 0 || strcmp(名, "含有") == 0) {
        char *甲 = vm_到文本(机, 接收或首参());
        char *乙 = vm_到文本(机, 实参(0));
        int 果 = strcmp(名, "以开头") == 0 ? (strncmp(甲, 乙, strlen(乙)) == 0)
                : strcmp(名, "以结尾") == 0 ? (strlen(甲) >= strlen(乙) && strcmp(甲 + strlen(甲) - strlen(乙), 乙) == 0)
                : (strstr(甲, 乙) != NULL);
        free(甲); free(乙);
        return vm_bool(果);
    }
    if (strcmp(名, "复读") == 0) {
        char *甲 = vm_到文本(机, 接收或首参());
        int 次 = vm_到整数(机, 实参(0));
        size_t 长 = strlen(甲) * (size_t)(次 > 0 ? 次 : 0) + 1;
        char *合 = (char *)malloc(长); 合[0] = 0;
        for (int i = 0; i < 次; i++) strcat(合, 甲);
        vm_value 果 = vm_str(utf8到字符串(合));
        free(甲); free(合);
        return 果;
    }
    if (strcmp(名, "替换") == 0) {
        /* Java String.replace 替换全部出现；此前只替换首处，导致
         * 路径规范化 "\\"→"/" 只改第一个分隔符，两代字节码源路径不一致。 */
        char *原 = vm_到文本(机, 接收或首参());
        char *旧 = vm_到文本(机, 实参(0));
        char *新 = vm_到文本(机, 实参(1));
        vm_value 果;
        if (!*旧) {
            果 = vm_str(utf8到字符串(原));
        } else {
            size_t 容量 = strlen(原) + 1;
            size_t 旧长 = strlen(旧), 新长 = strlen(新);
            char *合 = (char *)malloc(容量);
            strcpy(合, 原);
            char *扫 = 合;
            while ((扫 = strstr(扫, 旧)) != NULL) {
                size_t 前 = (size_t)(扫 - 合);
                size_t 余 = strlen(扫 + 旧长);
                size_t 需 = 前 + 新长 + 余 + 1;
                if (需 > 容量) {
                    size_t 偏 = (size_t)(扫 - 合);
                    合 = (char *)realloc(合, 需);
                    容量 = 需;
                    扫 = 合 + 偏;
                }
                memmove(合 + 前 + 新长, 合 + 前 + 旧长, 余 + 1);
                memcpy(合 + 前, 新, 新长);
                扫 += 新长;
            }
            果 = vm_str(utf8到字符串(合));
            free(合);
        }
        free(原); free(旧); free(新);
        return 果;
    }
    if (strcmp(名, "拆分") == 0) {
        vm_value 接 = 接收或首参();
        char *分 = vm_到文本(机, 实参(0));
        cjk_string *分隔 = utf8到字符串(分);
        cjk_array *段 = cjk_str_split((cjk_string *)接.u.p, 分隔, 机->当前行);
        free(分);
        vm_array *数 = (vm_array *)vm_分配(sizeof(vm_array));
        数->长度 = 段->len;
        数->元素类型 = VM_B_文本;
        数->值 = (vm_value *)vm_分配((size_t)(数->长度 > 0 ? 数->长度 : 1) * sizeof(vm_value));
        cjk_string **段数据 = (cjk_string **)段->data;
        for (int i = 0; i < 数->长度; i++) 数->值[i] = vm_str(段数据[i]);
        return vm_ref(VM_V_ARRAY, 数);
    }

    /* --- 静态/工具 --- */
    if (strcmp(名, "圆周率") == 0) return vm_f64(3.14159265358979323846);
    if (strcmp(名, "自然常数") == 0) return vm_f64(2.71828182845904523536);
    if (strcmp(名, "程序参数") == 0) {
        /* 运行时的 cjk_program_args 在 Windows 上直接读系统命令行（忽略 cjk_set_args），
         * 且元素是 cjk_string* 而非 cjk_value；VM 用自己的参数存储，避免污染原生产线。 */
        vm_array *结果 = (vm_array *)vm_分配(sizeof(vm_array));
        结果->长度 = vm_参数数;
        结果->元素类型 = VM_V_STR;
        结果->值 = (vm_value *)vm_分配((size_t)(vm_参数数 > 0 ? vm_参数数 : 1) * sizeof(vm_value));
        for (int i = 0; i < vm_参数数; i++) {
            结果->值[i] = vm_str(vm_参数表[i]);
        }
        return vm_ref(VM_V_ARRAY, 结果);
    }
    if (strcmp(名, "值相等") == 0) {
        cjk_value a = vm_转cjk(实参(0)), b = vm_转cjk(实参(1));
        return vm_bool(cjk_value_equal(a, b));
    }
    if (strcmp(名, "相等") == 0) {
        /* 字符串.相等：接收者(子1) 为左值，实参0 为右值；均为文本按值比较。 */
        vm_value 左 = 节点->子1 ? vm_求值(机, 节点->子1) : 实参(0);
        vm_value 右 = 节点->子1 ? 实参(0) : 实参(1);
        char *甲 = vm_到文本(机, 左), *乙 = vm_到文本(机, 右);
        int 果 = (strcmp(甲, 乙) == 0);
        free(甲); free(乙);
        return vm_bool(果);
    }
    if (strcmp(名, "异常取消息") == 0) {
        /* 接收者是异常对象（VMD_内建 无子1 时取首参），读「消息」字段。 */
        vm_value 接 = 接收或首参();
        if (接.kind == VM_V_OBJ) return 读字段(接, "消息");
        return vm_null();
    }
    if (strcmp(名, "值哈希码") == 0) return vm_i32(cjk_value_hash(vm_转cjk(实参(0))));
    if (strcmp(名, "包装比较") == 0) {
        /* Java：左=接收者(子1)，右=实参0；VMD_静态 时接收者在子列表[0]，实参在[1]。 */
        if (节点->子数 < 1) return vm_i32(0);
        vm_value 左 = vm_求值(机, 节点->子1 ? 节点->子1 : 节点->子列表[0]);
        int 右下标 = 节点->子1 ? 0 : 1;
        if (右下标 >= 节点->子数) 右下标 = 0;
        vm_value 右 = vm_求值(机, 节点->子列表[右下标]);
        return vm_i32(cjk_value_compare(vm_转cjk(左), vm_转cjk(右)));
    }
    if (strcmp(名, "比较") == 0) {
        return vm_i32(cjk_value_compare(vm_转cjk(实参(0)), vm_转cjk(实参(1))));
    }
    /* --- 集 / 构建器 / 路径 / 文件 / 流 / 数学 --- */
    if (strcmp(名, "集元素数") == 0 || strcmp(名, "集从") == 0) {
        vm_value 容 = 接收或首参();
        if (容.kind == VM_V_SET) return vm_i32(cjk_set_size((cjk_object *)容.u.p));
        if (strcmp(名, "集从") == 0) {
            cjk_value 项[256]; int 数 = 0;
            for (int i = 0; i < 节点->子数 && 数 < 256; i++) 项[数++] = vm_转cjk(vm_求值(机, 节点->子列表[i]));
            return vm_ref(VM_V_SET, cjk_set_from(数, 项));
        }
        return vm_i32(0);
    }
    if (strcmp(名, "集含有") == 0) {
        return vm_bool(cjk_set_contains((cjk_object *)接收或首参().u.p, vm_转cjk(实参(0))));
    }
    if (strcmp(名, "集取出") == 0) {
        return vm_从cjk(cjk_set_get((cjk_object *)接收或首参().u.p, vm_到整数(机, 实参(0)), 机->当前行));
    }
    if (strcmp(名, "清单流") == 0 || strcmp(名, "集流") == 0 || strcmp(名, "映射流") == 0) {
        vm_value 容 = 接收或首参();
        if (容.kind == VM_V_LIST || 容.kind == VM_V_SET || 容.kind == VM_V_MAP)
            return 流从清单(机, 容, 容.kind);
        /* 已经是 VM 流：直接返回 */
        if (容.kind == VM_V_STREAM) return 容;
        return vm_null();
    }
    if (strcmp(名, "随机") == 0) {
        /* 算术.随机() = Math.random()：无参，返回 [0,1) 双浮点。 */
        return vm_f64((double)rand() / ((double)RAND_MAX + 1.0));
    }
    if (strcmp(名, "新建构建器") == 0) return vm_ref(VM_V_BUILDER, cjk_builder_new());
    if (strcmp(名, "新建集") == 0 || strcmp(名, "散列集") == 0)
        return vm_ref(VM_V_SET, cjk_set_new());
    if (strcmp(名, "字典元素数") == 0) {
        vm_value 容 = 接收或首参();
        return vm_i32(容.kind == VM_V_MAP ? cjk_map_size((cjk_object *)容.u.p) : 0);
    }
    if (strcmp(名, "字典清空") == 0) {
        vm_value 容 = 接收或首参();
        if (容.kind == VM_V_MAP) cjk_map_clear((cjk_object *)容.u.p);
        return vm_null();
    }
    if (strcmp(名, "构建器长度") == 0) {
        vm_value 容 = 接收或首参();
        return vm_i32(容.kind == VM_V_BUILDER ? cjk_builder_len((cjk_object *)容.u.p) : 0);
    }
    if (strcmp(名, "构建器清空") == 0) {
        vm_value 容 = 接收或首参();
        if (容.kind == VM_V_BUILDER) cjk_builder_clear((cjk_object *)容.u.p);
        return vm_null();
    }
    if (strcmp(名, "打乱") == 0) {
        vm_value 容 = 接收或首参();
        if (容.kind == VM_V_LIST) cjk_list_shuffle((cjk_object *)容.u.p);
        return vm_null();
    }
    if (strcmp(名, "是整数") == 0) {
        vm_value 串 = 接收或首参();
        char *文 = vm_到文本(机, 串);
        int 果 = cjk_str_is_integer(utf8到字符串(文));
        free(文);
        return vm_bool(果 != 0);
    }
    if (strcmp(名, "集加入") == 0 || strcmp(名, "集添加") == 0) {
        cjk_set_add((cjk_object *)接收或首参().u.p, vm_转cjk(实参(0)));
        return vm_null();
    }
    if (strcmp(名, "集移除") == 0) {
        cjk_set_remove((cjk_object *)接收或首参().u.p, vm_转cjk(实参(0)));
        return vm_null();
    }
    if (strcmp(名, "集清空") == 0) {
        cjk_set_clear((cjk_object *)接收或首参().u.p);
        return vm_null();
    }
    if (strcmp(名, "构建器追加") == 0 || strcmp(名, "追加") == 0) {
        vm_value 容 = 接收或首参();
        if (容.kind == VM_V_BUILDER) {
            cjk_builder_append((cjk_object *)容.u.p, vm_转cjk(实参(0)));
            return 容;
        }
        return vm_null();
    }
    if (strcmp(名, "构建器转文本") == 0 || strcmp(名, "转文本") == 0) {
        vm_value 容 = 接收或首参();
        if (容.kind == VM_V_BUILDER) {
            cjk_string *串 = cjk_builder_to_string((cjk_object *)容.u.p);
            return vm_str(串);
        }
        char *文本 = vm_到文本(机, 容);
        vm_value 果 = vm_str(utf8到字符串(文本));
        free(文本); return 果;
    }
    if (strcmp(名, "路径取") == 0) {
        cjk_string *段[64]; int 数 = 0;
        for (int i = 0; i < 节点->子数 && 数 < 64; i++) {
            char *文本 = vm_到文本(机, vm_求值(机, 节点->子列表[i]));
            段[数++] = utf8到字符串(文本);
            free(文本);
        }
        return vm_ref(VM_V_PATH, cjk_path_of(数, 段));
    }
    if (strcmp(名, "路径转文本") == 0) {
        cjk_string *串 = cjk_path_to_string((cjk_object *)接收或首参().u.p);
        return vm_str(串);
    }
    if (strcmp(名, "路径上级") == 0) {
        cjk_object *父 = cjk_path_parent((cjk_object *)接收或首参().u.p);
        return 父 ? vm_ref(VM_V_PATH, 父) : vm_null();
    }
    if (strcmp(名, "路径绝对") == 0) return vm_ref(VM_V_PATH, cjk_path_absolute((cjk_object *)接收或首参().u.p));
    if (strcmp(名, "路径文件名") == 0) {
        cjk_string *串 = cjk_path_file_name((cjk_object *)接收或首参().u.p);
        return 串 ? vm_str(串) : vm_null();
    }
    if (strcmp(名, "文件读文本") == 0) {
        vm_value 径 = 接收或首参();
        cjk_string *串 = cjk_files_read_text((cjk_object *)径.u.p, 机->当前行);
        return vm_str(串);
    }
    if (strcmp(名, "文件写文本") == 0 || strcmp(名, "标准文件写文本") == 0) {
        vm_value 径 = 实参(0);
        char *文本 = vm_到文本(机, 实参(1));
        cjk_string *串 = utf8到字符串(文本);
        free(文本);
        cjk_object *果 = cjk_files_write_text((cjk_object *)径.u.p, 串, 机->当前行);
        return vm_ref(VM_V_PATH, 果);
    }
    if (strcmp(名, "文件存在") == 0) return vm_bool(cjk_files_exists((cjk_object *)接收或首参().u.p));
    if (strcmp(名, "文件建目录") == 0) {
        return vm_ref(VM_V_PATH, cjk_files_create_directories((cjk_object *)接收或首参().u.p, 机->当前行));
    }
    if (strcmp(名, "文件读行") == 0) {
        cjk_object *行 = cjk_files_read_all_lines((cjk_object *)接收或首参().u.p, 机->当前行);
        return vm_ref(VM_V_LIST, 行);
    }
    if (strcmp(名, "幂") == 0) {
        double 底 = vm_到双浮点(机, 实参(0));
        double 指 = vm_到双浮点(机, 实参(1));
        return vm_f64(pow(底, 指));
    }
    if (strcmp(名, "流过滤") == 0 || strcmp(名, "流变换") == 0 || strcmp(名, "流遍历") == 0) {
        vm_value 流 = 接收或首参();
        if (流.kind != VM_V_STREAM) return 流;
        vm_array *源 = (vm_array *)流.u.p;
        vm_value 函数 = 实参(0);
        int 是过滤 = strcmp(名, "流过滤") == 0;
        int 是遍历 = strcmp(名, "流遍历") == 0;
        vm_array *果 = (vm_array *)vm_分配(sizeof(vm_array));
        果->元素类型 = 源->元素类型;
        果->值 = (vm_value *)vm_分配((size_t)(源->长度 > 0 ? 源->长度 : 1) * sizeof(vm_value));
        int 数 = 0;
        for (int i = 0; i < 源->长度; i++) {
            vm_value 一[1] = { 源->值[i] };
            vm_value 调 = 调用函数对象(机, 函数, 一, 1);
            if (机->信号) return vm_null();
            if (是遍历) continue;
            if (是过滤) { if (vm_真值(机, 调)) 果->值[数++] = 源->值[i]; }
            else 果->值[数++] = 调;
        }
        果->长度 = 是遍历 ? 0 : 数;
        return vm_ref(VM_V_STREAM, 果);
    }
    if (strcmp(名, "流收集清单") == 0) {
        vm_value 流 = 接收或首参();
        return 流.kind == VM_V_STREAM ? 流收清单(流) : 流;
    }
    if (strcmp(名, "流收集集") == 0) {
        vm_value 流 = 接收或首参();
        if (流.kind != VM_V_STREAM) return 流;
        vm_array *数组 = (vm_array *)流.u.p;
        cjk_value *项 = (cjk_value *)calloc((size_t)(数组->长度 > 0 ? 数组->长度 : 1), sizeof(cjk_value));
        int 数 = 0;
        for (int i = 0; i < 数组->长度; i++) {
            int 重复 = 0;
            for (int j = 0; j < 数; j++) if (cjk_value_equal(项[j], vm_转cjk(数组->值[i]))) { 重复 = 1; break; }
            if (!重复) 项[数++] = vm_转cjk(数组->值[i]);
        }
        cjk_object *果 = cjk_set_from(数, 项); free(项);
        return vm_ref(VM_V_SET, 果);
    }
    if (strcmp(名, "流收集拼接") == 0) {
        vm_value 流 = 接收或首参();
        if (流.kind != VM_V_STREAM) return vm_str(utf8到字符串(""));
        vm_array *数组 = (vm_array *)流.u.p;
        /* 实参0 是收集器对象（收集器.拼接("、")），读其「分隔」字段；无则空串。 */
        char *分隔 = strdup("");
        if (节点->子数 > 0) {
            vm_value 收 = 实参(0);
            if (收.kind == VM_V_STR) { free(分隔); 分隔 = vm_到文本(机, 收); }
            else if (收.kind == VM_V_OBJ) {
                vm_value 分 = 读字段(收, "分隔");
                if (分.kind == VM_V_STR) { free(分隔); 分隔 = vm_到文本(机, 分); }
            } else if (收.kind == VM_V_REF || 收.kind == VM_V_STREAM) {
                /* 收集器.拼接 返回 cjk_object*，用运行时 API 取分隔符 */
                cjk_string *串 = cjk_collector_separator((cjk_object *)收.u.p);
                if (串) { free(分隔); 分隔 = utf16到utf8(串->data, 串->len); }
            }
        }
        size_t 容量 = 1;
        char **段 = (char **)calloc((size_t)(数组->长度 > 0 ? 数组->长度 : 1), sizeof(char *));
        for (int i = 0; i < 数组->长度; i++) { 段[i] = vm_到文本(机, 数组->值[i]); 容量 += strlen(段[i]) + strlen(分隔); }
        char *合 = (char *)calloc(容量 + 1, 1);
        for (int i = 0; i < 数组->长度; i++) {
            if (i > 0) strcat(合, 分隔);
            strcat(合, 段[i]); free(段[i]);
        }
        free(段); free(分隔);
        vm_value 果 = vm_str(utf8到字符串(合)); free(合); return 果;
    }
    if (strcmp(名, "流找首个") == 0) {
        vm_value 流 = 接收或首参();
        if (流.kind != VM_V_STREAM) return vm_ref(VM_V_OPT, cjk_optional_empty());
        vm_array *数组 = (vm_array *)流.u.p;
        return vm_ref(VM_V_OPT, 数组->长度 > 0
                ? cjk_optional_of(vm_转cjk(数组->值[0])) : cjk_optional_empty());
    }
    if (strcmp(名, "流元素数") == 0) {
        vm_value 流 = 接收或首参();
        return vm_i32(流.kind == VM_V_STREAM ? ((vm_array *)流.u.p)->长度 : 0);
    }
    if (strcmp(名, "收集器清单") == 0) return vm_ref(VM_V_REF, cjk_collector_list());
    if (strcmp(名, "收集器拼接") == 0) {
        char *分隔 = vm_到文本(机, 实参(0));
        cjk_string *串 = utf8到字符串(分隔); free(分隔);
        return vm_ref(VM_V_REF, cjk_collector_join(串));
    }

    if (strcmp(名, "是空白") == 0) {
        char *文本 = vm_到文本(机, 接收或首参());
        int 空白 = 1;
        for (char *p = 文本; *p; p++) if (!isspace((unsigned char)*p)) { 空白 = 0; break; }
        free(文本); return vm_bool(空白);
    }
    if (strcmp(名, "最大值") == 0 || strcmp(名, "最小值") == 0) {
        cjk_value a = vm_转cjk(实参(0)), b = vm_转cjk(实参(1));
        int 大 = cjk_value_compare(a, b) > 0;
        vm_value 胜 = strcmp(名, "最大值") == 0 ? (大 ? 实参(0) : 实参(1))
                                                : (大 ? 实参(1) : 实参(0));
        return 胜;
    }
    if (strcmp(名, "清单整理") == 0 || strcmp(名, "集合排序") == 0 || strcmp(名, "整理") == 0) {
        vm_value 容 = 接收或首参();
        if (容.kind != VM_V_LIST) return vm_null();
        cjk_object *表 = (cjk_object *)容.u.p;
        int 长 = cjk_list_size(表);

        /* 自定义比较器：实参(0) 为比较器对象（VM_V_STREAM 包 vm_array），调函数对象比较。 */
        vm_value 比较器 = 节点->子数 > 0 ? 实参(0) : vm_null();
        if (比较器.kind == VM_V_STREAM && 比较器.u.p) {
            vm_array *包 = (vm_array *)比较器.u.p;
            vm_value 函 = 包->值[0];
            int 反序 = 包->长度 >= 2;
            /* 取出元素到 vm_value 数组 */
            vm_value *元 = (vm_value *)vm_分配((size_t)(长 > 0 ? 长 : 1) * sizeof(vm_value));
            for (int i = 0; i < 长; i++) 元[i] = vm_从cjk(cjk_list_get(表, i, 机->当前行));
            /* 冒泡排序：比较函数返回提取的键，按键值大小排列 */
            for (int i = 0; i < 长; i++) {
                for (int j = i + 1; j < 长; j++) {
                    vm_value 甲[1] = { 元[i] }, 乙[1] = { 元[j] };
                    vm_value 键甲 = 调用函数对象(机, 函, 甲, 1);
                    if (机->信号) return vm_null();
                    vm_value 键乙 = 调用函数对象(机, 函, 乙, 1);
                    if (机->信号) return vm_null();
                    int 大 = cjk_value_compare(vm_转cjk(键甲), vm_转cjk(键乙)) > 0;
                    if (反序) 大 = !大 && cjk_value_compare(vm_转cjk(键甲), vm_转cjk(键乙)) != 0;
                    if (大) { vm_value 临 = 元[i]; 元[i] = 元[j]; 元[j] = 临; }
                }
            }
            for (int i = 0; i < 长; i++) cjk_list_set(表, i, vm_转cjk(元[i]), 机->当前行);
            return vm_null();
        }
        /* 无比较器：自然排序 */
        if (节点->子数 == 0) cjk_list_sort(表);
        return vm_null();
    }
    if (strcmp(名, "流收集清单") == 0) {
        cjk_value 项 = vm_转cjk(接收或首参());
        cjk_value 一[1] = { 项 };
        (void)一;
        return 接收或首参();
    }
    /* --- 可选值 --- */
    if (strcmp(名, "可选值空") == 0) return vm_ref(VM_V_OPT, cjk_optional_empty());
    if (strcmp(名, "可选值装入") == 0 || strcmp(名, "可选值of") == 0)
        return vm_ref(VM_V_OPT, cjk_optional_of(vm_转cjk(实参(0))));
    if (strcmp(名, "可选值或") == 0) {
        vm_value 接 = 接收或首参();
        if (接.kind != VM_V_OPT) return 实参(0);
        return vm_从cjk(cjk_optional_or((cjk_object *)接.u.p, vm_转cjk(实参(0))));
    }
    if (strcmp(名, "可选值是空") == 0 || strcmp(名, "可选值存在") == 0) {
        vm_value 接 = 接收或首参();
        if (接.kind != VM_V_OPT) return vm_bool(strcmp(名, "可选值是空") == 0);
        int 空 = cjk_optional_is_empty((cjk_object *)接.u.p);
        return vm_bool(strcmp(名, "可选值是空") == 0 ? 空 : !空);
    }
    if (strcmp(名, "可选值取出") == 0) {
        vm_value 接 = 接收或首参();
        return 接.kind == VM_V_OPT
            ? vm_从cjk(cjk_optional_get((cjk_object *)接.u.p, 机->当前行)) : vm_null();
    }
    if (strcmp(名, "可选值存在时") == 0) {
        vm_value 接 = 接收或首参();
        if (接.kind != VM_V_OPT || cjk_optional_is_empty((cjk_object *)接.u.p)) return vm_null();
        vm_value 值 = vm_从cjk(cjk_optional_get((cjk_object *)接.u.p, 机->当前行));
        vm_value 一[1] = { 值 };
        return 调用函数对象(机, 实参(0), 一, 1);
    }

    /* --- 字典遍历（键值两参 λ） --- */
    if (strcmp(名, "字典遍历") == 0 || strcmp(名, "遍历") == 0) {
        vm_value 容 = 接收或首参();
        if (容.kind != VM_V_MAP) return vm_null();
        cjk_object *图 = (cjk_object *)容.u.p;
        int 长 = cjk_map_size(图);
        cjk_object *键集 = cjk_map_keys(图);
        vm_value 函数 = 实参(0);
        for (int i = 0; i < 长; i++) {
            vm_value 键 = vm_从cjk(cjk_set_get(键集, i, 机->当前行));
            vm_value 值 = vm_从cjk(cjk_map_get(图, vm_转cjk(键)));
            vm_value 两[2] = { 键, 值 };
            (void)调用函数对象(机, 函数, 两, 2);
            if (机->信号) return vm_null();
        }
        return vm_null();
    }

    /* --- 比较器：按整数(函数对象) → VM 内比较器对象（u.p=vm_array[函数]） --- */
    if (strcmp(名, "比较器按整数") == 0 || strcmp(名, "按整数") == 0) {
        vm_array *包 = (vm_array *)vm_分配(sizeof(vm_array));
        包->长度 = 1; 包->元素类型 = VM_B_整数;
        包->值 = (vm_value *)vm_分配(sizeof(vm_value));
        包->值[0] = 实参(0);
        return vm_ref(VM_V_STREAM, 包);  /* 借用 STREAM 标记承载比较器，语义由整理分支识别 */
    }
    if (strcmp(名, "比较器反序") == 0 || strcmp(名, "反序") == 0) {
        /* 反序：包成新数组，长度位标记反序（长度=2，值[1]=原比较器） */
        vm_value 接 = 接收或首参();
        vm_array *原 = (vm_array *)接.u.p;
        vm_array *包 = (vm_array *)vm_分配(sizeof(vm_array));
        包->长度 = 2; 包->元素类型 = VM_B_整数;
        包->值 = (vm_value *)vm_分配(2 * sizeof(vm_value));
        包->值[0] = 原->值[0]; 包->值[1] = 接;
        return vm_ref(VM_V_STREAM, 包);
    }

    if (strcmp(名, "整数值") == 0 || strcmp(名, "整数包装") == 0
        || strcmp(名, "长整数值") == 0 || strcmp(名, "双浮点值") == 0
        || strcmp(名, "布尔值") == 0 || strcmp(名, "浮点值") == 0) {
        int 起 = 节点->子1 ? 0 : 1;
        int 位 = 起 < 节点->子数 ? 起 : 0;
        if (位 >= 节点->子数 || !节点->子列表[位]) return vm_null();
        return vm_求值(机, 节点->子列表[位]);
    }

    /* ---------- M27 T04：标准库 10 类完整内建（第一批：纯计算 / 文本 / 时间 / JSON / 文件） ---------- */
    if (strcmp(名, "输出格式") == 0) {
        cjk_value *值们 = (cjk_value *)calloc((size_t)(节点->子数 > 0 ? 节点->子数 : 1), sizeof(cjk_value));
        for (int i = 0; i < 节点->子数; i++) 值们[i] = vm_转cjk(vm_求值(机, 节点->子列表[i]));
        cjk_output_format((cjk_string *)值们[0].u.p, 节点->子数 - 1, 值们 + 1, 机->当前行);
        free(值们);
        return vm_null();
    }
    if (strcmp(名, "文本是否为空") == 0 || strcmp(名, "文本是否空白") == 0) {
        vm_value 值 = 实参(0);
        if (值.kind != VM_V_STR) return vm_bool(1);
        cjk_string *串 = (cjk_string *)值.u.p;
        return vm_bool(strcmp(名, "文本是否为空") == 0
                ? cjk_str_is_null_or_empty(串) : cjk_str_is_null_or_blank(串));
    }
    if (strcmp(名, "文本去空白") == 0) {
        vm_value 值 = 实参(0);
        if (值.kind != VM_V_STR) return vm_str(utf8到字符串(""));
        return vm_str(cjk_str_strip((cjk_string *)值.u.p, 机->当前行));
    }
    if (strcmp(名, "文本连接") == 0) {
        cjk_value *值们 = (cjk_value *)calloc((size_t)(节点->子数 > 0 ? 节点->子数 : 1), sizeof(cjk_value));
        for (int i = 0; i < 节点->子数; i++) 值们[i] = vm_转cjk(vm_求值(机, 节点->子列表[i]));
        cjk_string *果 = cjk_str_join_values((cjk_string *)值们[0].u.p, 节点->子数 - 1, 值们 + 1);
        free(值们);
        return vm_str(果);
    }
    if (strcmp(名, "数值是整数") == 0) {
        vm_value 值 = 实参(0);
        if (值.kind != VM_V_STR) return vm_bool(0);
        return vm_bool(cjk_str_is_integer((cjk_string *)值.u.p) != 0);
    }
    if (strcmp(名, "数值随机整数1") == 0) {
        return vm_i32(cjk_random_int(vm_到整数(机, 实参(0)), 机->当前行));
    }
    if (strcmp(名, "数值随机整数2") == 0) {
        return vm_i32(cjk_random_range(vm_到整数(机, 实参(0)),
                vm_到整数(机, 实参(1)), 机->当前行));
    }
    if (strcmp(名, "集合填充") == 0) {
        vm_value 容 = 实参(0);
        if (容.kind == VM_V_LIST) cjk_list_fill((cjk_object *)容.u.p, vm_转cjk(实参(1)));
        return vm_null();
    }
    if (strcmp(名, "时间戳") == 0) return vm_i64(cjk_wall_millis());
    if (strcmp(名, "时间今天") == 0) return vm_ref(VM_V_REF, cjk_date_today());
    if (strcmp(名, "时间此刻") == 0) return vm_ref(VM_V_REF, cjk_datetime_now());
    if (strcmp(名, "时间格式化") == 0) {
        vm_value 时刻 = 实参(0), 模板 = 实参(1);
        if (时刻.kind != VM_V_REF || 模板.kind != VM_V_STR) return vm_str(utf8到字符串(""));
        return vm_str(cjk_datetime_format((cjk_object *)时刻.u.p, (cjk_string *)模板.u.p, 机->当前行));
    }
    if (strcmp(名, "时间相差天数") == 0) {
        vm_value 甲 = 实参(0), 乙 = 实参(1);
        if (甲.kind != VM_V_REF || 乙.kind != VM_V_REF) return vm_i64(0);
        return vm_i64(cjk_date_between((cjk_object *)甲.u.p, (cjk_object *)乙.u.p));
    }
    if (strcmp(名, "时间加天数") == 0) {
        vm_value 日期 = 实参(0);
        if (日期.kind != VM_V_REF) return vm_null();
        return vm_ref(VM_V_REF, cjk_date_plus_days((cjk_object *)日期.u.p, vm_到整数(机, 实参(1))));
    }
    if (strcmp(名, "数据转JSON") == 0 || strcmp(名, "数据转JSON美化") == 0) {
        int 美化 = strcmp(名, "数据转JSON美化") == 0;
        return vm_str(cjk_json_encode(vm_转cjk(实参(0)), 美化, 机->当前行));
    }
    if (strcmp(名, "文件大小") == 0) {
        vm_value 径 = 实参(0);
        return vm_i64(径.kind == VM_V_PATH ? cjk_files_size((cjk_object *)径.u.p, 机->当前行) : 0);
    }
    if (strcmp(名, "文件列举") == 0) {
        vm_value 径 = 实参(0);
        return 径.kind == VM_V_PATH
                ? vm_ref(VM_V_LIST, cjk_files_list((cjk_object *)径.u.p, 机->当前行)) : vm_null();
    }
    if (strcmp(名, "标准文件删除") == 0) {
        vm_value 径 = 实参(0);
        return vm_bool(径.kind == VM_V_PATH && cjk_files_delete_if_exists((cjk_object *)径.u.p, 机->当前行));
    }

    /* ---------- M27 T04 第二批：网络 HTTP / 日志 / 原始 socket ---------- */
    if (strcmp(名, "网络取文本") == 0) {
        vm_value 网址 = 实参(0);
        return vm_str(网址.kind == VM_V_STR
                ? cjk_http_get_text((cjk_string *)网址.u.p, 机->当前行) : utf8到字符串(""));
    }
    if (strcmp(名, "网络取状态码") == 0) {
        vm_value 网址 = 实参(0);
        return vm_i32(网址.kind == VM_V_STR ? cjk_http_status((cjk_string *)网址.u.p, 机->当前行) : 0);
    }
    if (strcmp(名, "网络取") == 0) {
        vm_value 网址 = 实参(0);
        return vm_ref(VM_V_REF, 网址.kind == VM_V_STR
                ? cjk_http_get((cjk_string *)网址.u.p, 机->当前行) : NULL);
    }
    if (strcmp(名, "网络下载到") == 0) {
        vm_value 网址 = 实参(0), 径 = 实参(1);
        if (网址.kind == VM_V_STR && 径.kind == VM_V_PATH) {
            cjk_http_download((cjk_string *)网址.u.p, (cjk_object *)径.u.p, 机->当前行);
        }
        return vm_null();
    }
    if (strcmp(名, "网络响应状态码") == 0 || strcmp(名, "网络响应状态") == 0) {
        vm_value 响应 = 接收或首参();
        return vm_i32(响应.u.p ? cjk_http_response_status((cjk_object *)响应.u.p) : 0);
    }
    if (strcmp(名, "网络响应正文") == 0) {
        vm_value 响应 = 接收或首参();
        return vm_str(响应.u.p ? cjk_http_response_body((cjk_object *)响应.u.p) : utf8到字符串(""));
    }
    if (strcmp(名, "网络连接") == 0) {
        vm_value 主机 = 实参(0), 端口 = 实参(1);
        if (主机.kind != VM_V_STR) { 抛运行时异常(机, "非法参数异常", "主机名必须是文本"); return vm_null(); }
        return vm_ref(VM_V_SOCKET, cjk_socket_connect((cjk_string *)主机.u.p,
                vm_到整数(机, 端口), 机->当前行));
    }
    if (strcmp(名, "网络发送") == 0) {
        vm_value 套 = 实参(0), 文本 = 实参(1);
        if (套.kind != VM_V_SOCKET) { 抛运行时异常(机, "空指针异常", "网络连接为空"); return vm_i32(0); }
        if (文本.kind != VM_V_STR) { 抛运行时异常(机, "非法参数异常", "发送内容必须是文本"); return vm_i32(0); }
        return vm_i32(cjk_socket_send((cjk_object *)套.u.p, (cjk_string *)文本.u.p, 机->当前行));
    }
    if (strcmp(名, "网络接收") == 0) {
        vm_value 套 = 实参(0), 上限 = 实参(1);
        if (套.kind != VM_V_SOCKET) { 抛运行时异常(机, "空指针异常", "网络连接为空"); return vm_str(utf8到字符串("")); }
        return vm_str(cjk_socket_recv((cjk_object *)套.u.p, vm_到整数(机, 上限), 机->当前行));
    }
    if (strcmp(名, "网络关闭") == 0) {
        vm_value 套 = 实参(0);
        if (套.kind == VM_V_SOCKET) cjk_socket_close((cjk_object *)套.u.p);
        return vm_null();
    }
    if (strcmp(名, "日志取") == 0 || strcmp(名, "日志控制台") == 0) {
        vm_value 名称 = 实参(0);
        cjk_string *串 = 名称.kind == VM_V_STR ? (cjk_string *)名称.u.p : utf8到字符串("");
        return vm_ref(VM_V_REF, strcmp(名, "日志取") == 0
                ? cjk_logger_get(串) : cjk_logger_console(串));
    }
    if (strcmp(名, "日志信息") == 0 || strcmp(名, "日志警告") == 0
            || strcmp(名, "日志错误") == 0 || strcmp(名, "日志调试") == 0) {
        int 级别 = strcmp(名, "日志调试") == 0 ? 1 : strcmp(名, "日志信息") == 0 ? 2
                : strcmp(名, "日志警告") == 0 ? 3 : 4;
        vm_value 器 = 实参(0), 消息 = 实参(1);
        cjk_logger_log(器.u.p ? (cjk_object *)器.u.p : NULL, 级别, vm_转cjk(消息), 机->当前行);
        return vm_null();
    }
    if (strcmp(名, "日志设置级别") == 0) {
        vm_value 器 = 实参(0), 级别 = 实参(1);
        if (级别.kind == VM_V_STR) cjk_logger_set_level_name((cjk_object *)器.u.p,
                (cjk_string *)级别.u.p, 机->当前行);
        else cjk_logger_set_level((cjk_object *)器.u.p, vm_到整数(机, 级别));
        return vm_null();
    }

    /* --- M27 真并行：并发 8 内建 --- */
    if (strcmp(名, "并发固定线程池") == 0) {
        return vm_池新建(机, (int)vm_到整数(机, 实参(0)));
    }
    if (strcmp(名, "并发单线程池") == 0) {
        return vm_池新建(机, 1);
    }
    if (strcmp(名, "并发执行") == 0 || strcmp(名, "并发提交") == 0) {
        vm_value 池值 = 实参(0), 函数 = 实参(1);
        if (池值.kind != VM_V_POOL || !池值.u.p) {
            fprintf(stderr, "运行错误：线程池为空。\n"); exit(1);
        }
        函数 = 还原对象(机, 函数);
        if (函数.kind != VM_V_OBJ || !函数.u.p) {
            fprintf(stderr, "运行错误：并发任务必须是带「调用」方法的 λ 或方法引用。\n");
            exit(1);
        }
        int 提交 = strcmp(名, "并发提交") == 0;
        vm_未来 *未来 = 提交 ? (vm_未来 *)vm_分配(sizeof(vm_未来)) : NULL;
        if (未来) {
            cjk_lock_init(&未来->锁);
            cjk_cond_init(&未来->条件);
            未来->完成 = 0;
            未来->结果 = vm_null();
        }
        vm_任务节点 *任务 = (vm_任务节点 *)vm_分配(sizeof(vm_任务节点));
        任务->函数 = 函数;
        任务->未来 = 未来;
        vm_池入队((vm_池 *)池值.u.p, 任务);
        return 提交 ? vm_ref(VM_V_FUTURE, 未来) : vm_null();
    }
    if (strcmp(名, "并发取结果") == 0) {
        vm_value 值为 = 实参(0);
        if (值为.kind != VM_V_FUTURE || !值为.u.p) {
            fprintf(stderr, "运行错误：未来为空。\n"); exit(1);
        }
        vm_未来 *未来 = (vm_未来 *)值为.u.p;
        cjk_lock_enter(&未来->锁);
        while (!未来->完成) cjk_cond_wait(&未来->条件, &未来->锁);
        vm_value 结果 = 未来->结果;
        cjk_lock_leave(&未来->锁);
        return 结果;
    }
    if (strcmp(名, "并发关闭") == 0) {
        vm_池关闭(实参(0));
        return vm_null();
    }
    if (strcmp(名, "并发休眠") == 0) {
        cjk_sleep(vm_到整数(机, 实参(0)));
        return vm_null();
    }
    if (strcmp(名, "并发当前线程名") == 0) {
        return vm_str(cjk_thread_name());
    }

    const char *显示名 = 节点->甲 ? 节点->甲 : 名;
    fprintf(stderr, "运行错误：VM 尚未实现内建「%s」。\n", 显示名);
    exit(1);
}

/* ---------- 方法调用 ---------- */

static vm_value 调用方法(vm_machine *机, vm_method *方法, vm_value 这, vm_value *实参, int 实参数) {
    /* M25 阶段C：中文异常栈影子帧（cjk_frame_*）。帧名用本函数栈缓冲，
       打印发生在出帧前，指针生命周期安全；帧表自带深度上限截断。 */
    char 帧名[512];
    const char *类名 = (方法->所属 && 方法->所属->名) ? 方法->所属->名 : "";
    snprintf(帧名, sizeof(帧名), "%s.%s", 类名, 方法->名 ? 方法->名 : "?");
    int 帧标记 = cjk_frame_mark();
    cjk_frame_push(帧名, 0);

    vm_帧 帧;
    memset(&帧, 0, sizeof(帧));
    帧.方法 = 方法;
    帧.这 = 这;
    vm_作用域 作用域;
    memset(&作用域, 0, sizeof(作用域));
    帧.作用域 = &作用域;
    帧.下一 = 机->帧栈顶;
    机->帧栈顶 = &帧;

    int 旧行 = 机->当前行;
    机->当前行 = 0;

    if (!方法->静态) 绑定(&帧, "这", 这);
    for (int i = 0; i < 方法->参数数 && i < 实参数; i++) {
        绑定(&帧, 方法->参数[i].名, vm_转换(机, 方法->参数[i].类型, 实参[i]));
    }
    执行语句(机, 方法->体);
    vm_value 结果 = (机->信号 == 1) ? 机->信号值 : vm_null();
    if (机->信号 == 1) 机->信号 = 0;
    /* M25 阶段C：顶层未捕获异常——先输出中文类名/消息与调用栈，再出帧。
       深层帧由异常信号自然传播，只在最外层（帧标记==0）打印一次，避免重复。 */
    if (机->信号 == 4 && 帧标记 == 0) {
        const char *异常类名 = (机->异常对象 && 机->异常对象->类 && 机->异常对象->类->名)
                ? 机->异常对象->类->名 : "异常";
        char *消息 = NULL;
        if (机->异常对象) {
            vm_value 消息值 = 读字段(vm_ref(VM_V_OBJ, 机->异常对象), "消息");
            if (消息值.kind != VM_V_NULL) 消息 = vm_到文本(机, 消息值);
        }
        fprintf(stderr, "未捕获异常：%s", 异常类名);
        if (消息 && *消息) fprintf(stderr, "：%s", 消息);
        fputc('\n', stderr);
        free(消息);
        cjk_frame_print();
    }
    cjk_frame_pop();
    机->当前行 = 旧行;
    机->帧栈顶 = 帧.下一;
    return 结果;
}

static vm_value 调用(vm_machine *机, vm_node *节点) {
    if (节点->数值 == VMD_内建) return 内建(机, 节点);
    vm_value 实参[128];
    int 数 = 节点->子数 < 128 ? 节点->子数 : 128;
    for (int i = 0; i < 数; i++) 实参[i] = vm_求值(机, 节点->子列表[i]);

    if (节点->数值 == VMD_静态) {
        vm_class *类 = 找类(机, 节点->甲);
        vm_method *方法 = 找方法分(类, 节点->乙, 实参, 数);
        if (!方法) {
            /* VMD_内建 已在开头处理；此处类名非空却找不到方法 → 内建类静态调用，
             * 仅当类名是已知内建类时才回退，否则按未实现报错（避免把类名当内建名）。 */
            if (!节点->甲 || 找类(机, 节点->甲)) {
                fprintf(stderr, "运行错误：类「%s」没有静态方法「%s」。\n",
                        节点->甲 ? 节点->甲 : "?", 节点->乙);
                exit(1);
            }
            return 内建(机, 节点);
        }
        return 调用方法(机, 方法, vm_null(), 实参, 数);
    }
    if (节点->数值 == VMD_构造器) {
        vm_value 接收 = 节点->子1 ? vm_求值(机, 节点->子1) : vm_null();
        vm_class *类 = 找类(机, 节点->甲);
        vm_method *方法 = 找构造器(类, 数);
        if (方法) (void)调用方法(机, 方法, 接收, 实参, 数);
        return vm_null();
    }
    if (节点->数值 == VMD_父方法) {
        vm_value 接收 = vm_求值(机, 节点->子1);
        vm_class *类 = 找类(机, 节点->甲);
        vm_method *方法 = 找方法(类, 节点->乙, 数);
        if (!方法) { fprintf(stderr, "运行错误：找不到父方法「%s」。\n", 节点->乙); exit(1); }
        return 调用方法(机, 方法, 接收, 实参, 数);
    }
    /* 实例方法 */
    vm_value 接收 = 还原对象(机, 节点->子1 ? vm_求值(机, 节点->子1) : vm_null());
    if (接收.kind != VM_V_OBJ) {
        /* 文本等内建方法 */
        return 内建(机, 节点);
    }
    vm_object *对象 = (vm_object *)接收.u.p;
    if (对象->类 && strstr(对象->类->名, "异常") && strcmp(节点->乙, "取消息") == 0)
        return 读字段(接收, "消息");
    vm_method *方法 = 找方法分(对象->类, 节点->乙, 实参, 数);
    if (!方法) {
        char *文本 = vm_到文本(机, 接收);
        fprintf(stderr, "运行错误：类「%s」没有方法「%s」（值 %s）。\n",
                对象->类 ? 对象->类->名 : "?", 节点->乙, 文本);
        free(文本);
        exit(1);
    }
    return 调用方法(机, 方法, 接收, 实参, 数);
}

/* ---------- 语句 ---------- */

static void 执行语句(vm_machine *机, vm_node *节点) {
    if (!节点 || 机->信号) return;
    if (节点->行 > 0) {
        机->当前行 = 节点->行;
        cjk_frame_set_line(节点->行);  /* M25 阶段C：影子栈行号随语句推进 */
    }
    switch (节点->op) {
        case VMN_块: {
            vm_作用域 层; memset(&层, 0, sizeof(层));
            层.下一 = 机->帧栈顶->作用域;
            机->帧栈顶->作用域 = &层;
            for (int i = 0; i < 节点->子数; i++) {
                执行语句(机, 节点->子列表[i]);
                if (机->信号) break;   /* 信号必须穿透块，交给外层循环/方法处理 */
            }
            机->帧栈顶->作用域 = 层.下一;
            break;
        }
        case VMN_局部变量:
            绑定(机->帧栈顶, 节点->甲, vm_转换(机, 节点->类型, vm_求值(机, 节点->子1)));
            break;
        case VMN_表达式语句: (void)vm_求值(机, 节点->子1); break;
        case VMN_返回: {
            vm_value 值 = 节点->子1 ? vm_求值(机, 节点->子1) : vm_null();
            if (机->信号) break;  /* 返回值表达式抛异常：保留异常信号，不被返回信号覆盖 */
            机->信号值 = 值;
            机->信号 = 1;
            break;
        }
        case VMN_若:
            if (vm_真值(机, vm_求值(机, 节点->子1))) 执行语句(机, 节点->子2);
            else 执行语句(机, 节点->子3);
            /* 若分支内的跳出/继续/返回/抛出由外层循环或方法处理，不在此清除。 */
            break;
        case VMN_对于: {
            vm_作用域 层; memset(&层, 0, sizeof(层));
            层.下一 = 机->帧栈顶->作用域;
            机->帧栈顶->作用域 = &层;
            /* Java 解释器：初始化是块时展开执行（不另建作用域），使变量在条件/更新/体中可见。 */
            if (节点->子1 && 节点->子1->op == VMN_块) {
                for (int i = 0; i < 节点->子1->子数; i++) 执行语句(机, 节点->子1->子列表[i]);
            } else {
                执行语句(机, 节点->子1);
            }
            while (!机->信号 && (!节点->子2 || vm_真值(机, vm_求值(机, 节点->子2)))) {
                执行语句(机, 节点->子3);
                /* 对齐 Java 解释器：跳出 → break（跳过更新）；继续 → 走更新；返回/抛出 → 向上传播。 */
                if (机->信号 == 2) { 机->信号 = 0; break; }
                if (机->信号 == 3) { 机->信号 = 0; }
                else if (机->信号) break;
                for (int i = 0; i < 节点->子数; i++) (void)vm_求值(机, 节点->子列表[i]);
            }
            机->帧栈顶->作用域 = 层.下一;
            break;
        }
        case VMN_当:
            while (!机->信号 && vm_真值(机, vm_求值(机, 节点->子1))) {
                执行语句(机, 节点->子2);
                if (机->信号 == 2) { 机->信号 = 0; break; }
                if (机->信号 == 3) { 机->信号 = 0; continue; }
            }
            break;
        case VMN_做当:
            do {
                执行语句(机, 节点->子1);
                if (机->信号 == 2) { 机->信号 = 0; break; }
                if (机->信号 == 3) { 机->信号 = 0; }
                if (机->信号) break;
            } while (vm_真值(机, vm_求值(机, 节点->子2)));
            break;
        case VMN_跳出: 机->信号 = 2; break;
        case VMN_继续: 机->信号 = 3; break;
        case VMN_抛出: {
            vm_value 值 = vm_求值(机, 节点->子1);
            if (值.kind == VM_V_OBJ) 机->异常对象 = (vm_object *)值.u.p;
            机->信号 = 4;
            机->信号值 = 值;
            break;
        }
        case VMN_尝试: {
            执行语句(机, 节点->子1);
            if (机->信号 == 4) {
                int 捕获 = 0;
                for (int i = 0; i < 节点->子数; i++) {
                    char **名们 = (char **)节点->甲;
                    if (机->异常对象 && 是子类型(机->异常对象->类, 名们[i])) {
                        vm_作用域 层; memset(&层, 0, sizeof(层));
                        层.下一 = 机->帧栈顶->作用域;
                        机->帧栈顶->作用域 = &层;
                        绑定(机->帧栈顶, ((char **)节点->乙)[i], 机->信号值);
                        机->信号 = 0;
                        执行语句(机, 节点->子列表[i]);
                        机->帧栈顶->作用域 = 层.下一;
                        捕获 = 1;
                        break;
                    }
                }
                if (节点->子2) {
                    /* 兜底(finally) 无条件执行；若异常未被捕获，执行后恢复异常信号。 */
                    int 保留信号 = 捕获 ? 0 : 机->信号;
                    vm_value 保留值 = 机->信号值;
                    vm_object *保留对象 = 机->异常对象;
                    机->信号 = 0;
                    执行语句(机, 节点->子2);
                    if (保留信号 && !机->信号) {
                        机->信号 = 保留信号; 机->信号值 = 保留值; 机->异常对象 = 保留对象;
                    }
                }
            } else if (节点->子2) {
                执行语句(机, 节点->子2);
            }
            break;
        }
        default: break;
    }
}

/* ---------- 启动期对象模型初始化 ---------- */

/* 对齐解释器 注册内建类()：把异常继承链注入类表，使「数字格式异常」等可被
   找类/是子类型 识别，抛出与捕获才能按类名匹配。已有同名类则跳过。 */
static void 注册内建类(vm_program *程序) {
    static const char *表[][2] = {
        {"对象", NULL},
        {"异常", "对象"},
        {"运行时异常", "异常"},
        {"算术异常", "运行时异常"},
        {"空指针异常", "运行时异常"},
        {"数组越界异常", "运行时异常"},
        {"非法参数异常", "运行时异常"},
        {"数字格式异常", "运行时异常"},
        {"类转换异常", "运行时异常"},
    };
    int 表长 = (int)(sizeof(表) / sizeof(表[0]));
    for (int i = 0; i < 表长; i++) {
        int 已有 = 0;
        for (int j = 0; j < 程序->类数; j++) {
            if (程序->类[j]->名 && strcmp(程序->类[j]->名, 表[i][0]) == 0) { 已有 = 1; break; }
        }
        if (已有) continue;
        vm_class *类 = (vm_class *)calloc(1, sizeof(vm_class));
        类->名 = strdup(表[i][0]);
        类->父类名 = 表[i][1] ? strdup(表[i][1]) : NULL;
        /* 追加到类表 */
        vm_class **新表 = (vm_class **)realloc(程序->类, (size_t)(程序->类数 + 1) * sizeof(vm_class *));
        if (新表) { 程序->类 = 新表; }
        程序->类[程序->类数++] = 类;
    }
    /* 链接所有父类（含内建链） */
    for (int i = 0; i < 程序->类数; i++) {
        if (!程序->类[i]->父类名) continue;
        程序->类[i]->父类 = NULL;
        for (int j = 0; j < 程序->类数; j++) {
            if (strcmp(程序->类[i]->父类名, 程序->类[j]->名) == 0) {
                程序->类[i]->父类 = 程序->类[j];
                break;
            }
        }
    }
}

/* 对齐解释器 初始化静态()：构造枚举常量、求值静态字段初值，写入静态表。
   执行时借用入口帧之前的临时帧，使求值中的 这/变量/方法调用 有上下文。 */
static void 初始化对象模型(vm_machine *机) {
    vm_program *程序 = 机->程序;

    /* 先建一个临时帧，供求值表达式使用（静态初值一般不含 这，但要能调用方法/内建）。 */
    vm_method 临时方法;
    memset(&临时方法, 0, sizeof(临时方法));
    临时方法.名 = "<静态初始化>";
    临时方法.静态 = 1;
    vm_帧 帧;
    memset(&帧, 0, sizeof(帧));
    帧.方法 = &临时方法;
    vm_作用域 层;
    memset(&层, 0, sizeof(层));
    帧.作用域 = &层;
    帧.下一 = 机->帧栈顶;
    机->帧栈顶 = &帧;
    int 旧行 = 机->当前行;
    机->当前行 = 0;

    for (int i = 0; i < 程序->类数; i++) {
        vm_class *类 = 程序->类[i];

        /* 枚举：构造每个常量对象，调构造器，写 __枚举名，登记静态表，组装全部值数组。 */
        if (类->枚举 && 类->枚举常量数 > 0) {
            vm_value *全体 = (vm_value *)vm_分配((size_t)类->枚举常量数 * sizeof(vm_value));
            for (int k = 0; k < 类->枚举常量数; k++) {
                vm_object *对象 = 新对象(类);
                vm_value 结果 = vm_ref(VM_V_OBJ, 对象);
                vm_value 实参[64]; int 数 = 类->枚举实参数[k] < 64 ? 类->枚举实参数[k] : 64;
                for (int m = 0; m < 数; m++) 实参[m] = vm_求值(机, 类->枚举实参[k][m]);
                vm_method *构造器 = 找构造器(类, 数);
                if (构造器) (void)调用方法(机, 构造器, 结果, 实参, 数);
                写字段(结果, "__枚举名", vm_str(utf8到字符串(类->枚举常量名[k])));
                char 键[512];
                snprintf(键, sizeof(键), "%s.%s", 类->名, 类->枚举常量名[k]);
                写静态(机, 键, 结果);
                全体[k] = 结果;
            }
            vm_array *数组 = (vm_array *)vm_分配(sizeof(vm_array));
            数组->长度 = 类->枚举常量数;
            数组->元素类型 = VM_B_整数;
            数组->值 = 全体;
            类->枚举全部 = vm_ref(VM_V_ARRAY, 数组);
            /* M25 阶段C：vm_class 在加载器 calloc 区，GC 不扫描；登记枚举全部槽为长期根。 */
            cjk_gc_add_root(&类->枚举全部, sizeof(vm_value));
        }

        /* 静态字段：求值初值（null 初值取默认值），写静态表。 */
        for (int j = 0; j < 类->静态定义数; j++) {
            vm_value 值 = 类->静态初值[j] ? vm_求值(机, 类->静态初值[j]) : vm_null();
            char 键[512];
            snprintf(键, sizeof(键), "%s.%s", 类->名, 类->静态字段名[j]);
            写静态(机, 键, 值);
        }
    }

    /* 求值期间若有返回/抛出残留信号，统一清掉。 */
    机->信号 = 0;
    机->异常对象 = NULL;
    机->当前行 = 旧行;
    机->帧栈顶 = 帧.下一;
}

/* ---------- 入口 ---------- */

int vm_运行(vm_program *程序, FILE *输出) {
    vm_value 求值栈[65536];
    vm_machine 机;
    memset(&机, 0, sizeof(机));
    机.程序 = 程序;
    机.输出 = 输出;
    机.求值栈 = 求值栈;
    机.求值栈容量 = 65536;

    /* 对象模型启动初始化：内建异常类注册 + 枚举常量构造 + 静态字段求值。 */
    注册内建类(程序);
    初始化对象模型(&机);

    /* 找 <入口> 方法 */
    vm_method *入口 = NULL;
    for (int i = 0; i < 程序->类数; i++) {
        入口 = 找方法(程序->类[i], "<入口>", 0);
        if (入口) break;
    }
    if (!入口) { fprintf(stderr, "运行错误：找不到「入口」。\n"); return 1; }

    /* M25 阶段C：求值栈在 C 栈上已被 GC 扫描覆盖；VM 对象、字段、绑定、作用域
       已改由 cjk_gc_alloc 分配，静态字段与枚举全部槽已登记长期根，故不再暂停自动回收。 */

    vm_value 空实参[1] = { vm_null() };
    (void)调用方法(&机, 入口, vm_null(), 空实参, 0);
    fflush(输出);
    /* M27：退出兜底关闭未关闭的 socket 与线程池，避免句柄/线程泄漏（异常路径同样经过这里）。 */
    cjk_socket_close_all();
    vm_池关闭全部();

    /* M25 阶段C：有异常对象时调用方法已打印中文类名/消息/调用栈；无对象时在此兜底。
       两种情况都是未捕获异常，退出码统一为 1（对齐 JVM）。 */
    if (机.信号 == 4) {
        if (!机.异常对象) fprintf(stderr, "运行错误：未捕获异常。\n");
        return 1;
    }
    return 0;
}
