# MWQ_Coroutine Standalone Examples

[Chinese supplement](README_CN.md)

Six small, standalone example projects progressing from a **single-`Await` console reader** to **multi-stage VCL desktop workflows**. Each folder is structured like a real project: it owns its own `*.coro.pas` template and persisted `coro_gen/` output, so the IDE toggle plugin (`packages/delphi/MWQ.Coroutine.Design.dproj`) works out of the box.

## Examples Overview

| Folder | Type | Pattern Shown | What It Does |
|---|---|---|---|
| `01_config_reader/` | Console (Delphi & FPC) | Single `Await` | Reads `sample_config.ini` on a background thread and prints lines on the owner thread. |
| `02_batch_formula/` | Console (Delphi & FPC) | Fan-out / fan-in (100 tasks) | Spawns 100 concurrent formula coroutines on a 4-worker ring queue and verifies exact checksum parity. |
| `03_http_retry_cancel/` | Delphi VCL GUI | `for` retry loop + `Exit` + Cancel | Fetches an offline loopback HTTP URL (or any custom URL), simulates 2 transient failures before succeeding on attempt 3, keeps a 50 ms UI heartbeat alive, and supports live **Cancel**. |
| `04_http_to_sqlite/` | Delphi VCL GUI | 2-stage sequential `Await` | Fetches JSON from an offline loopback server (or any custom URL), parses it, inserts into native SQLite3 (`TCoroSqliteConn`/`TCoroSqliteStmt`), and reads back recent rows without freezing the UI. |
| `05_batch_sort/` | Console (Delphi & FPC) | Parallel chunk sort + merge | Splits 20,000 strings into 8 chunks, sorts concurrently on 4 workers, k-way merges on the owner thread, and verifies ascending order. |
| `06_batch_file_hash/` | Delphi VCL GUI | Batch file I/O + progress + Cancel | Scans a folder (defaults to `src/`), computes SHA-256 digests (`THashSHA2`) concurrently across 4 workers with live progress bar and **Cancel**. |

## Structure of Every Example

```text
demo/examples/<nn_name>/
├── <App>.dpr                      # Entry point (uses coro_gen\<Unit>.pas)
├── <Unit>.AsyncOps.pas            # Ordinary Pascal: StartXxx() -> TCoroFuture + worker pool
├── <Unit>.Workflow.coro.pas       # Linear { @coroutine } workflow (easy to read!)
└── coro_gen/
    ├── <Unit>.Workflow.pas        # Auto-expanded state machine (persisted & reused)
    └── <Unit>.Workflow.map        # SourceMap for FPC/Lazarus diagnostics
```

## Re-expanding Templates

From any example folder:

```bat
..\..\..\tools\coro-prebuild.bat . coro_gen --map-dir coro_gen --emit-line
```

## Building from Command Line

```powershell
# Console examples (01, 02, 05) — DCC32 / DCC64
dcc64 -B -NSSystem;Winapi;System.Win -Eout -N0out "-U..\..\..\src;.;coro_gen" ConfigReader.dpr

# Console examples — FPC 3.2.2 with HeapTrc leak checking
fpc -B -Mdelphi -gh -Fu..\..\..\src -Fu. -Fucoro_gen -FUout -FEout ConfigReader.dpr

# VCL examples (03, 04, 06) — add extra unit paths:
#   03: ..\..\common   (reuses TDemoLoopbackServer)
#   04: ..\..\..\adapters (uses MWQ.Coroutine.SqliteNative; supports --sqlite=<path\to\sqlite3.dll>)
#   06: (none — uses RTL System.Hash)
```

All three VCL examples accept `--auto-run-and-exit` and `--out=<report.txt>` for automated verification (`04` also accepts `--sqlite=<dll>` and `--db=<path>`, `06` also accepts `--dir=<folder>`).
