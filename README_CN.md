# MWQ_Coroutine

[英文主文档](README.md)

MWQ_Coroutine 是面向 Delphi 和 Free Pascal（含 Lazarus）的通用无栈协程库。

## 设计目标

- 使用 Object Pascal 实现共享内核，通过显式状态机挂起和恢复协程。
- 由单线程调度器驱动协程，支持实时和模拟时钟。
- 核心仅依赖编译器运行时库。线程池、网络、文件和数据库等集成通过可选适配器提供，应用自行选择。

## 当前里程碑

- **`v1.0.0-runtime-core`：** 第一阶段跨 Delphi/FPC 纯无栈协程运行库内核完成（DCC32 37.0、DCC64 37.0 与 FPC 3.2.2 Win32 `43/43` 共同测试零警告通过，FPC HeapTrc 0 泄漏块）。
- **`v1.1.0-io-acceptance`：** 在 `MWQ_Coroutine` 仓库内完成隔离的异步场景与常用开发库对接验收测试（未修改任何外部仓库）：
  - `CoroIoTests.dpr`：文件流、Windows IOCP 与命名管道 `CancelIoEx`、本机 HTTP（Delphi `THTTPClient` 同步/`BeginGet` 与 FPC `TFPHTTPClient`）、SQLite WAL（FireDAC 与 FPC SQLDB）—— DCC32 `8/8`、DCC64 `8/8`、FPC 3.2.2 Win32 `7/7`（HeapTrc 0 泄漏块）。
  - `CoroDelphiTests.dpr`：只读 `MWQ.ThreadPool` 适配器（`adapters/MWQ.Coroutine.ThreadPool.pas`，含增量可选的 `SubmitOrdered` 按 Key 严格 FIFO 队列）与 `CrossSocket` 本机回环回显 —— DCC32 `8/8`、DCC64 `8/8`。
- **`v1.1.1-runtime-ordered`：** 在 `adapters/MWQ.Coroutine.ThreadPool.pas` 中增量新增可选 `SubmitOrdered` 按 Key 严格 FIFO 队列（不改 `MWQ_ThreadPool`）。
- **`v1.2.0-gui-stress-demos`：** 新增 3 套共用同一 10 场景压测引擎（`demo/common/`）与 GnuGetText `en`/`zh_CN` 词库（`demo/locale/`）的图形界面压测对比 Demo：
  - **Delphi VCL**（`demo/vcl/CoroStressVcl.dpr`、`Vcl.Skia` SVG、`WM_CORO_WAKE` 唤醒）：DCC32 `10/10`、DCC64 `10/10`。
  - **Delphi FMX**（`demo/fmx/CoroStressFmx.dpr`、`FMX.Skia` SVG、定时器+原子唤醒）：DCC32 `10/10`、DCC64 `10/10`。
  - **Lazarus 4.8 LCL**（`demo/lazarus/CoroStressLaz.lpi`、矢量 SVG 预览、`QueueAsyncCall` 唤醒）：FPC 3.2.2 x86_64-win64 `10/10`。
