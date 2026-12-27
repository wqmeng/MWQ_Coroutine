# MWQ_Coroutine 演示工程说明

[英文主文档](README.md)

本目录包含**两套相互独立的图形界面压测与对比 Demo**，每套均提供 **Delphi VCL**、**Delphi FMX** 与 **Lazarus LCL** 三个版本：

1. **手写状态机 Demo（`demo/vcl/`、`demo/fmx/`、`demo/lazarus/`）** — 直接调用运行时 API 编写无栈协程状态机。
2. **DSL 模板 Demo（`demo/dsl/vcl/`、`demo/dsl/fmx/`、`demo/dsl/lazarus/`）** — 使用线性 `{ @coroutine }` 模板，由 `MWQ.Coroutine.Compiler.exe` 自动展开为状态机（零手写状态机）。

---

## 1. 目录结构

```text
demo/
├── common/                          # 只读复用公共组件 + 手写状态机压测引擎
│   ├── Demo.Coro.Types.pas          # 场景枚举、配置、结果与对比记录
│   ├── Demo.Coro.I18n.pas           # GnuGetText 双语词库加载（FPC 下 fmShareDenyNone 共享读取）
│   ├── Demo.Coro.ChartData.pas      # 柱状图布局与配色数据
│   ├── Demo.Coro.Crypto.pas         # AES-256-CBC BCrypt 加解密封装
│   ├── Demo.Coro.SvgData.pas        # 确定性 SVG 示例数据生成
│   ├── Demo.Coro.HttpServer.pas     # 进程内回环 HTTP / WebSocket 服务
│   └── Demo.Coro.BenchEngine.pas    # 手写状态机压测引擎
├── locale/                          # GnuGetText 词库（en / zh_CN 的 default.po 与 default.mo）
├── vcl/                             # 手写状态机 Delphi VCL Demo（CoroStressVcl.dpr）
├── fmx/                             # 手写状态机 Delphi FMX Demo（CoroStressFmx.dpr）
├── lazarus/                         # 手写状态机 Lazarus 4.8 LCL Demo（CoroStressLaz.lpi）
└── dsl/                             # .coro.pas DSL 演示套件（独立存放，不覆盖上级手写 Demo）
    ├── templates/                   # 人工编写的线性协程模板（*.coro.pas）
    │   └── Demo.Dsl.CoroWorkflows.coro.pas
    ├── gen/                         # 转换器自动生成的持久化单元与 SourceMap
    │   ├── Demo.Dsl.CoroWorkflows.pas
    │   └── Demo.Dsl.CoroWorkflows.map
    ├── common/                      # DSL 工作线程运行时与压测引擎（引用 Demo.Dsl.CoroWorkflows）
    │   ├── Demo.Dsl.WorkerRuntime.pas
    │   └── Demo.Dsl.BenchEngine.pas
    ├── vcl/                         # DSL Delphi VCL Demo（CoroDslVcl.dpr）
    ├── fmx/                         # DSL Delphi FMX Demo（CoroDslFmx.dpr）
    └── lazarus/                     # DSL Lazarus 4.8 LCL Demo（CoroDslLaz.lpi）
```

---

## 2. `dsl/` 模板 Demo 与上级手写状态机 Demo 的区别

