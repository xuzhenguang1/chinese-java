/*
 * M24：cjc_vm 入口。用法：cjc_vm.exe <程序.cjc>
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "cjc_vm.h"

int main(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "用法：cjc_vm <程序.cjc>\n");
        return 2;
    }
    cjk_rt_init();
    /* M25 阶段C：求值栈在 C 栈上由 GC 保守扫描覆盖；VM 自建对象已纳入 GC 堆，
     * 静态表/枚举全部槽登记长期根。不再调用 cjk_gc_enter_thread() 暂停自动回收。 */
    cjk_set_source(argv[1]);
    /* M24 阶段4：平台层先解析全部命令行（Windows 直读 CommandLineToArgvW），
     * 再由 VM 过滤 `--` 之后的显式参数；默认不向程序透传（保持 35 课对拍口径）。 */
    cjk_set_args(argc, argv);
    if (argc > 2 && strcmp(argv[2], "--") == 0) {
        vm_设置程序参数(argc - 3, argv + 3);
    }

    vm_program *程序 = vm_加载文件(argv[1]);
    if (!程序) { return 2; }
    int 码 = vm_运行(程序, stdout);
    vm_释放程序(程序);
    return 码;
}
