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
- **Deferred:** M4 TradeHub host pilot is deferred to keep TradeHub, `MWQ_StockPack`, and `MWQ_ThreadPool` untouched and stable.
- **Status:** Paused at `v1.1.0-io-acceptance` awaiting go-ahead for Phase 2 (M6 Pascal source translator).

## Development plan and progress

The [implementation plan](docs/MWQ_COROUTINE_IMPLEMENTATION_PLAN.md) guides development. This repository tracks milestone tasks, acceptance results, and revisions to the plan.
