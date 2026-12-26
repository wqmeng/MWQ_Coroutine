# MWQ_Coroutine

[Chinese supplement](README_CN.md)

MWQ_Coroutine is a general-purpose stackless coroutine library for Delphi and Free Pascal, including Lazarus.

## Design goals

- Share one Object Pascal core that suspends and resumes coroutines through explicit state machines.
- Drive each scheduler from a single thread and support both real and simulated clocks.
- Keep the core dependent only on the compiler's runtime library. Applications can choose optional adapters for thread pools, networking, files, and databases.

## Current milestones

- **`v1.0.0-runtime-core`:** Phase 1 pure cross-Delphi/FPC stackless coroutine runtime core (`43/43` shared tests passing on DCC32 37.0, DCC64 37.0, and FPC 3.2.2 Win32; warning-free; FPC HeapTrc 0 unfreed blocks).
- **`v1.1.0-io-acceptance`:** Isolated async and common-library integration acceptance tests verified inside `MWQ_Coroutine` without modifying external repositories:
  - `CoroIoTests.dpr`: File streams, Windows IOCP & named-pipe `CancelIoEx`, localhost HTTP (`THTTPClient` sync/`BeginGet` & `TFPHTTPClient`), and SQLite WAL (FireDAC & FPC SQLDB) — DCC32 `8/8`, DCC64 `8/8`, FPC 3.2.2 Win32 `7/7` (0 unfreed blocks on HeapTrc).
  - `CoroDelphiTests.dpr`: Read-only `MWQ.ThreadPool` adapter (`adapters/MWQ.Coroutine.ThreadPool.pas`, including additive opt-in `SubmitOrdered` per-key FIFO queue) and `CrossSocket` loopback echo — DCC32 `8/8`, DCC64 `8/8`.
- **`v1.1.1-runtime-ordered`:** Added opt-in `SubmitOrdered` per-key FIFO queue in `adapters/MWQ.Coroutine.ThreadPool.pas` without modifying `MWQ_ThreadPool`.
- **`v1.2.0-gui-stress-demos`:** Added 3 GUI stress & Traditional-vs-Coroutine comparison demos sharing one 10-scenario engine (`demo/common/`) and GnuGetText `en`/`zh_CN` catalogs (`demo/locale/`):
  - **Delphi VCL** (`demo/vcl/CoroStressVcl.dpr`, `Vcl.Skia` SVG, `WM_CORO_WAKE` PostMessage): DCC32 `10/10`, DCC64 `10/10`.
  - **Delphi FMX** (`demo/fmx/CoroStressFmx.dpr`, `FMX.Skia` SVG, timer+atomic wake): DCC32 `10/10`, DCC64 `10/10`.
  - **Lazarus 4.8 LCL** (`demo/lazarus/CoroStressLaz.lpi`, vector SVG preview, `QueueAsyncCall` wake): FPC 3.2.2 x86_64-win64 `10/10`.
- **GUI demo pool & chart fix (`v1.2.1-gui-stress-demos`):** Replaced per-scenario `TThread` creation and `Sleep(1)` polling with a persistent 4-worker ring-buffer pool and `TEvent` wakeup, tuned CPU workloads, caught `InitDemoSqliteDb` errors cleanly, and fixed chart label overlap, FMX `Canvas.Clear` wiping `FpnlSvg`, and separated Trad vs Coro max UI stall display. All 5 targets passed `10/10` (`Failed=0`).
- **Optional `ZSqlitePool` comparison scenario (`-dUSE_ZSQLITE`, Win64):** Added `dsSqlitePooled` (reused connection + prepared query) and optional `dsZSqlite` (`zbar.db.sqlite.pas` + `TZSqlitePool`, read-only reference to `D:\rad\zbar.async`) alongside FireDAC `dsSqlite` without touching `src/` or external repos. Isolated gains at 480 ops: connection reuse cut FireDAC Coro from `3945 ms` → `312 ms` (**12.7x**), and native `sqlite3.dll` cut further to `31.5 ms` (**9.9x–13.5x** faster than reused FireDAC). All 5 targets passed (`VCL64`/`FMX64` `12/12`, `VCL32`/`FMX32`/`LAZ64` `11/11`, `Failed=0`).
- **Deferred:** M4 TradeHub host pilot is deferred to keep TradeHub, `MWQ_StockPack`, and `MWQ_ThreadPool` untouched and stable.
- **Cross-platform native SQLite adapter (`v1.3.0-sqlite-native`):** Added zero-dependency `adapters/MWQ.Coroutine.SqliteNative.pas` (`TCoroSqliteConn`, `TCoroSqliteStmt` with `Reset` reuse, `TCoroSqlitePool`) dynamically loading `sqlite3.dll` (Windows) or `libsqlite3.so`/`libsqlite3.dylib` (POSIX/Android) via `cdecl` C ABI across Delphi and FPC/Lazarus. Wired `dsSqliteNative` into all 5 GUI demos without touching `src/`: at 480 WAL write+read ops, `MWQ Native sqlite3` ran in **`6.13 / 10.03 ms`** on Delphi Win64 (**138x / 334x** faster than per-op FireDAC; **3.9x** faster than `ZSqlitePool`) and **`4.00 / 12.00 ms`** on FPC/Lazarus Win64.
- **JSON comparison (`dsJsonFast` + optional `-dUSE_NESLIB_JSON`):** Added zero-alloc UTF-8 stack-buffer + pointer-scan JSON across all 5 targets and optional `Neslib.Json` (`D:\rad\Neslib.Json;D:\rad\Neslib`). At 61,440 round-trips on Win64: `System.JSON` `190.86 / 210.20 ms` → `Neslib.Json` DOM `98.49 / 113.38 ms` → Zero-Alloc UTF-8 Pointer **`1.65 / 1.34 ms`** (**157x** faster Coro, `1.23x` scaling). All 5 GUI targets passed `Failed=0`.
- **Windows IOCP adapter & full Phase 1 GUI demo (`v1.4.0-phase1-complete`):** Added optional `adapters/MWQ.Coroutine.IOCP.pas` (`TCoroIocpEngine` with `GetQueuedCompletionStatusEx` batching, pooled `TCoroIocpOp`, and `CancelIoEx`; `src/` untouched) plus `dsIocpFile`, `dsIocpUnbuffered` (`FILE_FLAG_NO_BUFFERING` + `VirtualAlloc` 32 MiB random 4 KiB reads), `dsIocpPipes`, `dsTimerCancel`, and optional `dsCrossSocketTcp` (`-dUSE_CROSSSOCKET`, 64 concurrent TCP × 16 echoes) across all 5 GUI targets (`VCL32`/`FMX32`/`LAZ64` `17/17`; `VCL64`/`FMX64` with all optional flags `20/20`; all `Failed=0`). `IOCP Named Pipes (64 Concurrent)` ran **`983–993 ms` → `14.0–17.2 ms` (`57.8x–70.4x`)** on 1 IOCP thread; `CrossSocket IOCP TCP` ran **`26.07 → 12.07 ms` (`2.16x`)** on FMX64.
- **Status:** Phase 1 complete and paused at `v1.4.0-phase1-complete` awaiting go-ahead for Phase 2 (M6 Pascal source translator).

## Development plan and progress

The [implementation plan](docs/MWQ_COROUTINE_IMPLEMENTATION_PLAN.md) guides development. This repository tracks milestone tasks, acceptance results, and revisions to the plan.
