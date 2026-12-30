# MWQ_Coroutine

[Chinese supplement](README_CN.md)

MWQ_Coroutine is a general-purpose stackless coroutine library and optional Pascal source-to-source translator for Delphi and Free Pascal (including Lazarus).

## Design goals

- Share one pure-RTL Object Pascal core (`src/`) that suspends and resumes coroutines through explicit state machines with zero heap churn on steady-state scheduling.
- Drive each scheduler from a single owner thread and support both real-time and simulated clocks.
- Keep optional integrations isolated in `adapters/` (thread pool, native cross-platform SQLite3, Windows IOCP) without coupling the core to UI, networking, or database frameworks.
- Provide an optional, zero-dependency Pascal translator (`compiler/MWQ.Coroutine.Compiler.dpr`) that lowers linear `{ @coroutine }` `.coro.pas` files into the same state machines used directly with the runtime core, with exact `(line,col)` diagnostics and SourceMaps.

## Repository layout

| Directory | Contents |
|---|---|
| `src/` | Pure cross-Delphi/FPC stackless runtime core (`Types`, `Core`, `Pool`, `Clock`, `Timer`, `Scheduler`, `Event`, `Future`, `Cancel`, `Inbox`, `Request`, `Stats`). |
| `adapters/` | Optional integrations: `MWQ.Coroutine.ThreadPool.pas` (Delphi), `MWQ.Coroutine.SqliteNative.pas` (cross-platform `sqlite3.dll` / `libsqlite3.so`), `MWQ.Coroutine.IOCP.pas` (Windows). |
| `compiler/` | Standalone cross-Delphi/FPC source translator (`MWQ.Coroutine.Compiler.dpr`) with incremental `--scan` reuse and compiler test suite (`compiler/tests/`). |
| `tools/` | Zero-touch IDE pre-build hooks (`coro-prebuild.bat` for Delphi/Lazarus on Windows, `coro-prebuild.sh` for POSIX) that auto-bootstrap the compiler and reuse unchanged `.pas` outputs. |
| `tests/` | Shared runtime tests (`CoroTests.dpr`), microbenchmarks (`CoroBench.dpr`), isolated I/O acceptance (`CoroIoTests.dpr`), and Delphi integration (`tests/delphi/CoroDelphiTests.dpr`). |
| `demo/` | Three-framework GUI stress & Traditional-vs-Coroutine comparison demos: Delphi VCL, Delphi FMX, and Lazarus LCL, sharing `demo/common/` and GnuGetText `demo/locale/`. |
| `docs/` | Authoritative [implementation plan](docs/MWQ_COROUTINE_IMPLEMENTATION_PLAN.md) and [source translator usage guide](docs/MWQ_COROUTINE_COMPILER_GUIDE.md). |

## Quick start

### 1. Run core runtime tests

```powershell
# Delphi Win32 / Win64
dcc32 -B -NSSystem "-Usrc;tests\common" -N0out\dcc32 -Eout\dcc32 tests\CoroTests.dpr
out\dcc32\CoroTests.exe

dcc64 -B -NSSystem "-Usrc;tests\common" -N0out\dcc64 -Eout\dcc64 tests\CoroTests.dpr
out\dcc64\CoroTests.exe

# FPC 3.2.2 Win32 with HeapTrc leak checking
fpc -B -Mdelphi -gh -Fusrc -Futests\common -FUout\fpc -FEout\fpc tests\CoroTests.dpr
out\fpc\CoroTests.exe
```

### 2. Use the optional source translator (`MWQ.Coroutine.Compiler.exe`)

See the full [Source Translator Usage Guide](docs/MWQ_COROUTINE_COMPILER_GUIDE.md) for syntax rules, diagnostic codes (`CORO000`–`CORO014`), and Delphi/Lazarus pre-build hooks.

```powershell
# Build the translator (DCC32, DCC64, or FPC 3.2.2)
dcc64 -B -NSSystem -Ucompiler -N0out\comp -Eout\comp compiler\MWQ.Coroutine.Compiler.dpr

# Zero-touch IDE pre-build (auto-bootstraps compiler, scans src/, reuses unchanged .pas in gen/)
tools\coro-prebuild.bat src gen --map-dir gen --emit-line       # Delphi Pre-Build Event
tools\coro-prebuild.bat src gen --map-dir gen -dFPC             # Lazarus Execute Before

# Or invoke the translator directly on a single file
out\comp\MWQ.Coroutine.Compiler.exe -i compiler\tests\sample_loop_finally.coro.pas -o out\gen\Gen.Coro.Sample.pas -m out\gen\Gen.Coro.Sample.map --emit-line
```

### 3. Run the GUI comparison demos

- **Handwritten state-machine demos (direct runtime API):**
  - **Delphi VCL:** `demo/vcl/CoroStressVcl.dpr` (optional Win64 defines: `-dUSE_ZSQLITE`, `-dUSE_NESLIB_JSON`, `-dUSE_CROSSSOCKET`).
  - **Delphi FMX:** `demo/fmx/CoroStressFmx.dpr` (same optional Win64 defines).
  - **Lazarus 4.8 LCL:** `demo/lazarus/CoroStressLaz.lpi`.
