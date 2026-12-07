# ADR-031：自举 LLVM 值返回 ABI 参数化（SysV 按值返回 / Win64 sret）

- 状态：**Accepted**（2026-12-07，M28 用户签核 D1=B / D2=谨慎后生效）
- 日期：2026-12-07
- 关联：ADR-009（LLVM 后端与调试信息）、ADR-014（自举四期）、ADR-025（M22 完整编译链自举）、ADR-026（全平台自举，已 Superseded）、`文档/原生/M27-VM能力补齐与产品化/`（遗留来源）、`文档/原生/M28-遗留清偿与一致性收官/详细计划.md`
- 前置：M27 收官，自举前端已参数化 datalayout / triple / personality / jmp_buf 元素四处平台量；自举 IR 对拍 windows 35/35、linux/darwin 25/35

## 背景

M27 T09 把自举 LLVM 后端的四处平台相关字符串参数化（`平台配置` 类：数据布局、三元组、personality、jmp_buf 元素类型），使第 01 课等简单样例在 linux/darwin 与 Java 参考前端逐字节一致。但第 22/23/24/25/29/30/32/33/34/35 课等含包装值（`%cjk_value`）的高阶课仍不一致，linux/darwin 对拍停在 25/35。

根因是第五处平台量未参数化：**`cjk_value` 返回与传参的 ABI**。参考前端 `LLVM生成器.调()` 依据 `配置.值用引用传递()` 分流——Win64（16 字节结构体不能按 IR 值传参）走 `void + sret` 隐藏指针返回、形参走引用；SysV AMD64（`%cjk_value` 是两个 eightbyte）走 `declare %cjk_value @f(...)` 按值返回、形参按值。自举前端 `内建LLVM调值()` / `内建LLVM传值()` / `生成回调包装LLVM()` 三处无条件写死 Win64 sret 路径，故 linux/darwin 产物 IR 与参考不一致。

M27 曾在 CI 上放开 linux/darwin 走自举 exe，导致 ELF/Mach-O 产物在第 22 课等段错误（exit 139）后回退。该现象与本节根因一致：ABI 不匹配的 IR 能生成文本，但链接/运行期崩溃。

## 决策

1. **第五处平台量纳入 `平台配置`**：新增布尔字段 `值用引用传递()`——windows=`true`，linux/darwin=`false`，与 Java `LLVM平台配置.值用引用传递()` 逐位一致。判定口径以目标平台为准，不以宿主平台为准（CI linux/darwin runner 上仍按目标三平台分别生成）。
2. **两条 ABI 路径的字面量口径**（与参考前端逐字节对齐）：
   - **Win64（`值用引用传递`=true）**：返回 `declare void @f(ptr sret(%cjk_value) align 8, ...)`；调用 `call void @f(ptr sret(%cjk_value) align 8 %slot, ...)` 后 `load %cjk_value`；形参 `%cjk_value` 转 `ptr align 8` 槽；回调包装签名 `void (ptr sret(%cjk_value) align 8 %ret, ptr %self, ...)`。
   - **SysV（`值用引用传递`=false）**：返回 `declare %cjk_value @f(...)`；调用 `call %cjk_value @f(...)` 直接取结构体值；形参保持 `%cjk_value` 按值；回调包装签名 `%cjk_value (ptr %self, %cjk_value %arg1, %cjk_value %arg2, i32 %arg3)`，结尾 `ret %cjk_value`。
