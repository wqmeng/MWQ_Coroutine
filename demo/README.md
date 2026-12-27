# MWQ_Coroutine Demos

[Chinese supplement](README_CN.md)

This directory contains **two side-by-side sets of GUI benchmark & stress demos**, each provided in **Delphi VCL**, **Delphi FMX**, and **Lazarus LCL**:

1. **Handwritten state-machine demos (`demo/vcl/`, `demo/fmx/`, `demo/lazarus/`)** — use the stackless coroutine runtime API directly with handwritten state machines.
2. **DSL template demos (`demo/dsl/vcl/`, `demo/dsl/fmx/`, `demo/dsl/lazarus/`)** — linear `{ @coroutine }` templates automatically translated by `MWQ.Coroutine.Compiler.exe` (zero handwritten state machines).

---

## 1. Directory Layout

```text
demo/
├── common/                          # Shared read-only helpers + handwritten bench engine
│   ├── Demo.Coro.Types.pas          # Scenario IDs, config, result & pair records
│   ├── Demo.Coro.I18n.pas           # GnuGetText localization (en / zh_CN, fmShareDenyNone on FPC)
│   ├── Demo.Coro.ChartData.pas      # Bar-chart geometry & color layout
│   ├── Demo.Coro.Crypto.pas         # AES-256-CBC BCrypt helper
│   ├── Demo.Coro.SvgData.pas        # Deterministic SVG sample generator
│   ├── Demo.Coro.HttpServer.pas     # In-process loopback HTTP/WebSocket server
│   └── Demo.Coro.BenchEngine.pas    # Handwritten state-machine benchmark engine
├── locale/                          # GnuGetText catalogs (en / zh_CN default.po & default.mo)
├── vcl/                             # Handwritten Delphi VCL GUI demo (CoroStressVcl.dpr)
├── fmx/                             # Handwritten Delphi FMX GUI demo (CoroStressFmx.dpr)
├── lazarus/                         # Handwritten Lazarus 4.8 LCL GUI demo (CoroStressLaz.lpi)
└── dsl/                             # .coro.pas DSL demo suite (separate, never overwrites root demos)
    ├── templates/                   # Human-authored linear coroutine templates (*.coro.pas)
    │   └── Demo.Dsl.CoroWorkflows.coro.pas
    ├── gen/                         # Compiler-generated Pascal units & SourceMaps (persisted & reused)
    │   ├── Demo.Dsl.CoroWorkflows.pas
    │   └── Demo.Dsl.CoroWorkflows.map
    ├── common/                      # DSL worker runtime & bench engine (uses Demo.Dsl.CoroWorkflows)
    │   ├── Demo.Dsl.WorkerRuntime.pas
    │   └── Demo.Dsl.BenchEngine.pas
    ├── vcl/                         # DSL Delphi VCL GUI demo (CoroDslVcl.dpr)
    ├── fmx/                         # DSL Delphi FMX GUI demo (CoroDslFmx.dpr)
    └── lazarus/                     # DSL Lazarus 4.8 LCL GUI demo (CoroDslLaz.lpi)
```

---

## 2. Handwritten Runtime Demos vs DSL Template (`dsl/`) Demos