- **DSL template auto-generated demos (`demo/dsl/`, `.coro.pas`, 12 scenarios, zero handwritten state machines):**
  - Templates: `demo/dsl/templates/Demo.Dsl.CoroWorkflows.coro.pas` → persisted reusable output `demo/dsl/gen/Demo.Dsl.CoroWorkflows.pas`.
  - **Delphi VCL:** `demo/dsl/vcl/CoroDslVcl.dpr`
  - **Delphi FMX:** `demo/dsl/fmx/CoroDslFmx.dpr`
  - **Lazarus 4.8 LCL:** `demo/dsl/lazarus/CoroDslLaz.lpi` (pre-configured `<ExecuteBefore>` calling `tools/coro-prebuild.bat`).
- Headless CLI verification flags supported by all GUI demos: `--locale=en|zh_CN`, `--run-all-and-exit`, `--out=<report.txt>`, `--sqlite=<path\to\sqlite3.dll>`.

## Current milestones

- **`v1.0.0-runtime-core`:** Pure cross-Delphi/FPC stackless coroutine runtime core (`43/43` shared tests passing on DCC32 37.0, DCC64 37.0, and FPC 3.2.2 Win32; warning-free; FPC HeapTrc `0` unfreed blocks).
- **`v1.1.0-io-acceptance`:** Isolated async and common-library integration acceptance tests verified inside `MWQ_Coroutine` without modifying external repositories (`CoroIoTests.dpr`: DCC32 `8/8`, DCC64 `8/8`, FPC 3.2.2 Win32 `7/7`; `CoroDelphiTests.dpr`: DCC32 `8/8`, DCC64 `8/8`).
- **`v1.1.1-runtime-ordered`:** Added opt-in `SubmitOrdered` per-key FIFO queue in `adapters/MWQ.Coroutine.ThreadPool.pas` without modifying `MWQ_ThreadPool`.
- **`v1.2.0-gui-stress-demos` & `v1.2.1-gui-stress-demos`:** Added 3 GUI stress & Traditional-vs-Coroutine comparison demos (VCL, FMX, Lazarus LCL) with persistent 4-worker ring-buffer pool, `TEvent` wake, SVG preview, live charts, and GnuGetText `en`/`zh_CN` catalogs.
- **`v1.3.0-sqlite-native`:** Added zero-dependency cross-platform `adapters/MWQ.Coroutine.SqliteNative.pas` (`TCoroSqliteConn`, `TCoroSqliteStmt` with `Reset` reuse, `TCoroSqlitePool`, Windows `sqlite3.dll` & POSIX/Android `libsqlite3.so`). At 480 WAL ops: `6.13 / 10.03 ms` on Delphi Win64 (138x/334x faster than per-op FireDAC) and `4.00 / 12.00 ms` on FPC/Lazarus Win64.
- **`v1.4.0-phase1-complete` & `v1.4.1-phase1-demo-verified`:** Added optional Windows `adapters/MWQ.Coroutine.IOCP.pas` (`GetQueuedCompletionStatusEx` batching, pooled `TCoroIocpOp`, `CancelIoEx`), zero-alloc UTF-8 pointer JSON (`dsJsonFast`, 157x faster Coro vs `System.JSON`), unbuffered disk IOCP, named-pipe IOCP (`57.8x–72.4x` on 1 thread), optional `CrossSocket` TCP IOCP (`2.16x` on FMX64), 1280×900 layout fit, and FPC `fmShareDenyNone` `default.mo` sharing fix (`VCL32`/`FMX32`/`LAZ64` `17/17`; `VCL64`/`FMX64` full flags `20/20`; all `Failed=0`).
- **`v2.0.0-m6-compiler-mvp`:** Standalone cross-Delphi/FPC source translator MVP (`compiler/MWQ.Coroutine.Compiler.dpr`) with pure zero-dependency lexer/preprocessor/AST parser, exact `(line,col)` diagnostics (`CORO000`–`CORO010`), `@generated-by` overwrite guard, nested LIFO `try..finally` cleanup, `// @src` annotations, `--emit-line`, and `-m` SourceMap. Verified warning-free and leak-free with exact reference equivalence across DCC32, DCC64, and FPC 3.2.2 `-gh`.
- **`v2.1.0-m6-control-flow`:** Added full state-machine lowering for `case` (single/comma/`a..b` range/else), `for..to`/`for..downto` (single-evaluated typed `_ForEnd` fields + overflow-safe `Inc`/`Dec`), `repeat..until`, `Break`, `Continue`, and `Exit` with LIFO `try..finally` unwinding and loop re-entry `CleanupDone` reset, plus `CORO013`/`CORO014` diagnostics (7 control-flow tests + 5 regressions + 9 negative checks passing warning-free with `0` HeapTrc leaks on DCC32, DCC64, and FPC 3.2.2).
- **Deferred:** M4 TradeHub host pilot remains deferred to keep TradeHub, `MWQ_StockPack`, and `MWQ_ThreadPool` untouched and stable.

## Documentation

- [Coding guide & API specification (Human + AI)](docs/MWQ_COROUTINE_CODING_GUIDE.md)
- [Source translator usage guide (M6)](docs/MWQ_COROUTINE_COMPILER_GUIDE.md)
- [Implementation plan and verification log](docs/MWQ_COROUTINE_IMPLEMENTATION_PLAN.md)
- [Project conventions](AGENTS.md)

## License

This project is licensed under the [GNU General Public License v3.0](LICENSE).

Third-party binary note: `demo/examples/07_sqlite_bench/bin/` bundles precompiled official SQLite 3.55.0 DLLs, which are dedicated to the [public domain](https://sqlite.org/copyright.html).