- **Demo 线程池与界面修复（`v1.2.1-gui-stress-demos`）：** 将每场景建/毁线程与 `Sleep(1)` 轮询替换为常驻 4 线程环形缓冲池与 `TEvent` 唤醒；提高纯 CPU 场景工作量；捕获 `InitDemoSqliteDb` 异常避免弹窗；修复柱状图文字重叠、FMX `Canvas.Clear` 抹除 `FpnlSvg` 预览区，以及顶部心跳拆分为传统/协程最大卡顿。全部 5 个目标 `10/10`（`Failed=0`）。
- **SQLite 三方对照场景（含可选 `-dUSE_ZSQLITE` Win64）：** 在不改动 `src/` 与外部仓库的前提下，新增 `dsSqlitePooled`（长连接复用 + 预编译查询）与可选 `dsZSqlite`（引用 `D:\rad\zbar.async` 的 `zbar.db.sqlite.pas` + `TZSqlitePool`），与 FireDAC `dsSqlite` 同台对比。480 ops 实测拆解：长连接复用把 FireDAC 协程耗时从 `3945 ms` 降至 `312 ms`（**12.7x**），原生 `sqlite3.dll` 直调进一步降至 `31.5 ms`（**比长连接 FireDAC 再快 9.9x–13.5x**）。全部 5 个目标通过（`VCL64`/`FMX64` `12/12`，`VCL32`/`FMX32`/`LAZ64` `11/11`，`Failed=0`）。
- **暂缓：** M4 TradeHub 宿主试点暂缓，保持 TradeHub、`MWQ_StockPack` 与 `MWQ_ThreadPool` 原状稳定运行。
- **跨平台原生 SQLite 适配器（`v1.3.0-sqlite-native`）：** 新增零外部依赖的 `adapters/MWQ.Coroutine.SqliteNative.pas`（`TCoroSqliteConn`、支持 `Reset` 复用的 `TCoroSqliteStmt`、`TCoroSqlitePool`），通过 `cdecl` C ABI 动态加载 `sqlite3.dll`（Windows）或 `libsqlite3.so`/`libsqlite3.dylib`（POSIX/Android），同时支持 Delphi 与 FPC/Lazarus。已将 `dsSqliteNative` 接入全部 5 个 GUI Demo（不改动 `src/`）：480 次 WAL 写读实测 Delphi Win64 仅 **`6.13 / 10.03 ms`**（比每次重开 FireDAC 快 **138x / 334x**，比 `ZSqlitePool` 快 **3.9x**），FPC/Lazarus Win64 仅 **`4.00 / 12.00 ms`**。
- **JSON 对照（`dsJsonFast` + 可选 `-dUSE_NESLIB_JSON`）：** 新增全 5 目标通用的零分配 UTF-8 栈缓冲 + 指针扫描 JSON 与可选 `Neslib.Json`（`D:\rad\Neslib.Json;D:\rad\Neslib`）。61,440 次往返 Win64 实测：`System.JSON` `190.86 / 210.20 ms` → `Neslib.Json` DOM `98.49 / 113.38 ms` → 零分配 UTF-8 指针 **`1.65 / 1.34 ms`**（协程快 **157x**，多核加速 `1.23x`）。全部 5 个 GUI 目标 `Failed=0`。
- **Windows IOCP 适配器与第一阶段完整 Demo（`v1.4.0-phase1-complete`）：** 新增可选 `adapters/MWQ.Coroutine.IOCP.pas`（`TCoroIocpEngine`、`GetQueuedCompletionStatusEx` 批量收割、池化 `TCoroIocpOp`、`CancelIoEx`，`src/` 零改动），并在全部 5 个 GUI 目标加入 `dsIocpFile`、`dsIocpUnbuffered`（`FILE_FLAG_NO_BUFFERING` + `VirtualAlloc` 32 MiB 随机 4 KiB 读）、`dsIocpPipes`、`dsTimerCancel` 及可选 `dsCrossSocketTcp`（`-dUSE_CROSSSOCKET`，64 路并发 TCP × 16 回显）（`VCL32`/`FMX32`/`LAZ64` `17/17`；`VCL64`/`FMX64` 全可选宏 `20/20`，全部 `Failed=0`）。`IOCP 命名管道（64 路并发）` 单线程跑出 **`983–993 ms` → `14.0–17.2 ms`（`57.8x–70.4x`）**；`CrossSocket IOCP TCP` 在 FMX64 实测 **`26.07 → 12.07 ms`（`2.16x`）**。
- **状态：** 第一阶段已完成并在 `v1.4.0-phase1-complete` 暂停，待确认后进入第二阶段（M6 Pascal 源码转换器）。

## 开发计划与进度

[通用无栈协程库实施计划](docs/MWQ_COROUTINE_IMPLEMENTATION_PLAN_CN.md) 是本项目的开发指导文档。各里程碑的任务进度、验收结果和计划修订统一在本仓库维护。