| 对比项 | 手写状态机（`demo/{vcl,fmx,lazarus}`） | DSL 模板（`demo/dsl/{vcl,fmx,lazarus}`） |
|---|---|---|
| **工程文件** | `CoroStressVcl.dpr`、`CoroStressFmx.dpr`、`CoroStressLaz.lpi` | `CoroDslVcl.dpr`、`CoroDslFmx.dpr`、`CoroDslLaz.lpi` |
| **协程写法** | 手写 `TCoroResume` 状态机（显式管理 `BeginWait`、`Step`、`Token`、`TCoroBlockPool`） | 纯线性 `{ @coroutine }` 过程，直接写 `Await(...)`、`try..finally`、`for`、`case`、`repeat`、`Break`、`Continue`、`Exit` |
| **是否依赖转换器** | 否 — 标准 Delphi / FPC 直接编译 | 通过 `tools/coro-prebuild.bat` 调用 `MWQ.Coroutine.Compiler.exe` 将 `.coro.pas` 展开到 `dsl/gen/*.pas`（产物已持久化，不重跑也可直接编译） |
| **引擎单元** | `demo/common/Demo.Coro.BenchEngine.pas` | `demo/dsl/common/Demo.Dsl.BenchEngine.pas` + `Demo.Dsl.WorkerRuntime.pas` |
| **场景数量** | **17 个核心场景**（Win64 开启全部 3 个可选宏后共 **20 个**） | **12 个场景**（完整覆盖 5 个自动展开协程模板） |
| **公共资源** | 拥有 `demo/common/` 与 `demo/locale/` | 只读复用 `demo/common/` 与 `demo/locale/`，不修改上级 Demo 文件 |
| **演示目的** | 验证运行时内核性能、底层适配器（IOCP、原生 SQLite、零分配 JSON、可选 `CrossSocket`/`ZSqlitePool`/`Neslib.Json`）及精细帧控制 | 验证 M6 源码转换器能把真实多阶段业务流无误展开为零警告、零泄漏、性能相当的状态机 |

---

## 3. `demo/dsl/templates/` 与 `demo/dsl/gen/` 的对应关系

- `dsl/templates/` 存放**人工维护的协程模板**（不直接加入 IDE 编译单元列表）。
- `dsl/gen/` 存放**转换器自动展开的持久化 `.pas` 与 `.map`**（加入搜索路径，提供完整 IDE 自动补全与跳转，并在模板未变动时复用）。

### 文件级对应

| 模板文件（`dsl/templates/`） | 生成单元（`dsl/gen/`） | SourceMap（`dsl/gen/`） | 说明 |
|---|---|---|---|
| `Demo.Dsl.CoroWorkflows.coro.pas` | `Demo.Dsl.CoroWorkflows.pas` | `Demo.Dsl.CoroWorkflows.map` | 将 5 个线性 `{ @coroutine }` 过程展开为帧记录、状态机函数与 `Spawn*` 入口函数（UTF-8 BOM + CRLF，带 `// @generated-by` 横幅与 64 位 FNV-1a `// @coro-opts:` 哈希）。 |

> **不要手工修改 `dsl/gen/Demo.Dsl.CoroWorkflows.pas`。** 修改 `dsl/templates/Demo.Dsl.CoroWorkflows.coro.pas` 后，在 `demo/dsl/<ui>/` 目录下执行 `..\..\..\tools\coro-prebuild.bat ..\templates ..\gen --map-dir ..\gen --emit-line` 即可增量重新生成。

### 过程级对应（`Demo.Dsl.CoroWorkflows` 内部）

| 模板 `{ @coroutine }` 过程 | 生成的协程帧记录 | 生成的调用入口函数 | 在 `Demo.Dsl.BenchEngine.pas` 中的调用场景 |
|---|---|---|---|
| `CoroDslSingleStage` | `TCoroDslSingleStageFrame` | `SpawnCoroDslSingleStage` | 文件 I/O、内存流、零分配 JSON、SVG、ZLib、加解密、原生 SQLite、WebSocket |
| `CoroDslIocpPipe` | `TCoroDslIocpPipeFrame` | `SpawnCoroDslIocpPipe` | `dsIocpPipes`（64 路并发 Windows 重叠命名管道） |
| `CoroDslHttpTwoStage` | `TCoroDslHttpTwoStageFrame` | `SpawnCoroDslHttpTwoStage` | `dsHttpGetPost`（两段式线性 `Await`：GET → POST） |
| `CoroDslMultiStagePipeline` | `TCoroDslMultiStagePipelineFrame` | `SpawnCoroDslMultiStagePipeline` | `dsProducerConsumer`（`for..to`、`case` 逗号/区间/`else`、`Continue`、`Break`、`repeat..until`、嵌套 `try..finally`） |
| `CoroDslCancellableTask` | `TCoroDslCancellableTaskFrame` | `SpawnCoroDslCancellableTask` | `dsTimerCancel`（1,000 个协程：500 取消 / 500 完成） |

