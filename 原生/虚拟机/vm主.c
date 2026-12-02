/*
 * M24：cjc_vm 入口。用法：cjc_vm.exe <程序.cjc>
 */
#include <stdio.h>
#include <stdlib.h>

#include "cjc_vm.h"

int main(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "用法：cjc_vm <程序.cjc>\n");
        return 2;
    }
    cjk_rt_init();
    /* M24 阶段3：容器/对象在 VM 求值栈中，GC 保守扫描看不到；
     * 解释执行期间暂停自动回收（原型策略，双区根扫描留后续）。 */
    cjk_gc_enter_thread();
    cjk_set_source(argv[1]);
    cjk_set_args(argc - 1, argv + 1);

    vm_program *程序 = vm_加载文件(argv[1]);
    if (!程序) { return 2; }
    int 码 = vm_运行(程序, stdout);
    vm_释放程序(程序);
    return 码;
}