| Dimension | Handwritten (`demo/{vcl,fmx,lazarus}`) | DSL Template (`demo/dsl/{vcl,fmx,lazarus}`) |
|---|---|---|
| **Projects** | `CoroStressVcl.dpr`, `CoroStressFmx.dpr`, `CoroStressLaz.lpi` | `CoroDslVcl.dpr`, `CoroDslFmx.dpr`, `CoroDslLaz.lpi` |
| **Coroutine style** | Handwritten `TCoroResume` state machines (`BeginWait`, `Step`, `Token`, `TCoroBlockPool`) | Pure linear `{ @coroutine }` procedures using `Await(...)`, `try..finally`, `for`, `case`, `repeat`, `Break`, `Continue`, `Exit` |
| **Requires translator?** | No — compiles directly with standard Delphi/FPC | Uses `MWQ.Coroutine.Compiler.exe` (via `tools/coro-prebuild.bat`) to expand `.coro.pas` into `dsl/gen/*.pas` (already persisted so projects also build without re-running) |
| **Engine unit** | `demo/common/Demo.Coro.BenchEngine.pas` | `demo/dsl/common/Demo.Dsl.BenchEngine.pas` + `Demo.Dsl.WorkerRuntime.pas` |
| **Scenario count** | **17 core** (+ up to **3 optional** Win64 defines = **20 total**) | **12 scenarios** (covering all 5 generated workflows) |
| **Shared UI assets** | Owns `demo/common/` & `demo/locale/` | Reuses `demo/common/` & `demo/locale/` read-only |
| **Purpose** | Prove runtime core performance, adapters (IOCP, native SQLite, zero-alloc JSON, optional `CrossSocket` / `ZSqlitePool` / `Neslib.Json`), and raw frame control | Prove the M6 source translator lowers real multi-stage workflows accurately, warning-free, leak-free, and with comparable speedups |

---

## 3. `demo/dsl/templates/` ↔ `demo/dsl/gen/` Mapping

`dsl/templates/` holds the **editable source templates** (excluded from IDE compilation); `dsl/gen/` holds the **auto-generated output** (included on the unit search path and kept persistent for reuse and IDE Code Insight).

### File-level mapping

| Template (`dsl/templates/`) | Generated Unit (`dsl/gen/`) | SourceMap (`dsl/gen/`) | Role |
|---|---|---|---|
| `Demo.Dsl.CoroWorkflows.coro.pas` | `Demo.Dsl.CoroWorkflows.pas` | `Demo.Dsl.CoroWorkflows.map` | Expands all 5 linear `{ @coroutine }` workflows into state-machine records, step/finalize functions, and `Spawn*` entry points (UTF-8 BOM + CRLF, carries `// @generated-by` & 64-bit FNV-1a `// @coro-opts:` hash). |

> **Never edit `dsl/gen/Demo.Dsl.CoroWorkflows.pas` by hand.** Always edit `dsl/templates/Demo.Dsl.CoroWorkflows.coro.pas` and re-run `tools/coro-prebuild.bat ..\templates ..\gen --map-dir ..\gen --emit-line` (from `demo/dsl/lazarus/` or any `demo/dsl/<ui>/` folder).

### Routine-level mapping inside `Demo.Dsl.CoroWorkflows`

| Template `{ @coroutine }` procedure | Generated frame record | Generated entry point | Called in `Demo.Dsl.BenchEngine.pas` |
|---|---|---|---|
| `CoroDslSingleStage` | `TCoroDslSingleStageFrame` | `SpawnCoroDslSingleStage` | File I/O, Stream, JSON Fast, SVG, ZLib, Crypto, Native SQLite, WebSocket |
| `CoroDslIocpPipe` | `TCoroDslIocpPipeFrame` | `SpawnCoroDslIocpPipe` | `dsIocpPipes` (64 concurrent Windows overlapped named pipes) |
| `CoroDslHttpTwoStage` | `TCoroDslHttpTwoStageFrame` | `SpawnCoroDslHttpTwoStage` | `dsHttpGetPost` (2-stage sequential `Await`: GET → POST) |
| `CoroDslMultiStagePipeline` | `TCoroDslMultiStagePipelineFrame` | `SpawnCoroDslMultiStagePipeline` | `dsProducerConsumer` (`for..to`, `case` comma/range/else, `Continue`, `Break`, `repeat..until`, nested `try..finally`) |
| `CoroDslCancellableTask` | `TCoroDslCancellableTaskFrame` | `SpawnCoroDslCancellableTask` | `dsTimerCancel` (1,000 coroutines, 500 cancelled / 500 completed) |

