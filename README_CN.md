# MWQ_Coroutine

[英文主文档](README.md)

MWQ_Coroutine 是面向 Delphi 和 Free Pascal（含 Lazarus）的通用无栈协程库。

## 设计目标

- 使用 Object Pascal 实现共享内核，通过显式状态机挂起和恢复协程。
- 由单线程调度器驱动协程，支持实时和模拟时钟。
- 核心仅依赖编译器运行时库。线程池、网络、文件和数据库等集成通过可选适配器提供，应用自行选择。

## 当前里程碑

- **标签：** `v1.0.0-runtime-core` — 第一阶段纯无栈协程运行库内核已完成，并在 DCC32 37.0、DCC64 37.0 与 FPC 3.2.2 Win32 通过验收（`43/43` 共同测试零警告通过，FPC HeapTrc 0 泄漏块）。
- **状态：** 已在第一阶段运行库重大里程碑处暂停，待确认后进入各类异步场景及 Delphi/Lazarus 常用库对接验收，再启动第二阶段 Pascal 源码转换器。

## 开发计划与进度

[通用无栈协程库实施计划](docs/MWQ_COROUTINE_IMPLEMENTATION_PLAN_CN.md) 是本项目的开发指导文档。各里程碑的任务进度、验收结果和计划修订统一在本仓库维护。
