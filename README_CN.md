# MWQ_Coroutine

[英文主文档](README.md)

MWQ_Coroutine 是面向 Delphi 和 Free Pascal（含 Lazarus）的通用无栈协程库。

## 设计目标

- 使用 Object Pascal 实现共享内核，通过显式状态机挂起和恢复协程。
- 由单线程调度器驱动协程，支持实时和模拟时钟。
- 核心仅依赖编译器运行时库。线程池、网络、文件和数据库等集成通过可选适配器提供，应用自行选择。

## 开发计划与进度

[通用无栈协程库实施计划](docs/MWQ_COROUTINE_IMPLEMENTATION_PLAN_CN.md) 是本项目的开发指导文档。各里程碑的任务进度、验收结果和计划修订统一在本仓库维护。
