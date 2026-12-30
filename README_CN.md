# MWQ_Coroutine

[英文主文档](README.md)

MWQ_Coroutine 是面向 Delphi 和 Free Pascal（含 Lazarus）的通用无栈协程运行库及可选 Pascal 源码转换器。

## 设计目标

- 使用纯 RTL Object Pascal 实现共享内核（`src/`），通过显式状态机挂起与恢复协程，稳态调度零堆分配抖动。
- 每个调度器由单一所属线程驱动，同时支持实时时钟与模拟时钟。
- 可选集成隔离在 `adapters/`（线程池、跨平台原生 SQLite3、Windows IOCP），核心不耦合界面、网络或数据库框架。
- 提供独立零依赖 Pascal 源码转换器（`compiler/MWQ.Coroutine.Compiler.dpr`），将线性编写的 `{ @coroutine }` `.coro.pas` 模板编译为与直接手写运行时 API 等价的标准 `.pas` 状态机，支持精确 `(line,col)` 诊断与 SourceMap。

## 仓库目录结构

| 目录 | 说明 |
|---|---|
| `src/` | 跨 Delphi/FPC 纯无栈协程运行时内核（`Types`、`Core`、`Pool`、`Clock`、`Timer`、`Scheduler`、`Event`、`Future`、`Cancel`、`Inbox`、`Request`、`Stats`）。 |
| `adapters/` | 可选适配器：`MWQ.Coroutine.ThreadPool.pas`（Delphi）、`MWQ.Coroutine.SqliteNative.pas`（跨平台 `sqlite3.dll`/`libsqlite3.so`）、`MWQ.Coroutine.IOCP.pas`（Windows）。 |
| `compiler/` | 独立跨 Delphi/FPC 源码转换器（`MWQ.Coroutine.Compiler.dpr`，含 `--scan` 增量复用与防二次展开）及测试套件（`compiler/tests/`）。 |
| `tools/` | IDE 构建前自动展开脚本（Windows `coro-prebuild.bat`、POSIX `coro-prebuild.sh`），自动引导编译转换器并持久复用未改动 `.pas`。 |
| `tests/` | 共享内核测试（`CoroTests.dpr`）、基准探针（`CoroBench.dpr`）、隔离 I/O 验收（`CoroIoTests.dpr`）与 Delphi 集成测试（`tests/delphi/CoroDelphiTests.dpr`）。 |
| `demo/` | 三套图形界面压测对比 Demo（Delphi VCL、Delphi FMX、Lazarus LCL），共用 `demo/common/` 与 GnuGetText `demo/locale/`。 |
| `docs/` | [通用无栈协程库实施计划](docs/MWQ_COROUTINE_IMPLEMENTATION_PLAN_CN.md) 与 [源码转换器使用指南](docs/MWQ_COROUTINE_COMPILER_GUIDE_CN.md)。 |

## 快速开始

### 1. 运行核心运行时测试

```powershell
# Delphi Win32 / Win64
dcc32 -B -NSSystem "-Usrc;tests\common" -N0out\dcc32 -Eout\dcc32 tests\CoroTests.dpr
out\dcc32\CoroTests.exe

dcc64 -B -NSSystem "-Usrc;tests\common" -N0out\dcc64 -Eout\dcc64 tests\CoroTests.dpr
out\dcc64\CoroTests.exe

# FPC 3.2.2 Win32（开启 HeapTrc 内存泄漏检查）
fpc -B -Mdelphi -gh -Fusrc -Futests\common -FUout\fpc -FEout\fpc tests\CoroTests.dpr
out\fpc\CoroTests.exe
```

### 2. 使用可选源码转换器（`MWQ.Coroutine.Compiler.exe`）

完整语法规则、诊断错误码（`CORO000`–`CORO014`）及 Delphi/Lazarus 构建前集成见 [源码转换器使用指南](docs/MWQ_COROUTINE_COMPILER_GUIDE_CN.md)。

```powershell
# 编译转换器（支持 DCC32、DCC64 或 FPC 3.2.2）
dcc64 -B -NSSystem -Ucompiler -N0out\comp -Eout\comp compiler\MWQ.Coroutine.Compiler.dpr

# IDE 无感构建前集成（自动引导编译转换器、增量扫描 src/、持久复用未改动 gen/*.pas）
tools\coro-prebuild.bat src gen --map-dir gen --emit-line       # Delphi Pre-Build Event
tools\coro-prebuild.bat src gen --map-dir gen -dFPC             # Lazarus Execute Before

# 或单文件直接调用
out\comp\MWQ.Coroutine.Compiler.exe -i compiler\tests\sample_loop_finally.coro.pas -o out\gen\Gen.Coro.Sample.pas -m out\gen\Gen.Coro.Sample.map --emit-line
```

### 3. 运行图形界面对比 Demo

- **手写状态机 Demo（直用运行时 API）：**
  - **Delphi VCL：** `demo/vcl/CoroStressVcl.dpr`（Win64 可选宏：`-dUSE_ZSQLITE`、`-dUSE_NESLIB_JSON`、`-dUSE_CROSSSOCKET`）。
  - **Delphi FMX：** `demo/fmx/CoroStressFmx.dpr`（同上可选宏）。
  - **Lazarus 4.8 LCL：** `demo/lazarus/CoroStressLaz.lpi`。