3. **windows 逐字节不变**：默认（未传 `-平台`）仍走 Win64 字面量，改参数化而不改默认行为；以 A/B（改前 exe / 改后 exe）对 35 课逐字节比对为零差异为关口。
4. **验证口径**：`对拍自举IR三平台.ps1` 恢复 linux/darwin；以自举 exe 与 Java 参考前端对同一份源码、同一 `-平台` / `CJC_PLATFORM` 生成的 IR 逐字节相等为通过标准（三平台各 35/35）。错误文本不逐字节比对、只断言异常类型的既有口径不变。
5. **生产路径切换前置（D2=谨慎）**：本 ADR 只授权**恢复对拍能力**，不授权把驱动默认路径改回 linux/darwin 走自举 exe。切换须同时满足：三平台 IR 对拍 35/35、CI 三 job 真机把自举产物的 ELF/Mach-O 跑满 35 课全绿、且 headSha 对齐。未满足前驱动维持 windows-only，切换列入 M29。
6. **不动点约束**：改自举前端.java 会触发 MIR 冻结基线迁移；按 M22/M27 惯例冻结旧副本、A/B 双实现交叉确认后写入新基线，8.10（A==基线==B）与 8.24（g1==g2）必须重跑全绿。

## 后果

- **正面**：清偿 M27 唯一未勾选项；自举 LLVM 后端具备完整三平台 ABI 能力；linux/darwin 25/35 → 35/35，全平台 IR 与参考逐字节一致。
- **负面**：自举前端.java 再动一次，MIR 基线与字节码不动点需再迁移一轮（本里程碑内第二次，M27 T09 已迁移一次）。
- **不变**：生产路径（windows 自举 / linux,darwin Java 参考）在 M28 内不变；原生 C/LLVM 冻结基线不新增能力；`.cjc` + C VM 默认跨平台轨不受影响。
- **验收门槛**：windows A/B 35/35；三平台对拍 35/35；8.10/8.24 全绿；CI 自举对拍步三 job 全绿（工具链不足时按 ADR 保留优雅跳过并由 CI 回写，不自称全绿）。

## 执行留痕

- **T02 参数化**：`平台配置.值用引用传递()`（windows=true，linux/darwin=false）；四个收口点按 ABI 分流——`调函数`（形参+实参 `ptr align 8`→`%cjk_value` 集中字符串替换，覆盖 46 处字面量）、`内建LLVM调值`（SysV 直接 `call %cjk_value` 无槽无 load）、`内建LLVM传值`（SysV 按值）、`生成回调包装LLVM`（签名/载入/返回三处）。windows 默认字面量原样，逐字节零回退。
- **T02 对拍**：`对拍自举IR三平台.ps1` windows 35/35；本机 Windows 用 `-平台 linux/darwin` 生成 IR 文本与 Java 参考前端逐字节对拍，三平台各 35/35（共 105/105），第 22 课此前差异样例已对齐。
- **T03 CI 恢复**：linux/darwin 自举 IR 对拍步恢复（三 job）；8.32 加 SysV ABI 检查与三平台接线。**D2=谨慎**：驱动生产路径维持 windows-only，切回自举顺延 M29（需 CI 真机 ELF/Mach-O 全绿前置，本机只验 IR 文本）。
- **T04 基线迁移**：冻结 `自举前端.M28前.mir.txt`，A/B 双实现交叉确认一致（3240293 字符，+4197）后写入新 `自举前端.mir.txt`（100080 行，SHA256 `47f3167e…`）；8.10 不动点 3/3（A==基线==B，100079 行）；8.24 字节码不动点 g1==g2=893112 字节，SHA256 `8EE59406A5534CB6`。
- **T07 CI 工具链调研**：windows-latest 预装 Clang 版本不足以编译自举 exe（MSVC 14.52 要求 Clang 22+，M27 CI 实测）。三选一结论：**保留优雅跳过**——升级工具链会引入 Actions 步骤复杂度与不稳定性；cache 预编译需上传平台相关二进制（`自举前端.exe` 随目标平台变化），不适合跨 run 缓存；且 D2=谨慎下生产路径不依赖 CI 自举 exe，跳过不阻塞交付。本机 windows 35/35 + IR 三平台 105/105 为真机证据，CI 跳过如实标注不虚报。若 M29 切回自举生产路径，须先解决工具链（届时升级 Actions 镜像/安装 Clang 22+ 并回写）。