### 关于 IDE 插件与跨目录共享模板的说明

- `CoroDslVcl`、`CoroDslFmx`、`CoroDslLaz` 三套工程**共用**同一组 `demo/dsl/templates/` → `demo/dsl/gen/`。
- **Lazarus（`CoroDslLaz.lpi`）** 已内置 `<ExecuteBefore>`，直接调用 `..\..\..\tools\coro-prebuild.bat ..\templates ..\gen --map-dir ..\gen --emit-line`。
- **IDE 一键开关插件**（`packages/delphi/MWQ.Coroutine.Design.dproj` / `packages/lazarus/mwq_coroutine_design.lpk`）遵循**单一所有权规则**，默认只扫描项目根目录 `$(PROJECTDIR).` → `$(PROJECTDIR)coro_gen`，**不会**自动回溯 `..\templates\`。因此在 `CoroDslVcl` / `CoroDslFmx` 上直接引用已持久化的 `..\gen` 即可，详见 [MWQ_COROUTINE_COMPILER_GUIDE_CN.md](../docs/MWQ_COROUTINE_COMPILER_GUIDE_CN.md) 第 6.3–6.4 节。

---

## 4. 压测场景清单

### 手写状态机 Demo（`demo/{vcl,fmx,lazarus}`）— 17 核心 + 3 可选

1. `dsFileIo` — 文件 I/O（并发读写）
2. `dsIocpFile` — Windows IOCP 重叠文件读取（64 块）
3. `dsIocpUnbuffered` — Windows IOCP 无缓存磁盘随机读（64 块，`FILE_FLAG_NO_BUFFERING`）
4. `dsIocpPipes` — Windows IOCP 命名管道并发读取（64 路）
5. `dsStream` — 内存流（复制与定位）
6. `dsJson` — 标准 DOM JSON 序列化与解析
7. `dsJsonFast` — 零分配 UTF-8 指针 JSON 解析
8. `dsJsonNeslib` *（可选宏：`-dUSE_NESLIB_JSON`）* — `Neslib.Json`
9. `dsSvg` — SVG 生成、读写与实时预览
10. `dsZlib` — ZLib 压缩与解压往返
11. `dsCrypto` — AES-256-CBC BCrypt 加密与解密
12. `dsSqlite` — SQLite WAL（每操作独立连接）
13. `dsSqlitePooled` — SQLite WAL（长连接复用）
14. `dsSqliteNative` — SQLite WAL（`MWQ.Coroutine.SqliteNative` 原生 `sqlite3.dll` / `libsqlite3.so`）
15. `dsZSqlite` *（可选宏：`-dUSE_ZSQLITE`）* — `ZSqlitePool` 原生连接池
16. `dsHttpGetPost` — 本机回环 HTTP GET/POST
17. `dsWebSocket` — 本机回环 WebSocket 回显
18. `dsCrossSocketTcp` *（可选宏：`-dUSE_CROSSSOCKET`）* — `CrossSocket` IOCP TCP（64 路并发）
19. `dsProducerConsumer` — 多任务生产者-消费者
20. `dsTimerCancel` — 调度器定时与取消风暴

### DSL 模板 Demo（`demo/dsl/{vcl,fmx,lazarus}`）— 12 个场景

`dsFileIo`、`dsIocpPipes`、`dsStream`、`dsJsonFast`、`dsSvg`、`dsZlib`、`dsCrypto`、`dsSqliteNative`、`dsHttpGetPost`、`dsWebSocket`、`dsProducerConsumer`、`dsTimerCancel`。

---

## 5. 自动化命令行参数（6 个 GUI Demo 通用）

| 参数 | 作用 |
|---|---|
| `--locale=en` 或 `--locale=zh_CN` | 指定界面语言（读取 `demo/locale/`） |
| `--run-all-and-exit` | 自动跑完全部场景并正常退出 |
| `--out=<path\to\report.txt>` | 将压测对比结果写入指定文本文件 |
| `--sqlite=<path\to\sqlite3.dll>` | 指定原生 `sqlite3` 动态库路径 |