- **`.coro.pas` DSL 模板自动展开 Demo（`demo/dsl/`，12 场景，零手写状态机）：**
  - 模板：`demo/dsl/templates/Demo.Dsl.CoroWorkflows.coro.pas` → 持久复用展开文件 `demo/dsl/gen/Demo.Dsl.CoroWorkflows.pas`。
  - **Delphi VCL：** `demo/dsl/vcl/CoroDslVcl.dpr`
  - **Delphi FMX：** `demo/dsl/fmx/CoroDslFmx.dpr`
  - **Lazarus 4.8 LCL：** `demo/dsl/lazarus/CoroDslLaz.lpi`（已内置 `<ExecuteBefore>` 自动调用 `tools/coro-prebuild.bat`）。
- 所有 GUI Demo 均支持自动化命令行参数：`--locale=en|zh_CN`、`--run-all-and-exit`、`--out=<report.txt>`、`--sqlite=<path\to\sqlite3.dll>`。

## 当前里程碑

- **`v1.0.0-runtime-core`：** 跨 Delphi/FPC 纯无栈协程运行库内核完成（DCC32 37.0、DCC64 37.0 与 FPC 3.2.2 Win32 `43/43` 测试零警告通过，FPC HeapTrc `0` 泄漏）。
- **`v1.1.0-io-acceptance`：** 在不修改外部仓库的前提下完成隔离异步与常用库验收（`CoroIoTests.dpr`：DCC32 `8/8`、DCC64 `8/8`、FPC 3.2.2 Win32 `7/7`；`CoroDelphiTests.dpr`：DCC32 `8/8`、DCC64 `8/8`）。
- **`v1.1.1-runtime-ordered`：** 在 `adapters/MWQ.Coroutine.ThreadPool.pas` 增量新增可选 `SubmitOrdered` 按 Key 严格 FIFO 队列（不改 `MWQ_ThreadPool`）。
- **`v1.2.0-gui-stress-demos` & `v1.2.1-gui-stress-demos`：** 新增 VCL / FMX / Lazarus LCL 三套图形压测对比 Demo，采用常驻 4 线程环形缓冲池与 `TEvent` 唤醒，含 SVG 预览、实时对比柱状图及 GnuGetText 中英词库。
- **`v1.3.0-sqlite-native`：** 新增跨平台零依赖 `adapters/MWQ.Coroutine.SqliteNative.pas`（`TCoroSqliteConn`、`TCoroSqliteStmt` `Reset` 复用、`TCoroSqlitePool`，Windows `sqlite3.dll` 与 POSIX/Android `libsqlite3.so`）。480 次 WAL 写读 Delphi Win64 仅 `6.13 / 10.03 ms`（比每操作 FireDAC 快 138x/334x），FPC/Lazarus Win64 仅 `4.00 / 12.00 ms`。
- **`v1.4.0-phase1-complete` & `v1.4.1-phase1-demo-verified`：** 新增可选 Windows `adapters/MWQ.Coroutine.IOCP.pas`（`GetQueuedCompletionStatusEx` 批量收割、池化 `TCoroIocpOp`、`CancelIoEx`）、零分配 UTF-8 指针 JSON（`dsJsonFast`，协程比 `System.JSON` 快 157x）、无缓存磁盘 IOCP、命名管道 IOCP（单线程 `57.8x–72.4x`）、可选 `CrossSocket` TCP IOCP（FMX64 `2.16x`）、1280×900 布局适配及 FPC `default.mo` `fmShareDenyNone` 共享修复（`VCL32`/`FMX32`/`LAZ64` `17/17`，`VCL64`/`FMX64` 全可选宏 `20/20`，全部 `Failed=0`）。
- **`v2.0.0-m6-compiler-mvp`：** 独立跨 Delphi/FPC 协程源码转换器首版（`compiler/MWQ.Coroutine.Compiler.dpr`），含纯零依赖词法/条件编译/AST 解析器、精确 `(line,col)` 诊断（`CORO000`–`CORO010`）、`@generated-by` 防覆盖、嵌套逆序 `try..finally`、`// @src` 位置注解、`--emit-line` 与独立 `-m` SourceMap，三端零警告零泄漏且与手写状态机等价。
- **`v2.1.0-m6-control-flow`：** 补齐 `case`（单值/逗号/`a..b` 区间/`else`）、`for..to`/`for..downto`（单次求值带类型 `_ForEnd` 字段 + 防溢出 `Inc`/`Dec`）、`repeat..until`、`Break`、`Continue`、`Exit` 状态机降级（含 LIFO `try..finally` 展开与循环重入重置）及 `CORO013`/`CORO014` 诊断（7 项控制流 + 5 项回归 + 9 项负例三端零警告零泄漏通过）。
- **暂缓：** M4 TradeHub 宿主试点保持暂缓，不影响 TradeHub、`MWQ_StockPack` 与 `MWQ_ThreadPool` 稳定运行。

## 文档索引

- [协程编写规范与 API 教学手册（人机双受众）](docs/MWQ_COROUTINE_CODING_GUIDE_CN.md)
- [源码转换器使用指南（M6）](docs/MWQ_COROUTINE_COMPILER_GUIDE_CN.md)
- [通用无栈协程库实施计划与验证记录](docs/MWQ_COROUTINE_IMPLEMENTATION_PLAN_CN.md)
- [仓库开发约定](AGENTS_CN.md)

## 开源协议

本项目基于 [GNU General Public License v3.0](LICENSE) 发布。

第三方二进制说明：`demo/examples/07_sqlite_bench/bin/` 内置的官方 SQLite 3.55.0 预编译 DLL 属于[公共领域（Public Domain）](https://sqlite.org/copyright.html)。
