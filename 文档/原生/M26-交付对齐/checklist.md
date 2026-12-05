# M26 验收清单

## S0 计划对齐

- [x] 最终计划 / tasks / checklist 落盘，D1–D8 已写入

## S1 交付口径与 CLI

- [x] README / 语言规范 / 速查表 / 教程 均出现 `.cjc` + C VM 命令
- [x] `.\cjc.ps1 原生 编译模块字节码` 可用且 `--帮助` 可见
- [x] M18 六源 CLI 冒烟 + C VM 运行通过
- [x] 全仓无 `0.14.1`、无方法糖 `成员 45 / 静态 47`
- [x] CHANGELOG 头含 M25 与 DWARF 修复

## S2 决策与回归防线

- [x] ADR-027 注明 socket 部分由 ADR-028 取代
- [x] 无“35 课网络必测”“阶段 2 补 VM 侧 socket 内建”“双矩阵 CI”旧措辞
- [x] 校验 8.25 含多文件字节码 CLI 冒烟
- [x] 校验 8.26 含反译往返、`.ps1` BOM/解析、文档版本断言
- [x] 8.26 局部验证通过（文档 8/8、脚本 50/50、反译往返、CLI 冒烟）

## S3 边界与清理

- [x] `鏋勫缓/_linkdiag` 已清理
- [x] README 已知限制含 socket/网络、JIT、并发
- [x] 语言规范 §10 含已实证语法边界

## S4 复验收口

- [x] 全量 `校验.ps1 -含原生` EXIT=0，8.0–8.26 全绿
- [x] 三平台 CI 三 job 全绿，VM 35/35，macOS DWARF 2/2
- [x] M26 对拍报告 / 路线图 / CHANGELOG 证据回写
- [x] 9 项审计问题逐条关账
- [x] 提交推送，`git status -sb` = `## main...origin/main`（提交 `f13c7bb`）
