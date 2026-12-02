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
    /* M24 阶段3：容器/对象在 VM 求值栈中，GC 保守扫描看不到；
     * 解释执行期间暂停自动回收（原型策略，双区根扫描留后续）。 */
    cjk_gc_enter_thread();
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