### Note on IDE Pre-Build Plugin & Shared Templates

- `CoroDslVcl`, `CoroDslFmx`, and `CoroDslLaz` **share** the single `demo/dsl/templates/` → `demo/dsl/gen/` pair.
- **Lazarus (`CoroDslLaz.lpi`)** is pre-configured with `<ExecuteBefore>` calling `..\..\..\tools\coro-prebuild.bat ..\templates ..\gen --map-dir ..\gen --emit-line`.
- The **IDE toggle plugin** (`packages/delphi/MWQ.Coroutine.Design.dproj` / `packages/lazarus/mwq_coroutine_design.lpk`) uses the **owner-project convention** (`$(PROJECTDIR).` → `$(PROJECTDIR)coro_gen`) and does **not** scan sibling `..\templates\` directories. For `CoroDslVcl` / `CoroDslFmx`, simply reference `..\gen` (already persisted) rather than enabling default root scanning on `vcl/` or `fmx/`. See [MWQ_COROUTINE_COMPILER_GUIDE.md](../docs/MWQ_COROUTINE_COMPILER_GUIDE.md) sections 6.3–6.4.

---

## 4. Scenario Coverage

### Handwritten Runtime Demos (`demo/{vcl,fmx,lazarus}`) — 17 core + 3 optional

1. `dsFileIo` — File I/O (concurrent read/write)
2. `dsIocpFile` — Windows IOCP overlapped file read (64 blocks)
3. `dsIocpUnbuffered` — Windows IOCP `FILE_FLAG_NO_BUFFERING` random disk read (64 blocks)
4. `dsIocpPipes` — Windows IOCP named pipes (64 concurrent)
5. `dsStream` — Memory stream copy & seek
6. `dsJson` — Standard DOM JSON serialize & parse
7. `dsJsonFast` — Zero-allocation UTF-8 pointer JSON scan
8. `dsJsonNeslib` *(optional: `-dUSE_NESLIB_JSON`)* — `Neslib.Json`
9. `dsSvg` — SVG generate, save, load & live preview
10. `dsZlib` — ZLib compress/decompress round-trip
11. `dsCrypto` — AES-256-CBC BCrypt round-trip
12. `dsSqlite` — SQLite WAL (per-op connection)
13. `dsSqlitePooled` — SQLite WAL (reused connection)
14. `dsSqliteNative` — SQLite WAL (`MWQ.Coroutine.SqliteNative` direct `sqlite3.dll` / `libsqlite3.so`)
15. `dsZSqlite` *(optional: `-dUSE_ZSQLITE`)* — `ZSqlitePool` native pool
16. `dsHttpGetPost` — Loopback HTTP GET/POST
17. `dsWebSocket` — Loopback WebSocket echo
18. `dsCrossSocketTcp` *(optional: `-dUSE_CROSSSOCKET`)* — `CrossSocket` IOCP TCP (64 concurrent)
19. `dsProducerConsumer` — Multi-task producer-consumer
20. `dsTimerCancel` — Scheduler timer & cancel storm

### DSL Template Demos (`demo/dsl/{vcl,fmx,lazarus}`) — 12 scenarios

`dsFileIo`, `dsIocpPipes`, `dsStream`, `dsJsonFast`, `dsSvg`, `dsZlib`, `dsCrypto`, `dsSqliteNative`, `dsHttpGetPost`, `dsWebSocket`, `dsProducerConsumer`, `dsTimerCancel`.

---

## 5. Automation CLI Flags (All 6 GUI Demos)

| Flag | Purpose |
|---|---|
| `--locale=en` or `--locale=zh_CN` | Selects UI language from `demo/locale/` |
| `--run-all-and-exit` | Runs every scenario automatically and exits cleanly |
| `--out=<path\to\report.txt>` | Writes benchmark metrics to a text file |
| `--sqlite=<path\to\sqlite3.dll>` | Overrides the native `sqlite3` library path |
